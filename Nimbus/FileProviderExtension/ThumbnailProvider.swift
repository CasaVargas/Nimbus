import FileProvider
import RcloneKit
import os

// MARK: - Finder thumbnails

/// Finder asks for thumbnails of items that aren't downloaded yet; once a
/// file is on disk Finder draws its own. Photos and PDFs up to
/// `ThumbnailPolicy.maxSourceBytes` are downloaded to a temp file, drawn
/// at the requested size, and the temp file is deleted. Everything else
/// keeps the generic icon. The system caches what we return until the
/// item's content version changes; `ThumbnailCache` keeps them across
/// that cache being purged.
extension FileProviderExtension: NSFileProviderThumbnailing {
    func fetchThumbnails(
        for itemIdentifiers: [NSFileProviderItemIdentifier],
        requestedSize size: CGSize,
        perThumbnailCompletionHandler: @escaping (NSFileProviderItemIdentifier, Data?, (any Error)?) -> Void,
        completionHandler: @escaping ((any Error)?) -> Void
    ) -> Progress {
        refreshPort()
        let context = ThumbnailContext(
            rclone: rclone,
            remoteName: domain.remoteName,
            maxPixel: max(1, Int(max(size.width, size.height).rounded(.up))),
            cache: thumbnailCache(for: domain),
            stagingFolder: stagingFolder,
            limiter: thumbnailLimiter,
            logger: logger
        )
        let gate = ThumbnailCompletionGate<NSFileProviderItemIdentifier>(perItem: perThumbnailCompletionHandler, finish: completionHandler)
        let progress = Progress(totalUnitCount: Int64(itemIdentifiers.count))

        let task = Task { @Sendable in
            await ThumbnailBatch.run(
                itemIdentifiers,
                gate: gate,
                resolve: {
                    try FileProviderRetry.finderDomainFS(
                        rclone: context.rclone, remoteName: context.remoteName, logger: context.logger)
                },
                mapError: FileProviderExtension.mapToFileProviderError,
                thumbnail: { domainFS, identifier in await context.thumbnail(for: identifier, domainFS: domainFS) },
                delivered: { progress.completedUnitCount += 1 }
            )
        }
        progress.cancellationHandler = {
            task.cancel()
            gate.finish(CocoaError(.userCancelled))
        }
        return progress
    }

    /// One folder per cloud in the extension's Caches directory: it survives
    /// extension restarts (unlike staged thumbnail sources in `tmp`, which
    /// are deleted after each render and when the instance is invalidated,
    /// with crash leftovers removed at startup), and macOS may purge it under
    /// disk pressure, which a cache can afford. Not the domain's
    /// `stateDirectoryURL()`: writing there fails with EPERM from the
    /// sandboxed extension.
    private func thumbnailCache(for domain: NSFileProviderDomain) -> ThumbnailCache? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let name = domain.remoteName
        let safe = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        return ThumbnailCache(directory: caches
            .appendingPathComponent("Thumbnails", isDirectory: true)
            .appendingPathComponent(safe, isDirectory: true))
    }
}

/// Everything one thumbnail request needs, captured once so the work can
/// run off the extension object.
private struct ThumbnailContext: Sendable {
    let rclone: RcloneClient
    let remoteName: String
    let maxPixel: Int
    let cache: ThumbnailCache?
    /// The extension instance's staging folder.
    let stagingFolder: URL
    let limiter: AsyncLimiter
    let logger: Logger

    /// (nil, nil) means "no thumbnail": Finder keeps the generic icon.
    func thumbnail(for identifier: NSFileProviderItemIdentifier, domainFS: DomainFS) async -> (Data?, (any Error)?) {
        do {
            let item = try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "thumbnail.stat") {
                try await FileProviderExtension.fetchItemStatic(domainFS: domainFS, identifier: identifier)
            }
            guard let kind = ThumbnailPolicy.kind(for: item.contentType, size: item.knownSize) else {
                return (nil, nil)
            }
            let key = ThumbnailCache.key(identifier: identifier.rawValue,
                                         contentVersion: item.itemVersion.contentVersion,
                                         maxPixel: maxPixel)
            if let cached = cache?.data(for: key) { return (cached, nil) }

            await limiter.acquire()
            let result: Result<Data?, any Error>
            do {
                result = .success(try await render(identifier: identifier, kind: kind, domainFS: domainFS))
            } catch {
                result = .failure(error)
            }
            await limiter.release()

            let data = try result.get()
            if let data, let cache {
                do { try cache.store(data, for: key) } catch {
                    logger.error("thumbnail cache write failed: \(error)")
                }
            }
            return (data, nil)
        } catch is CancellationError {
            return (nil, CocoaError(.userCancelled))
        } catch {
            logger.error("thumbnail failed for \(identifier.rawValue, privacy: .private): \(error)")
            return (nil, FileProviderExtension.mapToFileProviderError(error))
        }
    }

    private func render(identifier: NSFileProviderItemIdentifier, kind: ThumbnailPolicy.Kind, domainFS: DomainFS) async throws -> Data? {
        try Task.checkCancellation()
        let remotePath = FileProviderExtension.extractPathStatic(from: identifier, remoteName: remoteName)
        let directory = stagingFolder.appendingPathComponent("Thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let localURL = directory.appendingPathComponent(
            "\(UUID().uuidString)_\(TransferStaging.stagedName(for: (remotePath as NSString).lastPathComponent))")
        defer { try? FileManager.default.removeItem(at: localURL) }

        // Staged by the daemon (`copyFile`), like any download: the HTTP
        // download refuses fs strings with connection-string parameters.
        // Never a link export: `ThumbnailPolicy.kind` returns a kind only for
        // image and PDF content types, and a link export's comes from its
        // `.webloc`, `.url`, `.desktop` or `.html` extension (`Item.swift`).
        try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "thumbnail.download") {
            try await ContentTransfer.download(
                rclone: rclone, domainFS: domainFS, remotePath: remotePath, isLinkExport: false,
                to: localURL, logger: logger)
        }
        try Task.checkCancellation()
        return ThumbnailRenderer.png(from: localURL, kind: kind, maxPixel: maxPixel)
    }
}
