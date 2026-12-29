import FileProvider
import RcloneKit
import os

/// `ServiceDocumentWriter` over rclone, for one `modifyItem` call: the
/// user's file at `contents` goes where the document was.
struct FinderServiceDocumentWriter: ServiceDocumentWriter {
    let rclone: RcloneClient
    let domainFS: DomainFS
    let contents: URL
    /// The identifier the system knows the item under.
    let systemIdentifier: String
    let domain: SendableBox<NSFileProviderDomain>
    let progress: Progress
    let logger: Logger
    let run: FinderTransferRun?

    private var remoteName: String { domainFS.remoteName }

    private func identifier(_ path: String) -> String { "\(remoteName):\(path)" }

    func retrying(_ operation: String, _ body: @Sendable (_ isRetry: Bool) async throws -> Void) async throws {
        try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: operation, body)
    }

    func holdsServiceDocument(at path: String) async throws -> Bool {
        guard let file = try await domainFS.item(path) else { return false }
        return domainFS.router.routing(path).leaf.isServiceDocument(file)
    }

    func trashDocument(at path: String) async throws {
        try await FileProviderExtension.deleteFile(rclone: rclone, at: ServiceDocumentRemoval.trashLocation(domainFS: domainFS, path: path))
    }

    func forgetDownloadedCopies(at paths: [String]) {
        try? DownloadedSizeStore.shared?.removed(paths.map(identifier), domain: remoteName)
    }

    func upload(to path: String) async throws {
        try await FileProviderRetry.withWriteRetry(rclone: rclone, logger: logger, operation: "modifyItem.upload") { _ in
            try await ContentTransfer.upload(
                rclone: rclone, from: contents, domainFS: domainFS,
                directory: (path as NSString).deletingLastPathComponent,
                filename: (path as NSString).lastPathComponent,
                progress: progress, logger: logger, immutable: true, run: run
            )
        }
    }

    func uploadUnderFreeName(requestedPath: String, skipRequested: Bool) async throws -> String {
        try await FileProviderExtension.uploadUnderFreeName(
            rclone: rclone, domainFS: domainFS, localURL: contents,
            requestedPath: requestedPath, skipRequested: skipRequested,
            progress: progress, logger: logger, run: run
        )
    }

    func uploadConflictCopy(beside path: String) async throws -> String {
        try await FileProviderExtension.uploadConflictCopy(
            rclone: rclone, domainFS: domainFS, contents: contents,
            directory: (path as NSString).deletingLastPathComponent,
            filename: (path as NSString).lastPathComponent,
            progress: progress, logger: logger, run: run
        )
    }

    func announceNewFile(at path: String) async {
        await FileProviderExtension.notifyConflictCopy(
            path: path, remoteName: remoteName, domain: domain.value, logger: logger)
    }

    func moveBookkeeping(from oldPath: String, to newPath: String) {
        try? PinStore.shared?.moved(from: identifier(oldPath), to: identifier(newPath), domain: remoteName)
    }

    func uploadFailed(_ error: Error) async {
        await UploadFailureReporting.failed(error, identifier: systemIdentifier, domain: domain.value, logger: logger)
    }

    func uploadSucceeded(at paths: [String]) {
        UploadFailureReporting.succeeded(
            paths.map(identifier), remoteName: remoteName, logger: logger)
    }
}

extension FileProviderExtension {
    /// The one call that deletes a file in the cloud: `DeleteGate` for every
    /// file, and Replace for a service document.
    static func deleteFile(rclone: RcloneClient, at location: MemberLocation) async throws {
        try await rclone.deleteFile(fs: location.fs, remote: location.remote)
    }

    /// Writes the user's file over a service document (`ServiceDocumentReplace`)
    /// and returns the item the system should keep, with whether it should
    /// fetch that item's contents.
    static func writeServiceDocumentContents(
        _ request: ServiceDocumentReplace.Request,
        contents: URL,
        systemIdentifier: String,
        rclone: RcloneClient,
        domainFS: DomainFS,
        domain: SendableBox<NSFileProviderDomain>,
        progress: Progress,
        logger: Logger,
        run: FinderTransferRun?
    ) async throws -> (item: FileProviderItem, shouldFetchContent: Bool) {
        let writer = FinderServiceDocumentWriter(
            rclone: rclone, domainFS: domainFS, contents: contents, systemIdentifier: systemIdentifier,
            domain: domain, progress: progress, logger: logger, run: run)
        let outcome = try await ServiceDocumentReplace.run(request, writer: writer)
        let file = try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "modifyItem.stat") {
            try await statFile(domainFS: domainFS, remotePath: outcome.path)
        }
        let item = try itemAfterUpload(
            file: file,
            keptContents: outcome.shouldFetchContent ? nil : contents,
            remotePath: outcome.path,
            remoteName: domainFS.remoteName,
            leaf: domainFS.router.routing(outcome.path).leaf,
            logger: logger
        )
        return (item, outcome.shouldFetchContent)
    }

    /// Why a delete or a move of a folder was refused.
    static func logBlockedFolder(_ reason: ServiceDocumentScan.Reason, operation: String, logger: Logger) {
        switch reason {
        case .holdsDocument:
            logger.info("\(operation, privacy: .public): folder holds service documents; refused")
        case .tooLarge:
            logger.info("\(operation, privacy: .public): folder too large to check for service documents; refused")
        case .unreadable:
            logger.info("\(operation, privacy: .public): folder couldn't be read to check for service documents; refused")
        }
    }

    /// `ServiceDocumentScan.checkFolderMove` with the extension's retry loops.
    static func scanFolderMove(
        from currentPath: String,
        to requestedPath: String,
        resumingTo pendingPath: String?,
        rclone: RcloneClient,
        domainFS: DomainFS,
        logger: Logger
    ) async throws -> ServiceDocumentScan.MoveVerdict {
        try await ServiceDocumentScan.checkFolderMove(
            from: currentPath, to: requestedPath, resumingTo: pendingPath, domainFS: domainFS,
            finished: { pendingPath in
                try await FileProviderRetry.withReadRetry(
                    rclone: rclone, logger: logger, operation: "modifyItem.resumeCheck"
                ) {
                    try await alreadyMoved(domainFS: domainFS, from: currentPath, to: pendingPath, isDirectory: true)
                }
            },
            retryingScan: { scan in
                try await FileProviderRetry.withWriteRetry(
                    rclone: rclone, logger: logger, operation: "modifyItem.scan"
                ) { _ in try await scan() }
            }
        )
    }
}
