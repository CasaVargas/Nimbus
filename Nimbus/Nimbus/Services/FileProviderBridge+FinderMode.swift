import FileProvider
import Foundation

/// The one location is on this Mac (spec, "External drives"): it isn't
/// added while Finder drives go on an external drive.
struct OneLocationOnDriveError: Error {}

/// Show in Finder turned off for a folder of the one location while edits in
/// it are waiting to upload (spec, "Members").
struct OneLocationEditsWaiting: LocalizedError {
    let cloud: String

    var errorDescription: String? {
        String(localized: "Changes in \(cloud) haven't been uploaded yet. Try again once they're uploaded.",
               comment: "Error when taking a cloud out of Finder while Combine clouds into one Finder location is on. The text is the cloud's name.")
    }
}

/// Show in Finder for a cloud while the one location is on (#244).
extension FileProviderBridge {
    /// Whether showing `name` makes it a folder of the one location.
    func joinsOneLocation(_ name: String, store: FinderModeStore = .shared) -> Bool {
        FinderModeSwitch.joinsOneLocation(name, combine: store.combine, members: store.members,
                                          assigned: Set(DriveAssignments.all().keys))
    }

    func isOneLocationMember(_ name: String, store: FinderModeStore = .shared) -> Bool {
        store.combine && store.members.contains(name)
    }

    /// Its own pins join the one location, then a reconcile plans its folder.
    func showInOneLocation(_ name: String) {
        if let pins = PinStore.shared {
            try? OneLocationPins.copyIntoOneLocation(members: [name], store: pins)
        }
        NotificationCenter.default.post(name: .nimbusRemotesChanged, object: nil)
    }

    /// Refuses while the folder has edits waiting; otherwise a reconcile
    /// drops it. Its pins stay in the one location (spec, "Pins").
    func hideFromOneLocation(_ name: String) async throws {
        let waiting = await waitingEdits(in: OneLocation.domain)
        guard !FinderModeSwitch.editsWaiting(in: name, oneLocation: waiting) else {
            throw OneLocationEditsWaiting(cloud: name)
        }
        NotificationCenter.default.post(name: .nimbusRemotesChanged, object: nil)
    }
}

extension FileProviderBridge: CloudHidingHost {}

extension FileProviderBridge: FinderModeHost {
    func registeredDomains() async throws -> Set<String> {
        Set(try await FinderDomains.allOwn().map(\.remoteName))
    }

    func addDomain(_ key: String) async throws {
        if key == OneLocation.domain {
            guard ExternalStorage.configuredVolume() == nil else { throw OneLocationOnDriveError() }
            let shown = (try? await FinderDomains.allOwn().map(\.displayName)) ?? []
            _ = try await registerDomain(identifier: key, displayName: FinderModePlanner.displayName(taken: shown))
        } else {
            try await addOwnDomain(identifier: key, displayName: key)
        }
    }

    func removeDomainKeepingEdits(_ key: String) async throws -> URL? {
        var keptAt: URL?
        for domain in try await FinderDomains.allOwn() where domain.remoteName == key {
            let url = try await NSFileProviderManager.remove(domain, mode: .preserveDirtyUserData)
            if let kept = FinderModeSwitch.keptEdits(at: url) { keptAt = kept }
        }
        if let base = AppGroup.containerURL {
            FixedTopLevelPolicy.clearReportedState(remoteName: key, base: base)
        }
        return keptAt
    }

    /// Uploads running now (`UploadsInProgress`), uploads that failed
    /// (`UploadFailureStore`), and items in the system's pending set. The
    /// pending set alone misses new files (#269). `.unknown` when macOS can't
    /// say, except when listing a disconnected domain fails: it can't upload.
    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting {
        var ids = UploadFailureStore.shared?.failures(domain: key) ?? []
        if let container = AppGroup.containerURL {
            ids.formUnion(UploadsInProgress.running(domain: key, in: container))
        }
        guard let domains = try? await FinderDomains.own() else { return .unknown }
        guard let domain = domains.first(where: { $0.remoteName == key }) else {
            return ids.isEmpty ? .none : .items(ids)
        }
        guard let manager = NSFileProviderManager(for: domain) else { return .unknown }
        let enumerator = manager.enumeratorForPendingItems()
        defer { enumerator.invalidate() }
        var page: NSFileProviderPage? = NSFileProviderPage(rawValue: Data())
        var pages = 0
        while let current = page {
            guard pages < 200 else { return .unknown }
            let (entries, next, error) = await enumeratePage(enumerator: enumerator, startingAt: current)
            if error != nil, !domain.isDisconnected { return .unknown }
            ids.formUnion(entries.map(\.identifier))
            page = next
            pages += 1
        }
        if enumerator.isMaximumSizeReached { return .unknown }
        return ids.isEmpty ? .none : .items(ids)
    }
}
