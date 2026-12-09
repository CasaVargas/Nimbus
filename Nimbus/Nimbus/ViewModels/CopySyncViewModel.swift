import Foundation
import Observation
import RcloneKit

@Observable
@MainActor
final class CopySyncViewModel {
    private(set) var remoteNames: [String] = []
    private(set) var error: NimbusError?

    /// The choices on the screen. Preview and Start both read these, through
    /// `request(...)`.
    var options: CopySyncOptions

    private let client: RcloneClient

    /// `conflictPolicy` starts at the app's default for existing files (the
    /// same one a drag and drop uses); the screen can change it per run.
    init(client: RcloneClient, conflictPolicy: ConflictPolicy = .rename) {
        self.client = client
        self.options = CopySyncOptions(conflictPolicy: conflictPolicy)
    }

    func loadRemotes() async {
        do {
            remoteNames = try await client.listRemotes()
        } catch {
            self.error = NimbusError.classify(error)
        }
    }

    /// Clears the most-recent error so the inline EmptyState banner can be
    /// dismissed without re-issuing the failing request.
    func clearError() {
        error = nil
    }

    /// The one request builder: the preview (`dryRun: true`) and the real run
    /// are the same call apart from that flag. `nimbusUUID` tags a Keep Both
    /// copy's `_conflict-…` name and the transfer row; `now` names the
    /// versions folder of this run.
    func request(
        operation: TransferOperation,
        source: TransferEndpoint,
        destination: TransferEndpoint,
        dryRun: Bool = false,
        nimbusUUID: UUID = UUID(),
        now: Date = Date()
    ) -> SyncRequest {
        CopySyncRequest.make(
            operation: operation,
            source: source,
            destination: destination,
            options: options,
            dryRun: dryRun,
            nimbusUUID: nimbusUUID,
            stamp: BackupRequest.stamp(for: now)
        )
    }

    /// Why the chosen versions folder can't be used, or nil.
    func versionsProblem(destination: TransferEndpoint?) -> String? {
        CopySyncRequest.versionsProblem(destination: destination, location: options.versions)
    }

    /// Starts a copy/sync. Owns its own error state so the view can render a
    /// single VM-driven banner (cleared via `clearError()`) instead of
    /// juggling a separate `@State` error string.
    func startOperation(
        operation: TransferOperation,
        source: TransferEndpoint,
        destination: TransferEndpoint,
        store: TransferStore
    ) async {
        error = nil
        guard operation != .move else {
            // The Copy/Sync screen UI doesn't expose move; it's used by
            // `DragDropCoordinator` for within-remote drag-and-drop. Guard
            // against future misuse rather than silently mapping to copy.
            assertionFailure("CopySyncViewModel does not support .move")
            return
        }
        if operation == .sync, let problem = versionsProblem(destination: destination) {
            error = NimbusError.classify(CopySyncInputError(message: problem))
            return
        }
        let nimbusUUID = UUID()
        let request = request(operation: operation, source: source, destination: destination, nimbusUUID: nimbusUUID)
        do {
            let jobId = try await client.startSync(request)
            store.addTransfer(
                jobId: jobId,
                operation: operation,
                srcFs: request.srcFs,
                dstFs: request.dstFs,
                nimbusUUID: nimbusUUID,
                removalLimit: request.maxDelete,
                request: .sync(request)
            )
        } catch {
            self.error = NimbusError.classify(error)
        }
    }
}

/// A choice on the screen that can't be run, worded for the person.
struct CopySyncInputError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
