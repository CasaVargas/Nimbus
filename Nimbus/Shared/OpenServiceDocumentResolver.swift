import FileProvider
import Foundation
import RcloneKit

/// What the resolver reads; the extension supplies the snapshot store and
/// the daemon, tests a fake.
protocol OpenServiceDocumentSource: Sendable {
    /// Finder's view of the cloud. Throws `.serverUnreachable` while the
    /// capabilities aren't ready, after waking or launching the app, because
    /// the backend type decides everything below, the snapshot's answer included.
    func domainFS() throws -> DomainFS
    /// The record the working set kept for `path`, if the system listed its folder.
    func snapshotRecord(atPath path: String) -> SyncedItemRecord?
    /// The item at `path` from rclone, retried like any Finder read.
    func stat(_ path: String, in domainFS: DomainFS) async throws -> FileItem
}

/// Where Finder's **Open in Google ...** finds out what to open: the
/// snapshot first (instant, no network), rclone only when the snapshot can't
/// say (a Spotlight hit, a folder never listed, a record from before the
/// file ID was kept).
enum OpenServiceDocumentResolver {
    static func target(forPath path: String, source: some OpenServiceDocumentSource) async throws -> ServiceOpenTarget {
        let domainFS = try source.domainFS()
        let leaf = domainFS.router.routing(path).leaf
        let (state, fileID) = try await classification(of: path, leaf: leaf, source: source, domainFS: domainFS)
        guard let kind = state.openKind, let target = ServiceOpenTarget(kind: kind, fileID: fileID) else {
            throw CocoaError(.featureUnsupported)
        }
        return target
    }

    private static func classification(
        of path: String, leaf: MemberLeaf, source: some OpenServiceDocumentSource, domainFS: DomainFS
    ) async throws -> (state: ServiceDocumentItemState, fileID: String?) {
        if let record = source.snapshotRecord(atPath: path), record.fileID?.isEmpty == false {
            return (ServiceDocumentItemState(record: record, backendType: leaf.backendType), record.fileID)
        }
        let file = try await source.stat(path, in: domainFS)
        let state = ServiceDocumentItemState(file: file, backendType: leaf.backendType, md5Requested: leaf.requestsMD5)
        return (state, file.fileID)
    }
}
