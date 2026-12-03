import FileProvider
import Foundation

/// The one location is on this Mac (spec, "External drives"): it isn't
/// added while Finder drives go on an external drive.
struct OneLocationOnDriveError: Error {}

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
            try await addDomain(identifier: key, displayName: key)
        }
    }

    func removeDomainKeepingEdits(_ key: String) async throws -> URL? {
        var keptAt: URL?
        for domain in try await FinderDomains.allOwn() where domain.remoteName == key {
            if let url = try await NSFileProviderManager.remove(domain, mode: .preserveDirtyUserData) {
                keptAt = url
            }
        }
        if let base = AppGroup.containerURL {
            FixedTopLevelPolicy.clearReportedState(remoteName: key, base: base)
        }
        return keptAt
    }

    /// Items the system hasn't uploaded yet (its pending set) and uploads
    /// that failed (`UploadFailureStore`).
    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting {
        var ids = UploadFailureStore.shared?.failures(domain: key) ?? []
        guard let domain = await FinderDomains.domain(for: key) else {
            return ids.isEmpty ? .none : .items(ids)
        }
        guard let manager = NSFileProviderManager(for: domain) else { return .unknown }
        let enumerator = manager.enumeratorForPendingItems()
        defer { enumerator.invalidate() }
        var page: NSFileProviderPage? = NSFileProviderPage(rawValue: Data())
        var pages = 0
        while let current = page {
            guard pages < 200 else { return .unknown }
            let (entries, next) = await enumeratePage(enumerator: enumerator, startingAt: current)
            ids.formUnion(entries.map(\.identifier))
            page = next
            pages += 1
        }
        if enumerator.isMaximumSizeReached { return .unknown }
        return ids.isEmpty ? .none : .items(ids)
    }
}
