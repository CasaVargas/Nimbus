import Foundation
import RcloneKit

/// An error that carries the text rclone (or the mount tool) printed, as it
/// came. `RcloneError` conforms here; the app's own error types conform where
/// they are declared.
protocol RcloneTextCarrying: Error {
    var rcloneText: String? { get }
}

extension RcloneError: RcloneTextCarrying {
    var rcloneText: String? {
        if case .requestFailed(_, let message) = self { message } else { nil }
    }
}

/// What an error means, read from its type, its codes and rclone's own text.
/// Never from `localizedDescription`: that is Nimbus's wording, and it changes
/// with the app's language.
enum ErrorSignals {
    /// Words in rclone's own (English) output that mean "sign in again".
    static let signInWords = ["auth", "unauthorized", "token", "sign in", "401", "403", "oauth"]
    /// Words in rclone's own (English) output that mean "can't reach the cloud".
    static let networkWords = ["network", "connection", "offline", "reach", "unreachable"]
    /// Words in rclone's own (English) output that mean a call failed for a
    /// reason that passes: a rate limit, a server error, a timeout. Wider than
    /// `networkWords`, and without any sign-in word: Drive's permission text
    /// carries `403`.
    static let transientWords = [
        "ratelimitexceeded", "rate limit exceeded", "googleapi: error 5", "got http response code 5",
        "googleapi: error 429", "too_many_requests", "too_many_write_operations",
        "timeout", "deadline exceeded", "no such host",
    ]

    /// Codes whose macOS English text held a sign-in word, so they have always
    /// been sign-in failures. Derived from Foundation's own text for every
    /// code; `userAuthenticationRequired` is the one with no such text.
    static let signInURLCodes: [URLError.Code] = [.userAuthenticationRequired, .serverCertificateHasUnknownRoot]
    static let signInPOSIXCodes: [POSIXErrorCode] = [.EAUTH, .ENEEDAUTH]

    /// Codes whose macOS English text held a network word.
    static let networkURLCodes: [URLError.Code] = [
        .notConnectedToInternet, .networkConnectionLost, .secureConnectionFailed,
        .backgroundSessionWasDisconnected, .callIsActive, .dataNotAllowed,
        .appTransportSecurityRequiresSecureConnection, .cannotLoadFromNetwork,
    ]
    static let networkPOSIXCodes: [POSIXErrorCode] = [
        .ECONNREFUSED, .ENETUNREACH, .ENETDOWN, .ENETRESET, .ECONNABORTED, .ECONNRESET,
    ]

    /// The text rclone or the mount tool reported: what any
    /// `RcloneTextCarrying` error carries. Nil otherwise.
    static func rcloneText(_ error: Error) -> String? {
        (error as? RcloneTextCarrying)?.rcloneText
    }

    static func isDirectoryNotFound(_ error: Error) -> Bool {
        rcloneText(error)?.lowercased().contains("directory not found") ?? false
    }

    /// rclone's "is a file not a directory": the target named a file.
    static func isFile(_ error: Error) -> Bool {
        rcloneText(error)?.lowercased().contains("is a file") ?? false
    }

    /// rclone's own (English) text for a run stopped by `--max-delete`: the
    /// stats' last error reads "--max-delete threshold reached" (the job error
    /// itself is just "failed to delete N files").
    static func isRemovalLimit(_ texts: String?...) -> Bool {
        texts.contains { $0?.lowercased().contains("max-delete") ?? false }
    }

    /// rclone's own (English) text for a copied file whose checksum didn't
    /// match (`corrupted on transfer: md5 hashes differ src(…) … vs dst(…) …`).
    /// A size mismatch ("sizes differ") is not a checksum mismatch.
    static func isHashMismatch(_ text: String?) -> Bool {
        contains(["hashes differ", "hash differ"], in: text)
    }

    static func httpStatus(_ error: Error) -> Int? {
        if let rclone = error as? RcloneError, case .requestFailed(let status, _) = rclone {
            return status
        }
        return nil
    }

    static func isSignIn(_ error: Error) -> Bool {
        if let status = httpStatus(error), status == 401 || status == 403 { return true }
        if let url = error as? URLError, signInURLCodes.contains(url.code) { return true }
        if hasPOSIXCode(error, signInPOSIXCodes) { return true }
        return contains(signInWords, in: rcloneText(error))
    }

    static func isNetwork(_ error: Error) -> Bool {
        if let url = error as? URLError, networkURLCodes.contains(url.code) { return true }
        if hasPOSIXCode(error, networkPOSIXCodes) { return true }
        return contains(networkWords, in: rcloneText(error))
    }

    /// A failure that passes: no network, or rclone's text for a rate limit, a
    /// server error or a timeout (Go's runtime, Google's and Dropbox's own
    /// words).
    static func isTransient(_ error: Error) -> Bool {
        isNetwork(error) || contains(transientWords, in: rcloneText(error))
    }

    /// Drive's own "404 not found" for an object, which rclone's rc sends as a
    /// 500 because it isn't `fs.ErrorObjectNotFound` (`googleapi: Error 404:
    /// File not found: <id>., notFound`).
    static func isRemoteNotFound(_ error: Error) -> Bool {
        contains(["googleapi: error 404"], in: rcloneText(error))
    }

    /// True when `error` is a POSIX error with one of `codes`, however it was
    /// bridged (`POSIXError`, or an `NSError` in `NSPOSIXErrorDomain`).
    static func hasPOSIXCode(_ error: Error, _ codes: [POSIXErrorCode]) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSPOSIXErrorDomain else { return false }
        return codes.contains { $0.rawValue == Int32(truncatingIfNeeded: ns.code) }
    }

    private static func contains(_ words: [String], in text: String?) -> Bool {
        guard let lower = text?.lowercased() else { return false }
        return words.contains { lower.contains($0) }
    }
}
