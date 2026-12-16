import Foundation
import RcloneKit

/// Production-side adapter that satisfies `RcloneClientProtocol` by delegating
/// to `RcloneKit.RcloneClient`. Marked `@unchecked Sendable` because
/// `RcloneClient` itself vouches for its thread-safety (its port is only
/// mutated from MainActor during startup; HTTP calls are otherwise safe).
final class RcloneClientAdapter: RcloneClientProtocol, @unchecked Sendable {
    private let client: RcloneClient

    init(client: RcloneClient) {
        self.client = client
    }

    func download(remote: String, path: String, into directory: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let filename = (path as NSString).lastPathComponent

        // rclone operations/copyfile params:
        //   srcFs      = "remote:"            filesystem prefix (trailing colon required)
        //   srcRemote  = path                 rclone-relative path from the remote root
        //   dstFs      = directory.path + "/" local filesystem (trailing slash for rclone)
        //   dstRemote  = filename             leaf name only
        try await client.copyFileAndWait(
            srcFs: "\(remote):",
            srcRemote: path,
            dstFs: directory.path + "/",
            dstRemote: filename
        )
        return directory.appendingPathComponent(filename)
    }
}

// MARK: - DragDropCoordinator.RcloneInterface

@MainActor
extension RcloneClientAdapter: DragDropCoordinator.RcloneInterface {
    func operationsCopyFile(_ request: CopyFileRequest) async throws -> Int {
        try await client.startCopyFile(request)
    }

    func operationsMoveFile(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String
    ) async throws -> Int {
        try await client.moveFileAsync(
            srcFs: srcFs, srcRemote: srcRemote,
            dstFs: dstFs, dstRemote: dstRemote
        )
    }

    func syncCopy(_ request: SyncRequest) async throws -> Int {
        try await client.startSync(request)
    }
}

// MARK: - MacDownloader.RcloneInterface

@MainActor
extension RcloneClientAdapter: MacDownloader.RcloneInterface {
    func startSync(_ request: SyncRequest) async throws -> Int {
        try await client.startSync(request)
    }

    func jobStatus(id: Int) async throws -> Job {
        try await client.jobStatus(id: id)
    }
}

// MARK: - BrowserPaste.Rclone

/// `startSync(_:)` is shared with MacDownloader.RcloneInterface above, and
/// `startCopyFile(_:)` serves that protocol too.
@MainActor
extension RcloneClientAdapter: BrowserPaste.Rclone {
    func startCopyFile(_ request: CopyFileRequest) async throws -> Int {
        try await client.startCopyFile(request)
    }
}

// MARK: - TransferRequestStarting

/// Retry on the Transfers screen starts the kept request through here.
@MainActor
extension RcloneClientAdapter: TransferRequestStarting {
    func start(_ request: TransferRequest) async throws -> Int {
        switch request {
        case .sync(let request):
            try await client.startSync(request)
        case .copyFile(let request):
            try await client.startCopyFile(request)
        case .moveFile(let request):
            try await client.moveFileAsync(
                srcFs: request.srcFs, srcRemote: request.srcRemote,
                dstFs: request.dstFs, dstRemote: request.dstRemote
            )
        }
    }
}

// MARK: - GoogleExporter.RcloneInterface

/// `startCopyFile(_:)` is shared with the protocols above.
@MainActor
extension RcloneClientAdapter: GoogleExporter.RcloneInterface {
    func itemWithMetadata(fs: String, remote: String) async throws -> FileItem? {
        try await client.itemWithMetadata(fs: fs, remote: remote)
    }
}
