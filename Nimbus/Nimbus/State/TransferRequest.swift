import Foundation
import RcloneKit

/// One `operations/movefile` job: a single file moved inside a cloud.
struct MoveFileRequest: Equatable, Sendable {
    var srcFs: String
    var srcRemote: String
    var dstFs: String
    var dstRemote: String
}

/// The rclone call a transfer was started with. Kept in memory only, so a
/// failed or cancelled transfer from this session can be started again
/// (Retry) with the same source, destination and options. History rows
/// loaded after a relaunch don't have one.
enum TransferRequest: Equatable, Sendable {
    /// `sync/copy` or `sync/sync`: a folder, with its existing-file rule,
    /// removal limit, versions folder and filters.
    case sync(SyncRequest)
    /// `operations/copyfile`: one file.
    case copyFile(CopyFileRequest)
    /// `operations/movefile`: one file.
    case moveFile(MoveFileRequest)

    /// True when the request writes one file rather than a folder.
    var isSingleFile: Bool {
        switch self {
        case .sync: false
        case .copyFile, .moveFile: true
        }
    }
}

/// Starts a `TransferRequest` and returns rclone's job id. A protocol so
/// Retry can be tested without a daemon.
@MainActor
protocol TransferRequestStarting: AnyObject {
    func start(_ request: TransferRequest) async throws -> Int
}

/// Where a finished transfer put its files, for Show Destination.
enum TransferDestination: Equatable {
    /// A folder in a cloud; `item` is the name to select in it when the
    /// destination is a single item rather than the folder itself.
    case cloud(remote: String, folder: String, item: String?)
    /// A path on this Mac.
    case local(path: String)

    /// The router request that opens the browser here. nil on this Mac.
    var route: AppRouter.Route? {
        guard case .cloud(let remote, let folder, let item) = self else { return nil }
        return .browse(cloud: remote, path: folder, select: item)
    }

    /// Parses the transfer's `dstFs` ("remote:path" for a cloud, an absolute
    /// path on this Mac). A file transfer opens its folder and selects the
    /// file; a folder transfer opens the folder. A history row doesn't know
    /// which it wrote unless the operation says so (a sync is a folder, a
    /// move is one file), so it opens the parent and selects the item.
    static func of(_ transfer: Transfer) -> TransferDestination? {
        let fs = transfer.dstFs
        if fs.hasPrefix("/") { return .local(path: fs) }
        guard let colon = fs.firstIndex(of: ":") else { return nil }
        let remote = String(fs[..<colon])
        guard !remote.isEmpty else { return nil }
        let path = fs[fs.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let opensFolder: Bool
        if let request = transfer.request {
            opensFolder = !request.isSingleFile
        } else {
            opensFolder = transfer.operation == .sync
        }
        if opensFolder || path.isEmpty {
            return .cloud(remote: remote, folder: path, item: nil)
        }
        let folder = (path as NSString).deletingLastPathComponent
        let item = (path as NSString).lastPathComponent
        return .cloud(remote: remote, folder: folder, item: item)
    }
}
