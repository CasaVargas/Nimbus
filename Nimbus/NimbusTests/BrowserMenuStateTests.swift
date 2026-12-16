import AppKit
import Foundation
import RcloneKit
import Testing
@testable import Nimbus

/// Which File and Edit menu commands the selection enables, and when text
/// editing keeps them off files.
@MainActor
@Suite("Browser menu commands")
struct BrowserMenuStateTests {
    private static func item(_ path: String, isDir: Bool = false) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: 10,
                 mimeType: isDir ? "inode/directory" : "text/plain", modTime: nil, isDir: isDir, fileID: nil,
                 qualifiedRemotePath: "Personal:\(path)")
    }

    private static func state(
        selecting items: [FileItem] = [],
        allowsModifying: Bool = true,
        isInFinder: Bool = true,
        hasInfo: Bool = true,
        isShowingInfo: Bool = false,
        isBlocked: Bool = false,
        serviceOpenKind: ServiceOpenKind? = nil,
        exportsSelection: Bool = false
    ) -> BrowserFileMenuState {
        BrowserFileMenuState(
            selectionCount: items.count,
            selectedFileCount: items.filter { !$0.isDir }.count,
            allowsModifying: allowsModifying,
            isInFinder: isInFinder,
            hasInfo: hasInfo,
            isShowingInfo: isShowingInfo,
            isBlocked: isBlocked,
            serviceOpenKind: serviceOpenKind,
            exportsSelection: exportsSelection
        )
    }

    @Test func nothingSelectedEnablesNothing() {
        let state = Self.state()
        #expect(!state.canOpen)
        #expect(!state.canGetInfo)
        #expect(!state.canRename)
        #expect(!state.canQuickLook)
        #expect(!state.canShowInFinder)
        #expect(!state.canDelete)
        #expect(!state.canCopyPath)
        #expect(!state.canCopyNimbusLink)
    }

    @Test func oneFileEnablesEverything() {
        let state = Self.state(selecting: [Self.item("Docs/a")])
        #expect(state.canOpen)
        #expect(state.canGetInfo)
        #expect(state.canRename)
        #expect(state.canQuickLook)
        #expect(state.canShowInFinder)
        #expect(state.canDelete)
        #expect(state.canCopyPath)
        #expect(state.canCopyNimbusLink)
    }

    @Test func oneFolderEnablesEverythingButQuickLook() {
        let state = Self.state(selecting: [Self.item("Docs", isDir: true)])
        #expect(state.canOpen)
        #expect(state.canGetInfo)
        #expect(state.canRename)
        #expect(!state.canQuickLook)
        #expect(state.canShowInFinder)
        #expect(state.canDelete)
        #expect(state.canCopyPath)
        #expect(state.canCopyNimbusLink)
    }

    @Test func aGoogleDocumentCanOpenInItsWebApp() {
        let document = Self.state(selecting: [Self.item("Notes.docx")], serviceOpenKind: .googleDocs)
        #expect(document.canOpenInService)
        #expect(!Self.state(selecting: [Self.item("a.txt")]).canOpenInService)
        let blocked = Self.state(selecting: [Self.item("Notes.docx")], isBlocked: true, serviceOpenKind: .googleDocs)
        #expect(!blocked.canOpenInService)
        let none = Self.state(serviceOpenKind: .googleDocs)
        #expect(none.openInServiceKind == nil)
        #expect(!none.canOpenInService)
        let two = Self.state(selecting: [Self.item("Notes.docx"), Self.item("b.txt")], serviceOpenKind: .googleDocs)
        #expect(two.openInServiceKind == nil)
        #expect(!two.canOpenInService)
    }

    @Test func exportsSelectionOnlyForSingleExportable() {
        let one = [Self.item("Notes.docx")]
        #expect(Self.state(selecting: one, exportsSelection: true).canExport)
        #expect(!Self.state(selecting: one).canExport)
        #expect(!Self.state(selecting: one, isBlocked: true, exportsSelection: true).canExport)
        #expect(!Self.state(exportsSelection: true).canExport)
        let two = Self.state(selecting: [Self.item("Notes.docx"), Self.item("b.txt")], exportsSelection: true)
        #expect(!two.showsExport)
        #expect(!two.canExport)
    }

    @Test func twoFilesAllowOpenPreviewAndInfoOnly() {
        let state = Self.state(selecting: [Self.item("a.txt"), Self.item("b.txt")])
        #expect(state.canGetInfo)
        #expect(state.canQuickLook)
        #expect(state.canOpen)
        #expect(!state.canRename)
        #expect(!state.canShowInFinder)
        #expect(!state.canDelete)
        #expect(!state.canCopyPath)
        #expect(!state.canCopyNimbusLink)
    }

    @Test func openNeedsALoneItemOrAFileAmongSeveral() {
        #expect(Self.state(selecting: [Self.item("d", isDir: true)]).canOpen)
        #expect(Self.state(selecting: [Self.item("a.txt")]).canOpen)
        #expect(Self.state(selecting: [Self.item("d", isDir: true), Self.item("a.txt")]).canOpen)
        #expect(!Self.state(selecting: [Self.item("d", isDir: true), Self.item("e", isDir: true)]).canOpen)
        #expect(!Self.state().canOpen)
        #expect(!Self.state(selecting: [Self.item("a.txt"), Self.item("b.txt")], isBlocked: true).canOpen)
    }

    @Test func quickLookNeedsAtLeastOneFile() {
        #expect(Self.state(selecting: [Self.item("d", isDir: true), Self.item("a.txt")]).canQuickLook)
        #expect(!Self.state(selecting: [Self.item("d", isDir: true), Self.item("e", isDir: true)]).canQuickLook)
    }

    @Test func fixedTopLevelBlocksRenameAndDelete() {
        let state = Self.state(selecting: [Self.item("Photos", isDir: true)], allowsModifying: false)
        #expect(!state.canRename)
        #expect(!state.canDelete)
        #expect(state.canOpen)
        #expect(state.canCopyPath)
        #expect(state.canCopyNimbusLink)
    }

    @Test func notInFinderBlocksShowInFinder() {
        let state = Self.state(selecting: [Self.item("a.txt")], isInFinder: false)
        #expect(!state.canShowInFinder)
        #expect(state.canOpen)
        #expect(!state.canCopyPath)
        #expect(state.canCopyNimbusLink)
    }

    @Test func noInspectorBlocksGetInfo() {
        let state = Self.state(selecting: [Self.item("a.txt")], hasInfo: false)
        #expect(!state.canGetInfo)
        #expect(state.canQuickLook)
    }

    @Test func getInfoHidesAShowingInspectorEvenWithNothingSelected() {
        #expect(Self.state(isShowingInfo: true).canGetInfo)
        #expect(!Self.state(hasInfo: false, isShowingInfo: true).canGetInfo)
    }

    @Test func anOpenAlertDisablesEveryFileCommand() {
        let state = Self.state(selecting: [Self.item("a.txt")], isBlocked: true)
        #expect(!state.canOpen)
        #expect(!state.canGetInfo)
        #expect(!state.canRename)
        #expect(!state.canQuickLook)
        #expect(!state.canShowInFinder)
        #expect(!state.canDelete)
        #expect(!state.canCopyPath)
        #expect(!state.canCopyNimbusLink)
        #expect(!Self.state(isShowingInfo: true, isBlocked: true).canGetInfo)
    }

    @Test func commandDeleteIsNotTheListsKey() throws {
        let file = Self.item("a.txt")
        let selection = Selection<String>()
        var actions: [FileAction] = []
        let coordinator = FileTableCoordinator(
            selection: selection, keyboard: KeyboardCoordinator(),
            onOpen: { _ in }, onContextAction: { _, action in actions.append(action) },
            onQuickLook: { _ in }, onSortHeaderClick: { _ in }
        )
        coordinator.allowsModifying = true
        coordinator.files = [file]
        selection.select(file.id, in: [file.id])

        func key(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\u{7f}",
                charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        }
        #expect(coordinator.handleKeyDown(try key(.command)) == false)
        #expect(actions.isEmpty)
        #expect(coordinator.handleKeyDown(try key([])) == true)
        #expect(actions == [.delete])
    }

    @Test func aTextViewCountsAsEditingText() {
        #expect(TextEditing.isEditing(NSTextView()))
    }

    @Test func aPlainViewOrNoResponderDoesNot() {
        #expect(!TextEditing.isEditing(NSView()))
        #expect(!TextEditing.isEditing(nil))
    }

    @Test func aModalWindowCountsAsPresenting() {
        #expect(ModalPresentation.isPresenting(keyWindow: NSWindow(), modalWindow: NSWindow()))
    }

    @Test func aPlainKeyWindowOrNoWindowIsNotPresenting() {
        #expect(!ModalPresentation.isPresenting(keyWindow: NSWindow(), modalWindow: nil))
        #expect(!ModalPresentation.isPresenting(keyWindow: nil, modalWindow: nil))
    }
}
