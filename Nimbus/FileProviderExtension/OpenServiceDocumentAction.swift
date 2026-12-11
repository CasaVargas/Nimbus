import AppKit
import FileProvider
import RcloneKit
import os

/// Finder's **Open in Google Docs / Sheets / Slides / Drive** (declared in
/// Info.plist under `NSExtensionFileProviderActions`, offered by
/// `userInfo.serviceKind`). Thin: `OpenServiceDocumentResolver` finds what to
/// open and `NSWorkspace` opens it in the web browser.
enum OpenServiceDocumentAction {
    static func handles(_ identifier: NSFileProviderExtensionActionIdentifier) -> Bool {
        ServiceOpenKind(actionIdentifier: identifier.rawValue) != nil
    }

    static func perform(
        items: [NSFileProviderItemIdentifier],
        remoteName: String,
        rclone: RcloneClient,
        logger: Logger
    ) async throws {
        guard items.count == 1, let item = items.first, item != .rootContainer else {
            throw CocoaError(.featureUnsupported)
        }
        let path = SyncSnapshotStore.remotePath(of: item, remoteName: remoteName)
        let source = FinderSource(rclone: rclone, remoteName: remoteName, logger: logger)
        do {
            let target = try await OpenServiceDocumentResolver.target(forPath: path, source: source)
            guard NSWorkspace.shared.open(target.url) else { throw CocoaError(.featureUnsupported) }
        } catch let error where !(error is CancellationError) {
            // Finder reads the error's domain: an rclone failure is "server unreachable".
            throw FileProviderExtension.mapToFileProviderError(error)
        }
    }

    /// The snapshot store and the daemon, as Finder reads them.
    private struct FinderSource: OpenServiceDocumentSource {
        let rclone: RcloneClient
        let remoteName: String
        let logger: Logger

        func domainFS() throws -> DomainFS {
            try FileProviderRetry.finderDomainFS(rclone: rclone, remoteName: remoteName, logger: logger)
        }

        func snapshotRecord(atPath path: String) -> SyncedItemRecord? {
            let parent = FileProviderExtension.parentIdentifier(for: path, remoteName: remoteName)
            let identifier = "\(remoteName):\(path)"
            return SyncSnapshotStore.records(remoteName: remoteName, containerIdentifier: parent)?
                .first { $0.identifier == identifier }
        }

        func stat(_ path: String, in domainFS: DomainFS) async throws -> FileItem {
            try await FileProviderRetry.withReadRetry(rclone: rclone, logger: logger, operation: "openServiceDocument") {
                try await FileProviderExtension.statFile(domainFS: domainFS, remotePath: path)
            }
        }
    }
}
