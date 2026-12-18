import Foundation
import RcloneKit

/// What the Copy Between Clouds screen asks for beyond a source and a
/// destination. The "existing files" choice applies to a copy; the removal
/// limit and the versions folder apply to a sync.
struct CopySyncOptions: Equatable, Sendable {
    /// Same meaning as for a drag and drop: Keep Both, Skip or Replace.
    var conflictPolicy: ConflictPolicy = .rename
    /// A sync stops after removing this many files; nil means no limit.
    var removalLimit: Int? = Self.defaultRemovalLimit
    /// Where a sync keeps the files it replaces or removes; nil keeps none.
    var versions: BackupJob.Versions.Location?

    static let defaultRemovalLimit = 100
}

/// The one place the Copy Between Clouds screen becomes an rclone call.
/// Preview and Start both come from here, so a preview can't drift from the
/// run. It reuses `BackupRequest`'s stamp and versions rule. Empty folders
/// come along, as in Finder (backups leave that off).
enum CopySyncRequest {
    static func make(
        operation: TransferOperation,
        source: TransferEndpoint,
        destination: TransferEndpoint,
        options: CopySyncOptions,
        dryRun: Bool = false,
        nimbusUUID: UUID,
        stamp: String
    ) -> SyncRequest {
        switch operation {
        case .sync:
            let versions = versionsEndpoint(destination: destination, location: options.versions)
            var excludes: [String] = []
            if case .insideDestination = options.versions {
                excludes.append(BackupRequest.versionsExcludeRule)
            }
            return SyncRequest(
                operation: .sync,
                srcFs: source.fs,
                dstFs: destination.fs,
                dryRun: dryRun,
                backupDir: versions?.appending(stamp).fs,
                maxDelete: options.removalLimit,
                excludeRules: excludes,
                createEmptySrcDirs: true
            )
        case .copy, .move, .upload, .download, .delete, .rename, .createFolder:
            return SyncRequest(
                operation: .copy,
                srcFs: source.fs,
                dstFs: destination.fs,
                dryRun: dryRun,
                suffix: options.conflictPolicy.suffix(nimbusUUID: nimbusUUID),
                ignoreExisting: options.conflictPolicy.ignoresExisting,
                createEmptySrcDirs: true
            )
        }
    }

    static func versionsEndpoint(
        destination: TransferEndpoint,
        location: BackupJob.Versions.Location?
    ) -> TransferEndpoint? {
        switch location {
        case nil: nil
        case .insideDestination?: destination.appending(BackupJob.versionsFolderName)
        case .custom(let endpoint)?: endpoint
        }
    }

    /// Why a sync's versions folder can't be used, or nil. The same rules as
    /// the backup editor.
    static func versionsProblem(destination: TransferEndpoint?, location: BackupJob.Versions.Location?) -> String? {
        guard case .custom(let folder)? = location, let destination else { return nil }
        if folder.cloudName != destination.cloudName {
            return String(localized: "Versions must be kept in the same place as the destination.")
        }
        if folder.contains(destination) || destination.contains(folder) {
            return String(localized: "The versions folder can't be inside the destination, or contain it.")
        }
        return nil
    }
}
