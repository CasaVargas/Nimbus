import SwiftUI
import RcloneKit

enum FileAction {
    case open
    /// Open in the web browser, for a Google document (`ServiceOpenKind`).
    case openInService
    case rename
    case delete
    case bookmark
    case download
    /// Download… to a folder on this Mac, through rclone.
    case downloadToMac
    case evict
    case share
    case revealInFinder
    case copyPath
    /// Puts the item, or the selection it is part of, on the clipboard.
    case copy
    /// Copies the item, or the selection it is part of, next to the original.
    case duplicate
}

struct FileContextMenu: View {
    let file: FileItem
    let onAction: (FileAction) -> Void
    /// False for fixed top-level folders.
    var allowsModifying = true
    /// True while the cloud is shown in Finder: offers Show in Finder.
    var isInFinder = false
    /// How a file is shown when it is a Google document: its bare name, kind
    /// and icon, and the Open in menu item.
    var googleDocument: (FileItem) -> GoogleDocumentDisplay? = { _ in nil }

    var body: some View {
        Button(String(localized: "Open", comment: "Menu item that opens a file or folder. A verb.")) { onAction(.open) }
        if let kind = googleDocument(file)?.target.kind {
            Button(kind.label) { onAction(.openInService) }
        }
        if file.isDir {
            Button {
                onAction(.bookmark)
            } label: {
                Label("Add to Bookmarks", systemImage: "folder.badge.star")
            }
        }
        Button {
            onAction(.downloadToMac)
        } label: {
            Label(String(localized: "Download to Mac", defaultValue: "Download…", comment: "Menu item that downloads the selected files and folders to a folder on this Mac, after asking which. A verb."), systemImage: "square.and.arrow.down")
        }
        // Download Now / Remove Local Copy are intentionally absent until
        // the NSFileProviderManager materialize/evict calls are wired —
        // dead menu items erode trust faster than missing ones.
        if !file.isDir {
            Button {
                onAction(.share)
            } label: {
                Label(String(localized: "Share…", comment: "Menu item or button that opens macOS's share menu for files. A verb."), systemImage: "square.and.arrow.up")
            }
        }
        Divider()
        if isInFinder {
            Button(FinderIntegration.showItemTitle) { onAction(.revealInFinder) }
        }
        Button(FinderIntegration.copyPathTitle) { onAction(.copyPath) }
        Button(Self.copyTitle) { onAction(.copy) }
        if allowsModifying {
            Button(Self.duplicateTitle) { onAction(.duplicate) }
            Divider()
            Button("Rename") { onAction(.rename) }
            Divider()
            Button(String(localized: "Delete", comment: "Menu item that deletes files or folders from the cloud they are in."), role: .destructive) { onAction(.delete) }
        }
    }

    static var copyTitle: String {
        String(localized: "Copy items", defaultValue: "Copy",
               comment: "Menu item that copies the selected files and folders, to paste them into another folder or cloud. A verb.")
    }

    static var duplicateTitle: String {
        String(localized: "Duplicate items", defaultValue: "Duplicate",
               comment: "Menu item that makes a copy of the selected files and folders next to the originals, like Finder's. A verb.")
    }
}
