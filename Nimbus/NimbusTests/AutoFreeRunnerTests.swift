import Foundation
import Testing

@testable import Nimbus

/// #207 part 2: stored rules, the runner and the background quit decision.
@MainActor
@Suite("Auto free runner")
struct AutoFreeRunnerTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private final class Fake {
        var entries: [String: [MaterializedEntry]] = [:]
        var refuse: Set<String> = []
        var evicted: [String: [String]] = [:]
        var gate: CheckedContinuation<Void, Never>?
        var holdsEvict = false
    }

    private static func old(_ id: String) -> MaterializedEntry {
        MaterializedEntry(identifier: id, filename: id, size: 1_000, isFolder: false,
                          lastUsed: now.addingTimeInterval(-100 * 86_400))
    }

    private func runner(_ fake: Fake, rules: [String: AutoFreeRule]) -> AutoFreeRunner {
        AutoFreeRunner(source: .init(
            domains: { Array(fake.entries.keys) },
            entries: { fake.entries[$0] ?? [] },
            pins: { _ in [] },
            evict: { remote, ids in
                if fake.holdsEvict { await withCheckedContinuation { fake.gate = $0 } }
                fake.evicted[remote, default: []] += ids
                return ids.filter(fake.refuse.contains).count
            }
        ), rules: { rules }, now: { Self.now })
    }

    @Test func rulesRoundTripThroughSettings() {
        let defaults = UserDefaults(suiteName: "autofree-\(UUID().uuidString)")!
        let rule = AutoFreeRule(unopenedDays: 30, limitBytes: 50_000_000_000)
        AppSettings(defaults: defaults).autoFreeRules = ["Drive": rule]
        #expect(AppSettings(defaults: defaults).autoFreeRules == ["Drive": rule])
        #expect(AppSettings(defaults: UserDefaults(suiteName: "autofree-\(UUID().uuidString)")!).autoFreeRules.isEmpty)
    }

    @Test func freesOnlyCloudsWithARuleAndADrive() async {
        let fake = Fake()
        fake.entries = ["Drive": [Self.old("Drive:a")], "Box": [Self.old("Box:a")], "Off": [Self.old("Off:a")]]
        let report = await runner(fake, rules: [
            "Drive": AutoFreeRule(unopenedDays: 30),
            "Off": AutoFreeRule(),
            "Gone": AutoFreeRule(unopenedDays: 7),
        ]).runOnce()
        #expect(fake.evicted == ["Drive": ["Drive:a"]])
        #expect(report.freed == ["Drive": 1])
    }

    @Test func refusalsCountAsKept() async {
        let fake = Fake()
        fake.entries = ["Drive": [Self.old("Drive:a"), Self.old("Drive:open")]]
        fake.refuse = ["Drive:open"]
        let report = await runner(fake, rules: ["Drive": AutoFreeRule(unopenedDays: 7)]).runOnce()
        #expect(report.freed == ["Drive": 1])
        #expect(report.kept == ["Drive": 1])
    }

    @Test func runsDoNotOverlap() async {
        let fake = Fake()
        fake.entries = ["Drive": [Self.old("Drive:a")]]
        fake.holdsEvict = true
        let runner = runner(fake, rules: ["Drive": AutoFreeRule(unopenedDays: 7)])
        let first = Task { await runner.runOnce() }
        while fake.gate == nil { await Task.yield() }
        #expect(runner.isBusy)
        #expect(await runner.runOnce() == AutoFreeRunner.Report())
        fake.gate?.resume()
        _ = await first.value
        #expect(fake.evicted["Drive"] == ["Drive:a"])
        #expect(!runner.isBusy)
    }

    @Test func startIsBusyUntilItsFirstRunEnds() async {
        let fake = Fake()
        fake.entries = ["Drive": [Self.old("Drive:a")]]
        let runner = runner(fake, rules: ["Drive": AutoFreeRule(unopenedDays: 7)])
        runner.start()
        #expect(runner.isBusy)
        while fake.evicted.isEmpty { await Task.yield() }
        while runner.isBusy { await Task.yield() }
        runner.stop()
        #expect(fake.evicted["Drive"] == ["Drive:a"])
    }

    @Test func theQuitDecisionWaitsForARun() {
        func decide(_ busy: Bool) -> Bool {
            BackgroundQuitDecision.shouldQuit(isBackgroundLaunch: true, userTookOver: false, schedulerStarted: true,
                                              isCatchUpPending: false, isBackupBusy: false,
                                              isAutoFreeBusy: busy, elapsed: 120)
        }
        #expect(!decide(true))
        #expect(decide(false))
    }
}
