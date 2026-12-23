import Foundation

/// `job/status` for a job waited on with `runJobAndWait`: only what waiting
/// needs. `Job` requires every field rclone reports.
struct JobStatusReply: Decodable, Sendable {
    let finished: Bool
    let success: Bool?
    let error: String?
}

enum TrackedJob {
    /// The first wait between two looks at a job. Quick jobs finish inside
    /// it; the wait then doubles up to the caller's poll interval.
    static let firstPoll: Duration = .milliseconds(50)

    /// The HTTP-style status for a failed job, which has only rclone's
    /// error text. Missing paths and `Immutable` conflicts are told apart
    /// because callers treat them differently (dropping or bouncing the item).
    static func status(forJobError message: String) -> Int {
        if message.contains("object not found") || message.contains("directory not found") {
            return 404
        }
        if message.contains("immutable file modified") {
            return 409
        }
        return 500
    }
}

extension RcloneClient {
    /// Starts `endpoint` as an rclone job (`_async: true` added to `params`)
    /// and returns once it has finished.
    ///
    /// A synchronous RC call runs under the HTTP request's context, so when
    /// the client request times out rclone cancels the operation partway. An
    /// `_async` job runs detached from the request and can be polled until
    /// completion or explicitly stopped with `job/stop` on cancellation or
    /// failure.
    public func runJobAndWait(
        _ endpoint: String,
        params: [String: any Sendable],
        pollInterval: Duration = .milliseconds(500),
        onProgress: (@Sendable (StatsResponse) -> Void)? = nil
    ) async throws {
        var asyncParams = params
        asyncParams["_async"] = true
        let started: AsyncJobResponse = try await call(endpoint, params: asyncParams)
        let jobID = started.jobid
        let status: JobStatusReply
        do {
            status = try await waitForJob(jobID, pollInterval: pollInterval, onProgress: onProgress)
        } catch {
            // Detached: the calling task may already be cancelled, and this
            // request has to go out anyway.
            await Task.detached { [self] in try? await self.stopJob(id: jobID) }.value
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }
        let message = status.error ?? ""
        if status.success == false || !message.isEmpty {
            throw RcloneError.requestFailed(
                status: TrackedJob.status(forJobError: message),
                message: message.isEmpty ? RcloneError.jobFailedMessage : message
            )
        }
    }

    private func waitForJob(
        _ jobID: Int,
        pollInterval: Duration,
        onProgress: (@Sendable (StatsResponse) -> Void)?
    ) async throws -> JobStatusReply {
        var wait = min(TrackedJob.firstPoll, pollInterval)
        var transportFailures = 0
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: wait)
            wait = min(wait * 2, pollInterval)
            let status: JobStatusReply
            do {
                status = try await call("job/status", params: ["jobid": jobID])
                transportFailures = 0
            } catch let error as URLError where error.code != .cancelled {
                transportFailures += 1
                guard transportFailures < 3 else { throw error }
                continue
            } catch RcloneError.requestFailed(_, let message) where message.contains("job not found") {
                throw RcloneJobLostError(jobID: jobID)
            }
            if status.finished { return status }
            if let onProgress, let stats = try? await getStats(group: "job/\(jobID)") {
                onProgress(stats)
            }
        }
    }

    /// Copies one file as an rclone job and returns once the job has finished.
    ///
    /// Unlike `downloadFile` and `uploadFile`, the bytes never pass through
    /// the caller: rclone reads and writes both ends itself. Given a local
    /// folder as `srcFs` it knows the size up front, so a backend without
    /// streaming uploads (OneDrive) uploads directly instead of first
    /// spooling the stream to a temporary file. Given one as `dstFs` it
    /// downloads a large file over several connections. No request stays
    /// open for the length of the transfer, so the session's resource
    /// timeout doesn't cap it.
    ///
    /// `onProgress` gets the bytes transferred so far each time the job is
    /// looked at. A wait that fails or is cancelled stops the job, so a retry
    /// never runs beside its predecessor; cancelling the calling task throws
    /// `CancellationError`.
    ///
    /// When `immutable` is `true`, passes rclone's `Immutable` config option:
    /// copying onto an existing destination that differs fails with status 409
    /// (`RcloneError.isDestinationConflict`), while an identical destination
    /// succeeds without transferring.
    public func copyFileAndWait(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String,
        immutable: Bool = false,
        pollInterval: Duration = .milliseconds(500),
        onProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws {
        let progress: (@Sendable (StatsResponse) -> Void)? = if let onProgress {
            { stats in onProgress(stats.bytes) }
        } else {
            nil
        }
        var params: [String: any Sendable] = [
            "srcFs": srcFs,
            "srcRemote": srcRemote,
            "dstFs": dstFs,
            "dstRemote": dstRemote,
        ]
        if immutable {
            params["_config"] = ["Immutable": true]
        }
        try await runJobAndWait(
            "operations/copyfile",
            params: params,
            pollInterval: pollInterval,
            onProgress: progress
        )
    }

    /// Moves one file (`operations/movefile`) as an rclone job and returns
    /// once it has finished.
    ///
    /// When `immutable` is `true`, passes rclone's `Immutable` config option:
    /// moving onto an existing destination that differs fails with status 409
    /// (`RcloneError.isDestinationConflict`), while an identical destination
    /// succeeds without transferring.
    public func moveFileAndWait(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String,
        immutable: Bool = false,
        pollInterval: Duration = .milliseconds(500),
        onProgress: (@Sendable (StatsResponse) -> Void)? = nil
    ) async throws {
        func move(_ fromFs: String, _ from: String, _ toFs: String, _ to: String, immutable: Bool) async throws {
            var params: [String: any Sendable] = [
                "srcFs": fromFs,
                "srcRemote": from,
                "dstFs": toFs,
                "dstRemote": to,
            ]
            if immutable {
                params["_config"] = ["Immutable": true]
            }
            try await runJobAndWait(
                "operations/movefile", params: params, pollInterval: pollInterval, onProgress: onProgress)
        }
        guard Self.differOnlyInCase("\(srcFs)/\(srcRemote)", "\(dstFs)/\(dstRemote)") else {
            try await move(srcFs, srcRemote, dstFs, dstRemote, immutable: immutable)
            return
        }
        // In front of the name: some services only move a file whose
        // extension stays.
        let folder = dstRemote.lastIndex(of: "/").map { dstRemote[...$0] } ?? ""
        let between = "\(folder)\(Self.betweenMark())-\(dstRemote.dropFirst(folder.count))"
        do {
            try await move(srcFs, srcRemote, dstFs, between, immutable: true)
            // Whatever has the new name now is another file: never replaced.
            try await move(dstFs, between, dstFs, dstRemote, immutable: true)
        } catch {
            // Back to the old name, also when the caller was cancelled.
            await Task.detached {
                try? await move(dstFs, between, srcFs, srcRemote, immutable: true)
            }.value
            throw error
        }
    }

    /// Whether two paths are one and the same on a service that ignores case.
    /// A direct move between them can lose everything: rclone knows only some
    /// services as ignoring case, and over SFTP or WebDAV to a Mac it finds an
    /// identical copy under the new name and deletes the old one, which is the
    /// same file. So such a move always goes through a name of its own.
    private static func differOnlyInCase(_ one: String, _ other: String) -> Bool {
        !one.utf8.elementsEqual(other.utf8) && one.lowercased() == other.lowercased()
    }

    private static func betweenMark() -> String { "renaming-\(UUID().uuidString.prefix(8).lowercased())" }

    /// Moves a directory (`sync/move` with `deleteEmptySrcDirs: true`) as an
    /// rclone job. rclone's `MoveDir` uses a server-side directory move when
    /// the backend has one, falling back to per-file server-side moves or
    /// copies.
    ///
    /// When `immutable` is `true`, passes rclone's `Immutable` config option:
    /// same-named files that already exist and differ fail with status 409
    /// (`RcloneError.isDestinationConflict`) and identical ones are skipped,
    /// but non-colliding files still merge into an existing destination folder.
    ///
    /// A change of case only goes through a name of its own, see
    /// `differOnlyInCase`.
    public func moveDirectoryAndWait(
        srcFs: String,
        dstFs: String,
        immutable: Bool = false,
        pollInterval: Duration = .milliseconds(500),
        onProgress: (@Sendable (StatsResponse) -> Void)? = nil
    ) async throws {
        func move(_ from: String, _ to: String, immutable: Bool) async throws {
            var params: [String: any Sendable] = [
                "srcFs": from,
                "dstFs": to,
                "deleteEmptySrcDirs": true,
                "createEmptySrcDirs": true,
            ]
            if immutable {
                params["_config"] = ["Immutable": true]
            }
            try await runJobAndWait("sync/move", params: params, pollInterval: pollInterval, onProgress: onProgress)
        }

        guard Self.differOnlyInCase(srcFs, dstFs) else {
            try await move(srcFs, dstFs, immutable: immutable)
            return
        }
        let between = "\(dstFs).\(Self.betweenMark())"
        do {
            try await move(srcFs, between, immutable: immutable)
            try await move(between, dstFs, immutable: immutable)
        } catch {
            // Back to the old name, also when the caller was cancelled.
            await Task.detached {
                try? await move(between, srcFs, immutable: true)
            }.value
            throw error
        }
        // Left behind empty where rclone moved file by file.
        try? await call("operations/rmdir", params: ["fs": between, "remote": ""])
    }

    /// Purges a directory (`operations/purge`) as an rclone job and returns
    /// once it has finished.
    public func purgeAndWait(
        fs: String,
        remote: String,
        pollInterval: Duration = .milliseconds(500),
        onProgress: (@Sendable (StatsResponse) -> Void)? = nil
    ) async throws {
        try await runJobAndWait(
            "operations/purge",
            params: [
                "fs": fs,
                "remote": remote,
            ],
            pollInterval: pollInterval,
            onProgress: onProgress
        )
    }
}
