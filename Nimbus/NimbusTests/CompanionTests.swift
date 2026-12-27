import Testing
import Foundation
import RcloneKit
@testable import Nimbus

@Suite("CloudMonitor")
@MainActor
struct CloudMonitorTests {
    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    @Test func refreshLoadsListAndProbesEveryCloud() async {
        let client = MockRcloneClient()
        client.aboutResults["A:"] = .success(MockRcloneClient.emptyAbout())
        client.aboutResults["B:"] = .success(MockRcloneClient.emptyAbout())
        let status = RemoteStatusService(client: client, defaults: ScratchDefaults.make("CloudMonitor"))
        let monitor = CloudMonitor(loadRemotes: {
            [Remote(name: "A", type: "drive", config: [:]), Remote(name: "B", type: "s3", config: [:])]
        }, status: status)
        #expect(!monitor.hasLoaded)
        await monitor.refresh()
        #expect(monitor.hasLoaded)
        #expect(monitor.remotes.map(\.name) == ["A", "B"])
        #expect(Set(client.calls) == ["A:", "B:"])
    }

    @Test func failedLoadKeepsPreviousList() async {
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitor"))
        final class Flag: @unchecked Sendable { var fail = false }
        let flag = Flag()
        let monitor = CloudMonitor(loadRemotes: {
            flag.fail ? nil : [Remote(name: "A", type: "drive", config: [:])]
        }, status: status)
        await monitor.refresh()
        flag.fail = true
        await monitor.refresh()
        #expect(monitor.remotes.map(\.name) == ["A"])
    }

    @Test func refreshIfStaleSkipsFreshData() async {
        let clock = Clock()
        var loads = 0
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitor"))
        let monitor = CloudMonitor(loadRemotes: { loads += 1; return [] }, status: status, now: { clock.now })
        await monitor.refreshIfStale()
        #expect(loads == 1)
        clock.now = clock.now.addingTimeInterval(60)
        await monitor.refreshIfStale()
        #expect(loads == 1)
        clock.now = clock.now.addingTimeInterval(CloudMonitor.staleAfter)
        await monitor.refreshIfStale()
        #expect(loads == 2)
    }

    @Test func onlyRequestedRefreshesAskForAFullScan() async {
        var fullScans: [Bool] = []
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorFullScan"))
        let monitor = CloudMonitor(loadRemotes: { [] }, status: status,
                                   signalWorkingSets: { fullScans.append($0) })
        await monitor.refreshIfStale()
        await monitor.refresh()
        await monitor.refresh(fullScan: false)
        await monitor.reloadAfterWrite()
        #expect(fullScans == [false, true, false, true])
    }

    /// A routine load still recording its list must not use up the request of
    /// a config write or of a refresh that joins it.
    @Test func aRoutineLoadLeavesOthersTheirFullScan() async {
        var release: CheckedContinuation<Void, Never>?
        var fullScans: [Bool] = []
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorOverlap"))
        let monitor = CloudMonitor(loadRemotes: { [] }, status: status, afterLoad: { _ in
            if fullScans.isEmpty, release == nil { await withCheckedContinuation { release = $0 } }
        }, signalWorkingSets: { fullScans.append($0) })

        let routine = Task { await monitor.refresh(fullScan: false) }
        while release == nil { await Task.yield() }
        let joined = Task { await monitor.refresh() }
        let write = Task { await monitor.reloadAfterWrite() }
        for _ in 0..<20 { await Task.yield() }
        release?.resume()
        await routine.value
        await joined.value
        await write.value
        #expect(fullScans.first == false)
        #expect(fullScans.dropFirst() == [true, true])
    }

    @Test func concurrentRefreshesShareOneRun() async {
        var loads = 0
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitor"))
        let monitor = CloudMonitor(loadRemotes: {
            loads += 1
            try? await Task.sleep(for: .milliseconds(50))
            return []
        }, status: status)
        async let a: Void = monitor.refresh()
        async let b: Void = monitor.refresh()
        _ = await (a, b)
        #expect(loads == 1)
    }

    /// Probe client whose `about(fs:)` blocks until `release()` is called.
    private final class BlockingProbeClient: RemoteProbeClient, @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var released = false
        private(set) var probedCount = 0

        func about(fs: String) async throws -> AboutResponse {
            let shouldWait: Bool = lock.withLock {
                probedCount += 1
                return !released
            }
            if shouldWait {
                await withCheckedContinuation { cont in
                    let resumeNow: Bool = lock.withLock {
                        if released { return true }
                        continuations.append(cont)
                        return false
                    }
                    if resumeNow { cont.resume() }
                }
            }
            return MockRcloneClient.emptyAbout()
        }

        func probeRoot(fs: String) async throws {}

        func release() {
            let pending: [CheckedContinuation<Void, Never>] = lock.withLock {
                released = true
                let list = continuations
                continuations.removeAll()
                return list
            }
            for cont in pending { cont.resume() }
        }
    }

    /// A cloud kept on a drive is looked for at once and once more, since
    /// macOS can list its domain late.
    @Test func aMountedDriveReloadsAndTriesOnceMore() async {
        var loads = 0
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorMount"))
        let monitor = CloudMonitor(loadRemotes: { loads += 1; return [] }, status: status)
        await monitor.driveWasMounted(retryAfter: .milliseconds(20))
        #expect(loads == 1)
        await monitor.mountRetry?.value
        #expect(loads == 2)
        // It never joins a refresh that began before the mount.
        var release: CheckedContinuation<Void, Never>?
        var calls = 0
        let busy = CloudMonitor(loadRemotes: {
            calls += 1
            if calls == 1 { await withCheckedContinuation { release = $0 } }
            return []
        }, status: status)
        let earlier = Task { await busy.refresh() }
        while release == nil { await Task.yield() }
        await busy.driveWasMounted(retryAfter: .seconds(600))
        #expect(calls == 2)
        busy.mountRetry?.cancel()
        release?.resume()
        await earlier.value
    }

    @Test func aMountedDriveLeavesAnIdleEngineAsleep() async {
        var loads = 0
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorMount"))
        let monitor = CloudMonitor(loadRemotes: { loads += 1; return [] }, status: status)
        monitor.skipsPeriodicRefresh = { true }
        await monitor.driveWasMounted(retryAfter: .milliseconds(1))
        #expect(loads == 0 && monitor.mountRetry == nil)
    }

    @Test func reloadAfterWriteReturnsWithoutWaitingForSlowProbe() async {
        let client = BlockingProbeClient()
        defer { client.release() }
        let status = RemoteStatusService(client: client, defaults: ScratchDefaults.make("CloudMonitorReload"))
        var afterLoadSeen: [String] = []
        let monitor = CloudMonitor(
            loadRemotes: { [Remote(name: "Clouds", type: "combine", config: ["upstreams": "a=A:"])] },
            status: status,
            afterLoad: { remotes in afterLoadSeen = remotes.map(\.name) }
        )

        let started = ContinuousClock.now
        await monitor.reloadAfterWrite()
        let elapsed = ContinuousClock.now - started

        #expect(elapsed < .seconds(2))
        #expect(monitor.hasLoaded)
        #expect(monitor.remotes.map(\.name) == ["Clouds"])
        #expect(afterLoadSeen == ["Clouds"])
    }

    @Test func reloadAfterWriteDoesNotJoinStaleRefreshAndPreventsOverwrite() async {
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorStale"))
        var loadCall = 0
        var releaseFirstLoad: CheckedContinuation<[Remote]?, Never>?
        var afterLoadHistory: [[String]] = []

        let monitor = CloudMonitor(
            loadRemotes: {
                loadCall += 1
                if loadCall == 1 {
                    return await withCheckedContinuation { cont in
                        releaseFirstLoad = cont
                    }
                }
                return [
                    Remote(name: "A", type: "drive", config: [:]),
                    Remote(name: "Clouds", type: "combine", config: ["upstreams": "a=A:"]),
                ]
            },
            status: status,
            afterLoad: { remotes in afterLoadHistory.append(remotes.map(\.name)) }
        )

        let staleRefresh = Task { await monitor.refresh() }
        while releaseFirstLoad == nil {
            await Task.yield()
        }

        // Write happened while staleRefresh was in flight: reloadAfterWrite must
        // start its own load and apply the newer list immediately.
        await monitor.reloadAfterWrite()
        #expect(loadCall == 2)
        #expect(monitor.remotes.map(\.name) == ["A", "Clouds"])
        #expect(afterLoadHistory == [["A", "Clouds"]])

        // Now the stale refresh finishes with an older list; it must not overwrite
        // `remotes` or re-run `afterLoad`.
        releaseFirstLoad?.resume(returning: [Remote(name: "A", type: "drive", config: [:])])
        await staleRefresh.value

        #expect(monitor.remotes.map(\.name) == ["A", "Clouds"])
        #expect(afterLoadHistory == [["A", "Clouds"]])
    }

    @Test func reloadAfterWriteWaitsForSupersedingRefreshToApply() async {
        let probeClient = BlockingProbeClient()
        defer { probeClient.release() }
        let status = RemoteStatusService(client: probeClient, defaults: ScratchDefaults.make("CloudMonitorSupersede"))
        var loadCall = 0
        var releaseFirst: CheckedContinuation<[Remote]?, Never>?
        var releaseSecond: CheckedContinuation<[Remote]?, Never>?
        var afterLoadApplied: [[String]] = []

        let monitor = CloudMonitor(
            loadRemotes: {
                loadCall += 1
                let call = loadCall
                return await withCheckedContinuation { cont in
                    if call == 1 { releaseFirst = cont } else { releaseSecond = cont }
                }
            },
            status: status,
            afterLoad: { remotes in afterLoadApplied.append(remotes.map(\.name)) }
        )

        var reloadReturned = false
        let reloadTask = Task {
            await monitor.reloadAfterWrite()
            reloadReturned = true
        }
        while releaseFirst == nil { await Task.yield() }

        let refreshTask = Task { await monitor.refresh() }
        while releaseSecond == nil { await Task.yield() }

        // First (reloadAfterWrite) finishes loading after refresh started: superseded,
        // so reloadAfterWrite must wait until refresh's list + afterLoad are applied.
        releaseFirst?.resume(returning: [Remote(name: "FromReload", type: "drive", config: [:])])
        for _ in 0..<5 { await Task.yield() }
        #expect(!reloadReturned)
        #expect(afterLoadApplied.isEmpty)

        // Refresh finishes loading and runs afterLoad (probe blocks, shouldn't block reloadAfterWrite).
        releaseSecond?.resume(returning: [Remote(name: "FromRefresh", type: "drive", config: [:])])
        await reloadTask.value

        #expect(reloadReturned)
        #expect(monitor.remotes.map(\.name) == ["FromRefresh"])
        #expect(afterLoadApplied == [["FromRefresh"]])

        probeClient.release()
        await refreshTask.value
    }

    @Test func afterLoadRunsSeriallyAndSkipsSupersededLoads() async {
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorAfterLoad"))
        var loadCall = 0
        var afterLoadCall = 0
        var releaseSecondLoad: CheckedContinuation<[Remote]?, Never>?
        var releaseThirdLoad: CheckedContinuation<[Remote]?, Never>?
        var releaseFirstAfterLoad: CheckedContinuation<Void, Never>?
        var recordedAfterLoads: [[String]] = []
        var activeAfterLoads = 0
        var maxConcurrentAfterLoads = 0

        let monitor = CloudMonitor(
            loadRemotes: {
                loadCall += 1
                switch loadCall {
                case 1:
                    return [Remote(name: "One", type: "drive", config: [:])]
                case 2:
                    return await withCheckedContinuation { cont in releaseSecondLoad = cont }
                default:
                    return await withCheckedContinuation { cont in releaseThirdLoad = cont }
                }
            },
            status: status,
            afterLoad: { remotes in
                afterLoadCall += 1
                activeAfterLoads += 1
                maxConcurrentAfterLoads = max(maxConcurrentAfterLoads, activeAfterLoads)
                defer { activeAfterLoads -= 1 }
                if afterLoadCall == 1 {
                    await withCheckedContinuation { cont in releaseFirstAfterLoad = cont }
                }
                recordedAfterLoads.append(remotes.map(\.name))
            }
        )

        // Load 1 enters afterLoad and suspends.
        let first = Task { await monitor.reloadAfterWrite() }
        while releaseFirstAfterLoad == nil { await Task.yield() }

        // Load 2 completes loadRemotes and queues behind Load 1's afterLoad.
        let second = Task { await monitor.reloadAfterWrite() }
        while releaseSecondLoad == nil { await Task.yield() }
        releaseSecondLoad?.resume(returning: [Remote(name: "Two", type: "drive", config: [:])])
        while monitor.remotes.map(\.name) != ["Two"] { await Task.yield() }

        // Load 3 starts and supersedes Load 2 before Load 1's afterLoad finishes.
        let third = Task { await monitor.reloadAfterWrite() }
        while releaseThirdLoad == nil { await Task.yield() }
        releaseThirdLoad?.resume(returning: [Remote(name: "Three", type: "drive", config: [:])])
        while monitor.remotes.map(\.name) != ["Three"] { await Task.yield() }

        releaseFirstAfterLoad?.resume()
        await first.value
        await second.value
        await third.value

        #expect(maxConcurrentAfterLoads == 1)
        // Load 2 was superseded while waiting in the queue and skipped; Load 3 ran last.
        #expect(recordedAfterLoads == [["One"], ["Three"]])
        #expect(monitor.remotes.map(\.name) == ["Three"])
    }
}

extension CloudMonitorTests {
    @Test func afterLoadStillRunsWhenASupersedingLoadFails() async {
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorFailedSupersede"))
        var loadCall = 0
        var afterLoadCall = 0
        var releaseSecondLoad: CheckedContinuation<[Remote]?, Never>?
        var releaseThirdLoad: CheckedContinuation<[Remote]?, Never>?
        var releaseFirstAfterLoad: CheckedContinuation<Void, Never>?
        var recordedAfterLoads: [[String]] = []

        let monitor = CloudMonitor(
            loadRemotes: {
                loadCall += 1
                switch loadCall {
                case 1:
                    return [Remote(name: "One", type: "drive", config: [:])]
                case 2:
                    return await withCheckedContinuation { cont in releaseSecondLoad = cont }
                default:
                    return await withCheckedContinuation { cont in releaseThirdLoad = cont }
                }
            },
            status: status,
            afterLoad: { remotes in
                afterLoadCall += 1
                if afterLoadCall == 1 {
                    await withCheckedContinuation { cont in releaseFirstAfterLoad = cont }
                }
                recordedAfterLoads.append(remotes.map(\.name))
            }
        )

        let first = Task { await monitor.reloadAfterWrite() }
        while releaseFirstAfterLoad == nil { await Task.yield() }

        // Load 2 installs its list and queues its afterLoad behind Load 1's.
        let second = Task { await monitor.reloadAfterWrite() }
        while releaseSecondLoad == nil { await Task.yield() }
        releaseSecondLoad?.resume(returning: [Remote(name: "Two", type: "drive", config: [:])])
        while monitor.remotes.map(\.name) != ["Two"] { await Task.yield() }

        // Load 3 starts, then fails: Load 2's list stays installed, so its afterLoad must run.
        let third = Task { await monitor.reloadAfterWrite() }
        while releaseThirdLoad == nil { await Task.yield() }
        releaseThirdLoad?.resume(returning: nil)
        await third.value

        releaseFirstAfterLoad?.resume()
        await first.value
        await second.value

        #expect(recordedAfterLoads == [["One"], ["Two"]])
        #expect(monitor.remotes.map(\.name) == ["Two"])
    }
}

@Suite("AppRouter")
@MainActor
struct AppRouterTests {
    @Test func takeOnlyConsumesMatchingRoutes() {
        let router = AppRouter()
        router.pending = .addCloud
        #expect(router.take(where: { $0 != .addCloud }) == nil)
        #expect(router.pending == .addCloud)
        #expect(router.take(where: { $0 == .addCloud }) == .addCloud)
        #expect(router.pending == nil)
    }

    @MainActor @Test func windowRequestIsConsumedOnceAndOnlyWhenNoWindowIsOpen() {
        let router = AppRouter()
        #expect(!router.takeWindowRequest())
        router.pending = .backups(nil)  // a companion action: no request
        #expect(!router.takeWindowRequest())
        router.needsWindow = true
        #expect(router.takeWindowRequest())
        #expect(!router.takeWindowRequest())
        router.needsWindow = true
        router.isMainWindowOpen = true
        #expect(!router.takeWindowRequest())
        #expect(!router.needsWindow)
    }

    @Test func backupsRouteCarriesAnOptionalJob() {
        let router = AppRouter()
        let id = UUID()
        router.pending = .backups(id)
        #expect(router.take(where: { $0 == .addCloud }) == nil)
        #expect(router.take(where: { if case .backups = $0 { true } else { false } }) == .backups(id))
        #expect(AppRouter.Route.backups(nil) != .backups(id))
    }
}

@Suite("Companion glyph and headline")
@MainActor
struct CompanionGlyphTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func transfer(src: String, dst: String) -> Transfer {
        Transfer(jobID: 1, operation: .copy, srcFs: src, dstFs: dst, startedAt: now,
                 status: .active, origin: .manual, nimbusUUID: UUID(), progress: 0.5, eta: 90)
    }

    func busy(_ transfers: [Transfer]) -> CloudSummary.Busy? {
        let s = CloudSummaryBuilder.build(
            remotes: [Remote(name: "A", type: "drive", config: [:]), Remote(name: "B", type: "s3", config: [:])],
            statuses: ["A": .connected, "B": .connected], quotas: [:], activeTransfers: transfers,
            isInFinder: { _ in true }, providerName: { $0 }, lastConnected: [:],
            dismissedSuggestions: [], daemon: .connected, now: now)
        if case .busy(let b) = s.overall { return b }
        return nil
    }

    @Test func uploadToACloudPointsUpAndFocusesDestination() {
        let b = busy([transfer(src: "A:x", dst: "B:y")])
        #expect(b?.direction == .up)
        #expect(b?.focusCloud == "B")
        #expect(b?.eta == 90)
        #expect(CompanionGlyph.badge(for: .busy(b!)) == .uploading)
    }

    @Test func downloadToMacPointsDownAndFocusesSource() {
        let b = busy([transfer(src: "A:x", dst: "/Users/me/Downloads")])
        #expect(b?.direction == .down)
        #expect(b?.focusCloud == "A")
        #expect(b?.sentence == "Downloading 1 item to this Mac")
        #expect(CompanionGlyph.badge(for: .busy(b!)) == .downloading)
    }

    @Test func calmAndProblemStatesUseDistinctGlyphs() {
        #expect(CompanionGlyph.badge(for: .allReady) == .none)
        #expect(CompanionGlyph.badge(for: .noClouds) == .none)
        #expect(CompanionGlyph.badge(for: .engineDown("x")) == .attention)
        let row = CloudSummary.Row(id: "Work", providerType: "onedrive", providerName: "OneDrive",
                                   health: .needsSignIn, sentence: "Needs sign-in", quota: nil,
                                   isInFinder: true, tint: 0, lastConnected: nil, errorDetail: nil)
        #expect(CompanionGlyph.badge(for: .needsAttention(row)) == .attention)
        #expect(CompanionGlyph.accessibilityLabel(for: .needsAttention(row)) == "Nimbus: Work needs you to sign in")
        #expect(CompanionHeadline.title(for: .allReady) == "Everything is ready")
    }
}

@Suite("Companion layout")
struct CompanionLayoutTests {
    @Test func backupsWaitOnlyWhileHeldAndDue() {
        #expect(CompanionContent.backupsWaiting(holdingBack: true, heldBackJobs: 2))
        // On a hotspot with nothing due, and a stale count after the hold ended.
        #expect(!CompanionContent.backupsWaiting(holdingBack: true, heldBackJobs: 0))
        #expect(!CompanionContent.backupsWaiting(holdingBack: false, heldBackJobs: 2))
    }

    @MainActor @Test func rendersBackupsWaitingLine() throws {
        let rows = [HomePreviewData.personal, HomePreviewData.workReady, HomePreviewData.archive]
        try SnapshotHelpers.assertHostedSnapshot(
            CompanionContent(summary: HomePreviewData.summary(rows, overall: .allReady), activity: [],
                             openAtLogin: .constant(true), backupsWaiting: true)
                .preferredColorScheme(.dark),
            size: CGSize(width: CompanionContent.width, height: 330),
            named: "Companion-backups-waiting"
        )
    }

    @Test func shortListKeepsItsOwnHeight() {
        #expect(CompanionLayout.cloudListHeight(contentHeight: 200, screenHeight: 1000) == 200)
    }

    @Test func longListIsCappedToTheScreen() {
        let cap = 1000 - CompanionLayout.reservedHeight
        #expect(CompanionLayout.cloudListHeight(contentHeight: 28 * 44, screenHeight: 1000) == cap)
    }

    @Test func tinyScreenStillShowsSomeRows() {
        #expect(CompanionLayout.cloudListMaxHeight(screenHeight: 300) == CompanionLayout.minimumListHeight)
    }
}
