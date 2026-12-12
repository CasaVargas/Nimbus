import Foundation

/// Test seam for the subset of `RcloneClient` functionality that
/// `QuickLookHost` needs. Production code uses `RcloneClientAdapter`; tests
/// substitute a stub.
protocol RcloneClientProtocol: AnyObject, Sendable {
    /// Copies the remote file at `remote:path` into `directory`, named after
    /// the path's last component, and returns that URL.
    func download(remote: String, path: String, into directory: URL) async throws -> URL
}

extension RcloneClientProtocol {
    /// Downloads the remote file at `remote:path` to a temporary local file
    /// and returns the URL. The caller is responsible for deleting both the
    /// returned file and its parent temp directory when finished.
    func downloadToTemp(remote: String, path: String) async throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nimbus-quicklook-\(UUID().uuidString)")
        return try await download(remote: remote, path: path, into: tempDir)
    }
}
