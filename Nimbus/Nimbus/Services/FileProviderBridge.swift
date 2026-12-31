import FileProvider
import Foundation
import os
import RcloneKit
import UniformTypeIdentifiers

func fileProviderReconnectEligibleRemotes(
    from remotes: [String],
    excluding disabledDomains: Set<String>
) -> [String] {
    remotes.filter { !disabledDomains.contains($0) }
}

/// Abstracts the File Provider bridge so callers (e.g. `QuickLookHost`) can be
/// tested without standing up real `NSFileProviderManager` infrastructure.
///
/// `urlForItem` is async because the only macOS-available way to resolve the
/// Finder-visible URL for a File Provider domain
/// (`NSFileProviderManager.getUserVisibleURL(for:)`) is itself async. The
/// per-domain `documentStorageURL` property is iOS-only.
@MainActor
protocol FileProviderBridgeProtocol: AnyObject {
    func isRegistered(remote: String) -> Bool
    func urlForItem(remote: String, path: String) async -> URL?
    func isItemMaterialized(remote: String, path: String) async -> Bool
    func wasRecentlyEvicted(remote: String, path: String) async -> Bool
}

@MainActor @Observable
final class FileProviderBridge {
    private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "fileprovider")
    private static let appGroupID = AppGroup.identifier
    private(set) var activeDomains: Set<String> = []

    /// Why clouds couldn't be added to Finder, until they are.
    private(set) var addFailures = FinderAddFailures()

    /// Clouds just added to an external drive that macOS left turned off;
    /// the main window asks the user once to turn them on (`TurnedOffNotice`).
    var turnedOffNotice: [String] = []

    /// Called for each cloud that is gone for good, however it was deleted,
    /// so features can drop what they keep about it. Not for a hidden one.
    @ObservationIgnored var onCloudDeleted: @MainActor (String) -> Void = { _ in }

    /// Called in each reconcile, before it adds any cloud to Finder, with the
    /// clouds there were before it, so features can treat new ones differently.
    @ObservationIgnored var onExistingClouds: @MainActor (Set<String>) -> Void = { _ in }

    /// Bump whenever the extension's item-identifier scheme changes.
    /// v2: identifiers are "<remote>:<fullPathFromRemoteRoot>" (previously
    /// container-joined paths that double-prefixed subfolders). A mismatch
    /// triggers reimportItems on every domain so Finder rebuilds its local
    /// replica under the new identifiers instead of serving stale ones.
    /// v3: the app group moved to a team-prefixed identifier (`AppGroup`).
    /// The extension's sync snapshots start empty in the new container and
    /// items carry `userInfo` computed while the old one was unreadable
    /// (never shareable, never pinned); a re-import rebuilds both.
    private static let itemSchemaVersion = 3
    private static let itemSchemaKey = "fpItemSchemaVersion"

    /// Per-domain cache of the items currently materialized to the FP cache,
    /// keyed by the domain's store key (`FinderLocation`): the one location
    /// holds every member, so entries keep their identifiers to tell the
    /// members apart. The materialized enumerator is domain-wide, not
    /// folder-scoped. TTL = 5s to avoid hammering FP on every scroll.
    private let materializedCache = TimedCache<String, [MaterializedLookup.Entry]>(ttl: .seconds(5))

    /// Serializes `reconcileDomains` calls so overlapping daemon-connect and
    /// monitor refreshes never interleave their awaits.
    private var reconcileTask: Task<Void, Never>?

    private let runningAdds = RunningAdds()

    func refreshDomains() async {
        do {
            activeDomains = FinderLocation.clouds(
                inDomains: FinderDomains.active(try await FinderDomains.allOwn().map { DomainRemote($0) }))
            addFailures.clear(inFinder: activeDomains)
        } catch {
            logger.error("Failed to refresh domains: \(FileProviderErrorText.describe(error), privacy: .public)")
        }
    }

    /// Shows the cloud in Finder. While its clouds are combined into one
    /// location (#244), a cloud that is a folder there gets no location of
    /// its own: its pins join the one location and the next reconcile adds
    /// its folder.
    func addDomain(identifier: String, displayName: String) async throws {
        if joinsOneLocation(identifier) {
            recordKnownRemote(identifier)
            showInOneLocation(identifier)
            return
        }
        try await addOwnDomain(identifier: identifier, displayName: displayName)
    }

    /// A location of the cloud's own, whatever the Finder mode: the switch
    /// adds these while the saved mode is still the old one.
    func addOwnDomain(identifier: String, displayName: String) async throws {
        if try await registerDomain(identifier: identifier, displayName: displayName) {
            await noteTurnedOff(added: [identifier])
        }
    }

    /// Asks macOS which of the clouds just added to a drive are turned off.
    private func noteTurnedOff(added: [String]) async {
        guard !added.isEmpty, let domains = try? await FinderDomains.own() else { return }
        turnedOffNotice = TurnedOffNotice.names(shown: turnedOffNotice, added: added, domains: domains.map {
            .init(remote: $0.remoteName, isExternal: DomainRemote($0).isExternal, userEnabled: $0.userEnabled)
        })
    }

    /// Whether the cloud was added to an external drive just now.
    func registerDomain(identifier: String, displayName: String) async throws -> Bool {
        try await runningAdds.run(identifier) {
            try await self.performRegister(identifier: identifier, displayName: displayName)
        }
    }

    private func performRegister(identifier: String, displayName: String) async throws -> Bool {
        // Record the remote as known before any await so a concurrent
        // reconcile can't treat an explicit "Show in Finder" as a new remote
        // and hide it when "Show new clouds in Finder" is off.
        recordKnownRemote(identifier)
        let existing = try await FinderDomains.own()
        if let current = existing.first(where: { $0.remoteName == identifier }) {
            // Already registered — leave it alone. Removing and re-adding
            // (the old behavior) tears down the domain's local replica:
            // every materialized file is evicted and pending local edits
            // are discarded, on every app launch.
            //
            // One exception: a domain registered before system search was
            // supported is updated in place. `add` with the same identifier
            // changes the domain's properties; it doesn't remove anything.
            try await turnOnSearchIfNeeded(current)
            if DomainRemote(current).isExternal, current.isDisconnected {
                try await NSFileProviderManager(for: current)?.reconnect()
            }
            addFailures.clear(identifier)
            return false
        }

        // The drive it would go on, read before any await: the setting can
        // change while macOS adds the domain.
        var drive = ExternalStorage.configuredVolume().map(DriveAssignments.drive(at:))
        var addedToDrive = false
        do {
            // A cloud kept on a drive waits for that drive (`DriveAssignments`).
            if let blocked = DriveAssignments.blockingReason(for: identifier, listed: false) {
                drive = DriveAssignments.drive(for: identifier)
                throw blocked
            }
            // On this Mac, or on the drive chosen for Finder drives
            // (`ExternalStorage`); throws rather than fall back to this Mac.
            let domain = try ExternalStorage.makeDomain(remote: identifier, displayName: displayName)
            if #available(macOS 26.0, *) {
                // System search (Spotlight, Finder) asks the extension; see
                // the extension's `CloudSearchEnumerator`.
                domain.supportsStringSearchRequest = true
            }
            addedToDrive = DomainRemote(domain).isExternal
            try await DriveAssignments.recording(identifier, on: addedToDrive ? drive : nil) {
                try await NSFileProviderManager.add(domain)
            }
        } catch {
            addFailures.record(.init(error, drive: drive), for: identifier)
            throw error
        }
        addFailures.clear(identifier)
        logger.info("Added File Provider domain: \(identifier)")
        return addedToDrive
    }

    private func turnOnSearchIfNeeded(_ domain: NSFileProviderDomain) async throws {
        // A domain on an external drive has a system-made identifier;
        // re-adding by identifier would register a second domain on this
        // Mac. Those domains get search when they're created.
        guard !DomainRemote(domain).isExternal else { return }
        if #available(macOS 26.0, *), !domain.supportsStringSearchRequest {
            let updated = NSFileProviderDomain(identifier: domain.identifier, displayName: domain.displayName)
            updated.supportsStringSearchRequest = true
            try await NSFileProviderManager.add(updated)
            logger.info("Turned on system search for File Provider domain: \(domain.remoteName)")
        }
    }

    /// The cloud, if hiding it would let go of a drive it waits for. When
    /// macOS can't say what it lists, that counts as not listed.
    func waitingCloud(_ name: String) async -> WaitingCloud? {
        await runningAdds.wait(for: name)
        let listed = (try? await FinderDomains.allOwn())?.contains { $0.remoteName == name } ?? false
        return WaitingCloud(remote: name, listed: listed)
    }

    /// - Parameter lettingGo: the user agreed to let go of the drive the
    ///   cloud waits for (`waitingCloud`).
    /// - Returns: the folder macOS kept edits that weren't uploaded in, if
    ///   any. Removal always keeps them (`.preserveDirtyUserData`); asking
    ///   first is `HidingCloud`'s job.
    @discardableResult
    func removeDomain(identifier: String, lettingGo: Bool = false) async throws -> URL? {
        // A folder in the one location (#244) has no domain to remove: the
        // reconcile drops it once Show in Finder is off. Not while it has
        // edits waiting, which would go with it.
        if isOneLocationMember(identifier) {
            try await hideFromOneLocation(identifier)
            return nil
        }
        // All of this install's: a second one, parked on a drive, would
        // otherwise take the removed one's place.
        let domains = try await FinderDomains.allOwn().filter { $0.remoteName == identifier }
        var keptAt: URL?
        // Always in the keeping mode: with nothing waiting it removes exactly
        // as a plain removal does, and edits that arrive after the check
        // (`HidingCloud`) are kept rather than lost (#284).
        for domain in domains {
            let url = try await NSFileProviderManager.remove(domain, mode: .preserveDirtyUserData)
            if let kept = FinderModeSwitch.keptEdits(at: url) { keptAt = kept }
        }
        // Let go of while its drive is away, a cloud no longer waits for it:
        // shown again, it is added where Finder drives go now. This is the
        // way out for a drive that won't come back, and the user's alone:
        // any other hide keeps the record. Not before macOS has answered:
        // hiding that fails leaves the cloud shown, and it must still wait.
        addFailures.clear(identifier)
        if DriveAssignments.endsWait(lettingGo: lettingGo, removedDomain: !domains.isEmpty,
                                     drive: DriveAssignments.drive(for: identifier)) {
            lettingGo ? DriveAssignments.letGo(identifier) : DriveAssignments.forget(identifier)
        }
        if domains.isEmpty {
            logger.warning("Domain not found for removal: \(identifier)")
            return nil
        }
        if let base = AppGroup.containerURL {
            FixedTopLevelPolicy.clearReportedState(remoteName: identifier, base: base)
        }
        DownloadedSizeStore.shared?.removeAll(domain: identifier)
        logger.info("Removed File Provider domain: \(identifier)")
        if let keptAt {
            logger.notice("Edits that weren't uploaded were kept in \(keptAt.path, privacy: .private)")
        }
        return keptAt
    }

    /// The cloud is gone for good, so it no longer waits for a
    /// drive and no add of it can fail. Called when Nimbus itself deleted it;
    /// one deleted elsewhere is confirmed first
    /// (`FileProviderDomainReconciler`). Its domain is left alone.
    func forgetDrive(of name: String) {
        DriveAssignments.forget(name)
        addFailures.clear(name)
        onCloudDeleted(name)
    }

    /// Whether the volume just mounted there can bring a cloud back.
    func waitsFor(volumeAt url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return MountedVolume.matters(
            path: path, localPaths: LocalVolumes.paths(), drive: { DriveAssignments.drive(at: url) },
            assigned: Array(DriveAssignments.all().values) + DriveAssignments.drivesLetGo(), failures: addFailures,
            chosenPath: ExternalStorage.configuredVolume()?.standardizedFileURL.path,
            hasUnreadableRecords: DriveAssignments.hasUnreadable()
        )
    }

    /// A drive (or this Mac) was chosen in Settings › Storage.
    func driveWasChosen() {
        addFailures.driveWasChosen()
    }

    func listDomains() async throws -> [(identifier: String, displayName: String)] {
        let domains = try await FinderDomains.own()
        return domains.map { ($0.remoteName, $0.displayName) }
    }

    func syncState(remotes: [String], port: Int, credentials: RCCredentials?) {
        // The main app is UNSANDBOXED (see Nimbus.entitlements), so it cannot
        // write the app-group `UserDefaults` suite: that domain lives in the
        // sandbox group container and cfprefsd rejects writes from an
        // unsandboxed process ("requires user-preference-write or
        // file-write-data sandbox access", "kCFPreferencesAnyUser … only
        // allowed for System Containers, detaching from cfprefsd"). The failed
        // attempt also detaches the prefs cache, so we don't make it — the
        // shared state travels via the JSON files below, which is the
        // transport the extension's `FileProviderRetry.readConnection` relies on.
        //
        // Written to every location the extension might read from:
        // 1. Group container — readable by the sandboxed extension via its
        //    app-group entitlement; the unsandboxed main app writes the same
        //    physical path directly.
        // 2. Extension's sandbox container — always writable by the unsandboxed
        //    main app; the path that works even if the group container doesn't.
        //
        // The file carries the daemon's RC credentials, so it's owner-only.
        let state = DaemonConnectionState(
            port: port, rcUser: credentials?.user, rcPassword: credentials?.password,
            remotes: remotes, installID: FinderDomains.installID()
        )
        guard let data = try? state.encoded() else { return }

        let paths = Self.sharedStatePaths()
        for path in paths {
            let dir = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }

        logger.info("Synced state: port=\(port), remotes=\(remotes)")
    }

    /// All possible locations for the shared state file. The main app writes
    /// to all of them; the extension reads from whichever one it can access.
    private static func sharedStatePaths() -> [String] {
        let home = NSHomeDirectory()  // real home for unsandboxed main app
        let extensionContainer = "\(home)/Library/Containers/\(AppGroup.mainBundleID).FileProvider/Data"
        return [
            // Group container (ideal, requires provisioned app group)
            "\(home)/Library/Group Containers/\(appGroupID)/shared-state.json",
            // Extension's sandbox container (always writable by unsandboxed main app)
            "\(extensionContainer)/Library/Application Support/shared-state.json",
        ]
    }

    /// Full domain sync for a freshly connected daemon: reconcile registered
    /// domains with the live remote list (pushing port + remotes to the
    /// extension, adding missing domains, and dropping confirmed-stale ones),
    /// run any one-shot schema re-import, and signal enumerators. Idempotent —
    /// safe to call again after every daemon (re)start, which is exactly when
    /// the extension's port knowledge goes stale.
    func syncAfterDaemonConnect(
        remotes: [String], port: Int, credentials: RCCredentials?, settings: AppSettings
    ) async {
        await reconcileDomains(remotes: remotes, port: port, credentials: credentials, settings: settings)
        await reimportIfSchemaChanged()
        await signalAllDomains()
    }

    /// Reconciles registered File Provider domains against `remotes`,
    /// serialized so overlapping refreshes never interleave.
    ///
    /// A domain is only removed after its remote has stayed missing for at
    /// least `FileProviderDomainReconciler.staleConfirmationInterval` (60 s):
    /// a single `listremotes` snapshot can be transiently partial (rclone
    /// rewrites `rclone.conf` during OAuth token refresh, and two back-to-back
    /// reconciles on connect could read the same partial file) — and removing
    /// a domain destroys Finder's local replica, which is not a mistake to
    /// make on flaky evidence.
    func reconcileDomains(
        remotes: [String], port: Int, credentials: RCCredentials?, settings: AppSettings
    ) async {
        await afterReconcile {
            await self.performReconcile(
                remotes: remotes, port: port, credentials: credentials, settings: settings
            )
        }
    }

    /// Turns the one Finder location on or off (`FinderModeSwitch`), never
    /// at the same time as a reconcile.
    func switchFinderMode(to combine: Bool, remotes: [String], settings: AppSettings) async
        -> FinderModeSwitch.Outcome {
        await afterReconcile {
            let inputs = FinderModeSwitch.Inputs(
                remotes: remotes, disabled: settings.disabledFileProviderDomains,
                assigned: Set(DriveAssignments.all().keys), now: Date())
            let outcome = await FinderModeSwitch.run(to: combine, inputs: inputs, host: self,
                                                     store: .shared, pins: PinStore.shared,
                                                     downloadedSizes: DownloadedSizeStore.shared)
            await self.refreshDomains()
            if case .switched = outcome { self.fetchKeptAfterSwitch() }
            return outcome
        }
    }

    /// Runs `work` after the reconcile or switch running now, before later ones.
    func afterReconcile<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = reconcileTask
        let task = Task {
            await previous?.value
            return await work()
        }
        reconcileTask = Task { _ = await task.value }
        return await task.value
    }

    /// After a switch, asks the new locations for their kept files (#269).
    /// Each new location lists its kept items in its first working-set
    /// listing, but the system only downloads them on its own after a minute
    /// or more; asked, it fetches them at once. It ignores a file it doesn't
    /// know yet, and a large cloud's first listing takes half a minute or
    /// more, so it asks again later.
    private func fetchKeptAfterSwitch() {
        Task {
            for delay in [0, 15, 45] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                await resumeKeptDownloads()
            }
        }
    }

    private static let knownRemotesKey = "fpKnownRemotes"
    private static let pendingStaleSinceKey = "fpPendingStaleSince"
    private static let legacyPendingStaleKey = "fpPendingStaleDomains"

    private func recordKnownRemote(_ identifier: String) {
        // Before the first reconcile there's no set yet; creating one here
        // would skip the first-run seeding and make every other remote "new".
        let defaults = UserDefaults.standard
        guard let stored = defaults.stringArray(forKey: Self.knownRemotesKey) else { return }
        var known = Set(stored)
        if known.insert(identifier).inserted {
            defaults.set(Array(known).sorted(), forKey: Self.knownRemotesKey)
        }
    }

    private func readKnownRemotes() -> Set<String>? {
        UserDefaults.standard.stringArray(forKey: Self.knownRemotesKey).map(Set.init)
    }

    private func readPendingStale() -> [String: Date] {
        let defaults = UserDefaults.standard
        if let stored = defaults.dictionary(forKey: Self.pendingStaleSinceKey) as? [String: Date] {
            return stored
        }
        if let legacy = defaults.stringArray(forKey: Self.legacyPendingStaleKey) {
            return FileProviderDomainReconciler.migratedPendingStale(legacy: legacy)
        }
        return [:]
    }

    private func performReconcile(
        remotes: [String], port: Int, credentials: RCCredentials?, settings: AppSettings
    ) async {
        syncState(remotes: remotes, port: port, credentials: credentials)
        let allDomains: [NSFileProviderDomain]
        do {
            allDomains = try await FinderDomains.allOwn()
        } catch {
            logger.error("File Provider not available: \(FileProviderErrorText.describe(error), privacy: .public)")
            return
        }

        var seen: Set<String> = []
        let domains = allDomains.filter { seen.insert($0.remoteName).inserted }
        let remoteSet = Set(remotes)

        // Read settings and persisted state after the await so any switch flip
        // or addDomain that happened during `domains()` is visible here.
        let now = Date()
        let known = readKnownRemotes()
        let pendingStale = readPendingStale()
        let registered = Set(domains.map(\.remoteName))
        onExistingClouds(FileProviderDomainReconciler.existing(known: known, registered: registered))
        let steps = DriveReconcile()
        let pass = steps.begin(
            remotes: remotes,
            listed: allDomains.map { .init(domain: DomainRemote($0), volumeUUID: $0.volumeUUID?.uuidString) },
            disabled: settings.disabledFileProviderDomains,
            known: known,
            pendingStale: pendingStale,
            addNewRemotesToFinder: settings.addNewRemotesToFinder,
            failures: &addFailures,
            now: now
        )
        let plan = pass.plan

        if !plan.newlyDisabled.isEmpty {
            settings.disabledFileProviderDomains.formUnion(plan.newlyDisabled)
            logger.info("Kept \(plan.newlyDisabled.count) new cloud(s) out of Finder because \"Show new clouds in Finder\" is off")
        }

        // The saved Finder mode decides which domains are wanted (#244):
        // off, exactly the reconciler's; on, the one location for members.
        let modeStore = FinderModeStore.shared
        let membership = FinderModeSwitch.membership(
            .init(remotes: remotes, disabled: settings.disabledFileProviderDomains,
                  assigned: Set(pass.assignments.keys), now: now),
            store: modeStore)
        let modePlan = FinderModePlanner.plan(
            combine: modeStore.combine, remotes: remotes, disabled: settings.disabledFileProviderDomains,
            membership: membership, registered: registered, reconcilerAdds: plan.toAdd)

        for domain in domains {
            let id = domain.remoteName
            guard remoteSet.contains(id), !settings.disabledFileProviderDomains.contains(id) else { continue }
            do {
                try await turnOnSearchIfNeeded(domain)
            } catch {
                logger.warning("Failed to turn on system search for File Provider domain \(id): \(FileProviderErrorText.describe(error), privacy: .public)")
            }
        }

        await updateConnections(of: allDomains, remotes: remoteSet, settings: settings)

        var addedToDrive: [String] = []
        for name in modePlan.toAdd {
            if name == OneLocation.domain {
                do {
                    try await addDomain(name)
                } catch {
                    logger.warning("Failed to add the one Finder location: \(FileProviderErrorText.describe(error), privacy: .public)")
                }
                continue
            }
            if settings.disabledFileProviderDomains.contains(name) { continue }
            do {
                if try await registerDomain(identifier: name, displayName: name) { addedToDrive.append(name) }
            } catch {
                logger.warning("Failed to add File Provider domain \(name): \(FileProviderErrorText.describe(error), privacy: .public)")
                continue
            }
            // If the user hid the cloud (or a failed show rolled back) while
            // addDomain was in flight, undo the registration.
            if settings.disabledFileProviderDomains.contains(name) {
                do {
                    try await removeDomain(identifier: name)
                } catch {
                    logger.warning("Failed to undo File Provider domain \(name) after it was disabled: \(FileProviderErrorText.describe(error), privacy: .public)")
                }
            }
        }

        // All of one pass in one note.
        await noteTurnedOff(added: addedToDrive)

        let domainsByID = Dictionary(
            domains.map { ($0.remoteName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var failedRemovals: Set<String> = []
        for id in plan.toRemove {
            guard let domain = domainsByID[id] else { continue }
            do {
                // Never asks: this runs unattended. Edits that weren't uploaded
                // are kept by macOS instead of thrown away (#284).
                let url = try await NSFileProviderManager.remove(domain, mode: .preserveDirtyUserData)
                if let kept = FinderModeSwitch.keptEdits(at: url) {
                    logger.notice("Edits that weren't uploaded were kept in \(kept.path, privacy: .private)")
                }
                if let base = AppGroup.containerURL {
                    FixedTopLevelPolicy.clearReportedState(remoteName: id, base: base)
                }
                DownloadedSizeStore.shared?.removeAll(domain: id)
                logger.info("Cleaned up stale domain: \(id)")
            } catch {
                logger.warning("Failed to remove stale domain \(id): \(FileProviderErrorText.describe(error), privacy: .public)")
                failedRemovals.insert(id)
            }
        }

        // Step 4 of a switch, for one a crash interrupted (`FinderModeSwitch`).
        let retiring = modePlan.retiring.filter { !plan.toRemove.contains($0) }
        if !retiring.isEmpty {
            let result = await FinderModeSwitch.converge(retiring: retiring, members: membership.members,
                                                         host: self, pins: PinStore.shared,
                                                         downloadedSizes: DownloadedSizeStore.shared)
            for url in result.keptAt {
                logger.notice("Edits that weren't uploaded were kept in \(url.path, privacy: .private)")
            }
            if !result.held.isEmpty {
                logger.info("Kept \(result.held.count) Finder location(s) the mode no longer wants: edits are waiting")
            }
        }

        let forgotten = steps.forget(after: pass, failedRemovals: failedRemovals, failures: &addFailures)
        forgotten.forEach(onCloudDeleted)

        let saved = FileProviderDomainReconciler.finalized(
            plan: plan,
            liveKnown: readKnownRemotes() ?? [],
            previousPendingStale: pendingStale,
            failedRemovals: failedRemovals,
            now: now
        )
        let defaults = UserDefaults.standard
        defaults.set(Array(saved.known).sorted(), forKey: Self.knownRemotesKey)
        defaults.set(saved.pendingStale, forKey: Self.pendingStaleSinceKey)
        defaults.removeObject(forKey: Self.legacyPendingStaleKey)

        for id in saved.pendingStale.keys.sorted() where pendingStale[id] == nil && registered.contains(id) {
            logger.info("Domain \(id) missing from remotes; flagged for removal if still missing on a later sync")
        }

        await refreshDomains()
    }

    /// Where each Finder drive is, for Settings › Storage: every domain of
    /// this install, and every cloud waiting for its drive.
    func driveLocations() async -> [String: DriveAssignments.Location] {
        let listed = (try? await FinderDomains.own()) ?? []
        let assignments = DriveAssignments.all()
        var result: [String: DriveAssignments.Location] = [:]
        for domain in listed {
            let name = domain.remoteName
            let drive = domain.volumeUUID.flatMap { DriveAssignments.mountedDrive(uuid: $0.uuidString) }
                ?? assignments[name]
            result[name] = DriveAssignments.location(
                domain: (DomainRemote(domain).isExternal, domain.userEnabled), drive: drive
            )
        }
        for (name, drive) in assignments where result[name] == nil {
            result[name] = DriveAssignments.location(domain: nil, drive: drive)
        }
        return result
    }

    private func updateConnections(
        of domains: [NSFileProviderDomain], remotes: Set<String>, settings: AppSettings
    ) async {
        let hidden = settings.disabledFileProviderDomains
        let changes = FinderDomains.connectionChanges(
            domains.map { DomainRemote($0) }, shown: remotes.subtracting(hidden), hidden: hidden
        )
        // Read again around every change: the user can hide or show a cloud
        // while macOS makes an earlier one.
        func isHidden(_ domain: NSFileProviderDomain) -> Bool {
            settings.disabledFileProviderDomains.contains(domain.remoteName)
        }
        let hiddenReason = String(localized: "This cloud is hidden from Finder. Show it again in Nimbus.",
                                  comment: "Shown by Finder on a cloud that is disconnected because it was hidden in Nimbus. Its files are on an external drive.")
        for domain in domains {
            let id = domain.identifier.rawValue
            guard let manager = NSFileProviderManager(for: domain) else { continue }
            do {
                if changes.disconnect.contains(id) {
                    try await manager.disconnect(
                        reason: String(localized: "This cloud is already in Finder."), options: []
                    )
                } else if changes.hide.contains(id) {
                    guard isHidden(domain) else { continue }
                    try await manager.disconnect(reason: hiddenReason, options: [])
                    if !isHidden(domain) { try await manager.reconnect() }
                } else if changes.reconnect.contains(id) {
                    guard !isHidden(domain) else { continue }
                    try await manager.reconnect()
                    if isHidden(domain) { try await manager.disconnect(reason: hiddenReason, options: []) }
                }
            } catch {
                logger.warning("Failed to change the connection of \(domain.remoteName): \(FileProviderErrorText.describe(error), privacy: .public)")
            }
        }
    }

    /// One-shot migration: when the extension's identifier scheme has
    /// changed since the replicas were built, ask the system to discard and
    /// re-import every domain's items. Without this, Finder keeps asking
    /// the extension to enumerate identifiers minted under the old scheme,
    /// which now 404 through the whole retry ladder.
    private func reimportIfSchemaChanged() async {
        guard UserDefaults.standard.integer(forKey: Self.itemSchemaKey) != Self.itemSchemaVersion else {
            return
        }
        do {
            let domains = try await FinderDomains.own()
            for domain in domains {
                guard let manager = NSFileProviderManager(for: domain) else { continue }
                try await manager.reimportItems(below: .rootContainer)
                logger.info("Requested item re-import for \(domain.remoteName) (schema v\(Self.itemSchemaVersion))")
            }
            UserDefaults.standard.set(Self.itemSchemaVersion, forKey: Self.itemSchemaKey)
        } catch {
            // Leave the version unset so the next launch retries.
            logger.warning("Schema re-import failed: \(FileProviderErrorText.describe(error), privacy: .public)")
        }
    }

    /// Asks every File Provider domain for changes: after rclone becomes
    /// healthy (so the extension retries) and on every cloud refresh (so
    /// server-side changes reach Finder).
    func signalAllDomains() async {
        await Self.signalWorkingSets()
    }

    /// Signals the working set of every registered domain, or only
    /// `remote`'s. A replicated extension ignores signals for any other
    /// container (`.rootContainer` included); its working-set enumerator
    /// reports pin changes and re-lists the folders Finder knows about
    /// (`RemoteChangeScanner` in the extension).
    ///
    /// `fullScan` asks the extension to re-list every known folder on this
    /// pass; without it the extension re-lists only hot folders, and only
    /// when their wait is up (#76, `RemoteChangeCadence`).
    nonisolated static func signalWorkingSets(remote: String? = nil, fullScan: Bool = true) async {
        let logger = Logger(subsystem: "app.casavargas.nimbus", category: "fileprovider")
        do {
            let domains = try await FinderDomains.own()
            for domain in domains where remote == nil || domain.remoteName == remote {
                guard !RcloneClient.needsSignIn(domain.remoteName, in: AppGroup.defaults ?? .standard),
                      let manager = NSFileProviderManager(for: domain) else { continue }
                if fullScan { FullScanRequest.request(remote: domain.remoteName) }
                do {
                    try await manager.signalEnumerator(for: .workingSet)
                    if fullScan { logger.info("Signaled working set: \(domain.remoteName, privacy: .public)") }
                } catch where fullScan {
                    logger.info("Working-set signal failed for \(domain.remoteName, privacy: .public): \(FileProviderErrorText.describe(error), privacy: .public)")
                } catch {
                    // The 30 s tick: the next full refresh logs a failure.
                }
            }
        } catch {
            logger.error("Failed to signal domains: \(FileProviderErrorText.describe(error), privacy: .public)")
        }
    }
}

// MARK: - FileProviderBridgeProtocol

extension FileProviderBridge: FileProviderBridgeProtocol {
    /// Whether the user has registered the given remote with the File Provider
    /// extension — i.e. whether it shows up as a Finder mount.
    func isRegistered(remote: String) -> Bool {
        activeDomains.contains(remote)
    }

    /// Keep Downloaded from inside the app (the inspector's switch). Same
    /// effect as Finder's action: record the pin in the shared store, then
    /// signal the item's container so the extension re-reports the item with
    /// its new content policy, and ask for the download right away.
    func setKeepDownloaded(_ keep: Bool, remote: String, path: String) async throws {
        guard let store = PinStore.shared else { return }
        let item = FinderLocation.resolve(remote: remote, path: path)
        let identifier = item.identifier
        try store.setPinned(keep, identifiers: [identifier], domain: item.domain)
        try store.markChanged([identifier], domain: item.domain)
        NotificationCenter.default.post(name: .nimbusPinsChanged, object: nil)

        guard let domain = await FinderDomains.domain(for: item.domain),
              let manager = NSFileProviderManager(for: domain) else { return }
        // Replicated File Provider: only working-set signals are honoured; the
        // extension's working-set enumerator reports the changed pin.
        try? await manager.signalEnumerator(for: .workingSet)
        if keep {
            // The user asked for it: a hotspot hold doesn't apply (#209).
            FetchHold.markRequested([identifier], in: AppGroup.defaults)
            do {
                try await manager.requestDownloadForItem(withIdentifier: NSFileProviderItemIdentifier(identifier))
            } catch {
                logger.info("requestDownload after pin: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            }
        }
        materializedCache.invalidate(item.domain)
    }

    /// Asks every Finder drive for its kept items again: after a hotspot hold
    /// ends, so downloads the extension held back run now (#209), and after a
    /// Finder mode switch (#269).
    func resumeKeptDownloads() async {
        guard let store = PinStore.shared, let domains = try? await FinderDomains.own() else { return }
        for domain in domains {
            guard let manager = NSFileProviderManager(for: domain) else { continue }
            try? await manager.signalEnumerator(for: .workingSet)
            for identifier in store.pins(domain: domain.remoteName).sorted() {
                try? await manager.requestDownloadForItem(withIdentifier: NSFileProviderItemIdentifier(identifier))
            }
        }
    }

    /// Best-effort resolution of the Finder-visible URL for a (remote, path)
    /// pair. Returns nil if the domain cannot be resolved by
    /// `NSFileProviderManager` (e.g. the extension hasn't finished registering
    /// yet), or is disconnected or turned off, so nothing under it can be
    /// opened. Callers should fall back to a temp-download path.
    func urlForItem(remote: String, path: String) async -> URL? {
        let item = FinderLocation.resolve(remote: remote, path: path)
        guard let domain = await FinderDomains.domain(for: item.domain),
              !domain.isDisconnected, domain.userEnabled,
              let manager = NSFileProviderManager(for: domain) else { return nil }
        guard let rootURL = try? await manager.getUserVisibleURL(for: .rootContainer) else {
            return nil
        }
        return rootURL.appendingPathComponent(item.path)
    }

    /// Query whether the (remote, path) item has been materialized to the
    /// local File Provider cache. Walks the domain's
    /// `enumeratorForMaterializedItems` and caches the resulting set of
    /// basenames per-domain for 5 seconds.
    ///
    /// Limitation: `NSFileProviderItem` exposes `filename` + opaque
    /// `parentItemIdentifier` but no full path. Walking the parent chain
    /// for every item would be expensive and the identifiers are
    /// extension-internal. We match on basename, which means two distinct
    /// paths within the same remote that share a filename will both
    /// report `true` if either is materialized. Accepted approximation
    /// for a non-critical badge surface.
    func isItemMaterialized(remote: String, path: String) async -> Bool {
        let domain = FinderLocation.resolve(remote: remote, path: path).domain
        let entries: [MaterializedLookup.Entry]
        if let cached = materializedCache.value(for: domain) {
            entries = cached
        } else {
            entries = await domainMaterializedEntries(domain: domain, maxPages: 32, readsDisk: false).entries
                .map { MaterializedLookup.Entry(identifier: $0.identifier, filename: $0.filename) }
            materializedCache.store(entries, for: domain)
        }
        return MaterializedLookup.isMaterialized(remote: remote, path: path, entries: entries)
    }

    /// File Provider does not expose an evicted-items enumerator on
    /// macOS 26 / iOS 18 (only materialized + pending sets exist). True
    /// eviction tracking would require a previous-snapshot diff that's
    /// out of scope here. Returns `false` so paths render as `.cloud`
    /// instead of `.evicted` — the badge surface degrades gracefully.
    // TODO Phase 3: track materialized-set transitions to surface evicted state.
    func wasRecentlyEvicted(remote _: String, path _: String) async -> Bool {
        false
    }

    /// Every item the system holds downloaded for `remote`, from its
    /// domain's materialized-items enumerator: in the one location, only the
    /// items in its folder. Never walks the Finder folder: that would make
    /// Finder list the whole cloud.
    func materializedEntries(remote: String, maxPages: Int = 2_000, readsDisk: Bool = true) async -> [MaterializedEntry] {
        let domain = FinderLocation.resolve(remote: remote, path: "").domain
        return await domainMaterializedEntries(domain: domain, maxPages: maxPages, readsDisk: readsDisk).entries
            .filter { MaterializedLookup.belongs($0.identifier, to: remote, domain: domain) }
    }

    /// Every item the system holds downloaded in the domain with store key
    /// `domainKey`, and whether macOS listed them all.
    func domainMaterializedEntries(domain domainKey: String, maxPages: Int,
                                   readsDisk: Bool) async -> (entries: [MaterializedEntry], isComplete: Bool) {
        guard let domain = await FinderDomains.domain(for: domainKey),
              let manager = NSFileProviderManager(for: domain) else {
            return ([], false)
        }
        let enumerator = manager.enumeratorForMaterializedItems()
        var failed = false
        var collected: [MaterializedEntry] = []
        // Defensive absolute cap: walk at most 32 pages. This bounds
        // worst-case walk time against a misbehaving extension that
        // returns a non-nil next page indefinitely. It is NOT a
        // temporal truncation — the 5s cache TTL does not cause a
        // deeper walk on the next refresh; every refresh re-truncates
        // at the same boundary. Items beyond page 32 will therefore be
        // missing from the cache for the remote until the materialized
        // set actually shrinks below the cap. A warning is logged when
        // the cap is hit so stale-badge reports on large domains are
        // diagnosable.
        var nextPage: NSFileProviderPage? = NSFileProviderPage(rawValue: Data())
        var pagesWalked = 0
        while let current = nextPage, pagesWalked < maxPages {
            let (names, next, error) = await enumeratePage(enumerator: enumerator, startingAt: current)
            collected.append(contentsOf: names)
            if error != nil { failed = true }
            nextPage = next
            pagesWalked += 1
        }
        if nextPage != nil {
            logger.warning("materializedEntries: hit \(maxPages)-page cap for domain '\(domainKey)'; materialized set may be incomplete")
        }
        enumerator.invalidate()
        let entries = readsDisk ? await withDiskFacts(collected, manager: manager) : collected
        return (entries, !failed && nextPage == nil)
    }

    /// The materialized enumerator often reports no size and no content
    /// type, so read both from the item's file on disk: whether it's a
    /// directory, and the bytes it actually takes. Metadata only; nothing
    /// downloads. Items whose file can't be found keep what the enumerator said.
    private func withDiskFacts(_ entries: [MaterializedEntry], manager: NSFileProviderManager) async -> [MaterializedEntry] {
        var result: [MaterializedEntry] = []
        result.reserveCapacity(entries.count)
        for var entry in entries {
            if let url = try? await manager.getUserVisibleURL(for: NSFileProviderItemIdentifier(entry.identifier)),
               let values = try? url.resourceValues(forKeys: [
                   .isDirectoryKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
                   .contentAccessDateKey, .contentModificationDateKey,
               ]) {
                entry.isFolder = values.isDirectory ?? entry.isFolder
                if !entry.isFolder {
                    let allocated = values.totalFileAllocatedSize ?? values.fileAllocatedSize
                    if let allocated { entry.size = Int64(allocated) }
                    entry.lastUsed = MaterializedEntry.lastUse(
                        accessed: values.contentAccessDate, modified: values.contentModificationDate)
                }
            }
            result.append(entry)
        }
        return result
    }

    /// Removes the local copies of `identifiers` (files stay in the cloud
    /// and in Finder as placeholders). Returns how many the system refused:
    /// open files, unsynced edits.
    func evict(remote: String, identifiers: [String]) async -> Int {
        let domainKey = FinderLocation.resolve(remote: remote, path: "").domain
        guard let domain = await FinderDomains.domain(for: domainKey),
              let manager = NSFileProviderManager(for: domain) else { return identifiers.count }
        var refused = 0
        for identifier in identifiers {
            do {
                try await manager.evictItem(identifier: NSFileProviderItemIdentifier(identifier))
            } catch {
                refused += 1
                logger.info("evict refused: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            }
        }
        materializedCache.invalidate(domainKey)
        return refused
    }

    /// One page of `enumerator`. When it fails, the entries it gave until
    /// then, no next page, and the error.
    func enumeratePage(
        enumerator: any NSFileProviderEnumerator,
        startingAt page: NSFileProviderPage
    ) async -> (entries: [MaterializedEntry], nextPage: NSFileProviderPage?, error: (any Error)?) {
        await withCheckedContinuation { continuation in
            let observer = MaterializationObserver { names, next, error in
                continuation.resume(returning: (names, next, error))
            }
            enumerator.enumerateItems(for: observer, startingAt: page)
        }
    }
}

extension FileProviderBridge: FileProviderDomainAdding {}

/// One downloaded item of a File Provider domain.
struct MaterializedEntry: Equatable, Sendable {
    var identifier: String
    var filename: String
    var size: Int64
    var isFolder: Bool
    /// When the file was last opened or edited, from the disk (#207).
    /// nil when neither date could be read: such a file is never freed.
    var lastUsed: Date? = nil

    /// The later of the access and modification dates, so an edited file
    /// counts as used; the one present if only one is.
    static func lastUse(accessed: Date?, modified: Date?) -> Date? {
        switch (accessed, modified) {
        case let (a?, m?): max(a, m)
        case let (a?, nil): a
        case let (nil, m?): m
        case (nil, nil): nil
        }
    }
}

/// Collects entries from one page of an `NSFileProviderEnumerator`.
/// The framework invokes `didEnumerate` zero or more times then exactly
/// one of `finishEnumerating(upTo:)` or `finishEnumeratingWithError`.
/// We resume the continuation on whichever terminal callback fires —
/// an error comes with no next page, so the page loop stops.
private final class MaterializationObserver: NSObject, NSFileProviderEnumerationObserver, @unchecked Sendable {
    private let completion: ([MaterializedEntry], NSFileProviderPage?, (any Error)?) -> Void
    private var collected: [MaterializedEntry] = []
    private var finished = false

    init(completion: @escaping ([MaterializedEntry], NSFileProviderPage?, (any Error)?) -> Void) {
        self.completion = completion
    }

    func didEnumerate(_ updatedItems: [any NSFileProviderItem]) {
        for item in updatedItems {
            collected.append(MaterializedEntry(
                identifier: item.itemIdentifier.rawValue,
                filename: item.filename,
                size: item.documentSize??.int64Value ?? 0,
                isFolder: item.contentType?.conforms(to: .folder) ?? false
            ))
        }
    }

    func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
        guard !finished else { return }
        finished = true
        completion(collected, nextPage, nil)
    }

    func finishEnumeratingWithError(_ error: any Error) {
        guard !finished else { return }
        finished = true
        completion(collected, nil, error)
    }
}


