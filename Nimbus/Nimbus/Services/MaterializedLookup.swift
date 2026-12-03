import Foundation

/// Which of a domain's downloaded items belong to one cloud, and whether a
/// file is among them (#243). Pure, so the one location's cases are tested
/// without File Provider.
///
/// A cloud's own domain holds only that cloud, so every item counts, exactly
/// as before. The one location holds every member, so only items under the
/// cloud's folder count: two clouds often hold a file with the same name.
enum MaterializedLookup {
    struct Entry: Equatable, Sendable {
        var identifier: String
        var filename: String
    }

    /// Whether `item`'s identifier belongs to `remote` in `domain`.
    static func belongs(_ identifier: String, to remote: String, domain: String) -> Bool {
        guard domain == OneLocation.domain else { return true }
        return OneLocation.member(of: identifier)?.remote == remote
    }

    /// Whether `path` in `remote` is downloaded, by file name, as the badge
    /// always matched: the materialized enumerator gives no full path.
    static func isMaterialized(remote: String, path: String, entries: [Entry],
                               mode: FinderLocation.Mode = FinderLocation.current) -> Bool {
        let domain = FinderLocation.resolve(remote: remote, path: path, mode: mode).domain
        let name = (path as NSString).lastPathComponent
        return entries.contains { $0.filename == name && belongs($0.identifier, to: remote, domain: domain) }
    }
}
