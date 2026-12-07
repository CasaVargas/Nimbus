import SwiftUI

/// Actions the frontmost browser exposes to the menu bar. Published by
/// `BrowserView` via `.focusedSceneValue`; consumed by `AppCommands` so the
/// File/Go/View menus operate on whichever browser has focus.
struct BrowserMenuActions {
    var canGoBack: Bool
    var canGoForward: Bool
    var viewMode: ViewMode
    var goBack: () -> Void
    var goForward: () -> Void
    var newFolder: () -> Void
    var canCreateFolder = true
    var upload: () -> Void
    var canUpload = true
    /// File > Duplicate: copies the selection next to the originals.
    var duplicate: () -> Void = {}
    var canDuplicate = false
    var refresh: () -> Void
    var setViewMode: (ViewMode) -> Void
    /// Download… for the selection; false while nothing is selected.
    var canDownload = false
    var download: () -> Void = {}
}

extension FocusedValues {
    @Entry var browserActions: BrowserMenuActions?
    @Entry var sidebarSelection: Binding<SidebarSelection?>?
}

/// The app's menu bar. New Window is deliberately replaced — a second
/// window sharing one daemon/mount state is untested territory — and its
/// ⌘N goes to New Folder, matching the in-app "use ⌘N" copy.
struct AppCommands: Commands {
    let updater: UpdaterService
    @FocusedValue(\.browserActions) private var browser
    @FocusedValue(\.sidebarSelection) private var sidebarSelection

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            CheckForUpdatesButton(updater: updater)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Folder") { browser?.newFolder() }
                .keyboardShortcut("n")
                .disabled(browser == nil || browser?.canCreateFolder == false)
            Button(String(localized: "Download to Mac", defaultValue: "Download…", comment: "Menu item that downloads the selected files and folders to a folder on this Mac, after asking which. A verb.")) { browser?.download() }
                .disabled(browser?.canDownload != true)
            Button(String(localized: "Upload…", comment: "Toolbar button and File menu item: chooses files or folders on this Mac and uploads them to the folder shown.")) { browser?.upload() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(browser == nil || browser?.canUpload == false)
        }

        CommandGroup(after: .newItem) {
            Divider()
            Button(FileContextMenu.duplicateTitle) { browser?.duplicate() }
                .keyboardShortcut("d")
                .disabled(!(browser?.canDuplicate ?? false))
        }

        CommandGroup(after: .toolbar) {
            Button(String(localized: "as List", comment: "Item in the View menu, like the Finder's: shows the files as a list.")) { browser?.setViewMode(.list) }
                .keyboardShortcut("1")
                .disabled(browser == nil)
            Button(String(localized: "as Grid", comment: "Item in the View menu, like the Finder's: shows the files as a grid.")) { browser?.setViewMode(.grid) }
                .keyboardShortcut("2")
                .disabled(browser == nil)
            Button(String(localized: "as Gallery", comment: "Item in the View menu, like the Finder's: shows the files as a gallery.")) { browser?.setViewMode(.gallery) }
                .keyboardShortcut("3")
                .disabled(browser == nil)
            Divider()
            Button("Refresh") { browser?.refresh() }
                .keyboardShortcut("r")
                .disabled(browser == nil)
        }

        CommandMenu(String(localized: "Go", comment: "Title of the menu bar menu that moves between places in Nimbus, like the Finder's Go menu.")) {
            Button(String(localized: "Back", comment: "Button or menu item: goes back to the previous step or folder.")) { browser?.goBack() }
                .keyboardShortcut("[")
                .disabled(!(browser?.canGoBack ?? false))
            Button(String(localized: "Forward", comment: "Toolbar button and menu item: goes forward to the folder the person came back from, the opposite of Back.")) { browser?.goForward() }
                .keyboardShortcut("]")
                .disabled(!(browser?.canGoForward ?? false))
            Divider()
            Button(String(localized: "Home", comment: "The name of Nimbus's first screen.")) { sidebarSelection?.wrappedValue = .home }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button(String(localized: "Copy Between Clouds", comment: "Name of the screen that copies files from one cloud or folder to another. Copy is a verb.")) { sidebarSelection?.wrappedValue = .copySync }
                .keyboardShortcut("4", modifiers: [.command, .shift])
            Button("Compare Folders") { sidebarSelection?.wrappedValue = .compare }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Backups") { sidebarSelection?.wrappedValue = .backups }
                .keyboardShortcut("b", modifiers: [.command, .shift])
        }
    }
}

/// A view, so the item's enabled state follows the updater.
private struct CheckForUpdatesButton: View {
    let updater: UpdaterService

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}
