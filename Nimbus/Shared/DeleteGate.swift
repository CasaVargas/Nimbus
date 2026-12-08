import FileProvider
import Foundation
import RcloneKit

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

/// A delete `DeleteGate` refused because the server changed. `item` is the
/// server's current version, which `deleteItem` hands back with
/// `fileProviderErrorForRejectedDeletion(of:)` so the system restores it
/// instead of retrying the delete (#307).
struct DeleteRejected: Error {
    let item: FileItem
}

/// The version gate in front of `deleteItem`: looks the item up, rejects the
/// delete when the server changed since the system's base version, and only
/// then calls `deleteFile` or `purge`.
enum DeleteGate {
    /// - Files: the base content version must equal the server's.
    /// - Folders: a live listing is compared with `snapshot` (the stored
    ///   listing of that container). Without a snapshot, the folder's
    ///   modtime-based version is compared with the base instead. The check is
    ///   shallow: a change deeper inside the folder is not seen.
    /// - A `beforeFirstSync` base skips the check; a missing item succeeds.
    ///
    /// Throws `DeleteRejected` with the server's item on a mismatch, before
    /// any delete call.
    static func run(
        domainFS: DomainFS,
        path: String,
        baseContentVersion: Data,
        snapshot: @Sendable () -> [SyncedItemRecord]?,
        deleteFile: @Sendable (MemberLocation) async throws -> Void,
        purge: @Sendable (MemberLocation) async throws -> Void
    ) async throws {
        guard let item = try await domainFS.item(path) else { return }
        let baseIsBeforeFirstSync = baseContentVersion == NSFileProviderItemVersion.beforeFirstSyncComponent
        if !baseIsBeforeFirstSync {
            let stale: Bool
            if item.isDir, let records = snapshot() {
                let live = try await domainFS.list(path)
                stale = FolderStaleness.hasNewOrChangedEntries(
                    live: live, snapshot: records, remoteName: domainFS.remoteName)
            } else {
                let serverVersion = ItemVersionBytes.content(
                    seconds: item.modTime?.timeIntervalSince1970, size: item.size, isDir: item.isDir)
                stale = DeleteConflict.decide(
                    baseContentVersion: baseContentVersion,
                    baseIsBeforeFirstSync: false,
                    serverContentVersion: serverVersion
                ) == .reject
            }
            if stale { throw DeleteRejected(item: item) }
        }
        let loc = try domainFS.location(path)
        if item.isDir {
            try await purge(loc)
        } else {
            try await deleteFile(loc)
        }
    }
}
