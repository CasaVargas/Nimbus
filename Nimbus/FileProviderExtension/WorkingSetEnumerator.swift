import FileProvider
import RcloneKit
import os

/// The working set. For an `NSFileProviderReplicatedExtension` this is the
/// ONLY container the system accepts signals for and asks for changes, so
/// every change the system should learn about after a folder's first
/// listing is reported here:
///
/// - Keep Downloaded: a pin changes nothing on the server, so `PinStore`
///   keeps a change log and each changed item is reported with its new
///   content policy.
/// - Items the app asked to have checked (`RecheckStore`): the ones gone from
///   the cloud are reported deleted.
/// - Server-side changes: `RemoteChangeScanner` re-lists every folder the
///   system already knows about and diffs it against its snapshot.
///   Folders open in Finder are listed first (`OpenFoldersRequest`).
///
/// The sync anchor is `WorkingSetAnchor`: (pin log sequence, remote
/// generation). Pin changes, then rechecked items, are reported on their own
/// with `moreComing: true`, so Keep Downloaded doesn't wait on a scan; the
/// system then asks again and the scan runs.
///
/// Listing the working set returns every item in every folder the system
/// has listed (read from the snapshots, no network). The system indexes
/// those items in Spotlight, downloaded or not. An anchor from an older
/// format (`WorkingSetAnchor`) is expired once, so existing domains re-list.
final class WorkingSetEnumerator: NSObject, NSFileProviderEnumerator {
    private let logger = Logger(subsystem: "app.casavargas.nimbus.FileProvider", category: "working-set")
    private let domain: NSFileProviderDomain
    private let session: WorkingSetSession
    private let fetchItem: @Sendable (NSFileProviderItemIdentifier) async throws -> FileProviderItem
    private let listFiles: @Sendable (String) async throws -> (files: [FileItem], leaf: MemberLeaf)

    init(domain: NSFileProviderDomain,
         isReady: @escaping @Sendable () -> Bool,
         backendType: @escaping @Sendable (NSFileProviderItemIdentifier) -> String?,
         fetchItem: @escaping @Sendable (NSFileProviderItemIdentifier) async throws -> FileProviderItem,
         listFiles: @escaping @Sendable (String) async throws -> (files: [FileItem], leaf: MemberLeaf)) {
        self.domain = domain
        self.session = WorkingSetSession(isReady: isReady, backendType: backendType)
        self.fetchItem = fetchItem
        self.listFiles = listFiles
    }

    /// Items per page of the working-set listing.
    static let pageSize = 500

    func invalidate() {
        session.invalidate()
    }

    func enumerateItems(for observer: any NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let remoteName = domain.remoteName
        let offset = Self.offset(of: page)
        guard let prepared = session.prepareListingPage(offset: offset, pageSize: Self.pageSize, collect: {
            WorkingSetListing.collect(root: NSFileProviderItemIdentifier.rootContainer.rawValue) { raw in
                SyncSnapshotStore.records(remoteName: remoteName, containerIdentifier: NSFileProviderItemIdentifier(raw))
            }
        }) else {
            let message = CapabilitiesMarker.waitingMessage(remoteName: remoteName)
            logger.error("\(message, privacy: .public)")
            observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
            return
        }
        let entries = prepared.allEntries
        let end = prepared.end
        let items = prepared.slice.map {
            FileProviderItem(
                record: $0.entry.record,
                parentIdentifier: NSFileProviderItemIdentifier($0.entry.parent),
                remoteName: remoteName,
                backendType: $0.backendType
            )
        }
        let unlisted = offset == 0
            ? WorkingSetListing.unlistedKept(
                pins: PinStore.shared?.pins(domain: remoteName) ?? [],
                listed: Set(entries.map(\.record.identifier)), remoteName: remoteName, rootKey: PinPolicy.rootKey)
            : []
        guard !unlisted.isEmpty else {
            finish(items: items, end: end, total: entries.count, remoteName: remoteName, observer: observer)
            return
        }
        // Kept items the snapshots don't reach: fetched, then listed first.
        let fetchItem = self.fetchItem
        let box = EnumerationObserverBox(observer: observer, enumerator: self)
        let logger = self.logger
        session.runTask(onCancelled: {
            box.observer.finishEnumeratingWithError(CocoaError(.userCancelled))
        }, work: {
            var kept: [NSFileProviderItem] = []
            for raw in unlisted {
                if Task.isCancelled {
                    box.observer.finishEnumeratingWithError(CocoaError(.userCancelled))
                    return
                }
                do {
                    kept.append(try await fetchItem(NSFileProviderItemIdentifier(raw)))
                } catch {
                    logger.info("working set: a kept item didn't resolve, skipped")
                }
            }
            guard !Task.isCancelled else {
                box.observer.finishEnumeratingWithError(CocoaError(.userCancelled))
                return
            }
            box.observer.didEnumerate(kept)
            box.enumerator.finish(items: items, end: end, total: entries.count, remoteName: remoteName, observer: box.observer)
        })
    }

    private func finish(items: [FileProviderItem], end: Int, total: Int, remoteName: String,
                        observer: any NSFileProviderEnumerationObserver) {
        observer.didEnumerate(items)
        if end < total {
            observer.finishEnumerating(upTo: Self.page(offset: end))
        } else {
            logger.info("working set \(remoteName, privacy: .public): listed \(total) items")
            session.finishListing()
            observer.finishEnumerating(upTo: nil)
        }
    }

    /// Pages are `"nwsl"` + a little-endian Int64 offset. The system's own
    /// initial pages (and anything else) start from the top.
    private static let pageTag = Data("nwsl".utf8)

    static func page(offset: Int) -> NSFileProviderPage {
        var data = pageTag
        data.append(withUnsafeBytes(of: Int64(offset).littleEndian) { Data($0) })
        return NSFileProviderPage(data)
    }

    static func offset(of page: NSFileProviderPage) -> Int {
        let data = page.rawValue
        guard data.count == pageTag.count + 8, data.prefix(pageTag.count) == pageTag else { return 0 }
        let value = data.suffix(8).withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }.littleEndian
        return max(Int(value), 0)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        let remoteName = domain.remoteName
        let pins = PinStore.shared?.latestSequence(domain: remoteName) ?? 0
        completionHandler(Self.anchor(pins: pins, generation: SyncSnapshotStore.remoteGeneration(remoteName: remoteName)))
    }

    func enumerateChanges(for observer: any NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let anchorData = syncAnchor.rawValue
        let pass = ChangesPass(
            remoteName: domain.remoteName, displayName: domain.displayName, observer: observer,
            session: session, logger: logger, fetchItem: fetchItem, listFiles: listFiles
        )
        session.runChangesTask(
            onCancelled: { pass.cancel() },
            onNotReady: { pass.failNotReady() },
            onReady: { await pass.run(from: anchorData) }
        )
    }

    /// Which folders this pass re-lists (#76): the ones open in Finder when
    /// the app just asked for them, otherwise all of them when a full scan
    /// is due or the app asked for one, the hot folders when their wait is
    /// up, otherwise none.
    static func scope(remoteName: String, now: Date) -> RemoteChangeCadence.Scope {
        let state = HotFolderStore.state(remoteName: remoteName)
        let root = NSFileProviderItemIdentifier.rootContainer.rawValue
        let pinned = RemoteChangeCadence.pinnedContainers(
            PinStore.shared?.pins(domain: remoteName) ?? [], rootKey: root
        )
        let hot = state.hotFolders(at: now, pinned: pinned) { raw in
            SyncSnapshotStore.hasSnapshot(remoteName: remoteName, containerIdentifier: NSFileProviderItemIdentifier(raw))
        }
        return RemoteChangeCadence.decide(
            state: state,
            hotFolders: hot,
            fullRequestedAt: FullScanRequest.requestedAt(remote: remoteName, base: FileProviderRetry.appGroupContainerURL()),
            openRequest: OpenFoldersRequest.read(remote: remoteName, base: FileProviderRetry.appGroupContainerURL()),
            now: now
        )
    }

    static func anchor(pins: Int, generation: Int) -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(WorkingSetAnchor.encode(pinSequence: pins, remoteGeneration: generation))
    }
}

/// One answer to `enumerateChanges`. Every path finishes the observer exactly
/// once; the system calls one enumeration at a time per enumerator.
private struct ChangesPass: @unchecked Sendable {
    let remoteName: String
    let displayName: String
    let observer: any NSFileProviderChangeObserver
    let session: WorkingSetSession
    let logger: Logger
    let fetchItem: @Sendable (NSFileProviderItemIdentifier) async throws -> FileProviderItem
    let listFiles: @Sendable (String) async throws -> (files: [FileItem], leaf: MemberLeaf)

    func run(from anchorData: Data) async {
        let anchor = WorkingSetAnchor.decode(anchorData)
        guard anchor.format >= WorkingSetAnchor.currentFormat else {
            // Anchored by an older format (see `WorkingSetAnchor`): re-list so
            // every known item reaches the system with its current metadata.
            logger.info("working set \(remoteName, privacy: .public): anchor format \(anchor.format) is out of date, expiring it")
            observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            return
        }
        guard let pins = PinStore.shared?.changes(domain: remoteName, after: anchor.pinSequence) else {
            observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            return
        }
        if !pins.identifiers.isEmpty {
            await reportPinChanges(pins.identifiers, latestPin: pins.latest)
        } else if await !reportRechecks(latestPin: pins.latest) {
            await reportRemoteChanges(latestPin: pins.latest)
        }
    }

    func cancel() {
        observer.finishEnumeratingWithError(CocoaError(.userCancelled))
    }

    func failNotReady() {
        let message = CapabilitiesMarker.waitingMessage(remoteName: remoteName)
        logger.error("\(message, privacy: .public)")
        observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
    }

    /// `moreComing`: the system asks again from this anchor, and that call
    /// takes the next step.
    private func finish(latestPin: Int, generation: Int, moreComing: Bool) {
        observer.finishEnumeratingChanges(
            upTo: WorkingSetEnumerator.anchor(pins: latestPin, generation: generation), moreComing: moreComing
        )
    }

    // MARK: Keep Downloaded

    private func reportPinChanges(_ identifiers: [String], latestPin: Int) async {
        var updated: [NSFileProviderItem] = []
        for raw in identifiers {
            guard !Task.isCancelled else { return cancel() }
            if raw == NSFileProviderItemIdentifier.rootContainer.rawValue {
                updated.append(FileProviderItem.rootContainer(remoteName: remoteName, displayName: displayName))
                continue
            }
            do {
                updated.append(try await fetchItem(NSFileProviderItemIdentifier(raw)))
            } catch {
                // Gone since it was pinned (deleted or moved): nothing to update.
                logger.info("working set: skipped a changed pin that no longer resolves")
            }
        }
        guard !Task.isCancelled else { return cancel() }
        if !updated.isEmpty { observer.didUpdate(updated) }
        finish(latestPin: latestPin, generation: SyncSnapshotStore.remoteGeneration(remoteName: remoteName), moreComing: true)
    }

    // MARK: Rechecks

    /// Checks the items the app asked about, takes the answered ones off the
    /// list and reports the gone ones. False when the scan should run instead:
    /// nothing was answered, or the list can't be changed and the same items
    /// would come up again at once, without end.
    private func reportRechecks(latestPin: Int) async -> Bool {
        guard let store = RecheckStore.shared else { return false }
        let items = store.items(domain: remoteName)
        guard !items.isEmpty else { return false }
        let outcome = await Recheck.run(items, domain: remoteName, list: { try await listFiles($0).files }, uploads: unfinishedUploads)
        guard !Task.isCancelled else {
            cancel()
            return true
        }
        // Once off the list, the items must be reported, cancelled or not.
        guard !outcome.settled.isEmpty, (try? store.remove(outcome.settled, domain: remoteName)) != nil else { return false }
        logger.info("working set \(remoteName, privacy: .public): rechecked \(outcome.settled.count) items, \(outcome.gone.count) gone")
        if !outcome.gone.isEmpty {
            try? DownloadedSizeStore.shared?.removed(Array(outcome.gone), domain: remoteName)
            observer.didDeleteItems(withIdentifiers: outcome.gone.map { NSFileProviderItemIdentifier($0) })
        }
        finish(latestPin: latestPin, generation: SyncSnapshotStore.bumpRemoteGeneration(remoteName: remoteName), moreComing: true)
        return true
    }

    /// Items with an upload running or failed.
    private func unfinishedUploads() -> Set<String> {
        let running = AppGroup.containerURL.map { UploadsInProgress.running(domain: remoteName, in: $0) } ?? []
        return running.union(UploadFailureStore.shared?.failures(domain: remoteName) ?? [])
    }

    // MARK: Server-side changes

    private func reportRemoteChanges(latestPin: Int) async {
        let startedAt = Date()
        let scope = WorkingSetEnumerator.scope(remoteName: remoteName, now: startedAt)
        // After `invalidate()` the system ignores any reply. A cancelled scan
        // saved nothing, so the next one finds its changes again.
        guard let outcome = await scan(scope) else { return cancel() }
        HotFolderStore.recordScan(remoteName: remoteName, scope: scope, foundChanges: outcome.hasChanges,
                                  startedAt: startedAt)
        var backendCache = ParentBackendCache<NSFileProviderItemIdentifier>()
        let firstListed = takeFirstListed(excluding: outcome.updated, backendCache: &backendCache)
        // The system keeps the root item it fetched first and never asks
        // again, so a fixed-top-level transition must re-report both the
        // root and its cached top-level folders using the flag read here.
        let hasFixedTopLevel = CloudCapabilities.sharedHasFixedTopLevel(cloud: remoteName)
        let rootChanged = FixedTopLevelPolicy.shouldReportRootChange(
            current: hasFixedTopLevel, lastReported: SyncSnapshotStore.reportedFixedTopLevel(remoteName: remoteName)
        )
        var generation = SyncSnapshotStore.remoteGeneration(remoteName: remoteName)
        if outcome.hasChanges || !firstListed.isEmpty || rootChanged {
            generation = SyncSnapshotStore.bumpRemoteGeneration(remoteName: remoteName)
        }
        if !outcome.updated.isEmpty { observer.didUpdate(outcome.updated) }
        if !firstListed.isEmpty { observer.didUpdate(firstListed) }
        if !outcome.deleted.isEmpty { observer.didDeleteItems(withIdentifiers: outcome.deleted) }
        if rootChanged {
            observer.didUpdate(rootAndTopLevelFolders(hasFixedTopLevel: hasFixedTopLevel, backendCache: &backendCache))
        }
        logger.info("working set \(remoteName, privacy: .public): \(Self.describe(scope), privacy: .public) scan, \(outcome.listedContainers) folders, \(outcome.updated.count) updated, \(outcome.deleted.count) deleted, \(firstListed.count) from first listings")
        if rootChanged {
            SyncSnapshotStore.recordReportedFixedTopLevel(hasFixedTopLevel, remoteName: remoteName)
        }
        finish(latestPin: latestPin, generation: generation, moreComing: false)
    }

    private func scan(_ scope: RemoteChangeCadence.Scope) async -> RemoteChangeScanner.Outcome? {
        switch scope {
        case .full:
            await RemoteChangeScanner.scan(remoteName: remoteName, list: listFiles)
        case .hot(let containers), .open(let containers, _):
            await RemoteChangeScanner.scan(containers: containers, remoteName: remoteName, list: listFiles)
        case .none:
            Task.isCancelled ? nil : RemoteChangeScanner.Outcome()
        }
    }

    /// The entries of folders listed for the first time since the last pass,
    /// reported so Spotlight indexes them.
    private func takeFirstListed(
        excluding updated: [NSFileProviderItem],
        backendCache: inout ParentBackendCache<NSFileProviderItemIdentifier>
    ) -> [NSFileProviderItem] {
        var reported = Set(updated.map(\.itemIdentifier))
        var items: [NSFileProviderItem] = []
        for container in SyncSnapshotStore.takeNewlyListed(remoteName: remoteName) {
            let backendType = session.backendType(for: container, cache: &backendCache)
            for record in SyncSnapshotStore.records(remoteName: remoteName, containerIdentifier: container) ?? []
            where reported.insert(NSFileProviderItemIdentifier(record.identifier)).inserted {
                items.append(FileProviderItem(
                    record: record, parentIdentifier: container, remoteName: remoteName, backendType: backendType
                ))
            }
        }
        return items
    }

    private func rootAndTopLevelFolders(
        hasFixedTopLevel: Bool, backendCache: inout ParentBackendCache<NSFileProviderItemIdentifier>
    ) -> [NSFileProviderItem] {
        let root = FileProviderItem.rootContainer(
            remoteName: remoteName, displayName: displayName, hasFixedTopLevel: hasFixedTopLevel
        )
        logger.info("working set \(remoteName, privacy: .public): root is \(root.fileSystemFlags.contains(.userWritable) ? "writable" : "read-only", privacy: .public) now")
        let backendType = session.backendType(for: .rootContainer, cache: &backendCache)
        let folders = (SyncSnapshotStore.records(remoteName: remoteName, containerIdentifier: .rootContainer) ?? [])
            .filter(\.isDir)
            .map {
                FileProviderItem(
                    record: $0, parentIdentifier: .rootContainer, remoteName: remoteName,
                    backendType: backendType, hasFixedTopLevel: hasFixedTopLevel
                )
            }
        return [root] + folders
    }

    private static func describe(_ scope: RemoteChangeCadence.Scope) -> String {
        switch scope {
        case .full: "full"
        case .hot(let folders): "hot (\(folders.count))"
        case .open(let folders, _): "open (\(folders.count))"
        case .none: "no"
        }
    }
}

/// The observer and enumerator, carried into the task that fetches kept
/// items. The system calls one enumeration at a time per enumerator.
private struct EnumerationObserverBox: @unchecked Sendable {
    let observer: any NSFileProviderEnumerationObserver
    let enumerator: WorkingSetEnumerator
}
