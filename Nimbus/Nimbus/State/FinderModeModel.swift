import Foundation
import Observation

/// Settings › Finder › Combine clouds into one Finder location (#244): the
/// saved mode, the question before a switch, and what the switch reported.
/// Shared by Settings › Finder and Settings › Storage, whose drive choice is
/// disabled while the mode is on.
@MainActor
@Observable
final class FinderModeModel {
    /// What a switch reported, worded for an alert. nil when there's nothing
    /// to say.
    struct Report: Equatable {
        var title: String
        var message: String
        /// Nothing changed; trying again may work.
        var canRetry: Bool
        /// Where macOS kept edits that weren't uploaded.
        var keptAt: [URL]
    }

    /// The saved mode.
    private(set) var combine: Bool
    private(set) var isSwitching = false
    /// The mode asked for, waiting for the person to confirm.
    var confirming: Bool?
    var report: Report?
    /// The last switch's target, for Try Again.
    private(set) var lastTarget: Bool?

    @ObservationIgnored private let store: FinderModeStore
    @ObservationIgnored private let perform: @MainActor (Bool) async throws -> FinderModeSwitch.Outcome

    /// - Parameter perform: runs the switch
    ///   (`FileProviderBridge.switchFinderMode`); throws when the clouds
    ///   can't be listed, before anything changes.
    init(store: FinderModeStore, perform: @escaping @MainActor (Bool) async throws -> FinderModeSwitch.Outcome) {
        self.store = store
        self.perform = perform
        combine = store.combine
    }

    /// The live switch: lists the clouds, then runs it.
    static func live(daemon: RcloneDaemon, bridge: FileProviderBridge, settings: AppSettings) -> FinderModeModel {
        FinderModeModel(store: .shared) { target in
            let remotes = try await daemon.client.listRemotes()
            return await bridge.switchFinderMode(to: target, remotes: remotes, settings: settings)
        }
    }

    /// Reads the saved mode again: a switch a crash interrupted is finished
    /// by a reconcile, which never changes the mode.
    func refresh() {
        combine = store.combine
    }

    /// The toggle: asks before switching.
    func request(_ target: Bool) {
        guard target != combine, !isSwitching else { return }
        confirming = target
    }

    /// The question's button. It passes the mode it asked about: the alert
    /// clears `confirming` as it closes, before the button's task runs.
    func confirm(_ target: Bool) async {
        confirming = nil
        guard target != combine else { return }
        await run(target)
    }

    func retry() async {
        guard let lastTarget else { return }
        report = nil
        await run(lastTarget)
    }

    private func run(_ target: Bool) async {
        guard !isSwitching else { return }
        isSwitching = true
        defer { isSwitching = false }
        lastTarget = target
        let outcome: FinderModeSwitch.Outcome?
        do {
            outcome = try await perform(target)
        } catch {
            outcome = nil
        }
        combine = store.combine
        report = Self.report(for: outcome, turningOn: target)
    }

    // MARK: Wording

    /// The one location's name in Finder. Not localized, so its folder's path
    /// never changes (`FinderModePlanner.displayName`).
    static let locationName = FinderModePlanner.locationName

    /// - Parameter outcome: nil when the clouds couldn't be listed.
    static func report(for outcome: FinderModeSwitch.Outcome?, turningOn: Bool) -> Report? {
        let failedTitle = turningOn
            ? String(localized: "Couldn't combine your clouds",
                     comment: "Title of an alert: turning on Combine clouds into one Finder location failed.")
            : String(localized: "Couldn't separate your clouds",
                     comment: "Title of an alert: turning off Combine clouds into one Finder location failed, so each cloud didn't get its own Finder location back.")
        guard let outcome else {
            return Report(title: failedTitle,
                          message: String(localized: "Nimbus couldn't read your list of clouds. Nothing was changed.",
                                          comment: "Alert after a failed switch of Combine clouds into one Finder location."),
                          canRetry: true, keptAt: [])
        }
        switch outcome {
        case .refused(let clouds):
            let names = ListFormatter.localizedString(byJoining: clouds)
            return Report(
                title: String(localized: "Changes are still uploading",
                              comment: "Title of an alert: Combine clouds into one Finder location can't be switched yet because edits made in Finder haven't been uploaded."),
                message: String(localized: "Changes in \(names) haven't been uploaded yet. Nothing was changed. Try again once they're uploaded.",
                                comment: "Alert when Combine clouds into one Finder location can't be switched yet. The text is one or more cloud names, such as Work and Personal."),
                canRetry: true, keptAt: [])
        case .addFailed(let domain):
            let name = domain == OneLocation.domain ? locationName : domain
            return Report(
                title: failedTitle,
                message: String(localized: "Finder couldn't add \(name). Nothing was changed.",
                                comment: "Alert after a failed switch of Combine clouds into one Finder location. The text is the name of a Finder location: a cloud's name, or All Clouds."),
                canRetry: true, keptAt: [])
        case .unavailable:
            return Report(
                title: failedTitle,
                message: String(localized: "Finder didn't answer. Nothing was changed.",
                                comment: "Alert after a failed switch of Combine clouds into one Finder location: macOS couldn't list Nimbus's Finder locations."),
                canRetry: true, keptAt: [])
        case .switched(let keptAt, let held):
            guard !keptAt.isEmpty || !held.isEmpty else { return nil }
            var parts: [String] = []
            if !keptAt.isEmpty {
                let places = ListFormatter.localizedString(byJoining: keptAt.map { ($0.path as NSString).abbreviatingWithTildeInPath })
                parts.append(String(localized: "Changes that weren't uploaded were kept in \(places).",
                                    comment: "After switching Combine clouds into one Finder location. The text is one or more folder paths."))
            }
            if !held.isEmpty {
                let names = ListFormatter.localizedString(byJoining: held.map { $0 == OneLocation.domain ? locationName : $0 })
                parts.append(String(localized: "Changes waiting in \(names) are uploaded first. Nimbus removes the old Finder location after that.",
                                    comment: "After switching Combine clouds into one Finder location. The text is one or more Finder location names: cloud names, or All Clouds."))
            }
            return Report(
                title: turningOn
                    ? String(localized: "Your clouds are combined", comment: "Title of an alert after Combine clouds into one Finder location was turned on.")
                    : String(localized: "Your clouds are separate again", comment: "Title of an alert after Combine clouds into one Finder location was turned off: each cloud has its own Finder location again."),
                message: parts.joined(separator: " "),
                canRetry: false, keptAt: keptAt)
        }
    }

    /// Why the option is off and disabled: the one location is on this Mac,
    /// and new Finder drives go on a drive (spec, "External drives").
    static func disabledReason(driveName: String?) -> String? {
        guard let driveName else { return nil }
        return String(localized: "Off while new Finder drives are kept on \(driveName). The combined location is on this Mac. Change it in Settings › Storage.",
                      comment: "Under Combine clouds into one Finder location in Settings, when it can't be turned on. The text is the name of a disk.")
    }

    /// A cloud on a drive keeps its own location while the option is on.
    static func staysSeparateNote(driveName: String) -> String {
        String(localized: "Kept on \(driveName), so it has its own Finder location.",
               comment: "Under a cloud in Settings › Finder while Combine clouds into one Finder location is on. The text is the name of a disk.")
    }
}
