import Foundation
import RcloneKit

/// Paste and Duplicate in the browser: which items are copied where, under
/// which names, and the rclone calls that do it. Copies stay on the cloud
/// side (`operations/copyfile` for a file, `sync/copy` for a folder); nothing
/// passes through this Mac unless rclone has to move bytes between clouds.
enum BrowserPaste {
    /// One item to copy into `folder` as `name`.
    struct Copy: Equatable, Sendable {
        let source: NimbusFileRef
        let folder: DropIntent.DropTarget
        let name: String

        var destinationPath: String { folder.path.isEmpty ? name : "\(folder.path)/\(name)" }
    }

    struct Plan: Equatable {
        var copies: [Copy] = []
        /// Names the destination folder already has. A paste asks what to do
        /// with those before it starts.
        var existingNames: [String] = []
        /// Folders that would be copied into themselves. They are left out.
        var intoItself: [NimbusFileRef] = []
    }

    /// Plans pasting `refs` into `folder`, whose listing holds `existingNames`.
    /// An item pasted into the folder it came from gets a copy name, as
    /// Duplicate does in Finder. Names are compared ignoring case, because
    /// several clouds treat "A.txt" and "a.txt" as the same file.
    static func plan(
        _ refs: [NimbusFileRef],
        into folder: DropIntent.DropTarget,
        existingNames: [String],
        copyName: (String, Int) -> String = localizedCopyName
    ) -> Plan {
        var plan = Plan()
        var taken = Set(existingNames.map { $0.lowercased() })
        for ref in refs {
            let name = (ref.path as NSString).lastPathComponent
            let sameCloud = ref.remoteName == folder.remote
            if ref.isDir, sameCloud, folder.path == ref.path || folder.path.hasPrefix(ref.path + "/") {
                plan.intoItself.append(ref)
                continue
            }
            let newName: String
            if sameCloud, (ref.path as NSString).deletingLastPathComponent == folder.path {
                newName = duplicateName(for: name, isDirectory: ref.isDir, taken: taken, copyName: copyName)
            } else {
                if taken.contains(name.lowercased()) { plan.existingNames.append(name) }
                newName = name
            }
            taken.insert(newName.lowercased())
            plan.copies.append(Copy(source: ref, folder: folder, name: newName))
        }
        return plan
    }

    /// Finder's name for a copy next to the original: "name copy.ext", then
    /// "name copy 2.ext" and so on, until one isn't in `taken` (lowercased).
    /// A folder's name keeps its dots.
    static func duplicateName(
        for name: String,
        isDirectory: Bool,
        taken: Set<String>,
        copyName: (String, Int) -> String = localizedCopyName
    ) -> String {
        let ext = isDirectory ? "" : (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = 1
        while true {
            let candidate = copyName(base, number) + (ext.isEmpty ? "" : ".\(ext)")
            if !taken.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }

    /// "report copy", "report copy 2": the words Finder uses, in the app's language.
    static func localizedCopyName(_ base: String, _ number: Int) -> String {
        number == 1
            ? String(localized: "Duplicate file name", defaultValue: "\(base) copy",
                     comment: "Name of a copy of a file or folder made next to the original, like Finder's. The text is the original's name without its extension.")
            : String(localized: "Duplicate file name with number", defaultValue: "\(base) copy \(number)",
                     comment: "Name of a further copy of a file or folder next to the original, like Finder's. First: the original's name without its extension. Second: the number of the copy, 2 or more.")
    }

    enum Request: Equatable {
        case file(CopyFileRequest)
        case folder(SyncRequest)
    }

    /// The rclone call for one copy. The choice for existing files goes in
    /// `_config`, as on the Copy Between Clouds screen: Keep Both renames
    /// the file already there, Skip leaves it, Replace overwrites it. A
    /// folder brings its empty folders along, as in Finder.
    static func request(for copy: Copy, policy: ConflictPolicy, nimbusUUID: UUID) -> Request {
        let suffix = policy.suffix(nimbusUUID: nimbusUUID)
        let source = copy.source
        if source.isDir {
            return .folder(SyncRequest(
                operation: .copy,
                srcFs: "\(source.remoteName):\(source.path)",
                dstFs: "\(copy.folder.remote):\(copy.destinationPath)",
                suffix: suffix,
                ignoreExisting: policy.ignoresExisting,
                createEmptySrcDirs: true
            ))
        }
        return .file(CopyFileRequest(
            srcFs: "\(source.remoteName):",
            srcRemote: source.path,
            dstFs: "\(copy.folder.remote):",
            dstRemote: copy.destinationPath,
            suffix: suffix,
            ignoreExisting: policy.ignoresExisting
        ))
    }

    /// Test seam: the two rclone calls a paste makes.
    @MainActor
    protocol Rclone: AnyObject {
        func startCopyFile(_ request: CopyFileRequest) async throws -> Int
        func startSync(_ request: SyncRequest) async throws -> Int
    }

    /// Starts every copy and lists each one in Transfers.
    @MainActor
    static func run(
        _ copies: [Copy],
        policy: ConflictPolicy,
        rclone: any Rclone,
        transfers: TransferStore
    ) async throws {
        for copy in copies {
            let nimbusUUID = UUID()
            let jobId: Int
            let started: TransferRequest
            switch request(for: copy, policy: policy, nimbusUUID: nimbusUUID) {
            case .file(let request):
                jobId = try await rclone.startCopyFile(request)
                started = .copyFile(request)
            case .folder(let request):
                jobId = try await rclone.startSync(request)
                started = .sync(request)
            }
            transfers.addTransfer(
                jobId: jobId,
                operation: .copy,
                srcFs: "\(copy.source.remoteName):\(copy.source.path)",
                dstFs: "\(copy.folder.remote):\(copy.destinationPath)",
                nimbusUUID: nimbusUUID,
                request: started
            )
        }
    }
}
