import Foundation
import Observation

/// Switches how Finder shows a cloud's Google documents (#343), for the menus
/// on the cloud's page and in Settings › Finder. Both can be open at once.
@MainActor
@Observable
final class GoogleDocumentsModel {
    struct Change: Equatable, Sendable {
        var cloud: String
        var target: GoogleDocumentMode
    }

    private(set) var running: Change?

    @ObservationIgnored private let mode: (String) -> GoogleDocumentMode?
    @ObservationIgnored private let perform: (Change) async -> GoogleDocumentSwitch.Outcome

    /// - Parameter mode: a cloud's mode, nil when it has no Google documents
    ///   to show or the modes can't be read: then it has no menu.
    init(mode: @escaping (String) -> GoogleDocumentMode?,
         perform: @escaping (Change) async -> GoogleDocumentSwitch.Outcome) {
        self.mode = mode
        self.perform = perform
    }

    static func live(daemon: RcloneDaemon, bridge: FileProviderBridge, settings: AppSettings) -> GoogleDocumentsModel {
        GoogleDocumentsModel(mode: { cloud in
            guard case .loaded(let modes) = GoogleDocumentModeStore.shared?.state(),
                  let entries = CloudCapabilities.shared?.entries(),
                  MemberRouter(remoteName: cloud, entries: entries).reachesDrive() else { return nil }
            return modes.mode(for: cloud)
        }, perform: { change in
            await bridge.switchGoogleDocuments(of: change.cloud, to: change.target, client: daemon.client, settings: settings)
        })
    }

    /// What the cloud's menu shows, during a switch already the new value. Nil
    /// when the cloud has no menu.
    func shown(for cloud: String) -> GoogleDocumentMode? {
        mode(cloud).map { running?.cloud == cloud ? running?.target ?? $0 : $0 }
    }

    /// Home's tip that there are links, about the first of `clouds` still on
    /// copies. One id for all of them: dismissed, it stays away.
    func tip(for clouds: [String]) -> CloudSummary.FinderTip? {
        guard let cloud = clouds.first(where: { shown(for: $0) == .copies }) else { return nil }
        return .init(id: "gdoclinks", cloud: cloud,
                     title: String(localized: "Google documents can show as links in Finder", comment: "Home suggestion title."),
                     message: String(localized: "Links open in your browser and are always up to date. \(cloud) still shows copies.",
                                     comment: "Home suggestion text, about Google documents in Finder. The text is the cloud's name."))
    }

    /// Starts the switch, one at a time, and returns what to report if it
    /// fails. `running` is set at once: the menu would otherwise show the old
    /// value between the question closing and the switch beginning.
    func run(_ change: Change) -> Task<FinderModeModel.Report?, Never>? {
        guard running == nil, let mode = mode(change.cloud), mode != change.target else { return nil }
        running = change
        return Task {
            defer { running = nil }
            return Self.report(for: await perform(change), cloud: change.cloud)
        }
    }

    static func report(for outcome: GoogleDocumentSwitch.Outcome, cloud: String) -> FinderModeModel.Report? {
        let message: String
        switch outcome {
        case .switched: return nil
        case .editsWaiting: return FinderModeModel.report(for: .refused(clouds: [cloud]), turningOn: true)
        case .unavailable:
            message = String(localized: "Finder can't reload \(cloud) right now. Nothing was changed.",
                             comment: "Alert after changing how Google documents show in Finder failed. The text is the cloud's name.")
        case .listingFailed:
            message = String(localized: "Nimbus couldn't reach \(cloud). Nothing was changed.",
                             comment: "Alert after changing how Google documents show in Finder failed. The text is the cloud's name.")
        case .saveFailed:
            message = String(localized: "Nimbus couldn't save the change. Finder shows Google documents as before.",
                             comment: "Alert after changing how Google documents show in Finder failed.")
        }
        return .init(title: String(localized: "Couldn't change how Google documents show",
                                   comment: "Title of an alert: switching Google documents in Finder between links and copies failed."),
                     message: message, canRetry: true, keptAt: [])
    }
}
