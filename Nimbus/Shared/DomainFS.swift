import Foundation
import RcloneKit

/// The `RcloneClient` calls `DomainFS` wraps; tests supply a fake.
protocol DomainRclone: Sendable {
    func listFiles(fs: String, remote: String, timeout: TimeInterval?) async throws -> [FileItem]
    func item(fs: String, remote: String) async throws -> FileItem?
    func search(fs: String, query: String) async throws -> [FileItem]
    func combineUpstreams(fs: String) async throws -> [CombineUpstream]?
    func publicLinkLocation(fs: String, remote: String) async throws -> (fs: String, remote: String)
}

extension RcloneClient: DomainRclone {
    func search(fs: String, query: String) async throws -> [FileItem] {
        try await search(fs: fs, query: query, maxDepth: nil, pollInterval: .milliseconds(300))
    }
}

/// Refusal raised when a write or listing targets a protected or unknown
/// path on a routed combine, or when the one location's members can't be read.
enum DomainFSRefusal: Error, Equatable, Sendable {
    case fixedTopLevel
    case unknownFolder
    /// The one location has no members to serve (they couldn't be read). Raised
    /// before any call to rclone, so an unreadable store never shows as an empty folder.
    case membersUnavailable
}

/// Domain-relative wrapper over rclone for the File Provider extension (the
/// app uses it too, to resolve share links the same way).
/// Routes combine member paths straight to each member's target and maps
/// result paths back into the domain's namespace.
struct DomainFS: Sendable {
    /// Process-stable, whole-second timestamp used for synthesized combine
    /// folders so Finder never sees a nil date ("Dec 31, 1969") and repeated
    /// scans within one process keep identical item versions.
    static let defaultSynthesizedModTime = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))

    /// How long a folder listing may take, in Finder and the browser alike.
    /// Longer than the client's 30s default: rclone backs off for longer than
    /// that when a service rate-limits it, then answers, and a very large folder
    /// on a slow provider takes longer than 30s to list.
    static let listTimeout: TimeInterval = 120

    let client: any DomainRclone
    let remoteName: String
    let router: MemberRouter
    let synthesizedModTime: Date

    var isRouted: Bool { router.isRouted }

    init(
        client: any DomainRclone,
        remoteName: String,
        entries: [String: CloudCapabilities.Entry],
        synthesizedModTime: Date = DomainFS.defaultSynthesizedModTime
    ) {
        self.client = client
        self.remoteName = remoteName
        self.router = MemberRouter(remoteName: remoteName, entries: entries)
        self.synthesizedModTime = Date(timeIntervalSince1970: floor(synthesizedModTime.timeIntervalSince1970))
    }

    /// Builds a `DomainFS` from the current `CloudCapabilities.shared` snapshot
    /// (`[:]` when unreadable). Built per operation so capability refreshes
    /// take effect on the next call.
    static func current(client: any DomainRclone, remoteName: String) -> DomainFS {
        let entries = CloudCapabilities.shared?.entries() ?? [:]
        return DomainFS(client: client, remoteName: remoteName, entries: entries)
    }

    /// Every entry point calls this first: the one location is routed only when
    /// its members were read, and without them nothing may reach rclone.
    private func requireMembers() throws {
        if remoteName == OneLocation.domain, !isRouted {
            throw DomainFSRefusal.membersUnavailable
        }
    }

    /// Where a write or transfer at `path` goes. Throws `DomainFSRefusal` for
    /// root, top-level, or unknown folders on a routed combine.
    func location(_ path: String) throws -> MemberLocation {
        try requireMembers()
        switch router.route(path) {
        case .whole(let loc), .member(let loc):
            return loc
        case .root, .topLevel:
            throw DomainFSRefusal.fixedTopLevel
        case .unknownFolder:
            throw DomainFSRefusal.unknownFolder
        }
    }

    /// Where the share link for `path` comes from: the routed location, then the one
    /// hop through an unrouted combine that `publicLinkLocation` follows. The rule
    /// `CloudCapabilities.canShare` mirrors, shared by every caller that makes links.
    /// Throws `DomainFSRefusal` like `location(_:)`.
    func shareLinkLocation(_ path: String) async throws -> (fs: String, remote: String) {
        let location = try location(path)
        return try await client.publicLinkLocation(fs: location.fs, remote: location.remote)
    }

    /// `nil` when not routed (callers keep the `rclone.hasFixedTopLevel` check);
    /// `true` for root or top-level folders on a routed combine, `false` otherwise.
    /// Throws `DomainFSRefusal.membersUnavailable` for the one location without members.
    func refusesWrite(at path: String) throws -> Bool? {
        try requireMembers()
        guard isRouted else { return nil }
        switch router.route(path) {
        case .root, .topLevel:
            return true
        case .whole, .member, .unknownFolder:
            return false
        }
    }

    /// `nil` when not routed; `true` when `parentPath` is a combine root
    /// (top-level or nested) where direct children cannot be created or moved in.
    /// Throws `DomainFSRefusal.membersUnavailable` for the one location without members.
    func refusesCreate(in parentPath: String) throws -> Bool? {
        try requireMembers()
        guard isRouted else { return nil }
        switch router.listingTarget(parentPath) {
        case .virtualFolders:
            return true
        case .location, .unknownFolder:
            return false
        }
    }

    /// `nil` when not routed; otherwise whether renaming or moving `sourcePath` to
    /// `destinationPath`, inside `destinationParent`, touches a protected folder: the
    /// source, the destination or its parent. Throws like `refusesWrite(at:)`.
    func refusesMove(from sourcePath: String, to destinationPath: String, inParent destinationParent: String) throws -> Bool? {
        guard let refusesSource = try refusesWrite(at: sourcePath) else { return nil }
        return try refusesSource
            || refusesCreate(in: destinationParent) == true
            || refusesWrite(at: destinationPath) == true
    }

    func list(_ path: String) async throws -> [FileItem] {
        try requireMembers()
        guard isRouted else {
            return try await client.listFiles(fs: "\(remoteName):", remote: path, timeout: Self.listTimeout)
        }
        switch router.listingTarget(path) {
        case .virtualFolders(let prefix, let folders):
            return folders.map { folder in
                let fullPath = prefix.isEmpty ? folder : "\(prefix)/\(folder)"
                return synthesizedFolder(path: fullPath, name: folder)
            }
        case .location(let loc):
            let files = try await client.listFiles(fs: loc.fs, remote: loc.remote, timeout: Self.listTimeout)
            return files.map { mapItem($0, location: loc) }
        case .unknownFolder:
            throw DomainFSRefusal.unknownFolder
        }
    }

    func item(_ path: String) async throws -> FileItem? {
        try requireMembers()
        switch router.route(path) {
        case .whole(let loc):
            return try await client.item(fs: loc.fs, remote: loc.remote)
        case .root:
            return synthesizedFolder(path: "", name: "")
        case .topLevel(let folder):
            let name = (folder as NSString).lastPathComponent
            return synthesizedFolder(path: folder, name: name)
        case .member(let loc):
            return try await client.item(fs: loc.fs, remote: loc.remote).map { mapItem($0, location: loc) }
        case .unknownFolder:
            return nil
        }
    }

    func search(
        _ query: String,
        onMemberFailure: @escaping @Sendable (String, any Error) -> Void
    ) async throws -> [FileItem] {
        try requireMembers()
        let upstreams: [CombineUpstream]
        if isRouted {
            upstreams = router.memberUpstreams
        } else {
            let resolved: [CombineUpstream]?
            do {
                resolved = try await client.combineUpstreams(fs: "\(remoteName):")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                resolved = nil
            }
            try Task.checkCancellation()
            upstreams = resolved ?? []
        }

        guard !upstreams.isEmpty else {
            // A routed combine without members has nothing to search, and no remote to ask.
            return isRouted ? [] : try await client.search(fs: "\(remoteName):", query: query)
        }

        let client = self.client
        return try await CombineUpstreams.search(
            upstreams: upstreams,
            query: query,
            remoteName: remoteName,
            search: { fs, q in try await client.search(fs: fs, query: q) },
            onMemberFailure: { upstream, error in onMemberFailure(upstream.folder, error) }
        )
    }

    /// True on a move retry when an earlier attempt already finished moving
    /// `sourcePath` to `destinationPath` (including across combine members).
    func alreadyMoved(
        from sourcePath: String,
        to destinationPath: String,
        isDirectory: Bool
    ) async throws -> Bool {
        guard try await item(sourcePath) == nil,
              let destination = try await item(destinationPath) else {
            return false
        }
        return destination.isDir == isDirectory
    }

    private func synthesizedFolder(path: String, name: String) -> FileItem {
        FileItem(
            path: path,
            name: name,
            size: -1,
            mimeType: "inode/directory",
            modTime: synthesizedModTime,
            isDir: true,
            fileID: nil,
            qualifiedRemotePath: "\(remoteName):\(path)"
        )
    }

    private func mapItem(_ file: FileItem, location: MemberLocation) -> FileItem {
        let mappedPath = location.domainPath(file.path)
        return FileItem(
            path: mappedPath,
            name: file.name,
            size: file.size,
            mimeType: file.mimeType,
            modTime: file.modTime,
            isDir: file.isDir,
            fileID: file.fileID,
            qualifiedRemotePath: "\(remoteName):\(mappedPath)"
        )
    }
}
