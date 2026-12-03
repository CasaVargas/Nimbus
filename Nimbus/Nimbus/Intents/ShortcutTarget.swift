import FileProvider
import Foundation

/// A file or folder handed to a Shortcuts action, as the cloud item it is:
/// the remote (File Provider domain) and its path from the cloud's top.
struct ShortcutTarget: Equatable, Sendable {
    let remote: String
    /// "" for the cloud's top folder.
    let path: String

    var identifier: String { "\(remote):\(path)" }
    var isTopFolder: Bool { path.isEmpty }

    /// The cloud and path of an item of `domain` (its store key), as
    /// `FinderLocation` reads it. Nil for the one location's top folder and
    /// anything that isn't a Nimbus item.
    static func from(itemIdentifier: String, domain: String) -> ShortcutTarget? {
        FinderLocation.source(identifier: itemIdentifier, domain: domain)
            .map { ShortcutTarget(remote: $0.remote, path: $0.path) }
    }

    /// Asks the File Provider which Nimbus item a Finder URL is.
    static func resolve(_ url: URL) async throws -> ShortcutTarget {
        let name = url.lastPathComponent
        let ids: (NSFileProviderItemIdentifier, NSFileProviderDomainIdentifier)
        do {
            ids = try await withCheckedThrowingContinuation { continuation in
                NSFileProviderManager.getIdentifierForUserVisibleFile(at: url) { item, domain, error in
                    if let item, let domain {
                        continuation.resume(returning: (item, domain))
                    } else {
                        continuation.resume(throwing: error ?? ShortcutError.notInCloud(name: name))
                    }
                }
            }
        } catch {
            throw ShortcutError.notInCloud(name: name)
        }
        // A domain on an external drive has a system-made identifier.
        guard let remote = try? await FinderDomains.own().first(where: { $0.identifier == ids.1 })?.remoteName,
              let target = from(itemIdentifier: ids.0.rawValue, domain: remote) else {
            throw ShortcutError.notInCloud(name: name)
        }
        return target
    }
}
