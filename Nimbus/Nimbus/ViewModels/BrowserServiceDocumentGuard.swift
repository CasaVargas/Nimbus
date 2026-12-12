import Foundation
import RcloneKit

/// Refuses the browser's renames and moves that would lose a service document
/// (an online document such as a Google Doc).
///
/// rclone moves a file server-side only when it can. A document renamed to a
/// different export extension, or moved into another member of a combined
/// cloud, can't be: rclone then copies the export and deletes the original,
/// which trashes the document. The browser shows plain Drive (`.docx`
/// exports), so it needs its own check, built on the same
/// `ServiceDocumentPolicy` Finder uses.
struct BrowserServiceDocumentGuard: Sendable {
    /// A file, and whether the call that returned it asked for hashes (a
    /// listing keeps what it asked for, whatever the capabilities say now).
    struct Found: Sendable {
        let file: FileItem
        let md5Requested: Bool
    }

    /// The file at a path, if there is one.
    typealias Lookup = @Sendable (_ path: String) async throws -> Found?

    private let router: MemberRouter
    private let remote: String

    /// `entries` is what the browser routes `remote`'s paths with
    /// (`BrowserViewModel.capabilityEntries`).
    init(remote: String, entries: [String: CloudCapabilities.Entry]) {
        self.remote = remote
        router = MemberRouter(remoteName: remote, entries: entries)
    }

    /// Throws `BrowserActionError` when moving `sourcePath` to
    /// `destinationPath` (the item's full path afterwards) would lose a
    /// service document. A new name makes the extension matter; a new parent
    /// in another member makes the move a copy and delete. `lookup` is asked
    /// only when one of those could refuse, so moving within one member costs
    /// no call, and a rename never counts as a change of member.
    func check(sourcePath: String, destinationPath: String, lookup: Lookup) async throws {
        let source = router.routing(sourcePath).leaf
        let destination = router.routing(destinationPath).leaf
        let changesName = (sourcePath as NSString).lastPathComponent != (destinationPath as NSString).lastPathComponent
        let changesParent = (sourcePath as NSString).deletingLastPathComponent
            != (destinationPath as NSString).deletingLastPathComponent
        let changesMember = changesParent && !ServiceDocumentPolicy.isSameMember(source, destination)

        guard ServiceDocumentPolicy.canHoldServiceDocuments(backendType: source.backendType),
              changesName || changesMember,
              let found = try await lookup(sourcePath),
              source.isServiceDocument(found.file, md5Requested: found.md5Requested) else { return }
        let file = found.file
        if changesMember {
            throw BrowserActionError.serviceDocumentMove(file.name)
        }
        let destinationName = (destinationPath as NSString).lastPathComponent
        if !ServiceDocumentPolicy.allowsRename(from: file.name, to: destinationName, mimeType: file.mimeType) {
            throw BrowserActionError.serviceDocumentRename(file.name)
        }
    }

    /// The lookup the rename uses (and a drag will): the listing the browser
    /// already holds when it asked for every hash the file's backend gives
    /// (the MD5 tells a plain `.webloc` from a Google link), else one
    /// `operations/stat` asking for them.
    func lookup(client: RcloneClient, listed: [FileItem], listedWithMD5: Bool) -> Lookup {
        let router = router
        let remote = remote
        return { path in
            let hashTypes = router.routing(path).leaf.hashTypes
            if listedWithMD5 || !hashTypes.contains("md5"),
               let file = listed.first(where: { $0.path == path }) {
                return Found(file: file, md5Requested: listedWithMD5)
            }
            return try await client.item(fs: "\(remote):", remote: path, hashTypes: hashTypes)
                .map { Found(file: $0, md5Requested: hashTypes.contains("md5")) }
        }
    }
}
