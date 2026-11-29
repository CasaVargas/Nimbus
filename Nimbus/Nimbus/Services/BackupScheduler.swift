import AppKit
import Foundation
import Observation

/// Decides which saved backups are due and when to wake next. Pure: the
/// caller supplies the clock and the set of jobs already queued or running.
///
/// A job's next run is the first slot after the start of its last attempt
/// (or after approval if it never ran). A failed run is not retried early,
/// and any number of missed slots yields a single run.
struct BackupSchedulePlanner {
    let calendar: Calendar

    /// Jobs whose next run is at or before `now`: scheduled, eligible (see
    /// `eligibleNextRun`), not queued or running.
    func dueJobs(_ jobs: [BackupJob], now: Date, busy: Set<UUID>) -> [UUID] {
        jobs.compactMap { job in
            guard !busy.contains(job.id), let next = eligibleNextRun(for: job), next <= now else { return nil }
            return job.id
        }
    }

    /// The earliest future next run among eligible jobs, or nil.
    func nextWake(_ jobs: [BackupJob], now: Date) -> Date? {
        jobs.compactMap { eligibleNextRun(for: $0) }.filter { $0 > now }.min()
    }

    /// Anchor = lastRun?.startedAt ?? approvedAt ?? createdAt. Nil for manual jobs.
    func nextRun(for job: BackupJob) -> Date? {
        let anchor = job.lastRun?.startedAt ?? job.approvedAt ?? job.createdAt
        return job.schedule.nextRun(after: anchor, calendar: calendar)
    }

    /// `nextRun` for a job that may run on its schedule: approved, not
    /// paused, and not stopped at its removal limit since its last approval.
    func eligibleNextRun(for job: BackupJob) -> Date? {
        guard job.isApproved, !job.isPaused, !job.isStoppedAtRemovalLimit else { return nil }
        return nextRun(for: job)
    }
}

/// Runs saved backups on their schedule while Nimbus is open. One task
/// sleeps until the earliest next run; it is re-created on every `replan`.
///
/// `start()` and catch-up re-plans (wake, daemon reconnect) first wait
/// `settleDelay` so the network and login-item retries finish, then run every
/// job whose slot passed while Nimbus was quit or asleep. Clock and time-zone
/// changes, and a timer that fires more than `catchUpThreshold` late, take the
/// same path. Other re-plans (job edits, a finished run) re-arm the timer at
/// once, and send a job that is already due through the settle pass.
@Observable
@MainActor
final class BackupScheduler {
    /// A due job whose slot is further past than this runs as a catch-up.
    static let catchUpThreshold: TimeInterval = 5 * 60

    @ObservationIgnored private let store: BackupStore
    @ObservationIgnored private let launcher: any BackupLaunching
    @ObservationIgnored private let planner: BackupSchedulePlanner
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let settleDelay: Duration
    @ObservationIgnored private let busy: @MainActor () -> Set<UUID>
    /// True while scheduled runs wait (`BackgroundWorkHold`).
    @ObservationIgnored private let holdsBack: @MainActor () -> Bool
    @ObservationIgnored private let workspaceCenter: NotificationCenter
    @ObservationIgnored private let systemCenter: NotificationCenter

    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// When the pending catch-up pass runs; nothing runs before it.
    private var catchUpAt: Date?
    /// Passes still enqueueing (a cancelled timer's pass runs to the end).
    private var passesUnderWay = 0
    /// Due jobs the last pass held back on an expensive or constrained network.
    private(set) var heldBackJobs = 0
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    init(
        store: BackupStore,
        launcher: any BackupLaunching,
        planner: BackupSchedulePlanner,
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping () -> Date = Date.init,
        settleDelay: Duration = .seconds(60),
        busy: @escaping @MainActor () -> Set<UUID>,
        holdsBack: @escaping @MainActor () -> Bool = { false },
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        systemCenter: NotificationCenter = .default
    ) {
        self.store = store
        self.launcher = launcher
        self.planner = planner
        self.clock = clock
        self.now = now
        self.settleDelay = settleDelay
        self.busy = busy
        self.holdsBack = holdsBack
        self.workspaceCenter = workspaceCenter
        self.systemCenter = systemCenter
    }

    /// A catch-up is coming: a settle is scheduled or a pass is enqueueing
    /// due jobs. Home holds back "hasn't run" while it is.
    var isCatchUpPending: Bool { catchUpAt != nil || passesUnderWay > 0 }

    /// `start()` has run; a background launch waits for it before quitting.
    var hasStarted: Bool { isStarted }

    /// Call once, after the first daemon connect.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        observe(NSWorkspace.didWakeNotification, on: workspaceCenter, catchingUp: true)
        // A clock or time-zone change can move a slot into the past; catch
        // it up rather than leave it until the next wake or launch.
        observe(.NSSystemClockDidChange, on: systemCenter, catchingUp: true)
        observe(.NSSystemTimeZoneDidChange, on: systemCenter, catchingUp: true)
        replan(catchingUp: true)
    }

    /// Re-arms the timer. `catchingUp` (wake, daemon reconnect, clock or
    /// time-zone change) first waits the settle delay and then runs every
    /// due job. Otherwise the timer times future slots, and a job that is
    /// already due (a run that outlasted its next slot, a resume, a new
    /// schedule on an old job) goes through the same settle pass, unless one
    /// is already pending or a pass is under way (it re-reads the jobs).
    /// A refused enqueue doesn't re-plan, so a job the runner turns away
    /// waits for the next trigger instead of looping. Ignored until `start()`.
    func replan(catchingUp: Bool = false) {
        guard isStarted else { return }
        if catchingUp {
            catchUpAt = now().addingTimeInterval(Self.seconds(settleDelay))
        } else if catchUpAt == nil, passesUnderWay == 0,
                  !planner.dueJobs(store.jobs, now: now(), busy: busy()).isEmpty {
            catchUpAt = now().addingTimeInterval(Self.seconds(settleDelay))
        }
        timer?.cancel()
        timer = Task { [weak self] in await self?.runTimer() }
    }

    func stop() {
        isStarted = false
        timer?.cancel()
        timer = nil
        catchUpAt = nil
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
        observers = []
    }

    private func runTimer() async {
        while !Task.isCancelled {
            let isCatchUp = catchUpAt != nil
            guard let target = catchUpAt ?? planner.nextWake(store.jobs, now: now()) else { return }
            let delay = target.timeIntervalSince(now())
            if delay > 0 {
                do {
                    try await clock.sleep(for: .seconds(delay))
                } catch {
                    return
                }
            }
            // A re-plan may land between the clock firing and this task
            // resuming; its timer owns `catchUpAt` now.
            guard !Task.isCancelled else { return }
            if !isCatchUp, now().timeIntervalSince(target) > Self.catchUpThreshold {
                // Fired well after its slot (the Mac just woke, say): give
                // the network the settle delay before running anything.
                catchUpAt = now().addingTimeInterval(Self.seconds(settleDelay))
                continue
            }
            catchUpAt = nil
            // A re-plan during this pass (a run recorded, say) cancels this
            // task and arms a new timer; the pass still finishes, because
            // the new timer only times future slots.
            await enqueueDueJobs()
        }
    }

    /// Enqueues due jobs one at a time, re-reading the jobs before each, so
    /// a job paused, edited or stopped earlier in the pass is skipped and one
    /// that became due during it is included. Each job is tried once per pass.
    private func enqueueDueJobs() async {
        passesUnderWay += 1
        defer { passesUnderWay -= 1 }
        var tried: Set<UUID> = []
        while isStarted {
            let current = now()
            let due = planner.dueJobs(store.jobs, now: current, busy: busy().union(tried))
            guard let jobID = due.first else {
                heldBackJobs = 0
                return
            }
            // Held jobs stay due; a re-plan once the network is normal runs them.
            if holdsBack() {
                heldBackJobs = due.count
                return
            }
            tried.insert(jobID)
            guard let job = store.job(id: jobID), let slot = planner.nextRun(for: job) else { continue }
            let trigger: BackupRunSummary.Trigger =
                current.timeIntervalSince(slot) > Self.catchUpThreshold ? .catchUp : .scheduled
            // A fresh task, so a re-plan that cancels the timer mid-pass
            // doesn't also cancel the runner's start request.
            let launcher = launcher
            await Task { await launcher.enqueue(jobID, trigger: trigger) }.value
        }
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter, catchingUp: Bool) {
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.replan(catchingUp: catchingUp) }
        }
        observers.append((center, token))
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
