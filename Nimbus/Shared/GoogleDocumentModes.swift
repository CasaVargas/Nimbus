import Foundation

/// How a Finder location presents Google documents (Docs, Sheets, Slides,
/// Drawings, Forms, Sites, My Maps).
///
/// - `copies`: read-only exported files (`.docx`, `.xlsx`, ...), with link
///   exports only for types that have no file export.
/// - `links`: every Google document listed as a read-only `.webloc` link that
///   opens in the browser.
enum GoogleDocumentMode: String, Codable, Sendable {
    case copies
    case links
}

/// A snapshot of each Finder location's Google document mode, keyed by cloud
/// name.
///
/// Follows two upgrade rules:
/// - Until the mode file has been written (`recorded == nil`), every location
///   behaves as `.copies` so nothing changes before the app records existing
///   Drive locations.
/// - Once the file exists (`recorded != nil`), any location without an entry
///   defaults to `.links`.
struct GoogleDocumentModes: Equatable, Sendable {
    /// Stored modes per cloud name, or `nil` when no valid mode file has been
    /// recorded yet.
    let recorded: [String: GoogleDocumentMode]?

    /// State used when the mode file is missing or cannot be decoded: every
    /// location stays on `.copies`.
    static let unrecorded = GoogleDocumentModes(recorded: nil)

    init(recorded: [String: GoogleDocumentMode]?) {
        self.recorded = recorded
    }

    /// Returns the mode for `location`: `.copies` while unrecorded, otherwise
    /// the stored entry or `.links` when the location isn't listed.
    func mode(for location: String) -> GoogleDocumentMode {
        guard let recorded else { return .copies }
        return recorded[location] ?? .links
    }
}

/// Reads each Finder location's Google document mode from a small JSON file
/// (`google-documents.json`) in the app-group container, mapping cloud name to
/// `"copies"` or `"links"`.
///
/// The app writes this file (starting in 2c) once capabilities are recorded;
/// both the File Provider extension and the browser read it. Reads are cached
/// against the file's modification date, mirroring `CloudCapabilities`, so
/// repeated lookups cost a stat rather than a disk read while picking up edits
/// immediately.
///
/// Storage and upgrade rules:
/// - A missing or undecodable file yields `.unrecorded`, which treats every
///   location as `.copies`.
/// - Once a valid file exists, an absent location defaults to `.links`, while
///   an unrecognized value for an entry falls back to `.copies` without
///   discarding the rest of the file.
final class GoogleDocumentModeStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    /// The decoded snapshot cached against the file's modification date.
    private var cache: (modified: Date, modes: GoogleDocumentModes)?

    init(url: URL) {
        self.url = url
    }

    /// The store in the shared app-group container, or `nil` when the group
    /// container isn't available (unsigned test builds).
    static let shared: GoogleDocumentModeStore? = AppGroup.containerURL.map {
        GoogleDocumentModeStore(url: $0.appendingPathComponent("google-documents.json"))
    }

    /// Returns the current modes snapshot, re-reading the file whenever its
    /// modification date changes.
    func modes() -> GoogleDocumentModes {
        guard let modified = AppGroup.modificationDate(of: url) else {
            lock.withLock { cache = nil }
            return .unrecorded
        }
        if let cached = lock.withLock({ cache?.modified == modified ? cache?.modes : nil }) {
            return cached
        }
        let decoded = Self.decode(try? Data(contentsOf: url))
        lock.withLock { cache = (modified, decoded) }
        return decoded
    }

    /// Decodes a raw JSON object (`[String: String]`) into modes. Unknown mode
    /// strings map to `.copies` so a damaged or future value never switches a
    /// location to `.links` by accident while keeping the other entries intact.
    private static func decode(_ data: Data?) -> GoogleDocumentModes {
        guard let data,
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return .unrecorded
        }
        let mapped = raw.mapValues { GoogleDocumentMode(rawValue: $0) ?? .copies }
        return GoogleDocumentModes(recorded: mapped)
    }
}
