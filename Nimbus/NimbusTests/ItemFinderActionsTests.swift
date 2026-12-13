import AppKit
import Foundation
import RcloneKit
import Testing
@testable import Nimbus

/// Show in Finder, Copy Path, Copy Nimbus Link and Copy rclone Path: the
/// shared helpers in `FinderIntegration` and the list view's context menu
/// that offers them.
@MainActor
@Suite("Show in Finder and the copy commands")
struct ItemFinderActionsTests {
    private static func item(_ path: String, isDir: Bool = false) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: 10,
                 mimeType: isDir ? "inode/directory" : "text/plain", modTime: nil, isDir: isDir, fileID: nil,
                 qualifiedRemotePath: "Personal:\(path)")
    }

    // MARK: Helpers

    private static func scratchPasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("ItemFinderActionsTests-\(UUID().uuidString)"))
    }

    @Test func copyRclonePathReplacesTheClipboard() {
        let pasteboard = Self.scratchPasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)

        FinderIntegration.copyRclonePath(remote: "Work", path: "Docs/a.txt", to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "Work:Docs/a.txt")
        #expect(pasteboard.pasteboardItems?.count == 1)

        FinderIntegration.copyRclonePath(remote: "Personal", path: "", to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "Personal:")
    }

    @Test func copyFinderPathCopiesThePOSIXPath() async {
        let pasteboard = Self.scratchPasteboard()
        defer { pasteboard.releaseGlobally() }
        let path = "/Users/x/Library/CloudStorage/Nimbus-Personal/Docs/a b.txt"
        let bridge = FinderURLBridge(url: URL(fileURLWithPath: path))

        await FinderIntegration.copyFinderPath(remote: "Personal", path: "Docs/a b.txt", bridge: bridge, to: pasteboard)

        #expect(pasteboard.string(forType: .string) == path)
        #expect(bridge.requested == ["Personal:Docs/a b.txt"])
    }

    @Test func copyFinderPathKeepsTheClipboardWithoutALocation() async {
        let pasteboard = Self.scratchPasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("old", forType: .string)

        await FinderIntegration.copyFinderPath(remote: "Personal", path: "Docs/a.txt", bridge: FinderURLBridge(url: nil), to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "old")
    }

    @Test func copyNimbusLinkWritesTextAndURL() {
        let pasteboard = Self.scratchPasteboard()
        defer { pasteboard.releaseGlobally() }

        FinderIntegration.copyNimbusLink(remote: "Work", path: "Docs/a b.txt", to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "nimbus://show/Work:Docs/a%20b.txt")
        #expect(NSURL(from: pasteboard)?.absoluteString == "nimbus://show/Work:Docs/a%20b.txt")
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
        menu?.items.filter { !$0.isSeparatorItem && !$0.isAlternate }.map(\.title) ?? []
    }

    /// Each alternate item, with the item it replaces while ⌥ is held.
    private func alternates(_ menu: NSMenu?) -> [(primary: String, alternate: String)] {
        guard let items = menu?.items else { return [] }
        return items.indices.filter { items[$0].isAlternate }.map { (items[$0 - 1].title, items[$0].title) }
    }

    @Test func listMenuOffersBothWhenTheCloudIsInFinder() {
        let menu = coordinator(isInFinder: true).contextMenu(forRow: 0)
        #expect(titles(menu) == ["Open", "Download…", "Show in Finder", "Copy Path", "Copy Nimbus Link", "Copy", "Duplicate", "Rename", "Delete"])
    }

    @Test func listMenuLeavesOutShowInFinderOtherwise() {
        let menu = coordinator(isInFinder: false).contextMenu(forRow: 0)
        #expect(titles(menu) == ["Open", "Download…", "Copy Nimbus Link", "Copy", "Duplicate", "Rename", "Delete"])
    }

    @Test func listMenuOffersTheRclonePathBehindTheLink() throws {
        for isInFinder in [true, false] {
            let menu = coordinator(isInFinder: isInFinder).contextMenu(forRow: 0)
            let pairs = alternates(menu)
            try #require(pairs.count == 1)
            #expect(pairs[0] == ("Copy Nimbus Link", "Copy rclone Path"))
            let items = try #require(menu?.items)
            let index = try #require(items.firstIndex { $0.isAlternate })
            #expect(items[index].keyEquivalentModifierMask == [.option])
            #expect(items[index].keyEquivalent == items[index - 1].keyEquivalent)
        }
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
        #expect(titles(menu) == ["Open", "Add to Bookmarks", "Download…", "Show in Finder", "Copy Path", "Copy Nimbus Link", "Copy"])
    }

    @Test func listMenuItemsSendTheirActionForTheClickedFile() throws {
        var received: [(String, FileAction)] = []
        // A menu item holds its target weakly: keep the coordinator alive.
        let coordinator = coordinator(isInFinder: true) { received.append(($0.path, $1)) }
        let menu = try #require(coordinator.contextMenu(forRow: 0))
        let reveal = try #require(menu.items.firstIndex { $0.title == "Show in Finder" })
        let copy = try #require(menu.items.firstIndex { $0.title == "Copy Path" })
        let link = try #require(menu.items.firstIndex { $0.title == "Copy Nimbus Link" })
        let rclone = try #require(menu.items.firstIndex { $0.title == "Copy rclone Path" })

        withExtendedLifetime(coordinator) {
            menu.performActionForItem(at: reveal)
            menu.performActionForItem(at: copy)
            menu.performActionForItem(at: link)
            menu.performActionForItem(at: rclone)
        }

        #expect(received.map(\.0) == Array(repeating: "Docs/a.txt", count: 4))
        #expect(received.map(\.1) == [.revealInFinder, .copyPath, .copyNimbusLink, .copyRclonePath])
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
