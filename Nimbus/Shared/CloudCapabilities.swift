import Foundation
import RcloneKit

/// What each cloud's service can do, as rclone reports it, shared between
/// the app (which asks rclone) and the File Provider extension (which
/// decides whether Finder offers **Copy Share Link** and whether a remote
/// with fixed top-level folders hides top-level delete/rename/add actions).
///
/// Stored as one small JSON file in the app-group container. Reads are
/// cached against the file's modification date, like `PinStore`.
///
/// The one Finder location (`OneLocation.domain`) isn't a remote, so it has no
/// stored entry: `entries()` adds one built from the saved members, as a combine
/// of the members' own remotes.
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
        /// The remote's backend type (`"drive"`, `"alias"`, `"combine"`, ...).
        var backendType: String?
        /// For an `alias` remote: its `remote` setting (`"gdrive:Base"`).
        var aliasTarget: String?
        /// For a `drive` remote: its `export_formats` setting.
        var exportFormats: String?
        /// For a `drive` remote: its legacy `formats` setting.
        var legacyFormats: String?
        /// Set by builds that write every field above (`currentSchemaVersion`);
        /// nil in a file an older build wrote. See `CapabilitiesMarker`.
        var schemaVersion: Int?

        static let currentSchemaVersion = 1

        /// Written by a build that records backend types and alias targets.
        var isMarked: Bool { schemaVersion != nil }

        init(
            shareLinks: Bool,
            fixedTopLevel: Bool = false,
            memberRemotes: [String: String]? = nil,
            memberTargets: [String: String]? = nil,
            backendType: String? = nil,
            aliasTarget: String? = nil,
            exportFormats: String? = nil,
            legacyFormats: String? = nil,
            schemaVersion: Int? = nil
        ) {
            self.shareLinks = shareLinks
            self.fixedTopLevel = fixedTopLevel
            self.memberRemotes = memberRemotes
            self.memberTargets = memberTargets
            self.backendType = backendType
            self.aliasTarget = aliasTarget
            self.exportFormats = exportFormats
            self.legacyFormats = legacyFormats
            self.schemaVersion = schemaVersion
        }

        enum CodingKeys: String, CodingKey {
            case shareLinks
            case fixedTopLevel
            case memberRemotes
            case memberTargets
            case backendType
            case aliasTarget
            case exportFormats
            case legacyFormats
            case schemaVersion
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            shareLinks = try container.decode(Bool.self, forKey: .shareLinks)
            fixedTopLevel = try container.decodeIfPresent(Bool.self, forKey: .fixedTopLevel) ?? false
            memberRemotes = try container.decodeIfPresent([String: String].self, forKey: .memberRemotes)
            memberTargets = try container.decodeIfPresent([String: String].self, forKey: .memberTargets)
            backendType = try container.decodeIfPresent(String.self, forKey: .backendType)
            aliasTarget = try container.decodeIfPresent(String.self, forKey: .aliasTarget)
            exportFormats = try container.decodeIfPresent(String.self, forKey: .exportFormats)
            legacyFormats = try container.decodeIfPresent(String.self, forKey: .legacyFormats)
            schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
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

    /// Every remote's entry, from the remotes' saved configs (one
    /// `config/dump`) plus what only an rclone call knows, keyed by remote
    /// name (a missing name is `false`). Reads only non-secret keys: `type`,
    /// an alias's `remote`, a combine's `upstreams`, a drive's
    /// `export_formats` and `formats`.
    ///
    /// The members of a combine (`memberRemotes`, `memberTargets`) are set
    /// only when `fixedTopLevel` is true and a walk from the remote's root
    /// reaches a combine: through aliases with no path, at most
    /// `CombineUpstreams.maxRootHops` hops, as `RcloneClient.combineUpstreams`
    /// walks it. An alias's members live on its target's config, so this
    /// needs the whole list.
    static func entries(
        from remotes: [Remote],
        shareLinks: [String: Bool] = [:],
        fixedTopLevel: [String: Bool] = [:]
    ) -> [String: Entry] {
        let byName = Dictionary(remotes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var entries: [String: Entry] = [:]
        for remote in remotes {
            let upstreams = fixedTopLevel[remote.name] == true ? rootUpstreams(of: remote.name, remotes: byName) : nil
            entries[remote.name] = entry(
                for: remote,
                shareLinks: shareLinks[remote.name] ?? false,
                fixedTopLevel: fixedTopLevel[remote.name] ?? false,
                upstreams: upstreams
            )
        }
        return entries
    }

    private static func entry(for remote: Remote, shareLinks: Bool, fixedTopLevel: Bool, upstreams: [CombineUpstream]?) -> Entry {
        var memberRemotes: [String: String] = [:]
        for upstream in upstreams ?? [] where memberRemotes[upstream.folder] == nil {
            memberRemotes[upstream.folder] = CombineUpstreams.remoteName(ofTarget: upstream.target)
        }
        let isDrive = remote.type == "drive"
        return Entry(
            shareLinks: shareLinks,
            fixedTopLevel: fixedTopLevel,
            memberRemotes: memberRemotes.isEmpty ? nil : memberRemotes,
            memberTargets: upstreams.flatMap(Entry.memberTargets(from:)),
            backendType: remote.type,
            aliasTarget: remote.type == "alias" ? remote.config["remote"] : nil,
            exportFormats: isDrive ? remote.config["export_formats"] : nil,
            legacyFormats: isDrive ? remote.config["formats"] : nil,
            schemaVersion: Entry.currentSchemaVersion
        )
    }

    /// `RcloneClient.combineUpstreams(fs:)` answered from saved configs.
    private static func rootUpstreams(of name: String, remotes: [String: Remote]) -> [CombineUpstream]? {
        var current = "\(name):"
        for _ in 0..<CombineUpstreams.maxRootHops {
            guard let hop = CombineUpstreams.rootHopRemote(of: current), let remote = remotes[hop] else { return nil }
            switch CombineUpstreams.rootStep(type: remote.type, remote: remote.config["remote"], upstreams: remote.config["upstreams"]) {
            case .upstreams(let upstreams): return upstreams
            case .follow(let wrapped): current = wrapped
            case .stop: return nil
            }
        }
        return nil
    }

    private let url: URL
    private let savedMembers: @Sendable () -> [String]?
    private let lock = NSLock()
    /// The file's entries, nil when it is missing or unreadable.
    private var cache: (modified: Date?, entries: [String: Entry]?)?
    /// `entries()`'s merged result, for the file date and saved members it was built from.
    private var merged: (modified: Date?, members: [String]?, entries: [String: Entry])?

    /// - Parameter savedMembers: The one location's saved members, nil when
    ///   unreadable. Injected so tests never read the app group's defaults.
    init(url: URL, savedMembers: @escaping @Sendable () -> [String]? = { nil }) {
        self.url = url
        self.savedMembers = savedMembers
    }

    static let shared: CloudCapabilities? = AppGroup.containerURL.map {
        // One defaults object for the process, not one per lookup.
        nonisolated(unsafe) let store = FinderModeStore.shared
        return CloudCapabilities(
            url: $0.appendingPathComponent("capabilities.json"),
            savedMembers: { store.savedMembers }
        )
    }

    /// `hasFixedTopLevel(cloud:)` on the shared store; without one (no app group)
    /// the one location still has its fixed top level.
    static func sharedHasFixedTopLevel(cloud: String) -> Bool {
        shared?.hasFixedTopLevel(cloud: cloud) ?? hasFixedTopLevel(cloud: cloud, entries: [:])
    }

    /// The stored entries plus the one location's, when its members can be read.
    /// It depends on the saved members, not the saved mode: the switch adds the
    /// domain before it saves the mode.
    /// Cached until the file or the saved members change, so a lookup per item
    /// costs a stat and a defaults read, not a rebuilt dictionary.
    func entries() -> [String: Entry] {
        let modified = modificationDate()
        let members = savedMembers()
        lock.lock()
        if let merged, merged.modified == modified, merged.members == members {
            lock.unlock()
            return merged.entries
        }
        lock.unlock()
        let stored = storedEntries(modified: modified)
        var entries = stored ?? [:]
        if let members {
            entries[OneLocation.domain] = Self.oneLocationEntry(members: members, stored: stored)
        }
        lock.lock()
        merged = (modified, members, entries)
        lock.unlock()
        return entries
    }

    /// A combine of the members' own remotes, deduplicated, without empty names.
    /// Marked when the stored file is a complete snapshot from a marking
    /// build: every entry marked, or an existing file with none (an empty
    /// config). A missing file (`stored` nil) or an older one leaves it unmarked.
    private static func oneLocationEntry(members: [String], stored: [String: Entry]?) -> Entry {
        let remotes = Dictionary(members.filter { !$0.isEmpty }.map { ($0, $0) }, uniquingKeysWith: { first, _ in first })
        let marked = stored.map { $0.values.allSatisfy(\.isMarked) } ?? false
        return Entry(
            shareLinks: false,
            fixedTopLevel: true,
            memberRemotes: remotes,
            memberTargets: remotes.mapValues { "\($0):" },
            backendType: "combine",
            schemaVersion: marked ? Entry.currentSchemaVersion : nil
        )
    }

    private func modificationDate() -> Date? {
        // A URL caches resource values until its run loop turns, which an
        // extension's tasks may never do, so the date would go stale.
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// The file's entries, nil when it is missing or unreadable; `modified`
    /// is its date when the caller has just read it.
    private func storedEntries(modified: Date? = nil) -> [String: Entry]? {
        let modified = modified ?? modificationDate()
        lock.lock()
        if let cache, cache.modified == modified, modified != nil {
            lock.unlock()
            return cache.entries
        }
        lock.unlock()
        let entries = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) }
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

    /// Pure decision backing `canShare(cloud:path:)`, mirroring where
    /// `ShareLinkAction` asks for the link. A routed combine's path goes through
    /// `MemberRouter` as far as it resolves; then at most one hop through an
    /// unrouted combine's `memberRemotes` (all `publicLinkLocation` follows). The
    /// remote it lands in decides.
    static func canShare(cloud: String, path: String, entries: [String: Entry]) -> Bool {
        guard let entry = entries[cloud] else { return false }
        guard let memberRemotes = entry.memberRemotes else { return entry.shareLinks }
        let routed = MemberRouter.routesMembers(of: cloud, entries: entries)
        guard var landed = routed ? routedLanding(cloud: cloud, path: path, entries: entries)
                                  : unroutedHop(path, memberRemotes: memberRemotes) else {
            return false
        }
        if routed, let innerRemotes = entries[landed.remote]?.memberRemotes {
            // `publicLinkLocation` only follows a combine given at its root.
            guard !landed.hasSubpath, let hop = unroutedHop(landed.path, memberRemotes: innerRemotes) else { return false }
            landed = hop
        }
        return entries[landed.remote]?.shareLinks ?? false
    }

    /// A remote a share link is asked of, and the path inside it.
    private struct Landing {
        let remote: String
        let path: String
        /// The target pointed into a folder of `remote`, not at its root.
        var hasSubpath = false
    }

    /// The remote a path of the routed combine `cloud` lands in.
    /// Nil for a top-level folder, an unknown folder, or a local or on-the-fly member.
    private static func routedLanding(cloud: String, path: String, entries: [String: Entry]) -> Landing? {
        guard case .member(let location) = MemberRouter(remoteName: cloud, entries: entries).routing(path).route,
              let remote = CombineUpstreams.remoteName(ofTarget: location.fs),
              let target = try? RcloneConnectionString(parsing: location.fs) else {
            return nil
        }
        return Landing(remote: remote, path: location.remote, hasSubpath: !target.path.isEmpty)
    }

    /// The member of an unrouted combine that `path` is in, and the path inside it.
    /// Nil for a top-level folder or an unknown one.
    private static func unroutedHop(_ path: String, memberRemotes: [String: String]) -> Landing? {
        guard let slash = path.firstIndex(of: "/"),
              let remote = memberRemotes[String(path[..<slash])] else {
            return nil
        }
        let rest = String(path[path.index(after: slash)...])
        return rest.isEmpty ? nil : Landing(remote: remote, path: rest)
    }

    func hasFixedTopLevel(cloud: String) -> Bool {
        Self.hasFixedTopLevel(cloud: cloud, entries: entries())
    }

    /// The one location always has a fixed top level, even when its members
    /// can't be read: its folders must never be offered for rename or delete.
    /// `entries` isn't read for it.
    static func hasFixedTopLevel(cloud: String, entries: @autoclosure () -> [String: Entry]) -> Bool {
        cloud == OneLocation.domain || (entries()[cloud]?.fixedTopLevel ?? false)
    }

    /// Replaces everything: clouds that no longer exist drop out. Compares with
    /// the file, not `entries()`, so the one location's entry never causes a write.
    /// A missing file is always written, even as `{}`: an empty config is then
    /// a complete snapshot (`CapabilitiesMarker`).
    func replace(with entries: [String: Entry]) throws {
        guard entries != storedEntries() else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
        lock.lock()
        cache = nil
        merged = nil
        lock.unlock()
    }
}

/// Whether the stored capabilities can describe a domain's remotes: backend
/// types and alias targets, which Finder needs before it builds an fs string
/// that depends on them.
enum CapabilitiesMarker {
    /// True when the domain's own entry carries the schema marker. One entry
    /// is enough: the app builds every entry from one `config/dump` and writes
    /// them together, so a marked entry means the whole file is a complete
    /// snapshot. A member or alias target missing from it was deleted (known
    /// absent), not "not ready".
    static func isReady(entries: [String: CloudCapabilities.Entry], remoteName: String) -> Bool {
        entries[remoteName]?.isMarked ?? false
    }

    /// The log line for a domain whose capabilities aren't ready.
    static func notReadyMessage(remoteName: String) -> String {
        "capabilities not ready for \(remoteName): waking or opening Nimbus; " + olderBuildHint
    }

    /// The log line for the working set, which doesn't wake the app: it
    /// waits until the app records the capabilities.
    static func waitingMessage(remoteName: String) -> String {
        "capabilities not ready for \(remoteName): waiting for Nimbus to record them; " + olderBuildHint
    }

    private static let olderBuildHint = "if Nimbus is already running it may be an older build, quit and reopen it"

    /// Runs `body`; when it throws (the capabilities aren't ready), logs
    /// `notReadyMessage` once, calls `wake`, and rethrows.
    static func wakingWhenNotReady<T>(
        remoteName: String,
        wake: () -> Void,
        log: (String) -> Void,
        _ body: () throws -> T
    ) rethrows -> T {
        do {
            return try body()
        } catch {
            log(notReadyMessage(remoteName: remoteName))
            wake()
            throw error
        }
    }
}
