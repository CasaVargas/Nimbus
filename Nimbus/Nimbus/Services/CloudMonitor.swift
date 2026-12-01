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
/// and when the companion opens with stale data.
/// Concurrent callers share one run instead of stacking probes.
@Observable
@MainActor
final class CloudMonitor {
    private(set) var remotes: [Remote] = []
    /// False until the first successful list load. Selection reconciliation
    /// waits for it, so a not-yet-loaded empty list never deselects a cloud.
    private(set) var hasLoaded = false
    private(set) var lastRefresh: Date?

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
    /// True skips a periodic refresh (the engine is idle-stopped).
    @ObservationIgnored var skipsPeriodicRefresh: @MainActor () -> Bool = { false }
    private var observer: NSObjectProtocol?
    private var mountObserver: NSObjectProtocol?
    private(set) var mountRetry: Task<Void, Never>?
    /// Runs after each successful list load, before probing. Production
    /// uses it to record what each cloud supports (share links, fixed top
    /// level) for the File Provider extension.
    private let afterLoad: @MainActor ([Remote]) async -> Void
    /// Runs after a cloud was deleted here, before the list reloads.
    private let afterRemove: @MainActor (String) -> Void

    init(loadRemotes: @escaping @MainActor () async -> [Remote]?,
         status: RemoteStatusService,
         now: @escaping () -> Date = { Date() },
         afterLoad: @escaping @MainActor ([Remote]) async -> Void = { _ in },
         afterRemove: @escaping @MainActor (String) -> Void = { _ in }) {
        self.loadRemotes = loadRemotes
        self.status = status
        self.now = now
        self.afterLoad = afterLoad
        self.afterRemove = afterRemove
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
            // Every refresh is also Finder's chance to pick up server-side
            // changes: the working-set signal makes the extension re-list
            // the folders it knows about.
            await FileProviderBridge.signalWorkingSets()
        }, afterRemove: onRemoved)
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
    private static func recordCapabilities(of remotes: [Remote], client: RcloneClient) async {
        guard let store = CloudCapabilities.shared else { return }
        var entries: [String: CloudCapabilities.Entry] = [:]
        for remote in remotes {
            let fs = "\(remote.name):"
            let features = try? await client.features(fs: fs)
            let fixedTopLevel = (try? await client.hasFixedTopLevel(fs: fs)) ?? false
            var memberRemotes: [String: String]? = nil
            if fixedTopLevel, let upstreams = try? await client.combineUpstreams(fs: fs) {
                var mapped: [String: String] = [:]
                for upstream in upstreams {
                    if mapped[upstream.folder] == nil,
                       let name = CombineUpstreams.remoteName(ofTarget: upstream.target) {
                        mapped[upstream.folder] = name
                    }
                }
                if !mapped.isEmpty {
                    memberRemotes = mapped
                }
            }
            entries[remote.name] = .init(
                shareLinks: features?.publicLink ?? false,
                fixedTopLevel: fixedTopLevel,
                memberRemotes: memberRemotes
            )
        }
        try? store.replace(with: entries)
    }

    func refresh() async {
        if let inFlight {
            await inFlight.value
            return
        }
        let task = Task { @MainActor in
            let generation = nextLoadGeneration()
            guard let list = await loadRemotes() else {
                markSettled(generation: generation)
                return
            }
            guard await apply(list, generation: generation), !list.isEmpty else { return }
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
        let applied = await apply(list, generation: generation)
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

    private func apply(_ list: [Remote], generation: Int) async -> Bool {
        guard generation == loadGeneration else { return false }
        remotes = list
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
        await refresh()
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
                await self.refresh()
            }
        }
    }

    /// Deletes a cloud's configuration, forgets its status, and reloads.
    func remove(_ name: String, client: RcloneClient) async {
        if await RemotesViewModel(client: client).deleteRemote(name: name) {
            afterRemove(name)
        }
        status.clear(name)
        PinStore.shared?.removeAll(domain: name)
        UploadFailureStore.shared?.removeAll(domain: name)
        if let base = AppGroup.containerURL {
            FixedTopLevelPolicy.clearReportedState(remoteName: name, base: base)
        }
        await refresh()
    }
}
