import Foundation

/// Which clouds are folders in the one Finder location and which keep a
/// location of their own (#241). Pure; nothing calls it until the switch
/// (#244) does.
struct OneLocationMembership: Equatable {
    /// The clouds that are folders, sorted. Includes `leaving`.
    var members: [String]
    /// Members missing from the latest `listremotes` that haven't been missing
    /// for `staleConfirmationInterval` yet. Their folders stay, and error.
    var leaving: Set<String>
    /// Shown in Finder, but in a location of their own: kept on a drive, a
    /// name starting with `.` (Finder would hide the folder), or a name that
    /// differs from a member's only in capitals. Sorted.
    var separate: [String]
    /// When each leaving member was first seen missing.
    var nextPendingStale: [String: Date]

    /// - Parameters:
    ///   - remotes: rclone's configured remotes, from `listremotes`.
    ///   - disabled: clouds with Show in Finder off.
    ///   - assigned: clouds kept on a drive (`DriveAssignments`).
    ///   - previousMembers: the members after the last plan.
    ///   - pendingStale: `nextPendingStale` from the last plan.
    static func plan(
        remotes: [String],
        disabled: Set<String>,
        assigned: Set<String>,
        previousMembers: Set<String>,
        pendingStale: [String: Date],
        now: Date,
        staleInterval: TimeInterval = FileProviderDomainReconciler.staleConfirmationInterval
    ) -> OneLocationMembership {
        let present = Set(remotes)

        // A list can be briefly partial while rclone rewrites rclone.conf, and
        // dropping a member removes its folder and what's downloaded in it, so
        // a missing member waits, as separate locations do. Turning Show in
        // Finder off, or moving the cloud to a drive, takes effect at once.
        var leaving: Set<String> = []
        var nextPendingStale: [String: Date] = [:]
        for name in previousMembers.subtracting(present)
        where !disabled.contains(name) && !assigned.contains(name) {
            let since = pendingStale[name] ?? now
            if now.timeIntervalSince(since) < staleInterval {
                leaving.insert(name)
                nextPendingStale[name] = since
            }
        }

        var separate: Set<String> = []
        var candidates: [String] = []
        for name in present where !disabled.contains(name) {
            if assigned.contains(name) || name.hasPrefix(".") {
                separate.insert(name)
            } else {
                candidates.append(name)
            }
        }
        candidates.append(contentsOf: leaving)

        // Names that differ only in capitals would be one folder. The one
        // that's already a member keeps it, so adding a cloud never pushes
        // another out; otherwise the first in sorted order.
        let groups = Dictionary(grouping: candidates) { $0.folding(options: .caseInsensitive, locale: nil) }
        var members: [String] = []
        for group in groups.values {
            let sorted = group.sorted()
            let winner = sorted.first(where: previousMembers.contains) ?? sorted[0]
            members.append(winner)
            for name in sorted where name != winner {
                if leaving.contains(name) {
                    // Its folder name is taken now; it was leaving anyway.
                    leaving.remove(name)
                    nextPendingStale[name] = nil
                } else {
                    separate.insert(name)
                }
            }
        }

        return OneLocationMembership(
            members: members.sorted(),
            leaving: leaving,
            separate: separate.sorted(),
            nextPendingStale: nextPendingStale
        )
    }
}
