import Foundation

/// A cloud's rule for freeing downloaded files on its own (#207, spec:
/// 2026-11-30-auto-free-downloads-design.md). Both parts off by default.
struct AutoFreeRule: Codable, Equatable, Sendable {
    /// Free files not used for more than this many days. nil: age rule off.
    var unopenedDays: Int?
    /// Free the least recently used files while the cloud's downloads are
    /// over this many bytes. nil: size rule off.
    var limitBytes: Int64?

    var isOff: Bool { unopenedDays == nil && limitBytes == nil }
}

/// Which downloaded files a rule frees. Pure: no disk, no File Provider.
enum AutoFree {
    /// The identifiers to free, oldest last use first. Never a folder, a
    /// kept file or a file under a kept folder, or a file whose last use is
    /// unknown. A file is chosen when either rule selects it.
    static func plan(
        _ entries: [MaterializedEntry], pinned: Set<String>, rule: AutoFreeRule, now: Date
    ) -> [String] {
        guard !rule.isOff else { return [] }
        let freeable = Set(DownloadedStorage.evictionPlan(entries, pinned: pinned))
        let candidates = entries
            .filter { freeable.contains($0.identifier) && $0.lastUsed != nil }
            .sorted { ($0.lastUsed!, $0.identifier) < ($1.lastUsed!, $1.identifier) }

        var chosen = Set<String>()
        if let days = rule.unopenedDays {
            let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
            for entry in candidates where entry.lastUsed! < cutoff { chosen.insert(entry.identifier) }
        }
        if let limit = rule.limitBytes {
            // The limit counts every download of the cloud, kept files
            // included: the number Settings › Storage shows.
            var remaining = DownloadedStorage.totalBytes(entries)
                - candidates.filter { chosen.contains($0.identifier) }.reduce(0) { $0 + max(0, $1.size) }
            for entry in candidates where remaining > limit && !chosen.contains(entry.identifier) {
                chosen.insert(entry.identifier)
                remaining -= max(0, entry.size)
            }
        }
        return candidates.map(\.identifier).filter(chosen.contains)
    }
}
