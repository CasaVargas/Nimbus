import Foundation

/// The size a File Provider item reports, a file's size on disk, and how the
/// browser shows sizes, kept apart from FileProvider and SwiftUI types so the
/// rules can be unit-tested in the app's test target.
enum ItemSize {
    /// The `documentSize` of a file rclone doesn't know the size of: the
    /// smallest that isn't empty (see `documentSize(listed:downloaded:)`).
    static let unknownSizePlaceholder: Int64 = 1

    /// The real byte count rclone listed, or `nil` when rclone doesn't know it
    /// (listed as -1: Google Docs, Sheets and Slides have no size until exported,
    /// and remotes like `http` with `no_head` omit sizes).
    static func knownSize(listed: Int64) -> Int64? {
        listed >= 0 ? listed : nil
    }

    /// The `documentSize` for a file rclone listed with `listed` bytes,
    /// optionally overridden by a `downloaded` byte count from disk.
    ///
    /// Unknown sizes report `unknownSizePlaceholder` (1 byte): reporting `nil`
    /// or 0 creates a 0-byte dataless placeholder that the system materializes
    /// as an empty file even though `fetchContents` hands over the full export;
    /// passing -1 through gave placeholders a size of Int64.max, which Finder
    /// showed and which crashed Time Machine while it sized
    /// `~/Library/CloudStorage`. When a `downloaded` size is available (handed
    /// over with downloaded contents, kept after an upload, or remembered for
    /// the current content version of an unknown-size file), it wins, because
    /// `fileproviderd` records the reported size and compares it with the file
    /// on disk; a difference counts as a local edit and is uploaded.
    static func documentSize(listed: Int64, downloaded: Int64? = nil) -> Int64 {
        downloaded ?? knownSize(listed: listed) ?? unknownSizePlaceholder
    }

    /// What the browser shows where a size isn't known (and for folders).
    static let unknownSizeText = "--"

    /// "14.2 MB", or `unknownSizeText` for a size rclone doesn't know (listed
    /// as -1): showing it as "-1 byte" misleads.
    static func formatBytes(_ bytes: Int64) -> String {
        guard knownSize(listed: bytes) != nil else { return unknownSizeText }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// A listed entry's size as the browser shows it: folders have none.
    static func formatItem(size: Int64, isDir: Bool) -> String {
        isDir ? unknownSizeText : formatBytes(size)
    }

    /// The sum of the sizes rclone knows, or `nil` when it knows none: an
    /// unknown size says nothing, so it doesn't count as 0, and a total of
    /// nothing known isn't "Zero KB".
    static func totalKnownBytes(_ sizes: some Sequence<Int64>) -> Int64? {
        sizes.reduce(nil) { total, size in
            knownSize(listed: size).map { (total ?? 0) + $0 } ?? total
        }
    }

    /// `totalKnownBytes`, as text.
    static func formatTotal(_ sizes: some Sequence<Int64>) -> String {
        totalKnownBytes(sizes).map(formatBytes) ?? unknownSizeText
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
    /// A placeholder the system already has keeps its old size when re-listed
    /// unless the content version changes; stored empty copies likewise stay
    /// cached until the content version advances. History: `[1]` reset Int64.max
    /// placeholders (#173); `[2]` replaces 0-byte placeholders and copies stored
    /// empty. A marker change only reaches the system together with a
    /// `WorkingSetAnchor` format bump, because enumerators otherwise report
    /// only items whose `SyncedItemRecord` changed. Files with a known size get
    /// nothing, so their versions don't change.
    static func contentVersionSuffix(listed: Int64) -> [UInt8] {
        knownSize(listed: listed) == nil ? [2] : []
    }
}
