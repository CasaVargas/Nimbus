import Foundation
import Observation
import RcloneKit
import SwiftUI

/// The raw value is what's stored (`AppSettings.browserViewMode`).
enum ViewMode: String {
    case list, grid, gallery
}

enum SortField: String, CaseIterable {
    case name = "Name"
    case size = "Size"
    case modified = "Modified"

    /// The words on the sort menu. The raw value is what's stored.
    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .size: String(localized: "Size")
        case .modified: String(localized: "Modified", comment: "When a file was last changed: a way to sort, and a label before the date.")
        }
    }
}

typealias BrowserError = NimbusError

enum BrowserActionError: LocalizedError, Equatable, Sendable {
    case fixedTopLevelDelete
    case fixedTopLevelRename
    case fixedTopLevelCreate
    /// Renaming would replace another item that already has the new name.
    case nameTaken(String)
    /// The new name would change or drop an online document's export
    /// extension, which makes the cloud replace the document with a copy of
    /// its export.
    case serviceDocumentRename(String)
    /// Moving an online document into another member of a combined cloud
    /// would copy its export and delete the document.
    case serviceDocumentMove(String)

    var errorDescription: String? {
        switch self {
        case .fixedTopLevelDelete:
            String(localized: "Top-level folders in this cloud are fixed by its configuration. Deleting one would erase everything inside it, so Nimbus doesn't allow it.")
        case .fixedTopLevelRename:
            String(localized: "Top-level folders in this cloud are fixed by its configuration, so Nimbus doesn't allow renaming them.")
        case .fixedTopLevelCreate:
            String(localized: "New folders can't be created at the top level of this cloud. Open one of its folders first.")
        case .nameTaken(let name):
            String(localized: "An item named “\(name)” already exists in this folder. Choose a different name.", comment: "Error when renaming a file or folder in the browser to a name that another item in the same folder already has. The placeholder is that name.")
        case .serviceDocumentRename(let name):
            String(localized: "“\(name)” is an online document. Renaming it so that its file extension changes would delete the document and leave only an exported copy. Keep the extension in the new name.", comment: "Error when renaming an online document (Google Docs, Sheets or Slides, say) in the browser to a name with a different file extension. The placeholder is the file's current name.")
        case .serviceDocumentMove(let name):
            String(localized: "“\(name)” is an online document. Moving it to another cloud inside this combined cloud would delete the document and leave only an exported copy. Copy it instead.", comment: "Error when moving an online document (Google Docs, Sheets or Slides, say) in the browser into a folder that belongs to a different cloud of a combined cloud. The placeholder is the file's name.")
        }
    }
}

/// The question the browser asks before it deletes an item. Deleting goes
/// straight to the cloud, and a folder takes everything in it along.
struct DeleteConfirmation: Equatable, Sendable {
    let path: String
    let name: String
    let isDir: Bool

    /// `displayName` is how the browser shows `file` (`BrowserViewModel.displayName(for:)`).
    init(file: FileItem, displayName: String) {
        path = file.path
        name = displayName.isEmpty ? file.path : displayName
        isDir = file.isDir
    }

    var title: String {
        String(localized: "Delete “\(name)”?", comment: "Title of the question before a file or folder is deleted in the browser. The placeholder is its name.")
    }

    var message: String {
        isDir
            ? String(localized: "The folder and everything in it are deleted in the cloud. They don't go to the Trash on this Mac.", comment: "Question before a folder is deleted in the browser.")
            : String(localized: "The file is deleted in the cloud. It doesn't go to the Trash on this Mac.", comment: "Question before a file is deleted in the browser.")
    }
}

@Observable
@MainActor
final class BrowserViewModel {
    private(set) var files: [FileItem] = [] {
        didSet { serviceDocuments.forget() }
    }
    private(set) var isLoading = false
    /// True once a listing has kept the user waiting past `slowAfter`.
    private(set) var isSlow = false
    static let slowAfter: Duration = .seconds(8)
    /// Shared with Finder's listings (`DomainFS.listTimeout`).
    static let listTimeout: TimeInterval = DomainFS.listTimeout
    private(set) var error: BrowserError?

    var remote: String = "" {
        didSet { serviceDocuments.router = router }
    }
    var path: String = ""
    var viewMode: ViewMode {
        get { settings.browserViewMode }
        set { settings.browserViewMode = newValue }
    }
    var sortField: SortField {
        get { settings.browserSortField }
        set { settings.browserSortField = newValue }
    }
    var sortAscending: Bool {
        get { settings.browserSortAscending }
        set { settings.browserSortAscending = newValue }
    }

    /// Foundation Selection<String> instance shared with FileTable / FileGrid.
    /// IDs are `FileItem.id` (matching SwiftUI's Identifiable contract on Table)
    /// — call sites resolve back to `FileItem.path` for rclone ops.
    let selection = Selection<String>()

    /// The name of an item to select once the current folder is listed
    /// (Show Destination); cleared when applied or when the folder changes.
    var pendingSelection: String?

    /// Foundation keyboard coordinator. Owns the type-to-select buffer and any
    /// keyboard bindings registered by the browser scope.
    let keyboard = KeyboardCoordinator()

    var showNewFolderDialog = false
    var newFolderName = ""
    /// Set while the browser asks for a new name; see `beginRename(_:)`.
    private(set) var renamingFile: FileItem?
    /// How `renamingFile` was shown when the rename began: the suffix the
    /// name gets back is the one whose bare name was offered, even if the
    /// capabilities change while the alert is open.
    private var renamingDocument: ServiceDocument?
    var renameText = ""
    /// Changes each time Rename is asked for, so the alert's field is a new
    /// one that starts from `renameText`.
    private(set) var renameAttempt = 0
    /// Set while the browser asks whether to delete; nothing is deleted
    /// until `confirmDelete(_:)`.
    var pendingDelete: DeleteConfirmation?

    private(set) var pathHistory: [String] = [""]
    private(set) var historyIndex: Int = 0

    @ObservationIgnored weak var statusService: RemoteStatusService?
    private let client: RcloneClient
    /// Keeps the view mode and sort order, shared by every cloud and window.
    private let settings: AppSettings
    private var cache: [String: (files: [FileItem], requestedMD5: Bool)] = [:]
    /// Whether the listing in `files` asked rclone for MD5 hashes. Without
    /// them a plain `.webloc` can't be told from a service link, so what
    /// counts as a service document follows what was asked then, not what the
    /// capabilities say now.
    private var filesRequestedMD5 = false {
        didSet { serviceDocuments.md5Requested = filesRequestedMD5 }
    }
    /// Counts `loadFiles` calls: a listing that returns after a newer one
    /// started (another folder, or the same one asked again with MD5) is
    /// dropped instead of replacing the newer one.
    private var loadGeneration = 0
    /// Whether the listing rclone is answering now asked for MD5; nil while
    /// no listing has been asked for yet.
    private var pendingListingRequestedMD5: Bool?

    /// What the browser routes paths with: which cloud and backend each path
    /// reaches (a combine's members, an alias's target). The app's own
    /// picture, built from the saved configs and never persisted; the
    /// default is what the app last saved for Finder.
    private(set) var capabilityEntries: [String: CloudCapabilities.Entry] {
        didSet { serviceDocuments.router = router }
    }

    let serviceDocuments: ServiceDocuments

    init(client: RcloneClient, settings: AppSettings, capabilityEntries: [String: CloudCapabilities.Entry] = CloudCapabilities.shared?.entries() ?? [:]) {
        self.settings = settings
        self.client = client
        self.capabilityEntries = capabilityEntries
        self.serviceDocuments = ServiceDocuments(
            router: MemberRouter(remoteName: "", entries: capabilityEntries),
            md5Requested: false
        )
    }

    /// The entries for `remotes`, follows alias and combine chains across the
    /// whole list. A combine's members are known only once `CloudMonitor` has
    /// saved its `fixedTopLevel`; until then it is unrouted and nothing in it
    /// is offered or moved on a guess.
    static func capabilityEntries(from remotes: [Remote]) -> [String: CloudCapabilities.Entry] {
        let saved = CloudCapabilities.shared?.entries() ?? [:]
        return CloudCapabilities.entries(from: remotes, fixedTopLevel: saved.mapValues(\.fixedTopLevel))
    }

    /// Takes new `entries`. A listing made, or still running, before they
    /// asked for MD5 is made again, once, so its links are classified by
    /// their hashes.
    func updateCapabilityEntries(_ entries: [String: CloudCapabilities.Entry]) async {
        capabilityEntries = entries
        guard router.listing(path).leaf.requestsMD5 else { return }
        // A listing not yet asked for reads the new entries itself.
        let listedWithoutMD5 = isLoading
            ? pendingListingRequestedMD5 == false
            : !files.isEmpty && !filesRequestedMD5
        if listedWithoutMD5 {
            await loadFiles()
        }
    }

    private var router: MemberRouter {
        MemberRouter(remoteName: remote, entries: capabilityEntries)
    }

    /// The name the browser shows for `file`: a service document's without its
    /// export suffix. Paths and transfers keep `file.name`.
    func displayName(for file: FileItem) -> String {
        file.displayName(serviceDocuments.document(for: file))
    }

    /// The file name that the Rename alert's `renameText` gives: itself,
    /// except that a service document gets its export suffix back. Nil while
    /// no rename is open or the text is blank.
    var renamedFileName: String? {
        guard renamingFile != nil, !renameTextIsBlank else { return nil }
        guard let document = renamingDocument else { return renameText }
        return document.fileName(forTyped: renameText)
    }

    var renameTextIsBlank: Bool {
        renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// How Open handles `items`: a lone folder is navigated into; otherwise
    /// folders are skipped and each file gets its own route.
    func openPlan(for items: [FileItem], isInFinder: Bool) -> BrowserOpenPlan {
        if items.count == 1, let folder = items.first, folder.isDir {
            return .navigate(path: folder.path)
        }
        return .open(items.filter { !$0.isDir }.map { file in
            let route = BrowserOpenRoute.route(
                isServiceDocument: serviceDocuments.isServiceDocument(file),
                webURL: serviceDocuments.document(for: file)?.target.url,
                isInFinder: isInFinder
            )
            return (file, route)
        })
    }

    /// Throws when moving `sourcePath` to `destinationPath` would lose a
    /// service document (`BrowserServiceDocumentGuard`).
    func checkServiceDocumentMove(sourcePath: String, destinationPath: String) async throws {
        let guardian = BrowserServiceDocumentGuard(remote: remote, entries: capabilityEntries)
        try await guardian.check(
            sourcePath: sourcePath, destinationPath: destinationPath,
            lookup: guardian.lookup(client: client, listed: files, listedWithMD5: filesRequestedMD5))
    }

    var sortedFiles: [FileItem] {
        // Names are looked up once per file, not once per comparison.
        let entries = files.map { (file: $0, name: displayName(for: $0)) }
        let sorted = entries.sorted { a, b in
            if a.file.isDir != b.file.isDir { return a.file.isDir }

            switch sortField {
            case .name:
                let order = a.name.localizedCaseInsensitiveCompare(b.name)
                return order == (sortAscending ? .orderedAscending : .orderedDescending)
            case .size:
                return sortAscending ? a.file.size < b.file.size : a.file.size > b.file.size
            case .modified:
                let aTime = a.file.modTime ?? .distantPast
                let bTime = b.file.modTime ?? .distantPast
                return sortAscending ? aTime < bTime : aTime > bTime
            }
        }
        return sorted.map(\.file)
    }

    var canGoBack: Bool { historyIndex > 0 }
    var canGoForward: Bool { historyIndex < pathHistory.count - 1 }

    var pathComponents: [(name: String, path: String)] {
        var components: [(String, String)] = [("\(remote):", "")]
        let parts = path.split(separator: "/")
        var accumulated = ""
        for part in parts {
            accumulated += (accumulated.isEmpty ? "" : "/") + part
            components.append((String(part), accumulated))
        }
        return components
    }

    var fs: String { "\(remote):" }

    /// True when this remote's top-level entries are fixed by its
    /// configuration and cannot be created, renamed, moved, or deleted.
    private(set) var hasFixedTopLevel = false

    /// The listing shows those top-level folders: don't offer to change them.
    var protectsTopLevel: Bool { hasFixedTopLevel && path.isEmpty }

    func loadFiles() async {
        loadGeneration += 1
        let generation = loadGeneration
        // The folder this call lists, even if the browser moves on meanwhile.
        let remote = remote
        let path = path
        let cacheKey = "\(remote):\(path)"
        if let cached = cache[cacheKey] {
            files = cached.files
            filesRequestedMD5 = cached.requestedMD5
        }

        isLoading = true
        isSlow = false
        error = nil
        pendingListingRequestedMD5 = nil
        let slowTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.slowAfter)
            if !Task.isCancelled, self?.loadGeneration == generation { self?.isSlow = true }
        }
        defer {
            slowTimer.cancel()
            if generation == loadGeneration {
                isLoading = false
                isSlow = false
                pendingListingRequestedMD5 = nil
            }
        }

        let fixedTopLevel = try? await client.hasFixedTopLevel(fs: "\(remote):")
        guard generation == loadGeneration else { return }
        if let fixedTopLevel { hasFixedTopLevel = fixedTopLevel }

        do {
            let hashTypes = MemberRouter(remoteName: remote, entries: capabilityEntries).listing(path).leaf.hashTypes
            let requestedMD5 = hashTypes.contains("md5")
            pendingListingRequestedMD5 = requestedMD5
            let result = try await client.listFiles(
                fs: "\(remote):", remote: path, hashTypes: hashTypes, timeout: Self.listTimeout)
            guard generation == loadGeneration else { return }
            statusService?.listingSucceeded(remote)
            // rclone returns each item's Path from the root of the remote
            // (`dir/name`), which is what delete, rename and copy take. Stamp
            // each item with `remote:dir/name` as well: it names the item
            // across clouds, and Quick Look, Share and thumbnails download
            // from it. Don't prefix the listed folder again.
            let qualifiedFiles = result.map { item in
                item.relocated(path: item.path, qualifiedRemotePath: "\(remote):\(item.path)")
            }
            files = qualifiedFiles
            filesRequestedMD5 = requestedMD5
            cache[cacheKey] = (qualifiedFiles, requestedMD5)
            applyPendingSelection()
        } catch where generation == loadGeneration {
            self.error = NimbusError.classify(error)
        } catch {}
    }

    /// Selects `pendingSelection` when it's in the listing, then clears it.
    private func applyPendingSelection() {
        guard let name = pendingSelection else { return }
        pendingSelection = nil
        let ordered = sortedFiles
        guard let item = ordered.first(where: { $0.name == name }) else { return }
        selection.select(item.id, in: ordered.map(\.id))
    }

    func navigateTo(path newPath: String, selecting name: String? = nil) async {
        selection.clear()
        pendingSelection = name
        let cacheKey = "\(remote):\(newPath)"
        if cache[cacheKey] == nil {
            files = []
            filesRequestedMD5 = false
        }
        path = newPath

        if historyIndex < pathHistory.count - 1 {
            pathHistory = Array(pathHistory[0...historyIndex])
        }
        pathHistory.append(newPath)
        historyIndex = pathHistory.count - 1

        await loadFiles()
    }

    func goBack() async {
        guard canGoBack else { return }
        pendingSelection = nil
        historyIndex -= 1
        path = pathHistory[historyIndex]
        selection.clear()
        await loadFiles()
    }

    func goForward() async {
        guard canGoForward else { return }
        pendingSelection = nil
        historyIndex += 1
        path = pathHistory[historyIndex]
        selection.clear()
        await loadFiles()
    }

    func createFolder(name: String) async throws {
        if path.isEmpty, try await client.hasFixedTopLevel(fs: fs) {
            throw BrowserActionError.fixedTopLevelCreate
        }
        let folderPath = path.isEmpty ? name : "\(path)/\(name)"
        try await client.createFolder(fs: fs, remote: folderPath)
        await loadFiles()
    }

    func deleteItems(paths: [String]) async throws {
        // Purging a fixed top-level folder can wipe its entire backing storage.
        if paths.contains(where: FixedTopLevelPolicy.isTopLevelPath), try await client.hasFixedTopLevel(fs: fs) {
            throw BrowserActionError.fixedTopLevelDelete
        }
        do {
            for itemPath in paths {
                if let file = files.first(where: { $0.path == itemPath }) {
                    if file.isDir {
                        // As a job: a large folder takes longer than one request may.
                        try await client.purgeAndWait(fs: fs, remote: itemPath)
                    } else {
                        try await client.deleteFile(fs: fs, remote: itemPath)
                    }
                }
            }
        } catch {
            // Part of it may be gone already.
            await loadFiles()
            throw error
        }
        selection.clear()
        await loadFiles()
    }

    func requestDelete(_ file: FileItem) {
        pendingDelete = DeleteConfirmation(file: file, displayName: displayName(for: file))
    }

    func cancelDelete() {
        pendingDelete = nil
    }

    /// Takes what the alert asked about: SwiftUI closes the alert, which
    /// calls `cancelDelete()`, before a task its button starts gets to run.
    func confirmDelete(_ pending: DeleteConfirmation) async throws {
        pendingDelete = nil
        try await deleteItems(paths: [pending.path])
    }

    /// Asks for a new name for `file`, starting from its current one.
    func beginRename(_ file: FileItem) {
        let document = serviceDocuments.document(for: file)
        renameText = file.displayName(document)
        renameAttempt += 1
        renamingFile = file
        renamingDocument = document
    }

    /// Closes the Rename alert. `renameText` is left as it is: the next
    /// `beginRename(_:)` replaces it.
    func endRename() {
        renamingFile = nil
        renamingDocument = nil
    }

    func renameItem(oldPath: String, newName: String) async throws {
        if FixedTopLevelPolicy.isTopLevelPath(oldPath), try await client.hasFixedTopLevel(fs: fs) {
            throw BrowserActionError.fixedTopLevelRename
        }
        let parentPath = oldPath.contains("/")
            ? String(oldPath[oldPath.startIndex..<oldPath.lastIndex(of: "/")!])
            : ""
        let newPath = parentPath.isEmpty ? newName : "\(parentPath)/\(newName)"
        try await checkServiceDocumentMove(sourcePath: oldPath, destinationPath: newPath)
        // rclone's movefile replaces whatever is at the destination. A change
        // of case only is the same item on case-insensitive providers, so it
        // is left to the provider.
        let oldName = parentPath.isEmpty ? oldPath : String(oldPath[oldPath.index(after: oldPath.lastIndex(of: "/")!)...])
        if newName.lowercased() != oldName.lowercased(),
           try await client.exists(fs: fs, remote: newPath) {
            throw BrowserActionError.nameTaken(newName)
        }
        if files.first(where: { $0.path == oldPath })?.isDir == true {
            // movefile moves single files only. `Immutable` never replaces.
            try await client.runJobAndWait("sync/move", params: [
                "srcFs": "\(fs)\(oldPath)",
                "dstFs": "\(fs)\(newPath)",
                "deleteEmptySrcDirs": true,
                "createEmptySrcDirs": true,
                "_config": ["Immutable": true],
            ])
        } else {
            try await client.moveFile(
                srcFs: fs, srcRemote: oldPath,
                dstFs: fs, dstRemote: newPath
            )
        }
        await loadFiles()
    }
}
