import Foundation

/// The half of a reconcile that isn't macOS: what `FileProviderBridge` does
/// with the domains macOS lists and, after its adds and removals, with the
/// clouds that are gone. Kept apart so the order is tested.
@MainActor
struct DriveReconcile {
    var defaults: UserDefaults = .standard
    var mounted: DriveAssignments.MountLookup = DriveAssignments.systemMounted

    /// One domain of this install, preferred ones first (`FinderDomains.own`).
    struct Listed {
        var domain: DomainRemote
        var volumeUUID: String?
    }

    struct Pass {
        var plan: FileProviderDomainPlan
        /// The drives on record when the plan was made.
        var assignments: [String: DriveAssignments.Drive]
    }

    /// Records where listed clouds are, drops the failures of those that are
    /// in Finder again, and plans.
    func begin(
        remotes: [String], listed: [Listed], disabled: Set<String>, known: Set<String>?,
        pendingStale: [String: Date], addNewRemotesToFinder: Bool,
        failures: inout FinderAddFailures, now: Date
    ) -> Pass {
        let shown = Set(remotes).subtracting(disabled)
        record(listed, shown: shown)
        // A waiting cloud comes back with its drive, without an add.
        failures.clear(inFinder: FinderDomains.active(listed.map(\.domain)).intersection(shown))
        let assignments = DriveAssignments.all(defaults: defaults)
        let plan = FileProviderDomainReconciler.plan(
            remotes: remotes,
            registered: Set(listed.map(\.domain.remoteName)),
            disabled: disabled,
            known: known,
            pendingStale: pendingStale,
            addNewRemotesToFinder: addNewRemotesToFinder,
            assigned: Set(assignments.keys),
            now: now
        )
        return Pass(plan: plan, assignments: assignments)
    }

    /// Records the drive of each shown cloud that has a domain on one, so it
    /// is known when the drive is away. Covers domains made before Nimbus
    /// kept assignments, and a drive that was renamed. Not a deleted cloud's:
    /// it would wait for its drive again if added anew under the same name.
    /// Nor a hidden one's, which the user may have let go of.
    private func record(_ listed: [Listed], shown: Set<String>) {
        var seen: Set<String> = []
        for item in listed where seen.insert(item.domain.remoteName).inserted {
            guard item.domain.isExternal, shown.contains(item.domain.remoteName), let uuid = item.volumeUUID,
                  let drive = mounted(.init(path: "", volumeUUID: uuid)) else { continue }
            let name = item.domain.remoteName
            // A domain of it on another drive doesn't end the wait for its
            // own, with edits there perhaps.
            if let current = DriveAssignments.drive(for: name, defaults: defaults),
               !current.isSame(as: drive), mounted(current) == nil { continue }
            DriveAssignments.assign(name, to: drive, defaults: defaults)
        }
    }

    /// A confirmed deletion ends the wait for a drive. Returns the clouds
    /// forgotten.
    func forget(after pass: Pass, failedRemovals: Set<String>, failures: inout FinderAddFailures) -> Set<String> {
        var forgotten: Set<String> = []
        for id in FileProviderDomainReconciler.forgotten(plan: pass.plan, failedRemovals: failedRemovals) {
            // Added again meanwhile, on a drive: that add stands.
            guard DriveAssignments.drive(for: id, defaults: defaults) == pass.assignments[id] else { continue }
            DriveAssignments.forget(id, defaults: defaults)
            failures.clear(id)
            forgotten.insert(id)
        }
        return forgotten
    }
}
