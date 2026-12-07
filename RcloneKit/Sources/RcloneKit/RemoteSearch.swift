import Foundation

/// Finding files by name inside one remote: a recursive `operations/list`
/// run as an rclone job, so it can be stopped on the daemon, not just
/// abandoned on the client.
///
/// rclone's filter only applies to files; folders are always listed. The
/// client therefore checks every name again, which also drops folders whose
/// name doesn't match.
public enum RemoteSearch {
    /// Default recursion cap below the remote root, for a remote rclone
    /// has to walk folder by folder.
    public static let defaultMaxDepth = 10
    /// rclone's "no limit". Any limit at all makes rclone walk folder by
    /// folder, even on a remote that can list everything in one stream.
    public static let unlimitedDepth = -1

    /// An rclone include rule that keeps names containing `query`, ignoring
    /// case, at any depth. The query is regex-escaped, so `.` or `(` in a
    /// file name are matched literally.
    public static func includeRule(for query: String) -> String {
        "*{{(?i)\(NSRegularExpression.escapedPattern(for: query))}}*"
    }

    /// Whether `name` contains `query`, ignoring case. Mirrors `includeRule`.
    public static func matches(name: String, query: String) -> Bool {
        name.range(of: query, options: .caseInsensitive) != nil
    }

    /// The `operations/list` body that starts a search job.
    /// `hashTypes` as for `RcloneClient.listFiles`.
    public static func parameters(
        fs: String, query: String, maxDepth: Int, hashTypes: [String] = []
    ) -> [String: any Sendable] {
        var opt: [String: any Sendable] = ["recurse": true]
        if !hashTypes.isEmpty { opt["hashTypes"] = hashTypes }
        return [
            "fs": fs,
            "remote": "",
            "opt": opt,
            "_filter": ["IncludeRule": [includeRule(for: query)]] as [String: any Sendable],
            // `_filter.MaxDepth` is ignored by rclone; depth lives in config.
            "_config": ["MaxDepth": maxDepth] as [String: any Sendable],
            "_async": true,
        ]
    }
}

/// `job/status` for an `operations/list` job. `Job` decodes `output` as a
/// sync report, so the listing needs its own shape.
struct ListJobStatus: Decodable, Sendable {
    let finished: Bool
    let success: Bool?
    let error: String?
    let output: ListResponse?
}

extension RcloneClient {
    /// Files and folders in `fs` whose name contains `query` (case-insensitive),
    /// at most `maxDepth` levels down. Paths are relative to the remote root.
    /// `hashTypes` as for `listFiles`.
    ///
    /// With no `maxDepth`, a remote that lists recursively in one stream
    /// (S3, Drive, OneDrive with `delta`) is searched whole, which is also
    /// the fast way; any other stops `defaultMaxDepth` levels down. See
    /// `searchesWholeInOneStream(fs:)` for the OneDrive exception.
    ///
    /// Cancelling the calling task stops the rclone job and throws
    /// `CancellationError`.
    public func search(
        fs: String,
        query: String,
        maxDepth: Int? = nil,
        hashTypes: [String] = [],
        pollInterval: Duration = .milliseconds(300)
    ) async throws -> [FileItem] {
        let depth: Int
        if let maxDepth {
            depth = maxDepth
        } else {
            let oneStream = (try? await searchesWholeInOneStream(fs: fs)) ?? false
            depth = oneStream ? RemoteSearch.unlimitedDepth : RemoteSearch.defaultMaxDepth
        }
        let started: AsyncJobResponse = try await call(
            "operations/list",
            params: RemoteSearch.parameters(fs: fs, query: query, maxDepth: depth, hashTypes: hashTypes)
        )
        let jobID = started.jobid

        do {
            while true {
                try Task.checkCancellation()
                let status: ListJobStatus = try await call("job/status", params: ["jobid": jobID])
                if status.finished {
                    if status.success == false || !(status.error ?? "").isEmpty {
                        throw RcloneError.requestFailed(status: 500, message: status.error ?? RcloneError.searchFailedMessage)
                    }
                    return (status.output?.list ?? []).filter {
                        RemoteSearch.matches(name: $0.name, query: query)
                    }
                }
                try await Task.sleep(for: pollInterval)
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                // Detached: the calling task is already cancelled, and this
                // request has to go out anyway.
                await Task.detached { [self] in try? await self.stopJob(id: jobID) }.value
                throw CancellationError()
            }
            throw error
        }
    }
}

extension RcloneClient {
    /// Whether searching `fs` with no depth limit is one cheap stream.
    ///
    /// The backend has to list recursively (`ListR`). On OneDrive that comes
    /// from the delta API, which only lists from the drive's root: from a
    /// folder below it (a crypt or alias over `"onedrive:Vault"`, or a
    /// `root_folder_id`), rclone reads the whole drive and drops everything
    /// outside the folder. That case is walked folder by folder instead.
    func searchesWholeInOneStream(fs: String) async throws -> Bool {
        guard try await listsRecursively(fs: fs) else { return false }
        // Unknown location (no config, local path): trust ListR.
        guard let location = try? await dataLocation(ofFs: fs) else { return true }
        return location.type != "onedrive" || location.atRoot
    }
}
