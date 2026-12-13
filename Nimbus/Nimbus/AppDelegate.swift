import AppKit
import CoreServices.AE  // for keyAEPropData / keyAELaunchedAsLogInItem
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// True when launchd started us at login (vs. user-initiated launch).
    /// Read once in applicationWillFinishLaunching.
    private(set) var wasLaunchedAtLogin: Bool = false
    /// True when the File Provider extension opened Nimbus because a drive
    /// was used in Finder while it wasn't running (`NimbusWake`). Starts
    /// hidden, like a login launch.
    private(set) var wasLaunchedFromFinder: Bool = false

    /// A hidden start: no window, no Dock icon, everything else as usual.
    var startsHidden: Bool { wasLaunchedAtLogin || wasLaunchedFromFinder }

    /// True when the backups agent launched us (`--background-backups`):
    /// Nimbus was quit, runs the due backups hidden and quits when idle.
    let isBackgroundLaunch = BackgroundLaunch.isBackgroundLaunch()
    /// A background launch the user has since used (the app became active
    /// or was reopened). It is then an ordinary session and stays open.
    private(set) var userTookOver = false
    /// Called once when the user takes over a background launch (set by
    /// NimbusApp), to restore what a background launch skipped.
    var onUserTookOver: (@MainActor () -> Void)?

    /// Async cleanup to run before the process dies (set by NimbusApp at
    /// startup): unmount NFS volumes, stop `rclone serve nfs` children and
    /// the RC daemon. Covers ⌘Q, the MenuBarExtra Quit, and logout.
    var shutdownHandler: (@MainActor () async -> Void)?
    private var isTerminating = false

    /// True while a backup is running or queued (set by NimbusApp). When it
    /// returns true, quitting asks first.
    var shouldConfirmQuit: (@MainActor () -> Bool)?
    /// How many transfers other than backup runs are running (set by
    /// NimbusApp). More than none, quitting asks first.
    var runningTransferCount: (@MainActor () -> Int)?
    /// Stops those transfers as the Transfers screen's Cancel does (set by
    /// NimbusApp). Runs once the user confirms Quit in the alert.
    var stopRunningTransfers: (@MainActor () async -> Void)?
    /// True when a running or queued backup runs again after a quit (set by
    /// NimbusApp); picks the alert's sentence.
    var interruptedBackupRunsAgain: (@MainActor () -> Bool)?
    /// "Send to Nimbus…" in other apps' Services menus. NimbusApp sets its
    /// `onSend` once the router exists.
    let servicesProvider = NimbusServicesProvider()

    /// Opens the Backups screen, on a job when the notification names one.
    var onBackupNotificationClick: (@MainActor (UUID?) -> Void)? {
        didSet {
            guard let handler = onBackupNotificationClick else { return }
            clickBuffer.flush(to: handler)
        }
    }
    private var clickBuffer = EarlyEventBuffer<UUID?>()

    /// Shows a `nimbus://show/…` link's item in the browser.
    var onNimbusLink: (@MainActor (NimbusLink) -> Void)? {
        didSet {
            guard let handler = onNimbusLink else { return }
            linkBuffer.flush(to: handler)
        }
    }
    private var linkBuffer = EarlyEventBuffer<NimbusLink>()
    /// Logout and restart post this before asking apps to quit.
    private var isPowerOff = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var confirmed = false
        if !isTerminating {
            let isBackupRunning = shouldConfirmQuit?() ?? false
            let transferCount = runningTransferCount?() ?? 0
            if QuitDecision.make(isBackupRunning: isBackupRunning, runningTransfers: transferCount,
                                 isPowerOff: isPowerOff) == .askFirst {
                guard confirmQuit(isBackupRunning: isBackupRunning, runningTransfers: transferCount) else {
                    return .terminateCancel
                }
                confirmed = true
            }
        }
        guard let shutdownHandler, !isTerminating else { return .terminateNow }
        isTerminating = true
        let stopTransfers = confirmed ? stopRunningTransfers : nil
        Task { @MainActor in
            await stopTransfers?()
            await shutdownHandler()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func confirmQuit(isBackupRunning: Bool, runningTransfers: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = QuitDecision.alertMessage(
            isBackupRunning: isBackupRunning,
            runsAgain: isBackupRunning && (interruptedBackupRunsAgain?() ?? true),
            runningTransfers: runningTransfers
        )
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func systemWillPowerOff(_ notification: Notification) {
        isPowerOff = true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The share extension's hand-off (`nimbus://send?inbox=…`) and
        // `nimbus://show/…` links. Taken as an Apple Event, before SwiftUI
        // sees it: a WindowGroup answers an opened URL by making another
        // window.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURLEvent(_:replyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL)
        )
        // Must be set before launch finishes, or the click that launched the
        // app is dropped. Clicks wait in `clickBuffer` until NimbusApp sets
        // the handler.
        UNUserNotificationCenter.current().delegate = self
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemWillPowerOff(_:)),
            name: NSWorkspace.willPowerOffNotification, object: nil
        )
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           let propData = event.paramDescriptor(forKeyword: keyAEPropData),
           propData.enumCodeValue == keyAELaunchedAsLogInItem {
            wasLaunchedAtLogin = true
        }
        wasLaunchedFromFinder = NimbusWake.consumeLaunchMarker(in: AppGroup.containerURL)
    }

    @objc private func handleURLEvent(_ event: NSAppleEventDescriptor, replyEvent: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text) else { return }
        if let link = NimbusLink(url: url) {
            linkBuffer.receive(link, handler: onNimbusLink)
        } else if let request = NimbusServicesProvider.request(fromHandoff: url, container: AppGroup.containerURL) {
            servicesProvider.deliver(request)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = servicesProvider
        // Share-extension leftovers: inboxes nobody finished with. And the
        // File Provider extension's: transfers it was killed in the middle of.
        if let container = AppGroup.containerURL {
            ShareInbox.sweep(in: container)
            TransferStaging.sweep(in: container)
        }
        // Read-only copies made for opening files, once they're a day old.
        Task.detached(priority: .utility) { OpenCopyStore.standard.sweep() }
        if startsHidden || isBackgroundLaunch {
            // Hide all windows and become an accessory app (no Dock icon).
            for window in NSApp.windows {
                window.orderOut(nil)
            }
            NSApp.setActivationPolicy(.accessory)
        } else if !DockPolicy.showsDockIcon() {
            // "Show in Dock" is off: menu bar only, window still in front.
            NSApp.setActivationPolicy(.accessory)
            NSApp.activate()
        }
    }

    /// Closing the only window must NOT terminate the app — we want the
    /// MenuBarExtra to keep running so the user can reopen.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        markUserTookOver()
    }

    private func markUserTookOver() {
        guard isBackgroundLaunch, !userTookOver else { return }
        userTookOver = true
        onUserTookOver?()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        markUserTookOver()
        if !flag {
            // Bring back the Dock icon (if the user wants one) when reopening
            // from Finder/Spotlight.
            DockPolicy.applyForWindow()
            for window in sender.windows {
                window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// A click on a backup notification opens the Backups screen on that job.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        guard userInfo[TransferNotificationRequest.backupIDKey] != nil else { return }
        let id = TransferNotificationRequest.backupID(fromUserInfo: userInfo)
        await MainActor.run { clickBuffer.receive(id, handler: onBackupNotificationClick) }
    }
}
