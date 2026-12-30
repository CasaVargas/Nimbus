import AppKit
import Foundation
import Observation
import RcloneKit

/// The app-wide list of clouds and the cadence that keeps their status
/// fresh. Lives at app scope so the menu bar is right while the main window
/// is closed; the sidebar, Home and the companion all read it.
///
/// Refreshing = reload the list from rclone, signal the File Provider
/// working sets (server-side changes reach Finder), then probe every cloud. It runs
/// on daemon connect, every `periodicInterval`, when anything posts
/// `.nimbusRemotesChanged`, when a drive is mounted that a cloud waits for,
/// and when the companion opens with stale data. The periodic, stale-data and
/// connect refreshes don't ask Finder for a full scan (`refresh(fullScan:)`).
/// Concurrent callers share one run instead of stacking probes.
@Observable
@MainActor
final class CloudMonitor {
    private(set) var remotes: [Remote] = []
    /// False until the first successful list load. Selection reconciliation
    /// waits for it, so a not-yet-loaded empty list never deselects a cloud.
    private(set) var hasLoaded = false
    private(set) var lastRefresh: Date?
    /// Goes up each time a list load has been recorded (`afterLoad`: the
    /// capabilities the app and Finder route with), so a view that depends
    /// on them can refresh.
    private(set) var capabilitiesRevision = 0
    /// True from when a `remove` is queued until the last queued one finishes.
    var isRemoving: Bool { activeRemovals > 0 }

    static let periodicInterval: Duration = .seconds(600)
    static let staleAfter: TimeInterval = 120

    /// Returns the configured remotes, or nil when the list could not be read
    /// (daemon down): the previous list is then kept rather than emptied.
    private let loadRemotes: @MainActor () async -> [Remote]?
    private let status: RemoteStatusService
    private let now: () -> Date
    private var inFlight: Task<Void, Never>?
    private var periodic: Task<Void, Never>?
    private var loadGeneration = 0
    /// Generation of the list currently in `remotes`. A queued `afterLoad` runs
    /// only while its list is still the installed one, so a newer load that
    /// fails doesn't leave the installed list without its `afterLoad`.
    private var listGeneration = 0
    /// Highest load generation whose list + `afterLoad` finished (or settled
    /// after a failed `loadRemotes`), so a superseded `reloadAfterWrite()` can
    /// wait until the newer load has actually been applied.
    private var appliedGeneration = 0
    private var afterLoadTask: Task<Void, Never>?
    private var appliedWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var backgroundProbe: Task<Void, Never>?
    /// The latest `remove`, which the next one waits for.
    private var removalTask: Task<Void, Error>?
    private var activeRemovals = 0
    /// True skips a periodic refresh (the engine is idle-stopped).
    @ObservationIgnored var skipsPeriodicRefresh: @MainActor () -> Bool = { false }
    private var observer: NSObjectProtocol?
    private var mountObserver: NSObjectProtocol?
    private(set) var mountRetry: Task<Void, Never>?
    /// Runs after each successful list load, before probing. Production
    /// uses it to record what each cloud supports (share links, fixed top
    /// level) for the File Provider extension.
    private let afterLoad: @MainActor ([Remote]) async -> Void
    /// Runs after `afterLoad`, with whether a full scan was asked for.
    private let signalWorkingSets: @MainActor (_ fullScan: Bool) async -> Void
    /// Runs after a cloud was deleted here, before the list reloads.
    private let afterRemove: @MainActor (String) -> Void
    /// The order the person dragged the clouds into; see `CloudOrder`.
    private let order: CloudOrder

    init(loadRemotes: @escaping @MainActor () async -> [Remote]?,
         status: RemoteStatusService,
         order: CloudOrder = CloudOrder(),
         now: @escaping () -> Date = { Date() },
         afterLoad: @escaping @MainActor ([Remote]) async -> Void = { _ in },
         afterRemove: @escaping @MainActor (String) -> Void = { _ in },
         signalWorkingSets: @escaping @MainActor (_ fullScan: Bool) async -> Void = { _ in }) {
        self.loadRemotes = loadRemotes
        self.status = status
        self.order = order
        self.now = now
        self.afterLoad = afterLoad
        self.afterRemove = afterRemove
        self.signalWorkingSets = signalWorkingSets
    }

    /// Production wiring: list via `RemotesViewModel`, refresh on change notices.
    static func live(
        client: RcloneClient,
        status: RemoteStatusService,
        onRemotesLoaded: @escaping @MainActor ([Remote]) async -> Void = { _ in },
        onRemoved: @escaping @MainActor (String) -> Void = { _ in },
        waitsForVolume: @escaping @MainActor (URL) -> Bool = { _ in false }
    ) -> CloudMonitor {
        let monitor = CloudMonitor(loadRemotes: {
            let model = RemotesViewModel(client: client)
            await model.loadRemotes()
            return model.error == nil ? model.remotes : nil
        }, status: status, afterLoad: { remotes in
            await recordCapabilities(of: remotes, client: client)
            await onRemotesLoaded(remotes)
        }, afterRemove: onRemoved, signalWorkingSets: { fullScan in
            // Every refresh is also Finder's chance to pick up server-side
            // changes: the working-set signal makes the extension re-list
            // the folders it knows about, or only those due for a look.
            await FileProviderBridge.signalWorkingSets(fullScan: fullScan)
        })
        monitor.observer = NotificationCenter.default.addObserver(
            forName: .nimbusRemotesChanged, object: nil, queue: .main
        ) { [weak monitor] _ in
            Task { @MainActor in await monitor?.refresh() }
        }
        monitor.mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main
        ) { [weak monitor] note in
            guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in
                guard waitsForVolume(volume) else { return }
                await monitor?.driveWasMounted()
            }
        }
        return monitor
    }

    /// `operations/fsinfo` is answered locally by rclone, so this is cheap.
    /// A cloud whose features can't be read is recorded as not sharing.
    /// Everything else comes from the remotes' saved configs
    /// (`CloudCapabilities.entries(from:)`).
    private static func recordCapabilities(of remotes: [Remote], client: RcloneClient) async {
        guard let store = CloudCapabilities.shared else { return }
        var shareLinks: [String: Bool] = [:]
        var fixedTopLevel: [String: Bool] = [:]
        for remote in remotes {
            let fs = "\(remote.name):"
            if !client.needsSignIn(remote.name) {
                shareLinks[remote.name] = (try? await client.features(fs: fs))?.publicLink ?? false
            }
            fixedTopLevel[remote.name] = await RcloneClient.hasFixedTopLevel(fs: fs, remotes: remotes)
        }
        try? store.replace(with: CloudCapabilities.entries(from: remotes, shareLinks: shareLinks, fixedTopLevel: fixedTopLevel))
    }

    /// Moves clouds where the person dropped them in the sidebar and keeps
    /// the new order for the next launch.
    func moveRemotes(fromOffsets: IndexSet, toOffset: Int) {
        remotes.move(fromOffsets: fromOffsets, toOffset: toOffset)
        order.save(remotes.map(\.name))
    }

    /// A refresh nobody asked for passes `fullScan: false`. The extension runs
    /// a full scan every ten minutes by itself, and one asked for during a
    /// long scan would run right after it, again and again.
    func refresh(fullScan: Bool = true) async {
        if let inFlight {
            await inFlight.value
            // The load it joined may not have asked.
            if fullScan { await signalWorkingSets(true) }
            return
        }
        let task = Task { @MainActor in
            let generation = nextLoadGeneration()
            guard let list = await loadRemotes() else {
                markSettled(generation: generation)
                return
            }
            guard await apply(list, generation: generation, fullScan: fullScan), !list.isEmpty else { return }
            await status.probeAll(remotes: list)
        }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Starts a fresh list load after a config write (never joins an earlier
    /// in-flight `refresh()` whose list may predate the write), applies the
    /// result and `afterLoad` (capabilities, Finder reconciliation, working-set
    /// signal), and returns while status probing continues in the background.
    /// If a newer load supersedes this one, waits until that newer load's list
    /// and `afterLoad` have been applied before returning.
    func reloadAfterWrite() async {
        let generation = nextLoadGeneration()
        guard let list = await loadRemotes() else {
            markSettled(generation: generation)
            await waitUntilApplied(generation: generation)
            return
        }
        let applied = await apply(list, generation: generation, fullScan: true)
        if !applied {
            await waitUntilApplied(generation: generation)
            return
        }
        guard !list.isEmpty else { return }
        backgroundProbe?.cancel()
        backgroundProbe = Task { @MainActor [weak self] in
            guard let self, generation == self.loadGeneration else { return }
            await self.status.probeAll(remotes: list)
        }
    }

    private func apply(_ list: [Remote], generation: Int, fullScan: Bool) async -> Bool {
        guard generation == loadGeneration else { return false }
        remotes = CloudOrder.sorted(list, by: order.names)
        listGeneration = generation
        status.updateTopology(remotes: list)
        hasLoaded = true
        lastRefresh = now()

        let previous = afterLoadTask
        var ran = false
        let task = Task { @MainActor in
            await previous?.value
            guard generation == self.listGeneration else { return }
            ran = true
            await self.afterLoad(list)
            self.capabilitiesRevision += 1
            await self.signalWorkingSets(fullScan)
        }
        afterLoadTask = task
        await task.value
        if afterLoadTask == task { afterLoadTask = nil }

        guard ran, generation == loadGeneration else { return false }
        markSettled(generation: generation)
        return true
    }

    private func markSettled(generation: Int) {
        guard generation == loadGeneration else { return }
        if generation > appliedGeneration {
            appliedGeneration = generation
        }
        let ready = appliedWaiters.filter { $0.target <= appliedGeneration }
        appliedWaiters.removeAll { $0.target <= appliedGeneration }
        for waiter in ready {
            waiter.continuation.resume()
        }
    }

    private func waitUntilApplied(generation: Int) async {
        guard appliedGeneration < generation else { return }
        await withCheckedContinuation { continuation in
            if appliedGeneration >= generation {
                continuation.resume()
            } else {
                appliedWaiters.append((target: generation, continuation: continuation))
            }
        }
    }

    private func nextLoadGeneration() -> Int {
        loadGeneration += 1
        return loadGeneration
    }

    /// A drive a cloud waits for is here. A refresh already running asked
    /// macOS before the mount, so this isn't joined to it. macOS can list
    /// the drive's domains late: one more look after `retryAfter`.
    ///
    /// An idle-stopped engine stays stopped; its next wake looks anyway.
    func driveWasMounted(retryAfter: Duration = .seconds(20)) async {
        mountRetry?.cancel()
        mountRetry = nil
        guard !skipsPeriodicRefresh() else { return }
        await reloadAfterWrite()
        mountRetry?.cancel()
        mountRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: retryAfter)
            guard !Task.isCancelled, let self, !self.skipsPeriodicRefresh() else { return }
            await self.reloadAfterWrite()
        }
    }

    func refreshIfStale(maxAge: TimeInterval = CloudMonitor.staleAfter) async {
        if let lastRefresh, now().timeIntervalSince(lastRefresh) < maxAge { return }
        await refresh(fullScan: false)
    }

    /// Starts the background cadence once; later calls are no-ops.
    func startPeriodicRefresh(every interval: Duration = CloudMonitor.periodicInterval) {
        guard periodic == nil else { return }
        periodic = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                // An idle-stopped engine stays stopped: the periodic
                // refresh isn't a use (IdleDisconnectController).
                if self.skipsPeriodicRefresh() { continue }
                await self.refresh(fullScan: false)
            }
        }
    }

    /// Removes `plan.cloud` and applies `plan` to the combines that use it:
    /// each editable combine is updated without it (its dropped folders'
    /// pins and failed-upload markers go) or removed when no members are
    /// left, then the cloud itself is deleted. The plan is recomputed from a
    /// fresh list first and nothing is written if it differs from the one the
    /// user confirmed. Stops at the first failed write without rolling back;
    /// store cleanup for a write runs only after it succeeded. Ends with a
    /// list reload (except when the list couldn't be read at all), so the
    /// sidebar shows what actually happened, then rethrows any error.
    ///
    /// Removals run one at a time, so a second one sees the first one's
    /// writes and fails with `.planChanged` instead of overwriting a combine
    /// both touch.
    func remove(confirmed plan: CombineClouds.RemovalPlan,
                client: some CloudRemovalClient,
                pinStore: PinStore? = .shared,
                uploadFailureStore: UploadFailureStore? = .shared,
                downloadedSizeStore: DownloadedSizeStore? = .shared,
                reportedStateBase: URL? = AppGroup.containerURL) async throws {
        // Count synchronously before spawning the task so a fast completion
        // can't drop `isRemoving` to false while a second call is queueing.
        activeRemovals += 1
        defer { activeRemovals -= 1 }
        let previous = removalTask
        let task = Task { @MainActor in
            _ = try? await previous?.value
            try await self.performRemoval(plan, client: client, pinStore: pinStore,
                                          uploadFailureStore: uploadFailureStore,
                                          downloadedSizeStore: downloadedSizeStore,
                                          reportedStateBase: reportedStateBase)
        }
        removalTask = task
        defer { if removalTask == task { removalTask = nil } }
        try await task.value
    }

    private func performRemoval(_ plan: CombineClouds.RemovalPlan,
                                client: some CloudRemovalClient,
                                pinStore: PinStore?,
                                uploadFailureStore: UploadFailureStore?,
                                downloadedSizeStore: DownloadedSizeStore?,
                                reportedStateBase: URL?) async throws {
        // Nothing has been written yet, and a second read would only double a
        // daemon timeout, so this one skips the reload.
        guard let fresh = await loadRemotes() else {
            throw CloudRemovalError.listUnavailable
        }
        do {
            guard CombineClouds.removalPlan(removing: plan.cloud, in: fresh) == plan else {
                throw CloudRemovalError.planChanged
            }
            for step in plan.steps {
                switch step {
                case .update(let combine, let upstreams, let droppedFolders):
                    try await client.updateRemote(name: combine, parameters: ["upstreams": upstreams],
                                                  options: ["nonInteractive": true])
                    for folder in droppedFolders {
                        CombineClouds.forgetFolder(folder, combine: combine, pinStore: pinStore,
                                                   uploadFailureStore: uploadFailureStore,
                                                   downloadedSizeStore: downloadedSizeStore)
                    }
                case .remove(let combine, _):
                    try await client.deleteRemote(name: combine)
                    forgetCloud(combine, pinStore: pinStore, uploadFailureStore: uploadFailureStore,
                                downloadedSizeStore: downloadedSizeStore,
                                reportedStateBase: reportedStateBase)
                }
            }
            try await client.deleteRemote(name: plan.cloud)
            forgetCloud(plan.cloud, pinStore: pinStore, uploadFailureStore: uploadFailureStore,
                        downloadedSizeStore: downloadedSizeStore,
                        reportedStateBase: reportedStateBase)
        } catch {
            await reloadAfterWrite()
            throw error
        }
        await reloadAfterWrite()
    }

    /// A removed cloud's status, pins, failed-upload markers, recorded
    /// downloaded sizes, and Finder reported state; `afterRemove` forgets the
    /// rest (its drive).
    private func forgetCloud(_ name: String, pinStore: PinStore?, uploadFailureStore: UploadFailureStore?,
                             downloadedSizeStore: DownloadedSizeStore?, reportedStateBase: URL?) {
        afterRemove(name)
        status.clear(name)
        FinderLocation.forget(remote: name, pinStore: pinStore, uploadFailureStore: uploadFailureStore,
                              downloadedSizeStore: downloadedSizeStore)
        if let reportedStateBase {
            FixedTopLevelPolicy.clearReportedState(remoteName: name, base: reportedStateBase)
        }
    }
}

/// Why `CloudMonitor.remove` wrote nothing.
enum CloudRemovalError: LocalizedError, Equatable {
    case listUnavailable
    case planChanged

    var errorDescription: String? {
        switch self {
        case .listUnavailable:
            String(
                localized: "Couldn't read the list of clouds. Try again.",
                comment: "Error shown when removing a cloud fails before any change is made because Nimbus couldn't read the current list of clouds from rclone."
            )
        case .planChanged:
            String(
                localized: "The clouds changed since you confirmed. Check and try again.",
                comment: "Error shown when removing a cloud stops before making changes because the list of clouds or combines changed after the confirmation was shown."
            )
        }
    }
}

/// The rclone calls removing a cloud makes. `RcloneClient` provides them;
/// tests use a fake.
protocol CloudRemovalClient: Sendable {
    func updateRemote(name: String, parameters: [String: String], options: [String: Bool]) async throws
    func deleteRemote(name: String) async throws
}

extension RcloneClient: CloudRemovalClient {}
