import AppKit
import SwiftUI

/// What the selection allows, as the File and Edit menus see it. Plain data
/// with the enable rules as properties, so they can be tested without a view.
struct BrowserFileMenuState {
    /// How many of the listed items are selected.
    var selectionCount = 0
    /// How many of those are files rather than folders.
    var selectedFileCount = 0
    /// False at a fixed top level, where nothing can be renamed or deleted.
    var allowsModifying = true
    var isInFinder = false
    /// Whether this browser has an inspector to show.
    var hasInfo = false
    /// Whether the inspector is showing: Get Info then hides it.
    var isShowingInfo = false
    /// An alert, sheet or error is up: no file command applies behind it.
    var isBlocked = false
    /// The kind of Google document the selected item is, if it is one.
    var serviceOpenKind: ServiceOpenKind?
    /// Whether the selected item is a Google document that Export As… applies to.
    var exportsSelection = false

    private var hasOneSelected: Bool { !isBlocked && selectionCount == 1 }

    /// A lone item, or a selection with a file in it: folders only open one at a time.
    var canOpen: Bool { !isBlocked && (selectionCount == 1 || selectedFileCount > 0) }
    /// The Open in Google … item File offers: only for a single selection.
    var openInServiceKind: ServiceOpenKind? { selectionCount == 1 ? serviceOpenKind : nil }
    var canOpenInService: Bool { !isBlocked && openInServiceKind != nil }
    /// File offers Export As… in place of Download… for a single Google document.
    var showsExport: Bool { selectionCount == 1 && exportsSelection }
    var canExport: Bool { !isBlocked && showsExport }
    /// Get Info shows the inspector for a selection, and hides it again.
    var canGetInfo: Bool { !isBlocked && hasInfo && (isShowingInfo || selectionCount > 0) }
    var canRename: Bool { hasOneSelected && allowsModifying }
    var canQuickLook: Bool { !isBlocked && selectedFileCount > 0 }
    var canShowInFinder: Bool { hasOneSelected && isInFinder }
    var canDelete: Bool { hasOneSelected && allowsModifying }
    var canCopyPath: Bool { hasOneSelected && isInFinder }
    var canCopyNimbusLink: Bool { hasOneSelected }
}

/// Whether text is being edited, in which case menu key equivalents such as
/// ⌘⌫ belong to the text and must leave files alone.
@MainActor
enum TextEditing {
    static func isEditing(_ responder: NSResponder?) -> Bool {
        responder is NSText
    }

    /// Whether the key window's first responder is editing text (a field
    /// editor is an `NSText`).
    static var isActive: Bool {
        isEditing(NSApp.keyWindow?.firstResponder)
    }
}

/// Whether a sheet, alert or modal window is in front, in which case the
/// file commands must leave the browser behind it alone. Covers what other
/// views present (the inspector's versions sheet, Edit Cloud, …); the
/// browser's own alerts also gray the items out through `isBlocked`.
@MainActor
enum ModalPresentation {
    static func isPresenting(keyWindow: NSWindow?, modalWindow: NSWindow?) -> Bool {
        modalWindow != nil || keyWindow?.sheetParent != nil || keyWindow?.attachedSheet != nil
    }

    static var isActive: Bool {
        isPresenting(keyWindow: NSApp.keyWindow, modalWindow: NSApp.modalWindow)
    }
}

/// Actions the frontmost browser exposes to the menu bar. Published by
/// `BrowserView` via `.focusedSceneValue`; consumed by `AppCommands` so the
/// File/Edit/Go/View menus operate on whichever browser has focus. The file
/// commands (Open, Open in Google …, Rename, Delete, Show in Finder, Copy
/// Path) are enabled by
/// `file` and run through `perform`, the same path as the context menu.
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
    var file = BrowserFileMenuState()
    /// File > Open: opens the selection (a lone folder is entered; folders among files are skipped).
    var open: () -> Void = {}
    /// Runs a context-menu action on the one selected item; does nothing
    /// unless exactly one is selected.
    var perform: (FileAction) -> Void = { _ in }
    /// File > Quick Look: previews the selection.
    var quickLook: () -> Void = {}
    /// File > Get Info: shows or hides the inspector.
    var getInfo: () -> Void = {}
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

    /// The focused browser's file-command state; everything off without one.
    private var file: BrowserFileMenuState { browser?.file ?? BrowserFileMenuState() }

    /// Runs a file command on the focused browser, unless text is being
    /// edited or a sheet or alert is in front of it.
    private func fileCommand(_ run: (BrowserMenuActions) -> Void) {
        guard let browser, !TextEditing.isActive, !ModalPresentation.isActive else { return }
        run(browser)
    }

    /// ⌘⌫ in a text field deletes to the start of the line, never a file.
    private func deleteCommand() {
        if TextEditing.isActive {
            // Only ⌘⌫ itself edits text; choosing the item from the menu does nothing.
            if let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.command) {
                NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
            }
            return
        }
        fileCommand { $0.perform(.delete) }
    }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            CheckForUpdatesButton(updater: updater)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Folder") { browser?.newFolder() }
                .keyboardShortcut("n")
                .disabled(browser == nil || browser?.canCreateFolder == false)
            Button(String(localized: "Upload…", comment: "Toolbar button and File menu item: chooses files or folders on this Mac and uploads them to the folder shown.")) { browser?.upload() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(browser == nil || browser?.canUpload == false)
            if file.showsExport {
                Button(FileContextMenu.exportTitle) { fileCommand { $0.perform(.exportAs) } }
                    .disabled(!file.canExport)
            } else {
                Button(FileContextMenu.downloadTitle) { browser?.download() }
                    .disabled(browser?.canDownload != true)
            }
            Button(String(localized: "Open", comment: "Menu item that opens a file or folder. A verb.")) { fileCommand { $0.open() } }
                .keyboardShortcut("o")
                .disabled(!file.canOpen)
            if let kind = file.openInServiceKind {
                Button(kind.label) { fileCommand { $0.perform(.openInService) } }
                    .disabled(!file.canOpenInService)
            }
            Divider()
            Button(file.isShowingInfo
                   ? String(localized: "Hide Info", comment: "File menu item that hides the inspector, which shows the details of the selected files. Replaces Get Info while the inspector is showing. A verb.")
                   : String(localized: "Get Info", comment: "File menu item, like the Finder's: shows the details of the selected file or folder in the inspector. A verb.")) { fileCommand { $0.getInfo() } }
                .keyboardShortcut("i")
                .disabled(!file.canGetInfo)
            Button("Rename") { fileCommand { $0.perform(.rename) } }
                .disabled(!file.canRename)
            Button(FileContextMenu.duplicateTitle) { browser?.duplicate() }
                .keyboardShortcut("d")
                .disabled(!(browser?.canDuplicate ?? false))
            Button(String(localized: "Quick Look", comment: "Menu item and button that previews the selected files with Apple's Quick Look. The feature's name.")) { fileCommand { $0.quickLook() } }
                .keyboardShortcut("y")
                .disabled(!file.canQuickLook)
            Button(FinderIntegration.showItemTitle) { fileCommand { $0.perform(.revealInFinder) } }
                .disabled(!file.canShowInFinder)
            Divider()
            Button(String(localized: "Delete", comment: "Menu item that deletes files or folders from the cloud they are in.")) { deleteCommand() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!file.canDelete)
        }

        CommandGroup(after: .pasteboard) {
            Button(FinderIntegration.copyPathTitle) { fileCommand { $0.perform(.copyPath) } }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!file.canCopyPath)
            Button(FinderIntegration.copyNimbusLinkTitle) { fileCommand { $0.perform(.copyNimbusLink) } }
                .disabled(!file.canCopyNimbusLink)
                .modifierKeyAlternate(.option) {
                    Button(FinderIntegration.copyRclonePathTitle) { fileCommand { $0.perform(.copyRclonePath) } }
                        .disabled(!file.canCopyNimbusLink)
                }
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
