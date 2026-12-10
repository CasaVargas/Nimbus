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

    private func file(_ name: String, id: String? = nil, size: Int64 = -1) -> FileItem {
        FileItem(path: name, name: name, size: size, mimeType: "", modTime: nil, isDir: false,
                 fileID: id ?? "id-\(name)", qualifiedRemotePath: "r:\(name)")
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

        let fresh = [file("a", size: 10), file("b")]
        #expect(coordinator.applyFilesIfChanged(fresh))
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
}
