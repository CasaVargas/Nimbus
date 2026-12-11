import FileProvider
import Foundation
import RcloneKit

/// Memoizes #278 echo checks (`DownloadedSizeStore` size + SHA-256) across
/// identifiers within one `modifyItem` call so the service-document step and
/// `modifyItem`'s existing checks never hash the file twice for the same
/// identifier.
struct DownloadedCopyRecognizer: Sendable {
    private(set) var contentsToUpload: URL?
    private(set) var matchedDownloadedCopy: Bool = false
    private var checkedIdentifiers: Set<String> = []

    init(contentsToUpload: URL?) {
        self.contentsToUpload = contentsToUpload
    }

    mutating func recognize(
        identifier: String,
        matches: (String, URL) throws -> Bool,
        onMatch: (String) -> Void = { _ in }
    ) throws {
        guard let contents = contentsToUpload else { return }
        guard checkedIdentifiers.insert(identifier).inserted else { return }
        if try matches(identifier, contents) {
            matchedDownloadedCopy = true
            contentsToUpload = nil
            onMatch(identifier)
        }
    }
}

/// What one `modifyItem` call has read from the server, so no path is read
/// twice: the service-document step fills it first when it runs, and
/// `ModifyItemPreparation` reads only what is still missing.
struct ModifyItemLookup: Sendable {
    private(set) var hasReadSource = false
    /// The item at `currentPath`, or `nil` when it's gone (once read).
    private(set) var sourceFile: FileItem?
    private(set) var hasReadRequested = false
    /// The item at `requestedPath`, read only on a rename/move whose source
    /// is gone.
    private(set) var existingAtRequested: FileItem?
    /// Whether `existingAtRequested` may be treated as our own file moved by
    /// an earlier attempt when the source is gone. The service-document step
    /// clears it for a refused rename/move of a service document.
    var canAdoptExistingAtRequested = true
    /// Non-empty export suffix a renamed/moved service document keeps in
    /// collision names (`CollisionName`, `resolveDestination`).
    var protectedSuffix: String?

    /// The one pair lookup: reads `currentPath` unless it was read already,
    /// then `requestedPath` when `readsRequested`, the source is gone and it
    /// wasn't read yet.
    func reading(
        currentPath: String,
        requestedPath: String,
        readsRequested: Bool,
        read: (String) async throws -> FileItem?
    ) async throws -> ModifyItemLookup {
        var lookup = self
        if !lookup.hasReadSource {
            lookup.sourceFile = try await read(currentPath)
            lookup.hasReadSource = true
        }
        if readsRequested, lookup.sourceFile == nil, !lookup.hasReadRequested {
            lookup.existingAtRequested = try await read(requestedPath)
            lookup.hasReadRequested = true
        }
        return lookup
    }
}

/// The reads and decisions `modifyItem` makes after the service-document
/// step, MacJunk and fixed-top-level returns, and before its first write:
/// the #278 echo checks, the edit-conflict version check, and what a
/// rename/move does. `modifyItem` performs the writes; tests call `prepare`
/// directly.
struct ModifyItemPreparation: Sendable {
    /// What the rename/move part of the call does.
    enum Move: Equatable, Sendable {
        /// A folder rename/move (`modifyItem`'s folder path).
        case folder
        /// Move the file at `currentPath` to `requestedPath`, or to a free
        /// name that keeps `protectedSuffix`.
        case file(protectedSuffix: String?)
        /// The source is gone and an earlier attempt already moved our file
        /// to `requestedPath`: nothing to move.
        case alreadyMoved
        /// The source is gone: upload the local edit at `requestedPath` or
        /// under a free name rather than lose it. `requestedMayBeOurs`: a file
        /// with the new name at `requestedPath` may be this same recreate from
        /// an earlier call whose reply was lost, so try it first (Immutable
        /// accepts it when identical).
        case recreate(contents: URL, requestedMayBeOurs: Bool)
        /// The source is gone and there is nothing to upload.
        case sourceMissing
    }

    let editDecision: EditConflict.Decision
    /// `nil` when the call doesn't rename or move the item.
    let move: Move?

    /// A rename to a Mac junk name (`.DS_Store`, `.localized`, `._*`).
    static func isJunkRename(changedFields: NSFileProviderItemFields, newFilename: String) -> Bool {
        changedFields.contains(.filename) && MacJunk.isJunk(newFilename)
    }

    /// `read` stats one path (wrapped in `withReadRetry` by the extension).
    static func prepare(
        lookup: ModifyItemLookup,
        systemIdentifier: String,
        remoteName: String,
        currentPath: String,
        requestedPath: String,
        newFilename: String,
        isDirectory: Bool,
        isRenameOrMove: Bool,
        baseContentVersion: Data,
        baseIsBeforeFirstSync: Bool,
        echoRecognizer: inout DownloadedCopyRecognizer,
        matchesDownloadedCopy: (String, URL) throws -> Bool,
        onEchoMatch: (String) -> Void,
        read: (String) async throws -> FileItem?
    ) async throws -> ModifyItemPreparation {
        func recognizeDownloadedCopy(identifier: String) throws {
            try echoRecognizer.recognize(identifier: identifier, matches: matchesDownloadedCopy, onMatch: onEchoMatch)
        }
        func conflictDecision(serverContentVersion: Data?) -> EditConflict.Decision {
            EditConflict.decide(
                baseContentVersion: baseContentVersion,
                baseIsBeforeFirstSync: baseIsBeforeFirstSync,
                serverContentVersion: serverContentVersion
            )
        }

        var lookup = lookup
        try recognizeDownloadedCopy(identifier: systemIdentifier)

        var decision: EditConflict.Decision = .upload
        if echoRecognizer.contentsToUpload != nil {
            // rclone RC has no If-Match, so the lookup-to-upload race
            // remains; this catches server edits that happened before
            // the upload starts.
            lookup = try await lookup.reading(
                currentPath: currentPath, requestedPath: requestedPath, readsRequested: false, read: read
            )
            decision = conflictDecision(serverContentVersion: lookup.sourceFile?.contentVersion)
        }

        guard isRenameOrMove else {
            return ModifyItemPreparation(editDecision: decision, move: nil)
        }
        guard !isDirectory else {
            return ModifyItemPreparation(editDecision: decision, move: .folder)
        }

        // An earlier call may have moved the file already (and failed at the
        // upload or final stat), or the server may have deleted it. Moves
        // keep size and modtime, so an equal content version at
        // `requestedPath` identifies our own move.
        lookup = try await lookup.reading(
            currentPath: currentPath, requestedPath: requestedPath, readsRequested: true, read: read
        )
        if lookup.sourceFile != nil {
            return ModifyItemPreparation(editDecision: decision, move: .file(protectedSuffix: lookup.protectedSuffix))
        }
        let existing = lookup.existingAtRequested.flatMap { $0.isDir ? nil : $0 }
        if lookup.canAdoptExistingAtRequested, let existing, existing.contentVersion == baseContentVersion {
            // A retried rename/move whose earlier attempt already moved the
            // store entry finds it under the requested path's identifier.
            try recognizeDownloadedCopy(identifier: "\(remoteName):\(requestedPath)")
            if echoRecognizer.contentsToUpload != nil {
                decision = conflictDecision(serverContentVersion: existing.contentVersion)
            }
            return ModifyItemPreparation(editDecision: decision, move: .alreadyMoved)
        }
        guard let contents = echoRecognizer.contentsToUpload else {
            return ModifyItemPreparation(editDecision: decision, move: .sourceMissing)
        }
        let requestedMayBeOurs = existing?.name == newFilename
        return ModifyItemPreparation(
            editDecision: decision,
            move: .recreate(contents: contents, requestedMayBeOurs: requestedMayBeOurs)
        )
    }
}
