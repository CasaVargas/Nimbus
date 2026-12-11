import FileProvider
import Foundation

/// Looks for service documents in a folder tree before a delete or a move
/// across members would lose them: neither removing a folder nor rclone's
/// copy and delete across members can carry a Google document along.
enum ServiceDocumentScan {
    /// What a scan error means.
    enum ScanOutcome: Equatable, Sendable {
        /// The folder didn't list within `DomainFS.listTimeout`.
        case tooLarge
        /// rclone never ran the listing, so a retry costs nothing.
        case retryInCall
        /// Anything else reads as a failed removal does.
        case removal(ServiceDocumentRemoval.Outcome)
    }

    /// Why a folder can't be deleted or moved.
    enum Reason: Equatable, Sendable {
        case holdsDocument
        case tooLarge
        case unreadable
    }

    /// What a caller does next.
    enum Verdict: Equatable, Sendable {
        case clean
        case blocked(Reason)
        /// The folder isn't there: nothing to delete or move.
        case gone
    }

    /// A scan differs from a removal in three places, decided first; every
    /// other error is a removal's.
    static func outcome(of error: Error) -> ScanOutcome {
        // The client's own timeout. On its own `RetryPolicy` calls it
        // ambiguous, and a retry would repeat the whole listing.
        if (error as? URLError)?.code == .timedOut { return .tooLarge }
        if RetryPolicy.classify(error) == .notSent { return .retryInCall }
        // Only rclone's 404 means the scanned folder is gone. Drive's own 404
        // text can come from a subfolder (one that needs a `resource_key`, or
        // that someone trashed mid-scan) while the folder still exists.
        if ErrorSignals.httpStatus(error) == 404 { return .removal(.alreadyGone) }
        if ErrorSignals.isRemoteNotFound(error) { return .removal(.refused) }
        return .removal(ServiceDocumentRemoval.outcome(of: error))
    }

    /// Whether moving a folder needs a scan: it can hold service documents and
    /// the move lands on another member, which rclone does as copy and delete.
    static func isNeeded(
        forMoveFrom currentPath: String,
        to requestedPath: String,
        sourceLeaf: MemberLeaf,
        destinationLeaf: MemberLeaf
    ) -> Bool {
        ServiceDocumentPolicy.canHoldServiceDocuments(backendType: sourceLeaf.backendType)
            && ServiceDocumentPlan.crossesMembers(
                currentPath: currentPath, requestedPath: requestedPath,
                sourceLeaf: sourceLeaf, destinationLeaf: destinationLeaf)
    }

    /// One recursive listing of `path`, then whether any file in it is a
    /// service document.
    static func containsServiceDocument(domainFS: DomainFS, path: String) async throws -> Bool {
        let (files, leaf) = try await domainFS.listTree(path)
        return files.contains { leaf.isServiceDocument($0) }
    }

    /// What `modifyItem` does with a folder move.
    enum MoveVerdict: Equatable, Sendable {
        /// Move it: no scan was needed, or the scan found no document.
        case proceed
        /// A resumed move whose earlier call already finished it, at `to`.
        case alreadyMoved(to: String)
        case blocked(Reason)
        /// The folder isn't there: nothing to move.
        case gone
    }

    /// Whether a folder may move from `currentPath` to `requestedPath`: the
    /// scan runs only for a move across members (`isNeeded`), and not at all
    /// for a resumed move (`pendingPath`) that `finished` reports already done.
    ///
    /// `retryingScan` runs the scan under the write retry loop, so a failure
    /// before the listing ran (the engine asleep, the app quit) is retried in
    /// the call, with the ping and the app wake the move would otherwise miss.
    /// The caller runs this before it records the move as begun.
    static func checkFolderMove(
        from currentPath: String,
        to requestedPath: String,
        resumingTo pendingPath: String?,
        domainFS: DomainFS,
        finished: (_ pendingPath: String) async throws -> Bool,
        retryingScan: (_ scan: @Sendable () async throws -> Verdict) async throws -> Verdict
    ) async throws -> MoveVerdict {
        guard isNeeded(
            forMoveFrom: currentPath, to: requestedPath,
            sourceLeaf: domainFS.router.routing(currentPath).leaf,
            destinationLeaf: domainFS.router.routing(requestedPath).leaf
        ) else { return .proceed }
        if let pendingPath, try await finished(pendingPath) {
            return .alreadyMoved(to: pendingPath)
        }
        switch try await retryingScan({ try await check(domainFS: domainFS, path: currentPath) }) {
        case .clean: return .proceed
        case .blocked(let reason): return .blocked(reason)
        case .gone: return .gone
        }
    }

    /// Scans `path` and settles every error inside, so callers switch on three
    /// verdicts. Only an error from before the listing ran leaves unchanged
    /// (`.notSent`): `withWriteRetry` retries it in the call, which pings and
    /// wakes the app. Pure: it logs nothing, the callers log the reason.
    static func check(domainFS: DomainFS, path: String) async throws -> Verdict {
        do {
            return try await containsServiceDocument(domainFS: domainFS, path: path)
                ? .blocked(.holdsDocument) : .clean
        } catch {
            switch outcome(of: error) {
            case .tooLarge:
                return .blocked(.tooLarge)
            case .removal(.refused):
                return .blocked(.unreadable)
            case .removal(.alreadyGone):
                return .gone
            case .retryInCall:
                throw error
            case .removal(.transient):
                // `.permanent` to `RetryPolicy`: fileproviderd retries later
                // on its own backoff, and no call repeats a listing that ran.
                throw NSFileProviderError(.serverUnreachable)
            case .removal(.cancelled):
                throw CancellationError()
            }
        }
    }
}
