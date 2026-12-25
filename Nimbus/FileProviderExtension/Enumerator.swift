import FileProvider
import RcloneKit
import os

private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
}

final class FileProviderEnumerator: NSObject, NSFileProviderEnumerator {
    private let containerIdentifier: NSFileProviderItemIdentifier
    private let rclone: RcloneClient
    private let domain: NSFileProviderDomain
    private let logger = Logger(subsystem: "app.casavargas.nimbus.FileProvider", category: "enumerator")

    init(
        containerIdentifier: NSFileProviderItemIdentifier,
        rclone: RcloneClient,
        domain: NSFileProviderDomain
    ) {
        self.containerIdentifier = containerIdentifier
        self.rclone = rclone
        self.domain = domain
    }

    func invalidate() {}

    func enumerateItems(
        for observer: any NSFileProviderEnumerationObserver,
        startingAt page: NSFileProviderPage
    ) {
        let remoteName = domain.remoteName
        let remotePath = extractPath()
        let parentId = containerIdentifier
        let rclone = self.rclone
        let logger = self.logger
        let offset = Self.offset(from: page)
        // rclone's `operations/list` has no paging, so each page re-lists
        // the whole folder: pages are as large as the system allows
        // (`EnumerationPageSize`), which is usually one page per folder.
        let suggestedPageSize = observer.suggestedPageSize
        let pageSize = EnumerationPageSize.size(suggested: suggestedPageSize)
        let boxedDomain = UncheckedBox(value: self.domain)
        // The system listing a folder makes it hot (#76).
        HotFolderStore.touch(remoteName: remoteName, container: parentId, listed: true)

        let boxedObserver = UncheckedBox(value: observer)
        Task { @Sendable in
            let started = Date()
            do {
                let domainFS = try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
                let (files, leaf) = try await FileProviderRetry.withReadRetry(
                    rclone: rclone,
                    logger: logger,
                    operation: "enumerateItems(\(remoteName):\(remotePath))"
                ) {
                    try await domainFS.listWithLeaf(remotePath)
                }

                let records = SyncSnapshotStore.buildRecords(
                    from: files,
                    parentIdentifier: parentId,
                    remoteName: remoteName,
                    leaf: leaf
                )
                // Seed the change-tracking baseline from this full listing so
                // the next `enumerateChanges` call has something real to diff
                // against instead of treating every item as newly added.
                let firstListing = SyncSnapshotStore.seed(
                    remoteName: remoteName, containerIdentifier: parentId, current: records
                )

                let start = min(max(offset, 0), records.count)
                let end = start + min(pageSize, records.count - start)
                let pageItems = records[start..<end].map(\.item)

                boxedObserver.value.didEnumerate(pageItems)
                if end < records.count {
                    boxedObserver.value.finishEnumerating(upTo: Self.page(for: end))
                } else {
                    boxedObserver.value.finishEnumerating(upTo: nil)
                }
                let suggested = suggestedPageSize.map(String.init) ?? "none"
                logger.info("enumerateItems \(remoteName, privacy: .public): items \(start)..<\(end) of \(records.count) in \(String(format: "%.2f", Date().timeIntervalSince(started)), privacy: .public) s (page size \(pageSize), suggested \(suggested, privacy: .public))")
                // Spotlight indexes only what the working set reports: hand
                // a first listing to it (see `NewlyListedLog`).
                if firstListing, !records.isEmpty {
                    SyncSnapshotStore.markNewlyListed(remoteName: remoteName, containerIdentifier: parentId)
                    if let manager = NSFileProviderManager(for: boxedDomain.value) {
                        do {
                            try await manager.signalEnumerator(for: .workingSet)
                        } catch {
                            logger.info("signalEnumerator(workingSet) after a first listing failed: \(String(describing: error), privacy: .public)")
                        }
                    }
                }
            } catch DomainFSRefusal.unknownFolder {
                logger.error("enumerateItems unknown folder for \(remoteName):\(remotePath)")
                boxedObserver.value.finishEnumeratingWithError(NSFileProviderError(.noSuchItem))
            } catch DomainFSRefusal.membersUnavailable {
                logger.error("enumerateItems: the one location's members are unavailable")
                boxedObserver.value.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
            } catch {
                logger.error("enumerateItems exhausted retries for \(remoteName):\(remotePath): \(String(describing: error))")
                boxedObserver.value.finishEnumeratingWithError(error)
            }
        }
    }

    func enumerateChanges(
        for observer: any NSFileProviderChangeObserver,
        from syncAnchor: NSFileProviderSyncAnchor
    ) {
        let remoteName = domain.remoteName
        let remotePath = extractPath()
        let parentId = containerIdentifier
        let rclone = self.rclone
        let logger = self.logger

        let boxedObserver = UncheckedBox(value: observer)
        Task { @Sendable in
            do {
                let domainFS = try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
                let (files, leaf) = try await FileProviderRetry.withReadRetry(
                    rclone: rclone,
                    logger: logger,
                    operation: "enumerateChanges(\(remoteName):\(remotePath))"
                ) {
                    try await domainFS.listWithLeaf(remotePath)
                }

                let records = SyncSnapshotStore.buildRecords(
                    from: files,
                    parentIdentifier: parentId,
                    remoteName: remoteName,
                    leaf: leaf
                )
                let (diff, anchor) = SyncSnapshotStore.diffAndPersist(
                    remoteName: remoteName,
                    containerIdentifier: parentId,
                    current: records
                )

                if !diff.updated.isEmpty {
                    boxedObserver.value.didUpdate(diff.updated)
                }
                if !diff.deletedIdentifiers.isEmpty {
                    try? DownloadedSizeStore.shared?.removed(
                        diff.deletedIdentifiers.map(\.rawValue),
                        domain: remoteName
                    )
                    boxedObserver.value.didDeleteItems(withIdentifiers: diff.deletedIdentifiers)
                }

                boxedObserver.value.finishEnumeratingChanges(upTo: anchor, moreComing: false)
            } catch DomainFSRefusal.unknownFolder {
                logger.error("enumerateChanges unknown folder for \(remoteName):\(remotePath)")
                boxedObserver.value.finishEnumeratingWithError(NSFileProviderError(.noSuchItem))
            } catch DomainFSRefusal.membersUnavailable {
                logger.error("enumerateChanges: the one location's members are unavailable")
                boxedObserver.value.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
            } catch {
                logger.error("enumerateChanges failed for \(remoteName):\(remotePath): \(String(describing: error))")
                boxedObserver.value.finishEnumeratingWithError(error)
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        let remoteName = domain.remoteName
        completionHandler(SyncSnapshotStore.currentAnchor(remoteName: remoteName, containerIdentifier: containerIdentifier))
    }

    private func extractPath() -> String {
        let raw = containerIdentifier.rawValue
        let remoteName = domain.remoteName
        let prefix = "\(remoteName):"
        if raw.hasPrefix(prefix) {
            return String(raw.dropFirst(prefix.count))
        }
        if containerIdentifier == .rootContainer {
            return ""
        }
        return raw
    }

    // MARK: - Client-side paging

    private static func offset(from page: NSFileProviderPage) -> Int {
        let raw = page.rawValue
        guard raw.count == MemoryLayout<Int>.size else { return 0 }
        return raw.withUnsafeBytes { $0.load(as: Int.self) }
    }

    private static func page(for offset: Int) -> NSFileProviderPage {
        NSFileProviderPage(withUnsafeBytes(of: offset) { Data($0) })
    }
}
