import Foundation

/// A `nimbus://<action>/<remote>:<path>` link to one item; an empty path is
/// the root of a cloud. Any web page can open one, so a link never changes or
/// saves anything by itself, and parsing is strict and refuses anything else.
struct NimbusLink: Equatable, Sendable {
    /// What opening the link does; the raw value is the URL's host.
    enum Action: String {
        /// Shows the item in the browser.
        case show
        /// Asks where to save an online document, and as what (Finder's Export As…).
        case export
    }

    /// `.urlPathAllowed` already contains `:`, but `addingPercentEncoding`
    /// special-cases that exact set and encodes a `:` in the first path
    /// segment, so the result can't be read as a scheme. A set that names `:`
    /// explicitly keeps `remote:` readable. Don't drop the union as a no-op.
    private static let allowed = CharacterSet.urlPathAllowed.union(CharacterSet(charactersIn: ":"))

    let remote: String
    /// Without a leading or trailing `/`; empty for the root.
    let path: String
    let action: Action

    init(remote: String, path: String, action: Action = .show) {
        self.remote = remote
        self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.action = action
    }

    /// The item a link names. Anything but exactly
    /// `nimbus://<action>/<remote>:<path>` is refused: another scheme or host, a
    /// query, fragment, user, password or port, a remote that is empty or is
    /// an rclone connection string, or a `..` path segment.
    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == ShareInbox.urlScheme,
              let action = parts.host.flatMap({ Action(rawValue: $0.lowercased()) }),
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
        self.init(remote: remote, path: path, action: action)
    }

    /// The path as rclone takes it: `remote:path`.
    var rclonePath: String { "\(remote):\(path)" }

    /// The link as a URL, percent-encoded.
    var url: URL {
        // Can't fail: `encoded` holds only allowed URL characters, and the
        // scheme and host are constants.
        let encoded = rclonePath.addingPercentEncoding(withAllowedCharacters: Self.allowed)!
        return URL(string: "\(ShareInbox.urlScheme)://\(action.rawValue)/\(encoded)")!
    }
}
