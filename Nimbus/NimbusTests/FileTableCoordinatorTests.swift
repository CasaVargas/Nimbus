import AppKit
import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("FileTableCoordinator files")
@MainActor
struct FileTableCoordinatorTests {
    private func makeCoordinator() -> FileTableCoordinator {
        FileTableCoordinator(
            selection: Selection<String>(),
            keyboard: KeyboardCoordinator(),
            onOpen: { _ in }, onContextAction: { _, _ in },
            onQuickLook: { _ in }, onSortHeaderClick: { _ in }
        )
    }

    private func file(
        _ name: String, id: String? = nil, hashes: [String: String]? = nil, size: Int64 = -1
    ) -> FileItem {
        FileItem(path: name, name: name, size: size, mimeType: "", modTime: nil, isDir: false,
                 fileID: id ?? "id-\(name)", qualifiedRemotePath: "r:\(name)", hashes: hashes)
    }

    @Test func anEmptyFolderReloadsOnceOnly() {
        let coordinator = makeCoordinator()
        #expect(coordinator.applyFilesIfChanged([]))
        #expect(!coordinator.applyFilesIfChanged([]))
    }

    @Test func theSameFilesAgainDoNotReload() {
        let coordinator = makeCoordinator()
        #expect(coordinator.applyFilesIfChanged([file("a"), file("b")]))
        #expect(!coordinator.applyFilesIfChanged([file("a"), file("b")]))
    }

    @Test func aReloadThatOnlyChangesMetadataReloads() {
        let coordinator = makeCoordinator()
        #expect(coordinator.applyFilesIfChanged([file("a"), file("b")]))

        let fresh = [file("a", hashes: ["md5": "abc"], size: 10), file("b")]
        #expect(coordinator.applyFilesIfChanged(fresh))
        #expect(coordinator.files.first?.hashes == ["md5": "abc"])
        #expect(coordinator.files.first?.size == 10)
    }

    @Test func aFileRenamedOnDriveKeepsItsIDAndReloads() {
        // Drive's file ID is the row's identity and survives a rename.
        let before = file("Doc.docx", id: "1AbC")
        let after = file("Renamed.docx", id: "1AbC")
        #expect(before.id == after.id)

        let coordinator = makeCoordinator()
        #expect(coordinator.applyFilesIfChanged([before]))
        #expect(coordinator.applyFilesIfChanged([after]))
        #expect(coordinator.files.map(\.name) == ["Renamed.docx"])
    }

    @Test func aChangedListReloads() {
        let coordinator = makeCoordinator()
        #expect(coordinator.applyFilesIfChanged([file("a")]))
        #expect(coordinator.applyFilesIfChanged([file("a"), file("b")]))
        #expect(coordinator.files.map(\.name) == ["a", "b"])
    }

    @Test func theSameFilesInAnotherOrderReload() {
        let coordinator = makeCoordinator()
        #expect(coordinator.applyFilesIfChanged([file("a"), file("b")]))
        #expect(coordinator.applyFilesIfChanged([file("b"), file("a")]))
        #expect(coordinator.files.map(\.name) == ["b", "a"])
    }

    @Test func theListMenuOffersOpenInFromTheLatestMetadata() throws {
        let coordinator = makeCoordinator()
        // A Google document is one that has no MD5 yet to tell it from a plain link.
        coordinator.serviceOpenKind = { $0.hashes == nil ? .googleDocs : nil }
        _ = coordinator.applyFilesIfChanged([file("a")])
        func titles() throws -> [String] {
            try #require(coordinator.contextMenu(forRow: 0)).items.map(\.title)
        }
        #expect(try titles().contains("Open in Google Docs"))

        // The same row, now with an MD5.
        #expect(coordinator.applyFilesIfChanged([file("a", hashes: ["md5": "abc"])]))
        #expect(try !titles().contains("Open in Google Docs"))
    }

    // MARK: A selection the model makes on its own

    /// A coordinator showing `names` in a live table, with `selected` picked
    /// there the way a click would.
    private func table(showing names: [String], selected: String? = nil)
        -> (FileTableCoordinator, FileTableView) {
        let coordinator = makeCoordinator()
        let table = FileTableView()
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        table.allowsMultipleSelection = true
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table
        _ = coordinator.applyFilesIfChanged(names.map { file($0) })
        coordinator.reloadPreservingSelection()
        if let selected {
            coordinator.selection.select("id-\(selected)", in: names.map { "id-\($0)" })
            coordinator.syncTableSelectionFromModel()
        }
        return (coordinator, table)
    }

    @Test func aModelSelectionReplacesTheOneShownInTheSameFolder() {
        let (coordinator, table) = table(showing: ["a", "b", "c"], selected: "a")

        // A link to c, opened while a is selected in c's folder.
        coordinator.selection.select("id-c", in: ["id-a", "id-b", "id-c"])
        #expect(!coordinator.applyFilesIfChanged([file("a"), file("b"), file("c")]))
        coordinator.revealModelSelection()

        #expect(table.selectedRowIndexes == IndexSet(integer: 2))
        #expect(coordinator.selection.ids == ["id-c"])
    }

    @Test func aModelSelectionShowsAfterAnUnchangedReload() {
        // The folder was cached, so the fresh listing changes nothing.
        let (coordinator, table) = table(showing: ["a", "b"])

        coordinator.selection.select("id-b", in: ["id-a", "id-b"])
        coordinator.revealModelSelection()

        #expect(table.selectedRowIndexes == IndexSet(integer: 1))
    }

    @Test func revealLeavesAMatchingSelectionAlone() {
        let (coordinator, table) = table(showing: ["a", "b"], selected: "b")

        coordinator.revealModelSelection()

        #expect(table.selectedRowIndexes == IndexSet(integer: 1))
        #expect(coordinator.selection.ids == ["id-b"])
    }
}
