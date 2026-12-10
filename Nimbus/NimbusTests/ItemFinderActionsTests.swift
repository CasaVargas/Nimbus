import AppKit
import Foundation
import RcloneKit
import Testing
@testable import Nimbus

/// Show in Finder and Copy Path: the shared helpers in `FinderIntegration`
/// and the list view's context menu that offers them.
@MainActor
@Suite("Show in Finder and Copy Path")
struct ItemFinderActionsTests {
    private static func item(_ path: String, isDir: Bool = false) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: 10,
                 mimeType: isDir ? "inode/directory" : "text/plain", modTime: nil, isDir: isDir, fileID: nil,
                 qualifiedRemotePath: "Personal:\(path)")
    }

    // MARK: Helpers

    @Test func pathTextIsRemoteColonPath() {
        #expect(FinderIntegration.pathText(remote: "Personal", path: "Photos/Half Dome.heic")
                == "Personal:Photos/Half Dome.heic")
        #expect(FinderIntegration.pathText(remote: "Personal", path: "") == "Personal:")
    }

    @Test func copyPathReplacesTheClipboard() {
        let pasteboard = NSPasteboard(name: .init("ItemFinderActionsTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)

        FinderIntegration.copyPath(remote: "Work", path: "Docs/a.txt", to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "Work:Docs/a.txt")
        #expect(pasteboard.pasteboardItems?.count == 1)
    }

    @Test func revealSelectsTheItemsFinderURL() async {
        let url = URL(fileURLWithPath: "/tmp/Personal/Docs/a.txt")
        let bridge = FinderURLBridge(url: url)
        var selected: [[URL]] = []

        await FinderIntegration.revealItem(remote: "Personal", path: "Docs/a.txt", bridge: bridge) { selected.append($0) }

        #expect(bridge.requested == ["Personal:Docs/a.txt"])
        #expect(selected == [[url]])
    }

    @Test func revealDoesNothingWithoutAFinderLocation() async {
        let bridge = FinderURLBridge(url: nil)
        var selected: [[URL]] = []

        await FinderIntegration.revealItem(remote: "Personal", path: "Docs/a.txt", bridge: bridge) { selected.append($0) }

        #expect(selected.isEmpty)
    }

    // MARK: List view context menu

    private func coordinator(isInFinder: Bool, allowsModifying: Bool = true,
                             onAction: @escaping (FileItem, FileAction) -> Void = { _, _ in }) -> FileTableCoordinator {
        let coordinator = FileTableCoordinator(
            selection: Selection<String>(), keyboard: KeyboardCoordinator(),
            onOpen: { _ in }, onContextAction: onAction, onQuickLook: { _ in }, onSortHeaderClick: { _ in })
        coordinator.files = [Self.item("Docs/a.txt"), Self.item("Docs/Old", isDir: true)]
        coordinator.isInFinder = isInFinder
        coordinator.allowsModifying = allowsModifying
        return coordinator
    }

    private func titles(_ menu: NSMenu?) -> [String] {
        menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
    }

    @Test func listMenuOffersBothWhenTheCloudIsInFinder() {
        let menu = coordinator(isInFinder: true).contextMenu(forRow: 0)
        #expect(titles(menu) == ["Open", "Download…", "Show in Finder", "Copy Path", "Copy", "Duplicate", "Rename", "Delete"])
    }

    @Test func listMenuLeavesOutShowInFinderOtherwise() {
        let menu = coordinator(isInFinder: false).contextMenu(forRow: 0)
        #expect(titles(menu) == ["Open", "Download…", "Copy Path", "Copy", "Duplicate", "Rename", "Delete"])
    }

    @Test func listMenuSetsDeleteApartFromRename() throws {
        let menu = try #require(coordinator(isInFinder: true).contextMenu(forRow: 0))
        let delete = try #require(menu.items.firstIndex { $0.title == "Delete" })
        try #require(delete >= 2)
        #expect(menu.items[delete - 1].isSeparatorItem)
        #expect(menu.items[delete - 2].title == "Rename")
    }

    @Test func listMenuOffersBothOnAFixedTopLevelFolder() {
        let menu = coordinator(isInFinder: true, allowsModifying: false).contextMenu(forRow: 1)
        #expect(titles(menu) == ["Open", "Add to Bookmarks", "Download…", "Show in Finder", "Copy Path", "Copy"])
    }

    @Test func listMenuItemsSendTheirActionForTheClickedFile() throws {
        var received: [(String, FileAction)] = []
        // A menu item holds its target weakly: keep the coordinator alive.
        let coordinator = coordinator(isInFinder: true) { received.append(($0.path, $1)) }
        let menu = try #require(coordinator.contextMenu(forRow: 0))
        let reveal = try #require(menu.items.firstIndex { $0.title == "Show in Finder" })
        let copy = try #require(menu.items.firstIndex { $0.title == "Copy Path" })

        withExtendedLifetime(coordinator) {
            menu.performActionForItem(at: reveal)
            menu.performActionForItem(at: copy)
        }

        #expect(received.map(\.0) == ["Docs/a.txt", "Docs/a.txt"])
        #expect(received.map(\.1) == [.revealInFinder, .copyPath])
    }
}

@MainActor
private final class FinderURLBridge: FileProviderBridgeProtocol {
    let url: URL?
    var requested: [String] = []

    init(url: URL?) { self.url = url }

    func isRegistered(remote _: String) -> Bool { url != nil }

    func urlForItem(remote: String, path: String) async -> URL? {
        requested.append("\(remote):\(path)")
        return url
    }

    func isItemMaterialized(remote _: String, path _: String) async -> Bool { false }
    func wasRecentlyEvicted(remote _: String, path _: String) async -> Bool { false }
}
