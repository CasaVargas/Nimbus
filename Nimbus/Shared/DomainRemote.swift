import FileProvider
import Foundation

/// Which rclone remote a File Provider domain shows, and how to find a
/// remote's domain.
///
/// A domain on this Mac's own disk uses the remote name as its identifier.
/// A domain on an external drive can't: the system makes its identifier up,
/// so domains on two drives never collide. The remote name then travels in
/// the domain's `userInfo`, which the system keeps on that drive.
enum DomainRemote {
    static let userInfoKey = "remoteName"

    static func name(identifier: String, userInfo: [AnyHashable: Any]?) -> String {
        (userInfo?[userInfoKey] as? String) ?? identifier
    }

    static func name(of domain: NSFileProviderDomain) -> String {
        name(identifier: domain.identifier.rawValue, userInfo: domain.userInfo)
    }

    /// The registered domain for `remote`, wherever it is stored.
    static func domain(for remote: String) async -> NSFileProviderDomain? {
        guard let domains = try? await NSFileProviderManager.domains() else { return nil }
        return domains.first { name(of: $0) == remote }
    }

    /// Whether an external drive's domain should connect on this Mac: only
    /// when this Mac's rclone has its remote. An unknown remote list (the app
    /// hasn't written one yet) connects, as the system would by default.
    static func shouldConnect(remote: String, knownRemotes: [String]?) -> Bool {
        guard let knownRemotes, !knownRemotes.isEmpty else { return true }
        return knownRemotes.contains(remote)
    }
}

extension NSFileProviderDomain {
    /// The rclone remote this domain shows (`DomainRemote`).
    var remoteName: String { DomainRemote.name(of: self) }
}
