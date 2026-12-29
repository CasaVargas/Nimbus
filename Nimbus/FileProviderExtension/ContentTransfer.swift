import Foundation
import RcloneKit
import os

/// How file contents travel between Finder and a cloud.
///
/// The fast way is direct: the file is staged in the app group container
/// (`TransferStaging`) and the rclone daemon copies it itself. An upload's
/// size is then known up front, so a cloud without streaming uploads
/// (OneDrive) receives it straight away instead of after rclone has spooled
/// the stream to a second temporary file; a large download arrives over
/// several connections; and no part of the file is held in this process's
/// memory.
///
/// The other way pushes the bytes through the daemon's HTTP API
/// (`downloadFile` / `uploadFile`). It needs nothing but the network, so it
/// stays as the fallback for a daemon that can't reach the staging folder.
enum ContentTransfer {
    /// Set once a probe file has made the round trip through the daemon.
    /// A failed probe isn't remembered: the daemon may just not be up yet,
    /// and asking again costs the next transfer one small request.
    private static let directConfirmed = OSAllocatedUnfairLock(initialState: false)

    // MARK: Download

    /// Fetches `remotePath` into `destination`, replacing anything there.
    /// `isLinkExport`: the item is a link export (`DownloadFallback`).
    static func download(
        rclone: RcloneClient,
        domainFS: DomainFS,
        remotePath: String,
        isLinkExport: Bool,
        to destination: URL,
        progress: Progress? = nil,
        logger: Logger
    ) async throws {
        let (loc, appendedLinkFormat) = try domainFS.downloadLocation(remotePath)
        guard let container = await stagingContainer(rclone: rclone, logger: logger) else {
            switch DownloadFallback.decision(fs: loc.fs, isLinkExport: isLinkExport, appendedLinkFormat: appendedLinkFormat) {
            case .download(let fs):
                try await rclone.downloadFile(fs: fs, remote: loc.remote, to: destination)
            case .refuse:
                throw CocoaError(.featureUnsupported)
            }
            return
        }
        let folder = try TransferStaging.makeFolder(in: container)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = TransferStaging.stagedName(for: (remotePath as NSString).lastPathComponent)

        try await rclone.copyFileAndWait(
            srcFs: loc.fs, srcRemote: loc.remote,
            dstFs: stagingFs(in: container), dstRemote: stagedRemote(name, in: folder)
        ) { bytes in
            AppWaker.ping()
            if let progress { report(bytes, on: progress) }
        }

        // Out of the shared folder and into our own container, where the
        // system has always picked downloads up. Same volume: a rename.
        // (A domain on an external drive: a copy onto that drive.)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: folder.appendingPathComponent(name), to: destination)
    }

    // MARK: Upload

    /// Sends the file at `localURL` to `directory/filename` on the remote.
    ///
    /// When `immutable` is `true`, refuses to overwrite a differing destination
    /// file (throwing 409 / `RcloneError.isDestinationConflict`).
    ///
    /// The upload is marked as running (`UploadsInProgress`) while it runs, so
    /// the app won't switch Finder modes in the middle of it (#269).
    ///
    /// `run` is told how the file went up, so Transfers can say which check
    /// rclone ran on it (#396).
    static func upload(
        rclone: RcloneClient,
        from localURL: URL,
        domainFS: DomainFS,
        directory: String,
        filename: String,
        progress: Progress,
        logger: Logger,
        immutable: Bool = false,
        run: FinderTransferRun?
    ) async throws {
        let destination = directory.isEmpty ? filename : "\(directory)/\(filename)"
        let copiedTo = try await UploadsInProgress.marking(
            identifier: "\(domainFS.remoteName):\(destination)", domain: domainFS.remoteName,
            in: AppGroup.containerURL
        ) {
            try await send(rclone: rclone, from: localURL, domainFS: domainFS, destination: destination,
                           filename: filename, progress: progress, logger: logger, immutable: immutable)
        }
        run?.uploaded(copiedTo: copiedTo)
    }

    /// Returns the fs rclone copied the file to, or nil when the bytes went
    /// through the HTTP API instead: that way rclone never sees the original
    /// file, so Nimbus doesn't claim it was compared.
    private static func send(
        rclone: RcloneClient,
        from localURL: URL,
        domainFS: DomainFS,
        destination: String,
        filename: String,
        progress: Progress,
        logger: Logger,
        immutable: Bool
    ) async throws -> String? {
        let loc = try domainFS.location(destination)
        guard let container = await stagingContainer(rclone: rclone, logger: logger) else {
            if immutable {
                // `operations/uploadfile` doesn't support rclone's Immutable
                // option, so check first. Accepted limit on this fallback
                // path: a retry after an ambiguous failure finds its own
                // upload and throws 409.
                if try await rclone.item(fs: loc.fs, remote: loc.remote) != nil {
                    throw RcloneError.requestFailed(status: 409, message: "immutable file modified")
                }
            }
            let uploadDir = (loc.remote as NSString).deletingLastPathComponent
            let uploadName = (loc.remote as NSString).lastPathComponent
            try await rclone.uploadFile(from: localURL, fs: loc.fs, remote: uploadDir, filename: uploadName)
            return nil
        }
        let folder = try TransferStaging.makeFolder(in: container)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = TransferStaging.stagedName(for: filename)

        // The daemon can't open the system's staging file where it is. On
        // APFS this copy is a clone: nothing is read or written, and the
        // file takes no extra space.
        try FileManager.default.copyItem(at: localURL, to: folder.appendingPathComponent(name))

        try await rclone.copyFileAndWait(
            srcFs: stagingFs(in: container), srcRemote: stagedRemote(name, in: folder),
            dstFs: loc.fs, dstRemote: loc.remote,
            immutable: immutable
        ) { bytes in
            AppWaker.ping()
            report(bytes, on: progress)
            // rclone only reads here, so nothing else tells the sweep that
            // a day-long upload is still alive.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        }
        return loc.fs
    }

    // MARK: Direct path

    /// The app group container, if the daemon can exchange files with this
    /// process through it.
    private static func stagingContainer(rclone: RcloneClient, logger: Logger) async -> URL? {
        guard let container = AppGroup.containerURL else { return nil }
        if directConfirmed.withLock({ $0 }) { return container }
        guard await probe(rclone: rclone, container: container, logger: logger) else { return nil }
        directConfirmed.withLock { $0 = true }
        return container
    }

    /// Has the daemon copy a file this process wrote, then reads the copy
    /// back: both sides can read what the other writes.
    private static func probe(rclone: RcloneClient, container: URL, logger: Logger) async -> Bool {
        do {
            let folder = try TransferStaging.makeFolder(in: container)
            defer { try? FileManager.default.removeItem(at: folder) }
            let token = Data(UUID().uuidString.utf8)
            try token.write(to: folder.appendingPathComponent("probe"))
            let fs = stagingFs(in: container)
            try await rclone.copyFile(
                srcFs: fs, srcRemote: stagedRemote("probe", in: folder),
                dstFs: fs, dstRemote: stagedRemote("echo", in: folder)
            )
            return try Data(contentsOf: folder.appendingPathComponent("echo")) == token
        } catch {
            logger.info("Direct transfers unavailable, using HTTP: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// What rclone is given as the local side of a copy: always the staging
    /// root, with the transfer's folder in the path. One name for the
    /// daemon to keep a filesystem open for, not one per transfer.
    private static func stagingFs(in container: URL) -> String {
        TransferStaging.root(in: container).path
    }

    private static func stagedRemote(_ name: String, in folder: URL) -> String {
        "\(folder.lastPathComponent)/\(name)"
    }

    /// Moves `progress` to `bytes`, stopping one short of the total: the
    /// caller completes it once the item itself is confirmed. A total of 1
    /// means the size isn't known.
    private static func report(_ bytes: Int64, on progress: Progress) {
        let total = progress.totalUnitCount
        guard total > 1 else { return }
        progress.completedUnitCount = min(max(bytes, 0), total - 1)
    }
}
