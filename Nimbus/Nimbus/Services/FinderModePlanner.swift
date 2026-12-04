import Foundation

/// Which Finder domains are wanted in each mode (#244). Pure; the bridge
/// applies it on top of `FileProviderDomainReconciler`, which keeps deciding
/// about clouds appearing, being hidden and going missing.
///
/// Off: exactly the reconciler's per-cloud domains. On: the one location
/// (`OneLocation.domain`), plus a domain of its own for each cloud that stays
/// separate (on a drive, a `.` name, a name clashing in capitals), and none
/// for a member.
enum FinderModePlanner {
    struct Plan: Equatable {
        /// The domains that should exist, by store key.
        var wanted: Set<String>
        /// Domains to add now: the reconciler's adds that are wanted, then the
        /// one location if it's wanted and missing.
        var toAdd: [String]
        /// Registered domains the mode no longer wants: a member's own domain
        /// when on, the one location when off. Removed by the switch, which
        /// checks for waiting edits first, never by the reconciler.
        var retiring: [String]
    }

    /// - Parameters:
    ///   - combine: the saved mode.
    ///   - remotes: rclone's configured remotes.
    ///   - disabled: clouds with Show in Finder off.
    ///   - membership: `OneLocationMembership.plan` for the same remotes.
    ///   - registered: the domains macOS lists, by store key.
    ///   - reconcilerAdds: `FileProviderDomainPlan.toAdd`.
    static func plan(
        combine: Bool,
        remotes: [String],
        disabled: Set<String>,
        membership: OneLocationMembership,
        registered: Set<String>,
        reconcilerAdds: [String]
    ) -> Plan {
        let shown = Set(remotes).subtracting(disabled)
        let members = Set(membership.members)
        let wanted: Set<String> = combine
            ? shown.subtracting(members).union([OneLocation.domain])
            : shown

        var toAdd = reconcilerAdds.filter(wanted.contains)
        if combine, !registered.contains(OneLocation.domain) {
            toAdd.append(OneLocation.domain)
        }

        let retiring: [String] = combine
            ? registered.intersection(members).sorted()
            : (registered.contains(OneLocation.domain) ? [OneLocation.domain] : [])

        return Plan(wanted: wanted, toAdd: toAdd, retiring: retiring)
    }

    /// The one location's name in Finder, before any number.
    static let locationName = "All Clouds"

    /// The one location's display name: "All Clouds", not localized so its
    /// folder's path never changes; "All Clouds 2" (and so on) when a domain
    /// already shows as that, ignoring capitals and spaces. Two domains can't
    /// share a folder, and both exist during a switch.
    static func displayName(taken: [String]) -> String {
        func key(_ name: String) -> String {
            name.filter { !$0.isWhitespace }.folding(options: .caseInsensitive, locale: nil)
        }
        let used = Set(taken.map(key))
        let base = locationName
        if !used.contains(key(base)) { return base }
        var n = 2
        while used.contains(key("\(base) \(n)")) { n += 1 }
        return "\(base) \(n)"
    }
}
