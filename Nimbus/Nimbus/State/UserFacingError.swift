import Foundation
import RcloneKit

/// The one place an error becomes a sentence a person reads. RcloneKit stays
/// unlocalized (it is also built into the File Provider extension), so the
/// app words its errors here. rclone's own message is carried verbatim:
/// it is interpolated, never used as a format string.
enum UserFacingError {
    static func text(_ error: Error) -> String {
        switch error {
        case let e as RcloneError: return rcloneText(e)
        case let e as RcloneJobLostError:
            return String(localized: "rclone job \(e.jobID) no longer exists",
                          comment: "Error text. The number is rclone's own job number. rclone is the name of a program and is not translated.")
        default:
            return error.localizedDescription
        }
    }

    /// A sync that reached its removal limit and stopped.
    static func removalLimitStop(limit: Int) -> String {
        String(localized: "Sync stopped: it would have removed more than \(limit) files from the destination. Nothing beyond the limit was removed. Preview the sync to check what it would remove, then raise or turn off the removal limit if that is what you want.",
               comment: "Error text of a sync that stopped at its removal limit. The number is the limit, as a count of files.")
    }

    /// Only the first line, for banners that have room for one.
    static func firstLine(_ error: Error) -> String {
        let text = text(error)
        return text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    }

    private static func rcloneText(_ error: RcloneError) -> String {
        switch error {
        case .serverNotRunning:
            return String(localized: "Rclone daemon is not running")
        case .requestFailed(let status, let message):
            let detail = payload(message)
            return String(localized: "Request failed (\(status)): \(detail)",
                          comment: "Error text. First: the HTTP status number, such as 500. Second: the message from rclone, shown as it is.")
        case .invalidResponse:
            return String(localized: "Invalid response from rclone")
        case .decodingError(let detail):
            return String(localized: "Failed to decode response: \(detail)",
                          comment: "Error text. The text is the technical detail from the decoder, shown as it is.")
        }
    }

    /// RcloneKit's two stand-in messages are words of ours, not rclone's.
    private static func payload(_ message: String) -> String {
        switch message {
        case RcloneError.jobFailedMessage: String(localized: "Job failed", comment: "Error text: a task rclone was doing (a copy, a sync or the like) failed, and it gave no reason.")
        case RcloneError.searchFailedMessage: String(localized: "Search failed")
        default: message
        }
    }
}
