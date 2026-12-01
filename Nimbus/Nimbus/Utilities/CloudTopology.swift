import Foundation
import RcloneKit

/// Resolves where a remote's data actually lives when backends wrap or
/// combine other configured remotes (combine, union, alias, crypt, etc.).
enum CloudTopology {
    /// Backends that store their data in one other remote, named by `remote`.
    static let wrapperTypes: Set<String> = ["alias", "crypt", "chunker", "compress", "hasher", "cache"]
    /// Backends built from several upstreams, listed in `upstreams`.
    static let multiTypes: Set<String> = ["combine", "union"]

    /// The upstream targets of a combine (`dir=target` -> `target`, split on
    /// the first `=`) or union (`target`, possibly with a `:ro`/`:nc`/`:writeback`
    /// suffix, kept as is). Empty for other types or a missing/empty `upstreams`.
    static func upstreamTargets(of remote: Remote) -> [String] {
        guard multiTypes.contains(remote.type),
              let raw = remote.config["upstreams"], !raw.isEmpty else {
            return []
        }
        if remote.type == "combine" {
            return CombineUpstreams.parse(raw).map(\.target)
        }
        return CombineUpstreams.splitSpaceSepList(raw)
    }

    /// The configured remote a target shows as-is: like
    /// `CombineUpstreams.remoteName(ofTarget:)`, but nil when the target has
    /// inline options (`gdrive,shared_with_me:`), since those can expose files
    /// that searching `gdrive:` won't find.
    static func plainRemoteName(ofTarget target: String) -> String? {
        guard let name = CombineUpstreams.remoteName(ofTarget: target),
              let colon = target.firstIndex(of: ":"),
              !target[..<colon].contains(",") else {
            return nil
        }
        return name
    }

    /// True for a `combine`, and for any wrapper chain whose `remote` targets
    /// point to the root (empty path after `:`) of a `combine`. Cycle-safe.
    static func isCombineRoot(_ remote: Remote, in remotes: [Remote]) -> Bool {
        let byName = remoteMap(remotes)
        var visited: Set<String> = []
        var current = remote
        while visited.insert(current.name).inserted {
            if current.type == "combine" { return true }
            guard wrapperTypes.contains(current.type),
                  let target = current.config["remote"],
                  let nextName = CombineUpstreams.remoteName(ofTarget: target),
                  hasEmptyPath(target),
                  let next = byName[nextName] else {
                return false
            }
            current = next
        }
        return false
    }

    /// True when `remote` is a `combine` or `union`, or any wrapper chain
    /// (`alias`, `crypt`, `chunker`, `compress`, `hasher`, `cache`) whose
    /// `remote` target—at its root or a subfolder—leads to one. Cycle-safe.
    static func reachesMultiUpstream(_ remote: Remote, in remotes: [Remote]) -> Bool {
        let byName = remoteMap(remotes)
        var visited: Set<String> = []
        var current = remote
        while visited.insert(current.name).inserted {
            if multiTypes.contains(current.type) { return true }
            guard wrapperTypes.contains(current.type),
                  let target = current.config["remote"],
                  let nextName = CombineUpstreams.remoteName(ofTarget: target),
                  let next = byName[nextName] else {
                return false
            }
            current = next
        }
        return false
    }

    struct StorageRoots: Equatable {
        /// Configured clouds holding the data, in first-seen order, no duplicates.
        var clouds: [String]
        /// Some of the data is somewhere else (a local path, an on-the-fly
        /// backend, a remote that isn't configured, or a cycle).
        var hasOtherStorage: Bool
    }

    /// Where `remote`'s data lives: follows wrappers (`remote`) and
    /// multi-upstream remotes (`upstreams`) recursively, down to remotes of
    /// any other type (or wrappers over local paths / on-the-fly backends,
    /// which are themselves storage roots). Cycle-safe.
    static func storageRoots(of remote: Remote, in remotes: [Remote]) -> StorageRoots {
        let byName = remoteMap(remotes)
        var clouds: [String] = []
        var seenClouds: Set<String> = []
        var hasOtherStorage = false
        var visiting: Set<String> = []
        var finished: Set<String> = []

        func appendCloud(_ name: String) {
            if seenClouds.insert(name).inserted {
                clouds.append(name)
            }
        }

        func walk(_ current: Remote) {
            if visiting.contains(current.name) {
                hasOtherStorage = true
                return
            }
            if finished.contains(current.name) { return }
            visiting.insert(current.name)
            defer {
                visiting.remove(current.name)
                finished.insert(current.name)
            }

            if multiTypes.contains(current.type) {
                for target in upstreamTargets(of: current) {
                    guard let targetName = CombineUpstreams.remoteName(ofTarget: target),
                          let next = byName[targetName] else {
                        hasOtherStorage = true
                        continue
                    }
                    walk(next)
                }
            } else if wrapperTypes.contains(current.type) {
                guard let target = current.config["remote"], !target.isEmpty else {
                    hasOtherStorage = true
                    return
                }
                if let targetName = CombineUpstreams.remoteName(ofTarget: target) {
                    if let next = byName[targetName] {
                        walk(next)
                    } else {
                        hasOtherStorage = true
                    }
                } else {
                    // Local path or on-the-fly backend: this wrapper owns its own root.
                    appendCloud(current.name)
                }
            } else {
                appendCloud(current.name)
            }
        }

        walk(remote)
        return StorageRoots(clouds: clouds, hasOtherStorage: hasOtherStorage)
    }

    /// False when the remote's storage is already counted under other clouds:
    /// every combine/union, and any wrapper that reaches at least one other
    /// configured cloud (even if it also reaches other storage, since its `about`
    /// includes that cloud's usage). True for plain remotes and for wrappers that
    /// are themselves a storage root (e.g. an alias to a local folder) or reach
    /// no configured cloud at all (local folders, on-the-fly backends, or missing
    /// remotes).
    static func countsTowardTotals(_ remote: Remote, in remotes: [Remote]) -> Bool {
        if multiTypes.contains(remote.type) { return false }
        if wrapperTypes.contains(remote.type) {
            let roots = storageRoots(of: remote, in: remotes)
            return roots.clouds.contains(remote.name) || (roots.clouds.isEmpty && roots.hasOtherStorage)
        }
        return true
    }

    /// How many member clouds a combine or union sums: all of them, or
    /// "3 of 4" when some don't report their size, and whether other storage
    /// (local folders, on-the-fly backends, missing remotes, cycles) is left out.
    struct CloudsNote: Equatable {
        let reporting: Int
        let members: Int
        let hasOtherStorage: Bool

        /// "4 clouds", "3 of 4 clouds", "1 cloud", "0 of 1 cloud", with
        /// " + other storage" when `hasOtherStorage`. Four whole strings,
        /// so "other storage" is never tacked onto a phrase. Where two counts
        /// print, the unit agrees with `members`.
        var text: String {
            switch (reporting == members, hasOtherStorage) {
            case (true, false):
                String(localized: "\(members) clouds",
                       comment: "How many clouds a combined cloud is made of. The number is how many.")
            case (true, true):
                String(localized: "\(members) clouds + other storage",
                       comment: "How many clouds a combined cloud is made of, plus storage that is not a cloud, such as a folder on this Mac. The number is how many clouds.")
            case (false, false):
                String(localized: "\(reporting) of \(members) clouds",
                       comment: "How many of a combined cloud's clouds report their size. First: how many report. Second: how many clouds there are.")
            case (false, true):
                String(localized: "\(reporting) of \(members) clouds + other storage",
                       comment: "How many of a combined cloud's clouds report their size, plus storage that is not a cloud. First: how many report. Second: how many clouds there are.")
            }
        }

        /// "5 GB used across 3 of 4 clouds": the whole sentence for each note.
        func usedAcross(_ used: String) -> String {
            switch (reporting == members, hasOtherStorage) {
            case (true, false):
                String(localized: "\(used) used across \(members) clouds",
                       comment: "Hover text on a combined cloud. First: how much space is used, such as 5 GB. Second: how many clouds it adds up.")
            case (true, true):
                String(localized: "\(used) used across \(members) clouds + other storage",
                       comment: "Hover text on a combined cloud that also includes storage that is not a cloud. First: how much space is used. Second: how many clouds.")
            case (false, false):
                String(localized: "\(used) used across \(reporting) of \(members) clouds",
                       comment: "Hover text on a combined cloud where only some clouds report their size. First: how much space is used. Second: how many report. Third: how many clouds there are.")
            case (false, true):
                String(localized: "\(used) used across \(reporting) of \(members) clouds + other storage",
                       comment: "Hover text on a combined cloud where only some clouds report their size and which also includes storage that is not a cloud. First: how much space is used. Second: how many report. Third: how many clouds there are.")
            }
        }
    }

    struct CombinedQuota: Equatable {
        let quota: StorageQuota?
        let reporting: Int
        let members: Int
        let hasOtherStorage: Bool

        var note: CloudsNote { CloudsNote(reporting: reporting, members: members, hasOtherStorage: hasOtherStorage) }
        var cloudsText: String { note.text }
    }

    /// For combine/union only (nil otherwise, when `status.isFailure`, or with no
    /// cloud members): `used` = sum of members' `used` (nil if none report);
    /// `total` = sum of totals only when `!hasOtherStorage` and every member has
    /// a known `used` and a positive finite total (`< StorageTotals.pooledLimitBytes`).
    static func combinedQuota(
        of remote: Remote,
        in remotes: [Remote],
        quotas: [String: StorageQuota],
        status: RemoteStatus
    ) -> CombinedQuota? {
        guard multiTypes.contains(remote.type), !status.isFailure else { return nil }
        let roots = storageRoots(of: remote, in: remotes)
        guard !roots.clouds.isEmpty else { return nil }

        var usedSum: Int64 = 0
        var reporting = 0
        var totalSum: Int64 = 0
        var allHaveFiniteTotal = !roots.hasOtherStorage

        for name in roots.clouds {
            let memberQuota = quotas[name]
            if let used = memberQuota?.used {
                usedSum += used
                reporting += 1
            } else {
                allHaveFiniteTotal = false
            }
            if let total = memberQuota?.total, total > 0, total < StorageTotals.pooledLimitBytes {
                totalSum += total
            } else {
                allHaveFiniteTotal = false
            }
        }

        let quota: StorageQuota? = reporting > 0
            ? StorageQuota(used: usedSum, total: allHaveFiniteTotal ? totalSum : nil)
            : nil
        return CombinedQuota(quota: quota, reporting: reporting, members: roots.clouds.count, hasOtherStorage: roots.hasOtherStorage)
    }

    /// What a row shows for this remote: its combined quota for a
    /// combine/union (nil while failing), its own probed quota otherwise.
    static func displayQuota(
        of remote: Remote,
        in remotes: [Remote],
        quotas: [String: StorageQuota],
        status: RemoteStatus
    ) -> StorageQuota? {
        if multiTypes.contains(remote.type) {
            return combinedQuota(of: remote, in: remotes, quotas: quotas, status: status)?.quota
        }
        return quotas[remote.name]
    }

    private static func remoteMap(_ remotes: [Remote]) -> [String: Remote] {
        Dictionary(remotes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func hasEmptyPath(_ target: String) -> Bool {
        guard let colon = target.firstIndex(of: ":") else { return false }
        return target[target.index(after: colon)...].allSatisfy { $0 == "/" }
    }
}
