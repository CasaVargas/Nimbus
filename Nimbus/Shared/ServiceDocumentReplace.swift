import Foundation
import RcloneKit

/// What `ServiceDocumentReplace` does to the server and to the extension's
/// stores. The extension implements it with rclone; tests with a fake.
protocol ServiceDocumentWriter: Sendable {
    /// Runs `body` with the write retry loop (`isRetry` from the second try on).
    func retrying(_ operation: String, _ body: @Sendable (_ isRetry: Bool) async throws -> Void) async throws
    /// Whether `path` holds a service document (false when absent or a plain file).
    func holdsServiceDocument(at path: String) async throws -> Bool
    /// One call to delete the document at `path` to the trash (always the
    /// trash, even with the user's `use_trash=false`).
    func trashDocument(at path: String) async throws
    /// Forgets the digests of the copies downloaded under these paths.
    func forgetDownloadedCopies(at paths: [String])
    /// Uploads the user's file to `path` without overwriting a differing file
    /// (throws a destination conflict instead), retrying as writes retry.
    func upload(to path: String) async throws
    /// Uploads under `requestedPath`, or the first free "name 2" after it
    /// (`skipRequested`: not under `requestedPath` itself). Returns the path used.
    func uploadUnderFreeName(requestedPath: String, skipRequested: Bool) async throws -> String
    /// Uploads a conflict copy beside `path`. Returns the copy's path.
    func uploadConflictCopy(beside path: String) async throws -> String
    /// Tells the system about a file the call created but doesn't return.
    func announceNewFile(at path: String) async
    func moveBookkeeping(from oldPath: String, to newPath: String)
    func uploadFailed(_ error: Error) async
    /// The upload of the item known as `paths` no longer counts as failed.
    func uploadSucceeded(at paths: [String])
}

/// Saving the user's file over a service document: the document goes to the
/// trash and the file takes its place (a Replace), or, when that can't be done
/// safely, the file lands beside the document as "name 2" and the document
/// stays (keep both).
enum ServiceDocumentReplace {
    /// How `run` handles the service document at `docPath`.
    enum Action: Equatable, Sendable {
        /// Trash the unchanged document and upload the user's file in its place.
        case replace
        /// Keep the document as the system's item and upload the user's file beside it.
        case keepBesideDocument
        /// The document is somebody else's: keep it untouched and upload the user's
        /// file under a free name as the system's item.
        case keepAsNewItem
    }

    /// Where the pieces of one write live.
    struct Request: Equatable, Sendable {
        let action: Action
        /// The path the system knows the item under (`currentPath`).
        let sourcePath: String
        /// Where the document is on the server: `sourcePath`, or the requested
        /// path on a retry whose earlier attempt already moved it.
        let docPath: String
        /// Where the user's file goes (on a keep-both, under the first free
        /// name after it): the requested path for a rename within the member,
        /// else where the document is (a refused rename, a cross-member move or
        /// a junk name keeps the bytes in place).
        let uploadPath: String

        init(
            replacesDocument: Bool,
            targetSource: ServiceDocumentTargetSource,
            currentPath: String,
            requestedPath: String,
            renameKind: ServiceDocumentRenameKind
        ) {
            if targetSource == .unrelatedAtRequestedPath {
                action = .keepAsNewItem
            } else {
                action = replacesDocument ? .replace : .keepBesideDocument
            }
            sourcePath = currentPath
            docPath = targetSource == .sourceAtCurrentPath ? currentPath : requestedPath
            uploadPath = renameKind == .sameSuffix ? requestedPath : docPath
        }
    }

    struct Outcome: Equatable, Sendable {
        /// The item to return to the system.
        let path: String
        /// Ask the system to fetch the item's contents: what is returned isn't
        /// the user's file.
        let shouldFetchContent: Bool
    }

    static func run(_ request: Request, writer: some ServiceDocumentWriter) async throws -> Outcome {
        guard request.action == .replace else {
            return try await keepBoth(request, writer: writer)
        }
        guard try await trashDocument(at: request.docPath, writer: writer) else {
            return try await keepBoth(request, writer: writer)
        }
        // Before the upload, so a failed one can't leave stale echo state.
        writer.forgetDownloadedCopies(at: Array(Set([request.sourcePath, request.docPath])))
        let outcome = try await reportingFailure(writer) {
            try await upload(request, writer: writer)
        }
        return finish(request, outcome: outcome, writer: writer)
    }

    /// The system's item is at `outcome.path`: its bookkeeping follows from
    /// where the system knew the item, and the failure mark goes.
    private static func finish(
        _ request: Request, outcome: Outcome, writer: some ServiceDocumentWriter
    ) -> Outcome {
        guard outcome.path != request.sourcePath else {
            writer.uploadSucceeded(at: [request.sourcePath])
            return outcome
        }
        writer.moveBookkeeping(from: request.sourcePath, to: outcome.path)
        writer.uploadSucceeded(at: [request.sourcePath, outcome.path])
        return outcome
    }

    /// False when the document stays (the delete was refused). A delete that
    /// returned, or found the document gone, counts as done.
    private static func trashDocument(at path: String, writer: some ServiceDocumentWriter) async throws -> Bool {
        do {
            try await writer.retrying("modifyItem.delete") { isRetry in
                // A retry may follow a delete that went through: don't delete
                // what has taken the document's place.
                if isRetry {
                    let stillADocument = try await writer.holdsServiceDocument(at: path)
                    if !stillADocument { return }
                }
                try await writer.trashDocument(at: path)
            }
            return true
        } catch {
            switch ServiceDocumentRemoval.outcome(of: error) {
            case .alreadyGone: return true
            case .refused: return false
            case .transient:
                await writer.uploadFailed(error)
                throw error
            case .cancelled: throw CancellationError()
            }
        }
    }

    /// Uploads after the document is gone: in place, immutably (a lost reply
    /// finds the identical file; a differing one is somebody else's, kept as a
    /// conflict copy), or under a free name at a new path.
    private static func upload(_ request: Request, writer: some ServiceDocumentWriter) async throws -> Outcome {
        guard request.uploadPath == request.docPath else {
            let path = try await writer.uploadUnderFreeName(requestedPath: request.uploadPath, skipRequested: false)
            return Outcome(path: path, shouldFetchContent: false)
        }
        do {
            try await writer.upload(to: request.docPath)
            return Outcome(path: request.docPath, shouldFetchContent: false)
        } catch let error as RcloneError where error.isDestinationConflict {
            let copyPath = try await writer.uploadConflictCopy(beside: request.docPath)
            await writer.announceNewFile(at: copyPath)
            return Outcome(path: request.docPath, shouldFetchContent: true)
        }
    }

    /// The document stays; the user's file lands as "name 2" next to it. The
    /// system's item stays the document, unless the document was somebody
    /// else's and the file under the free name is the item.
    private static func keepBoth(_ request: Request, writer: some ServiceDocumentWriter) async throws -> Outcome {
        let path = try await reportingFailure(writer) {
            try await writer.uploadUnderFreeName(requestedPath: request.uploadPath, skipRequested: true)
        }
        if request.action == .keepAsNewItem {
            return finish(request, outcome: Outcome(path: path, shouldFetchContent: false), writer: writer)
        }
        await writer.announceNewFile(at: path)
        return finish(request, outcome: Outcome(path: request.docPath, shouldFetchContent: true), writer: writer)
    }

    private static func reportingFailure<T>(
        _ writer: some ServiceDocumentWriter, _ body: () async throws -> T
    ) async throws -> T {
        do {
            return try await body()
        } catch {
            await writer.uploadFailed(error)
            throw error
        }
    }
}
