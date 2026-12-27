import Foundation

/// What taking a cloud out of Finder needs from macOS, so the decision can be
/// tested without File Provider (`FileProviderBridge` is the real one).
@MainActor
protocol CloudHidingHost: AnyObject {
    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting
    /// Removes the cloud's domain. macOS keeps edits that weren't uploaded;
    /// the URL says where, if there were any.
    @discardableResult
    func removeDomain(identifier: String, lettingGo: Bool) async throws -> URL?
}

/// Hiding a cloud from Finder, or deleting its Finder setup, must not throw
/// away edits that haven't uploaded (#284). With none waiting the domain is
/// removed as it always was. With some the user decides first: wait for the
/// upload, or remove and keep the edits (`keepingEdits`).
enum HidingCloud {
    enum Outcome: Equatable {
        /// `keptAt`: where macOS kept edits that weren't uploaded.
        case removed(keptAt: URL?)
        /// Edits are waiting and the user hasn't chosen to keep them: nothing was removed.
        case editsWaiting
    }

    /// Edits waiting in `name`. An unreadable pending set counts as waiting.
    @MainActor
    static func hasWaitingEdits(_ name: String, host: some CloudHidingHost) async -> Bool {
        await host.waitingEdits(in: name) != .none
    }

    /// The clouds among `names` that have edits waiting, in order.
    @MainActor
    static func cloudsWithEdits(_ names: [String], host: some CloudHidingHost) async -> [String] {
        var result: [String] = []
        for name in names where await hasWaitingEdits(name, host: host) { result.append(name) }
        return result
    }

    /// Checked again here, right before the removal, in case edits arrived
    /// since the user was asked. Keeping skips the check, and so does letting
    /// go: with the drive gone, the check may never succeed. Either way the
    /// removal itself keeps edits, so ones that arrive after the check aren't lost.
    @MainActor
    static func remove(_ name: String, lettingGo: Bool, keepingEdits: Bool,
                       host: some CloudHidingHost) async throws -> Outcome {
        if !lettingGo, !keepingEdits, await hasWaitingEdits(name, host: host) { return .editsWaiting }
        let kept = try await host.removeDomain(identifier: name, lettingGo: lettingGo)
        return .removed(keptAt: kept)
    }
}

/// `HidingCloud.remove` found edits that weren't uploaded and wasn't told to keep them.
struct CloudEditsWaiting: LocalizedError {
    let cloud: String

    var errorDescription: String? {
        String(localized: "Changes in \(cloud) arrived that haven't been uploaded yet. Nothing was removed.",
               comment: "Error when hiding a cloud from Finder: changes were made after Nimbus asked, and they haven't been uploaded. The text is the cloud's name.")
    }
}
