import Foundation
import RcloneKit

/// The `RcloneClient` calls `DomainFS` wraps; tests supply a fake.
protocol DomainRclone: Sendable {
    func listFiles(fs: String, remote: String) async throws -> [FileItem]
    func item(fs: String, remote: String) async throws -> FileItem?
    func search(fs: String, query: String) async throws -> [FileItem]
    func combineUpstreams(fs: String) async throws -> [CombineUpstream]?
}

extension RcloneClient: DomainRclone {
    func search(fs: String, query: String) async throws -> [FileItem] {
        try await search(fs: fs, query: query, maxDepth: nil, pollInterval: .milliseconds(300))
    }
}

/// Refusal raised when a write or listing targets a protected or unknown
/// path on a routed combine.
enum DomainFSRefusal: Error, Equatable, Sendable {
    case fixedTopLevel
    case unknownFolder
}

/// Domain-relative wrapper over rclone for the File Provider extension.
/// Routes combine member paths straight to each member's target and maps
/// result paths back into the domain's namespace.
struct DomainFS: Sendable {
    /// Process-stable, whole-second timestamp used for synthesized combine
    /// folders so Finder never sees a nil date ("Dec 31, 1969") and repeated
    /// scans within one process keep identical item versions.
    static let defaultSynthesizedModTime = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))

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

    /// Where a write or transfer at `path` goes. Throws `DomainFSRefusal` for
    /// root, top-level, or unknown folders on a routed combine.
    func location(_ path: String) throws -> MemberLocation {
        switch router.route(path) {
        case .whole(let loc), .member(let loc):
            return loc
        case .root, .topLevel:
            throw DomainFSRefusal.fixedTopLevel
        case .unknownFolder:
            throw DomainFSRefusal.unknownFolder
        }
    }

    /// `nil` when not routed (callers keep the `rclone.hasFixedTopLevel` check);
    /// `true` for root or top-level folders on a routed combine, `false` otherwise.
    func refusesWrite(at path: String) -> Bool? {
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
    func refusesCreate(in parentPath: String) -> Bool? {
        guard isRouted else { return nil }
        switch router.listingTarget(parentPath) {
        case .virtualFolders:
            return true
        case .location, .unknownFolder:
            return false
        }
    }

    func list(_ path: String) async throws -> [FileItem] {
        guard isRouted else {
            return try await client.listFiles(fs: "\(remoteName):", remote: path)
        }
        switch router.listingTarget(path) {
        case .virtualFolders(let prefix, let folders):
            return folders.map { folder in
                let fullPath = prefix.isEmpty ? folder : "\(prefix)/\(folder)"
                return synthesizedFolder(path: fullPath, name: folder)
            }
        case .location(let loc):
            let files = try await client.listFiles(fs: loc.fs, remote: loc.remote)
            return files.map { mapItem($0, location: loc) }
        case .unknownFolder:
            throw DomainFSRefusal.unknownFolder
        }
    }

    func item(_ path: String) async throws -> FileItem? {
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
            return try await client.search(fs: "\(remoteName):", query: query)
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
