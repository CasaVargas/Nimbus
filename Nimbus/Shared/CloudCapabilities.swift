import Foundation
import RcloneKit

/// What each cloud's service can do, as rclone reports it, shared between
/// the app (which asks rclone) and the File Provider extension (which
/// decides whether Finder offers **Copy Share Link** and whether a remote
/// with fixed top-level folders hides top-level delete/rename/add actions).
///
/// Stored as one small JSON file in the app-group container. Reads are
/// cached against the file's modification date, like `PinStore`.
final class CloudCapabilities: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var shareLinks: Bool
        var fixedTopLevel: Bool
        /// For a `combine` remote: top-level folder -> configured remote name
        /// its upstream points into. Folders targeting a local path or
        /// on-the-fly backend are omitted; nil on non-combines.
        var memberRemotes: [String: String]?
        /// For a `combine` remote: top-level folder -> full upstream target
        /// exactly as configured (`"gdrive:Work"`, `"/Volumes/x/dir"`,
        /// `":s3,provider=AWS:bucket"`, `"inner:"`). Includes local and
        /// on-the-fly targets; nil on non-combines.
        var memberTargets: [String: String]?

        init(
            shareLinks: Bool,
            fixedTopLevel: Bool = false,
            memberRemotes: [String: String]? = nil,
            memberTargets: [String: String]? = nil
        ) {
            self.shareLinks = shareLinks
            self.fixedTopLevel = fixedTopLevel
            self.memberRemotes = memberRemotes
            self.memberTargets = memberTargets
        }

        enum CodingKeys: String, CodingKey {
            case shareLinks
            case fixedTopLevel
            case memberRemotes
            case memberTargets
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            shareLinks = try container.decode(Bool.self, forKey: .shareLinks)
            fixedTopLevel = try container.decodeIfPresent(Bool.self, forKey: .fixedTopLevel) ?? false
            memberRemotes = try container.decodeIfPresent([String: String].self, forKey: .memberRemotes)
            memberTargets = try container.decodeIfPresent([String: String].self, forKey: .memberTargets)
        }

        /// Builds `memberTargets` from parsed combine upstreams. The first
        /// occurrence of a folder wins; returns nil when empty.
        static func memberTargets(from upstreams: [CombineUpstream]) -> [String: String]? {
            var mapped: [String: String] = [:]
            for upstream in upstreams where mapped[upstream.folder] == nil {
                mapped[upstream.folder] = upstream.target
            }
            return mapped.isEmpty ? nil : mapped
        }
    }

    private let url: URL
    private let lock = NSLock()
    private var cache: (modified: Date?, entries: [String: Entry])?

    init(url: URL) {
        self.url = url
    }

    static let shared: CloudCapabilities? = AppGroup.containerURL
        .map { CloudCapabilities(url: $0.appendingPathComponent("capabilities.json")) }

    func entries() -> [String: Entry] {
        // A URL caches resource values until its run loop turns, which an
        // extension's tasks may never do, so the date would go stale.
        var fresh = url
        fresh.removeAllCachedResourceValues()
        let modified = (try? fresh.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        lock.lock()
        if let cache, cache.modified == modified, modified != nil {
            lock.unlock()
            return cache.entries
        }
        lock.unlock()
        let entries = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        lock.lock()
        cache = (modified, entries)
        lock.unlock()
        return entries
    }

    func canShare(cloud: String) -> Bool {
        entries()[cloud]?.shareLinks ?? false
    }

    /// Whether Finder should offer Copy Share Link for the item at `path`
    /// (from the remote root). On a combine, the member's capability decides
    /// and a top-level folder never shares; elsewhere it's the cloud's own.
    func canShare(cloud: String, path: String) -> Bool {
        Self.canShare(cloud: cloud, path: path, entries: entries())
    }

    /// True when `cloud`'s share links are decided per member (a combine).
    func routesSharingThroughMembers(cloud: String) -> Bool {
        entries()[cloud]?.memberRemotes != nil
    }

    /// Pure decision backing `canShare(cloud:path:)`. Resolves one combine hop
    /// only (nested combines are out of scope and do not get per-member links).
    static func canShare(cloud: String, path: String, entries: [String: Entry]) -> Bool {
        guard let entry = entries[cloud] else { return false }
        guard let members = entry.memberRemotes else { return entry.shareLinks }
        guard let slash = path.firstIndex(of: "/") else { return false }
        let folder = String(path[..<slash])
        let rest = path[path.index(after: slash)...]
        guard !folder.isEmpty, !rest.isEmpty, let memberRemote = members[folder] else {
            return false
        }
        return entries[memberRemote]?.shareLinks ?? false
    }

    func hasFixedTopLevel(cloud: String) -> Bool {
        entries()[cloud]?.fixedTopLevel ?? false
    }

    /// Replaces everything: clouds that no longer exist drop out.
    func replace(with entries: [String: Entry]) throws {
        guard entries != self.entries() else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
        lock.lock()
        cache = nil
        lock.unlock()
    }
}
