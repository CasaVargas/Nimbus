import Foundation

/// Typed error pattern shared across Nimbus view models. Generalizes Phase 1's
/// `BrowserError`. The three kinds map to distinct UI affordances:
/// - `.authFailed` → "Sign In Required" + Reconnect action
/// - `.network` → "Can't Reach Cloud" + Retry action
/// - `.other` → generic banner + Retry action
///
/// Classification reads the error's type, status and codes, plus rclone's own
/// text (see `ErrorSignals`), never the localized description shown to people.
struct NimbusError: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case authFailed
        case network
        case other
    }

    let kind: Kind
    let message: String

    static func classify(_ error: Error) -> NimbusError {
        let message = error.localizedDescription
        if ErrorSignals.isSignIn(error) {
            return NimbusError(kind: .authFailed, message: message)
        }
        if ErrorSignals.isNetwork(error) || isNetworkDrive(error) {
            return NimbusError(kind: .network, message: message)
        }
        return NimbusError(kind: .other, message: message)
    }

    /// A Finder drive refused because the chosen drive is a network drive.
    /// Its English text always said "network", so it was always `.network`.
    private static func isNetworkDrive(_ error: Error) -> Bool {
        guard let unavailable = error as? ExternalStorage.Unavailable else { return false }
        return unavailable.reason.contains(ExternalStorage.Problem.network.explanation)
    }
}
