import FileProvider
import Foundation
import RcloneKit

/// How a `modifyItem` call is renaming or moving an item.
enum ServiceDocumentRenameKind: Equatable, Sendable {
    case none
    case sameSuffix
    case badSuffix
    case crossMember
    case junk

    var isRefused: Bool {
        switch self {
        case .badSuffix, .crossMember, .junk:
            true
        case .none, .sameSuffix:
            false
        }
    }
}

/// Which entry from the `(sourceFile, existingAtRequested)` pair lookup the
/// service-document planner is classifying.
enum ServiceDocumentTargetSource: Equatable, Sendable {
    /// The item still exists at `currentPath`.
    case sourceAtCurrentPath
    /// `sourceFile` was absent on an allowed rename/move retry;
    /// `existingAtRequested` matches `baseContentVersion` (our own item moved
    /// by an earlier attempt).
    case movedOwnDocumentAtRequestedPath
    /// `sourceFile` was absent on a rename/move; `existingAtRequested` is an
    /// unrelated item (version differs from `baseContentVersion`, or a refused
    /// rename/move found a service document at `requestedPath`).
    case unrelatedAtRequestedPath
    /// Neither `currentPath` nor `requestedPath` exists on the server.
    case missing
}

/// Pure decision table for how `modifyItem` handles a service document.
enum ServiceDocumentPlan: Equatable, Sendable {
    /// Not a service document, nothing at either path, an unrelated item at
    /// `requestedPath` that has no new contents to write (or a junk name), or
    /// an allowed rename/move without new contents: `modifyItem`'s existing
    /// body runs unchanged.
    case proceed

    /// Return the server item (`stillPendingFields: []`, no error) so Finder
    /// undoes the local change cleanly. `shouldFetch` is true when the server
    /// document's content version differs from `baseContentVersion`.
    case handBack(shouldFetch: Bool)

    /// Non-echo contents over our own, unchanged service document, whether in
    /// place, with a rename/move, or on a retry after an earlier attempt
    /// already moved it: the document goes to the trash and the user's file
    /// takes its place.
    case replace

    /// Non-echo contents where a Replace isn't safe: the document changed on
    /// the server since the base version, is an unrelated document at the
    /// requested name, or sits on a backend that wasn't resolved (no Drive
    /// override was applied, so nothing may be deleted there). The document
    /// stays and the user's file lands as "name 2".
    case keepBoth

    /// Classifies the rename/move component of a `modifyItem` call.
    ///
    /// - A rename in place (`currentParent == newParent`) never asks
    ///   `isSameMember`, so renames on an unresolved backend follow only the
    ///   suffix rule.
    /// - A junk filename (`.DS_Store`, `.localized`, `._*`) is `.junk` and
    ///   refused for service documents before main's `.excludedFromSync` path.
    static func renameKind(
        isRenameOrMove: Bool,
        changedFields: NSFileProviderItemFields,
        currentPath: String,
        requestedPath: String,
        currentFilename: String,
        newFilename: String,
        mimeType: String,
        sourceLeaf: MemberLeaf,
        destinationLeaf: MemberLeaf
    ) -> ServiceDocumentRenameKind {
        guard isRenameOrMove else { return .none }
        if ModifyItemPreparation.isJunkRename(changedFields: changedFields, newFilename: newFilename) {
            return .junk
        }
        if crossesMembers(
            currentPath: currentPath, requestedPath: requestedPath,
            sourceLeaf: sourceLeaf, destinationLeaf: destinationLeaf
        ) {
            return .crossMember
        }
        if !ServiceDocumentPolicy.allowsRename(from: currentFilename, to: newFilename, mimeType: mimeType) {
            return .badSuffix
        }
        return .sameSuffix
    }

    /// Whether a move to another folder lands on another member, or on one that
    /// can't be told to be the same (rclone would copy and delete). A rename in
    /// place never does.
    static func crossesMembers(
        currentPath: String,
        requestedPath: String,
        sourceLeaf: MemberLeaf,
        destinationLeaf: MemberLeaf
    ) -> Bool {
        let currentParent = (currentPath as NSString).deletingLastPathComponent
        let newParent = (requestedPath as NSString).deletingLastPathComponent
        return currentParent != newParent && !ServiceDocumentPolicy.isSameMember(sourceLeaf, destinationLeaf)
    }

    /// One definition of `isRenameOrMove` shared by the service-document step
    /// and `modifyItem` (a `.filename`-flagged no-op stays in place).
    static func isRenameOrMove(
        changedFields: NSFileProviderItemFields,
        currentPath: String,
        requestedPath: String
    ) -> Bool {
        (changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier))
            && requestedPath != currentPath
    }

    /// Single rule classifying `(sourceFile, existingAtRequested)` for both the
    /// service-document step and `modifyItem`'s post-move retry adoption check.
    ///
    /// Only an allowed rename/move (`!renameKind.isRefused`) may treat a
    /// service document at `requestedPath` whose version matches
    /// `baseContentVersion` as our own earlier move; an earlier attempt could
    /// never have moved a service document across members, with a changed
    /// suffix, or to a junk name.
    static func targetSource(
        hasSourceAtCurrentPath: Bool,
        hasExistingAtRequested: Bool,
        existingVersionMatchesBase: Bool,
        isServiceDocument: Bool,
        renameKind: ServiceDocumentRenameKind
    ) -> ServiceDocumentTargetSource {
        if hasSourceAtCurrentPath {
            return .sourceAtCurrentPath
        }
        guard hasExistingAtRequested else {
            return .missing
        }
        let mayAdoptRequested = !isServiceDocument || !renameKind.isRefused
        if mayAdoptRequested && existingVersionMatchesBase {
            return .movedOwnDocumentAtRequestedPath
        }
        return .unrelatedAtRequestedPath
    }

    /// Pure planner. Never returns `.handBack` unless `targetSource == .sourceAtCurrentPath`.
    /// `canDeleteDocument`: the document's backend is resolved, so the Drive
    /// override applied and a delete goes to the trash.
    static func decide(
        isServiceDocument: Bool,
        targetSource: ServiceDocumentTargetSource,
        renameKind: ServiceDocumentRenameKind,
        hasNonEchoContents: Bool,
        serverChangedSinceBase: Bool,
        canDeleteDocument: Bool
    ) -> ServiceDocumentPlan {
        guard isServiceDocument else { return .proceed }
        switch targetSource {
        case .missing:
            return .proceed
        case .unrelatedAtRequestedPath:
            // Never an upload onto somebody else's document. A junk name stays
            // on this Mac, as main has it.
            return hasNonEchoContents && renameKind != .junk ? .keepBoth : .proceed
        case .sourceAtCurrentPath, .movedOwnDocumentAtRequestedPath:
            break
        }
        if hasNonEchoContents {
            return serverChangedSinceBase || !canDeleteDocument ? .keepBoth : .replace
        }
        if targetSource == .movedOwnDocumentAtRequestedPath || renameKind == .sameSuffix {
            return .proceed
        }
        // Unlock, an echo, or a refused rename/move of the document itself.
        return .handBack(shouldFetch: serverChangedSinceBase)
    }
}

/// The single pre-check step at the top of `modifyItem` (before MacJunk and
/// fixed-top-level checks):
/// 1. Runs the `(sourceFile, existingAtRequested)` pair lookup once.
/// 2. Runs both #278 echo checks (`currentPath`, then `requestedPath` on a
///    post-move retry whose `existingAtRequested` has `baseContentVersion`).
/// 3. Builds `ServiceDocumentPlan` from the lookup and echo result.
enum ServiceDocumentModifyStep {
    /// Fields that trigger the service-document step on backends that can hold
    /// service documents. Metadata-only modifies (e.g. mtime) skip with 0 RPCs.
    static let relevantFields: NSFileProviderItemFields = [
        .filename,
        .parentItemIdentifier,
        .contents,
        .fileSystemFlags,
    ]

    /// Runs when either end of the call can hold a service document: the item
    /// being written, or (on a rename or move) the name it lands on. A move
    /// from S3 onto a Google document must not upload over it. A move between
    /// two backends that can't hold documents costs nothing extra.
    static func shouldRun(
        sourceBackendType: String?,
        requestedBackendType: String?,
        isDirectory: Bool,
        changedFields: NSFileProviderItemFields
    ) -> Bool {
        !isDirectory
            && (ServiceDocumentPolicy.canHoldServiceDocuments(backendType: sourceBackendType)
                || ServiceDocumentPolicy.canHoldServiceDocuments(backendType: requestedBackendType))
            && !changedFields.isDisjoint(with: relevantFields)
    }

    enum Action: Sendable {
        /// Continue into `modifyItem`'s existing body with what was read.
        case proceed(ModifyItemLookup)
        /// Return the server item (`stillPendingFields: []`, no error).
        case handBack(
            file: FileItem,
            path: String,
            leaf: MemberLeaf,
            shouldFetchContent: Bool,
            clearUploadFailure: Bool
        )
        /// Non-echo contents (at `contents`) over a service document: replace
        /// it, or keep both.
        case writeContents(ServiceDocumentReplace.Request, contents: URL)
    }

    /// Executes the ordered service-document step. `read` stats one path
    /// (wrapped in `withReadRetry` by the extension).
    static func run(
        domainFS: DomainFS,
        currentPath: String,
        requestedPath: String,
        newFilename: String,
        isDirectory: Bool,
        changedFields: NSFileProviderItemFields,
        isRenameOrMove: Bool,
        baseContentVersion: Data,
        echoRecognizer: inout DownloadedCopyRecognizer,
        read: (String) async throws -> FileItem?,
        matchesDownloadedCopy: (String, URL) throws -> Bool,
        onEchoMatch: (String) -> Void = { _ in }
    ) async throws -> Action {
        let remoteName = domainFS.remoteName
        let sourceLeaf = domainFS.router.routing(currentPath).leaf
        let requestedLeaf = isRenameOrMove ? domainFS.router.routing(requestedPath).leaf : sourceLeaf
        guard shouldRun(
            sourceBackendType: sourceLeaf.backendType,
            requestedBackendType: requestedLeaf.backendType,
            isDirectory: isDirectory,
            changedFields: changedFields
        ) else {
            return .proceed(ModifyItemLookup())
        }

        // 1. Pair lookup: `currentPath`; `requestedPath` only when source is
        //    absent on a rename/move.
        var lookup = try await ModifyItemLookup().reading(
            currentPath: currentPath,
            requestedPath: requestedPath,
            readsRequested: isRenameOrMove,
            read: read
        )
        let sourceFile = lookup.sourceFile
        let existingAtRequested = lookup.existingAtRequested

        let candidateFile = sourceFile ?? existingAtRequested
        let candidateLeaf = sourceFile != nil ? sourceLeaf : requestedLeaf
        let candidateVersion: Data? = candidateFile.flatMap { file in
            (sourceFile == nil && file.isDir) ? nil : file.contentVersion
        }

        let isServiceDoc = candidateFile.map(candidateLeaf.isServiceDocument) ?? false

        let currentFilename = sourceFile?.name ?? (currentPath as NSString).lastPathComponent
        let renameKind = ServiceDocumentPlan.renameKind(
            isRenameOrMove: isRenameOrMove,
            changedFields: changedFields,
            currentPath: currentPath,
            requestedPath: requestedPath,
            currentFilename: currentFilename,
            newFilename: newFilename,
            mimeType: candidateFile?.mimeType ?? "",
            sourceLeaf: sourceLeaf,
            destinationLeaf: requestedLeaf
        )

        let targetSource = ServiceDocumentPlan.targetSource(
            hasSourceAtCurrentPath: sourceFile != nil,
            hasExistingAtRequested: existingAtRequested != nil,
            existingVersionMatchesBase: candidateVersion == baseContentVersion,
            isServiceDocument: isServiceDoc,
            renameKind: renameKind
        )

        // 2. Both echo checks: `currentPath`, then `requestedPath` only when
        //    `existingAtRequested` is our own document from an earlier allowed move.
        let currentIdentifier = "\(remoteName):\(currentPath)"
        try echoRecognizer.recognize(identifier: currentIdentifier, matches: matchesDownloadedCopy, onMatch: onEchoMatch)
        if targetSource == .movedOwnDocumentAtRequestedPath {
            let requestedIdentifier = "\(remoteName):\(requestedPath)"
            try echoRecognizer.recognize(identifier: requestedIdentifier, matches: matchesDownloadedCopy, onMatch: onEchoMatch)
        }

        // 3. Pure plan from the lookup and echo result.
        let hasNonEchoContents = echoRecognizer.contentsToUpload != nil
        let serverChangedSinceBase = candidateVersion.map { $0 != baseContentVersion } ?? false

        let plan = ServiceDocumentPlan.decide(
            isServiceDocument: isServiceDoc,
            targetSource: targetSource,
            renameKind: renameKind,
            hasNonEchoContents: hasNonEchoContents,
            serverChangedSinceBase: serverChangedSinceBase,
            canDeleteDocument: ServiceDocumentPolicy.canDeleteServiceDocuments(backendType: candidateLeaf.backendType)
        )

        lookup.canAdoptExistingAtRequested = sourceFile != nil || targetSource == .movedOwnDocumentAtRequestedPath
        if isServiceDoc, let sourceFile {
            let suffix = ServiceDocumentPolicy.requiredSuffix(filename: currentFilename, mimeType: sourceFile.mimeType)
            lookup.protectedSuffix = suffix.isEmpty ? nil : suffix
        }

        func writeContents(replacing: Bool) -> Action {
            // Both plans that write need contents the echo checks didn't match.
            guard let contents = echoRecognizer.contentsToUpload else { return .proceed(lookup) }
            let request = ServiceDocumentReplace.Request(
                replacesDocument: replacing,
                targetSource: targetSource,
                currentPath: currentPath,
                requestedPath: requestedPath,
                renameKind: renameKind
            )
            return .writeContents(request, contents: contents)
        }

        switch plan {
        case .proceed:
            return .proceed(lookup)
        case .handBack(let shouldFetch):
            guard let sourceFile else { return .proceed(lookup) }
            return .handBack(
                file: sourceFile,
                path: currentPath,
                leaf: sourceLeaf,
                shouldFetchContent: shouldFetch,
                clearUploadFailure: echoRecognizer.matchedDownloadedCopy
            )
        case .replace:
            return writeContents(replacing: true)
        case .keepBoth:
            return writeContents(replacing: false)
        }
    }
}
