import Foundation
import RcloneKit

/// Everything Home (and, in Phase 2, the menu bar) says about the user's
/// clouds, computed in one place so the two surfaces can never disagree.
/// Pure data: built by `CloudSummaryBuilder` from live services, rendered by
/// views, unit-tested without any of them.
struct CloudSummary: Equatable {
    enum Health: Equatable {
        case ready, busy, checking, needsSignIn, unreachable, failing
    }

    struct Row: Equatable, Identifiable {
        let id: String
        let providerType: String
        let providerName: String
        let health: Health
        /// Plain-language status: "Ready", "Uploading 3 items, 2 min left".
        let sentence: String
        let quota: StorageQuota?
        let isInFinder: Bool
        /// Index into `CloudTint.slots`, assigned in sidebar order.
        let tint: Int
        let lastConnected: Date?
        /// rclone's own message for `.failing` / `.unreachable`, for detail views.
        let errorDetail: String?
        /// A Google Drive cloud signed in through rclone's shared client ID.
        var usesSharedGoogleID = false
        /// False for combines, unions and wrappers whose storage is already
        /// counted under their underlying clouds.
        var countsTowardTotals = true
        /// For a combine/union, how many member clouds its quota sums ("3 of 4 clouds").
        var storageNote: CloudTopology.CloudsNote? = nil

        var name: String { id }
    }

    struct Busy: Equatable {
        enum Direction: Equatable { case up, down }
        let progress: Double
        let sentence: String
        let direction: Direction
        /// The cloud whose Transfers tab "Show Transfers" opens.
        let focusCloud: String?
        let eta: TimeInterval?
    }

    enum Overall: Equatable {
        case starting
        case engineDown(String)
        case noClouds
        case allReady
        case busy(Busy)
        case needsAttention(Row)
    }

    enum Suggestion: Equatable, Identifiable {
        case nearlyFull(Row)
        case notInFinder(Row)
        /// Showing it in Finder failed: the reason, from `FileProviderBridge.addFailures`,
        /// and what tells this failure from others of the same cloud.
        case finderUnavailable(Row, String, key: String)
        case backup(BackupNote)
        /// A Google Drive cloud on rclone's shared, rate-limited client ID.
        case sharedGoogleID(Row)
        case finderTip(FinderTip)

        var id: String {
            switch self {
            case .sharedGoogleID(let row): "sharedid:\(row.id)"
            case .nearlyFull(let row): "full:\(row.id)"
            case .notInFinder(let row): "finder:\(row.id)"
            case .finderUnavailable(let row, _, let key): "finderfail:\(row.id):\(key)"
            case .backup(let note): note.dismissKey
            case .finderTip(let tip): tip.id
            }
        }
    }

    /// Something to choose about a cloud in Finder, on its Finder tab. The
    /// provider it belongs to words it and decides when it's due.
    struct FinderTip: Equatable {
        let id: String
        let cloud: String
        let title: String
        let message: String
    }

    /// One saved backup that needs a look. The sentence is the whole title:
    /// "Documents to B2 hasn't run in 3 days".
    struct BackupNote: Equatable {
        enum Kind: Equatable { case stopped, failed, hasntRun }
        let jobID: UUID
        let kind: Kind
        let sentence: String
        /// Names the run it is about, so dismissing today's failure doesn't
        /// hide the next one.
        let dismissKey: String
    }

    let rows: [Row]
    let overall: Overall
    /// Highest-priority problem, shown as Home's single banner.
    let attention: Row?
    let suggestions: [Suggestion]
    /// Sum of every known `used`.
    let usedBytes: Int64
    /// Sum of `free` over clouds that report a limit; nil when none do, so
    /// Home never invents free space for pay-as-you-go storage.
    let freeBytes: Int64?
    /// Width of the aggregate bar: limits where known, plus usage for clouds
    /// without one, so the bar never overflows.
    let capacityBytes: Int64
}

/// Fixed, distinct system colors for the aggregate bar. Not brand colors:
/// two Google Drive accounts would share one.
enum CloudTint {
    static let count = 8
    static func slot(forIndex index: Int) -> Int { index < count - 1 ? index : count - 1 }
}

enum CloudSummaryBuilder {
    static let nearlyFullThreshold = 0.9
    /// An unreachable cloud only earns the banner after this long, so a NAS
    /// that is simply "at home" while you're out doesn't nag.
    static let unreachableGrace: TimeInterval = 24 * 60 * 60

    static func build(
        remotes: [Remote],
        statuses: [String: RemoteStatus],
        quotas: [String: StorageQuota],
        activeTransfers: [Transfer],
        isInFinder: (String) -> Bool,
        providerName: (String) -> String,
        lastConnected: [String: Date],
        dismissedSuggestions: Set<String>,
        daemon: RcloneDaemon.Status,
        now: Date,
        backups: [BackupJob] = [],
        busyBackups: Set<UUID> = [],
        backupCatchUpPending: Bool = false,
        calendar: Calendar = .autoupdatingCurrent,
        finderFailures: [String: FinderAddFailures.Failure] = [:],
        finderTips: [CloudSummary.FinderTip] = [],
        resolveType: (Remote) -> String = { $0.type }
    ) -> CloudSummary {
        let rows = remotes.enumerated().map { index, remote in
            let type = resolveType(remote)
            let status = statuses[remote.name] ?? .unknown
            let combined = CloudTopology.combinedQuota(of: remote, in: remotes, quotas: quotas, status: status)
            let quota = CloudTopology.multiTypes.contains(remote.type)
                ? combined?.quota
                : quotas[remote.name]
            return row(for: remote, type: type, index: index,
                status: status,
                quota: quota,
                countsTowardTotals: CloudTopology.countsTowardTotals(remote, in: remotes),
                storageNote: combined?.note,
                transfers: activeTransfers.filter { $0.involves(remote: remote.name) },
                isInFinder: isInFinder(remote.name),
                providerName: providerName(type),
                lastConnected: lastConnected[remote.name])
        }

        let attention = attentionRow(in: rows, now: now)
        let overall: CloudSummary.Overall
        switch daemon {
        case .idle, .starting: overall = .starting
        case .error(let message): overall = .engineDown(message)
        // Asleep keeps the last known status; any use wakes the engine.
        case .connected, .asleep:
            if rows.isEmpty {
                overall = .noClouds
            } else if let attention {
                overall = .needsAttention(attention)
            } else if let busy = busySummary(activeTransfers, cloudNames: Set(remotes.map(\.name))) {
                overall = .busy(busy)
            } else {
                overall = .allReady
            }
        }

        let totals = StorageTotals(quotas: rows.filter(\.countsTowardTotals).compactMap(\.quota))

        return CloudSummary(
            rows: rows,
            overall: overall,
            attention: attention,
            suggestions: suggestions(
                for: rows, backups: backups, busyBackups: busyBackups, backupCatchUpPending: backupCatchUpPending,
                dismissed: dismissedSuggestions, now: now, calendar: calendar, finderFailures: finderFailures,
                finderTips: finderTips),
            usedBytes: totals.usedBytes,
            freeBytes: totals.freeBytes,
            capacityBytes: totals.capacityBytes
        )
    }

    // MARK: - Rows

    private static func row(
        for remote: Remote, type: String, index: Int, status: RemoteStatus, quota: StorageQuota?,
        countsTowardTotals: Bool, storageNote: CloudTopology.CloudsNote?,
        transfers: [Transfer], isInFinder: Bool, providerName: String, lastConnected: Date?
    ) -> CloudSummary.Row {
        let health: CloudSummary.Health
        var sentence: String
        var detail: String?

        // A Finder delete is a cloud-side change, not a download; it does not
        // feed the "Uploading"/"Downloading" sentence. The destination side
        // still tells uploads from downloads (Finder downloads end in /Finder).
        let moving = transfers.filter { $0.operation != .delete }
        let uploads = moving.filter { $0.dstFs.hasPrefix("\(remote.name):") }
        let downloads = moving.filter { !$0.dstFs.hasPrefix("\(remote.name):") }
        if !uploads.isEmpty {
            health = .busy
            sentence = uploadingSentence(uploads)
        } else if !downloads.isEmpty {
            health = .busy
            sentence = downloadingSentence(downloads)
        } else {
            switch status {
            case .authNeeded:
                health = .needsSignIn
                sentence = status.shortText
            case .unreachable(let reason):
                health = .unreachable
                sentence = status.shortText
                detail = reason
            case .error(let reason):
                health = .failing
                sentence = status.shortText
                detail = reason
            case .unknown:
                health = .checking
                sentence = status.shortText
            case .connected:
                health = .ready
                sentence = status.shortText
            }
        }

        return CloudSummary.Row(
            id: remote.name,
            providerType: type,
            providerName: providerName,
            health: health,
            sentence: sentence,
            quota: quota,
            isInFinder: isInFinder,
            tint: CloudTint.slot(forIndex: index),
            lastConnected: lastConnected,
            errorDetail: detail,
            usesSharedGoogleID: SharedGoogleClientID.isUsed(by: remote),
            countsTowardTotals: countsTowardTotals,
            storageNote: storageNote
        )
    }

    /// One function per verb, and each sentence whole: a verb is never
    /// dropped into another language's sentence. The count is a catalog plural.
    /// Time left is its own clause, joined on by `joined`.
    static func uploadingSentence(_ transfers: [Transfer]) -> String {
        let sentence = String(
            localized: "Uploading \(transfers.count) items",
            comment: "Status of a cloud: how many items are being sent to it. The number is the count of items.")
        return withTimeLeft(sentence, transfers)
    }

    static func downloadingSentence(_ transfers: [Transfer]) -> String {
        let sentence = String(
            localized: "Downloading \(transfers.count) items",
            comment: "Status of a cloud: how many items are being fetched from it. The number is the count of items.")
        return withTimeLeft(sentence, transfers)
    }

    private static func withTimeLeft(_ sentence: String, _ transfers: [Transfer]) -> String {
        guard let eta = transfers.compactMap(\.eta).max() else { return sentence }
        return joined(sentence, timeLeftText(eta))
    }

    /// A sentence, then one more clause after a comma.
    static func joined(_ sentence: String, _ clause: String) -> String {
        String(
            localized: "\(sentence), \(clause)",
            comment: "Two pieces of text joined by a comma. Used for a status sentence and its time-left clause, such as Uploading 3 items, 2 min left, and for a cloud's name and its status line in VoiceOver.")
    }

    /// How long a transfer has left, as a clause of its own.
    static func timeLeftText(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60:
            return String(localized: "less than a minute left", comment: "Time left on a transfer")
        case ..<3600:
            let minutes = Int((seconds / 60).rounded())
            return String(localized: "\(minutes) min left",
                          comment: "Time left on a transfer, in minutes. The number is the minutes; min is short for minutes.")
        default:
            return hoursLeftText(seconds)
        }
    }

    /// The same, for the menu bar's progress line, where minutes are approximate.
    static func roughTimeLeftText(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60:
            return timeLeftText(seconds)
        case ..<3600:
            let minutes = Int((seconds / 60).rounded())
            return String(localized: "about \(minutes) min left",
                          comment: "Approximate time left on a transfer, in minutes. The number is the minutes; min is short for minutes.")
        default:
            return hoursLeftText(seconds)
        }
    }

    private static func hoursLeftText(_ seconds: TimeInterval) -> String {
        let hours = Int((seconds / 3600).rounded())
        return String(localized: "about \(hours) hours left",
                      comment: "Approximate time left on a transfer, in hours. The number is the hours.")
    }

    // MARK: - Overall

    /// Destinations that aren't a configured cloud are local paths, so a
    /// batch where every destination is local reads as a download.
    private static func busySummary(_ active: [Transfer], cloudNames: Set<String>) -> CloudSummary.Busy? {
        // Finder deletes are cloud-side and instantaneous; they are not a
        // download to this Mac.
        let active = active.filter { $0.operation != .delete }
        guard !active.isEmpty else { return nil }
        let progress = active.map(\.progress).reduce(0, +) / Double(active.count)
        let count = active.count
        let destinations = Set(active.map { cloudName(of: $0.dstFs) })
        let cloudDestinations = destinations.filter { cloudNames.contains($0) }
        let isDownload = cloudDestinations.isEmpty
        let sentence: String
        if isDownload {
            sentence = String(localized: "Downloading \(count) items to this Mac",
                              comment: "Menu bar and Home status. The number is the count of items.")
        } else if destinations.count == 1, let dest = destinations.first {
            sentence = String(localized: "Copying \(count) items to \(dest)",
                              comment: "Menu bar and Home status. First: the count of items. Second: the name of the cloud they go to.")
        } else {
            sentence = String(localized: "Copying \(count) items",
                              comment: "Menu bar and Home status, when the items go to more than one cloud. The number is the count of items.")
        }
        let focus = isDownload
            ? active.map { cloudName(of: $0.srcFs) }.first { cloudNames.contains($0) }
            : active.map { cloudName(of: $0.dstFs) }.first { cloudNames.contains($0) }
        return .init(progress: progress, sentence: sentence,
                     direction: isDownload ? .down : .up,
                     focusCloud: focus,
                     eta: active.compactMap(\.eta).max())
    }

    /// needsSignIn beats failing beats long-unreachable; sidebar order breaks
    /// ties. Busy and checking clouds never get the banner.
    private static func attentionRow(in rows: [CloudSummary.Row], now: Date) -> CloudSummary.Row? {
        if let row = rows.first(where: { $0.health == .needsSignIn }) { return row }
        if let row = rows.first(where: { $0.health == .failing }) { return row }
        return rows.first { row in
            guard row.health == .unreachable else { return false }
            guard let last = row.lastConnected else { return true }
            return now.timeIntervalSince(last) > unreachableGrace
        }
    }

    private static func suggestions(
        for rows: [CloudSummary.Row], backups: [BackupJob], busyBackups: Set<UUID>, backupCatchUpPending: Bool,
        dismissed: Set<String>, now: Date, calendar: Calendar, finderFailures: [String: FinderAddFailures.Failure],
        finderTips: [CloudSummary.FinderTip]
    ) -> [CloudSummary.Suggestion] {
        // A backup that needs you outranks storage tips.
        var result: [CloudSummary.Suggestion] = BackupSuggestions
            .notes(for: backups, now: now, calendar: calendar, busy: busyBackups, catchUpPending: backupCatchUpPending)
            .map { .backup($0) }
        // Onboarding and the launch sync can't show why a cloud didn't make
        // it into Finder; this does, until an add succeeds.
        for row in rows {
            if let failure = finderFailures[row.name] {
                result.append(.finderUnavailable(row, failure.message, key: failure.dismissKey))
            }
        }
        result += finderTips.map { .finderTip($0) }
        // Slow, failing folders and a retirement date outrank storage tips.
        // Only for a cloud that's signed in: one that needs sign-in gets
        // that banner first.
        for row in rows where row.usesSharedGoogleID && row.health != .needsSignIn {
            result.append(.sharedGoogleID(row))
        }
        for row in rows where row.countsTowardTotals && (row.quota?.fraction ?? 0) >= nearlyFullThreshold {
            result.append(.nearlyFull(row))
        }
        for row in rows where row.health == .ready && !row.isInFinder && finderFailures[row.name] == nil {
            result.append(.notInFinder(row))
        }
        return Array(result.filter { !dismissed.contains($0.id) }.prefix(2))
    }

    static func cloudName(of fs: String) -> String {
        fs.split(separator: ":", maxSplits: 1).first.map(String.init) ?? fs
    }
}

/// One finished transfer, worded for Home's activity list.
struct ActivityLine: Equatable, Identifiable {
    let id: UUID
    let text: String
    let date: Date
    let isFailure: Bool
    /// Where a click goes: the destination cloud, or for a backup the
    /// Backups screen on that job (its destination may be on this Mac).
    let route: AppRouter.Route

    static func lines(from finished: [Transfer], limit: Int = 5) -> [ActivityLine] {
        finished
            .compactMap { transfer -> ActivityLine? in
                guard let date = transfer.completedAt else { return nil }
                let finder = transfer.origin == .finder
                let remoteFs = transfer.cloudFs
                let dest = CloudSummaryBuilder.cloudName(of: remoteFs)
                let item = finder ? itemName(of: remoteFs) : itemName(of: transfer.srcFs)
                let text: String
                if transfer.origin == .backup {
                    guard let backupText = backupText(for: transfer, item: item) else { return nil }
                    return ActivityLine(id: transfer.id, text: backupText, date: date,
                                        isFailure: isBackupFailure(transfer),
                                        route: .backups(transfer.backup?.backupID))
                }
                switch transfer.status {
                case .completed:
                    text = switch transfer.operation {
                    case .copy, .upload: String(localized: "Copied \(item) to \(dest)", comment: "Recent activity. First: a file or folder name. Second: the name of the cloud it was copied to.")
                    case .move, .rename: String(localized: "Moved \(item) to \(dest)", comment: "Recent activity. First: a file or folder name. Second: the name of the cloud it was moved to.")
                    case .sync: String(localized: "Synced \(item) to \(dest)", comment: "Recent activity. First: a file or folder name. Second: the name of the cloud it was synced to.")
                    case .download: String(localized: "Downloaded \(item) from \(dest)", comment: "Recent activity. First: a file name. Second: the name of the cloud it was downloaded from.")
                    case .delete: String(localized: "Deleted \(item) from \(dest)", comment: "Recent activity. First: a file or folder name. Second: the name of the cloud it was deleted from.")
                    case .createFolder: String(localized: "Created \(item) in \(dest)", comment: "Recent activity. First: a folder name. Second: the name of the cloud it was created in.")
                    }
                case .failed:
                    text = switch transfer.operation {
                    case .copy, .upload: String(localized: "Couldn't copy \(item) to \(dest)", comment: "Recent activity, a failure. First: a file or folder name. Second: the name of the cloud.")
                    case .move, .rename: String(localized: "Couldn't move \(item) to \(dest)", comment: "Recent activity, a failure. First: a file or folder name. Second: the name of the cloud.")
                    case .sync: String(localized: "Couldn't sync \(item) to \(dest)", comment: "Recent activity, a failure. First: a file or folder name. Second: the name of the cloud.")
                    case .download: String(localized: "Couldn't download \(item) from \(dest)", comment: "Recent activity, a failure. First: a file name. Second: the name of the cloud.")
                    case .delete: String(localized: "Couldn't delete \(item) in \(dest)", comment: "Recent activity, a failure. First: a file or folder name. Second: the name of the cloud.")
                    case .createFolder: String(localized: "Couldn't create \(item) in \(dest)", comment: "Recent activity, a failure. First: a folder name. Second: the name of the cloud.")
                    }
                case .cancelled, .active:
                    return nil
                }
                return ActivityLine(id: transfer.id, text: text, date: date,
                                    isFailure: { if case .failed = transfer.status { true } else { false } }(),
                                    route: .cloud(dest))
            }
            .sorted { $0.date > $1.date }
            .prefix(limit)
            .map { $0 }
    }

    /// "Backed up Documents to B2", "Backup Documents to B2 failed", or
    /// "Backup Documents to B2 stopped" for a run that hit its removal limit.
    /// Cancelled runs say nothing, like any other cancelled transfer.
    private static func backupText(for transfer: Transfer, item: String) -> String? {
        let title = transfer.backup.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? item
        if case .limitHit = transfer.summary?.outcome { return String(localized: "Backup \(title) stopped", comment: "Recent activity: a backup stopped before finishing because it would have removed too many files. The text is the backup's name.") }
        switch transfer.status {
        case .completed: return String(localized: "Backed up \(title)", comment: "Recent activity: a backup finished. The text is the backup's name.")
        case .failed: return String(localized: "Backup \(title) failed", comment: "Recent activity: a backup failed. The text is the backup's name.")
        case .cancelled, .active: return nil
        }
    }

    /// A failed run or one stopped at its removal limit, from the run
    /// itself, never from the job's name.
    private static func isBackupFailure(_ transfer: Transfer) -> Bool {
        if case .limitHit = transfer.summary?.outcome { return true }
        if case .failed = transfer.status { return true }
        return false
    }

    /// "Personal:Photos/Yosemite 2026" → "Yosemite 2026"; a bare "Personal:" → "Personal".
    static func itemName(of fs: String) -> String {
        let parts = fs.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let path = parts.count > 1 ? String(parts[1]) : ""
        if let last = path.split(separator: "/").last { return String(last) }
        return String(parts.first ?? Substring(fs))
    }
}

/// What Home says about saved backups that need a look. Pure: the caller
/// supplies the clock and calendar. Whether and when a job runs on schedule
/// is `BackupSchedulePlanner`'s call; nothing here re-derives it.
enum BackupSuggestions {
    /// A run that failed stops being news after this long.
    static let failedWindow: TimeInterval = 7 * 24 * 60 * 60
    /// "Hasn't run" needs at least this many missed slots.
    static let missedSlotsMinimum = 3

    /// At most one note per job: stopped, then failed, then hasn't run; the
    /// list is in that order too, store order within a kind. Paused,
    /// unapproved and manual jobs never get one, and neither does a job in
    /// `busy` (queued, starting or running): its run is the answer.
    /// While `catchUpPending` (the scheduler is about to run every due job)
    /// no job "hasn't run"; failed and stopped notes still show.
    static func notes(for jobs: [BackupJob], now: Date, calendar: Calendar,
                      busy: Set<UUID> = [], catchUpPending: Bool = false) -> [CloudSummary.BackupNote] {
        let planner = BackupSchedulePlanner(calendar: calendar)
        let notes = jobs.compactMap { job -> CloudSummary.BackupNote? in
            guard !busy.contains(job.id) else { return nil }
            return note(for: job, planner: planner, catchUpPending: catchUpPending, now: now, calendar: calendar)
        }
        // By kind, store order within one: Home shows two, and a stopped job
        // is the only kind that never runs again on its own.
        return [CloudSummary.BackupNote.Kind.stopped, .failed, .hasntRun].flatMap { kind in
            notes.filter { $0.kind == kind }
        }
    }

    private static func note(
        for job: BackupJob, planner: BackupSchedulePlanner, catchUpPending: Bool, now: Date, calendar: Calendar
    ) -> CloudSummary.BackupNote? {
        guard job.isApproved, !job.isPaused, planner.nextRun(for: job) != nil else { return nil }
        if let run = job.lastRun {
            if job.isStoppedAtRemovalLimit {
                return .init(jobID: job.id, kind: .stopped,
                             sentence: stoppedSentence(job.name, when(run.startedAt, now: now, calendar: calendar)),
                             dismissKey: key("stopped", job, run.startedAt))
            }
            if case .failed = run.outcome, now.timeIntervalSince(run.startedAt) <= failedWindow {
                return .init(jobID: job.id, kind: .failed,
                             sentence: failedSentence(job.name, when(run.startedAt, now: now, calendar: calendar)),
                             dismissKey: key("failed", job, run.startedAt))
            }
        }
        guard !catchUpPending, let first = planner.eligibleNextRun(for: job), first <= now,
              missedSlots(from: first, schedule: job.schedule, now: now, calendar: calendar) >= missedSlotsMinimum
        else { return nil }
        let since = job.lastRun?.startedAt ?? job.approvedAt ?? job.createdAt
        return .init(jobID: job.id, kind: .hasntRun,
                     sentence: hasntRunSentence(job.name, elapsed(since: since, now: now, calendar: calendar)),
                     dismissKey: key("overdue", job, since))
    }

    private static func key(_ kind: String, _ job: BackupJob, _ date: Date) -> String {
        "backup-\(kind):\(job.id.uuidString):\(Int(date.timeIntervalSince1970))"
    }

    /// Slots from `first` (the first slot after the anchor) up to `now`,
    /// counting no further than the minimum.
    private static func missedSlots(from first: Date, schedule: BackupSchedule, now: Date, calendar: Calendar) -> Int {
        var count = 0
        var slot: Date? = first
        while let current = slot, current <= now, count < missedSlotsMinimum {
            count += 1
            slot = schedule.nextRun(after: current, calendar: calendar)
        }
        return count
    }

    /// How long since a backup last ran: whole days, or hours when under a day.
    enum Span: Equatable { case days(Int), hours(Int) }

    /// When a backup ran, by calendar day.
    enum Ago: Equatable { case lastNight, today, yesterday, daysAgo(Int) }

    static func elapsed(since: Date, now: Date, calendar: Calendar) -> Span {
        let days = calendar.dateComponents([.day], from: since, to: now).day ?? 0
        if days >= 1 { return .days(days) }
        return .hours(max(0, calendar.dateComponents([.hour], from: since, to: now).hour ?? 0))
    }

    /// "last night" (6 PM yesterday to 6 AM today), else today, yesterday
    /// or N days ago, by calendar day.
    static func when(_ date: Date, now: Date, calendar: Calendar) -> Ago {
        let today = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
           let nightStart = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: yesterday),
           let nightEnd = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: today),
           date >= nightStart, date < nightEnd {
            return .lastNight
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
        switch days {
        case ..<1: return .today
        case 1: return .yesterday
        default: return .daysAgo(days)
        }
    }

    // One whole sentence per case: no time phrase is dropped into another sentence.

    static func failedSentence(_ name: String, _ ago: Ago) -> String {
        switch ago {
        case .lastNight:
            String(localized: "\(name) failed last night", comment: "Home suggestion title: a backup's last run failed, between 6 PM yesterday and 6 AM today. The text is the backup's name.")
        case .today:
            String(localized: "\(name) failed today", comment: "Home suggestion title: a backup's last run failed earlier today. The text is the backup's name.")
        case .yesterday:
            String(localized: "\(name) failed yesterday", comment: "Home suggestion title: a backup's last run failed yesterday. The text is the backup's name.")
        case .daysAgo(let days):
            String(localized: "\(name) failed \(days) days ago", comment: "Home suggestion title: a backup's last run failed some days ago. First: the backup's name. Second: the number of days.")
        }
    }

    static func stoppedSentence(_ name: String, _ ago: Ago) -> String {
        switch ago {
        case .lastNight:
            String(localized: "\(name) stopped last night", comment: "Home suggestion title: a backup stopped because it would have removed too many files, between 6 PM yesterday and 6 AM today. The text is the backup's name.")
        case .today:
            String(localized: "\(name) stopped today", comment: "Home suggestion title: a backup stopped today because it would have removed too many files. The text is the backup's name.")
        case .yesterday:
            String(localized: "\(name) stopped yesterday", comment: "Home suggestion title: a backup stopped yesterday because it would have removed too many files. The text is the backup's name.")
        case .daysAgo(let days):
            String(localized: "\(name) stopped \(days) days ago", comment: "Home suggestion title: a backup stopped some days ago because it would have removed too many files. First: the backup's name. Second: the number of days.")
        }
    }

    static func hasntRunSentence(_ name: String, _ span: Span) -> String {
        switch span {
        case .days(let days):
            String(localized: "\(name) hasn't run in \(days) days", comment: "Home suggestion title: a scheduled backup has missed its runs. First: the backup's name. Second: the number of days since it last ran.")
        case .hours(let hours):
            String(localized: "\(name) hasn't run in \(hours) hours", comment: "Home suggestion title: a scheduled backup has missed its runs. First: the backup's name. Second: the number of hours since it last ran.")
        }
    }
}

/// The menu bar glyph: a template SF Symbol per overall state.
enum CompanionGlyph {
    /// The Nimbus symbol, the same one Finder shows beside its locations.
    static let symbolName = "nimbus"

    /// What the menu bar glyph adds to the Nimbus symbol for a state.
    enum Badge: Equatable {
        case none, uploading, downloading, attention

        /// The SF Symbol drawn in the glyph's corner.
        var systemSymbol: String? {
            switch self {
            case .none: nil
            case .uploading: "arrow.up"
            case .downloading: "arrow.down"
            case .attention: "exclamationmark"
            }
        }
    }

    static func badge(for overall: CloudSummary.Overall) -> Badge {
        switch overall {
        case .starting, .noClouds, .allReady: .none
        case .busy(let busy): busy.direction == .down ? .downloading : .uploading
        case .needsAttention, .engineDown: .attention
        }
    }

    static func accessibilityLabel(for overall: CloudSummary.Overall) -> String {
        String(localized: "Nimbus: \(CompanionHeadline.title(for: overall))",
               comment: "VoiceOver label of the menu bar icon: the app's name, then how things stand")
    }
}

/// The one-line answer to "is everything okay?", shared by the menu bar
/// label and the companion header.
enum CompanionHeadline {
    static func title(for overall: CloudSummary.Overall) -> String {
        switch overall {
        case .starting: String(localized: "Starting…", comment: "Status: the connection engine, a copy or a sync is starting.")
        case .engineDown: String(localized: "Nimbus's connection engine stopped")
        case .noClouds: String(localized: "No clouds yet")
        case .allReady: String(localized: "Everything is ready")
        case .busy(let busy): busy.sentence
        case .needsAttention(let row):
            switch row.health {
            case .needsSignIn: String(localized: "\(row.name) needs you to sign in", comment: "Menu bar status. The text is the name of a cloud.")
            case .failing: String(localized: "Nimbus can't connect to \(row.name)", comment: "Home and menu bar status. The text is the name of a cloud.")
            default: String(localized: "\(row.name) can't be reached", comment: "Home and menu bar status. The text is the name of a cloud.")
            }
        }
    }
}

/// Home's hero: the one big line and the sentence under it.
enum HomeHeadline {
    /// Free space when any cloud has a limit; otherwise usage, because
    /// pay-as-you-go storage has no "free"; otherwise how many clouds.
    static func title(for summary: CloudSummary) -> String {
        if let free = summary.freeBytes { return String(localized: "\(ByteText.format(free)) free") }
        if summary.usedBytes > 0 { return String(localized: "\(ByteText.format(summary.usedBytes)) used") }
        return cloudCount(summary.rows.count)
    }

    /// What's used and where, then the same status line the menu bar shows.
    static func sentence(for summary: CloudSummary) -> String {
        var parts: [String] = []
        if summary.freeBytes != nil {
            parts.append(String(localized: "\(ByteText.format(summary.usedBytes)) used across \(storageCloudCount(summary)) clouds.",
                                comment: "Home headline sentence. First: how much space is used, such as 2 TB. Second: how many clouds it is spread over."))
        } else if summary.usedBytes > 0 {
            parts.append(String(localized: "Across \(storageCloudCount(summary)) clouds.",
                                comment: "Home headline sentence. The number is how many clouds the storage is spread over."))
        }
        let status = CompanionHeadline.title(for: summary.overall)
        let ended = status.last.map { ".…!?".contains($0) } ?? false
        parts.append(ended ? status : status + ".")
        return parts.joined(separator: " ")
    }

    private static func storageCloudCount(_ summary: CloudSummary) -> Int {
        let counted = summary.rows.filter(\.countsTowardTotals).count
        return counted > 0 ? counted : summary.rows.count
    }

    private static func cloudCount(_ count: Int) -> String {
        String(localized: "\(count) clouds")
    }
}

extension CloudSummaryBuilder {
    /// The summary for the live app state. One entry point so Home, the
    /// companion and the menu bar label can never compute it differently.
    @MainActor
    static func live(
        remotes: [Remote], status: RemoteStatusService, transfers: TransferStore,
        providers: ProviderDirectory, settings: AppSettings, daemon: RcloneDaemon,
        backups: BackupStore, runner: BackupRunner, scheduler: BackupScheduler,
        finderFailures: [String: FinderAddFailures.Failure] = [:],
        finderTips: [CloudSummary.FinderTip] = []
    ) -> CloudSummary {
        build(
            remotes: remotes,
            statuses: status.statuses,
            quotas: status.quotas,
            activeTransfers: transfers.activeTransfers,
            isInFinder: { FinderIntegration.isShown(remote: $0, settings: settings) },
            providerName: { CloudNaming.providerName(forType: $0, directory: providers) },
            lastConnected: status.lastConnected,
            dismissedSuggestions: settings.dismissedSuggestions,
            daemon: daemon.status,
            now: Date(),
            backups: backups.jobs,
            busyBackups: runner.busyJobIDs,
            backupCatchUpPending: scheduler.isCatchUpPending,
            finderFailures: finderFailures,
            finderTips: finderTips,
            resolveType: { CloudNaming.resolvedType(of: $0, in: remotes) }
        )
    }
}
