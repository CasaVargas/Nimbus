import FileProvider
import RcloneKit
import os
import UniformTypeIdentifiers

struct SendableBox<T>: @unchecked Sendable {
    let value: T
}

final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    let domain: NSFileProviderDomain
    private let downloadCancellations = FinderDownloadCancellations()
    let rclone: RcloneClient
    let logger = Logger(subsystem: "app.casavargas.nimbus.FileProvider", category: "extension")
    /// Thumbnail downloads for this cloud, at most three at a time.
    let thumbnailLimiter = AsyncLimiter(limit: 3)
    /// This instance's own staging folder for downloads and thumbnail
    /// sources (`StagingArea.makeInstanceFolder()`).
    let stagingFolder: URL
    /// Where this instance stages downloads of a domain on an external drive,
    /// made by the first one (`downloadStagingFolder()`).
    private let externalStagingFolder = OSAllocatedUnfairLock<URL?>(initialState: nil)

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        let (port, credentials) = FileProviderRetry.readConnection()
        self.rclone = RcloneClient(port: port, credentials: credentials, authDefaults: AppGroup.defaults ?? .standard)
        self.stagingFolder = StagingArea.shared.makeInstanceFolder()
        logger.error("Extension init: domain=\(domain.remoteName), port=\(port)")
        // Staged transfers an earlier, killed process left behind.
        if let container = AppGroup.containerURL {
            Task.detached(priority: .utility) { TransferStaging.sweep(in: container) }
        }
        StagingArea.removeOrphansOnce()
    }

    /// Re-reads the port from app group UserDefaults — the main app may have
    /// restarted on a different port since this extension process was spawned.
    func refreshPort() {
        FileProviderRetry.refreshPort(on: rclone, logger: logger)
    }

    func invalidate() {
        // Required by `NSFileProviderReplicatedExtension`. Removes only this
        // instance's folder, so other live instances of the same domain are
        // unaffected. A file just handed to `fetchContents`' completion
        // handler but not yet taken by the system is lost and that download
        // fails, which is accepted. Crash leftovers are removed at startup.
        try? FileManager.default.removeItem(at: stagingFolder)
        if let external = externalStagingFolder.withLock({ $0 }) {
            try? FileManager.default.removeItem(at: external)
        }
    }

    /// `stagingFolder`, or for a domain on an external drive a folder on that
    /// drive (`StagingArea.forDownloads`).
    private func downloadStagingFolder() throws -> URL {
        guard DomainRemote(domain).isExternal else { return stagingFolder }
        if let folder = externalStagingFolder.withLock({ $0 }) { return folder }
        let area = try StagingArea.forDownloads(isExternal: true) {
            guard let manager = NSFileProviderManager(for: domain) else {
                throw NSFileProviderError(.providerNotFound)
            }
            return try manager.temporaryDirectoryURL()
        }
        area.removeOrphans()
        let made = area.makeInstanceFolder()
        // Two downloads may get here at once; both use the first one's folder.
        return externalStagingFolder.withLock { folder in
            let kept = folder ?? made
            folder = kept
            return kept
        }
    }

    // MARK: - Item Lookup

    func item(
        for identifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, (any Error)?) -> Void
    ) -> Progress {
        refreshPort()

        if identifier == .rootContainer {
            completionHandler(FileProviderItem.rootContainer(domain: domain), nil)
            return Progress()
        }

        let rclone = self.rclone
        let remoteName = domain.remoteName
        let logger = self.logger
        let handler = SendableBox(value: completionHandler)
        let progress = Progress(totalUnitCount: 1)

        let task = Task { @Sendable in
            do {
                let domainFS = try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
                try Task.checkCancellation()
                let item = try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "item(for:)") {
                    try await Self.fetchItemStatic(domainFS: domainFS, identifier: identifier)
                }
                progress.completedUnitCount = 1
                handler.value(item, nil)
            } catch {
                logger.error("item(for:) failed: \(error)")
                handler.value(nil, Self.mapToFileProviderError(error))
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Enumeration

    func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> any NSFileProviderEnumerator {
        refreshPort()

        // `.workingSet` and `.trashContainer` are synthetic system
        // containers, not real rclone paths — see `SystemContainerEnumerator`
        // for why they're always empty.
        if containerItemIdentifier == .workingSet {
            let rclone = self.rclone
            let remoteName = domain.remoteName
            let logger = self.logger
            return WorkingSetEnumerator(
                domain: domain,
                isReady: {
                    let entries = CloudCapabilities.shared?.entries() ?? [:]
                    return CapabilitiesMarker.isReady(entries: entries, remoteName: remoteName)
                },
                backendType: { container in
                    let entries = CloudCapabilities.shared?.entries() ?? [:]
                    let path = SyncSnapshotStore.remotePath(of: container, remoteName: remoteName)
                    return MemberRouter(remoteName: remoteName, entries: entries).listing(path).leaf.backendType
                },
                fetchItem: { identifier in
                    let domainFS = try DomainFS.resolvedFinder(client: rclone, remoteName: remoteName)
                    return try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "workingSet.item", wakesApp: false) {
                        try await Self.fetchItemStatic(domainFS: domainFS, identifier: identifier)
                    }
                },
                listFiles: { path in
                    let domainFS = try DomainFS.resolvedFinder(client: rclone, remoteName: remoteName)
                    // Two tries, not the full ladder: a folder deleted on the
                    // server fails here on some backends, and its parent's diff
                    // already reports the deletion.
                    return try await FileProviderRetry.withReadRetry(
                        rclone: rclone, logger: logger, operation: "workingSet.scan", maxAttempts: 2,
                        wakesApp: false
                    ) {
                        try await domainFS.listWithLeaf(path)
                    }
                }
            )
        }
        if containerItemIdentifier == .trashContainer {
            return SystemContainerEnumerator(containerIdentifier: containerItemIdentifier)
        }

        return FileProviderEnumerator(
            containerIdentifier: containerItemIdentifier,
            rclone: rclone,
            domain: domain
        )
    }

    // MARK: - Download

    func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version: NSFileProviderItemVersion?,
        request: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, (any Error)?) -> Void
    ) -> Progress {
        // On a hotspot or in Low Data Mode, a download the system started on
        // its own waits (#209). The app asks for kept items again when the
        // hold ends.
        let shared = AppGroup.defaults
        let deferred = FetchHold.shouldDefer(
            isSystemRequest: request.isSystemRequest, isFileViewerRequest: request.isFileViewerRequest,
            holdUntil: FetchHold.holdUntil(in: shared),
            explicitlyRequested: FetchHold.isRequested(itemIdentifier.rawValue, in: shared), now: Date())
        logger.info("fetchContents system=\(request.isSystemRequest, privacy: .public) viewer=\(request.isFileViewerRequest, privacy: .public) deferred=\(deferred, privacy: .public)")
        if deferred {
            completionHandler(nil, nil, NSFileProviderError(.serverUnreachable))
            return Progress(totalUnitCount: 1)
        }
        refreshPort()
        let rclone = self.rclone
        let remoteName = domain.remoteName
        let logger = self.logger
        let remotePath = Self.extractPathStatic(from: itemIdentifier, remoteName: remoteName)
        let cancellations = downloadCancellations
        if cancellations.shouldDecline(
            source: "\(remoteName):\(remotePath)",
            isSystemRequest: request.isSystemRequest, isFileViewerRequest: request.isFileViewerRequest
        ) {
            logger.info("Declining immediate repeat fetch after Nimbus cancellation")
            completionHandler(nil, nil, CocoaError(.userCancelled))
            return Progress(totalUnitCount: 1)
        }
        let transferRun = FinderTransferRun.download(remote: remoteName, path: remotePath)
        let handler = SendableBox(value: { (url: URL?, item: NSFileProviderItem?, error: (any Error)?) in
            transferRun.finishReporting(error: error, taskCancelled: Task.isCancelled)
            completionHandler(url, item, error)
        })
        let staging = Result { try downloadStagingFolder() }
        // Opening a file makes its folder hot: checked for remote changes
        // more often for a while (#76).
        HotFolderStore.touchParent(remoteName: remoteName, of: itemIdentifier)

        let progress = Progress(totalUnitCount: 1)
        let task = Task { @Sendable in
            do {
                let domainFS = try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
                try Task.checkCancellation()

                // Stat first so we know the transfer size up front (for
                // progress). The item handed back with the bytes is built
                // after the download, sized from the file handed over rather
                // than the listing (see `ItemSize.documentSize`).
                let file = try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "fetchContents.stat") {
                    try await Self.statFile(domainFS: domainFS, remotePath: remotePath)
                }
                if let size = ItemSize.knownSize(listed: file.size), size > 0 {
                    progress.totalUnitCount = size
                }
                let leaf = domainFS.router.routing(remotePath).leaf
                let isLinkExport = leaf.isLinkExport(file)

                // `NSTemporaryDirectory()` resolves inside the extension's own
                // sandbox container, which the rclone daemon can't write
                // to. `ContentTransfer` gets the bytes here either way: the
                // daemon downloads into the app group container and the
                // file is moved over, or (the fallback) they are streamed
                // over HTTP and this process writes them.
                // On an external drive the last step is a copy onto the drive.
                let downloadDir = try staging.get().appendingPathComponent("Downloads", isDirectory: true)
                try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)

                let filename = (remotePath as NSString).lastPathComponent
                let localURL = downloadDir.appendingPathComponent(
                    "\(UUID().uuidString)_\(TransferStaging.stagedName(for: filename))")

                // The system only unlinks files it was handed, so a failed or
                // cancelled download must not leave its staged file behind.
                var handedOver = false
                defer {
                    if !handedOver { try? FileManager.default.removeItem(at: localURL) }
                }

                try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "fetchContents.download") {
                    try await ContentTransfer.download(
                        rclone: rclone, domainFS: domainFS, remotePath: remotePath,
                        isLinkExport: isLinkExport, to: localURL, progress: progress, logger: logger
                    )
                }
                try Task.checkCancellation()

                // The reported size describes the bytes handed over, even if
                // the file changed after the stat.
                let item = try Self.itemForLocalContents(
                    file: file,
                    localURL: localURL,
                    remotePath: remotePath,
                    remoteName: remoteName,
                    leaf: leaf,
                    logger: logger
                )

                progress.completedUnitCount = progress.totalUnitCount
                handedOver = true
                handler.value(localURL, item, nil)
            } catch {
                if Task.isCancelled {
                    transferRun.rememberCancelledDownload(in: cancellations)
                } else {
                    logger.error("fetchContents failed: \(error)")
                }
                handler.value(nil, nil, Self.reportedFailure(error, run: transferRun))
            }
        }
        transferRun.watch(progress: progress, task: task)
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Create

    func createItem(
        basedOn itemTemplate: NSFileProviderItem,
        fields: NSFileProviderItemFields,
        contents url: URL?,
        options: NSFileProviderCreateItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void
    ) -> Progress {
        refreshPort()
        let rclone = self.rclone
        let remoteName = domain.remoteName
        let logger = self.logger
        let parentPath = Self.extractPathStatic(from: itemTemplate.parentItemIdentifier, remoteName: remoteName)
        HotFolderStore.touch(remoteName: remoteName, container: itemTemplate.parentItemIdentifier)
        let filename = itemTemplate.filename
        let isFolder = itemTemplate.contentType?.conforms(to: .directory) ?? false
        let localURL = url
        let mayAlreadyExist = options.contains(.mayAlreadyExist)
        let domainBox = SendableBox(value: domain)
        let initialPath = parentPath.isEmpty ? filename : "\(parentPath)/\(filename)"
        let transferRun: FinderTransferRun? = if isFolder {
            FinderTransferRun.createFolder(remote: remoteName, name: filename, path: initialPath)
        } else if localURL != nil {
            FinderTransferRun.upload(remote: remoteName, name: filename, path: initialPath)
        } else {
            nil
        }
        let handler = SendableBox(value: {
            (item: NSFileProviderItem?, fields: NSFileProviderItemFields, fetch: Bool, error: (any Error)?) in
            transferRun?.finishReporting(error: error, taskCancelled: Task.isCancelled)
            completionHandler(item, fields, fetch, error)
        })

        let progress = Progress(totalUnitCount: Self.fileSizeOnDisk(localURL, orDefault: 1))
        let task = Task { @Sendable in
            do {
                let domainFS = try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
                try Task.checkCancellation()
                let requestedPath = parentPath.isEmpty ? filename : "\(parentPath)/\(filename)"
                if MacJunk.isJunk(filename) {
                    // Mac junk stays on this Mac (#236). The system asks
                    // again if the item is renamed.
                    handler.value(nil, [], false, NSFileProviderError(.excludedFromSync))
                    return
                }
                let routedRefusal = try domainFS.refusesCreate(in: parentPath)
                if (routedRefusal ?? parentPath.isEmpty), try await Self.refusesAtFixedTopLevel(
                    rclone: rclone, domainFS: domainFS, path: requestedPath,
                    routedRefusal: routedRefusal, operation: "createItem", logger: logger
                ) {
                    // Kept on this Mac only; any other error is retried forever.
                    handler.value(nil, [], false, NSFileProviderError(.excludedFromSync))
                    return
                }
                var newPath = requestedPath
                var shouldFetchContent = false

                // Returns the item as listed, with the contents the system has.
                func returnListed(_ existing: FileItem) {
                    let item = FileProviderItem(
                        from: existing,
                        parentIdentifier: Self.parentIdentifier(for: requestedPath, remoteName: remoteName),
                        remoteName: remoteName,
                        leaf: domainFS.router.routing(requestedPath).leaf
                    )
                    progress.completedUnitCount = progress.totalUnitCount
                    handler.value(item, [], false, nil)
                }

                if isFolder {
                    // Check before `withWriteRetry` so a first attempt that fails
                    // to reach the daemon can't skip the collision check.
                    let (targetPath, shouldCreate) = try await FileProviderRetry.withReadRetry(
                        rclone: rclone, logger: logger, operation: "createItem.check"
                    ) { () -> (String, Bool) in
                        if mayAlreadyExist {
                            guard let existing = try await domainFS.item(requestedPath) else {
                                return (requestedPath, true)
                            }
                            if existing.isDir, existing.name == filename {
                                return (requestedPath, false)
                            }
                            let first = CollisionName.firstNumber(for: filename, isFolder: true)
                            let resolved = try await Self.resolveDestination(
                                domainFS: domainFS,
                                source: nil, destination: requestedPath,
                                isFolder: true, startingAfter: first - 1
                            )
                            return (resolved.path, true)
                        }
                        let resolved = try await Self.resolveDestination(
                            domainFS: domainFS,
                            source: nil, destination: requestedPath, isFolder: true
                        )
                        return (resolved.path, true)
                    }
                    newPath = targetPath
                    if newPath != requestedPath {
                        transferRun?.resolveDestination(path: newPath)
                        logger.info("createItem folder collision resolved: \(requestedPath, privacy: .private) → \(newPath, privacy: .private)")
                    }
                    if shouldCreate {
                        let targetLoc = try domainFS.location(targetPath)
                        // `createFolder` is idempotent, so retrying after our own
                        // mkdir is safe. It has no Immutable option, so a folder
                        // created during the check-to-mkdir race merges (accepted).
                        try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "createItem.mkdir") { _ in
                            try await rclone.createFolder(fs: targetLoc.fs, remote: targetLoc.remote)
                        }
                    } else {
                        // The folder already existed; nothing was created.
                        transferRun?.discard()
                    }
                } else if let localURL {
                    // rclone can't read the system-staged `localURL` where
                    // it is, so `ContentTransfer` clones it into the app
                    // group container for the daemon to upload, or (the
                    // fallback) sends the bytes over HTTP. The destination
                    // filename is passed explicitly since `localURL` isn't
                    // guaranteed to be named `filename`.
                    do {
                        if mayAlreadyExist {
                            let existing = try await FileProviderRetry.withReadRetry(
                                rclone: rclone, logger: logger, operation: "createItem.check"
                            ) {
                                try await domainFS.item(requestedPath)
                            }
                            let existingLeaf = domainFS.router.routing(requestedPath).leaf
                            switch try CreateOverExisting.decide(
                                existing: existing,
                                filename: filename,
                                isServiceDocument: existing.map(existingLeaf.isServiceDocument) ?? false,
                                matchesDownloadedCopy: { existing in
                                    try Self.matchesDownloadedCopy(
                                        identifier: "\(remoteName):\(requestedPath)",
                                        contentVersion: existing.contentVersion,
                                        contentsAt: localURL, domain: remoteName, logger: logger
                                    )
                                }
                            ) {
                            case .uploadUnderFreeName:
                                newPath = try await Self.uploadUnderFreeName(
                                    rclone: rclone, domainFS: domainFS, localURL: localURL,
                                    requestedPath: requestedPath, skipRequested: true,
                                    progress: progress, logger: logger, run: transferRun
                                )
                                if newPath != requestedPath {
                                    transferRun?.resolveDestination(path: newPath)
                                    logger.info("createItem file collision resolved: \(requestedPath, privacy: .private) → \(newPath, privacy: .private)")
                                }
                            case .keepExisting(let document):
                                // Return the listed document as it is: no second
                                // stat, and no new digest (the stored one already
                                // matches these bytes).
                                logger.info("createItem for \(requestedPath, privacy: .private): contents match the downloaded copy; nothing to upload")
                                UploadFailureReporting.succeeded(
                                    ["\(remoteName):\(requestedPath)"], remoteName: remoteName, logger: logger)
                                transferRun?.discard()
                                returnListed(document)
                                return
                            case .uploadImmutably:
                                do {
                                    try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "createItem.upload") { _ in
                                        try await ContentTransfer.upload(
                                            rclone: rclone, from: localURL, domainFS: domainFS,
                                            directory: parentPath, filename: filename,
                                            progress: progress, logger: logger, immutable: true, run: transferRun
                                        )
                                    }
                                } catch let error as RcloneError where error.isDestinationConflict {
                                    let conflictPath = try await Self.uploadConflictCopy(
                                        rclone: rclone, domainFS: domainFS, contents: localURL,
                                        directory: parentPath, filename: filename,
                                        progress: progress, logger: logger, run: transferRun
                                    )
                                    transferRun?.resolveDestination(path: conflictPath)
                                    await Self.notifyConflictCopy(
                                        path: conflictPath, remoteName: remoteName,
                                        domain: domainBox.value, logger: logger
                                    )
                                    shouldFetchContent = true
                                }
                            }
                        } else {
                            newPath = try await Self.uploadUnderFreeName(
                                rclone: rclone, domainFS: domainFS, localURL: localURL,
                                requestedPath: requestedPath, progress: progress, logger: logger, run: transferRun
                            )
                            if newPath != requestedPath {
                                transferRun?.resolveDestination(path: newPath)
                                logger.info("createItem file collision resolved: \(requestedPath, privacy: .private) → \(newPath, privacy: .private)")
                            }
                        }
                    } catch {
                        await UploadFailureReporting.failed(
                            error, identifier: "\(remoteName):\(newPath)",
                            domain: domainBox.value, logger: logger
                        )
                        throw error
                    }
                    UploadFailureReporting.succeeded(
                        ["\(remoteName):\(requestedPath)", "\(remoteName):\(newPath)"],
                        remoteName: remoteName, logger: logger
                    )
                } else if mayAlreadyExist {
                    // Dataless re-import: match an existing server file, or return
                    // nil with no error so the system removes the stale placeholder.
                    let existing = try await FileProviderRetry.withReadRetry(
                        rclone: rclone, logger: logger, operation: "createItem.stat"
                    ) {
                        try await domainFS.item(requestedPath)
                    }
                    guard let existing, !existing.isDir, existing.name == filename else {
                        progress.completedUnitCount = progress.totalUnitCount
                        handler.value(nil, [], false, nil)
                        return
                    }
                    returnListed(existing)
                    return
                }

                let createdPath = newPath
                let file = try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "createItem.stat") {
                    try await Self.statFile(domainFS: domainFS, remotePath: createdPath)
                }
                let createdLeaf = domainFS.router.routing(createdPath).leaf
                let item = try Self.itemAfterUpload(
                    file: file,
                    keptContents: (!isFolder && !shouldFetchContent) ? localURL : nil,
                    remotePath: createdPath,
                    remoteName: remoteName,
                    leaf: createdLeaf,
                    logger: logger
                )
                progress.completedUnitCount = progress.totalUnitCount
                handler.value(item, [], shouldFetchContent, nil)
            } catch {
                logger.error("createItem failed: \(error)")
                handler.value(nil, [], false, Self.reportedFailure(error, run: transferRun))
            }
        }
        transferRun?.watch(progress: progress, task: task)
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Modify

    func modifyItem(
        _ item: NSFileProviderItem,
        baseVersion: NSFileProviderItemVersion,
        changedFields: NSFileProviderItemFields,
        contents newContents: URL?,
        options: NSFileProviderModifyItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void
    ) -> Progress {
        refreshPort()
        let rclone = self.rclone
        let remoteName = domain.remoteName
        let logger = self.logger
        let currentPath = Self.extractPathStatic(from: item.itemIdentifier, remoteName: remoteName)
        let newParentPath = Self.extractPathStatic(from: item.parentItemIdentifier, remoteName: remoteName)
        HotFolderStore.touch(remoteName: remoteName, container: item.parentItemIdentifier)
        let newFilename = item.filename
        let isDirectory = item.contentType?.conforms(to: .directory) ?? false
        let requestedPath = newParentPath.isEmpty ? newFilename : "\(newParentPath)/\(newFilename)"
        let isRenameOrMove = ServiceDocumentPlan.isRenameOrMove(
            changedFields: changedFields, currentPath: currentPath, requestedPath: requestedPath
        )
        let hasContentsChange = changedFields.contains(.contents)
        let contentsURL = newContents
        let mayAlreadyExist = options.contains(.mayAlreadyExist)
        let baseContentVersion = baseVersion.contentVersion
        let baseIsBeforeFirstSync = baseContentVersion == NSFileProviderItemVersion.beforeFirstSyncComponent
        let systemIdentifier = item.itemIdentifier.rawValue
        let domainBox = SendableBox(value: domain)
        let transferRun: FinderTransferRun? = if hasContentsChange {
            FinderTransferRun.upload(remote: remoteName, name: newFilename, path: requestedPath)
        } else if requestedPath != currentPath {
            FinderTransferRun.rename(remote: remoteName, from: currentPath, to: requestedPath)
        } else {
            nil
        }
        let handler = SendableBox(value: {
            (item: NSFileProviderItem?, fields: NSFileProviderItemFields, fetch: Bool, error: (any Error)?) in
            transferRun?.finishReporting(error: error, taskCancelled: Task.isCancelled)
            completionHandler(item, fields, fetch, error)
        })

        let progress = Progress(totalUnitCount: hasContentsChange ? Self.fileSizeOnDisk(contentsURL, orDefault: 1) : 1)
        let task = Task { @Sendable in
            do {
                let domainFS = try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
                try Task.checkCancellation()
                // After an in-place content update of an unknown-size file,
                // fileproviderd can compare disk against the listing's 1-byte
                // placeholder and echo our own downloaded bytes back as an
                // edit. Recognize the echo so we don't upload unchanged bytes.
                var echoRecognizer = DownloadedCopyRecognizer(contentsToUpload: hasContentsChange ? contentsURL : nil)
                let onEchoMatch: (String) -> Void = { identifier in
                    logger.info("modifyItem for \(identifier, privacy: .private): contents match the downloaded copy; nothing to upload")
                    progress.totalUnitCount = 1
                }
                let matchesDownloadedCopy: (String, URL) throws -> Bool = { id, url in
                    try Self.matchesDownloadedCopy(
                        identifier: id, contentVersion: baseContentVersion,
                        contentsAt: url, domain: remoteName, logger: logger
                    )
                }
                let read: (String) async throws -> FileItem? = { path in
                    try await FileProviderRetry.withReadRetry(
                        rclone: rclone, logger: logger, operation: "modifyItem.check"
                    ) {
                        try await domainFS.item(path)
                    }
                }

                // Returning the item as it is on the server makes the system
                // undo the local change.
                func handBackServerItem() async throws {
                    let serverItem = try await FileProviderRetry.withReadRetry(
                        rclone: rclone, logger: logger, operation: "modifyItem.revert"
                    ) {
                        try await Self.fetchItemStatic(
                            domainFS: domainFS, identifier: NSFileProviderItemIdentifier(systemIdentifier)
                        )
                    }
                    // Nothing changed in the cloud.
                    transferRun?.discard()
                    progress.completedUnitCount = progress.totalUnitCount
                    handler.value(serverItem, [], false, nil)
                }

                let lookup: ModifyItemLookup
                switch try await ServiceDocumentModifyStep.run(
                    domainFS: domainFS,
                    currentPath: currentPath,
                    requestedPath: requestedPath,
                    newFilename: newFilename,
                    isDirectory: isDirectory,
                    changedFields: changedFields,
                    isRenameOrMove: isRenameOrMove,
                    baseContentVersion: baseContentVersion,
                    echoRecognizer: &echoRecognizer,
                    read: read,
                    matchesDownloadedCopy: matchesDownloadedCopy,
                    onEchoMatch: onEchoMatch
                ) {
                case .proceed(let stepLookup):
                    lookup = stepLookup
                case .handBack(let file, let path, let leaf, let shouldFetchContent, let clearUploadFailure):
                    // Nothing changed in the cloud (echo or server-side revert).
                    transferRun?.discard()
                    if clearUploadFailure {
                        UploadFailureReporting.succeeded([systemIdentifier], remoteName: remoteName, logger: logger)
                    }
                    let serverItem = FileProviderItem(
                        from: file,
                        parentIdentifier: Self.parentIdentifier(for: path, remoteName: remoteName),
                        remoteName: remoteName,
                        leaf: leaf
                    )
                    progress.completedUnitCount = progress.totalUnitCount
                    handler.value(serverItem, [], shouldFetchContent, nil)
                    return
                case .writeContents(let request, let contents):
                    let (item, shouldFetchContent) = try await Self.writeServiceDocumentContents(
                        request, contents: contents, systemIdentifier: systemIdentifier,
                        rclone: rclone, domainFS: domainFS, domain: domainBox,
                        progress: progress, logger: logger, run: transferRun
                    )
                    progress.completedUnitCount = progress.totalUnitCount
                    handler.value(item, [], shouldFetchContent, nil)
                    return
                }
                if ModifyItemPreparation.isJunkRename(changedFields: changedFields, newFilename: newFilename) {
                    // Renamed to Mac junk: kept on this Mac, and the system
                    // asks to delete the old copy in the cloud (#236).
                    handler.value(nil, [], false, NSFileProviderError(.excludedFromSync))
                    return
                }
                if isRenameOrMove {
                    let routedRefusal = try domainFS.refusesMove(
                        from: currentPath, to: requestedPath, inParent: newParentPath)
                    if (routedRefusal ?? (FixedTopLevelPolicy.isTopLevelPath(currentPath) || newParentPath.isEmpty)),
                       try await Self.refusesAtFixedTopLevel(
                           rclone: rclone, domainFS: domainFS, path: currentPath,
                           routedRefusal: routedRefusal, operation: "modifyItem", logger: logger
                       ) {
                        // A content change can't reach this path because the
                        // root is read-only on disk and top-level folders have
                        // no contents.
                        try await handBackServerItem()
                        return
                    }
                }
                if mayAlreadyExist {
                    logger.info("modifyItem called with mayAlreadyExist for \(systemIdentifier, privacy: .private)")
                }
                let preparation = try await ModifyItemPreparation.prepare(
                    lookup: lookup,
                    systemIdentifier: systemIdentifier,
                    remoteName: remoteName,
                    currentPath: currentPath,
                    requestedPath: requestedPath,
                    newFilename: newFilename,
                    isDirectory: isDirectory,
                    isRenameOrMove: isRenameOrMove,
                    baseContentVersion: baseContentVersion,
                    baseIsBeforeFirstSync: baseIsBeforeFirstSync,
                    echoRecognizer: &echoRecognizer,
                    matchesDownloadedCopy: matchesDownloadedCopy,
                    onEchoMatch: onEchoMatch,
                    read: read
                )

                var workingPath = currentPath
                var shouldFetchContent = false
                var contentsUploadedDuringMove = false
                var didMutateCloud = false

                if let move = preparation.move {
                    let reportMoveProgress = echoRecognizer.contentsToUpload == nil
                    let onMoveProgress: @Sendable (StatsResponse) -> Void = { stats in
                        AppWaker.ping()
                        if reportMoveProgress {
                            Self.reportJobProgress(stats, on: progress)
                        }
                    }
                    let destinationPath: String
                    switch move {
                    case .folder:
                        let pendingPath = PendingFolderMoveStore.shared?.pendingDestination(
                            from: currentPath, requested: requestedPath, domain: remoteName
                        )
                        let resumingFolderMove = pendingPath != nil
                        // The scan runs before `begin` records the move, so a
                        // refused or failed scan leaves nothing pending.
                        let alreadyFinishedPath: String?
                        switch try await Self.scanFolderMove(
                            from: currentPath, to: requestedPath, resumingTo: pendingPath,
                            rclone: rclone, domainFS: domainFS, logger: logger
                        ) {
                        case .blocked(let reason):
                            Self.logBlockedFolder(reason, operation: "modifyItem", logger: logger)
                            try await handBackServerItem()
                            return
                        case .gone:
                            throw NSFileProviderError(.noSuchItem)
                        case .alreadyMoved(let finishedPath):
                            // The earlier call's job finished the move.
                            try? PendingFolderMoveStore.shared?.finish(
                                from: currentPath, requested: requestedPath, domain: remoteName
                            )
                            alreadyFinishedPath = finishedPath
                        case .proceed:
                            alreadyFinishedPath = nil
                        }
                        if let alreadyFinishedPath {
                            destinationPath = alreadyFinishedPath
                        } else if let pendingPath {
                            destinationPath = pendingPath
                        } else {
                            let resolved = try await FileProviderRetry.withReadRetry(
                                rclone: rclone, logger: logger, operation: "modifyItem.check"
                            ) {
                                try await Self.resolveDestination(
                                    domainFS: domainFS,
                                    source: currentPath, destination: requestedPath, isFolder: true
                                )
                            }
                            destinationPath = resolved.path
                            if destinationPath != requestedPath {
                                logger.info("modifyItem folder collision resolved: \(requestedPath, privacy: .private) → \(destinationPath, privacy: .private)")
                            }
                        }
                        let targetPath = destinationPath
                        if alreadyFinishedPath != nil || targetPath != currentPath {
                            didMutateCloud = true
                        }
                        if alreadyFinishedPath == nil, targetPath != currentPath {
                            let srcLoc = try domainFS.location(currentPath)
                            let dstLoc = try domainFS.location(targetPath)
                            if !resumingFolderMove {
                                // Persist before starting so a cancelled folder move
                                // resumes into our own partial destination on the next
                                // attempt instead of colliding.
                                try? PendingFolderMoveStore.shared?.begin(
                                    from: currentPath, requested: requestedPath,
                                    resolved: targetPath, domain: remoteName
                                )
                            }
                            do {
                                try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "modifyItem.move") { isRetry in
                                    // A resumed folder move may find that the job of
                                    // an interrupted call (a killed process doesn't
                                    // stop it) already finished.
                                    if isRetry || resumingFolderMove, try await Self.alreadyMoved(
                                        domainFS: domainFS,
                                        from: currentPath, to: targetPath, isDirectory: true
                                    ) {
                                        return
                                    }
                                    // rclone has no "rename a directory" RC verb —
                                    // `operations/movefile` only moves individual
                                    // files — so directory renames/moves go
                                    // through `sync/move` treating both the
                                    // current and destination paths as directory
                                    // roots (the `rclone move <src> <dst>` CLI
                                    // command's RC equivalent).
                                    try await rclone.moveDirectoryAndWait(
                                        srcFs: srcLoc.qualified,
                                        dstFs: dstLoc.qualified,
                                        immutable: true,
                                        onProgress: onMoveProgress
                                    )
                                }
                            } catch let error as RcloneError where error.isDestinationConflict {
                                try? PendingFolderMoveStore.shared?.finish(
                                    from: currentPath, requested: requestedPath, domain: remoteName
                                )
                                throw await Self.collisionError(domainFS: domainFS, path: targetPath)
                            } catch RcloneError.requestFailed(status: 404, let message) {
                                try? PendingFolderMoveStore.shared?.finish(
                                    from: currentPath, requested: requestedPath, domain: remoteName
                                )
                                throw RcloneError.requestFailed(status: 404, message: message)
                            }
                            try? PendingFolderMoveStore.shared?.finish(
                                from: currentPath, requested: requestedPath, domain: remoteName
                            )
                        }
                    case .file(let protectedSuffix):
                        var startingAfter: Int?
                        let firstNumber = CollisionName.firstNumber(
                            for: newFilename, isFolder: false, protectedSuffix: protectedSuffix
                        )
                        var movedPath: String?
                        for _ in 0..<3 {
                            let currentStartingAfter = startingAfter
                            let resolved = try await FileProviderRetry.withReadRetry(
                                rclone: rclone, logger: logger, operation: "modifyItem.check"
                            ) {
                                try await Self.resolveDestination(
                                    domainFS: domainFS,
                                    source: currentPath, destination: requestedPath,
                                    isFolder: false, startingAfter: currentStartingAfter,
                                    protectedSuffix: protectedSuffix
                                )
                            }
                            let candidatePath = resolved.path
                            if candidatePath == currentPath {
                                movedPath = candidatePath
                                break
                            }
                            let srcLoc = try domainFS.location(currentPath)
                            let dstLoc = try domainFS.location(candidatePath)
                            do {
                                try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "modifyItem.move") { isRetry in
                                    if isRetry, try await Self.alreadyMoved(
                                        domainFS: domainFS,
                                        from: currentPath, to: candidatePath, isDirectory: false
                                    ) {
                                        return
                                    }
                                    try await rclone.moveFileAndWait(
                                        srcFs: srcLoc.fs, srcRemote: srcLoc.remote,
                                        dstFs: dstLoc.fs, dstRemote: dstLoc.remote,
                                        immutable: true,
                                        onProgress: onMoveProgress
                                    )
                                }
                                movedPath = candidatePath
                                break
                            } catch let error as RcloneError where error.isDestinationConflict {
                                startingAfter = resolved.number ?? (firstNumber - 1)
                            }
                        }
                        guard let resolvedMove = movedPath else {
                            throw await Self.collisionError(domainFS: domainFS, path: requestedPath)
                        }
                        didMutateCloud = resolvedMove != currentPath
                        if resolvedMove != requestedPath {
                            logger.info("modifyItem file collision resolved: \(requestedPath, privacy: .private) → \(resolvedMove, privacy: .private)")
                        }
                        destinationPath = resolvedMove
                    case .alreadyMoved:
                        destinationPath = requestedPath
                        didMutateCloud = true
                    case .recreate(let contentsToUpload, let requestedMayBeOurs):
                        do {
                            var uploadedAtRequested = false
                            if requestedMayBeOurs {
                                do {
                                    try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "modifyItem.upload") { _ in
                                        try await ContentTransfer.upload(
                                            rclone: rclone, from: contentsToUpload, domainFS: domainFS,
                                            directory: (requestedPath as NSString).deletingLastPathComponent,
                                            filename: newFilename,
                                            progress: progress, logger: logger, immutable: true, run: transferRun
                                        )
                                    }
                                    uploadedAtRequested = true
                                } catch let error as RcloneError where error.isDestinationConflict {
                                    // Someone else's file: use a free name below.
                                }
                            }
                            if uploadedAtRequested {
                                destinationPath = requestedPath
                            } else {
                                destinationPath = try await Self.uploadUnderFreeName(
                                    rclone: rclone, domainFS: domainFS, localURL: contentsToUpload,
                                    requestedPath: requestedPath, progress: progress, logger: logger, run: transferRun
                                )
                            }
                        } catch {
                            await UploadFailureReporting.failed(
                                error, identifier: systemIdentifier,
                                domain: domainBox.value, logger: logger
                            )
                            throw error
                        }
                        if destinationPath != requestedPath {
                            logger.info("modifyItem file collision resolved: \(requestedPath, privacy: .private) → \(destinationPath, privacy: .private)")
                        }
                        contentsUploadedDuringMove = true
                        didMutateCloud = true
                    case .sourceMissing:
                        throw NSFileProviderError(.noSuchItem)
                    }
                    workingPath = destinationPath
                    transferRun?.resolveDestination(path: destinationPath)
                    try? PinStore.shared?.moved(
                        from: "\(remoteName):\(currentPath)", to: "\(remoteName):\(destinationPath)",
                        domain: remoteName)
                    try? UploadFailureStore.shared?.moved(
                        from: "\(remoteName):\(currentPath)", to: "\(remoteName):\(destinationPath)",
                        domain: remoteName)
                    try? DownloadedSizeStore.shared?.moved(
                        from: "\(remoteName):\(currentPath)", to: "\(remoteName):\(destinationPath)",
                        domain: remoteName)
                }

                if let contentsToUpload = echoRecognizer.contentsToUpload {
                    if !contentsUploadedDuringMove {
                        didMutateCloud = true
                        let uploadDir = (workingPath as NSString).deletingLastPathComponent
                        let uploadFilename = (workingPath as NSString).lastPathComponent
                        do {
                            var keepBoth = false
                            switch preparation.editDecision {
                            case .upload:
                                try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "modifyItem.upload") { _ in
                                    try await ContentTransfer.upload(
                                        rclone: rclone, from: contentsToUpload, domainFS: domainFS,
                                        directory: uploadDir, filename: uploadFilename,
                                        progress: progress, logger: logger, run: transferRun
                                    )
                                }
                            case .uploadUnlessDifferent, .keepBoth:
                                // A version mismatch still tries the original first:
                                // rclone skips an identical file (our own earlier
                                // upload whose reply was lost) and refuses a
                                // different one, which is the real conflict.
                                do {
                                    try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "modifyItem.upload") { _ in
                                        try await ContentTransfer.upload(
                                            rclone: rclone, from: contentsToUpload, domainFS: domainFS,
                                            directory: uploadDir, filename: uploadFilename,
                                            progress: progress, logger: logger, immutable: true, run: transferRun
                                        )
                                    }
                                } catch let error as RcloneError where error.isDestinationConflict {
                                    keepBoth = true
                                }
                            }

                            if keepBoth {
                                let conflictPath = try await Self.uploadConflictCopy(
                                    rclone: rclone, domainFS: domainFS, contents: contentsToUpload,
                                    directory: uploadDir, filename: uploadFilename,
                                    progress: progress, logger: logger, run: transferRun
                                )
                                transferRun?.resolveDestination(path: conflictPath)
                                await Self.notifyConflictCopy(
                                    path: conflictPath, remoteName: remoteName,
                                    domain: domainBox.value, logger: logger
                                )
                                shouldFetchContent = true
                            }
                        } catch {
                            // Under the identifier the system knows: after a
                            // rename in this same call, the new one isn't its yet.
                            await UploadFailureReporting.failed(error, identifier: systemIdentifier,
                                                                domain: domainBox.value, logger: logger)
                            throw error
                        }
                    }
                }
                // Clear upload-failure state after an upload or an echoed
                // download (e.g. a previously failed echo retrying on relaunch).
                if echoRecognizer.contentsToUpload != nil || echoRecognizer.matchedDownloadedCopy {
                    UploadFailureReporting.succeeded([systemIdentifier, "\(remoteName):\(workingPath)"],
                                                     remoteName: remoteName, logger: logger)
                }

                let newIdentifier = NSFileProviderItemIdentifier("\(remoteName):\(workingPath)")
                let modifiedPath = workingPath
                let file = try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "modifyItem.stat") {
                    try await Self.statFile(domainFS: domainFS, remotePath: modifiedPath)
                }
                let modifiedLeaf = domainFS.router.routing(modifiedPath).leaf
                let resultItem = try Self.itemAfterUpload(
                    file: file,
                    keptContents: shouldFetchContent ? nil : echoRecognizer.contentsToUpload,
                    remotePath: modifiedPath,
                    remoteName: remoteName,
                    leaf: modifiedLeaf,
                    logger: logger
                )
                // If the file changed on the server while the echoed modifyItem
                // was in flight, ask the system to fetch the newer server
                // version rather than marking the stale local bytes as current.
                if echoRecognizer.matchedDownloadedCopy, resultItem.itemVersion.contentVersion != baseContentVersion {
                    shouldFetchContent = true
                }
                // The system takes a folder returned under a new identifier as already
                // listed and empty; hand it the listing through the working set.
                let movedFolderRelisted = if isDirectory, isRenameOrMove, workingPath != currentPath {
                    await Self.relistMovedFolder(rclone: rclone, domainFS: domainFS,
                                                 from: currentPath, to: workingPath, logger: logger)
                } else {
                    false
                }
                if !didMutateCloud {
                    // Echoed download or metadata-only change: no cloud write.
                    transferRun?.discard()
                }
                progress.completedUnitCount = progress.totalUnitCount
                handler.value(resultItem, [], shouldFetchContent, nil)
                if movedFolderRelisted {
                    SyncSnapshotStore.markNewlyListed(remoteName: remoteName, containerIdentifier: newIdentifier)
                    await Self.signalWorkingSet(domain: domainBox.value, logger: logger)
                }
            } catch {
                logger.error("modifyItem failed: \(error)")
                handler.value(nil, [], false, Self.reportedFailure(error, run: transferRun))
            }
        }
        transferRun?.watch(progress: progress, task: task)
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Delete

    func deleteItem(
        identifier: NSFileProviderItemIdentifier,
        baseVersion: NSFileProviderItemVersion,
        options: NSFileProviderDeleteItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping ((any Error)?) -> Void
    ) -> Progress {
        refreshPort()
        let rclone = self.rclone
        let remoteName = domain.remoteName
        let logger = self.logger
        let remotePath = Self.extractPathStatic(from: identifier, remoteName: remoteName)
        let transferRun = FinderTransferRun.delete(remote: remoteName, path: remotePath)
        let handler = SendableBox(value: { (error: (any Error)?) in
            transferRun.finishReporting(error: error, taskCancelled: Task.isCancelled)
            completionHandler(error)
        })
        let baseContentVersion = baseVersion.contentVersion
        HotFolderStore.touchParent(remoteName: remoteName, of: identifier)

        let progress = Progress(totalUnitCount: 1)
        let task = Task { @Sendable in
            do {
                let domainFS = try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
                try Task.checkCancellation()
                let routedRefusal = try domainFS.refusesWrite(at: remotePath)
                if (routedRefusal ?? FixedTopLevelPolicy.isTopLevelPath(remotePath)), try await Self.refusesAtFixedTopLevel(
                    rclone: rclone, domainFS: domainFS, path: remotePath,
                    routedRefusal: routedRefusal, operation: "deleteItem", logger: logger
                ) {
                    // Reject so rclone never purges; the read-only root prevents
                    // local unlinks since the system doesn't restore the folder.
                    throw NSFileProviderError(.deletionRejected)
                }
                // Made once, outside `withWriteRetry`: it remembers a clean
                // folder scan across the call's retries.
                let serviceDocuments = ServiceDocumentDeletion(
                    onBlocked: { Self.logBlockedFolder($0, operation: "deleteItem", logger: logger) },
                    scanOnce: FolderScanOnce()
                )
                do {
                    try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "deleteItem") { _ in
                        // `deleteItem` only gets an identifier — a path — not the
                        // `NSFileProviderItem`, so directory-ness comes from
                        // `operations/stat` (`domainFS.item`) right before
                        // deleting: a missing path returns `nil` (already
                        // deleted remotely, which counts as success), folders
                        // go through `operations/purge` as a job, and files go
                        // through `operations/deletefile`. `DeleteGate` first
                        // rejects the delete when the server changed since
                        // `baseVersion`.
                        try await DeleteGate.run(
                            domainFS: domainFS,
                            path: remotePath,
                            baseContentVersion: baseContentVersion,
                            snapshot: {
                                SyncSnapshotStore.records(remoteName: remoteName, containerIdentifier: identifier)
                            },
                            serviceDocuments: serviceDocuments,
                            deleteFile: { loc in try await Self.deleteFile(rclone: rclone, at: loc) },
                            purge: { loc in
                                try await rclone.purgeAndWait(fs: loc.fs, remote: loc.remote) { stats in
                                    AppWaker.ping()
                                    Self.reportJobProgress(stats, on: progress)
                                }
                            }
                        )
                    }
                } catch RcloneError.requestFailed(status: 404, _) {
                    // The item vanished between the lookup and the delete call.
                } catch let rejected as DeleteRejected {
                    // Hand back the server's version: without it the system
                    // keeps the delete pending and retries it, and the item
                    // stays gone from Finder (#307).
                    logger.error("deleteItem rejected: \(remotePath, privacy: .private)")
                    handler.value(Self.rejectedDeletion(of: rejected.item, domainFS: domainFS))
                    return
                }
                try? PinStore.shared?.removed(identifier.rawValue, domain: remoteName)
                try? UploadFailureStore.shared?.removed(identifier.rawValue, domain: remoteName)
                try? DownloadedSizeStore.shared?.removed(identifier.rawValue, domain: remoteName)
                progress.completedUnitCount = progress.totalUnitCount
                handler.value(nil)
            } catch DomainFSRefusal.fixedTopLevel {
                logger.error("deleteItem refused at fixed top level: \(remotePath, privacy: .private)")
                handler.value(NSFileProviderError(.deletionRejected))
            } catch {
                logger.error("deleteItem failed: \(error)")
                handler.value(Self.reportedFailure(error, run: transferRun))
            }
        }
        transferRun.watch(progress: progress, task: task)
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: - Error Mapping

    /// Maps an operation error for the system and records its final state in
    /// the Finder ledger.
    private static func reportedFailure(_ error: Error, run: FinderTransferRun?) -> Error {
        let mapped = mapToFileProviderError(error)
        run?.finishReporting(error: error, providerError: mapped, taskCancelled: Task.isCancelled)
        return mapped
    }

    static func mapToFileProviderError(_ error: Error) -> Error {
        if error is CancellationError {
            return CocoaError(.userCancelled)
        }
        if error is RcloneJobLostError {
            return NSFileProviderError(.serverUnreachable)
        }
        if let refusal = error as? DomainFSRefusal {
            switch refusal {
            case .fixedTopLevel:
                return NSFileProviderError(.excludedFromSync)
            case .unknownFolder:
                return NSFileProviderError(.noSuchItem)
            case .membersUnavailable:
                return NSFileProviderError(.serverUnreachable)
            }
        }
        guard let rcloneError = error as? RcloneError else { return error }
        switch rcloneError {
        case .requestFailed(status: 404, _):
            return NSFileProviderError(.noSuchItem)
        case .requestFailed(status: 409, _):
            return NSFileProviderError(.filenameCollision)
        case .requestFailed(status: 403, _):
            return NSFileProviderError(.notAuthenticated)
        case .serverNotRunning:
            return NSFileProviderError(.serverUnreachable)
        case .requestFailed, .invalidResponse, .decodingError:
            return NSFileProviderError(.serverUnreachable)
        }
    }

    // MARK: - Static Helpers (Sendable-safe)

    /// Whether to refuse a top-level change on a remote with fixed top-level
    /// entries, checked before any rclone write: deleting a top-level folder
    /// can purge its entire backing storage, and renaming, moving, or creating
    /// at the root fails with a misleading 404.
    private static func refusesAtFixedTopLevel(
        rclone: RcloneClient,
        domainFS: DomainFS,
        path: String,
        routedRefusal: Bool?,
        operation: String,
        logger: Logger
    ) async throws -> Bool {
        let fixedTopLevel: Bool
        if let routedRefusal {
            fixedTopLevel = routedRefusal
        } else {
            let fs = try domainFS.location("").fs
            fixedTopLevel = try await FileProviderRetry.withReadRetry(
                rclone: rclone, logger: logger, operation: "\(operation).fixedTopLevelCheck"
            ) {
                try await rclone.hasFixedTopLevel(fs: fs)
            }
        }
        if fixedTopLevel {
            logger.info("Refused \(operation, privacy: .public) at fixed top level: \(path, privacy: .private)")
        }
        return fixedTopLevel
    }

    static func fetchItemStatic(
        domainFS: DomainFS,
        identifier: NSFileProviderItemIdentifier
    ) async throws -> FileProviderItem {
        let remoteName = domainFS.remoteName
        let remotePath = extractPathStatic(from: identifier, remoteName: remoteName)
        let file = try await statFile(domainFS: domainFS, remotePath: remotePath)
        let leaf = domainFS.router.routing(remotePath).leaf

        return FileProviderItem(
            from: file,
            parentIdentifier: parentIdentifier(for: remotePath, remoteName: remoteName),
            remoteName: remoteName,
            leaf: leaf
        )
    }

    static func statFile(domainFS: DomainFS, remotePath: String) async throws -> FileItem {
        let filename = (remotePath as NSString).lastPathComponent

        // One `operations/stat`, not a listing of the parent: the system
        // asks for items one at a time (metadata refreshes, every download,
        // upload and thumbnail), and listing a folder of thousands of
        // items for each one took seconds apiece. The name check keeps the
        // old exact-match rule on services that match names loosely.
        guard let file = try await domainFS.item(remotePath),
              file.name == filename else {
            throw NSFileProviderError(.noSuchItem)
        }
        return file
    }

    /// Returns true when `url` matches the bytes recorded for `identifier` at
    /// `contentVersion`, meaning `fileproviderd` echoed our own download back
    /// after an in-place content update. Store or hashing errors log a warning
    /// and return false so the caller uploads as usual; task cancellation is
    /// rethrown.
    private static func matchesDownloadedCopy(
        identifier: String,
        contentVersion: Data,
        contentsAt url: URL,
        domain: String,
        logger: Logger
    ) throws -> Bool {
        guard let store = DownloadedSizeStore.shared else { return false }
        do {
            return try store.matches(identifier, contentVersion: contentVersion, contentsAt: url, domain: domain)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.warning("Failed to check downloaded copy for \(identifier, privacy: .private): \(error)")
            return false
        }
    }

    /// Builds the item returned after `createItem` or `modifyItem`. When the
    /// system keeps the uploaded bytes (`keptContents != nil`) and the cloud
    /// lists the file with an unknown size, sizes the item from disk and
    /// records its size and SHA-256 digest so later listings agree with disk
    /// and echoed downloads aren't re-uploaded.
    static func itemAfterUpload(
        file: FileItem,
        keptContents: URL?,
        remotePath: String,
        remoteName: String,
        leaf: MemberLeaf,
        logger: Logger
    ) throws -> FileProviderItem {
        if let keptContents, !file.isDir, ItemSize.knownSize(listed: file.size) == nil {
            return try itemForLocalContents(
                file: file,
                localURL: keptContents,
                remotePath: remotePath,
                remoteName: remoteName,
                leaf: leaf,
                logger: logger
            )
        }
        return FileProviderItem(
            from: file,
            parentIdentifier: parentIdentifier(for: remotePath, remoteName: remoteName),
            remoteName: remoteName,
            leaf: leaf
        )
    }

    /// Builds an item sized from the local file handed over or kept after an
    /// upload, and for unknown listed sizes records both the byte count and
    /// SHA-256 digest under the item's content version so later listings agree
    /// with disk and `modifyItem` recognizes echoed downloads.
    private static func itemForLocalContents(
        file: FileItem,
        localURL: URL,
        remotePath: String,
        remoteName: String,
        leaf: MemberLeaf,
        logger: Logger
    ) throws -> FileProviderItem {
        let size = try ItemSize.onDisk(localURL)
        let item = FileProviderItem(
            from: file,
            parentIdentifier: parentIdentifier(for: remotePath, remoteName: remoteName),
            remoteName: remoteName,
            leaf: leaf,
            downloadedSize: size
        )
        if !file.isDir, ItemSize.knownSize(listed: file.size) == nil {
            do {
                try DownloadedSizeStore.shared?.record(
                    item.itemIdentifier.rawValue,
                    contentVersion: item.itemVersion.contentVersion,
                    contentsAt: localURL,
                    domain: remoteName
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logger.warning("Failed to record downloaded size for \(item.itemIdentifier.rawValue, privacy: .private): \(error)")
            }
        }
        return item
    }

    /// The error that makes the system restore `item` after a refused delete,
    /// and stop asking: a bare `.deletionRejected` is retried forever.
    static func rejectedDeletion(of file: FileItem, domainFS: DomainFS) -> Error {
        let item = FileProviderItem(
            from: file,
            parentIdentifier: parentIdentifier(for: file.path, remoteName: domainFS.remoteName),
            remoteName: domainFS.remoteName,
            leaf: domainFS.router.routing(file.path).leaf
        )
        return NSError.fileProviderErrorForRejectedDeletion(of: item)
    }

    static func parentIdentifier(for path: String, remoteName: String) -> NSFileProviderItemIdentifier {
        let parentPath = (path as NSString).deletingLastPathComponent
        return parentPath.isEmpty
            ? .rootContainer
            : NSFileProviderItemIdentifier("\(remoteName):\(parentPath)")
    }

    private static func collisionError(
        for existing: FileItem,
        path: String,
        domainFS: DomainFS
    ) -> NSError {
        let remoteName = domainFS.remoteName
        let leaf = domainFS.router.routing(path).leaf
        let item = FileProviderItem(
            from: existing,
            parentIdentifier: parentIdentifier(for: path, remoteName: remoteName),
            remoteName: remoteName,
            leaf: leaf
        )
        return NSError.fileProviderErrorForCollision(with: item)
    }

    private static func collisionError(domainFS: DomainFS, path: String) async -> Error {
        if let existing = try? await domainFS.item(path) {
            return collisionError(for: existing, path: path, domainFS: domainFS)
        }
        return NSFileProviderError(.filenameCollision)
    }

    private static let maxCollisionCandidates = 19

    /// Returns `destination` when it is free, or the first free Finder-style
    /// alternative (`"report 2.pdf"`, `"Folder 2"`, …) across up to 19
    /// candidate numbers starting from `CollisionName.firstNumber`.
    ///
    /// With `startingAfter == nil` it checks `destination` itself first and
    /// returns `(destination, nil)` when free. With `startingAfter` set (a 409
    /// race round) it skips `destination` and tries candidates from
    /// `max(firstNumber, startingAfter + 1)`. If every candidate is occupied,
    /// falls back to throwing the collision error for `destination`.
    private static func resolveDestination(
        domainFS: DomainFS,
        source: String?,
        destination: String,
        isFolder: Bool,
        startingAfter: Int? = nil,
        protectedSuffix: String? = nil
    ) async throws -> (path: String, number: Int?) {
        let parentPath = (destination as NSString).deletingLastPathComponent
        let requestedName = (destination as NSString).lastPathComponent
        var collidingAtRequested: FileItem?

        if startingAfter == nil {
            if let source, DestinationCheck.isCaseOnlyRename(from: source, to: destination) {
                // On case-insensitive backends `operations/stat` of the new case
                // returns the source itself, so list the parent and collide only on
                // an exact filename match (case-sensitive backends with both names).
                let entries = try await domainFS.list(parentPath)
                collidingAtRequested = entries.first(where: { $0.name == requestedName })
            } else {
                collidingAtRequested = try await domainFS.item(destination)
            }
            if collidingAtRequested == nil {
                return (destination, nil)
            }
        }

        let firstNumber = CollisionName.firstNumber(
            for: requestedName, isFolder: isFolder, protectedSuffix: protectedSuffix
        )
        let start = if let startingAfter {
            max(firstNumber, startingAfter + 1)
        } else {
            firstNumber
        }

        for number in start ..< (start + maxCollisionCandidates) {
            let candidateName = CollisionName.candidate(
                for: requestedName, number: number, isFolder: isFolder, protectedSuffix: protectedSuffix
            )
            let candidatePath = parentPath.isEmpty ? candidateName : "\(parentPath)/\(candidateName)"
            if candidatePath == source {
                return (candidatePath, number)
            }
            if try await domainFS.item(candidatePath) == nil {
                return (candidatePath, number)
            }
        }

        if let collidingAtRequested {
            throw collisionError(for: collidingAtRequested, path: destination, domainFS: domainFS)
        }
        throw await collisionError(domainFS: domainFS, path: destination)
    }

    static func uploadUnderFreeName(
        rclone: RcloneClient,
        domainFS: DomainFS,
        localURL: URL,
        requestedPath: String,
        skipRequested: Bool = false,
        progress: Progress,
        logger: Logger,
        run: FinderTransferRun?
    ) async throws -> String {
        let parentPath = (requestedPath as NSString).deletingLastPathComponent
        let filename = (requestedPath as NSString).lastPathComponent
        let firstNumber = CollisionName.firstNumber(for: filename, isFolder: false)
        var startingAfter: Int? = skipRequested ? (firstNumber - 1) : nil

        for _ in 0..<3 {
            let currentStartingAfter = startingAfter
            let resolved = try await FileProviderRetry.withReadRetry(
                rclone: rclone, logger: logger, operation: "createItem.check"
            ) {
                try await Self.resolveDestination(
                    domainFS: domainFS,
                    source: nil, destination: requestedPath,
                    isFolder: false, startingAfter: currentStartingAfter
                )
            }
            let chosenPath = resolved.path
            let uploadFilename = (chosenPath as NSString).lastPathComponent
            do {
                // `immutable: true` closes most of the check-to-upload
                // race and skips an identical retry of our own upload.
                try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "createItem.upload") { _ in
                    try await ContentTransfer.upload(
                        rclone: rclone, from: localURL, domainFS: domainFS,
                        directory: parentPath, filename: uploadFilename,
                        progress: progress, logger: logger, immutable: true, run: run
                    )
                }
                return chosenPath
            } catch let error as RcloneError where error.isDestinationConflict {
                startingAfter = resolved.number ?? (firstNumber - 1)
            }
        }
        throw await Self.collisionError(domainFS: domainFS, path: requestedPath)
    }

    private static let maxConflictCopyAttempts = 20

    static func uploadConflictCopy(
        rclone: RcloneClient,
        domainFS: DomainFS,
        contents localURL: URL,
        directory: String,
        filename: String,
        progress: Progress,
        logger: Logger,
        run: FinderTransferRun?
    ) async throws -> String {
        let now = Date()
        for number in 1...maxConflictCopyAttempts {
            let conflictName = ConflictCopyName.make(for: filename, date: now, number: number)
            do {
                // `immutable: true` makes retries safe: an earlier attempt that
                // already uploaded these bytes is treated as done.
                try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "conflictCopy.upload") { _ in
                    try await ContentTransfer.upload(
                        rclone: rclone, from: localURL, domainFS: domainFS,
                        directory: directory, filename: conflictName,
                        progress: progress, logger: logger, immutable: true, run: run
                    )
                }
                return directory.isEmpty ? conflictName : "\(directory)/\(conflictName)"
            } catch let error as RcloneError where error.isDestinationConflict {
                continue
            }
        }
        // A 409 here would map to `.filenameCollision` and make the system
        // rename the original item; 503 records an upload failure and retries.
        throw RcloneError.requestFailed(status: 503, message: "no free conflict-copy name")
    }

    static func notifyConflictCopy(
        path: String,
        remoteName: String,
        domain: NSFileProviderDomain,
        logger: Logger
    ) async {
        // WorkingSetEnumerator reports immediately only items in PinStore's
        // change log; signalling alone is a no-op during the hot-scan cooldown.
        try? PinStore.shared?.markChanged(["\(remoteName):\(path)"], domain: remoteName)
        await signalWorkingSet(domain: domain, logger: logger)
    }

    /// Lists a moved folder at its new path and hands it to the snapshot
    /// store (see `SyncSnapshotStore.folderMoved`). False if the listing
    /// failed; the move itself has succeeded either way.
    private static func relistMovedFolder(
        rclone: RcloneClient, domainFS: DomainFS, from oldPath: String, to newPath: String, logger: Logger
    ) async -> Bool {
        let remoteName = domainFS.remoteName
        do {
            let (listing, leaf) = try await FileProviderRetry.withReadRetry(
                rclone: rclone, logger: logger, operation: "modifyItem.relist", maxAttempts: 2
            ) {
                try await domainFS.listWithLeaf(newPath)
            }
            SyncSnapshotStore.folderMoved(
                remoteName: remoteName,
                from: NSFileProviderItemIdentifier("\(remoteName):\(oldPath)"),
                to: NSFileProviderItemIdentifier("\(remoteName):\(newPath)"),
                listing: listing,
                leaf: leaf
            )
            return true
        } catch {
            logger.info("modifyItem.relist failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private static func signalWorkingSet(domain: NSFileProviderDomain, logger: Logger) async {
        guard let manager = NSFileProviderManager(for: domain) else { return }
        do {
            try await manager.signalEnumerator(for: .workingSet)
        } catch {
            let ns = error as NSError
            logger.error("signalEnumerator(workingSet) failed: \(ns.domain, privacy: .public) \(ns.code, privacy: .public)")
        }
    }

    /// Inverse of `FileProviderItem`'s identifier construction — see the
    /// contract documented on `FileProviderItem`. `.rootContainer` must be
    /// special-cased to `""` since its raw value
    /// (`NSFileProviderRootContainerItemIdentifier`) never carries the
    /// `"<remoteName>:"` prefix; without this, any path built from a
    /// root-relative parent identifier (e.g. creating a new top-level item)
    /// would be silently prefixed with that literal system string instead
    /// of resolving to the remote root.
    static func extractPathStatic(from identifier: NSFileProviderItemIdentifier, remoteName: String) -> String {
        if identifier == .rootContainer { return "" }
        let raw = identifier.rawValue
        let prefix = "\(remoteName):"
        if raw.hasPrefix(prefix) {
            return String(raw.dropFirst(prefix.count))
        }
        return raw
    }

    /// Best-effort file size lookup for wiring real `Progress.totalUnitCount`
    /// values into upload paths. Falls back to `orDefault` (never `0`, so
    /// `Progress` still reports meaningful, non-degenerate completion) when
    /// the URL is `nil`, unreadable or empty.
    private static func fileSizeOnDisk(_ url: URL?, orDefault: Int64) -> Int64 {
        guard let url, let size = try? ItemSize.onDisk(url), size > 0 else { return orDefault }
        return size
    }

    /// Advances `progress` from a move or purge job's file counts without
    /// knowing the total up front: `totalUnitCount` is raised first so
    /// `completedUnitCount` never exceeds it, and neither count decreases.
    private static func reportJobProgress(_ stats: StatsResponse, on progress: Progress) {
        let done = Int64(stats.transfers + (stats.renames ?? 0) + stats.deletes)
        progress.totalUnitCount = max(progress.totalUnitCount, done + 1)
        progress.completedUnitCount = max(progress.completedUnitCount, done)
    }

    /// True on a move retry when an earlier attempt already finished moving
    /// `sourcePath` to `destinationPath`.
    static func alreadyMoved(
        domainFS: DomainFS,
        from sourcePath: String,
        to destinationPath: String,
        isDirectory: Bool
    ) async throws -> Bool {
        try await domainFS.alreadyMoved(from: sourcePath, to: destinationPath, isDirectory: isDirectory)
    }
}

// MARK: - Finder actions

extension FileProviderExtension: NSFileProviderCustomAction {
    func performAction(
        identifier actionIdentifier: NSFileProviderExtensionActionIdentifier,
        onItemsWithIdentifiers itemIdentifiers: [NSFileProviderItemIdentifier],
        completionHandler: @escaping ((any Error)?) -> Void
    ) -> Progress {
        let rclone = self.rclone
        let remoteName = self.domain.remoteName
        let logger = self.logger
        if ShareLinkAction.handles(actionIdentifier) {
            refreshPort()
            return runAction(actionIdentifier, completionHandler) {
                try await ShareLinkAction.perform(items: itemIdentifiers, remoteName: remoteName,
                                                  rclone: rclone, logger: logger)
            }
        }
        if OpenServiceDocumentAction.handles(actionIdentifier) {
            refreshPort()
            return runAction(actionIdentifier, completionHandler) {
                try await OpenServiceDocumentAction.perform(items: itemIdentifiers, remoteName: remoteName,
                                                            rclone: rclone, logger: logger)
            }
        }
        if ExportDocumentAction.handles(actionIdentifier) {
            return runAction(actionIdentifier, completionHandler) {
                try ExportDocumentAction.perform(items: itemIdentifiers, remoteName: remoteName)
            }
        }
        guard KeepDownloadedAction.handles(actionIdentifier) else {
            completionHandler(CocoaError(.featureUnsupported))
            return Progress(totalUnitCount: 1)
        }
        // NSFileProviderDomain isn't Sendable; it is only read here.
        let sendableDomain = SendableBox(value: self.domain)
        return runAction(actionIdentifier, completionHandler) {
            try await KeepDownloadedAction.perform(actionIdentifier, items: itemIdentifiers,
                                                   domain: sendableDomain.value, logger: logger)
        }
    }

    /// Runs one Finder action's work in a task that cancels with the returned
    /// progress and reports its outcome to `completionHandler`.
    private func runAction(
        _ action: NSFileProviderExtensionActionIdentifier,
        _ completionHandler: @escaping ((any Error)?) -> Void,
        work: @escaping @Sendable () async throws -> Void
    ) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        let logger = self.logger
        let handler = SendableBox(value: completionHandler)
        let task = Task { @Sendable in
            do {
                try await work()
                progress.completedUnitCount = 1
                handler.value(nil)
            } catch is CancellationError {
                handler.value(CocoaError(.userCancelled))
            } catch {
                logger.error("\(action.rawValue, privacy: .public) failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
                handler.value(error)
            }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }
}
