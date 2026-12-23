import Foundation
import Observation
import RcloneKit

/// How to handle name collisions at the destination when applying a drop.
enum ConflictPolicy: String, Sendable {
    case rename
    case skip
    case overwrite
}

extension ConflictPolicy {
    /// What Keep Both does for a copy, as the copy prompts and forms explain it.
    static var keepBothExplanation: String {
        String(localized: "The file already at the destination is kept under a new name with _conflict before its extension, and the new one is copied in.", comment: "Explains Keep Both for a copy.")
    }

    /// The tag that "keep both" puts before the extension of the file it sets
    /// aside: `_conflict-` and the first 8 hex digits of `nimbusUUID`, so it
    /// traces back to a transfer.
    static func conflictSuffix(for nimbusUUID: UUID) -> String {
        let tag = nimbusUUID.uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        return "_conflict-\(tag)"
    }

    /// rclone's `suffix` for this policy, or nil when it doesn't set files aside.
    func suffix(nimbusUUID: UUID) -> String? {
        self == .rename ? Self.conflictSuffix(for: nimbusUUID) : nil
    }

    /// True when files already at the destination are left alone.
    var ignoresExisting: Bool { self == .skip }
}

/// Errors thrown by `DragDropCoordinator` when an intent cannot be resolved
/// or applied safely.
enum DragDropError: Error {
    /// Cross-remote drops where source items come from multiple remotes are not yet supported.
    case mixedSourceRemotesNotSupported(sources: Set<String>)
}

/// A resolved drop operation that the coordinator has classified by direction
/// and inferred shape. Built by `DragDropCoordinator.resolve(drop:onto:)`
/// before being executed via `apply(_:conflictPolicy:)`.
enum DropIntent: Sendable {
    case withinRemote(items: [Item], destPath: String, sourceRemote: String)
    case crossRemote(items: [Item], sourceRemote: String, target: DropTarget)
    case toFinder(items: [Item])

    struct Item: Sendable, Hashable {
        let name: String
        let path: String
        let size: Int64
        let isDir: Bool
    }

    struct DropTarget: Sendable, Hashable {
        let remote: String
        let path: String
    }
}

/// Coordinates drag-and-drop operations inside Nimbus.
///
/// Responsibilities:
/// - Classify a set of dropped `NimbusFileRef`s onto a target into a `DropIntent`.
/// - Translate the intent into rclone RC API calls (`operations/copyfile`,
///   `operations/movefile`, or `sync/copy` for a folder).
/// - Register each enqueued job with `TransferStore` tagged by `TransferOrigin`.
@MainActor
@Observable
final class DragDropCoordinator {
    /// Test seam: the subset of rclone operations the coordinator needs.
    /// Production conformance lives on `RcloneClientAdapter`; tests substitute
    /// a recording double.
    @MainActor
    protocol RcloneInterface: AnyObject {
        func operationsCopyFile(_ request: CopyFileRequest) async throws -> Int
        func operationsMoveFile(
            srcFs: String, srcRemote: String,
            dstFs: String, dstRemote: String
        ) async throws -> Int
        func syncCopy(_ request: SyncRequest) async throws -> Int
    }

    private let transferStore: TransferStore
    private let rclone: RcloneInterface

    init(transferStore: TransferStore, rclone: RcloneInterface) {
        self.transferStore = transferStore
        self.rclone = rclone
    }

    /// Classifies a set of dropped `NimbusFileRef`s against a destination.
    ///
    /// - Returns `.withinRemote` when every ref shares the same source remote
    ///   AND that remote equals the target remote — this becomes an
    ///   `operations/movefile` per item.
    /// - Returns `.crossRemote` otherwise.
    /// - Throws `DragDropError.mixedSourceRemotesNotSupported` when refs come
    ///   from multiple source remotes (the underlying rclone call needs a
    ///   single `srcFs`).
    func resolve(drop refs: [NimbusFileRef], onto target: DropIntent.DropTarget) throws -> DropIntent {
        guard let first = refs.first else { return .toFinder(items: []) }
        let sourceRemotes = Set(refs.map { $0.remoteName })

        if sourceRemotes.count > 1 {
            throw DragDropError.mixedSourceRemotesNotSupported(sources: sourceRemotes)
        }

        let items = refs.map { ref in
            DropIntent.Item(
                name: (ref.path as NSString).lastPathComponent,
                path: ref.path,
                size: ref.size,
                isDir: ref.isDir
            )
        }

        if first.remoteName == target.remote {
            return .withinRemote(items: items, destPath: target.path, sourceRemote: first.remoteName)
        }
        return .crossRemote(items: items, sourceRemote: first.remoteName, target: target)
    }

    /// Executes the intent: enqueues rclone jobs and registers each one with
    /// `TransferStore` so progress UI can pick them up.
    func apply(_ intent: DropIntent, conflictPolicy: ConflictPolicy) async throws {
        switch intent {
        case .withinRemote(let items, let destPath, let sourceRemote):
            // Nothing applies a within-remote drop yet. Before one does, run
            // `BrowserViewModel.checkServiceDocumentMove` for every item
            // ahead of the first move: an online document moved across members
            // of a combine is copied and deleted (`BrowserServiceDocumentGuard`).
            // Transfers' Retry re-runs a recorded `.moveFile` without going
            // through `apply`, so a guard added only here would be skipped on
            // a retry: guard that path too.
            for item in items {
                let dstPath = "\(destPath)/\(item.name)"
                let move = MoveFileRequest(
                    srcFs: "\(sourceRemote):",
                    srcRemote: item.path,
                    dstFs: "\(sourceRemote):",
                    dstRemote: dstPath
                )
                let jobId = try await rclone.operationsMoveFile(
                    srcFs: move.srcFs,
                    srcRemote: move.srcRemote,
                    dstFs: move.dstFs,
                    dstRemote: move.dstRemote
                )
                transferStore.addTransfer(
                    jobId: jobId,
                    operation: .move,
                    srcFs: "\(sourceRemote):\(item.path)",
                    dstFs: "\(sourceRemote):\(dstPath)",
                    origin: .manual,
                    request: .moveFile(move)
                )
            }

        case .crossRemote(let items, let sourceRemote, let target):
            // One job per item, as Paste does. A single `sync/copy` of the
            // items' folder would bring everything else in it along, and
            // Replace would overwrite files nobody chose.
            var firstError: (any Error)?
            for item in items {
                let copy = BrowserPaste.Copy(
                    source: NimbusFileRef(remoteName: sourceRemote, path: item.path, size: item.size, isDir: item.isDir),
                    folder: target,
                    name: item.name
                )
                // One UUID per job, so the user-visible `_conflict-<8hex>`
                // suffix is traceable back to the matching TransferStore row.
                let nimbusUUID = UUID()
                do {
                    let jobId: Int
                    let started: TransferRequest
                    switch BrowserPaste.request(for: copy, policy: conflictPolicy, nimbusUUID: nimbusUUID) {
                    case .file(let request):
                        jobId = try await rclone.operationsCopyFile(request)
                        started = .copyFile(request)
                    case .folder(let request):
                        jobId = try await rclone.syncCopy(request)
                        started = .sync(request)
                    }
                    transferStore.addTransfer(
                        jobId: jobId,
                        operation: .copy,
                        srcFs: "\(sourceRemote):\(item.path)",
                        dstFs: "\(target.remote):\(copy.destinationPath)",
                        origin: .crossRemoteDrop,
                        nimbusUUID: nimbusUUID,
                        request: started
                    )
                } catch {
                    // The other items still get their copy; the caller shows the error.
                    firstError = firstError ?? error
                }
            }
            if let firstError { throw firstError }

        case .toFinder:
            // SwiftUI's `Transferable` URL representation materializes bytes
            // for Finder drops; there's nothing to enqueue via the RC API.
            break
        }
    }
}
