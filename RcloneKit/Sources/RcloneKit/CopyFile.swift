import Foundation

/// One `operations/copyfile` job, run in the background. `suffix`,
/// `ignoreExisting` and `ignoreTimes` go in `_config`, the same as
/// `SyncRequest`'s: rclone ignores them as top-level parameters (verified on
/// 1.76).
public struct CopyFileRequest: Sendable, Equatable {
    public var srcFs: String
    public var srcRemote: String
    public var dstFs: String
    public var dstRemote: String
    /// `Suffix`: a file the copy would replace is first renamed with this
    /// before its extension, so both survive (`ExistingFiles`).
    public var suffix: String?
    /// `IgnoreExisting`: a file already at the destination is left alone.
    public var ignoreExisting: Bool
    /// `IgnoreTimes`: copy even when the destination looks unchanged (same
    /// size and time), so a replacement is always written.
    public var ignoreTimes: Bool

    public init(
        srcFs: String,
        srcRemote: String,
        dstFs: String,
        dstRemote: String,
        suffix: String? = nil,
        ignoreExisting: Bool = false,
        ignoreTimes: Bool = false
    ) {
        self.srcFs = srcFs
        self.srcRemote = srcRemote
        self.dstFs = dstFs
        self.dstRemote = dstRemote
        self.suffix = suffix
        self.ignoreExisting = ignoreExisting
        self.ignoreTimes = ignoreTimes
    }

    /// The exact RC body.
    public var parameters: [String: any Sendable] {
        var params: [String: any Sendable] = [
            "srcFs": srcFs,
            "srcRemote": srcRemote,
            "dstFs": dstFs,
            "dstRemote": dstRemote,
            "_async": true,
        ]
        var config = ExistingFiles.config(suffix: suffix, ignoreExisting: ignoreExisting)
        if ignoreTimes { config["IgnoreTimes"] = true }
        if !config.isEmpty { params["_config"] = config }
        return params
    }
}

extension RcloneClient {
    /// Starts copying one file and returns rclone's job id.
    public func startCopyFile(_ request: CopyFileRequest) async throws -> Int {
        let response: AsyncJobResponse = try await call("operations/copyfile", params: request.parameters)
        return response.jobid
    }
}
