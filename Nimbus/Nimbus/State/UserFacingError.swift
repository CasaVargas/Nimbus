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
            // %lld: rclone's numeric job id
            return String(localized: "rclone job \(e.jobID) no longer exists")
        default:
            return error.localizedDescription
        }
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
            // %lld: HTTP status; %@: rclone's message, verbatim
            return String(localized: "Request failed (\(status)): \(detail)")
        case .invalidResponse:
            return String(localized: "Invalid response from rclone")
        case .decodingError(let detail):
            // %@: the decoder's own detail
            return String(localized: "Failed to decode response: \(detail)")
        }
    }

    /// RcloneKit's two stand-in messages are words of ours, not rclone's.
    private static func payload(_ message: String) -> String {
        switch message {
        case RcloneError.jobFailedMessage: String(localized: "Job failed")
        case RcloneError.searchFailedMessage: String(localized: "Search failed")
        default: message
        }
    }
}
