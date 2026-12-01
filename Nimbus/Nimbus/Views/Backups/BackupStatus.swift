import Foundation

/// The status sentence and tint for one backup row. Pure, so every row of
/// the spec's status table is unit-tested. First match wins.
struct BackupStatus: Equatable {
    enum Tint: Equatable { case info, secondary, warning, error, ok }

    let sentence: String
    let tint: Tint
    /// Non-nil while the backup runs.
    let progress: Double?

    static func make(job: BackupJob, isRunning: Bool, isQueued: Bool, transfer: Transfer?, now: Date) -> BackupStatus {
        if isRunning {
            let progress = transfer?.progress ?? 0
            var sentence = String(localized: "Backing up… \(Int((progress * 100).rounded(.down)))%")
            if let eta = transfer?.eta, let left = timeLeftClause(eta) {
                sentence = CloudSummaryBuilder.joined(sentence, left)
            }
            return BackupStatus(sentence: sentence, tint: .info, progress: progress)
        }
        if isQueued {
            return BackupStatus(sentence: String(localized: "Waiting for another backup to finish", comment: "Status of a backup that waits its turn."), tint: .secondary, progress: nil)
        }
        if !job.isApproved {
            return BackupStatus(sentence: String(localized: "Preview needed before it can run", comment: "Status of a backup. It is the backup; the person has to look at its preview first."), tint: .warning, progress: nil)
        }
        if job.isPaused {
            return BackupStatus(sentence: String(localized: "Paused", comment: "Status of a backup that is paused."), tint: .secondary, progress: nil)
        }
        guard let lastRun = job.lastRun else {
            return BackupStatus(sentence: String(localized: "Not run yet", comment: "Status of a backup that has never run."), tint: .secondary, progress: nil)
        }
        let when = relative(lastRun.finishedAt, now: now)
        switch lastRun.outcome {
        case .failed(let message):
            return BackupStatus(sentence: String(localized: "Failed \(when): \(message)", comment: "Status of a backup that failed. First: when, such as 2 hours ago. Second: the reason."), tint: .error, progress: nil)
        case .limitHit:
            let limit = job.removalLimit ?? 0
            return BackupStatus(
                sentence: String(localized: "Stopped \(when): would remove more than \(limit) files",
                                 comment: "Status of a backup stopped at its removal limit. First: when it stopped, such as 2 hours ago. Second: the removal limit, as a count of files."),
                tint: .warning, progress: nil
            )
        case .cancelled:
            return BackupStatus(sentence: String(localized: "Stopped \(when)", comment: "Status of a backup the person stopped. The text is when, such as 2 hours ago."), tint: .secondary, progress: nil)
        case .completed:
            let sentence = lastRun.copied == 0
                ? String(localized: "Backed up \(when), no changes",
                         comment: "Status of a backup that finished and had nothing to copy. The placeholder is when it finished, such as 2 hours ago.")
                : String(localized: "Backed up \(when), \(lastRun.copied) files",
                         comment: "Status of a backup that finished. First: when it finished, such as 2 hours ago. Second: how many files it backed up.")
            return BackupStatus(sentence: sentence, tint: .ok, progress: nil)
        }
    }

    /// "Every day at 2:00 AM · next tomorrow at 2:00 AM", or "Manual".
    static func scheduleLine(job: BackupJob, now: Date, calendar: Calendar = .current) -> String {
        let time = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone)
        func at(_ hour: Int, _ minute: Int) -> String {
            let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
            return date.formatted(time)
        }
        let base: String
        switch job.schedule {
        case .manual:
            return String(localized: "Manual", comment: "A backup's schedule: it has none and runs only when the person starts it.")
        case .hourly:
            base = String(localized: "Every hour")
        case .daily(let hour, let minute):
            base = String(localized: "Every day at \(at(hour, minute))", comment: "A backup's schedule. The text is a time, such as 2:00 PM.")
        case .weekly(let weekday, let hour, let minute):
            let symbols = calendar.weekdaySymbols
            let day = symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : ""
            base = String(localized: "Every \(day) at \(at(hour, minute))", comment: "A backup's schedule. First: a weekday, such as Monday. Second: a time, such as 2:00 PM.")
        }
        // The planner is the one source of truth for when the job runs. No
        // "next" when it won't run on its schedule (unapproved, paused, stopped
        // at its removal limit) or is overdue and waiting for catch-up.
        guard let next = BackupSchedulePlanner(calendar: calendar).eligibleNextRun(for: job),
              next > now else { return base }
        return base + " · " + String(localized: "next \(nextText(next, now: now, calendar: calendar))", comment: "The end of a backup's schedule line, after a dot: when it runs next. The text is such as today at 2:00 PM, tomorrow at 2:00 PM, or Dec 3, 2026 at 2:00 PM.")
    }

    static func accessibilityLabel(job: BackupJob, status: BackupStatus, scheduleLine: String) -> String {
        CloudSummaryBuilder.joined(CloudSummaryBuilder.joined(job.name, status.sentence), scheduleLine)
    }

    /// "2 hours ago", "yesterday". Never the future: `now` comes from a
    /// clock that ticks once a minute, so a run that just ended is ahead of
    /// it and would read "in 36 seconds".
    static func relative(_ date: Date, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(for: min(date, now), relativeTo: now)
    }

    /// How long the run has left, as a clause of its own: "3 min left",
    /// "1 hr, 5 min left". Whole numbers, rounded down.
    private static func timeLeftClause(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        if seconds < 60 {
            return String(localized: "less than a minute left", comment: "Time left on a transfer")
        }
        if seconds < 3600 {
            let minutes = Int(seconds / 60)
            return String(localized: "\(minutes) min left",
                          comment: "Time left on a transfer, in minutes. The number is the minutes; min is short for minutes.")
        }
        let hours = Int(seconds / 3600)
        let minutes = Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)
        if minutes == 0 {
            return String(localized: "\(hours) hr left",
                          comment: "Time left on a backup, in whole hours. The number is the hours; hr is short for hours.")
        }
        return String(localized: "\(hours) hr, \(minutes) min left",
                      comment: "Time left on a backup. First: the hours. Second: the minutes; hr and min are short for hours and minutes.")
    }

    private static func nextText(_ date: Date, now: Date, calendar: Calendar) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone))
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "today at \(time)", comment: "When a backup runs next, put after the word next. The text is a time, such as 2:00 PM.") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) {
            return String(localized: "tomorrow at \(time)", comment: "When a backup runs next, put after the word next. The text is a time, such as 2:00 PM.")
        }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: calendar.timeZone)
        style.calendar = calendar
        return String(localized: "\(date.formatted(style)) at \(time)", comment: "When a backup runs next, put after the word next. First: a date, such as Dec 3, 2026. Second: a time, such as 2:00 PM.")
    }
}

/// The Backups screen's headline: how many backups are current, and what
/// isn't. "Up to date" means the last run finished without a problem.
struct BackupsHeadline: Equatable {
    enum Tone: Equatable { case ok, warning, neutral }

    let title: String
    let sentence: String?
    let tone: Tone

    init(statuses: [BackupStatus]) {
        let total = statuses.count
        let upToDate = statuses.filter { $0.tint == .ok }.count
        let running = statuses.filter { $0.progress != nil }.count
        let attention = statuses.filter { $0.tint == .warning || $0.tint == .error }.count

        if upToDate == total {
            title = total == 1
                ? String(localized: "Your backup is up to date")
                : String(localized: "All \(total) backups are up to date",
                         comment: "Headline of the Backups screen when every backup is current. The number is how many backups there are.")
        } else {
            title = String(localized: "\(upToDate) of \(total) backups are up to date",
                           comment: "Headline of the Backups screen. First: how many backups are current. Second: how many backups there are in all.")
        }

        var parts: [String] = []
        if running > 0 {
            parts.append(String(localized: "\(running) are running now.",
                                comment: "Part of the Backups screen's headline. The number is how many backups are running right now."))
        }
        if attention > 0 {
            parts.append(String(localized: "\(attention) need a look.",
                                comment: "Part of the Backups screen's headline. The number is how many backups need the user's attention."))
        }
        sentence = parts.count == 2
            ? String(localized: "\(parts[0]) \(parts[1])",
                     comment: "Two sentences, one after the other.")
            : parts.first

        if attention > 0 {
            tone = .warning
        } else {
            tone = upToDate == total ? .ok : .neutral
        }
    }
}
