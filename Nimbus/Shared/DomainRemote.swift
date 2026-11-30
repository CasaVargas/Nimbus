import FileProvider
import Foundation

/// Which rclone remote a File Provider domain shows, and whose it is.
///
/// A domain on this Mac's own disk uses the remote name as its identifier.
/// A domain on an external drive can't: the system makes its identifier up,
/// so domains on two drives never collide. The remote name then travels in
/// the domain's `userInfo`, which the system keeps on that drive.
///
/// The drive can also come from another Mac, where the same remote name may
/// be a different account. So `userInfo` carries the id of the Nimbus
/// install that made the domain too, and any other install leaves it alone:
/// never connected (its pending edits would land in the wrong account) and
/// never removed (that destroys the copy on the drive).
struct DomainRemote: Equatable, Sendable {
    static let userInfoKey = "remoteName"
    static let ownerKey = "installID"

    var identifier: String
    var remoteName: String
    /// Made for an external drive (`userInfo` names the remote).
    var isExternal: Bool
    /// The install that made an external domain.
    var owner: String?
    var isDisconnected = false

    init(identifier: String, userInfo: [AnyHashable: Any]?, isDisconnected: Bool = false) {
        let external = userInfo?[Self.userInfoKey] as? String
        self.identifier = identifier
        remoteName = external ?? identifier
        isExternal = external != nil
        owner = userInfo?[Self.ownerKey] as? String
        self.isDisconnected = isDisconnected
    }

    init(_ domain: NSFileProviderDomain) {
        self.init(identifier: domain.identifier.rawValue, userInfo: domain.userInfo,
                  isDisconnected: domain.isDisconnected)
    }

    static func name(identifier: String, userInfo: [AnyHashable: Any]?) -> String {
        Self(identifier: identifier, userInfo: userInfo).remoteName
    }

    /// Domains on this Mac's disk are always its own. An external domain is
    /// only when its owner is known to be this install.
    func isOwn(installID: String?) -> Bool {
        guard isExternal else { return true }
        guard let owner, let installID else { return false }
        return owner == installID
    }

    /// Which of one remote's domains to use: on this Mac first, then one
    /// that is connected, then by identifier so the answer never flips.
    static func isPreferred(_ a: DomainRemote, over b: DomainRemote) -> Bool {
        if a.isExternal != b.isExternal { return !a.isExternal }
        if a.isDisconnected != b.isDisconnected { return !a.isDisconnected }
        return a.identifier < b.identifier
    }

    /// Whether an external domain should connect on this Mac: this install
    /// made it, and no other domain is already showing its remote (they would
    /// share pins and sync snapshots). An unknown owner means no.
    ///
    /// Whether the remote exists isn't asked. A "no" lasts until the system
    /// restarts the domain (a remount, say): the domain isn't reported as
    /// disconnected and `reconnect()` doesn't bring it back, so a remote list
    /// that is only briefly incomplete would take the drive offline. Without
    /// its remote the domain behaves like one on this Mac's disk: requests
    /// fail, and `FileProviderDomainReconciler` removes it once confirmed.
    static func shouldConnect(_ domain: DomainRemote, installID: String?, others: [DomainRemote]) -> Bool {
        guard domain.isOwn(installID: installID) else { return false }
        return !others.contains {
            $0.identifier != domain.identifier && $0.remoteName == domain.remoteName
                && $0.isOwn(installID: installID) && !$0.isDisconnected
        }
    }
}

extension NSFileProviderDomain {
    /// The rclone remote this domain shows (`DomainRemote`).
    var remoteName: String { DomainRemote(self).remoteName }
}
