import Foundation
import os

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
///   behaves as `.copies` so nothing changes before the app records the
///   existing clouds.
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
/// Only the app writes this file; both the File Provider extension and the
/// browser read it. Reads are cached against the file's modification date,
/// mirroring `CloudCapabilities`, so repeated lookups cost a stat rather than a
/// disk read while picking up edits immediately.
///
/// Storage and upgrade rules:
/// - A missing or undecodable file yields `.unrecorded`, which treats every
///   location as `.copies`.
/// - Once a valid file exists, an absent location defaults to `.links`, while
///   an unrecognized value for an entry falls back to `.copies` without
///   discarding the rest of the file.
/// - Only `recordExisting` creates the file. The other writes keep values they
///   don't recognize, and none replaces a file that can't be decoded.
final class GoogleDocumentModeStore: @unchecked Sendable {
    /// What the mode file holds. `modes()` treats `missing` and `unreadable`
    /// alike; the app must not take a damaged file for one not written yet.
    enum State: Equatable, Sendable {
        case missing
        case unreadable
        case loaded(GoogleDocumentModes)
    }

    private static let logger = Logger(subsystem: "app.casavargas.nimbus", category: "GoogleDocumentModes")

    private let url: URL
    private let lock = NSLock()
    /// The decoded state cached against the file's modification date.
    private var cache: (modified: Date, state: State)?

    init(url: URL) {
        self.url = url
    }

    /// The store in the shared app-group container, or `nil` when the group
    /// container isn't available (unsigned test builds).
    static let shared: GoogleDocumentModeStore? = AppGroup.containerURL.map {
        GoogleDocumentModeStore(url: $0.appendingPathComponent("google-documents.json"))
    }

    /// The current modes: `.unrecorded` unless the file is `loaded`.
    func modes() -> GoogleDocumentModes {
        guard case .loaded(let modes) = state() else { return .unrecorded }
        return modes
    }

    /// Returns the file's current state, re-reading it whenever its
    /// modification date changes.
    func state() -> State {
        guard let modified = AppGroup.modificationDate(of: url) else {
            lock.withLock { cache = nil }
            return .missing
        }
        if let cached = lock.withLock({ cache?.modified == modified ? cache?.state : nil }) {
            return cached
        }
        let state = (try? rawModes()).map { State.loaded(Self.modes(from: $0)) } ?? .unreadable
        lock.withLock { cache = (modified, state) }
        return state
    }

    /// Creates the file unless there is one: the clouds that exist by then stay
    /// on copies, and any added later gets links. If it fails, all stay on
    /// copies and the next call tries again.
    func recordExisting(_ clouds: Set<String>) {
        guard state() == .missing else { return }
        let copies = clouds.map { ($0, GoogleDocumentMode.copies.rawValue) }
        do {
            try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: copies)).write(to: url, options: .atomic)
        } catch {
            Self.logger.error("Couldn't record the existing clouds' modes: \(String(describing: error), privacy: .private)")
        }
    }

    /// Records `mode` for `location`. Throws, changing nothing, when the file
    /// is missing or can't be decoded.
    func set(_ mode: GoogleDocumentMode, for location: String) throws {
        try update { $0[location] = mode.rawValue }
    }

    /// Drops a deleted cloud's entry, so one added later under its name starts
    /// with the default. Any failure but a missing file is logged.
    func remove(_ location: String) {
        do {
            try update { $0[location] = nil }
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
            Self.logger.error("Couldn't drop a deleted cloud's mode: \(String(describing: error), privacy: .private)")
        }
    }

    private func update(_ change: (inout [String: String]) -> Void) throws {
        try lock.withLock {
            let old = try rawModes()
            var new = old
            change(&new)
            guard new != old else { return }
            try JSONEncoder().encode(new).write(to: url, options: .atomic)
            cache = nil
        }
    }

    /// The file's entries as written, unrecognized values included.
    private func rawModes() throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }

    /// The modes for the file's raw entries. Unknown mode strings map to
    /// `.copies` so a damaged or future value never switches a location to
    /// `.links` by accident while keeping the other entries intact.
    private static func modes(from raw: [String: String]) -> GoogleDocumentModes {
        GoogleDocumentModes(recorded: raw.mapValues { GoogleDocumentMode(rawValue: $0) ?? .copies })
    }
}
