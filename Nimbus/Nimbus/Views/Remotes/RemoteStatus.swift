import SwiftUI

enum RemoteStatus: Equatable, Sendable {
    case unknown
    case connected
    case authNeeded
    /// The host could not be reached at all (refused, no route, DNS). Kept
    /// apart from `.error` because the fix is "be on the right network",
    /// not "change a setting", and Home words it that way.
    case unreachable(reason: String)
    case error(reason: String)

    /// True when the last probe failed (auth, unreachable, or error).
    var isFailure: Bool {
        switch self {
        case .unknown, .connected: return false
        case .authNeeded, .unreachable, .error: return true
        }
    }

    /// Plain-language status, the same words Home and the menu bar use.
    var shortText: String {
        switch self {
        case .unknown:
            return String(localized: "Cloud checking", defaultValue: "Checking…",
                          comment: "Status of a cloud whose connection Nimbus is still checking. Short, shown on a row.")
        case .connected:
            return String(localized: "Cloud ready", defaultValue: "Ready",
                          comment: "Status of a cloud that is connected and working. Short, shown on a row.")
        case .authNeeded:
            return String(localized: "Needs sign-in",
                          comment: "Status of a cloud whose sign-in has expired, so the person has to sign in again. Short, shown on a row.")
        case .unreachable:
            return Self.unreachableText
        case .error:
            return String(localized: "Can't connect",
                          comment: "Status of a cloud that Nimbus could not connect to, for a reason other than the network or an expired sign-in. Short, shown on a row.")
        }
    }

    private static var unreachableText: String {
        String(localized: "Can't reach this server right now",
               comment: "Status of a cloud whose server could not be reached at all (no network, wrong address). The person should check the network, not a setting.")
    }

    var tintColor: Color {
        switch self {
        case .unknown: return DesignSystem.Color.semantic.textSecondary
        case .connected: return DesignSystem.Color.semantic.statusOK
        case .authNeeded: return DesignSystem.Color.semantic.statusWarning
        case .unreachable: return DesignSystem.Color.semantic.statusMuted
        case .error: return DesignSystem.Color.semantic.statusError
        }
    }

    /// The Stratosphere status this maps to. "Checking" and "can't reach"
    /// share the quiet tone: neither is something the user must fix.
    var stratosphere: StratosphereStatus {
        switch self {
        case .unknown, .unreachable: return .muted
        case .connected: return .ok
        case .authNeeded: return .warning
        case .error: return .error
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .unknown:
            return String(localized: "Status checking",
                          comment: "VoiceOver label for a cloud whose connection Nimbus is still checking.")
        case .connected: return shortText
        case .authNeeded:
            return String(localized: "Sign in required",
                          comment: "VoiceOver label for a cloud whose sign-in has expired.")
        case .unreachable: return Self.unreachableText
        case .error(let reason):
            return String(localized: "Can't connect: \(reason)",
                          comment: "VoiceOver label for a cloud Nimbus could not connect to. The text after the colon is the reason, as the service or rclone gave it.")
        }
    }
}
