import Foundation

/// The size a File Provider item reports, and a file's size on disk, kept
/// apart from FileProvider types so the rules can be unit-tested in the app's
/// test target.
enum ItemSize {
    /// The real byte count rclone listed, or `nil` when rclone doesn't know it
    /// (listed as -1: Google Docs, Sheets and Slides have no size until exported,
    /// and remotes like `http` with `no_head` omit sizes).
    static func knownSize(listed: Int64) -> Int64? {
        listed >= 0 ? listed : nil
    }

    /// The `documentSize` for a file rclone listed with `listed` bytes,
    /// optionally overridden by a `downloaded` byte count from disk.
    ///
    /// rclone lists a size it doesn't know as -1. Passed on, the system
    /// gave the placeholder a size of Int64.max, which Finder showed and
    /// which crashed Time Machine while it sized `~/Library/CloudStorage`.
    /// `nil` is the API's "size unknown". When a `downloaded` size is
    /// available (handed over with downloaded contents, kept after an upload,
    /// or remembered for the current content version of an unknown-size
    /// file), it wins, because `fileproviderd` records the reported size and
    /// compares it with the file on disk; a difference counts as a local edit
    /// and is uploaded.
    static func documentSize(listed: Int64, downloaded: Int64? = nil) -> Int64? {
        downloaded ?? knownSize(listed: listed)
    }

    /// The size of the file at `url`. An empty file is a real size of 0.
    static func onDisk(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url])
        }
        return size.int64Value
    }

    /// Bytes appended to a file's content version.
    ///
    /// A placeholder the system already has keeps its Int64.max size when
    /// it's re-listed with an unknown size: the size only changes along with
    /// the content version. The marker changes that version once for these
    /// files (a downloaded one downloads again, a placeholder is rebuilt
    /// with no size), and stays for as long as the size is unknown. Files
    /// with a known size get nothing, so their versions don't change.
    static func contentVersionSuffix(listed: Int64) -> [UInt8] {
        knownSize(listed: listed) == nil ? [1] : []
    }
}
