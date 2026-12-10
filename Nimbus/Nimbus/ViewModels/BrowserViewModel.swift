import Foundation
import Observation
import RcloneKit
import SwiftUI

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
        }
    }
}

/// The question the browser asks before it deletes an item. Deleting goes
/// straight to the cloud, and a folder takes everything in it along.
struct DeleteConfirmation: Equatable, Sendable {
    let path: String
    let name: String
    let isDir: Bool

    init(file: FileItem) {
        path = file.path
        name = file.name.isEmpty ? file.path : file.name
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
    private(set) var files: [FileItem] = []
    private(set) var isLoading = false
    /// True once a listing has kept the user waiting past `slowAfter`.
    private(set) var isSlow = false
    static let slowAfter: Duration = .seconds(8)
    /// Shared with Finder's listings (`DomainFS.listTimeout`).
    static let listTimeout: TimeInterval = DomainFS.listTimeout
    private(set) var error: BrowserError?

    var remote: String = ""
    var path: String = ""
    var viewMode: ViewMode = .list
    var sortField: SortField = .name
    var sortAscending: Bool = true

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
    var renameText = ""
    /// Changes each time Rename is asked for, so the alert's field is a new
    /// one that starts from `renameText`.
    private(set) var renameAttempt = 0
    /// Set while the browser asks whether to delete; nothing is deleted
    /// until `confirmDelete()`.
    var pendingDelete: DeleteConfirmation?

    private(set) var pathHistory: [String] = [""]
    private(set) var historyIndex: Int = 0

    private let client: RcloneClient
    private var cache: [String: [FileItem]] = [:]

    init(client: RcloneClient) {
        self.client = client
    }

    var sortedFiles: [FileItem] {
        let sorted = files.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir }

            switch sortField {
            case .name:
                return sortAscending
                    ? a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                    : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedDescending
            case .size:
                return sortAscending ? a.size < b.size : a.size > b.size
            case .modified:
                let aTime = a.modTime ?? .distantPast
                let bTime = b.modTime ?? .distantPast
                return sortAscending ? aTime < bTime : aTime > bTime
            }
        }
        return sorted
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
        let cacheKey = "\(remote):\(path)"
        if let cached = cache[cacheKey] {
            files = cached
        }

        isLoading = true
        isSlow = false
        error = nil
        let slowTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.slowAfter)
            if !Task.isCancelled { self?.isSlow = true }
        }
        defer {
            slowTimer.cancel()
            isLoading = false
            isSlow = false
        }

        let checking = remote
        if let result = try? await client.hasFixedTopLevel(fs: "\(checking):"), checking == remote {
            hasFixedTopLevel = result
        }

        do {
            let result = try await client.listFiles(fs: fs, remote: path, timeout: Self.listTimeout)
            // rclone returns each item's Path relative to the listed directory
            // (e.g. just the filename when listing a flat folder). Two files with
            // the same display name at the same level therefore produce identical
            // Path values, which triggers the SwiftUI ForEach duplicate-ID warning.
            // Stamp each item with a qualifiedRemotePath in the form
            // `remote:dir/name` so the SwiftUI identity is globally unique.
            // The original `path` is left untouched because it is what the rclone
            // API expects for delete/rename/copy operations.
            let currentDir = path  // capture before potential mutation
            let qualifiedFiles = result.map { item in
                let qualifiedPath = currentDir.isEmpty
                    ? "\(remote):\(item.path)"
                    : "\(remote):\(currentDir)/\(item.path)"
                return FileItem(
                    path: item.path,
                    name: item.name,
                    size: item.size,
                    mimeType: item.mimeType,
                    modTime: item.modTime,
                    isDir: item.isDir,
                    fileID: item.fileID,
                    qualifiedRemotePath: qualifiedPath
                )
            }
            files = qualifiedFiles
            cache[cacheKey] = qualifiedFiles
            applyPendingSelection()
        } catch {
            self.error = NimbusError.classify(error)
        }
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
        for itemPath in paths {
            if let file = files.first(where: { $0.path == itemPath }) {
                if file.isDir {
                    try await client.purge(fs: fs, remote: itemPath)
                } else {
                    try await client.deleteFile(fs: fs, remote: itemPath)
                }
            }
        }
        selection.clear()
        await loadFiles()
    }

    func requestDelete(_ file: FileItem) {
        pendingDelete = DeleteConfirmation(file: file)
    }

    func cancelDelete() {
        pendingDelete = nil
    }

    func confirmDelete() async throws {
        guard let pending = pendingDelete else { return }
        pendingDelete = nil
        try await deleteItems(paths: [pending.path])
    }

    /// Asks for a new name for `file`, starting from its current one.
    func beginRename(_ file: FileItem) {
        renameText = file.name
        renameAttempt += 1
        renamingFile = file
    }

    /// Closes the Rename alert. `renameText` is left as it is: the next
    /// `beginRename(_:)` replaces it.
    func endRename() {
        renamingFile = nil
    }

    func renameItem(oldPath: String, newName: String) async throws {
        if FixedTopLevelPolicy.isTopLevelPath(oldPath), try await client.hasFixedTopLevel(fs: fs) {
            throw BrowserActionError.fixedTopLevelRename
        }
        let parentPath = oldPath.contains("/")
            ? String(oldPath[oldPath.startIndex..<oldPath.lastIndex(of: "/")!])
            : ""
        let newPath = parentPath.isEmpty ? newName : "\(parentPath)/\(newName)"
        // rclone's movefile replaces whatever is at the destination. A change
        // of case only is the same item on case-insensitive providers, so it
        // is left to the provider.
        let oldName = parentPath.isEmpty ? oldPath : String(oldPath[oldPath.index(after: oldPath.lastIndex(of: "/")!)...])
        if newName.lowercased() != oldName.lowercased(),
           try await client.exists(fs: fs, remote: newPath) {
            throw BrowserActionError.nameTaken(newName)
        }
        try await client.moveFile(
            srcFs: fs, srcRemote: oldPath,
            dstFs: fs, dstRemote: newPath
        )
        await loadFiles()
    }
}
