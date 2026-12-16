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

    private func document(for file: FileItem) -> ServiceDocument? {
        ServiceDocument(googleFile: file, state: ServiceDocumentItemState(file: file, backendType: "drive", md5Requested: true))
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
        coordinator.serviceDocument = { $0.hashes == nil ? document(for: $0) : nil }
        _ = coordinator.applyFilesIfChanged([file("a")])
        func titles() throws -> [String] {
            try #require(coordinator.contextMenu(forRow: 0)).items.map(\.title)
        }
        #expect(try titles().contains("Open in Google Drive"))

        // The same row, now with an MD5.
        #expect(coordinator.applyFilesIfChanged([file("a", hashes: ["md5": "abc"])]))
        #expect(try !titles().contains("Open in Google Drive"))
    }

    @Test func rowsReloadWhenTheyAreShownAsDocumentsWithTheFilesUnchanged() {
        let coordinator = makeCoordinator()
        let files = [file("a")]
        #expect(coordinator.applyFilesIfChanged(files))
        #expect(!coordinator.applyFilesIfChanged(files))
        // The cloud's capabilities arrive after the listing.
        coordinator.serviceDocument = document(for:)
        #expect(coordinator.applyFilesIfChanged(files))
        #expect(!coordinator.applyFilesIfChanged(files))
    }

    @Test func exportReplacesDownloadForOneDocument() throws {
        let coordinator = makeCoordinator()
        coordinator.serviceDocument = document(for:)
        _ = coordinator.applyFilesIfChanged([file("a")])
        let titles = try #require(coordinator.contextMenu(forRow: 0)).items.map(\.title)
        let open = try #require(titles.firstIndex(of: "Open in Google Drive"))
        #expect(titles[open + 1] == "Export As…")
        #expect(!titles.contains("Download…"))
    }

    @Test func downloadForDocumentInLargerSelection() throws {
        let coordinator = makeCoordinator()
        coordinator.serviceDocument = document(for:)
        _ = coordinator.applyFilesIfChanged([file("a"), file("b")])
        coordinator.selection.replace(with: ["id-a", "id-b"], in: ["id-a", "id-b"])
        let titles = try #require(coordinator.contextMenu(forRow: 0)).items.map(\.title)
        #expect(titles.contains("Download…"))
        #expect(!titles.contains("Export As…"))
    }

    @Test func exportWhenTheRestOfTheSelectionIsNoLongerListed() throws {
        let coordinator = makeCoordinator()
        coordinator.serviceDocument = document(for:)
        _ = coordinator.applyFilesIfChanged([file("a"), file("b")])
        coordinator.selection.replace(with: ["id-a", "id-b"], in: ["id-a", "id-b"])
        _ = coordinator.applyFilesIfChanged([file("a")])
        let titles = try #require(coordinator.contextMenu(forRow: 0)).items.map(\.title)
        #expect(titles.contains("Export As…"))
        #expect(!titles.contains("Download…"))
    }

    @Test func exportForDocumentOutsideSelection() throws {
        let coordinator = makeCoordinator()
        coordinator.serviceDocument = document(for:)
        _ = coordinator.applyFilesIfChanged([file("a"), file("b"), file("c")])
        coordinator.selection.replace(with: ["id-b", "id-c"], in: ["id-a", "id-b", "id-c"])
        let titles = try #require(coordinator.contextMenu(forRow: 0)).items.map(\.title)
        #expect(titles.contains("Export As…"))
        #expect(!titles.contains("Download…"))
    }

    @Test func noExportItemForLinkOrPlainFile() throws {
        let coordinator = makeCoordinator()
        coordinator.serviceDocument = document(for:)
        let link = FileItem(path: "a.url", name: "a.url", size: -1, mimeType: "application/x-link-desktop", modTime: nil,
                            isDir: false, fileID: "id-link", qualifiedRemotePath: "r:a.url")
        _ = coordinator.applyFilesIfChanged([link])
        let linkTitles = try #require(coordinator.contextMenu(forRow: 0)).items.map(\.title)
        #expect(linkTitles.contains("Open in Google Drive"))
        #expect(!linkTitles.contains("Export As…"))
        #expect(linkTitles.contains("Download…"))

        coordinator.serviceDocument = { _ in nil }
        _ = coordinator.applyFilesIfChanged([file("b")])
        #expect(try !#require(coordinator.contextMenu(forRow: 0)).items.map(\.title).contains("Export As…"))
    }

    private func typeAhead(_ text: String, in coordinator: FileTableCoordinator) {
        for (offset, char) in text.enumerated() { coordinator.typeToSelect(char, now: Double(offset) * 0.1) }
    }

    @Test func typeToSelectFollowsTheNamesShown() {
        let coordinator = makeCoordinator()
        let document = FileItem(path: "Report.docx", name: "Report.docx", size: -1, mimeType: "", modTime: nil,
                                isDir: false, fileID: "1AbC", qualifiedRemotePath: "r:Report.docx")
        let plain = file("Report 2.txt", id: "plain", size: 5)
        coordinator.serviceDocument = { $0 == document ? self.document(for: $0) : nil }
        _ = coordinator.applyFilesIfChanged([document, plain])

        typeAhead("Report", in: coordinator)
        #expect(coordinator.selection.ids == [document.id])
        // The bare name ends here: the export's ".docx" is not part of what is shown.
        coordinator.selection.clear()
        coordinator.typeToSelect(".", now: 0.7)
        #expect(coordinator.selection.ids.isEmpty)
        coordinator.keyboard.resetBuffer()
        typeAhead("Report 2", in: coordinator)
        #expect(coordinator.selection.ids == [plain.id])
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
