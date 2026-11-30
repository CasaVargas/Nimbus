import Foundation
import Network
import Observation
import os

/// Holds back work the user didn't start (scheduled backups) on an iPhone
/// hotspot (expensive) or in Low Data Mode (constrained). Work the user
/// starts, such as Back Up Now or a Shortcuts run, is never held back.
@Observable
@MainActor
final class BackgroundWorkHold {
    private(set) var isExpensive = false
    private(set) var isConstrained = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "background-hold")
    /// Called when holding back stops, so held work can run.
    @ObservationIgnored var onRelease: @MainActor () -> Void = {}

    init(settings: AppSettings) {
        self.settings = settings
    }

    static func holdsBack(enabled: Bool, expensive: Bool, constrained: Bool) -> Bool {
        enabled && (expensive || constrained)
    }

    /// Scheduled work waits now.
    var isHoldingBack: Bool {
        Self.holdsBack(enabled: settings.holdsBackgroundWorkOnMeteredNetworks,
                       expensive: isExpensive, constrained: isConstrained)
    }

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive, constrained = path.isConstrained
            Task { @MainActor in self?.update(expensive: expensive, constrained: constrained) }
        }
        monitor.start(queue: DispatchQueue(label: "app.casavargas.nimbus.background-hold"))
        self.monitor = monitor
        watchSetting()
    }

    func update(expensive: Bool, constrained: Bool) {
        isExpensive = expensive
        isConstrained = constrained
        holdChanged()
    }

    /// Follows the switch in Settings; `start()` calls it.
    func watchSetting() {
        withObservationTracking {
            _ = settings.holdsBackgroundWorkOnMeteredNetworks
        } onChange: { [weak self] in
            // onChange runs before the new value is stored.
            Task { @MainActor in
                self?.holdChanged()
                self?.watchSetting()
            }
        }
    }

    /// Whether the last check held back, to see the moment it stops.
    @ObservationIgnored private var wasHoldingBack = false

    private func holdChanged() {
        let holding = isHoldingBack
        guard holding != wasHoldingBack else { return }
        wasHoldingBack = holding
        logger.info("Holding back background work: \(holding, privacy: .public)")
        if !holding { onRelease() }
    }
}
