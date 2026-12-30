import Foundation

extension RcloneClient {
    public func listFiles(fs: String, remote: String) async throws -> [FileItem] {
        try await listFiles(fs: fs, remote: remote, timeout: nil)
    }

    /// - Parameters:
    ///   - recurse: List the whole tree under `remote`, not only its children.
    ///   - filesOnly: Leave folders out of the result.
    ///   - hashTypes: Hashes to return in `FileItem.hashes` (`["md5"]`). Only
    ///     ask where the service stores them: elsewhere rclone reads each file
    ///     to compute them.
    ///   - timeout: Overrides the 30s default. A listing the user is waiting
    ///     on passes a longer one: a rate-limited service (Google Drive on
    ///     rclone's shared client ID) answers after rclone's backoff, which
    ///     can run past 30s.
    public func listFiles(
        fs: String,
        remote: String,
        recurse: Bool = false,
        filesOnly: Bool = false,
        hashTypes: [String] = [],
        timeout: TimeInterval? = nil
    ) async throws -> [FileItem] {
        let params = Self.listParameters(
            fs: fs, remote: remote, recurse: recurse, filesOnly: filesOnly, hashTypes: hashTypes)
        let response: ListResponse = try await call("operations/list", params: params, timeout: timeout)
        return response.list
    }

    /// The `operations/list` body for `listFiles`.
    static func listParameters(
        fs: String, remote: String, recurse: Bool, filesOnly: Bool, hashTypes: [String]
    ) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["fs": fs, "remote": remote]
        var opt: [String: any Sendable] = [:]
        if recurse { opt["recurse"] = true }
        if filesOnly { opt["filesOnly"] = true }
        if !hashTypes.isEmpty { opt["hashTypes"] = hashTypes }
        if !opt.isEmpty { params["opt"] = opt }
        return params
    }

    public func stat(fs: String, remote: String) async throws -> FileItem {
        let response: StatResponse = try await call("operations/stat", params: [
            "fs": fs,
            "remote": remote,
        ])
        return response.item
    }

    public func mkdir(fs: String, remote: String) async throws {
        try await call("operations/mkdir", params: [
            "fs": fs,
            "remote": remote,
        ])
    }

    /// Creates a folder the user can then see and open.
    ///
    /// On most services that is `mkdir`. Bucket stores (S3, Backblaze B2,
    /// Google Cloud Storage, Azure Blob) keep no empty folders: inside a
    /// bucket `mkdir` succeeds and creates nothing. There the folder is
    /// made real one of two ways:
    ///
    /// - Where rclone has `directory_markers` (S3, GCS, Azure Blob), that
    ///   option is turned on for the remote and `mkdir` repeated. rclone
    ///   then writes the zero-byte `folder/` object those services' own
    ///   consoles write.
    /// - Anywhere else, or if that left no folder, a zero-byte placeholder file goes into the folder:
    ///   `.bzEmpty` on B2, as Backblaze's web interface does, else `.keep`.
    public func createFolder(fs: String, remote: String) async throws {
        try await mkdir(fs: fs, remote: remote)
        let info: FsInfoResponse = try await call("operations/fsinfo", params: ["fs": fs])
        guard info.features["CanHaveEmptyDirectories"] == false else { return }
        // A new bucket, or a folder that already has files, is there now.
        guard try await !exists(fs: fs, remote: remote) else { return }

        let base = try await baseRemote(ofFs: fs)
        if let base, Self.directoryMarkerBackends.contains(base.type) {
            try await call("config/update", params: [
                "name": base.name,
                "parameters": ["directory_markers": "true"],
                "opt": ["nonInteractive": true],
            ])
            // A crypt or alias over this remote keeps using the copy of it
            // rclone made before the change, until the cache is dropped.
            try await call("fscache/clear")
            try await mkdir(fs: fs, remote: remote)
            if try await exists(fs: fs, remote: remote) { return }
        }
        let placeholder = base?.type == "b2" ? Self.b2FolderPlaceholder : Self.folderPlaceholder
        try await uploadData(Data(), fs: fs, remote: remote, filename: placeholder)
    }

    /// The file Backblaze's web interface puts in a new, empty folder.
    public static let b2FolderPlaceholder = ".bzEmpty"
    /// The placeholder on other services that keep no empty folders.
    public static let folderPlaceholder = ".keep"
    /// Backend types with rclone's `directory_markers` option.
    static let directoryMarkerBackends: Set<String> = ["s3", "google cloud storage", "azureblob"]
    /// Backend types whose top-level entries are fixed by config (`combine`'s
    /// top-level folders are its upstreams: purging one purges that upstream).
    fileprivate static let fixedTopLevelBackends: Set<String> = ["combine"]

    /// Whether `remote` is there. `operations/stat` answers a missing path
    /// with `{"item": null}`, not an error.
    public func exists(fs: String, remote: String) async throws -> Bool {
        try await item(fs: fs, remote: remote) != nil
    }

    /// The entry at `remote`, or nil when there is none. rclone looks a
    /// file up directly and lists only the parent of a folder, so for a
    /// file in a large folder this is far cheaper than `listFiles` on its
    /// parent.
    /// `hashTypes` as for `listFiles`.
    public func item(fs: String, remote: String, hashTypes: [String] = []) async throws -> FileItem? {
        try await stat(fs: fs, remote: remote, opt: hashTypes.isEmpty ? [:] : ["hashTypes": hashTypes])
    }

    /// `item(fs:remote:)` with the backend's metadata in `FileItem.metadata`,
    /// such as a Google document's native content type. Metadata can cost
    /// the backend extra requests, so only callers that read it ask.
    public func itemWithMetadata(fs: String, remote: String) async throws -> FileItem? {
        try await stat(fs: fs, remote: remote, opt: ["metadata": true])
    }

    private func stat(fs: String, remote: String, opt: [String: any Sendable]) async throws -> FileItem? {
        var params: [String: any Sendable] = ["fs": fs, "remote": remote]
        if !opt.isEmpty { params["opt"] = opt }
        let response: OptionalStatResponse = try await call("operations/stat", params: params)
        return response.item
    }

    /// A configured remote's backend type ("b2", "drive"), or nil when
    /// there is no such remote. Answered from rclone's config, no network.
    public func backendType(ofRemote name: String) async throws -> String? {
        let config: RemoteConfigResponse = try await call("config/get", params: ["name": name])
        return config.type
    }

    /// The remote that stores `fs`'s data: `fs`'s own remote, or the one a
    /// crypt, alias or similar wrapper points at through its `remote`
    /// setting. Nil for a local path or an on-the-fly remote.
    func baseRemote(ofFs fs: String) async throws -> (name: String, type: String)? {
        try await dataLocation(ofFs: fs).map { ($0.name, $0.type) }
    }

    /// True when `fs` is the root of a backend whose top-level entries are
    /// fixed (currently rclone's `combine` backend), directly or through
    /// wrappers (alias, crypt) with no path. Top-level folders cannot be
    /// created, renamed, moved, or deleted there; on `combine`, purging one
    /// purges that whole upstream.
    public func hasFixedTopLevel(fs: String) async throws -> Bool {
        try await dataLocation(ofFs: fs)?.hasFixedTopLevel ?? false
    }

    /// `hasFixedTopLevel(fs:)` answered from the configs `remotes` were loaded
    /// with. It asks rclone nothing, so it can't fail partway through.
    public static func hasFixedTopLevel(fs: String, remotes: [Remote]) async -> Bool {
        let location = await dataLocation(ofFs: fs) { name in
            remotes.first { $0.name == name }?.config ?? [:]
        }
        return location?.hasFixedTopLevel ?? false
    }

    /// The upstreams of `fs` when it is the root of a `combine` remote,
    /// directly or through `alias` remotes with no path; nil otherwise
    /// (including crypt and other wrappers over a combine, whose top-level
    /// names don't map to upstream folders one to one).
    public func combineUpstreams(fs: String) async throws -> [CombineUpstream]? {
        var current = fs
        // Bounded loop matches `dataLocation(ofFs:)` and stops alias cycles.
        for _ in 0..<CombineUpstreams.maxRootHops {
            guard let name = CombineUpstreams.rootHopRemote(of: current) else { return nil }
            let config: RemoteConfigResponse = try await call("config/get", params: ["name": name])
            switch CombineUpstreams.rootStep(type: config.type, remote: config.remote, upstreams: config.upstreams) {
            case .upstreams(let upstreams): return upstreams
            case .follow(let wrapped): current = wrapped
            case .stop: return nil
            }
        }
        return nil
    }

    /// Where to ask for `remote`'s public link: inside a combine, its member
    /// (`fs` = the member's target, `remote` = the path inside it), since the
    /// combine itself only makes links when every member does. Otherwise
    /// unchanged. Resolves one combine hop only (nested combines are out of scope).
    public func publicLinkLocation(fs: String, remote: String) async throws -> (fs: String, remote: String) {
        guard let upstreams = try await combineUpstreams(fs: fs),
              let located = CombineUpstreams.locate(remote, in: upstreams) else {
            return (fs, remote)
        }
        return (located.upstream.target, located.remote)
    }

    /// Where `fs`'s data lives: the remote that stores it, as `baseRemote`,
    /// and whether `fs` is that remote's own root. A path anywhere along the
    /// chain (`crypt` over `"onedrive:Vault"`, or `"name:sub"` itself) or a
    /// `root_folder_id` on the base remote means it isn't.
    func dataLocation(ofFs fs: String) async throws -> DataLocation? {
        try await Self.dataLocation(ofFs: fs) { name in
            let config: [String: String?] = try await call("config/get", params: ["name": name])
            return config.compactMapValues { $0 }
        }
    }

    /// The walk behind `dataLocation(ofFs:)`; `savedConfig` gives a
    /// remote's saved config, empty for an unknown one.
    private static func dataLocation(
        ofFs fs: String, savedConfig: (String) async throws -> [String: String]
    ) async rethrows -> DataLocation? {
        var current = fs
        var atRoot = true
        // Wrappers nest (alias over crypt over S3); the bound stops a loop.
        for _ in 0..<CombineUpstreams.maxRootHops {
            let split = splitFs(current)
            guard let name = split.name else { return nil }
            if !split.root.isEmpty { atRoot = false }
            let config = try await savedConfig(name)
            guard let type = config["type"] else { return nil }
            guard let wrapped = config["remote"], !wrapped.isEmpty else {
                if let folder = config["root_folder_id"], !folder.isEmpty { atRoot = false }
                return DataLocation(name: name, type: type, atRoot: atRoot)
            }
            current = wrapped
        }
        return nil
    }

    /// Splits `"name:path/inside"` into the remote name and the path, for the
    /// walks that ask `config/get` about each hop. Nil name for a local path,
    /// an on-the-fly `:backend:` remote, and a target with connection-string
    /// parameters: rclone applies those to that hop's config, so a walk
    /// through its saved config would describe something else. It stops there.
    static func splitFs(_ fs: String) -> (name: String?, root: String) {
        guard let parsed = try? RcloneConnectionString(parsing: fs),
              let name = parsed.remoteName, parsed.params.isEmpty else {
            return (nil, fs)
        }
        return (name, parsed.subpath)
    }

    public func deleteFile(fs: String, remote: String) async throws {
        try await call("operations/deletefile", params: [
            "fs": fs,
            "remote": remote,
        ])
    }

    public func purge(fs: String, remote: String) async throws {
        try await call("operations/purge", params: [
            "fs": fs,
            "remote": remote,
        ])
    }

    public func moveFile(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String
    ) async throws {
        try await call("operations/movefile", params: [
            "srcFs": srcFs,
            "srcRemote": srcRemote,
            "dstFs": dstFs,
            "dstRemote": dstRemote,
        ])
    }

    public func copyFile(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String
    ) async throws {
        try await call("operations/copyfile", params: [
            "srcFs": srcFs,
            "srcRemote": srcRemote,
            "dstFs": dstFs,
            "dstRemote": dstRemote,
        ])
    }

    /// Asynchronously copy a single file. Returns the rclone job ID.
    /// Same endpoint as `copyFile` but with `_async: true` so the caller can track progress.
    public func copyFileAsync(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String,
        extraParams: [String: String] = [:]
    ) async throws -> Int {
        var params: [String: any Sendable] = [
            "srcFs": srcFs,
            "srcRemote": srcRemote,
            "dstFs": dstFs,
            "dstRemote": dstRemote,
            "_async": true,
        ]
        for (key, value) in extraParams {
            params[key] = value
        }
        let response: AsyncJobResponse = try await call("operations/copyfile", params: params)
        return response.jobid
    }

    /// Asynchronously move a single file. Returns the rclone job ID.
    public func moveFileAsync(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String,
        extraParams: [String: String] = [:]
    ) async throws -> Int {
        var params: [String: any Sendable] = [
            "srcFs": srcFs,
            "srcRemote": srcRemote,
            "dstFs": dstFs,
            "dstRemote": dstRemote,
            "_async": true,
        ]
        for (key, value) in extraParams {
            params[key] = value
        }
        let response: AsyncJobResponse = try await call("operations/movefile", params: params)
        return response.jobid
    }

    public func about(fs: String) async throws -> AboutResponse {
        // Quota computation is slow on large Google Workspace / shared drives
        // (empirically ~15-20s, longer under concurrent startup load), so the
        // default 30s request timeout is too tight. Give it generous headroom.
        try await call("operations/about", params: ["fs": fs], timeout: 120)
    }

    /// A public link to `remote` (a file or folder) via `operations/publiclink`.
    /// `expire` is an rclone duration ("7d", "1h"); services that don't
    /// support expiry ignore it. `unlink: true` removes an existing link
    /// where the service supports that, and returns no URL.
    @discardableResult
    public func publicLink(fs: String, remote: String, expire: String? = nil, unlink: Bool = false) async throws -> URL? {
        var params: [String: any Sendable] = ["fs": fs, "remote": remote]
        if let expire { params["expire"] = expire }
        if unlink { params["unlink"] = true }
        let response: PublicLinkResponse = try await call("operations/publiclink", params: params, timeout: 60)
        guard let url = response.url, !url.isEmpty else { return nil }
        return URL(string: url)
    }

    /// What this remote's backend can do, from `operations/fsinfo`. Answered
    /// locally by rclone (no network call for most backends).
    public func features(fs: String) async throws -> RemoteFeatures {
        let info: FsInfoResponse = try await call("operations/fsinfo", params: ["fs": fs])
        return RemoteFeatures(publicLink: info.features["PublicLink"] ?? false)
    }

    /// Whether the backend can list a whole tree in one stream (`ListR`
    /// from `operations/fsinfo`) instead of folder by folder.
    func listsRecursively(fs: String) async throws -> Bool {
        let info: FsInfoResponse = try await call("operations/fsinfo", params: ["fs": fs])
        return info.features["ListR"] ?? false
    }

    /// Hash types this remote's backend supports (`Hashes` from
    /// `operations/fsinfo`), in rclone's own order, e.g. `["md5", "sha1"]`.
    /// rclone verifies a copy with the first type both sides share.
    public func hashTypes(fs: String) async throws -> [String] {
        let info: FsInfoResponse = try await call("operations/fsinfo", params: ["fs": fs])
        return info.hashes
    }
}

/// The subset of a backend's `Features` Nimbus acts on.
public struct RemoteFeatures: Sendable, Equatable, Codable {
    public let publicLink: Bool

    public init(publicLink: Bool) {
        self.publicLink = publicLink
    }
}

private struct RemoteConfigResponse: Decodable, Sendable {
    let type: String?
    /// What a wrapper (crypt, alias, chunker) wraps, e.g. `"s3:bucket/dir"`.
    let remote: String?
    /// Upstream list for a `combine` or `union` remote.
    let upstreams: String?
}

/// See `RcloneClient.dataLocation(ofFs:)`.
struct DataLocation: Equatable, Sendable {
    let name: String
    let type: String
    let atRoot: Bool

    /// See `RcloneClient.hasFixedTopLevel(fs:)`.
    var hasFixedTopLevel: Bool {
        atRoot && RcloneClient.fixedTopLevelBackends.contains(type)
    }
}

private struct OptionalStatResponse: Decodable, Sendable {
    let item: FileItem?
}

private struct PublicLinkResponse: Decodable, Sendable {
    let url: String?
}

private struct FsInfoResponse: Decodable, Sendable {
    let features: [String: Bool]
    let hashes: [String]

    enum CodingKeys: String, CodingKey {
        case features = "Features"
        case hashes = "Hashes"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Features mixes booleans with the occasional non-boolean entry in
        // some rclone versions; keep the booleans, ignore the rest.
        let raw = try c.decodeIfPresent([String: LenientBool].self, forKey: .features) ?? [:]
        features = raw.compactMapValues(\.value)
        // `Hashes` is null for a backend with none (crypt reports `[]`).
        hashes = (try? c.decodeIfPresent([String].self, forKey: .hashes)) ?? []
    }
}

private struct LenientBool: Decodable, Sendable {
    let value: Bool?
    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Bool.self)
    }
}
