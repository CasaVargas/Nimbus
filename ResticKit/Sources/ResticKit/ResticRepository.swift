import Foundation

/// A repository's password. Never printed, and handed to restic on stdin
/// only: arguments and environments can be read by other processes.
public struct ResticPassword: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String

    public init(_ value: String) throws(ResticError) {
        // Small enough to always fit in a pipe's buffer (see `ResticProcess`).
        guard !value.isEmpty, value.utf8.count <= 4096, !value.contains(where: \.isNewline) else {
            throw .invalidPassword
        }
        self.value = value
    }

    public var description: String { "(password)" }
    public var debugDescription: String { description }
}

/// Reads an existing restic repository kept on an rclone remote. Every call
/// runs the user's restic, which starts rclone for the transfer, and nothing
/// here changes the repository: each command gets `--no-lock`.
public struct ResticRepository: Sendable {
    public enum ExistingFiles: String, Sendable {
        /// Leave them and count them in `filesSkipped`.
        case keep = "never"
        case replace = "always"
    }

    let resticPath: String
    let rclonePath: String
    let remote: String
    let path: String
    let password: ResticPassword
    let environment: [String: String]

    /// - Parameters:
    ///   - remote: The rclone remote's name, without a colon.
    ///   - path: The repository's folder on that remote; empty for its root.
    ///   - environment: What rclone needs to open the remote, such as
    ///     `RCLONE_PASSWORD_COMMAND` for a locked rclone.conf.
    public init(resticPath: String, rclonePath: String, remote: String, path: String,
                password: ResticPassword,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.resticPath = resticPath
        self.rclonePath = rclonePath
        self.remote = remote
        self.path = path
        self.password = password
        self.environment = environment
    }

    /// Checks that `resticPath` is a restic new enough for this package.
    @discardableResult
    public static func checkVersion(resticPath: String) async throws -> ResticVersion {
        let result = try await ResticProcess.run(resticPath, ["version"])
        let version = ResticVersion(versionOutput: result.lines.first ?? "")
        guard result.exitCode == 0, let version, version >= .minimum else {
            throw ResticError.unsupportedVersion(version)
        }
        return version
    }

    /// Every snapshot, newest first.
    public func snapshots() async throws -> [ResticSnapshot] {
        let lines = try await run(["snapshots"])
        do {
            return try JSONDecoder().decode([ResticSnapshot].self, from: Data(lines.joined(separator: "\n").utf8))
                .sorted { $0.time > $1.time }
        } catch {
            throw ResticError.unreadableOutput
        }
    }

    /// What is directly inside `folder`, in restic's order (by name).
    public func contents(of folder: String = "/", in snapshotID: String) async throws -> [ResticEntry] {
        let folder = Self.normalized(folder)
        let lines = try await run(["ls", "--", snapshotID, folder])
        return try Self.entries(from: lines, inside: folder)
    }

    /// Writes files or folders from one folder of a snapshot into `target`,
    /// a folder on this Mac that is created if needed. Cancelling the task
    /// stops restic; what it already wrote stays.
    @discardableResult
    public func restore(
        names: [String],
        from folder: String = "/",
        in snapshotID: String,
        to target: URL,
        existingFiles: ExistingFiles = .keep,
        progress: @escaping @Sendable (ResticRestoreProgress) -> Void = { _ in }
    ) async throws -> ResticRestoreSummary {
        let folder = Self.normalized(folder)
        guard !names.isEmpty else { return ResticRestoreSummary(itemsRestored: 0, filesSkipped: 0, bytesRestored: 0) }
        let lines = try await run(
            Self.restoreArguments(names: names, folder: folder, snapshotID: snapshotID,
                                  target: target, existingFiles: existingFiles),
            keepLine: { line in
                guard let message = RestoreMessage(line), message.message_type == "status" else { return true }
                progress(message.progress)
                return false
            }
        )
        guard let summary = lines.compactMap(RestoreMessage.init).last(where: { $0.message_type == "summary" }) else {
            throw ResticError.unreadableOutput
        }
        // restic succeeds when nothing matches.
        guard (summary.total_files ?? 0) + (summary.files_skipped ?? 0) > 0 else {
            throw ResticError.pathNotFound(Self.join(folder, names[0]))
        }
        return ResticRestoreSummary(itemsRestored: summary.files_restored ?? 0,
                                    filesSkipped: summary.files_skipped ?? 0,
                                    bytesRestored: summary.bytes_restored ?? 0)
    }

    // MARK: - Commands

    private func run(
        _ command: [String],
        keepLine: @escaping @Sendable (String) -> Bool = { _ in true }
    ) async throws -> [String] {
        let result = try await ResticProcess.run(
            resticPath,
            try globalArguments() + command,
            input: password.value + "\n",
            environment: Self.childEnvironment(environment),
            keepLine: { line in
                // restic 0.17 prints "reading repository password from stdin"
                // here, before the JSON.
                (line.hasPrefix("{") || line.hasPrefix("[")) && keepLine(line)
            }
        )
        guard result.exitCode == 0 else {
            throw ResticError.from(exitCode: result.exitCode, errorOutput: result.errorOutput)
        }
        return result.lines
    }

    func globalArguments() throws(ResticError) -> [String] {
        ["--json", "--no-lock",
         "--option", "rclone.program=\(try Self.quoted(rclonePath))",
         "--repo", "rclone:\(remote):\(path)"]
    }

    static func restoreArguments(names: [String], folder: String, snapshotID: String,
                                 target: URL, existingFiles: ExistingFiles) -> [String] {
        ["restore", "--target", target.path, "--overwrite", existingFiles.rawValue]
            + names.flatMap { ["--include", "/" + escapedPattern($0)] }
            + ["--", "\(snapshotID):\(folder)"]
    }

    /// restic splits `rclone.program` into words the way a shell does, and the
    /// rclone Nimbus downloads is under `Application Support`.
    static func quoted(_ path: String) throws(ResticError) -> String {
        if !path.contains("'") { return "'\(path)'" }
        if !path.contains("\"") { return "\"\(path)\"" }
        throw .unusableRclonePath(path)
    }

    /// `--include` takes a pattern; this makes it match `name` only.
    static func escapedPattern(_ name: String) -> String {
        var escaped = ""
        for character in name {
            if "\\*?[]".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    /// Settings the user exported for their own restic (another repository,
    /// another password) must not reach this one. The cache folder is kept.
    static func childEnvironment(_ base: [String: String]) -> [String: String] {
        var environment = base.filter { !$0.key.hasPrefix("RESTIC_") || $0.key == "RESTIC_CACHE_DIR" }
        // Progress messages per second; restic sends up to 60.
        environment["RESTIC_PROGRESS_FPS"] = "4"
        return environment
    }

    // MARK: - Output

    static func entries(from lines: [String], inside folder: String) throws(ResticError) -> [ResticEntry] {
        struct Header: Decodable { let struct_type: String? }
        let decoder = JSONDecoder()
        var entries: [ResticEntry] = []
        var folderExists = folder == "/"
        for line in lines {
            let data = Data(line.utf8)
            guard let header = try? decoder.decode(Header.self, from: data) else { throw .unreadableOutput }
            guard header.struct_type == "node" else { continue }
            guard let entry = try? decoder.decode(ResticEntry.self, from: data) else { throw .unreadableOutput }
            // restic lists the folder itself before what is in it.
            if entry.path == folder { folderExists = true } else { entries.append(entry) }
        }
        // restic succeeds, listing nothing, when the path isn't there.
        guard folderExists else { throw .pathNotFound(folder) }
        return entries
    }

    private struct RestoreMessage: Decodable {
        let message_type: String
        let percent_done: Double?
        let total_files: Int?
        let files_restored: Int?
        let files_skipped: Int?
        let total_bytes: Int64?
        let bytes_restored: Int64?

        init?(_ line: String) {
            guard let message = try? JSONDecoder().decode(Self.self, from: Data(line.utf8)) else { return nil }
            self = message
        }

        var progress: ResticRestoreProgress {
            ResticRestoreProgress(fraction: min(max(percent_done ?? 0, 0), 1),
                                  bytesRestored: bytes_restored ?? 0, totalBytes: total_bytes ?? 0)
        }
    }

    // MARK: - Paths

    static func normalized(_ folder: String) -> String {
        "/" + folder.split(separator: "/").joined(separator: "/")
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/\(name)" : "\(folder)/\(name)"
    }
}
