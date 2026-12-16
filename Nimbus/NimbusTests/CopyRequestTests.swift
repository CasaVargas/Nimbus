import Foundation
import Testing
@testable import Nimbus

@Suite("CopyRequest")
@MainActor
struct CopyRequestTests {
    @Test(arguments: [
        (["Projects/notes.txt"], "Projects"),
        (["Projects/sub/a.txt", "Projects/sub/b"], "Projects/sub"),
        (["Projects/sub/a.txt", "Projects/other/b.txt"], "Projects"),
        (["Projects/sub/a.txt", "Prj/b.txt"], ""),
        (["notes.txt"], ""),
        (["Projects/sub/a.txt", "notes.txt"], ""),
        (["Projects/sub"], "Projects"),
        ([], ""),
    ])
    func sourceFolderIsTheItemsSharedFolder(paths: [String], folder: String) {
        let request = CopyRequest(
            sourceRemote: "source",
            target: DropIntent.DropTarget(remote: "target", path: ""),
            items: paths.map { DropIntent.Item(name: ($0 as NSString).lastPathComponent, path: $0, size: 1, isDir: false) },
            conflictPolicy: .rename
        )
        #expect(request.sourceFolder == folder)
    }

    @Test func requestKeepsProvidedDefaultAndAllowsOverride() {
        let target = DropIntent.DropTarget(remote: "target", path: "/Inbox")
        let items = [DropIntent.Item(name: "report.pdf", path: "/report.pdf", size: 42, isDir: false)]

        var request = CopyRequest(
            sourceRemote: "source",
            target: target,
            items: items,
            conflictPolicy: .skip
        )

        #expect(request.conflictPolicy == .skip)

        request.conflictPolicy = .overwrite

        #expect(request.conflictPolicy == .overwrite)
    }

    /// The copy question redraws only when its request differs, so a new
    /// policy must make it differ.
    @Test func changingThePolicyMakesARequestDiffer() {
        let original = CopyRequest(
            sourceRemote: "source",
            target: DropIntent.DropTarget(remote: "target", path: "Inbox"),
            items: [DropIntent.Item(name: "report.pdf", path: "report.pdf", size: 42, isDir: false)],
            conflictPolicy: .rename
        )
        var changed = original
        changed.conflictPolicy = .skip

        #expect(changed != original)
    }
}
