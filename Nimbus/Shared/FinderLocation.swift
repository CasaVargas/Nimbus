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

    /// The mode the app and extension run in: the saved mode and members
    /// (`FinderModeStore`). One location per cloud until the switch saves
    /// otherwise.
    static var current: Mode { FinderModeStore.shared.mode }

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

    /// The clouds shown in Finder, from the store keys of the domains there:
    /// the one location stands for its members.
    static func clouds(inDomains domains: Set<String>, mode: Mode = current) -> Set<String> {
        guard domains.contains(OneLocation.domain) else { return domains }
        var clouds = domains
        clouds.remove(OneLocation.domain)
        if case .combined(let members) = mode { clouds.formUnion(members) }
        return clouds
    }

    /// `remote`'s entries among `identifiers`, read from its domain's store
    /// (pins, failed uploads), spelled as its own location spells them:
    /// `"<remote>:<path>"`, the root container for its top. Code that works
    /// on a cloud's own identifiers then works in either mode.
    static func ownIdentifiers(of remote: String, in identifiers: Set<String>, mode: Mode = current) -> Set<String> {
        guard resolve(remote: remote, path: "", mode: mode).domain == OneLocation.domain else { return identifiers }
        var own: Set<String> = []
        for identifier in identifiers {
            guard let member = OneLocation.member(of: identifier), member.remote == remote else { continue }
            own.insert(member.path.isEmpty ? PinPolicy.rootKey : remote + ":" + member.path)
        }
        return own
    }

    /// `remote`'s entries in a store keyed by domain, as its own identifiers.
    static func ownEntries(of remote: String, mode: Mode = current, _ read: (String) -> Set<String>) -> Set<String> {
        ownIdentifiers(of: remote, in: read(resolve(remote: remote, path: "", mode: mode).domain), mode: mode)
    }

    /// A cloud removed from Nimbus: its pins, failed uploads, and recorded
    /// downloaded sizes. Its own domain's files go; in the one location, only
    /// its folder's entries.
    static func forget(remote: String, pinStore: PinStore?, uploadFailureStore: UploadFailureStore?,
                       downloadedSizeStore: DownloadedSizeStore?, mode: Mode = current) {
        let top = resolve(remote: remote, path: "", mode: mode)
        if top.domain == remote {
            pinStore?.removeAll(domain: remote)
            uploadFailureStore?.removeAll(domain: remote)
            downloadedSizeStore?.removeAll(domain: remote)
        } else {
            try? pinStore?.removed(top.identifier, domain: top.domain)
            try? uploadFailureStore?.removed(top.identifier, domain: top.domain)
            try? downloadedSizeStore?.removed(top.identifier, domain: top.domain)
        }
    }
}
