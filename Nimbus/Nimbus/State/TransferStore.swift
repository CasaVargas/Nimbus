import Foundation
import Observation
import RcloneKit
import os

enum TransferOperation: String, Codable, Sendable {
    case copy
    case sync
    case move
    case upload
    case download
    case delete
    case rename
    case createFolder
}

enum TransferStatus {
    case active
    case completed
    case failed(String)
    case cancelled
}

extension TransferStatus {
    var isActive: Bool {
        if case .active = self { return true }
        return false
    }
}

/// Distinguishes how a transfer was initiated so the UI can group / label
/// activity sensibly (manual single-file copies, cross-remote drops from
/// the browser, or batched copy/sync jobs from the Copy/Sync screen).
enum TransferOrigin: String, Codable, Sendable {
    case manual
    case crossRemoteDrop
    case copySyncJob
    /// A run of a saved backup (`BackupRunner`).
    case backup
    /// Local files sent in from another app (Services menu).
    case sendToNimbus
    /// An operation the File Provider extension ran for a Finder location.
    case finder
    /// Files restored from a restic repository. restic does the work, so
    /// there is no rclone job behind it.
    case restic
}

extension Transfer {
    /// True when `remote` is the source or destination fs of this transfer.
    /// Matches on the `"<remote>:"` prefix so "Drive" never claims "Drive2:".
    func involves(remote: String) -> Bool {
        let prefix = "\(remote):"
        return srcFs.hasPrefix(prefix) || dstFs.hasPrefix(prefix)
    }

    /// The remote fs this transfer operates on. Finder downloads and deletes
    /// and restic restores have the cloud as their source; every other transfer has it as their
    /// destination.
    var cloudFs: String {
        if origin == .restic { return srcFs }
        if origin == .finder, operation == .download || operation == .delete {
            return srcFs
        }
        return dstFs
    }
}

struct Transfer: Identifiable {
    /// What a backup run needs to build its summary when rclone finishes.
    struct BackupContext: Equatable, Sendable {
        let backupID: UUID
        /// The job's name at run time, so history survives a rename or delete.
        let title: String
        let trigger: BackupRunSummary.Trigger
        /// Mirror with versions: removals are moves into the versions folder.
        let isMirrorWithVersions: Bool
        /// The run had `MaxDelete`, so "failed to delete" means the limit hit.
        let hadRemovalLimit: Bool
        var removalLimit: Int? = nil
    }

    var id: UUID { nimbusUUID }
    /// rclone's ID is transient and must never identify a Nimbus row.
    let jobID: Int?
    let operation: TransferOperation
    let srcFs: String
    var dstFs: String
    let startedAt: Date
    var completedAt: Date?
    var status: TransferStatus
    let origin: TransferOrigin
    let nimbusUUID: UUID
    var progress: Double = 0.0
    /// Live throughput in bytes/sec from the last stats poll; nil when idle.
    var speed: Int64?
    /// Estimated seconds remaining, derived from speed + remaining bytes.
    var eta: TimeInterval?
    var backup: BackupContext?
    /// The most files this run may remove (a sync from Copy Between Clouds
    /// with a removal limit); nil when it has none.
    var removalLimit: Int?
    /// True when the run failed because it reached `removalLimit`.
    var stoppedAtRemovalLimit = false
    /// Set when a backup run finishes.
    var summary: BackupRunSummary?
    /// Which check rclone ran on the finished transfer; nil when unknown.
    var verification: TransferVerification?
    /// The rclone call this transfer was started with, for Retry. In memory
    /// only: rows restored from history and backup runs have none.
    var request: TransferRequest?

    init(
        jobID: Int?,
        operation: TransferOperation,
        srcFs: String,
        dstFs: String,
        startedAt: Date,
        completedAt: Date? = nil,
        status: TransferStatus,
        origin: TransferOrigin,
        nimbusUUID: UUID,
        progress: Double = 0.0,
        speed: Int64? = nil,
        eta: TimeInterval? = nil,
        backup: BackupContext? = nil,
        removalLimit: Int? = nil,
        summary: BackupRunSummary? = nil,
        verification: TransferVerification? = nil,
        request: TransferRequest? = nil
    ) {
        self.jobID = jobID
        self.operation = operation
        self.srcFs = srcFs
        self.dstFs = dstFs
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.status = status
        self.origin = origin
        self.nimbusUUID = nimbusUUID
        self.progress = progress
        self.speed = speed
        self.eta = eta
        self.backup = backup
        self.removalLimit = removalLimit
        self.summary = summary
        self.verification = verification
        self.request = request
    }

    init(record: TransferRecord) {
        self.init(
            jobID: record.jobID,
            operation: record.operation,
            srcFs: record.source,
            dstFs: record.destination,
            startedAt: record.startedAt,
            completedAt: record.completedAt,
            status: .init(outcome: record.outcome),
            origin: record.origin,
            nimbusUUID: record.id,
            progress: record.outcome == .completed ? 1.0 : 0.0,
            backup: record.backupID.map {
                BackupContext(
                    backupID: $0,
                    title: record.title ?? "",
                    trigger: record.summary?.trigger ?? .manual,
                    isMirrorWithVersions: false,
                    hadRemovalLimit: false
                )
            },
            summary: record.summary,
            verification: record.verification
        )
    }

    /// What Retry starts again: the original request of a failed or
    /// cancelled transfer from this session. nil for active or completed
    /// transfers, history rows and backups (those have Run Now).
    var retryRequest: TransferRequest? {
        guard backup == nil, origin != .backup, let request else { return nil }
        switch status {
        case .failed, .cancelled: return request
        case .active, .completed: return nil
        }
    }

    /// Where Show Destination goes: only a completed transfer has one.
    var showableDestination: TransferDestination? {
        guard origin != .finder, case .completed = status else { return nil }
        return TransferDestination.of(self)
    }

    var record: TransferRecord? {
        guard let completedAt else { return nil }
        let outcome: TransferOutcome
        switch status {
        case .active:
            return nil
        case .completed:
            outcome = .completed
        case .failed(let error):
            outcome = .failed(error)
        case .cancelled:
            outcome = .cancelled
        }
        return TransferRecord(
            id: id,
            jobID: jobID,
            operation: operation,
            source: srcFs,
            destination: dstFs,
            startedAt: startedAt,
            completedAt: completedAt,
            outcome: outcome,
            origin: origin,
            backupID: backup?.backupID,
            title: backup?.title,
            summary: summary,
            verification: verification
        )
    }
}

private extension TransferStatus {
    init(outcome: TransferOutcome) {
        switch outcome {
        case .completed: self = .completed
        case .failed(let error): self = .failed(error)
        case .cancelled: self = .cancelled
        }
    }
}

@Observable
@MainActor
final class TransferStore {
    private(set) var transfers: [Transfer] = []
    private var pollingTask: Task<Void, Never>?
    private let history: any TransferHistoryPersisting
    private let historyWriter: TransferHistoryWriter
    private var retention: TransferHistoryRetention
    private let notifications: any TransferNotifying
    private var notificationMode: TransferNotificationMode
    /// Hash types per remote root (`TransferVerification.remoteRoot`), read
    /// once per session from `operations/fsinfo`.
    @ObservationIgnored private var hashTypesByRoot: [String: [String]] = [:]
    /// Shared ledger for operations the File Provider extension runs from
    /// Finder. nil in tests and previews; the app passes `.live`.
    @ObservationIgnored private let finderLedgerIO: FinderLedgerIO?
    /// How to stop each running restic restore, by transfer id.
    @ObservationIgnored private var restoreCancellers: [UUID: @MainActor () -> Void] = [:]
    /// Notification deliveries in flight.
    @ObservationIgnored private var deliveries: [UUID: Task<Void, Never>] = [:]
    private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "transfer-store")
    /// Called once per finished backup run (completed, failed, limit hit or
    /// cancelled). `BackupRunner` records `lastRun` and starts the next job.
    @ObservationIgnored var onBackupFinished: (@MainActor (UUID, BackupRunSummary) async -> Void)?
    @ObservationIgnored private let beginActivity: @MainActor (String) -> any NSObjectProtocol
    @ObservationIgnored private let endActivity: @MainActor (any NSObjectProtocol) -> Void
    /// Keeps the Mac from idle-sleeping while any non-backup transfer is
    /// active. One activity for all of them; backups hold their own in
    /// `BackupRunner`, so neither releases the other's.
    @ObservationIgnored private var sleepActivity: (any NSObjectProtocol)?
    /// Not shown to people (only in `pmset -g assertions`), so not localized.
    static let sleepActivityReason = "Nimbus transfer in progress"
    /// Idle system sleep only: lid close, the Sleep menu item and display
    /// sleep work as before.
    static let sleepActivityOptions: ProcessInfo.ActivityOptions = [.idleSystemSleepDisabled]

    init(
        history: any TransferHistoryPersisting = TransferHistoryFile(),
        retention: TransferHistoryRetention = .sevenDays,
        notifications: any TransferNotifying = NoopTransferNotifier(),
        notificationMode: TransferNotificationMode = .failuresOnly,
        finderLedger: FinderTransferLedger? = nil,
        beginActivity: @escaping @MainActor (String) -> any NSObjectProtocol = {
            ProcessInfo.processInfo.beginActivity(options: TransferStore.sleepActivityOptions, reason: $0)
        },
        endActivity: @escaping @MainActor (any NSObjectProtocol) -> Void = {
            ProcessInfo.processInfo.endActivity($0)
        }
    ) {
        self.history = history
        historyWriter = TransferHistoryWriter(history: history)
        self.finderLedgerIO = finderLedger.map { FinderLedgerIO($0) }
        self.retention = retention
        self.notifications = notifications
        self.notificationMode = notificationMode
        self.beginActivity = beginActivity
        self.endActivity = endActivity
    }

    /// True while the store holds its idle-sleep activity.
    var isPreventingIdleSleep: Bool { sleepActivity != nil }

    /// Begins the activity when the first non-backup transfer is active and
    /// ends it once none is. Only idle sleep is held off: lid close, the
    /// Sleep menu item and display sleep still work.
    private func updateSleepActivity() {
        let needsActivity = transfers.contains { $0.status.isActive && $0.origin != .backup }
        if needsActivity, sleepActivity == nil {
            sleepActivity = beginActivity(Self.sleepActivityReason)
        } else if !needsActivity, let activity = sleepActivity {
            endActivity(activity)
            sleepActivity = nil
        }
    }

    var activeTransfers: [Transfer] {
        transfers.filter {
            if case .active = $0.status { return true }
            return false
        }
    }

    var completedTransfers: [Transfer] {
        transfers.filter {
            switch $0.status {
            case .completed, .failed, .cancelled: return true
            case .active: return false
            }
        }
    }

    func addTransfer(
        jobId: Int,
        operation: TransferOperation,
        srcFs: String,
        dstFs: String,
        origin: TransferOrigin = .manual,
        nimbusUUID: UUID = UUID(),
        backup: Transfer.BackupContext? = nil,
        removalLimit: Int? = nil,
        request: TransferRequest? = nil
    ) {
        let transfer = Transfer(
            jobID: jobId,
            operation: operation,
            srcFs: srcFs,
            dstFs: dstFs,
            startedAt: Date(),
            status: .active,
            origin: origin,
            nimbusUUID: nimbusUUID,
            backup: backup,
            removalLimit: removalLimit,
            request: request
        )
        transfers.append(transfer)
        updateSleepActivity()
    }

    // MARK: - Restic restores

    /// Lists a restore restic is running. `cancel` stops it; the caller then
    /// reports the end through `finishRestore`, as for any other outcome.
    func addRestore(id: UUID, srcFs: String, dstFs: String, cancel: @escaping @MainActor () -> Void) {
        restoreCancellers[id] = cancel
        transfers.append(Transfer(
            jobID: nil,
            operation: .download,
            srcFs: srcFs,
            dstFs: dstFs,
            startedAt: Date(),
            status: .active,
            origin: .restic,
            nimbusUUID: id
        ))
        updateSleepActivity()
    }

    func setRestoreProgress(_ progress: Double, id: UUID) {
        guard let index = transfers.firstIndex(where: { $0.id == id && $0.status.isActive }) else { return }
        // Messages can arrive out of order; the meter never goes back.
        transfers[index].progress = max(transfers[index].progress, min(1, progress))
    }

    func finishRestore(id: UUID, status: TransferStatus) async {
        restoreCancellers[id] = nil
        guard let index = transfers.firstIndex(where: { $0.id == id && $0.status.isActive }) else { return }
        if case .completed = status { transfers[index].progress = 1 }
        transfers[index].status = status
        transfers[index].completedAt = Date()
        updateSleepActivity()
        deliverNotification(for: transfers[index].record)
        await persistRetainedHistory()
    }

    private func cancelRestore(id: UUID) async {
        restoreCancellers[id]?()
        await finishRestore(id: id, status: .cancelled)
    }

    /// Starts a failed or cancelled transfer again with the request it was
    /// started with, as a new row; the old row stays in the history. Does
    /// nothing for a transfer that can't be retried. Returns the new row's id.
    @discardableResult
    func retry(id: UUID, using starter: any TransferRequestStarting) async throws -> UUID? {
        guard let original = transfers.first(where: { $0.id == id }),
              let request = original.retryRequest else { return nil }
        let jobID = try await starter.start(request)
        let newID = UUID()
        addTransfer(
            jobId: jobID,
            operation: original.operation,
            srcFs: original.srcFs,
            dstFs: original.dstFs,
            origin: original.origin,
            nimbusUUID: newID,
            removalLimit: original.removalLimit,
            request: request
        )
        return newID
    }

    /// Updates the progress for an in-flight transfer. Clamped to `0...1`.
    func setProgress(_ progress: Double, forJobId jobID: Int) {
        guard let idx = transfers.firstIndex(where: { $0.status.isActive && $0.jobID == jobID }) else { return }
        transfers[idx].progress = max(0, min(1, progress))
    }

    func completeTransfer(jobId: Int) async {
        if let index = transfers.firstIndex(where: { $0.status.isActive && $0.jobID == jobId }) {
            transfers[index].status = .completed
            transfers[index].completedAt = Date()
            updateSleepActivity()
            deliverNotification(for: transfers[index].record)
            await persistRetainedHistory()
        }
    }

    func failTransfer(jobId: Int, error: String) async {
        if let index = transfers.firstIndex(where: { $0.status.isActive && $0.jobID == jobId }) {
            transfers[index].status = .failed(error)
            transfers[index].completedAt = Date()
            updateSleepActivity()
            deliverNotification(for: transfers[index].record)
            await persistRetainedHistory()
        }
    }

    func cancelTransfer(jobId: Int) async {
        if let index = transfers.firstIndex(where: { $0.status.isActive && $0.jobID == jobId }) {
            let now = Date()
            transfers[index].status = .cancelled
            transfers[index].completedAt = now
            updateSleepActivity()
            let finished = attachBackupSummary(at: index, outcome: .cancelled, stats: nil, now: now)
            await persistRetainedHistory()
            await notifyBackupFinished(finished)
        }
    }

    /// Posts the notification without waiting for it. Delivery can wait on
    /// the system's permission prompt for as long as nobody answers it, and
    /// a finished transfer must still be saved, reported to the backup
    /// runner and cleared from the poll loop.
    private func deliverNotification(for record: TransferRecord?) {
        guard let record else { return }
        let notifications = notifications
        let mode = notificationMode
        let id = UUID()
        deliveries[id] = Task { [weak self] in
            await notifications.deliver(record, mode: mode)
            self?.deliveries[id] = nil
        }
    }

    /// Waits for every notification handed off so far. Tests only.
    func waitForNotifications() async {
        while let task = deliveries.values.first {
            await task.value
        }
    }

    /// Applies a finished rclone job to its transfer. For a backup run it
    /// also builds the run summary from `stats` and calls `onBackupFinished`.
    /// `verification` is what the src/dst hash types allowed (successful
    /// jobs only); a failure is checked for rclone's hash-mismatch error.
    func handleFinished(
        jobID: Int,
        job: Job,
        stats: StatsResponse?,
        verification: TransferVerification? = nil,
        now: Date = Date()
    ) async {
        guard let index = transfers.firstIndex(where: { $0.status.isActive && $0.jobID == jobID }) else { return }
        if job.success {
            transfers[index].progress = 1.0
            // Only success may carry a positive state.
            transfers[index].verification = verification == .mismatch ? nil : verification
        } else if TransferVerification.isMismatch(job.error) || TransferVerification.isMismatch(stats?.lastError) {
            transfers[index].verification = .mismatch
        }
        let outcome: BackupRunSummary.Outcome = job.success
            ? .completed
            : Self.backupOutcome(jobError: job.error,
                                 hadRemovalLimit: transfers[index].backup?.hadRemovalLimit ?? false,
                                 lastError: stats?.lastError)
        var status: TransferStatus = job.success ? .completed : .failed(job.error)
        if !job.success, transfers[index].backup == nil, let limit = transfers[index].removalLimit,
           ErrorSignals.isRemovalLimit(job.error, stats?.lastError) {
            transfers[index].stoppedAtRemovalLimit = true
            status = .failed(UserFacingError.removalLimitStop(limit: limit))
        }
        await finish(at: index, status: status,
                     outcome: outcome, stats: stats, now: now)
    }

    static let lostRunMessage = String(localized: "Nimbus lost track of this run when its connection engine restarted. It may not have finished.")

    /// A poll that fails because rclone no longer knows the job (it expired,
    /// or the daemon restarted) ends the transfer instead of leaving it
    /// active forever. Other errors are transient and retried next poll.
    func handlePollFailure(jobID: Int, error: Error, now: Date = Date()) async {
        guard case RcloneError.requestFailed(_, let message) = error, message.contains("job not found"),
              let index = transfers.firstIndex(where: { $0.status.isActive && $0.jobID == jobID }) else { return }
        await finish(at: index, status: .failed(Self.lostRunMessage), outcome: .failed(Self.lostRunMessage),
                     stats: nil, now: now)
    }

    /// Ends every active transfer. Called when a new rclone daemon comes up:
    /// jobs belong to the process that ran them, and job ids restart.
    /// Only transfers active at the call are ended: finishing a backup starts
    /// the next queued one on the new daemon, and that one must live.
    func abandonActiveTransfers(now: Date = Date()) async {
        // Finder transfers belong to the extension's own rclone wait; their
        // ledger marks them failed if the extension dies.
        // restic runs its own rclone, which a new daemon doesn't touch.
        let stale = Set(activeTransfers.filter { $0.origin != .finder && $0.origin != .restic }.map(\.id))
        for id in stale {
            guard let index = transfers.firstIndex(where: { $0.id == id && $0.status.isActive }) else { continue }
            await finish(at: index, status: .failed(Self.lostRunMessage), outcome: .failed(Self.lostRunMessage),
                         stats: nil, now: now)
        }
    }

    private func finish(
        at index: Int,
        status: TransferStatus,
        outcome: BackupRunSummary.Outcome,
        stats: StatsResponse?,
        now: Date
    ) async {
        let finished = attachBackupSummary(at: index, outcome: outcome, stats: stats, now: now)
        transfers[index].status = status
        transfers[index].completedAt = now
        updateSleepActivity()
        deliverNotification(for: transfers[index].record)
        // Prune against the same clock the transfer finished on: a caller's
        // `now` (tests pin one) must not age its own record out.
        await persistRetainedHistory(now: now)
        await notifyBackupFinished(finished)
    }

    /// A run stopped by `MaxDelete` fails with "failed to delete N files" and
    /// the stats group's last error "--max-delete threshold reached" (rclone
    /// 1.76). Other delete failures share the job error, so the last error
    /// decides, and it is the more useful message for a real failure.
    static func backupOutcome(jobError: String, hadRemovalLimit: Bool, lastError: String?) -> BackupRunSummary.Outcome {
        if hadRemovalLimit, let lastError, lastError.contains("max-delete") { return .limitHit }
        if let lastError, !lastError.isEmpty, jobError.hasPrefix("failed to delete") { return .failed(lastError) }
        return .failed(jobError)
    }

    /// Counts from the job's final `core/stats` (measured on rclone 1.76):
    /// `transfers` is every file written; `deletes` is files that left the
    /// destination; with a backup dir, `renames` is every move into it
    /// (replaced plus removed), so replaced = renames − deletes. Without
    /// versions rclone doesn't say how many were replaced.
    static func summary(
        trigger: BackupRunSummary.Trigger,
        startedAt: Date,
        finishedAt: Date,
        outcome: BackupRunSummary.Outcome,
        stats: StatsResponse?,
        isMirrorWithVersions: Bool
    ) -> BackupRunSummary {
        let removed = stats?.deletes ?? 0
        let replaced = isMirrorWithVersions ? max(0, (stats?.renames ?? 0) - removed) : 0
        return BackupRunSummary(
            startedAt: startedAt,
            finishedAt: finishedAt,
            trigger: trigger,
            outcome: outcome,
            copied: stats?.transfers ?? 0,
            replaced: replaced,
            removed: removed,
            errors: stats?.errors ?? 0,
            bytes: stats?.bytes ?? 0
        )
    }

    private func attachBackupSummary(
        at index: Int,
        outcome: BackupRunSummary.Outcome,
        stats: StatsResponse?,
        now: Date
    ) -> (UUID, BackupRunSummary)? {
        guard let backup = transfers[index].backup else { return nil }
        let summary = Self.summary(
            trigger: backup.trigger,
            startedAt: transfers[index].startedAt,
            finishedAt: now,
            outcome: outcome,
            stats: stats,
            isMirrorWithVersions: backup.isMirrorWithVersions
        )
        var withLimit = summary
        withLimit.removalLimit = backup.removalLimit
        withLimit.movesToVersions = backup.isMirrorWithVersions
        transfers[index].summary = withLimit
        return (backup.backupID, withLimit)
    }

    private func notifyBackupFinished(_ finished: (UUID, BackupRunSummary)?) async {
        guard let (id, summary) = finished, let onBackupFinished else { return }
        await onBackupFinished(id, summary)
    }

    /// Stops the rclone job, then marks the transfer cancelled. A stop
    /// failure (job already finished/cleaned up) still cancels locally —
    /// the poll loop would have flipped it to completed/failed anyway.
    func stop(jobId: Int, client: RcloneClient) async {
        try? await client.stopJob(id: jobId)
        await cancelTransfer(jobId: jobId)
    }

    /// Running transfers the app started that are not backup runs: what
    /// quitting stops without running again.
    var activeNonBackupTransfers: [Transfer] {
        activeTransfers.filter { $0.origin != .backup }
    }

    /// Quit Nimbus confirmed: stops every running non-backup transfer the
    /// way the Transfers screen's Cancel does, so each ends as cancelled in
    /// the history. A backup run is left to the quit, which runs it again.
    func stopNonBackupTransfers(client: RcloneClient) async {
        await stopNonBackupTransfers { try await client.stopJob(id: $0) }
    }

    /// `stopJob` stops the rclone job; a failure still cancels locally, as
    /// in `stop(jobId:client:)`.
    func stopNonBackupTransfers(stopJob: (Int) async throws -> Void) async {
        for id in activeNonBackupTransfers.filter({ $0.origin == .finder }).map(\.id) {
            await finderLedgerIO?.requestCancel(id: id)
        }
        for id in activeNonBackupTransfers.filter({ $0.origin == .restic }).map(\.id) {
            await cancelRestore(id: id)
        }
        for jobID in activeNonBackupTransfers.compactMap(\.jobID) {
            try? await stopJob(jobID)
            await cancelTransfer(jobId: jobID)
        }
    }

    /// Removes one finished transfer from the list (row-level counterpart
    /// of `clearCompleted`). Active transfers are not removable.
    func remove(id: UUID) async {
        let removed = transfers.filter { $0.id == id && !$0.status.isActive }
        transfers.removeAll { $0.id == id && !$0.status.isActive }
        await removeFinderLedgerRecords(for: removed)
        await persistRetainedHistory()
    }

    func clearCompleted() async {
        let removed = transfers.filter { !$0.status.isActive }
        transfers.removeAll { !$0.status.isActive }
        await removeFinderLedgerRecords(for: removed)
        await persistRetainedHistory()
    }

    private func removeFinderLedgerRecords(for removed: [Transfer]) async {
        let ids = Set(removed.filter { $0.origin == .finder }.map(\.id))
        guard !ids.isEmpty else { return }
        await finderLedgerIO?.remove(ids: ids)
    }

    func restoreHistory(retention: TransferHistoryRetention) async {
        self.retention = retention
        await pruneFinderLedger(for: retention)
        guard retention != .untilQuit else {
            await syncFinderTransfers()
            return
        }

        do {
            let loaded = try await history.load()
            let retained = TransferHistoryPolicy.prune(loaded, retention: retention)
            let liveIDs = Set(transfers.map(\.id))
            transfers.append(contentsOf: retained.lazy.filter { !liveIDs.contains($0.id) }.map(Transfer.init(record:)))
            if retained != loaded {
                await save(records: retained)
            }
        } catch TransferHistoryFileError.corrupt {
            logger.error("Transfer history is corrupt; quarantining the file")
            await history.quarantineCorruptFile()
        } catch TransferHistoryFileError.unsupportedVersion(let version) {
            logger.error("Transfer history version \(version) is unsupported; preserving the file")
        } catch {
            logger.error("Unable to restore transfer history: \(error.localizedDescription)")
        }
        await syncFinderTransfers()
    }

    /// Finder ledger records follow the same retention as app history:
    /// finished records older than the window are removed, and "Until Nimbus
    /// Quits" starts the session without old finished records. Active records
    /// and records the app has not merged yet stay until they age out.
    private func pruneFinderLedger(for retention: TransferHistoryRetention, now: Date = Date()) async {
        guard let finderLedgerIO else { return }
        switch retention {
        case .untilQuit:
            await finderLedgerIO.removeAllFinished()
            // A record still active from a previous session belongs to a dead
            // extension; do not bring it back as a row in this session.
            await finderLedgerIO.removeStaleActive(olderThan: now.addingTimeInterval(-Self.finderStaleInterval))
        case .sevenDays, .thirtyDays:
            let days: Double = switch retention {
            case .sevenDays: 7
            case .thirtyDays: 30
            default: 0
            }
            let cutoff = now.addingTimeInterval(-days * 86_400)
            await finderLedgerIO.removeFinished(olderThan: cutoff)
            await finderLedgerIO.removeStaleActive(olderThan: cutoff)
        case .forever:
            break
        }
    }

    /// Cancels an active transfer that isn't an rclone job of this app: a
    /// Finder transfer, by asking the extension to stop it, or a restore.
    func cancel(id: UUID) async {
        guard let transfer = transfers.first(where: { $0.id == id }), transfer.status.isActive else { return }
        switch transfer.origin {
        case .finder: await finderLedgerIO?.requestCancel(id: id)
        case .restic: await cancelRestore(id: id)
        default: break
        }
    }

    func applyRetention(_ retention: TransferHistoryRetention) async {
        self.retention = retention
        guard retention != .untilQuit else { return }
        await persistRetainedHistory()
    }

    /// App-facing settings boundary so retention changes take effect without
    /// waiting for the next process launch.
    func applyRetention(from settings: AppSettings) async {
        await applyRetention(settings.transferHistoryRetention)
    }

    func applyNotificationMode(_ notificationMode: TransferNotificationMode) {
        self.notificationMode = notificationMode
    }

    func applyNotificationMode(from settings: AppSettings) {
        applyNotificationMode(settings.transferNotificationMode)
    }

    func startPolling(client: RcloneClient) {
        pollingTask = Task {
            while !Task.isCancelled {
                // ~4fps poll cadence keeps progress rings smooth without
                // hammering the rclone RC API. Phase 1 acceptable; revisit
                // if CPU pressure shows up in profiling.
                try? await Task.sleep(for: .milliseconds(250))
                await self.pollActiveJobs(client: client)
                await self.syncFinderTransfers { await self.hashTypes(for: $0, client: client) }
            }
        }
    }

    func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    private func pollActiveJobs(client: RcloneClient) async {
        for transfer in activeTransfers {
            guard transfer.origin != .finder, transfer.origin != .restic else { continue }
            guard let jobID = transfer.jobID else {
                logger.error("Active transfer \(transfer.id) has no rclone job ID")
                continue
            }
            do {
                let job = try await client.jobStatus(id: jobID)

                // Update progress from per-group stats while the job is still
                // running. `try?` keeps a transient stats failure non-fatal —
                // we'll retry on the next poll cycle.
                if !job.finished, !job.group.isEmpty {
                    if let stats = try? await client.getStats(group: job.group) {
                        let progress = computeProgress(from: stats)
                        setProgress(progress, forJobId: jobID)
                        updateRates(from: stats, forJobId: jobID)
                    }
                }

                if job.finished {
                    // A backup's summary needs the job's final counts; read
                    // them once before rclone expires the stats group.
                    let stats = transfer.backup == nil ? nil : try? await client.getStats(group: job.group)
                    let verification = job.success
                        ? await verification(srcFs: transfer.srcFs, dstFs: transfer.dstFs, client: client)
                        : nil
                    await handleFinished(jobID: jobID, job: job, stats: stats, verification: verification)
                }
            } catch {
                // "job not found" means rclone forgot the job (expired, or a
                // new daemon): end the transfer. Anything else is retried.
                logger.debug("Job \(jobID) status poll failed: \(error)")
                await handlePollFailure(jobID: jobID, error: error)
            }
        }
    }

    /// The check a successful job got, from both sides' hash types. nil when
    /// either lookup fails: the row then shows plain "Done".
    private func verification(srcFs: String, dstFs: String, client: RcloneClient) async -> TransferVerification? {
        guard let source = await hashTypes(for: srcFs, client: client),
              let destination = await hashTypes(for: dstFs, client: client) else { return nil }
        return TransferVerification.infer(sourceHashes: source, destinationHashes: destination)
    }

    private func hashTypes(for fs: String, client: RcloneClient) async -> [String]? {
        let root = TransferVerification.remoteRoot(of: fs)
        if let cached = hashTypesByRoot[root] { return cached }
        do {
            let hashes = try await client.hashTypes(fs: root)
            hashTypesByRoot[root] = hashes
            return hashes
        } catch {
            logger.debug("fsinfo for \(root, privacy: .private) failed: \(error)")
            return nil
        }
    }

    /// Publishes throughput + derived ETA for the row caption. rclone's
    /// top-level stats carry `speed` but no aggregate ETA, so we derive it
    /// from remaining bytes whenever bytes accounting is live.
    private func updateRates(from stats: StatsResponse, forJobId jobID: Int) {
        guard let idx = transfers.firstIndex(where: { $0.status.isActive && $0.jobID == jobID }) else { return }
        let speed = Int64(stats.speed)
        transfers[idx].speed = speed > 0 ? speed : nil
        if speed > 0, stats.totalBytes > 0, stats.bytes <= stats.totalBytes {
            transfers[idx].eta = TimeInterval(stats.totalBytes - stats.bytes) / TimeInterval(speed)
        } else {
            transfers[idx].eta = nil
        }
    }

    /// Computes overall progress from a `StatsResponse`:
    /// - prefers `totalBytes` / `bytes` when `totalBytes > 0`
    /// - falls back to averaging `transferring[].percentage` when bytes
    ///   accounting is missing (small files, multi-file batches early on)
    private func computeProgress(from stats: StatsResponse) -> Double {
        if stats.totalBytes > 0 {
            return max(0, min(1, Double(stats.bytes) / Double(stats.totalBytes)))
        }
        guard let transferring = stats.transferring, !transferring.isEmpty else { return 0 }
        let avg = Double(transferring.map(\.percentage).reduce(0, +)) / Double(transferring.count)
        return max(0, min(1, avg / 100.0))
    }

    @discardableResult
    private func persistRetainedHistory(now: Date = Date()) async -> Bool {
        guard retention != .untilQuit else { return true }
        let retained = TransferHistoryPolicy.prune(transfers.compactMap(\.record), retention: retention, now: now)
        let retainedIDs = Set(retained.map(\.id))
        transfers.removeAll { !$0.status.isActive && !retainedIDs.contains($0.id) }
        await pruneFinderLedger(for: retention, now: now)
        return await save(records: retained)
    }

    // MARK: - Finder transfer ledger

    @ObservationIgnored private var hadActiveFinderRecords = false
    private static let finderStaleInterval: TimeInterval = 90

    private func finderStatus(for record: FinderTransferLedgerRecord) -> TransferStatus {
        switch record.state {
        case .active: .active
        case .completed: .completed
        case .cancelled: .cancelled
        case .failed(let message): .failed(message)
        }
    }

    /// The check a finished Finder upload got; nil while unknown.
    private func finderVerification(
        for record: FinderTransferLedgerRecord, hashes: [String: [String]]
    ) -> TransferVerification? {
        if case .failed = record.state, record.uploadCheck == .hashesDiffer { return .mismatch }
        guard let copy = record.checkedCopy,
              let source = hashes[copy.source], let destination = hashes[copy.destination] else { return nil }
        return TransferVerification.infer(sourceHashes: source, destinationHashes: destination)
    }

    /// Merges the File Provider extension's ledger into the same list the
    /// app's own transfers use. Progress updates stay in memory; a terminal
    /// record is persisted with the rest of the history.
    ///
    /// `hashTypes` answers for an fs string, as `operations/fsinfo` does. A
    /// finished upload rclone checked waits in the ledger until a call that
    /// has it, so an upload that ended before the daemon was up still gets
    /// its check. A lookup that fails leaves plain "Done".
    func syncFinderTransfers(
        now: Date = Date(),
        hashTypes: (@MainActor (String) async -> [String]?)? = nil
    ) async {
        guard let finderLedgerIO else { return }
        guard var records = await finderLedgerIO.loadResult() else { return }

        // The lookups come first and the ledger is read again after them: a
        // row may be removed, or another upload finish, while they run.
        var checkedHashes: [String: [String]] = [:]
        if let hashTypes {
            var asked: Set<String> = []
            while true {
                let wanted = Set(records.compactMap(\.checkedCopy).flatMap { [$0.source, $0.destination] })
                    .subtracting(asked)
                if wanted.isEmpty { break }
                for fs in wanted { checkedHashes[fs] = await hashTypes(fs) }
                asked.formUnion(wanted)
                guard let reloaded = await finderLedgerIO.loadResult() else { return }
                records = reloaded
            }
        }

        guard !records.isEmpty || hadActiveFinderRecords else { return }
        hadActiveFinderRecords = records.contains { $0.state == .active }
        let recordIDs = Set(records.map(\.id))
        let finishedIDs = Set(records.lazy.filter {
            $0.state != .active && (hashTypes != nil || $0.checkedCopy == nil)
        }.map(\.id))
        var finishedChanged = false

        // A discarded record must not leave an active row keeping the Mac awake.
        let discarded = transfers.filter {
            $0.origin == .finder && $0.status.isActive && !recordIDs.contains($0.id)
        }
        if !discarded.isEmpty {
            let ids = Set(discarded.map(\.id))
            transfers.removeAll { ids.contains($0.id) }
        }
        var indices: [UUID: Int] = [:]
        for i in transfers.indices where recordIDs.contains(transfers[i].id) {
            indices[transfers[i].id] = i
        }

        for record in records {
            let stale = record.state == .active
                && now.timeIntervalSince(record.updatedAt) > Self.finderStaleInterval
            let status = stale ? .failed(Self.lostRunMessage) : finderStatus(for: record)
            let verification = finderVerification(for: record, hashes: checkedHashes)

            if let i = indices[record.id] {
                guard transfers[i].origin == .finder else { continue }
                if transfers[i].dstFs != record.destination {
                    transfers[i].dstFs = record.destination
                }
                if record.state == .active {
                    if stale {
                        // Stale is an app-side view only: the ledger record is
                        // not overwritten, so an extension that finishes later
                        // still wins.
                        if transfers[i].status.isActive {
                            transfers[i].status = .failed(Self.lostRunMessage)
                            transfers[i].completedAt = record.updatedAt
                            finishedChanged = true
                        }
                    } else if !transfers[i].status.isActive {
                        // A heartbeat resumed after a transiently stale poll.
                        transfers[i].status = .active
                        transfers[i].completedAt = nil
                        finishedChanged = true
                    } else if abs(transfers[i].progress - record.progress) > 0.001 {
                        transfers[i].progress = record.progress
                    }
                } else if !transfers[i].status.hasSameOutcome(as: status)
                            || transfers[i].completedAt != record.completedAt
                            || (verification != nil && transfers[i].verification != verification) {
                    // Terminal ledger state is authoritative, including over
                    // an earlier app-side stale failure.
                    transfers[i].status = status
                    transfers[i].progress = record.progress
                    transfers[i].completedAt = record.completedAt
                    if let verification { transfers[i].verification = verification }
                    finishedChanged = true
                }
            } else {
                transfers.append(Transfer(
                    jobID: nil,
                    operation: TransferOperation(record.kind),
                    srcFs: record.source,
                    dstFs: record.destination,
                    startedAt: record.startedAt,
                    completedAt: stale ? record.updatedAt : record.completedAt,
                    status: status,
                    origin: .finder,
                    nimbusUUID: record.id,
                    progress: record.progress,
                    verification: verification
                ))
                if !status.isActive { finishedChanged = true }
            }
        }

        updateSleepActivity()
        // Acknowledge only terminal files from this poll. Stale failures are
        // provisional and a failed or queued save must be retried next poll.
        if finishedChanged || !finishedIDs.isEmpty {
            if await persistRetainedHistory(now: now) {
                await finderLedgerIO.remove(ids: finishedIDs)
            }
        }
    }

    @discardableResult
    private func save(records: [TransferRecord]) async -> Bool {
        do {
            return try await historyWriter.save(records)
        } catch {
            logger.error("Unable to save transfer history: \(error.localizedDescription)")
            return false
        }
    }
}

private extension FinderTransferLedgerRecord {
    /// Both sides of a finished upload that rclone copied itself.
    var checkedCopy: (source: String, destination: String)? {
        guard case .completed = state, case .copied(let fs)? = uploadCheck else { return nil }
        return (source, fs)
    }
}

/// Runs the ledger's synchronous file I/O off the main actor, serialising
/// reads and writes so a poll never blocks SwiftUI.
private actor FinderLedgerIO {
    private let ledger: FinderTransferLedger

    init(_ ledger: FinderTransferLedger) {
        self.ledger = ledger
    }

    func load() -> [FinderTransferLedgerRecord] { ledger.load() }

    func loadResult() -> [FinderTransferLedgerRecord]? { ledger.loadResult() }

    func save(_ record: FinderTransferLedgerRecord) { ledger.save(record) }

    func clearCancel(id: UUID) { ledger.clearCancel(id: id) }

    func requestCancel(id: UUID) { ledger.requestCancel(id: id) }

    func remove(ids: Set<UUID>) { ledger.remove(ids: ids) }

    func removeFinished(olderThan cutoff: Date) { ledger.removeFinished(olderThan: cutoff) }

    func removeStaleActive(olderThan cutoff: Date) { ledger.removeStaleActive(olderThan: cutoff) }

    func removeAllFinished() { ledger.removeAllFinished() }
}

private extension TransferStatus {
    /// Compares only the outcome kind, never a saved localized failure text.
    func hasSameOutcome(as other: TransferStatus) -> Bool {
        switch (self, other) {
        case (.active, .active), (.completed, .completed),
             (.cancelled, .cancelled), (.failed, .failed):
            true
        default:
            false
        }
    }
}

private extension TransferOperation {
    init(_ kind: FinderTransferLedgerRecord.Kind) {
        switch kind {
        case .upload: self = .upload
        case .download: self = .download
        case .delete: self = .delete
        case .rename: self = .rename
        case .createFolder: self = .createFolder
        }
    }
}
