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
        let id = installID()
        return try await NSFileProviderManager.domains()
            .map { ($0, DomainRemote($0)) }
            .filter { $0.1.isOwn(installID: id) }
            .sorted { DomainRemote.isPreferred($0.1, over: $1.1) }
            .map(\.0)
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
    /// connect the preferred domain of a shown remote when it was declined
    /// earlier, and park an external one that duplicates a domain in use.
    static func connectionChanges(
        _ domains: [DomainRemote], shown: Set<String>
    ) -> (reconnect: Set<String>, disconnect: Set<String>) {
        var reconnect: Set<String> = []
        var disconnect: Set<String> = []
        for (remote, group) in Dictionary(grouping: domains, by: \.remoteName) {
            let ranked = group.sorted(by: DomainRemote.isPreferred)
            if let first = ranked.first, first.isExternal, first.isDisconnected, shown.contains(remote) {
                reconnect.insert(first.identifier)
            }
            for extra in ranked.dropFirst() where extra.isExternal && !extra.isDisconnected {
                disconnect.insert(extra.identifier)
            }
        }
        return (reconnect, disconnect)
    }
}
