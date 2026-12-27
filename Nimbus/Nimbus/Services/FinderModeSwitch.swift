import Foundation
import os

private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "FinderModeSwitch")

/// What the switch needs from macOS, so it can be tested without File
/// Provider (`FileProviderBridge` is the real one). Domains are named by
/// store key: a remote's name, or `OneLocation.domain`. Nothing here reaches
/// rclone: the switch never writes `rclone.conf`.
@MainActor
protocol FinderModeHost: AnyObject {
    /// The domains macOS lists for this install.
    func registeredDomains() async throws -> Set<String>
    func addDomain(_ key: String) async throws
    /// Removes the domain, keeping edits that weren't uploaded; returns where
    /// macOS kept them, if it did.
    func removeDomainKeepingEdits(_ key: String) async throws -> URL?
    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting
}

/// Turning the one Finder location on or off (#244; spec, "Switching").
///
/// 1. Refuse while edits are waiting in a domain that would go.
/// 2. Copy Keep Downloaded pins, then add the new domains. A failed add
///    undoes what was added and keeps the old mode.
/// 3. Save the mode.
/// 4. Remove the old domains, keeping edits that arrived after step 1.
///
/// Every reconcile plans the domains from the saved mode and runs step 4
/// (`converge`), with the same check, so a crash anywhere ends in the saved
/// mode: before step 3 the extra domains are the new mode's and retire, after
/// it the old ones do.
enum FinderModeSwitch {
    enum Waiting: Equatable, Sendable {
        case none
        /// Pending items and failed uploads, by item identifier.
        case items(Set<String>)
        /// The pending set couldn't be read, or is too large to list.
        case unknown
    }

    enum Outcome: Equatable {
        /// Done. `keptAt`: where macOS kept edits that weren't uploaded.
        /// `held`: old domains with edits still waiting, removed later.
        case switched(keptAt: [URL], held: [String])
        /// Edits are waiting in these clouds.
        case refused(clouds: [String])
        /// Adding a new domain failed; the old mode is kept. The error is
        /// logged; Settings words it (`UserFacingError`) in phase 3.
        case addFailed(domain: String)
        /// macOS couldn't list its domains.
        case unavailable
    }

    struct Inputs {
        var remotes: [String]
        var disabled: Set<String>
        var assigned: Set<String>
        var now: Date
    }

    /// The clouds whose edits would be lost with `retiring`, sorted. In the
    /// one location, by member; an unreadable pending set there names every
    /// member, since any of them may have edits. So does a new file: it has
    /// the system's identifier, not a member's, until its upload finishes.
    static func cloudsWithWaitingEdits(retiring: [String], waiting: [String: Waiting], members: [String]) -> [String] {
        var clouds: Set<String> = []
        for domain in retiring {
            switch waiting[domain] ?? .none {
            case .none:
                continue
            case .unknown:
                if domain == OneLocation.domain { clouds.formUnion(members) } else { clouds.insert(domain) }
            case .items(let ids):
                guard !ids.isEmpty else { continue }
                if domain == OneLocation.domain {
                    let owners = ids.map { OneLocation.member(of: $0)?.remote }
                    clouds.formUnion(owners.compactMap { $0 })
                    if owners.contains(nil) { clouds.formUnion(members) }
                } else {
                    clouds.insert(domain)
                }
            }
        }
        return clouds.sorted()
    }

    /// Whether showing `name` while the saved mode is `combine` makes it a
    /// folder of the one location, by the same rules as the membership plan.
    static func joinsOneLocation(_ name: String, combine: Bool, members: [String],
                                 assigned: Set<String>) -> Bool {
        guard combine else { return false }
        let plan = OneLocationMembership.plan(
            remotes: Array(Set(members).union([name])), disabled: [], assigned: assigned,
            previousMembers: Set(members), pendingStale: [:], now: Date())
        return plan.members.contains(name)
    }

    /// Whether the one location has edits waiting in `name`'s folder. An
    /// unreadable pending set counts as yes.
    static func editsWaiting(in name: String, oneLocation waiting: Waiting) -> Bool {
        cloudsWithWaitingEdits(retiring: [OneLocation.domain], waiting: [OneLocation.domain: waiting],
                               members: [name]).contains(name)
    }

    /// Where macOS kept edits, if it kept any. `remove(_:mode:
    /// .preserveDirtyUserData)` returns a URL even when there was nothing to
    /// keep, and no folder is made there (seen in the signed-build check), so
    /// only a folder that exists and holds something is reported.
    static func keptEdits(at url: URL?, fileManager: FileManager = .default) -> URL? {
        guard let url,
              let contents = try? fileManager.contentsOfDirectory(atPath: url.path),
              !contents.isEmpty else { return nil }
        return url
    }

    /// The membership for `inputs`, saved, from the saved previous one.
    @MainActor
    static func membership(_ inputs: Inputs, store: FinderModeStore) -> OneLocationMembership {
        let result = OneLocationMembership.plan(
            remotes: inputs.remotes, disabled: inputs.disabled, assigned: inputs.assigned,
            previousMembers: Set(store.members), pendingStale: store.pendingStale, now: inputs.now)
        store.members = result.members
        store.pendingStale = result.nextPendingStale
        return result
    }

    /// The domains `combine` wants, and the adds and retirements to get there.
    static func plan(combine: Bool, inputs: Inputs, membership: OneLocationMembership,
                     registered: Set<String>) -> FinderModePlanner.Plan {
        let wanted = FinderModePlanner.plan(
            combine: combine, remotes: inputs.remotes, disabled: inputs.disabled, membership: membership,
            registered: registered, reconcilerAdds: []).wanted
        // A switch adds every wanted domain that's missing, not only the
        // reconciler's: a member's own domain comes back when turning off.
        let adds = wanted.subtracting(registered).subtracting([OneLocation.domain]).sorted()
        return FinderModePlanner.plan(
            combine: combine, remotes: inputs.remotes, disabled: inputs.disabled, membership: membership,
            registered: registered, reconcilerAdds: adds)
    }

    @MainActor
    static func run(to combine: Bool, inputs: Inputs, host: FinderModeHost,
                    store: FinderModeStore, pins: PinStore?,
                    downloadedSizes: DownloadedSizeStore?) async -> Outcome {
        guard let registered = try? await host.registeredDomains() else { return .unavailable }
        let membership = membership(inputs, store: store)
        let target = plan(combine: combine, inputs: inputs, membership: membership, registered: registered)

        // 1. Refuse while edits are waiting in what would go.
        var waiting: [String: Waiting] = [:]
        for domain in target.retiring { waiting[domain] = await host.waitingEdits(in: domain) }
        let blocked = cloudsWithWaitingEdits(retiring: target.retiring, waiting: waiting,
                                             members: membership.members)
        guard blocked.isEmpty else { return .refused(clouds: blocked) }

        // 2. Pins first, so the new domains start with them. Unions: a
        //    repeat after a crash or a failed add is harmless.
        if let pins {
            if combine {
                try? OneLocationPins.copyIntoOneLocation(members: membership.members, store: pins)
            } else {
                try? OneLocationPins.copyOutOfOneLocation(members: membership.members, store: pins)
            }
        }
        var added: [String] = []
        for domain in target.toAdd {
            do {
                try await host.addDomain(domain)
                added.append(domain)
            } catch {
                for undo in added.reversed() {
                    _ = try? await host.removeDomainKeepingEdits(undo)
                    downloadedSizes?.removeAll(domain: undo)
                }
                logger.warning("Switch: adding \(domain, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                return .addFailed(domain: domain)
            }
        }

        // 3. Save the mode.
        store.combine = combine

        // 4. Remove the old domains.
        let result = await converge(retiring: target.retiring, members: membership.members,
                                    host: host, pins: pins, downloadedSizes: downloadedSizes)
        return .switched(keptAt: result.keptAt, held: result.held)
    }

    /// Step 4, also run by every reconcile: removes each retiring domain
    /// that has no edits waiting, and its pins and recorded downloaded sizes
    /// once it's gone. One with edits waiting stays for a later pass.
    @MainActor
    static func converge(retiring: [String], members: [String], host: FinderModeHost,
                         pins: PinStore?, downloadedSizes: DownloadedSizeStore?) async -> (keptAt: [URL], held: [String]) {
        var keptAt: [URL] = []
        var held: [String] = []
        for domain in retiring {
            let waiting = await host.waitingEdits(in: domain)
            guard cloudsWithWaitingEdits(retiring: [domain], waiting: [domain: waiting], members: members).isEmpty else {
                held.append(domain)
                continue
            }
            do {
                if let url = try await host.removeDomainKeepingEdits(domain) { keptAt.append(url) }
                // Its pins were copied before the new domain was added.
                pins?.removeAll(domain: domain)
                downloadedSizes?.removeAll(domain: domain)
            } catch {
                held.append(domain)
            }
        }
        return (keptAt, held)
    }
}
