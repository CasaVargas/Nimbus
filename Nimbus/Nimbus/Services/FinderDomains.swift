import FileProvider
import Foundation

/// This install's Finder drives. Domains on a drive that another Mac's Nimbus
/// made are registered here too (disconnected), and must not be touched:
/// go through here instead of `NSFileProviderManager.domains()`.
enum FinderDomains {
    static let installIDKey = "fpInstallID"

    /// Made once per install, and written into every external domain.
    static func installID(defaults: UserDefaults = .standard) -> String {
        if let stored = defaults.string(forKey: installIDKey), !stored.isEmpty { return stored }
        let made = UUID().uuidString
        defaults.set(made, forKey: installIDKey)
        return made
    }

    /// Every domain of this install, duplicates included, the one to use for
    /// a remote before any other of the same remote.
    static func allOwn() async throws -> [NSFileProviderDomain] {
        let all = try await NSFileProviderManager.domains()
        let byID = Dictionary(all.map { ($0.identifier.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
        return own(all.map { DomainRemote($0) }, installID: installID()).compactMap { byID[$0.identifier] }
    }

    /// This install's of `domains`, preferred ones first. The rest belong to
    /// other installs and are never touched.
    static func own(_ domains: [DomainRemote], installID: String) -> [DomainRemote] {
        domains.filter { $0.isOwn(installID: installID) }.sorted { DomainRemote.isPreferred($0, over: $1) }
    }

    /// The remotes in Finder, given every domain of this install: not one
    /// whose only domains are disconnected, such as a hidden cloud's.
    static func active(_ domains: [DomainRemote]) -> Set<String> {
        Set(domains.filter { !($0.isExternal && $0.isDisconnected) }.map(\.remoteName))
    }

    /// One domain per remote.
    static func own() async throws -> [NSFileProviderDomain] {
        var seen: Set<String> = []
        return try await allOwn().filter { seen.insert($0.remoteName).inserted }
    }

    /// The domain that shows `remote`, wherever it is stored.
    static func domain(for remote: String) async -> NSFileProviderDomain? {
        try? await own().first { $0.remoteName == remote }
    }

    /// What to do about connections, given every domain of this install:
    /// park an external one that duplicates a domain in use, and reconnect a
    /// parked one that has become its remote's preferred domain.
    ///
    /// A hidden cloud's domain can come back with its drive (hiding it while
    /// the drive was away couldn't remove it). `hide` disconnects it and
    /// nothing reconnects it until the cloud is shown. It isn't removed: that
    /// would destroy edits on the drive that were never uploaded. `hidden` is
    /// what the user hid, not "not in `shown`": a remote list that is only
    /// briefly incomplete disconnects nothing.
    static func connectionChanges(
        _ domains: [DomainRemote], shown: Set<String>, hidden: Set<String> = []
    ) -> (reconnect: Set<String>, disconnect: Set<String>, hide: Set<String>) {
        var reconnect: Set<String> = []
        var disconnect: Set<String> = []
        var hide: Set<String> = []
        for (remote, group) in Dictionary(grouping: domains, by: \.remoteName) {
            if hidden.contains(remote) {
                hide.formUnion(group.filter { $0.isExternal && !$0.isDisconnected }.map(\.identifier))
                continue
            }
            let ranked = group.sorted(by: DomainRemote.isPreferred)
            if let first = ranked.first, first.isExternal, first.isDisconnected, shown.contains(remote) {
                reconnect.insert(first.identifier)
            }
            for extra in ranked.dropFirst() where extra.isExternal && !extra.isDisconnected {
                disconnect.insert(extra.identifier)
            }
        }
        return (reconnect, disconnect, hide)
    }
}
