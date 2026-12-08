import FileProvider
import Foundation
import RcloneKit
import os

/// Whether a folder's live listing differs from the baseline the system last saw.
enum FolderStaleness {
    /// True when `live` has an entry `snapshot` lacks, or one whose version
    /// (kind, size, modtime) changed. Entries only in `snapshot` (already
    /// deleted remotely) don't count: removing them loses nothing. Mac junk is
    /// skipped, as the snapshot never holds it.
    static func hasNewOrChangedEntries(live: [FileItem], snapshot: [SyncedItemRecord], remoteName: String) -> Bool {
        let known = Dictionary(snapshot.map { ($0.identifier, $0) }, uniquingKeysWith: { _, last in last })
        for file in live where !MacJunk.isJunk(file.name) {
            guard let record = known["\(remoteName):\(file.path)"] else { return true }
            if record.isDir != file.isDir
                || record.size != file.size
                || record.modTime != file.modTime?.timeIntervalSince1970 {
                return true
            }
        }
        return false
    }
}

/// A delete `DeleteGate` refused: the server changed, or the item is a
/// service document (or a folder holding one) that can't safely go to the
/// trash. `item` is the server's current version, which `deleteItem` hands
/// back with `fileProviderErrorForRejectedDeletion(of:)` so the system
/// restores it instead of retrying the delete (#307).
struct DeleteRejected: Error {
    let item: FileItem
}

/// The version gate in front of `deleteItem`: looks the item up, rejects the
/// delete when the server changed since the system's base version, and only
/// then calls `deleteFile` or `purge`. Service documents (Google Docs, Sheets
/// and the like) and folders that hold one never reach `deleteFile` or
/// `purge` unless the document can safely go to the trash.
enum DeleteGate {
    /// - Files: the base content version must equal the server's.
    /// - Folders: a live listing is compared with `snapshot` (the stored
    ///   listing of that container). Without a snapshot, the folder's
    ///   modtime-based version is compared with the base instead. The check is
    ///   shallow: a change deeper inside the folder is not seen.
    /// - A `beforeFirstSync` base skips the check; a missing item succeeds.
    ///
    /// Throws `DeleteRejected` with the server's item on a mismatch, before
    /// any delete call, and when it refuses to delete a service document or
    /// a folder that holds one.
    static func run(
        domainFS: DomainFS,
        path: String,
        baseContentVersion: Data,
        snapshot: @Sendable () -> [SyncedItemRecord]?,
        serviceDocuments: ServiceDocumentDeletion,
        deleteFile: @Sendable (MemberLocation) async throws -> Void,
        purge: @Sendable (MemberLocation) async throws -> Void
    ) async throws {
        guard let item = try await domainFS.item(path) else { return }
        let leaf = domainFS.router.routing(path).leaf
        let isDocument = leaf.isServiceDocument(item)
        let baseIsBeforeFirstSync = baseContentVersion == NSFileProviderItemVersion.beforeFirstSyncComponent
        if !baseIsBeforeFirstSync {
            let stale: Bool
            if item.isDir, let records = snapshot() {
                let live = try await domainFS.list(path)
                stale = FolderStaleness.hasNewOrChangedEntries(
                    live: live, snapshot: records, remoteName: domainFS.remoteName)
            } else {
                let serverVersion = item.contentVersion
                stale = DeleteConflict.decide(
                    baseContentVersion: baseContentVersion,
                    baseIsBeforeFirstSync: false,
                    serverContentVersion: serverVersion
                ) == .reject
            }
            if stale { throw DeleteRejected(item: item) }
        }
        if isDocument {
            try await trash(
                document: item, at: path, backendType: leaf.backendType,
                domainFS: domainFS, deleteFile: deleteFile)
            return
        }
        if item.isDir {
            guard try await folderNeedsPurge(
                item, at: path, backendType: leaf.backendType, domainFS: domainFS, serviceDocuments: serviceDocuments
            ) else { return }
            try await purge(domainFS.location(path))
        } else {
            try await deleteFile(domainFS.location(path))
        }
    }

    /// Deletes a service document to the trash, whatever the user's
    /// `use_trash`. Without a resolved backend there was no Drive override, so
    /// nothing is deleted.
    private static func trash(
        document: FileItem,
        at path: String,
        backendType: String?,
        domainFS: DomainFS,
        deleteFile: @Sendable (MemberLocation) async throws -> Void
    ) async throws {
        guard ServiceDocumentPolicy.canDeleteServiceDocuments(backendType: backendType) else {
            throw DeleteRejected(item: document)
        }
        let location = try ServiceDocumentRemoval.trashLocation(domainFS: domainFS, path: path)
        do {
            try await deleteFile(location)
        } catch {
            switch ServiceDocumentRemoval.outcome(of: error) {
            case .alreadyGone: return
            case .refused: throw DeleteRejected(item: document)
            case .transient: throw error
            case .cancelled: throw CancellationError()
            }
        }
    }

    /// Whether `folder` still needs its purge: false when the scan finds it
    /// gone (a success with nothing to purge). Throws the rejection when a
    /// document is in it, or the folder can't be checked.
    private static func folderNeedsPurge(
        _ folder: FileItem,
        at path: String,
        backendType: String?,
        domainFS: DomainFS,
        serviceDocuments: ServiceDocumentDeletion
    ) async throws -> Bool {
        guard ServiceDocumentPolicy.canHoldServiceDocuments(backendType: backendType),
              !serviceDocuments.scanOnce.isClean else { return true }
        switch try await ServiceDocumentScan.check(domainFS: domainFS, path: path) {
        case .clean:
            serviceDocuments.scanOnce.recordClean()
            return true
        case .blocked(let reason):
            serviceDocuments.onBlocked(reason)
            throw DeleteRejected(item: folder)
        case .gone:
            return false
        }
    }
}

/// Remembers, within one `deleteItem` call, that the folder's scan found no
/// service document, so an in-call retry of the delete (a purge job lost after
/// a clean scan, say) doesn't list the folder again.
final class FolderScanOnce: Sendable {
    private let clean = OSAllocatedUnfairLock(initialState: false)

    var isClean: Bool { clean.withLock { $0 } }

    func recordClean() { clean.withLock { $0 = true } }
}

/// What `DeleteGate` keeps across one `deleteItem` call's retries, and how it
/// tells the caller why a folder holding a service document was refused.
struct ServiceDocumentDeletion: Sendable {
    /// Called when a folder scan blocks a delete, for the caller's log.
    let onBlocked: @Sendable (ServiceDocumentScan.Reason) -> Void
    let scanOnce: FolderScanOnce

    init(
        onBlocked: @escaping @Sendable (ServiceDocumentScan.Reason) -> Void = { _ in },
        scanOnce: FolderScanOnce
    ) {
        self.onBlocked = onBlocked
        self.scanOnce = scanOnce
    }
}
