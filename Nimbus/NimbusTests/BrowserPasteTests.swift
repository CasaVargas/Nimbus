import AppKit
import Foundation
import RcloneKit
import Testing
@testable import Nimbus

/// English copy names, so the tests don't depend on the Mac's language.
private func english(_ base: String, _ number: Int) -> String {
    number == 1 ? "\(base) copy" : "\(base) copy \(number)"
}

private func ref(_ remote: String, _ path: String, dir: Bool = false, size: Int64 = 10) -> NimbusFileRef {
    NimbusFileRef(remoteName: remote, path: path, size: size, isDir: dir)
}

@Suite("Duplicate names")
struct DuplicateNameTests {
    @Test func firstCopyGetsCopyBeforeTheExtension() {
        #expect(BrowserPaste.duplicateName(for: "report.pdf", isDirectory: false, taken: [], copyName: english) == "report copy.pdf")
    }

    @Test func nextFreeNumberWhenTheCopyExists() {
        let taken: Set = ["report.pdf", "report copy.pdf", "report copy 2.pdf"]
        #expect(BrowserPaste.duplicateName(for: "report.pdf", isDirectory: false, taken: taken, copyName: english) == "report copy 3.pdf")
    }

    @Test func takenNamesCompareIgnoringCase() {
        #expect(BrowserPaste.duplicateName(for: "report.pdf", isDirectory: false, taken: ["report copy.pdf"], copyName: english) == "report copy 2.pdf")
    }

    @Test func folderKeepsItsDots() {
        #expect(BrowserPaste.duplicateName(for: "Photos 2026.v1", isDirectory: true, taken: [], copyName: english) == "Photos 2026.v1 copy")
    }

    @Test func nameWithoutExtension() {
        #expect(BrowserPaste.duplicateName(for: "README", isDirectory: false, taken: [], copyName: english) == "README copy")
    }

    @Test func dotFileIsNotAnExtension() {
        #expect(BrowserPaste.duplicateName(for: ".env", isDirectory: false, taken: [], copyName: english) == ".env copy")
    }

    @Test func defaultNameKeepsTheOriginalAndTheExtension() {
        let name = BrowserPaste.duplicateName(for: "report.pdf", isDirectory: false, taken: [])
        #expect(name.contains("report"))
        #expect(name.hasSuffix(".pdf"))
        #expect(name != "report.pdf")
    }
}

@Suite("Paste plan")
struct PastePlanTests {
    @Test func pasteIntoTheSameFolderMakesCopyNames() {
        let plan = BrowserPaste.plan(
            [ref("gdrive", "Docs/a.txt"), ref("gdrive", "Docs/b.txt")],
            into: .init(remote: "gdrive", path: "Docs"),
            existingNames: ["a.txt", "b.txt", "a copy.txt"],
            copyName: english
        )
        #expect(plan.copies.map(\.name) == ["a copy 2.txt", "b copy.txt"])
        #expect(plan.copies.map(\.destinationPath) == ["Docs/a copy 2.txt", "Docs/b copy.txt"])
        #expect(plan.existingNames.isEmpty)
        #expect(plan.intoItself.isEmpty)
    }

    @Test func duplicatesInTheTopFolderHaveNoLeadingSlash() {
        let plan = BrowserPaste.plan([ref("gdrive", "a.txt")], into: .init(remote: "gdrive", path: ""), existingNames: ["a.txt"], copyName: english)
        #expect(plan.copies.map(\.destinationPath) == ["a copy.txt"])
    }

    @Test func pasteIntoAnotherFolderKeepsTheNames() {
        let plan = BrowserPaste.plan(
            [ref("gdrive", "Docs/a.txt"), ref("gdrive", "Docs/Photos", dir: true)],
            into: .init(remote: "gdrive", path: "Archive"),
            existingNames: ["other.txt"],
            copyName: english
        )
        #expect(plan.copies.map(\.name) == ["a.txt", "Photos"])
        #expect(plan.existingNames.isEmpty)
    }

    @Test func namesTheFolderHasAreReportedNotRenamed() {
        let plan = BrowserPaste.plan(
            [ref("gdrive", "Docs/a.txt"), ref("gdrive", "Docs/b.txt")],
            into: .init(remote: "dropbox", path: "Docs"),
            existingNames: ["A.TXT"],
            copyName: english
        )
        #expect(plan.copies.map(\.name) == ["a.txt", "b.txt"])
        #expect(plan.existingNames == ["a.txt"])
    }

    @Test func sameFolderNameOnAnotherCloudIsNotTheSameFolder() {
        let plan = BrowserPaste.plan([ref("gdrive", "Docs/a.txt")], into: .init(remote: "s3", path: "Docs"), existingNames: ["a.txt"], copyName: english)
        #expect(plan.copies.map(\.name) == ["a.txt"])
        #expect(plan.existingNames == ["a.txt"])
    }

    @Test func folderIntoItselfOrItsSubfolderIsLeftOut() {
        let folder = ref("gdrive", "Docs", dir: true)
        let intoItself = BrowserPaste.plan([folder], into: .init(remote: "gdrive", path: "Docs"), existingNames: [], copyName: english)
        #expect(intoItself.copies.isEmpty)
        #expect(intoItself.intoItself == [folder])
        let intoChild = BrowserPaste.plan([folder], into: .init(remote: "gdrive", path: "Docs/Old"), existingNames: [], copyName: english)
        #expect(intoChild.intoItself == [folder])
        // "Docs 2" only starts with the same letters.
        let sibling = BrowserPaste.plan([folder], into: .init(remote: "gdrive", path: "Docs 2"), existingNames: [], copyName: english)
        #expect(sibling.intoItself.isEmpty)
        #expect(sibling.copies.count == 1)
        let otherCloud = BrowserPaste.plan([folder], into: .init(remote: "s3", path: "Docs"), existingNames: [], copyName: english)
        #expect(otherCloud.intoItself.isEmpty)
    }
}

@Suite("Paste rclone calls")
@MainActor
struct PasteRequestTests {
    private let uuid = UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000")!

    private func fileCopy() -> BrowserPaste.Copy {
        .init(source: ref("gdrive", "Docs/a.txt"), folder: .init(remote: "s3", path: "In"), name: "a.txt")
    }

    @Test func keepBothSendsSuffixInConfig() throws {
        guard case .file(let request) = BrowserPaste.request(for: fileCopy(), policy: .rename, nimbusUUID: uuid) else {
            Issue.record("expected a file copy"); return
        }
        let params = request.parameters
        #expect(params["srcFs"] as? String == "gdrive:")
        #expect(params["srcRemote"] as? String == "Docs/a.txt")
        #expect(params["dstFs"] as? String == "s3:")
        #expect(params["dstRemote"] as? String == "In/a.txt")
        let config = try #require(params["_config"] as? [String: any Sendable])
        #expect(config["Suffix"] as? String == "_conflict-1A2B3C4D")
        #expect(config["SuffixKeepExtension"] as? Bool == true)
        #expect(config.count == 2)
        // Top-level flags are ignored by rclone; nothing may be sent there.
        #expect(params["suffix"] == nil)
        #expect(params["ignore-existing"] == nil)
    }

    @Test func skipSendsIgnoreExistingInConfig() throws {
        guard case .file(let request) = BrowserPaste.request(for: fileCopy(), policy: .skip, nimbusUUID: uuid) else {
            Issue.record("expected a file copy"); return
        }
        let config = try #require(request.parameters["_config"] as? [String: any Sendable])
        #expect(config["IgnoreExisting"] as? Bool == true)
        #expect(config.count == 1)
    }

    @Test func replaceSendsNoConfig() {
        guard case .file(let request) = BrowserPaste.request(for: fileCopy(), policy: .overwrite, nimbusUUID: uuid) else {
            Issue.record("expected a file copy"); return
        }
        #expect(request.parameters["_config"] == nil)
    }

    @Test func folderIsASyncCopyIntoItsNewName() throws {
        let copy = BrowserPaste.Copy(source: ref("gdrive", "Docs/Photos", dir: true), folder: .init(remote: "gdrive", path: "Docs"), name: "Photos copy")
        guard case .folder(let request) = BrowserPaste.request(for: copy, policy: .rename, nimbusUUID: uuid) else {
            Issue.record("expected a folder copy"); return
        }
        #expect(request.operation == .copy)
        #expect(request.srcFs == "gdrive:Docs/Photos")
        #expect(request.dstFs == "gdrive:Docs/Photos copy")
        let config = try #require(request.parameters["_config"] as? [String: any Sendable])
        #expect(config["Suffix"] as? String == "_conflict-1A2B3C4D")
        #expect(config["SuffixKeepExtension"] as? Bool == true)
        #expect(config.count == 2)
    }

    /// Paste and Duplicate both build a folder copy here.
    @Test(arguments: [ConflictPolicy.rename, .skip, .overwrite])
    func folderCopyCreatesEmptyFolders(policy: ConflictPolicy) {
        let duplicate = BrowserPaste.Copy(source: ref("gdrive", "Docs/Photos", dir: true), folder: .init(remote: "gdrive", path: "Docs"), name: "Photos copy")
        let paste = BrowserPaste.Copy(source: ref("gdrive", "Docs/Photos", dir: true), folder: .init(remote: "s3", path: "In"), name: "Photos")
        for copy in [duplicate, paste] {
            guard case .folder(let request) = BrowserPaste.request(for: copy, policy: policy, nimbusUUID: uuid) else {
                Issue.record("expected a folder copy"); return
            }
            #expect(request.createEmptySrcDirs == true)
            #expect(request.parameters["createEmptySrcDirs"] as? Bool == true)
        }
    }

    @Test func runStartsEachCopyAndListsItInTransfers() async throws {
        let rclone = RecordingPasteRclone()
        let transfers = TransferStore(history: InMemoryTransferHistory())
        let copies: [BrowserPaste.Copy] = [
            fileCopy(),
            .init(source: ref("gdrive", "Docs/Photos", dir: true), folder: .init(remote: "s3", path: "In"), name: "Photos"),
        ]
        try await BrowserPaste.run(copies, policy: .skip, rclone: rclone, transfers: transfers)

        #expect(rclone.fileRequests.map(\.dstRemote) == ["In/a.txt"])
        #expect(rclone.folderRequests.map(\.dstFs) == ["s3:In/Photos"])
        #expect(rclone.fileRequests.allSatisfy { $0.ignoreExisting })
        #expect(rclone.folderRequests.allSatisfy { $0.ignoreExisting })
        #expect(transfers.transfers.count == 2)
        #expect(transfers.transfers.allSatisfy { $0.operation == .copy })
        #expect(Set(transfers.transfers.map(\.dstFs)) == ["s3:In/a.txt", "s3:In/Photos"])
        #expect(Set(transfers.transfers.map(\.jobID)) == [1, 2])
    }
}

@MainActor
private final class RecordingPasteRclone: BrowserPaste.Rclone {
    var fileRequests: [CopyFileRequest] = []
    var folderRequests: [SyncRequest] = []
    private var nextJob = 0

    func startCopyFile(_ request: CopyFileRequest) async throws -> Int {
        fileRequests.append(request)
        nextJob += 1
        return nextJob
    }

    func startSync(_ request: SyncRequest) async throws -> Int {
        folderRequests.append(request)
        nextJob += 1
        return nextJob
    }
}

@Suite("Browser clipboard")
struct BrowserClipboardTests {
    @Test func copiedItemsComeBack() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let refs = [ref("gdrive", "Docs/a.txt"), ref("gdrive", "Docs/Photos", dir: true)]
        BrowserClipboard.write(refs, to: pasteboard)
        #expect(BrowserClipboard.hasItems(on: pasteboard))
        #expect(BrowserClipboard.read(from: pasteboard) == refs)
    }

    @Test func onlyThePrivateTypeIsWritten() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        BrowserClipboard.write([ref("gdrive", "a.txt")], to: pasteboard)
        #expect(pasteboard.types == [BrowserClipboard.type])
    }

    @Test func somethingCopiedLaterReplacesTheItems() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        BrowserClipboard.write([ref("gdrive", "a.txt")], to: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("some text", forType: .string)
        #expect(!BrowserClipboard.hasItems(on: pasteboard))
        #expect(BrowserClipboard.read(from: pasteboard).isEmpty)
    }
}

@Suite("Copy and Paste in the list")
@MainActor
struct ListEditCommandTests {
    @MainActor
    private final class Harness {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        let table = FileTableView()
        let field = NSTextField(string: "search")
        let coordinator: FileTableCoordinator
        var copies = 0
        var pastes = 0
        var actions: [FileAction] = []

        init() {
            coordinator = FileTableCoordinator(
                selection: Selection<String>(),
                keyboard: KeyboardCoordinator(),
                onOpen: { _ in }, onContextAction: { _, _ in },
                onQuickLook: { _ in }, onSortHeaderClick: { _ in }
            )
            coordinator.onContextAction = { [unowned self] _, action in actions.append(action) }
            coordinator.editCommands = BrowserEditCommands(
                copy: { [unowned self] in copies += 1 },
                paste: { [unowned self] in pastes += 1 }
            )
            table.keyResponder = coordinator
            table.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
            field.frame = NSRect(x: 0, y: 250, width: 200, height: 22)
            window.contentView?.addSubview(table)
            window.contentView?.addSubview(field)
        }

        /// Whom Edit > Copy (or Paste) reaches: the first responder in the
        /// chain that implements the action, as AppKit picks it.
        func handler(of action: Selector) -> NSResponder? {
            sequence(first: window.firstResponder, next: { $0?.nextResponder })
                .compactMap { $0 }
                .first { $0.responds(to: action) }
        }
    }

    @Test func listAnswersCopyAndPasteWhileItHasFocus() throws {
        let h = Harness()
        #expect(h.window.makeFirstResponder(h.table))
        #expect(h.handler(of: #selector(NSText.copy(_:))) === h.table)
        #expect(h.handler(of: #selector(NSText.paste(_:))) === h.table)
        h.table.copy(nil)
        h.table.paste(nil)
        #expect(h.copies == 1)
        #expect(h.pastes == 1)
    }

    @Test func focusedTextFieldTakesCopyAndPasteFirst() throws {
        let h = Harness()
        #expect(h.window.makeFirstResponder(h.field))
        let copyHandler = try #require(h.handler(of: #selector(NSText.copy(_:))))
        let pasteHandler = try #require(h.handler(of: #selector(NSText.paste(_:))))
        #expect(copyHandler !== h.table)
        #expect(pasteHandler !== h.table)
        #expect(copyHandler is NSText)
        #expect(h.copies == 0)
    }

    @Test func copyIsDisabledWithoutASelection() {
        let h = Harness()
        h.coordinator.editCommands = BrowserEditCommands(copy: nil, paste: nil)
        let item = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        #expect(!h.table.validateUserInterfaceItem(item))
    }

    @Test func contextMenuHasCopyAndDuplicate() throws {
        let h = Harness()
        let file = FileItem(path: "Docs/a.txt", name: "a.txt", size: 1, mimeType: "text/plain", modTime: nil, isDir: false, fileID: nil, qualifiedRemotePath: "gdrive:Docs/a.txt")
        h.coordinator.files = [file]
        let menu = try #require(h.coordinator.contextMenu(forRow: 0))
        let copy = try #require(menu.items.first { $0.title == FileContextMenu.copyTitle })
        let duplicate = try #require(menu.items.first { $0.title == FileContextMenu.duplicateTitle })
        menu.performActionForItem(at: menu.index(of: copy))
        menu.performActionForItem(at: menu.index(of: duplicate))
        #expect(h.actions == [.copy, .duplicate])

        h.coordinator.allowsModifying = false
        let fixed = try #require(h.coordinator.contextMenu(forRow: 0))
        #expect(fixed.items.contains { $0.title == FileContextMenu.copyTitle })
        #expect(!fixed.items.contains { $0.title == FileContextMenu.duplicateTitle })
    }
}
