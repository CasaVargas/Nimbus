import Foundation

/// The one Finder location that holds a folder per cloud (#205). Compiled
/// into both the app and the File Provider extension.
///
/// Its domain is `#clouds`: `#` isn't allowed in an rclone remote name, so it
/// can't clash with a cloud's own location. The top of the location is the
/// root container; inside it, an item is `#clouds:<remote>/<path>`, and a
/// member's folder is `#clouds:<remote>`. A member joining or leaving never
/// changes another member's identifiers.
enum OneLocation {
    static let domain = "#clouds"

    private static let prefix = domain + ":"

    /// The identifier of `path` inside `remote`'s folder; `path` empty for the
    /// folder itself.
    static func identifier(remote: String, path: String = "") -> String {
        path.isEmpty ? prefix + remote : prefix + remote + "/" + path
    }

    /// The member and the path inside it for an identifier of the one
    /// location, or nil for the root container and anything else.
    static func member(of identifier: String) -> (remote: String, path: String)? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let rest = identifier.dropFirst(prefix.count)
        guard !rest.isEmpty else { return nil }
        guard let slash = rest.firstIndex(of: "/") else { return (String(rest), "") }
        let remote = String(rest[..<slash])
        guard !remote.isEmpty else { return nil }
        return (remote, String(rest[rest.index(after: slash)...]))
    }
}

/// Keep Downloaded pins moved between a cloud's own location and the one
/// location (#241). Moved per cloud, whenever it joins or leaves, so the pins
/// of clouds that aren't members stay where they are.
///
/// | Own location (`gdrive`) | One location (`#clouds`)  |
/// |-------------------------|---------------------------|
/// | root container          | `#clouds:gdrive`          |
/// | `gdrive:<path>`         | `#clouds:gdrive/<path>`   |
/// | –                       | root container → leaving: each member's root |
///
/// Copies are unions, so copying twice, or after a crash, is harmless. The
/// old file is removed by the switch once the old domain is gone, not here.
enum OneLocationPins {
    /// `remote`'s own pins as pins in the one location. Anything that isn't
    /// one of `remote`'s identifiers is left behind.
    static func joining(_ pins: Set<String>, remote: String) -> Set<String> {
        let ownPrefix = remote + ":"
        var result: Set<String> = []
        for pin in pins {
            if pin == PinPolicy.rootKey {
                result.insert(OneLocation.identifier(remote: remote))
            } else if pin.hasPrefix(ownPrefix) {
                result.insert(OneLocation.identifier(remote: remote, path: String(pin.dropFirst(ownPrefix.count))))
            }
        }
        return result
    }

    /// The one location's pins that belong to `remote`, as its own pins. A
    /// pinned top level pins every member's root.
    static func leaving(_ pins: Set<String>, remote: String) -> Set<String> {
        var result: Set<String> = []
        for pin in pins {
            if pin == PinPolicy.rootKey {
                result.insert(PinPolicy.rootKey)
            } else if let member = OneLocation.member(of: pin), member.remote == remote {
                result.insert(member.path.isEmpty ? PinPolicy.rootKey : remote + ":" + member.path)
            }
        }
        return result
    }

    /// Adds each member's own pins to the one location's.
    static func copyIntoOneLocation(members: [String], store: PinStore) throws {
        var pins: Set<String> = []
        for remote in members {
            pins.formUnion(joining(store.pins(domain: remote), remote: remote))
        }
        guard !pins.isEmpty else { return }
        try store.setPinned(true, identifiers: pins.sorted(), domain: OneLocation.domain)
    }

    /// Adds the one location's pins to each member's own.
    static func copyOutOfOneLocation(members: [String], store: PinStore) throws {
        let shared = store.pins(domain: OneLocation.domain)
        for remote in members {
            let pins = leaving(shared, remote: remote)
            guard !pins.isEmpty else { continue }
            try store.setPinned(true, identifiers: pins.sorted(), domain: remote)
        }
    }
}
