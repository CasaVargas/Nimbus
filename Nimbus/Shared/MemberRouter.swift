import Foundation
import RcloneKit

/// An rclone filesystem and relative path that a domain path routes to.
struct MemberLocation: Equatable, Sendable {
    /// rclone fs string (`"gdrive:Work"`, `"gdrive:"`, `"/Volumes/x/p"`, `":s3,provider=AWS:bucket"`,
    /// or `"<remoteName>:"` when not routed).
    let fs: String
    /// Path inside `fs`, or `""` for its root.
    let remote: String
    /// Domain path of `fs`'s root (`"docs"`, `"outer/inner"`, or `""` when not routed).
    let prefix: String

    /// `fs` and `remote` joined as a single fs string embedding the path (for `sync/move`).
    var qualified: String {
        Self.joinFs(fs, remote)
    }

    /// Maps a path returned by rclone relative to `fs` back to the domain's path namespace.
    func domainPath(_ pathInFs: String) -> String {
        guard !prefix.isEmpty else { return pathInFs }
        guard !pathInFs.isEmpty else { return prefix }
        return "\(prefix)/\(pathInFs)"
    }

    static func joinFs(_ fs: String, _ remote: String) -> String {
        guard !remote.isEmpty else { return fs }
        if fs.hasSuffix(":") || fs.hasSuffix("/") {
            return fs + remote
        }
        return "\(fs)/\(remote)"
    }
}

/// Where a domain path lands when routed through a combine's published members.
enum MemberRoute: Equatable, Sendable {
    /// Not routed (not a combine, or no published `memberTargets`).
    case whole(MemberLocation)
    /// The root (`""`) of a routed combine.
    case root
    /// A known top-level folder of a routed combine (or of a nested combine).
    case topLevel(folder: String)
    /// A path inside a routed combine's member.
    case member(MemberLocation)
    /// A path whose folder isn't a member of the combine.
    case unknownFolder
}

/// How to list the contents of a directory path on a domain.
enum MemberListingTarget: Equatable, Sendable {
    /// A combine root (top-level or nested): synthesize these child folders under `prefix`
    /// without calling rclone.
    case virtualFolders(prefix: String, folders: [String])
    /// List this rclone fs and remote, mapping results back via `location.domainPath(_:)`.
    case location(MemberLocation)
    /// The path does not exist in the combine's member table.
    case unknownFolder
}

/// Pure router mapping domain-relative paths of a combine remote to each member's own target.
struct MemberRouter: Sendable {
    static let maxHops = 4

    let remoteName: String
    private let entries: [String: CloudCapabilities.Entry]

    init(remoteName: String, entries: [String: CloudCapabilities.Entry]) {
        self.remoteName = remoteName
        self.entries = entries
    }

    /// The single bypass point deciding whether `remoteName`'s members are routed directly.
    /// The one location is routed even with no members: its root is then an empty folder, not a remote.
    static func routesMembers(of remoteName: String, entries: [String: CloudCapabilities.Entry]) -> Bool {
        guard let targets = entries[remoteName]?.memberTargets else { return false }
        return !targets.isEmpty || remoteName == OneLocation.domain
    }

    var isRouted: Bool {
        Self.routesMembers(of: remoteName, entries: entries)
    }

    /// Sorted top-level folder names when routed; empty otherwise.
    var topLevelFolders: [String] {
        guard isRouted, let targets = entries[remoteName]?.memberTargets else { return [] }
        return targets.keys.sorted()
    }

    /// Member upstreams sorted by folder name, for fan-out search.
    var memberUpstreams: [CombineUpstream] {
        guard isRouted, let targets = entries[remoteName]?.memberTargets else { return [] }
        return targets.keys.sorted().compactMap { folder in
            targets[folder].map { CombineUpstream(folder: folder, target: $0) }
        }
    }

    func route(_ path: String) -> MemberRoute {
        guard isRouted, let rootTargets = entries[remoteName]?.memberTargets else {
            return .whole(MemberLocation(fs: "\(remoteName):", remote: path, prefix: ""))
        }
        guard !path.isEmpty else {
            return .root
        }

        switch resolve(path, rootTargets: rootTargets, stopAtTopLevel: true) {
        case .topLevel(let folder):
            return .topLevel(folder: folder)
        case .location(let loc):
            return .member(loc)
        case .unknownFolder:
            return .unknownFolder
        case .virtualFolders(let prefix, _):
            return .topLevel(folder: prefix)
        }
    }

    /// Whether `path` is a folder of a combine's own top level: the routed root's, or a
    /// nested combine's reached through a member. Those folders come from configuration.
    func isTopLevelFolder(_ path: String) -> Bool {
        if case .topLevel = route(path) { return true }
        return false
    }

    /// Resolves where to list the children of directory `path`.
    func listingTarget(_ path: String) -> MemberListingTarget {
        guard isRouted, let rootTargets = entries[remoteName]?.memberTargets else {
            return .location(MemberLocation(fs: "\(remoteName):", remote: path, prefix: ""))
        }
        guard !path.isEmpty else {
            return .virtualFolders(prefix: "", folders: rootTargets.keys.sorted())
        }

        switch resolve(path, rootTargets: rootTargets, stopAtTopLevel: false) {
        case .virtualFolders(let prefix, let folders):
            return .virtualFolders(prefix: prefix, folders: folders)
        case .location(let loc):
            return .location(loc)
        case .unknownFolder, .topLevel:
            return .unknownFolder
        }
    }

    private enum ResolvedPath {
        case topLevel(folder: String)
        case virtualFolders(prefix: String, folders: [String])
        case location(MemberLocation)
        case unknownFolder
    }

    private func resolve(
        _ path: String,
        rootTargets: [String: String],
        stopAtTopLevel: Bool
    ) -> ResolvedPath {
        let (firstFolder, firstRest) = Self.splitFirstComponent(path)
        guard var target = rootTargets[firstFolder] else {
            return .unknownFolder
        }
        var prefix = firstFolder
        var rest = firstRest
        if stopAtTopLevel, rest.isEmpty {
            return .topLevel(folder: prefix)
        }

        var visited: Set<String> = [remoteName]
        var hops = 1

        while hops < Self.maxHops {
            guard let innerName = CombineUpstreams.remoteName(ofTarget: target),
                  !visited.contains(innerName),
                  Self.routesMembers(of: innerName, entries: entries),
                  let innerTargets = entries[innerName]?.memberTargets else {
                break
            }
            let targetSubpath = Self.targetSubpath(of: target)
            if targetSubpath.isEmpty {
                if rest.isEmpty {
                    return .virtualFolders(prefix: prefix, folders: innerTargets.keys.sorted())
                }
                let (innerFolder, innerRest) = Self.splitFirstComponent(rest)
                guard let innerTarget = innerTargets[innerFolder] else {
                    return .unknownFolder
                }
                visited.insert(innerName)
                hops += 1
                prefix = "\(prefix)/\(innerFolder)"
                target = innerTarget
                rest = innerRest
                if stopAtTopLevel, rest.isEmpty {
                    return .topLevel(folder: prefix)
                }
            } else {
                let (innerFolder, innerSub) = Self.splitFirstComponent(targetSubpath)
                guard let innerTarget = innerTargets[innerFolder] else {
                    return .unknownFolder
                }
                visited.insert(innerName)
                hops += 1
                target = innerSub.isEmpty ? innerTarget : MemberLocation.joinFs(innerTarget, innerSub)
            }
        }

        return .location(MemberLocation(fs: target, remote: rest, prefix: prefix))
    }

    private static func splitFirstComponent(_ path: String) -> (folder: String, rest: String) {
        guard let slash = path.firstIndex(of: "/") else {
            return (path, "")
        }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }

    private static func targetSubpath(of target: String) -> String {
        guard let colon = target.firstIndex(of: ":") else { return "" }
        return String(target[target.index(after: colon)...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
