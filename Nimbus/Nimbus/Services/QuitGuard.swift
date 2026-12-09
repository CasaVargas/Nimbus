import Foundation

/// Whether Quit Nimbus asks first. Pure, so the rule is tested without an
/// `NSAlert`. Logout and restart never ask: the system is already ending the
/// session, and a blocked quit would stall it.
enum QuitDecision: Equatable {
    case quit
    case askFirst

    /// Asks while a backup is running or queued, or while any transfer the
    /// app started (a copy, sync, move, drop, paste or Send to Nimbus) is
    /// running: quitting stops the rclone daemon, and the work with it.
    static func make(isBackupRunning: Bool, runningTransfers: Int, isPowerOff: Bool) -> QuitDecision {
        (isBackupRunning || runningTransfers > 0) && !isPowerOff ? .askFirst : .quit
    }

    /// The alert's sentences: what stops, and whether an interrupted backup
    /// runs again on its schedule. `runningTransfers` counts only the
    /// non-backup transfers.
    static func alertMessage(isBackupRunning: Bool, runsAgain: Bool, runningTransfers: Int) -> String {
        guard runningTransfers > 0 else { return backupMessage(runsAgain: runsAgain) }
        guard isBackupRunning else {
            return String(localized: "\(runningTransfers) transfers are running. If you quit, they stop.",
                          comment: "Alert when quitting while copies, moves or other transfers are running. The number is how many.")
        }
        return runsAgain
            ? String(localized: "A backup and \(runningTransfers) transfers are running. If you quit, they stop. The backup runs again the next time Nimbus opens.",
                     comment: "Alert when quitting while a scheduled backup and other transfers are running. The number is how many transfers, not counting the backup.")
            : String(localized: "A backup and \(runningTransfers) transfers are running. If you quit, they stop.",
                     comment: "Alert when quitting while a manual or paused backup and other transfers are running. The number is how many transfers, not counting the backup.")
    }

    /// The spec's sentence, true only when an interrupted job runs again on
    /// its schedule; otherwise only that the backup stops.
    private static func backupMessage(runsAgain: Bool) -> String {
        runsAgain
            ? String(localized: "A backup is running. If you quit, it stops and runs again the next time Nimbus opens.",
                     comment: "Alert when quitting while a scheduled backup is running: it will run again at the next launch.")
            : String(localized: "A backup is running. If you quit, it stops.",
                     comment: "Alert when quitting while a manual or paused backup is running: it will not run again by itself.")
    }

    /// Whether any of the running or queued `jobs` runs again after a quit:
    /// it has a schedule and isn't paused, so the next launch catches it up.
    static func runsAgain(interrupting jobs: [BackupJob]) -> Bool {
        jobs.contains { $0.schedule != .manual && !$0.isPaused }
    }
}
