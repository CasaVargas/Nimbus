import Foundation

/// A `nimbus://show/<remote>:<path>` link: it shows one item in the browser.
/// `nimbus://show/<remote>:` is the root of a cloud. A link only ever
/// navigates and selects, so parsing is strict and refuses anything else.
struct NimbusLink: Equatable, Sendable {
    static let showHost = "show"

    /// `.urlPathAllowed` already contains `:`, but `addingPercentEncoding`
    /// special-cases that exact set and encodes a `:` in the first path
    /// segment, so the result can't be read as a scheme. A set that names `:`
    /// explicitly keeps `remote:` readable. Don't drop the union as a no-op.
    private static let allowed = CharacterSet.urlPathAllowed.union(CharacterSet(charactersIn: ":"))

    /// The most `operations/stat` calls one link may cause: any web page can
    /// open a link, so a path with many segments must not walk the cloud.
    static let maxLookups = 32

    let remote: String
    /// Without a leading or trailing `/`; empty for the root.
    let path: String

    init(remote: String, path: String) {
        self.remote = remote
        self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// The item a link names. Anything but exactly
    /// `nimbus://show/<remote>:<path>` is refused: another scheme or host, a
    /// query, fragment, user, password or port, a remote that is empty or is
    /// an rclone connection string, or a `..` path segment.
    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == ShareInbox.urlScheme,
              parts.host?.lowercased() == Self.showHost,
              parts.query == nil, parts.fragment == nil,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.percentEncodedPath.hasPrefix("/"),
              let decoded = String(parts.percentEncodedPath.dropFirst()).removingPercentEncoding,
              let colon = decoded.firstIndex(of: ":") else { return nil }
        let remote = String(decoded[..<colon])
        let path = String(decoded[decoded.index(after: colon)...])
        guard !remote.isEmpty, !remote.contains(where: { ",=/".contains($0) }),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
        else { return nil }
        self.init(remote: remote, path: path)
    }

    /// The path as rclone takes it: `remote:path`.
    var rclonePath: String { "\(remote):\(path)" }

    /// The link as a URL, percent-encoded.
    var url: URL {
        // Can't fail: `encoded` holds only allowed URL characters, and the
        // scheme and host are constants.
        let encoded = rclonePath.addingPercentEncoding(withAllowedCharacters: Self.allowed)!
        return URL(string: "\(ShareInbox.urlScheme)://\(Self.showHost)/\(encoded)")!
    }
}

extension NimbusLink {
    /// Where the browser should go for this link, or nil when the remote isn't
    /// configured. Walks from the path toward the root until `isDirectory`
    /// finds something (true for a folder, false for a file, nil when there is
    /// none): a folder opens and a file is selected in its folder, so a
    /// missing item shows the nearest folder above it, or the cloud's root
    /// when none of the path exists. Without the daemon (the lookup throws)
    /// it guesses that the link's own parent folder holds the item.
    func resolve(
        knownRemotes: Set<String>,
        isDirectory: @Sendable (String) async throws -> Bool?
    ) async -> AppRouter.Route? {
        guard knownRemotes.contains(remote) else { return nil }
        var current = path
        for _ in 0..<Self.maxLookups {
            guard !current.isEmpty else { break }
            do {
                if let isFolder = try await isDirectory(current) {
                    return isFolder ? .browse(cloud: remote, path: current) : selecting(current)
                }
            } catch {
                return selecting(path)
            }
            current = Self.parent(of: current)
        }
        return .browse(cloud: remote, path: "")
    }

    /// The browser at `item`'s folder, with `item` selected.
    private func selecting(_ item: String) -> AppRouter.Route {
        .browse(cloud: remote, path: Self.parent(of: item), select: Self.name(of: item))
    }

    private static func parent(of path: String) -> String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }

    private static func name(of path: String) -> String {
        path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
    }
}
