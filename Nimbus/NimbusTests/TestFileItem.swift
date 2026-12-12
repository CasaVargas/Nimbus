import Foundation
import RcloneKit

/// A listed file (or folder) at `path` for tests that only care about where it is.
func makeTestFileItem(_ path: String, isDir: Bool = false) -> FileItem {
    FileItem(
        path: path, name: (path as NSString).lastPathComponent, size: isDir ? -1 : 1, mimeType: "text/plain",
        modTime: nil, isDir: isDir, fileID: nil, qualifiedRemotePath: "r:\(path)"
    )
}
