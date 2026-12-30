import CryptoKit
import FileProvider
import RcloneKit
import os

// `SyncedItemRecord`, `ContainerSnapshot` and the pure diff live in
// `Shared/RemoteChangeDiff.swift` (unit-tested from the app target).

/// Result of diffing a fresh listing against the persisted baseline for a
/// container.
struct SnapshotDiff {
    let updated: [FileProviderItem]
    let deletedIdentifiers: [NSFileProviderItemIdentifier]
    var hasChanges: Bool { !updated.isEmpty || !deletedIdentifiers.isEmpty }
}

/// Persists per-container directory-listing snapshots in the app group
/// container so `FileProviderEnumerator.enumerateChanges` can do a real
/// diff (new/changed → `didUpdate`, vanished → `didDeleteItems`) instead of
/// re-announcing every item on every call. State must survive the
/// extension being relaunched (rule 4: stateless between launches), so this
/// is backed by a small JSON file per container rather than in-memory
/// state on the `FileProviderEnumerator` instance, which the system may
/// recreate at any time.
///
/// Not an actor: each container's state lives at its own file path (keyed
/// by a hash of the container identifier), so different containers never
/// contend. Concurrent `enumerateChanges` calls for the *same* container are
/// theoretically possible but not something the system does in practice;
/// writes use `.atomic` so a race can at worst lose one snapshot update
/// (causing a redundant `didUpdate` batch on the next call), never corrupt
/// the file.
enum SyncSnapshotStore {
    private static let logger = Logger(subsystem: "app.casavargas.nimbus.FileProvider", category: "sync-snapshot")

    /// `buildRecords` for a listing under `leaf`.
    static func buildRecords(
        from files: [FileItem],
        parentIdentifier: NSFileProviderItemIdentifier,
        remoteName: String,
        leaf: MemberLeaf
    ) -> [(item: FileProviderItem, record: SyncedItemRecord)] {
        buildRecords(from: files, parentIdentifier: parentIdentifier, remoteName: remoteName,
                     backendType: leaf.backendType, md5Requested: leaf.requestsMD5)
    }

    /// Builds the comparable record set for a fresh listing, alongside the
    /// `FileProviderItem`s Finder needs for `didUpdate`.
    static func buildRecords(
        from files: [FileItem],
        parentIdentifier: NSFileProviderItemIdentifier,
        remoteName: String,
        backendType: String?,
        md5Requested: Bool
    ) -> [(item: FileProviderItem, record: SyncedItemRecord)] {
        let routesThroughMembers = CloudCapabilities.shared?.routesSharingThroughMembers(cloud: remoteName) ?? false
        // Mac junk already in the cloud stays out of the drive (#236).
        return files.filter { !MacJunk.isJunk($0.name) }.map { file in
            let item = FileProviderItem(
                from: file,
                parentIdentifier: parentIdentifier,
                remoteName: remoteName,
                backendType: backendType,
                md5Requested: md5Requested
            )
            let serviceFields = item.serviceDocumentState.recordFields(from: file)
            // Already-listed combine folders converge on the next full scan
            // (up to `RemoteChangeCadence.fullInterval`, 10 min).
            let record = SyncedItemRecord(
                identifier: item.itemIdentifier.rawValue,
                name: file.name,
                isDir: file.isDir,
                size: file.size,
                modTime: item.contentModificationDate?.timeIntervalSince1970,
                keepState: item.keepState,
                canShare: (routesThroughMembers && item.canShare) ? true : nil,
                mimeType: serviceFields.mimeType,
                fileID: serviceFields.fileID
            )
            return (item, record)
        }
    }

    /// Diffs a fresh listing against the persisted baseline for
    /// `containerIdentifier` and, if anything changed, persists the new
    /// baseline (bumping `version`). Returns the diff and the anchor that
    /// should be reported for this call.
    static func diffAndPersist(
        remoteName: String,
        containerIdentifier: NSFileProviderItemIdentifier,
        current: [(item: FileProviderItem, record: SyncedItemRecord)]
    ) -> (diff: SnapshotDiff, anchor: NSFileProviderSyncAnchor) {
        let old = load(remoteName: remoteName, containerIdentifier: containerIdentifier)
        let result = RemoteChangeDiff.diff(old: old?.items, new: current.map(\.record))
        let changed = Set(result.changed)
        var emitted = Set<String>()
        let updated = current
            .filter { changed.contains($0.record.identifier) && emitted.insert($0.record.identifier).inserted }
            .map(\.item)

        let diff = SnapshotDiff(
            updated: updated,
            deletedIdentifiers: result.deleted.map { NSFileProviderItemIdentifier($0) }
        )
        let newVersion = diff.hasChanges ? (old?.version ?? 0) + 1 : (old?.version ?? 0)

        if diff.hasChanges || old == nil {
            let snapshot = ContainerSnapshot(version: newVersion, items: current.map(\.record))
            save(snapshot, remoteName: remoteName, containerIdentifier: containerIdentifier)
        }

        return (diff, anchor(forVersion: newVersion))
    }

    /// Persists a changed listing as the new baseline, bumping `version`.
    static func replace(
        remoteName: String, containerIdentifier: NSFileProviderItemIdentifier, records: [SyncedItemRecord]
    ) {
        let version = load(remoteName: remoteName, containerIdentifier: containerIdentifier)?.version ?? 0
        save(ContainerSnapshot(version: version + 1, items: records),
             remoteName: remoteName, containerIdentifier: containerIdentifier)
    }

    /// Persists the baseline for a full `enumerateItems` listing without
    /// diffing (there's nothing to diff against on a fresh full pass — this
    /// just seeds the baseline the next `enumerateChanges` call will diff
    /// against).
    ///
    /// Returns true when the container had no snapshot: the system just
    /// listed it for the first time.
    @discardableResult
    static func seed(
        remoteName: String,
        containerIdentifier: NSFileProviderItemIdentifier,
        current: [(item: FileProviderItem, record: SyncedItemRecord)]
    ) -> Bool {
        let old = load(remoteName: remoteName, containerIdentifier: containerIdentifier)
        let snapshot = ContainerSnapshot(version: old?.version ?? 0, items: current.map(\.record))
        save(snapshot, remoteName: remoteName, containerIdentifier: containerIdentifier)
        return old == nil
    }

    static func currentAnchor(remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) -> NSFileProviderSyncAnchor {
        anchor(forVersion: load(remoteName: remoteName, containerIdentifier: containerIdentifier)?.version ?? 0)
    }

    /// The persisted listing of a container, or nil if the system never
    /// listed it.
    static func records(remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) -> [SyncedItemRecord]? {
        load(remoteName: remoteName, containerIdentifier: containerIdentifier)?.items
    }

    /// Modification time stored for `identifier` in `containerIdentifier`'s
    /// snapshot, or nil when absent. Used to keep fixed top-level folder dates
    /// stable across rclone Fs recreations: the root's, or a nested combine's
    /// parent folder's.
    static func storedModTime(
        remoteName: String, containerIdentifier: NSFileProviderItemIdentifier, identifier: String
    ) -> TimeInterval? {
        load(remoteName: remoteName, containerIdentifier: containerIdentifier)?
            .items
            .first(where: { $0.identifier == identifier })?
            .modTime
    }

    /// Whether the system has listed this container at least once (a
    /// remote scan only walks containers it knows about).
    static func hasSnapshot(remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) -> Bool {
        guard let url = fileURL(remoteName: remoteName, containerIdentifier: containerIdentifier) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// Drops a container's snapshot (the folder was deleted on the server).
    static func removeSnapshot(remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) {
        guard let url = fileURL(remoteName: remoteName, containerIdentifier: containerIdentifier) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// After a folder move: drops the old path's snapshots and seeds the new
    /// folder's from `listing`, so remote scans follow the folder. The caller
    /// marks it newly listed once the system has the new identifier, so the
    /// working set reports its entries (the system never lists a folder it
    /// took back from `modifyItem` under a new identifier).
    static func folderMoved(
        remoteName: String,
        from oldIdentifier: NSFileProviderItemIdentifier,
        to newIdentifier: NSFileProviderItemIdentifier,
        listing: [FileItem],
        backendType: String?,
        md5Requested: Bool
    ) {
        for raw in MovedFolderSnapshots.stale(
            root: oldIdentifier.rawValue,
            snapshot: { records(remoteName: remoteName, containerIdentifier: NSFileProviderItemIdentifier($0)) }
        ) {
            removeSnapshot(remoteName: remoteName, containerIdentifier: NSFileProviderItemIdentifier(raw))
        }
        seed(
            remoteName: remoteName,
            containerIdentifier: newIdentifier,
            current: buildRecords(
                from: listing,
                parentIdentifier: newIdentifier,
                remoteName: remoteName,
                backendType: backendType,
                md5Requested: md5Requested
            )
        )
    }

    /// `folderMoved` for a listing under `leaf`.
    static func folderMoved(
        remoteName: String,
        from oldIdentifier: NSFileProviderItemIdentifier,
        to newIdentifier: NSFileProviderItemIdentifier,
        listing: [FileItem],
        leaf: MemberLeaf
    ) {
        folderMoved(remoteName: remoteName, from: oldIdentifier, to: newIdentifier, listing: listing,
                    backendType: leaf.backendType, md5Requested: leaf.requestsMD5)
    }

    /// rclone path of a container: `""` for the root, otherwise the
    /// identifier without its `"<remote>:"` prefix.
    static func remotePath(of containerIdentifier: NSFileProviderItemIdentifier, remoteName: String) -> String {
        if containerIdentifier == .rootContainer { return "" }
        let raw = containerIdentifier.rawValue
        let prefix = "\(remoteName):"
        return raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
    }

    // MARK: - Remote generation (working-set anchor)

    /// Goes up whenever a remote scan finds changes; half of the working
    /// set's sync anchor (see `WorkingSetAnchor`).
    static func remoteGeneration(remoteName: String) -> Int {
        guard let url = generationURL(remoteName: remoteName),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    @discardableResult
    static func bumpRemoteGeneration(remoteName: String) -> Int {
        let next = remoteGeneration(remoteName: remoteName) + 1
        guard let url = generationURL(remoteName: remoteName) else { return next }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try String(next).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            logger.warning("Failed to persist remote generation: \(String(describing: error))")
        }
        return next
    }

    private static func generationURL(remoteName: String) -> URL? {
        FileProviderRetry.appGroupContainerURL()?
            .appendingPathComponent("FileProviderSync", isDirectory: true)
            .appendingPathComponent(remoteName, isDirectory: true)
            .appendingPathComponent("remote-generation", isDirectory: false)
    }

    // MARK: - Reported fixed-top-level state

    static func reportedFixedTopLevel(remoteName: String) -> Bool? {
        guard let base = FileProviderRetry.appGroupContainerURL() else { return nil }
        return FixedTopLevelPolicy.readReportedState(remoteName: remoteName, base: base)
    }

    static func recordReportedFixedTopLevel(_ value: Bool, remoteName: String) {
        guard let base = FileProviderRetry.appGroupContainerURL() else { return }
        if !FixedTopLevelPolicy.writeReportedState(value, remoteName: remoteName, base: base) {
            logger.warning("Failed to persist reported fixed-top-level state")
        }
    }

    // MARK: - Newly listed folders (Spotlight)

    /// Records a folder the system just listed for the first time, for the
    /// working set to report (see `NewlyListedLog`). Appends, so concurrent
    /// listings in one cloud don't overwrite each other.
    static func markNewlyListed(remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) {
        guard let url = newlyListedURL(remoteName: remoteName) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: NewlyListedLog.line(for: containerIdentifier.rawValue))
        } catch {
            logger.warning("Failed to record a newly listed folder: \(String(describing: error))")
        }
    }

    /// Takes the recorded folders and clears the log. The log is moved
    /// aside first, so a folder recorded meanwhile lands in a fresh log.
    static func takeNewlyListed(remoteName: String) -> [NSFileProviderItemIdentifier] {
        guard let url = newlyListedURL(remoteName: remoteName),
              FileManager.default.fileExists(atPath: url.path) else { return [] }
        let taken = url.appendingPathExtension("taken")
        try? FileManager.default.removeItem(at: taken)
        guard (try? FileManager.default.moveItem(at: url, to: taken)) != nil,
              let data = try? Data(contentsOf: taken) else { return [] }
        try? FileManager.default.removeItem(at: taken)
        return NewlyListedLog.parse(data).map { NSFileProviderItemIdentifier($0) }
    }

    private static func newlyListedURL(remoteName: String) -> URL? {
        generationURL(remoteName: remoteName)?
            .deletingLastPathComponent()
            .appendingPathComponent("newly-listed", isDirectory: false)
    }

    // MARK: - Anchor encoding

    private static func anchor(forVersion version: Int) -> NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(withUnsafeBytes(of: version) { Data($0) })
    }

    // MARK: - Storage

    private static func load(remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) -> ContainerSnapshot? {
        guard let url = fileURL(remoteName: remoteName, containerIdentifier: containerIdentifier) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ContainerSnapshot.self, from: data)
    }

    private static func save(_ snapshot: ContainerSnapshot, remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) {
        guard let url = fileURL(remoteName: remoteName, containerIdentifier: containerIdentifier) else {
            logger.warning("No writable location for sync snapshot state — change tracking degrades to full-refresh")
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            logger.warning("Failed to persist sync snapshot: \(String(describing: error))")
        }
    }

    /// `<appGroupContainer>/FileProviderSync/<remoteName>/<sha256(containerIdentifier)>.json`.
    /// The identifier is hashed rather than used verbatim as a path
    /// component since it can contain `/` and `:` and, for deeply nested
    /// folders, exceed filename length limits.
    private static func fileURL(remoteName: String, containerIdentifier: NSFileProviderItemIdentifier) -> URL? {
        guard let containerURL = FileProviderRetry.appGroupContainerURL() else { return nil }
        let digest = SHA256.hash(data: Data(containerIdentifier.rawValue.utf8))
        let filename = digest.map { String(format: "%02x", $0) }.joined() + ".json"
        return containerURL
            .appendingPathComponent("FileProviderSync", isDirectory: true)
            .appendingPathComponent(remoteName, isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }
}
