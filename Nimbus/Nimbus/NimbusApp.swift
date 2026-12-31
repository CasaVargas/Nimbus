import SwiftUI

@main
struct NimbusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var daemon: RcloneDaemon
    @State private var statusService: RemoteStatusService
    @State private var mountManager: MountManager
    @State private var fileProviderBridge: FileProviderBridge
    @State private var settings: AppSettings
    @State private var mountConfigs = MountConfigStore()
    @State private var transferStore: TransferStore
    @State private var bookmarkStore = BookmarkStore()
    @State private var launchAtLogin = LaunchAtLoginService()
    @State private var backgroundBackups = BackgroundBackupsService()
    @State private var diagnosticsService: DiagnosticsService
    @State private var transferNotifier: TransferNotificationService
    @State private var generalSettingsModel = GeneralSettingsModel()
    @State private var providerDirectory = ProviderDirectory()
    @State private var cloudMonitor: CloudMonitor
    /// Checks hot Finder folders for remote changes between full refreshes (#76).
    @State private var remoteChangeTicker = RemoteChangeTicker()
    /// Lists the folders open in Finder again while they're shown.
    @State private var openFolderRefresher: OpenFolderRefresher
    /// App updates through Sparkle (#100).
    @State private var updater = UpdaterService.live()
    @State private var router = AppRouter()
    @State private var backupStore: BackupStore
    @State private var backupRunner: BackupRunner
    @State private var backupScheduler: BackupScheduler
    /// Holds back scheduled backups on an iPhone hotspot or in Low Data Mode.
    @State private var backgroundHold: BackgroundWorkHold
    /// Stops rclone after the idle timeout; wakes it on the next use.
    @State private var idleController: IdleDisconnectController
    /// Settings → Storage: downloaded files per Finder drive.
    @State private var storageModel: DownloadedStorageModel
    @State private var storageLocation: StorageLocationModel
    /// Settings › Finder › Combine clouds into one Finder location (#244).
    @State private var finderMode: FinderModeModel
    @State private var googleDocuments: GoogleDocumentsModel
    /// Frees downloaded files by each cloud's rule (#207).
    @State private var autoFree: AutoFreeRunner

    /// Guards the parts of daemon-connect handling that must run once per
    /// process (pollers, monitors); the rest of `onDaemonConnected` is
    /// idempotent and reruns after every reconnect.
    @State private var servicesStarted = false

    init() {
        DesignSystem.Lints.runStartupChecks()
        let d = RcloneDaemon()
        let settings = AppSettings()
        let transferNotifier = TransferNotificationService()
        _daemon = State(initialValue: d)
        let status = RemoteStatusService(client: d.client)
        _statusService = State(initialValue: status)
        let bridge = FileProviderBridge()
        bridge.onExistingClouds = { GoogleDocumentModeStore.shared?.recordExisting($0) }
        bridge.onCloudDeleted = { GoogleDocumentModeStore.shared?.remove($0) }
        let monitor = CloudMonitor.live(client: d.client, status: status, onRemotesLoaded: { remotes in
            // A remote added outside Nimbus (rclone config) only shows up here.
            guard LaunchContext.current.managesSystemProcesses, d.status == .connected else { return }
            await bridge.reconcileDomains(remotes: remotes.map(\.name), port: d.port,
                                          credentials: d.client.credentials, settings: settings)
        }, onRemoved: { bridge.forgetDrive(of: $0) }, waitsForVolume: { bridge.waitsFor(volumeAt: $0) })
        _cloudMonitor = State(initialValue: monitor)
        _fileProviderBridge = State(initialValue: bridge)
        _storageModel = State(initialValue: DownloadedStorageModel(source: .live(settings: settings, bridge: bridge)))
        _autoFree = State(initialValue: AutoFreeRunner(source: .live(settings: settings, bridge: bridge),
                                                       rules: { settings.autoFreeRules }))
        _storageLocation = State(initialValue: StorageLocationModel(source: .live(settings: settings, bridge: bridge)))
        _finderMode = State(initialValue: FinderModeModel.live(daemon: d, bridge: bridge, settings: settings))
        _googleDocuments = State(initialValue: GoogleDocumentsModel.live(daemon: d, bridge: bridge, settings: settings))
        _settings = State(initialValue: settings)
        _diagnosticsService = State(initialValue: DiagnosticsService())
        _transferNotifier = State(initialValue: transferNotifier)
        let transfers = TransferStore(
            retention: settings.transferHistoryRetention,
            notifications: transferNotifier,
            notificationMode: settings.transferNotificationMode,
            finderLedger: .live
        )
        _transferStore = State(initialValue: transfers)
        let backups = BackupStore()
        _backupStore = State(initialValue: backups)
        let runner = BackupRunner(
            store: backups,
            transfers: transfers,
            client: d.client,
            isDaemonConnected: { d.status == .connected }
        )
        _backupRunner = State(initialValue: runner)
        let hold = BackgroundWorkHold(settings: settings, shared: AppGroup.defaults)
        _backgroundHold = State(initialValue: hold)
        let scheduler = BackupScheduler(
            store: backups,
            launcher: runner,
            planner: BackupSchedulePlanner(calendar: .autoupdatingCurrent),
            busy: { runner.busyJobIDs },
            holdsBack: { hold.isHoldingBack }
        )
        _backupScheduler = State(initialValue: scheduler)
        // Held runs catch up once the network is normal or the switch is off.
        // Downloads the extension held back on the hotspot run now (#209).
        hold.onRelease = { [weak scheduler] in
            scheduler?.replan(catchingUp: true)
            Task { await bridge.resumeKeptDownloads() }
        }
        // A lost scheduled run is left unrecorded; re-plan so it is caught up.
        runner.onRunLost = { [weak scheduler] in scheduler?.replan() }
        // The runner first, so the scheduler's busy set is current when it re-plans.
        backups.onJobsChanged = { [weak runner, weak scheduler] in
            runner?.jobsDidChange()
            scheduler?.replan()
        }
        let mounts = MountManager()
        _mountManager = State(initialValue: mounts)
        let idle = IdleDisconnectController(
            daemon: d, settings: settings,
            activity: .init(
                hasVisibleWindow: { IdleDisconnectController.hasVisibleWindow() },
                hasActiveWork: {
                    !transfers.activeTransfers.isEmpty || runner.isRunningAnything
                        || mounts.hasMountedNetworkDrive
                }
            )
        )
        _idleController = State(initialValue: idle)
        _openFolderRefresher = State(initialValue: OpenFolderRefresher.live(
            isEnabled: { settings.refreshesOpenFinderFolders },
            isAsleep: { d.status == .asleep },
            wake: { [weak idle] in await idle?.wakeAndWait() }
        ))
        runner.wakeDaemon = { [weak idle] in await idle?.wakeAndWait() }
        monitor.skipsPeriodicRefresh = { d.status == .asleep }
        // Shortcuts actions run in this process and use the same services.
        IntentServices.current = IntentServices(
            daemon: d, backupStore: backups, backupRunner: runner,
            fileProviderBridge: bridge, cloudMonitor: monitor)
    }

    var body: some Scene {
        Window("Nimbus", id: AppRouter.mainWindowID) {
            SceneAppearanceRoot(settings: settings) {
                ContentView()
                    .environment(cloudMonitor)
                    .environment(router)
                    .environment(daemon)
                    .environment(mountManager)
                    .environment(fileProviderBridge)
                    .environment(googleDocuments)
                    .environment(mountConfigs)
                    .environment(transferStore)
                    .environment(backupStore)
                    .environment(backupRunner)
                    .environment(backupScheduler)
                    .environment(bookmarkStore)
                    .environment(launchAtLogin)
                    .environment(backgroundBackups)
                    .environment(statusService)
                    .environment(providerDirectory)
                    .environment(\.diagnosticsService, diagnosticsService)
                    .environment(\.transferNotifier, transferNotifier)
            }
                .task {
                    await bootstrap()
                }
                .onChange(of: settings.transferHistoryRetention) { _, _ in
                    Task { await transferStore.applyRetention(from: settings) }
                }
                .onChange(of: settings.transferNotificationMode) { _, _ in
                    transferStore.applyNotificationMode(from: settings)
                }
                .task(id: daemon.status) {
                    // Reruns whenever the daemon (re)connects — onboarding
                    // retry, future settings-driven restarts — so mounts and
                    // File Provider domains always resync to the live port.
                    if daemon.status == .connected {
                        await onDaemonConnected()
                    }
                }
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Self.defaultWindowSize.width, height: Self.defaultWindowSize.height)
        .commands {
            AppCommands(updater: updater)
            #if DEBUG
            CommandMenu(Text(verbatim: "Debug")) {
                OpenBenchCommand()
            }
            #endif
        }

        #if DEBUG
        BenchScene()
        StratosphereGalleryScene()
        #endif

        MenuBarExtra {
            SceneAppearanceRoot(settings: settings) {
                CompanionView()
                    .environment(backgroundHold)
                    .environment(daemon)
                    .environment(statusService)
                    .environment(transferStore)
                    .environment(providerDirectory)
                    .environment(launchAtLogin)
                    .environment(cloudMonitor)
                    .environment(backupStore)
                    .environment(backupRunner)
                    .environment(backupScheduler)
                    .environment(router)
            }
        } label: {
            CompanionMenuBarLabel()
                .task { installURLHandlers() }
                .environment(settings)
                .environment(daemon)
                .environment(statusService)
                .environment(transferStore)
                .environment(providerDirectory)
                .environment(cloudMonitor)
                .environment(backupStore)
                .environment(backupRunner)
                .environment(backupScheduler)
                .environment(router)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SceneAppearanceRoot(settings: settings) {
                SettingsView(generalModel: generalSettingsModel, storageModel: storageModel,
                             locationModel: storageLocation, autoFreeRules: $settings.autoFreeRules)
                    .environment(finderMode)
                    .environment(cloudMonitor)
                    .environment(googleDocuments)
                    .environment(daemon)
                    .environment(mountManager)
                    .environment(fileProviderBridge)
                    .environment(mountConfigs)
                    .environment(providerDirectory)
                    .environment(transferStore)
                    .environment(backupRunner)
                    .environment(launchAtLogin)
                    .environment(backgroundBackups)
                    .environment(updater)
                    .environment(openFolderRefresher)
                    .environment(\.diagnosticsService, diagnosticsService)
                    .environment(\.transferNotifier, transferNotifier)
            }
        }
    }

    /// Debug builds honor `-debugWindowWidth` / `-debugWindowHeight` so a
    /// screenshot run can open a larger first window on a non-Retina display.
    private static var defaultWindowSize: CGSize {
        #if DEBUG
        let d = UserDefaults.standard
        let w = d.double(forKey: "debugWindowWidth"), h = d.double(forKey: "debugWindowHeight")
        if w >= 800, h >= 600 { return CGSize(width: w, height: h) }
        #endif
        return CGSize(width: 1000, height: 700)
    }

    /// True when the process only hosts a unit-test run or an Xcode preview.
    /// Such a host must NOT run production startup: spawning rclone, ending
    /// other rclone daemons, sweeping mounts, or registering REAL File
    /// Provider domains pollutes the developer's system and breaks the
    /// installed app running beside it. The system-launched Debug extension
    /// also holds the .appex busy, wedging the next build's test launch
    /// ("test runner timed out while preparing to run tests").
    private var isHostedLaunch: Bool {
        !LaunchContext.current.managesSystemProcesses
    }

    /// Handles what `nimbus://` URLs ask for (the share extension's hand-off
    /// and links) and Dock/Finder/Spotlight reopens. Installed from the menu
    /// bar label, not `bootstrap`, which runs in the main window: when a URL
    /// launches Nimbus, macOS opens no window, so `present` has the label open
    /// one.
    private func installURLHandlers() {
        let router = router
        appDelegate.servicesProvider.onSend = { router.present(.send($0)) }
        appDelegate.onNimbusLink = { router.present(.show($0)) }
        appDelegate.onReopen = { router.reopen() }
    }

    /// One-shot process setup: shutdown hook, stale-mount sweep, first
    /// daemon start. Everything that depends on a connected daemon lives in
    /// `onDaemonConnected`, which the `.task(id: daemon.status)` reruns.
    private func bootstrap() async {
        guard !isHostedLaunch else { return }
        updater.startWhenActive()
        NimbusWake.writePrefs(opensApp: settings.opensAppFromFinder, in: AppGroup.containerURL)
        // Quit (⌘Q, logout, MenuBarExtra) must unmount volumes and stop the
        // daemon before the process dies — otherwise a restart finds orphan
        // `rclone serve nfs` children and stale NFS mounts.
        let transfers = transferStore
        let mounts = mountManager
        let rclone = daemon
        let runner = backupRunner
        appDelegate.shouldConfirmQuit = { runner.isRunningAnything }
        appDelegate.runningTransferCount = { transfers.activeNonBackupTransfers.count }
        appDelegate.stopRunningTransfers = { await transfers.stopNonBackupTransfers(client: rclone.client) }
        let backups = backupStore
        appDelegate.interruptedBackupRunsAgain = {
            QuitDecision.runsAgain(interrupting: runner.busyJobIDs.compactMap { backups.job(id: $0) })
        }
        let router = router
        appDelegate.onBackupNotificationClick = { router.present(.backups($0)) }
        appDelegate.shutdownHandler = {
            transfers.stopPolling()
            await mounts.stopAll()
            rclone.stop()
        }

        await transferStore.restoreHistory(retention: settings.transferHistoryRetention)
        await backupStore.load()

        if appDelegate.isBackgroundLaunch {
            // Launched by the backups agent: nothing due means nothing to do,
            // so quit before starting rclone.
            await postReviewNotices()
            let planner = BackupSchedulePlanner(calendar: .autoupdatingCurrent)
            if planner.dueJobs(backupStore.jobs, now: Date(), busy: []).isEmpty {
                NSApp.terminate(nil)
                return
            }
            let mounts = mountManager, configs = mountConfigs, daemon = daemon
            appDelegate.onUserTookOver = {
                // A background launch skipped the network drives.
                guard daemon.status == .connected else { return }
                Task {
                    mounts.configs = configs.configs
                    await mounts.restoreMounts(configs: configs.configs)
                    await mounts.refreshAll()
                }
            }
            watchBackgroundSession()
        }

        backgroundHold.start()

        mountManager.rcloneBinaryPath = settings.rcloneBinaryPath
        await mountManager.cleanupStaleMounts()
        await daemon.start(
            binaryPath: settings.rcloneBinaryPath,
            bandwidthLimit: settings.bandwidthLimit,
            concurrentTransfers: settings.concurrentTransfers
        )

        // A login-item launch races system startup (network, external
        // volumes, Homebrew mounts). Retry a few times before giving up so
        // "starts with macOS" reliably ends in a running daemon + mounts.
        if appDelegate.startsHidden {
            var attempts = 0
            while daemon.status != .connected && attempts < 3 {
                attempts += 1
                try? await Task.sleep(for: .seconds(5))
                await daemon.retry(
                    binaryPath: settings.rcloneBinaryPath,
                    bandwidthLimit: settings.bandwidthLimit,
                    concurrentTransfers: settings.concurrentTransfers
                )
            }
        }
    }

    /// A background launch quits once its backups are done: the rule holds
    /// for two checks five seconds apart. Stops watching when the user takes over.
    private func watchBackgroundSession() {
        let started = Date()
        let delegate = appDelegate, scheduler = backupScheduler, runner = backupRunner, autoFree = autoFree
        Task { @MainActor in
            var idleChecks = 0
            while !delegate.userTookOver {
                try? await Task.sleep(for: .seconds(5))
                let quit = BackgroundQuitDecision.shouldQuit(
                    isBackgroundLaunch: delegate.isBackgroundLaunch,
                    userTookOver: delegate.userTookOver,
                    schedulerStarted: scheduler.hasStarted,
                    isCatchUpPending: scheduler.isCatchUpPending,
                    isBackupBusy: runner.isRunningAnything,
                    isAutoFreeBusy: autoFree.isBusy,
                    elapsed: Date().timeIntervalSince(started)
                )
                idleChecks = quit ? idleChecks + 1 : 0
                if idleChecks >= 2 {
                    NSApp.terminate(nil)
                    return
                }
            }
        }
    }

    /// One notification per changed, due backup per fingerprint: a
    /// background launch can't show the preview sheet it needs.
    private func postReviewNotices() async {
        let key = "backupReviewNotified"
        let defaults = UserDefaults.standard
        let planner = BackupSchedulePlanner(calendar: .autoupdatingCurrent)
        let needing = BackupReviewNotices.jobsNeedingReview(backupStore.jobs, planner: planner, now: Date())
        let notified = Set(defaults.stringArray(forKey: key) ?? [])
        for job in BackupReviewNotices.unnotified(needing, alreadyNotified: notified) {
            await transferNotifier.deliverNotice(BackupReviewNotices.request(for: job),
                                                 mode: settings.transferNotificationMode)
        }
        // Keep only keys still needing review, so the set doesn't grow.
        defaults.set(needing.map(BackupReviewNotices.key(for:)), forKey: key)
    }

    /// Pushes the live port, RC credentials and remotes to the File
    /// Provider extension (`shared-state.json`).
    private func publishConnectionToExtension() async {
        guard let remotes = try? await daemon.client.listRemotes() else { return }
        fileProviderBridge.syncState(remotes: remotes, port: daemon.port, credentials: daemon.client.credentials)
    }

    /// Runs after every daemon (re)connect. Idempotent: restoreMounts skips
    /// live mounts, addDomain is a no-op for registered domains, and
    /// syncState just rewrites the shared port/remotes snapshot.
    private func onDaemonConnected() async {
        guard !isHostedLaunch else { return }
        // Every connect is a new rclone process: jobs from a previous one are
        // gone (and job ids restart), so end their transfers and let the
        // backup queue move on. Not after an idle wake: the engine slept
        // only with nothing running, and a backup that woke it may already
        // have started on the new one.
        if !daemon.wokeFromSleep {
            await transferStore.abandonActiveTransfers()
        }
        if !servicesStarted {
            servicesStarted = true
            ShareLinkNotifier.shared.start()
            transferStore.startPolling(client: daemon.client)
            mountManager.startHealthMonitor()
            cloudMonitor.startPeriodicRefresh()
            remoteChangeTicker.start()
            // Keeps running while the engine sleeps: opening a folder wakes it.
            openFolderRefresher.start()
            // Also on a background launch: once before the quit decision.
            autoFree.start()
            backupScheduler.start()
            let ticker = remoteChangeTicker
            idleController.onSleep = { ticker.stop() }
            let app = self
            idleController.onWake = {
                // The extension is retrying with the old port right now:
                // publish the new one before anything slower.
                await app.publishConnectionToExtension()
                // With the main window closed its `.task(id: daemon.status)`
                // isn't there to run the rest of the reconnect.
                if !app.router.isMainWindowOpen {
                    await app.onDaemonConnected()
                }
            }
            idleController.start()
        } else {
            remoteChangeTicker.start()
            // Runs missed while the daemon was down catch up after the settle delay.
            backupScheduler.replan(catchingUp: true)
        }
        // Every (re)connect reloads the cloud list and probes each cloud, so
        // Home, the sidebar and the menu bar start from fresh status.
        // `syncAfterDaemonConnect` below asks for the full scan.
        Task { await cloudMonitor.refresh(fullScan: false) }

        mountManager.configs = mountConfigs.configs
        Task { await providerDirectory.load(client: daemon.client) }
        // A background launch runs backups only; the user quit Nimbus, so
        // no network drives are expected. They come back if the user takes over.
        if !appDelegate.isBackgroundLaunch || appDelegate.userTookOver {
            await mountManager.restoreMounts(configs: mountConfigs.configs)

            // Phase 2c: refreshAll reconciles mount(8) state and FP domains against configs
            await mountManager.refreshAll()
        }

        do {
            let remotes = try await daemon.client.listRemotes()
            await fileProviderBridge.syncAfterDaemonConnect(
                remotes: remotes,
                port: daemon.port,
                credentials: daemon.client.credentials,
                settings: settings
            )
        } catch {
            // Non-fatal — a later reconnect retriggers this task.
        }
    }
}

struct SceneAppearanceRoot<Content: View>: View {
    private let settings: AppSettings
    private let content: Content

    init(settings: AppSettings, @ViewBuilder content: () -> Content) {
        self.settings = settings
        self.content = content()
    }

    var body: some View {
        content
            .environment(settings)
            .preferredColorScheme(settings.colorScheme)
            // One accent everywhere: without this, system controls take the
            // Mac's accent colour and sit beside the theme's blue buttons.
            .tint(DesignSystem.Stratosphere.Palette.dark.actionTop.color)
    }
}

#if DEBUG
private struct OpenBenchCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "bench") } label: { Text(verbatim: "Open Bench") }
            .keyboardShortcut("b", modifiers: [.option, .command])
    }
}
#endif
