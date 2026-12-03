import Foundation

/// Where a cloud's file shows in Finder (#243): which File Provider domain,
/// and the item inside it. The app and extension ask this instead of assuming
/// one domain per cloud, so the one Finder location (#205) changes nothing
/// else. Compiled into both.
///
/// `domain` is the domain's store key: the remote's name for a cloud's own
/// location, `OneLocation.domain` for the one location. A domain on an
/// external drive has a system-made identifier; `FinderDomains` maps the key
/// to it, as before.
enum FinderLocation {
    enum Mode: Equatable, Sendable {
        /// One location per cloud.
        case separate
        /// The one location, with a folder per member. Clouds that aren't
        /// members keep their own.
        case combined(members: Set<String>)
    }

    /// The mode the app runs in. The one place #244's setting is read.
    static var current: Mode { .separate }

    struct Item: Equatable, Sendable {
        /// The domain's store key (pins, snapshots, failed uploads).
        var domain: String
        /// Path from the domain's top folder, "" for the top folder itself.
        var path: String
        /// The File Provider item identifier's raw value.
        var identifier: String
    }

    /// `path` inside `remote` ("" for its top folder, a leading `/` ignored).
    static func resolve(remote: String, path: String, mode: Mode = current) -> Item {
        let path = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if case .combined(let members) = mode, members.contains(remote) {
            return Item(domain: OneLocation.domain,
                        path: path.isEmpty ? remote : remote + "/" + path,
                        identifier: OneLocation.identifier(remote: remote, path: path))
        }
        return Item(domain: remote, path: path,
                    identifier: path.isEmpty ? PinPolicy.rootKey : remote + ":" + path)
    }

    /// The cloud and path an item of `domain` is. nil for the one location's
    /// top folder (no cloud) and for identifiers that aren't Nimbus items.
    static func source(identifier: String, domain: String) -> (remote: String, path: String)? {
        guard !domain.isEmpty else { return nil }
        if domain == OneLocation.domain {
            return OneLocation.member(of: identifier)
        }
        if identifier == PinPolicy.rootKey { return (domain, "") }
        let prefix = domain + ":"
        guard identifier.hasPrefix(prefix) else { return nil }
        return (domain, String(identifier.dropFirst(prefix.count)))
    }
}
