import FileProvider
import RcloneKit
import UniformTypeIdentifiers

/// Identifier contract: `NSFileProviderItemIdentifier.rawValue` is always
/// `"<remoteName>:<fullPathFromRemoteRoot>"` (root itself is `.rootContainer`,
/// never a synthesized `"remoteName:"` string). rclone's `operations/list`
/// (and `operations/stat`) return each entry's `Path` relative to the ROOT
/// of the `fs` argument — verified empirically against the RC API: listing
/// `fs:"gdrive:" remote:"Documents/Adobe"` yields Paths like
/// `"Documents/Adobe/<name>"`, container prefix included. `file.path` is
/// therefore already the full path from the remote root and MUST NOT be
/// re-qualified with the container path (doing so double-prefixes every
/// child and breaks enumeration below the first level). A comment in
/// `BrowserViewModel` claims container-relative Paths; its code works only
/// because it feeds `item.path` back to rclone unmodified.
final class FileProviderItem: NSObject, NSFileProviderItem, NSFileProviderItemDecorating, @unchecked Sendable {
    let itemIdentifier: NSFileProviderItemIdentifier
    let parentItemIdentifier: NSFileProviderItemIdentifier
    let filename: String
    let contentType: UTType
    let documentSize: NSNumber?
    /// The byte count rclone listed, or `nil` when rclone doesn't know it;
    /// `documentSize` may instead be a downloaded size or the 1-byte
    /// placeholder (`ItemSize.unknownSizePlaceholder`).
    let knownSize: Int64?
    let contentModificationDate: Date?
    let creationDate: Date?
    let itemVersion: NSFileProviderItemVersion
    /// Not tracked; required by `NSFileProviderSearchResult`.
    var lastUsedDate: Date? { nil }

    let capabilities: NSFileProviderItemCapabilities

    /// Without this the system defaults to adding `.pathExtensionHidden`,
    /// so Finder hides the last ".xxx" of every name: a folder named
    /// `me@example.com` shows as `me@example`, and files lose their
    /// extensions. Existing items pick this up through the working set's
    /// anchor format 2 (`WorkingSetAnchor`).
    ///
    /// A remote with fixed top-level entries keeps its root read-only on disk
    /// so `mkdir`, `mv`, and unlinking top-level entries fail locally instead
    /// of reaching the extension (File Provider grants directory traverse `+x`
    /// automatically, yielding mode `0500`). Note that `rm -rf <folder>` still
    /// walks into a writable top-level folder and deletes its contents before
    /// failing on `rmdir`; the extension guard remains the backstop.
    var fileSystemFlags: NSFileProviderFileSystemFlags {
        isReadOnlyRoot ? [.userReadable] : [.userReadable, .userWritable]
    }
    private let isReadOnlyRoot: Bool

    /// Pinned with Keep Downloaded (directly, not via a folder).
    let isPinned: Bool
    /// Kept downloaded because a folder above it is pinned.
    let isKeptByFolder: Bool
    /// The cloud's service makes share links (rclone `PublicLink`).
    let canShare: Bool
    /// The last upload of this item failed (`UploadFailureStore`).
    let uploadFailed: Bool
    private let isRoot: Bool

    /// Root downloads lazily; a pinned item downloads now and stays; every
    /// other item inherits from its parent, so pinning a folder keeps
    /// everything inside it.
    var contentPolicy: NSFileProviderContentPolicy {
        switch PinPolicy.policy(isRoot: isRoot, isPinned: isPinned) {
        case .downloadLazily: .downloadLazily
        case .keepDownloaded: .downloadEagerlyAndKeepDownloaded
        case .inherited: .inherited
        }
    }

    /// 0 = not kept, 1 = pinned, 2 = kept because a folder above is pinned.
    var keepState: Int { Self.keepState(pinned: isPinned, keptByFolder: isKeptByFolder) }

    static func keepState(pinned: Bool, keptByFolder: Bool) -> Int {
        pinned ? 1 : (keptByFolder ? 2 : 0)
    }

    /// Nimbus's Finder badges, declared under `NSFileProviderDecorations`
    /// in the extension's Info.plist.
    var decorations: [NSFileProviderItemDecorationIdentifier]? {
        guard !isRoot else { return nil }
        return ItemBadges.identifiers(pinned: isPinned, uploadFailed: uploadFailed)
            .map { NSFileProviderItemDecorationIdentifier(rawValue: $0) }
    }

    /// Read by the Finder actions' activation rules (extension Info.plist).
    var userInfo: [AnyHashable: Any]? {
        ["pinned": isPinned, "keptByFolder": isKeptByFolder, "canShare": canShare]
    }

    /// Full path of `file` from the remote root (no remote-name prefix).
    /// Exposed so callers can reuse it for further rclone calls without
    /// re-deriving it from `itemIdentifier`.
    let fullPath: String

    /// - Parameters:
    ///   - file: The raw rclone listing entry. `file.path` is already the
    ///     full path from the remote root (rclone Paths are fs-root-relative;
    ///     see the type doc comment).
    ///   - parentIdentifier: Identifier of the container that was listed —
    ///     `.rootContainer` for the remote root.
    ///   - remoteName: The rclone remote name (domain identifier).
    ///   - downloadedSize: Size in bytes of local contents handed over or kept
    ///     after an upload; when set, overrides the listed size as `documentSize`.
    convenience init(from file: FileItem, parentIdentifier: NSFileProviderItemIdentifier, remoteName: String,
                     downloadedSize: Int64? = nil) {
        self.init(from: file, parentIdentifier: parentIdentifier, remoteName: remoteName,
                  versionSeconds: file.modTime?.timeIntervalSince1970, downloadedSize: downloadedSize)
    }

    /// An entry from a persisted snapshot (the working set's item listing).
    /// The version comes from the stored seconds, byte for byte the version
    /// the folder's own listing reported, so the system sees no change.
    convenience init(record: SyncedItemRecord, parentIdentifier: NSFileProviderItemIdentifier, remoteName: String,
                     hasFixedTopLevel: Bool? = nil) {
        let prefix = "\(remoteName):"
        let path = record.identifier.hasPrefix(prefix) ? String(record.identifier.dropFirst(prefix.count)) : record.identifier
        let file = FileItem(
            path: path, name: record.name, size: record.size, mimeType: "",
            modTime: record.modTime.map { Date(timeIntervalSince1970: $0) }, isDir: record.isDir,
            fileID: nil, qualifiedRemotePath: record.identifier
        )
        self.init(from: file, parentIdentifier: parentIdentifier, remoteName: remoteName,
                  versionSeconds: record.modTime, hasFixedTopLevel: hasFixedTopLevel)
    }

    private init(from file: FileItem, parentIdentifier: NSFileProviderItemIdentifier, remoteName: String,
                 versionSeconds: TimeInterval?, hasFixedTopLevel: Bool? = nil,
                 downloadedSize: Int64? = nil) {
        let fullPath = file.path
        self.fullPath = fullPath
        let identifier = NSFileProviderItemIdentifier("\(remoteName):\(fullPath)")
        self.itemIdentifier = identifier
        self.parentItemIdentifier = parentIdentifier
        let pins = PinStore.shared?.pins(domain: remoteName) ?? []
        let pinned = pins.contains(identifier.rawValue)
        let keptByFolder = PinPolicy.keptByAncestor(identifier.rawValue, pins: pins, rootKey: PinPolicy.rootKey)
        self.isPinned = pinned
        self.isKeptByFolder = keptByFolder
        let entries = CloudCapabilities.shared?.entries() ?? [:]
        let entry = entries[remoteName]
        let canShare = CloudCapabilities.canShare(cloud: remoteName, path: fullPath, entries: entries)
        let routesThroughMembers = entry?.memberRemotes != nil
        self.canShare = canShare
        let uploadFailed = UploadFailureStore.shared?.hasFailed(identifier.rawValue, domain: remoteName) ?? false
        self.uploadFailed = uploadFailed
        self.isRoot = false
        self.isReadOnlyRoot = false
        self.filename = file.name

        let fixedTopLevel = hasFixedTopLevel ?? CloudCapabilities.hasFixedTopLevel(cloud: remoteName, entries: entries)
        // A combine's own folders are fixed wherever they are: at the root, or
        // inside a member that is itself a combine.
        let isTopLevel = parentIdentifier == .rootContainer
            || (file.isDir && MemberRouter(remoteName: remoteName, entries: entries).isTopLevelFolder(fullPath))
        let storedModTime: TimeInterval? = (file.isDir && isTopLevel && fixedTopLevel)
            ? SyncSnapshotStore.storedModTime(
                remoteName: remoteName, containerIdentifier: parentIdentifier, identifier: identifier.rawValue)
            : nil
        let effectiveVersionSeconds = FixedTopLevelPolicy.topLevelModTime(
            listed: versionSeconds,
            stored: storedModTime,
            isDir: file.isDir,
            isTopLevel: isTopLevel,
            hasFixedTopLevel: fixedTopLevel
        )
        let effectiveModTime: Date? = if effectiveVersionSeconds == versionSeconds {
            file.modTime
        } else {
            effectiveVersionSeconds.map { Date(timeIntervalSince1970: $0) }
        }
        self.contentModificationDate = effectiveModTime
        self.creationDate = effectiveModTime

        let contentVersion = ItemVersionBytes.content(seconds: effectiveVersionSeconds, size: file.size, isDir: file.isDir)

        if file.isDir {
            self.contentType = .folder
            self.documentSize = nil
            self.knownSize = nil
            if fixedTopLevel && isTopLevel {
                // Top-level folders are fixed by the remote's configuration:
                // they cannot be renamed or deleted, only modified inside.
                self.capabilities = [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems]
            } else {
                self.capabilities = [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsRenaming, .allowsDeleting]
            }
        } else {
            self.contentType = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
            let knownSize = ItemSize.knownSize(listed: file.size)
            self.knownSize = knownSize
            let downloaded = downloadedSize ?? (knownSize == nil
                ? DownloadedSizeStore.shared?.size(of: identifier.rawValue, contentVersion: contentVersion, domain: remoteName)
                : nil)
            self.documentSize = NSNumber(value: ItemSize.documentSize(listed: file.size, downloaded: downloaded))
            self.capabilities = [.allowsReading, .allowsWriting, .allowsRenaming, .allowsDeleting]
        }

        // The pin, badge, fixed-top-level, and combine share state are metadata:
        // folding them into the metadata version tells the system the item changed
        // (re-read capabilities, content policy, userInfo, and decorations) while
        // the unchanged content version means nothing re-downloads.
        var metadataVersion = ItemVersionBytes.seconds(effectiveVersionSeconds)
        metadataVersion.append(contentsOf: ItemBadges.metadataSuffix(
            keepState: Self.keepState(pinned: pinned, keptByFolder: keptByFolder), uploadFailed: uploadFailed))
        metadataVersion.append(contentsOf: FixedTopLevelPolicy.childMetadataSuffix(
            isDir: file.isDir, isTopLevel: isTopLevel, hasFixedTopLevel: fixedTopLevel))
        metadataVersion.append(contentsOf: FixedTopLevelPolicy.shareMetadataSuffix(
            canShare: canShare, routesThroughMembers: routesThroughMembers))
        self.itemVersion = NSFileProviderItemVersion(contentVersion: contentVersion, metadataVersion: metadataVersion)
    }

    private init(identifier: NSFileProviderItemIdentifier, parent: NSFileProviderItemIdentifier, name: String,
                 remoteName: String, hasFixedTopLevel: Bool? = nil) {
        self.itemIdentifier = identifier
        self.isPinned = PinStore.shared?.isPinned(identifier.rawValue, domain: remoteName) ?? false
        self.isKeptByFolder = false
        self.canShare = false
        self.uploadFailed = false
        self.isRoot = true
        self.parentItemIdentifier = parent
        self.filename = name
        self.contentType = .folder
        self.documentSize = nil
        self.knownSize = nil
        self.contentModificationDate = nil
        self.creationDate = nil
        let fixedTopLevel = hasFixedTopLevel ?? CloudCapabilities.sharedHasFixedTopLevel(cloud: remoteName)
        self.isReadOnlyRoot = fixedTopLevel
        self.capabilities = fixedTopLevel
            ? [.allowsReading, .allowsContentEnumerating]
            : [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems]
        // A different metadata version makes the system re-read the root's
        // capabilities and file-system flags when fixed-top-level state changes.
        self.itemVersion = NSFileProviderItemVersion(
            contentVersion: Data([0]),
            metadataVersion: FixedTopLevelPolicy.rootMetadataVersion(hasFixedTopLevel: fixedTopLevel)
        )
        self.fullPath = ""
    }

    static func rootContainer(domain: NSFileProviderDomain) -> FileProviderItem {
        rootContainer(remoteName: domain.remoteName, displayName: domain.displayName)
    }

    static func rootContainer(remoteName: String, displayName: String, hasFixedTopLevel: Bool? = nil) -> FileProviderItem {
        FileProviderItem(
            identifier: .rootContainer,
            parent: .rootContainer,
            name: displayName,
            remoteName: remoteName,
            hasFixedTopLevel: hasFixedTopLevel
        )
    }

}
