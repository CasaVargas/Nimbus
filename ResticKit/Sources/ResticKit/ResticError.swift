import Foundation

/// Why a restic call failed. The app words these for people; the text carried
/// here is restic's or rclone's own English.
public enum ResticError: Error, Equatable, Sendable {
    /// The restic binary could not be started. `reason` is the system's text.
    case couldNotStart(reason: String)
    /// Older than `ResticVersion.minimum`, or not restic at all (nil).
    case unsupportedVersion(ResticVersion?)
    /// Empty, too long, or with a line break, which restic can't read.
    case invalidPassword
    case wrongPassword
    /// Nothing at this path is a restic repository.
    case repositoryNotFound
    case repositoryLocked
    /// The snapshot has no such file or folder.
    case pathNotFound(String)
    /// The rclone path can't be written as a restic option.
    case unusableRclonePath(String)
    case unreadableOutput
    /// Some files were restored and these were not.
    case incompleteRestore(failedItems: [String], message: String)
    /// Anything else. `rcloneMessage` is the last thing rclone logged, which
    /// is where an unreachable or signed-out cloud explains itself.
    case failed(exitCode: Int32, message: String, rcloneMessage: String?)

    static func from(exitCode: Int32, errorOutput: String) -> ResticError {
        let output = ErrorOutput(errorOutput)
        switch exitCode {
        case 10: return .repositoryNotFound
        case 11: return .repositoryLocked
        case 12: return .wrongPassword
        default: break
        }
        // restic 0.17.0 exits with 1 for a wrong password.
        if output.message.contains("wrong password or no key found") { return .wrongPassword }
        if !output.failedItems.isEmpty {
            return .incompleteRestore(failedItems: output.failedItems, message: output.message)
        }
        return .failed(exitCode: exitCode, message: output.message, rcloneMessage: output.rcloneMessage)
    }

    /// restic's stderr: JSON messages, `rclone: …` lines passed on from the
    /// rclone it started, and plain text.
    private struct ErrorOutput {
        var message = ""
        var rcloneMessage: String?
        var failedItems: [String] = []

        private struct Message: Decodable {
            struct Detail: Decodable { let message: String? }
            let message_type: String
            let message: String?
            let error: Detail?
            let item: String?
        }

        init(_ text: String) {
            var exitMessage: String?
            var lastLine = ""
            for line in text.split(whereSeparator: \.isNewline).map(String.init) {
                if line.hasPrefix("{"), let json = try? JSONDecoder().decode(Message.self, from: Data(line.utf8)) {
                    if json.message_type == "exit_error" {
                        exitMessage = json.message
                    } else if json.message_type == "error" {
                        if let item = json.item, !item.isEmpty, !failedItems.contains(item) { failedItems.append(item) }
                        if let detail = json.error?.message { lastLine = detail }
                    }
                } else if line.hasPrefix("rclone: ") {
                    rcloneMessage = String(line.dropFirst("rclone: ".count))
                } else {
                    lastLine = line
                }
            }
            message = exitMessage ?? lastLine
            if message.hasPrefix("Fatal: ") { message.removeFirst("Fatal: ".count) }
        }
    }
}
