import FileProvider
import RcloneKit
import os

/// Finds what changed on the server in every folder the system already
/// knows about, for the working-set enumerator to report. A replicated
/// extension gets no other chance: the system never asks a folder's own
/// enumerator for changes after its first listing.
///
/// See `RemoteChangeWalk` (Shared) for the walk itself; this type supplies
/// the rclone listing, the snapshot store and the `FileProviderItem`s.
///
/// New snapshots are saved once the whole scan is done, right before the
/// caller reports. Saved earlier, a stopped scan's changes would be lost.
enum RemoteChangeScanner {
    struct Outcome: Sendable {
        var updated: [FileProviderItem] = []
        var deleted: [NSFileProviderItemIdentifier] = []
        var listedContainers = 0
        var hasChanges: Bool { !updated.isEmpty || !deleted.isEmpty }
    }

    private static let logger = Logger(subsystem: "app.casavargas.nimbus.FileProvider", category: "remote-scan")

    /// Scans each known container. `list` takes an rclone path (`""` for the
    /// root) and returns its entries together with the container's resolved
    /// leaf.
    static func scan(
        remoteName: String,
        list: @escaping @Sendable (String) async throws -> (files: [FileItem], leaf: MemberLeaf)
    ) async -> Outcome? {
        let root = NSFileProviderItemIdentifier.rootContainer.rawValue
        let visits = await RemoteChangeWalk.run(
            root: root,
            isKnown: { raw in
                SyncSnapshotStore.hasSnapshot(remoteName: remoteName, containerIdentifier: NSFileProviderItemIdentifier(raw))
            },
            visit: { raw in await visit(raw, remoteName: remoteName, list: list) }
        )
        return finish(visits, remoteName: remoteName)
    }

    /// Scans only `containers` (the hot folders, #76), four at a time.
    /// Folders without a snapshot are skipped.
    static func scan(
        containers: [String],
        remoteName: String,
        list: @escaping @Sendable (String) async throws -> (files: [FileItem], leaf: MemberLeaf)
    ) async -> Outcome? {
        let known = containers.filter {
            SyncSnapshotStore.hasSnapshot(remoteName: remoteName, containerIdentifier: NSFileProviderItemIdentifier($0))
        }
        let visits = await RemoteChangeWalk.visitAll(known) { raw in
            await visit(raw, remoteName: remoteName, list: list)
        }
        return finish(visits, remoteName: remoteName)
    }

    /// Saves the changed listings as the new snapshots and collects what to
    /// report. A cancelled scan saves nothing and returns nil.
    private static func finish(_ visits: [RemoteChangeVisit<UncheckedItems>], remoteName: String) -> Outcome? {
        guard !Task.isCancelled else { return nil }
        var outcome = Outcome(listedContainers: visits.count)
        for visit in visits where visit.diff.hasChanges {
            let container = NSFileProviderItemIdentifier(visit.container)
            // Moved in Finder or found deleted since it was listed.
            guard SyncSnapshotStore.hasSnapshot(remoteName: remoteName, containerIdentifier: container) else { continue }
            SyncSnapshotStore.replace(remoteName: remoteName, containerIdentifier: container, records: visit.listing)
            for folder in visit.diff.deletedFolders {
                SyncSnapshotStore.removeSnapshot(remoteName: remoteName, containerIdentifier: NSFileProviderItemIdentifier(folder))
            }
            outcome.updated += visit.payload.items
            outcome.deleted += visit.diff.deleted.map { NSFileProviderItemIdentifier($0) }
        }
        if !outcome.deleted.isEmpty {
            try? DownloadedSizeStore.shared?.removed(outcome.deleted.map(\.rawValue), domain: remoteName)
        }
        return outcome
    }

    private static func visit(
        _ raw: String,
        remoteName: String,
        list: @Sendable (String) async throws -> (files: [FileItem], leaf: MemberLeaf)
    ) async -> RemoteChangeVisit<UncheckedItems>? {
        let container = NSFileProviderItemIdentifier(raw)
        let path = SyncSnapshotStore.remotePath(of: container, remoteName: remoteName)
        let files: [FileItem]
        let leaf: MemberLeaf
        do {
            (files, leaf) = try await list(path)
        } catch {
            logger.info("remote scan: skipped a folder whose listing failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        let records = SyncSnapshotStore.buildRecords(
            from: files,
            parentIdentifier: container,
            remoteName: remoteName,
            leaf: leaf
        )
        let listing = records.map(\.record)
        let diff = RemoteChangeDiff.diff(
            old: SyncSnapshotStore.records(remoteName: remoteName, containerIdentifier: container), new: listing
        )
        var changed = Set(diff.changed)
        let items = records.filter { changed.remove($0.record.identifier) != nil }.map(\.item)
        return RemoteChangeVisit(container: raw, listing: listing, diff: diff, payload: UncheckedItems(items: items))
    }
}

/// `FileProviderItem` is `@unchecked Sendable`; the array wrapper just
/// names that for the generic payload.
struct UncheckedItems: Sendable {
    let items: [FileProviderItem]
}
