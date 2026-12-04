import Foundation
import Observation
import os

/// Frees downloaded files by each cloud's rule (#207, spec:
/// 2026-11-30-auto-free-downloads-design.md): at launch, then every 30
/// minutes while Nimbus runs. Uses the same source as Settings › Storage.
@MainActor
@Observable
final class AutoFreeRunner {
    struct Report: Equatable {
        var freed: [String: Int] = [:]
        /// Files the system kept (open, unsynced edits). Not an error.
        var kept: [String: Int] = [:]
    }

    static let interval: Duration = .seconds(30 * 60)

    @ObservationIgnored private let source: DownloadedStorageModel.Source
    @ObservationIgnored private let rules: () -> [String: AutoFreeRule]
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "auto-free")

    private(set) var isRunning = false
    /// Set by `start` until its first run has begun, so a background launch
    /// doesn't quit in between.
    private(set) var firstRunPending = false
    var isBusy: Bool { isRunning || firstRunPending }

    init(source: DownloadedStorageModel.Source, rules: @escaping () -> [String: AutoFreeRule],
         now: @escaping () -> Date = Date.init) {
        self.source = source
        self.rules = rules
        self.now = now
    }

    /// One pass over the clouds that have a rule and a Finder drive. A call
    /// while a pass is running returns at once with an empty report.
    @discardableResult
    func runOnce() async -> Report {
        firstRunPending = false
        guard !isRunning else { return Report() }
        let active = rules().filter { !$0.value.isOff }
        guard !active.isEmpty else { return Report() }
        isRunning = true
        defer { isRunning = false }

        var report = Report()
        // A rule for a cloud without a registered drive (removed, hidden,
        // its drive not connected) is skipped.
        let domains = Set(await source.domains())
        for (remote, rule) in active.sorted(by: { $0.key < $1.key }) where domains.contains(remote) {
            let entries = await source.entries(remote)
            let plan = AutoFree.plan(entries, pinned: source.pins(remote), rule: rule, now: now())
            guard !plan.isEmpty else { continue }
            let refused = await source.evict(remote, plan)
            report.freed[remote] = plan.count - refused
            report.kept[remote] = refused
            logger.info("\(remote, privacy: .private): freed \(plan.count - refused), kept \(refused)")
        }
        return report
    }

    func start() {
        guard loop == nil else { return }
        firstRunPending = true
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runOnce()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        firstRunPending = false
    }
}
