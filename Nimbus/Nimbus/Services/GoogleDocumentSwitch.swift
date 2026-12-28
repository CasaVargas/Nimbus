import Foundation
import RcloneKit
import os

private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "GoogleDocumentSwitch")

/// What the switch needs from macOS; domains named as in `FinderModeHost`.
@MainActor
protocol GoogleDocumentSwitchHost: AnyObject {
    /// The domains Finder can use now: turned on and connected.
    func usableDomains() async throws -> Set<String>
    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting
    /// Every downloaded item's identifier, nil when macOS can't list them all.
    func downloadedItems(in key: String) async -> [String]?
    func reload(_ key: String) async
}

/// Shows one cloud's Google documents in Finder the other way: as links or as
/// copies (#343). Each document changes its name there.
///
/// Everything slow is read first. Then the mode, the old names to recheck and
/// the moved pins are saved without waiting in between, so there is no
/// half-done switch to resume. The extension reports the old names deleted:
/// macOS drops their copies and never uploads them.
@MainActor
struct GoogleDocumentSwitch {
    /// `unavailable`: the cloud isn't usable in Finder now, or changed meanwhile.
    /// Only `switched` changes what Finder shows.
    enum Outcome: Equatable {
        case switched, editsWaiting, unavailable, listingFailed, saveFailed
    }

    let cloud: String
    let target: GoogleDocumentMode
    let host: any GoogleDocumentSwitchHost
    let client: any DomainRclone
    let entries: [String: CloudCapabilities.Entry]
    let modes: GoogleDocumentModeStore
    let pins: PinStore
    let rechecks: RecheckStore
    let isShown: () -> Bool
    var finderMode: () -> FinderLocation.Mode = { FinderLocation.current }

    /// The store key of the domain that shows the cloud.
    private var domain: String { FinderLocation.resolve(remote: cloud, path: "", mode: finderMode()).domain }

    func run() async -> Outcome {
        guard case .loaded(let current) = modes.state(), current.mode(for: cloud) != target else { return .unavailable }
        let domain = domain, mode = finderMode()
        if let refusal = await refusal() { return refusal }
        let before = view(of: domain, modes: current)
        let after = view(of: domain, modes: .init(recorded: current.recorded?.merging([cloud: target]) { $1 }))
        let renames: [String: String]
        do {
            renames = try await keptRenames(in: domain, before: before, after: after)
        } catch {
            logger.warning("Listing kept documents failed: \(String(describing: error), privacy: .private)")
            return .listingFailed
        }
        guard let downloaded = await host.downloadedItems(in: domain) else { return .unavailable }
        if let refusal = await refusal() { return refusal }
        guard isShown(), finderMode() == mode, modes.state() == .loaded(current) else { return .unavailable }

        // No waiting from here to the last write.
        let oldCopies = downloaded.filter { mayBeOldCopy($0, in: domain, router: before.router) }
        let moved = renames.filter { pins.isPinned($0.key, domain: domain) }
        do {
            try modes.set(target, for: cloud)
            try rechecks.add(Set(oldCopies).union(moved.keys), domain: domain)
            try pins.setPinned(true, identifiers: Array(moved.values), domain: domain)
            try pins.setPinned(false, identifiers: moved.keys.filter { !moved.values.contains($0) }, domain: domain)
        } catch {
            try? modes.set(current.mode(for: cloud), for: cloud)
            logger.error("Saving the switch failed: \(String(describing: error), privacy: .private)")
            return .saveFailed
        }
        await host.reload(domain)
        return .switched
    }

    /// Why the cloud can't switch now, nil when it can.
    func refusal() async -> Outcome? {
        let domain = domain
        guard isShown(), CapabilitiesMarker.isReady(entries: entries, remoteName: domain),
              MemberRouter(remoteName: cloud, entries: entries).reachesDrive(),
              let usable = try? await host.usableDomains(), usable.contains(domain) else { return .unavailable }
        // Turning the one location on or off can leave the old domain, which
        // shows the cloud a second time, until its edits are uploaded.
        let old = domain == cloud ? OneLocation.domain : cloud
        if usable.contains(old), domain != cloud || finderMode() == .separate { return .unavailable }
        let waiting = await [domain: host.waitingEdits(in: domain)]
        return FinderModeSwitch.cloudsWithWaitingEdits(retiring: [domain], waiting: waiting, members: [cloud])
            .contains(cloud) ? .editsWaiting : nil
    }

    private func view(of domain: String, modes: GoogleDocumentModes) -> DomainFS {
        DomainFS(client: client, remoteName: domain, entries: entries, applyingOverrides: true, documentModes: modes)
    }

    /// The path in `domain` of an item of the cloud, nil for its top folder,
    /// other clouds' items and new files macOS named itself.
    private func path(of identifier: String, in domain: String) -> String? {
        guard let source = FinderLocation.source(identifier: identifier, domain: domain),
              source.remote == cloud, !source.path.isEmpty else { return nil }
        return String(identifier.dropFirst(domain.count + 1))
    }

    /// Kept documents' identifiers now and after the switch, matched by file ID.
    private func keptRenames(in domain: String, before: DomainFS, after: DomainFS) async throws -> [String: String] {
        var renames: [String: String] = [:]
        let kept = pins.pins(domain: domain).compactMap { path(of: $0, in: domain) }
        for (folder, paths) in Dictionary(grouping: kept, by: { ($0 as NSString).deletingLastPathComponent })
        where before.router.listing(folder).leaf.backendType == "drive" {
            let old: [FileItem], new: [FileItem]
            do {
                (old, new) = (try await before.list(folder), try await after.list(folder))
            } catch where DomainFS.isMissingFolder(error) { continue }
            for path in paths {
                // Drive allows several files with one name: then the pin stays.
                let named = old.filter { $0.path == path }
                guard named.count == 1, let id = named[0].fileID,
                      let renamed = new.first(where: { $0.fileID == id }), renamed.path != path else { continue }
                renames["\(domain):\(path)"] = "\(domain):\(renamed.path)"
            }
        }
        return renames
    }

    /// Whether a downloaded item has a name a Google document has now. The
    /// extension finds out which are gone; a real file of that name stays.
    private func mayBeOldCopy(_ identifier: String, in domain: String, router: MemberRouter) -> Bool {
        guard let path = path(of: identifier, in: domain),
              router.listing((path as NSString).deletingLastPathComponent).leaf.backendType == "drive" else { return false }
        let formats = target == .copies ? ["webloc"] : router.configuredExportFormats(path) + DriveFinderFS.defaultFormats
        return formats.contains { path.lowercased().hasSuffix("." + $0.lowercased()) }
    }
}

extension MemberRouter {
    /// Whether `path` is on a Drive or a combine's folder with one under it. Not
    /// for a Drive behind a union or crypt, nor an alias of a whole combine.
    func reachesDrive(_ path: String = "") -> Bool {
        let (target, leaf) = listing(path)
        return switch target {
        case .virtualFolders(let prefix, let folders):
            folders.contains { reachesDrive(prefix.isEmpty ? $0 : "\(prefix)/\($0)") }
        case .location, .unknownFolder: leaf.backendType == "drive"
        }
    }
}
