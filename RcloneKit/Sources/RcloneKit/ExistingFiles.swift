/// The `_config` entries for what a copy does with a file already at the
/// destination. One place, so `CopyFileRequest` and `SyncRequest` send the
/// same keys.
enum ExistingFiles {
    /// The `_config` entries for Keep Both (`suffix`) and Skip (`ignoreExisting`).
    ///
    /// - Parameters:
    ///   - suffix: Keep Both. rclone renames the existing file first, putting
    ///     the suffix before its extension (`SuffixKeepExtension`):
    ///     `Report.docx` becomes `Report_conflict-1a2b3c4d.docx`, which still
    ///     opens. On Google Drive this also keeps a Google Doc a Doc: Drive
    ///     renames it in place only while its export extension stays, and
    ///     otherwise rclone copies an export and deletes the original.
    ///   - ignoreExisting: Skip. The existing file is left alone.
    static func config(suffix: String?, ignoreExisting: Bool) -> [String: any Sendable] {
        var config: [String: any Sendable] = [:]
        if let suffix {
            config["Suffix"] = suffix
            config["SuffixKeepExtension"] = true
        }
        if ignoreExisting { config["IgnoreExisting"] = true }
        return config
    }
}
