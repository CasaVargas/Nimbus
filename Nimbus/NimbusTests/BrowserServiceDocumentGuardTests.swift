import Foundation
import RcloneKit
import Testing
import os
@testable import Nimbus

/// The browser's refusal to rename or move a Google document in a way that
/// makes rclone copy its export and delete it.
@Suite("BrowserServiceDocumentGuard")
struct BrowserServiceDocumentGuardTests {
    private static let docxMime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    private static let entries = MemberLeafTests.entries

    private static func file(
        _ path: String, size: Int64 = -1, mimeType: String = docxMime, hashes: [String: String]? = nil
    ) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: size, mimeType: mimeType, modTime: nil,
                 isDir: false, fileID: "1AbC", qualifiedRemotePath: "r:\(path)", hashes: hashes)
    }

    /// A lookup that answers with `file` and counts its calls.
    private final class RecordingLookup: @unchecked Sendable {
        private let calls = OSAllocatedUnfairLock(initialState: 0)
        let found: BrowserServiceDocumentGuard.Found?
        init(_ file: FileItem?, md5Requested: Bool = true) {
            found = file.map { .init(file: $0, md5Requested: md5Requested) }
        }
        var count: Int { calls.withLock { $0 } }
        var lookup: BrowserServiceDocumentGuard.Lookup {
            { _ in
                self.calls.withLock { $0 += 1 }
                return self.found
            }
        }
    }

    private static func check(
        _ remote: String, _ source: String, _ destination: String, file: FileItem?, md5Requested: Bool = true,
        entries: [String: CloudCapabilities.Entry] = entries
    ) async throws -> Int {
        let recorder = RecordingLookup(file, md5Requested: md5Requested)
        try await BrowserServiceDocumentGuard(remote: remote, entries: entries)
            .check(sourcePath: source, destinationPath: destination, lookup: recorder.lookup)
        return recorder.count
    }

    // MARK: Rename

    @Test(arguments: [("gdrive", "Doc.docx", "Doc.pdf"), ("myalias", "Doc.docx", "Doc"), ("comb", "g/Doc.docx", "g/Doc.txt"),
                      ("combAlias", "Doc.docx", "Doc.docx.bak")])
    func aRenameThatChangesTheExtensionIsRefused(remote: String, source: String, destination: String) async {
        await #expect(throws: BrowserActionError.serviceDocumentRename("Doc.docx")) {
            _ = try await Self.check(remote, source, destination, file: Self.file(source))
        }
    }

    @Test func aFileFoundWithoutAskingForMD5IsNotTakenForALinkExport() async throws {
        // A Google link export has no hashes; a plain .webloc has an MD5. A file
        // the lookup found without asking for MD5 can't be told apart, so `check`
        // doesn't guard it (the browser's lookup asks again with MD5 first:
        // `aRenameInAListingWithoutMD5StatsTheFileWithMD5First`).
        let link = Self.file("Form.webloc", size: 120, mimeType: "application/x-link-webloc")
        #expect(try await Self.check("gdrive", "Form.webloc", "Form.txt", file: link, md5Requested: false) == 1)
        await #expect(throws: BrowserActionError.serviceDocumentRename("Form.webloc")) {
            _ = try await Self.check("gdrive", "Form.webloc", "Form.txt", file: link, md5Requested: true)
        }
    }

    @Test func aRenameThatKeepsTheExtensionProceedsAfterOneLookup() async throws {
        #expect(try await Self.check("gdrive", "Doc.docx", "Report.docx", file: Self.file("Doc.docx")) == 1)
        #expect(try await Self.check("comb", "g/Doc.docx", "g/Report.docx", file: Self.file("g/Doc.docx")) == 1)
    }

    @Test(arguments: ["unrouted", "missing"])
    func aRenameIsNeverAMoveEvenWhenTheMemberIsUnknown(remote: String) async throws {
        // No routed members, or no entry at all: leaves are unresolved, which
        // never counts as the same member, but a rename keeps its parent.
        #expect(try await Self.check(remote, "g/Doc.docx", "g/Report.docx", file: Self.file("g/Doc.docx")) == 1)
        await #expect(throws: BrowserActionError.serviceDocumentRename("Doc.docx")) {
            _ = try await Self.check(remote, "g/Doc.docx", "g/Doc.pdf", file: Self.file("g/Doc.docx"))
        }
        await #expect(throws: BrowserActionError.serviceDocumentRename("Doc.docx")) {
            _ = try await Self.check("gdrive", "Doc.docx", "Doc.pdf", file: Self.file("Doc.docx"), entries: [:])
        }
    }

    @Test func aGoogleAppsDocumentWithoutAnExtensionRenamesFreely() async throws {
        let native = Self.file("Q1.2026", mimeType: "application/vnd.google-apps.document")
        _ = try await Self.check("gdrive", "Q1.2026", "Q2", file: native)
    }

    @Test func aPlainWeblocWithAnMD5IsNotAServiceDocument() async throws {
        let webloc = Self.file("Link.webloc", size: 120, mimeType: "application/x-link-webloc", hashes: ["md5": "d41d8cd98f00b204"])
        _ = try await Self.check("gdrive", "Link.webloc", "Link.txt", file: webloc)
    }

    @Test func anOrdinaryFileRenamesFreely() async throws {
        _ = try await Self.check("gdrive", "a.txt", "b.jpg", file: Self.file("a.txt", size: 10, mimeType: "text/plain"))
    }

    @Test func aBackendThatHoldsNoDocumentsIsNeverLookedUp() async throws {
        #expect(try await Self.check("s3", "a.docx", "a.pdf", file: Self.file("a.docx")) == 0)
        #expect(try await Self.check("comb", "s/a.docx", "g/a.docx", file: Self.file("s/a.docx")) == 0)
    }

    // MARK: Move between members

    @Test func movingBetweenTwoDriveMembersIsRefusedBeforeAnyMove() async {
        // `sw` is the same Drive with `shared_with_me=true`: another config.
        await #expect(throws: BrowserActionError.serviceDocumentMove("Doc.docx")) {
            _ = try await Self.check("comb", "g/Doc.docx", "sw/Doc.docx", file: Self.file("g/Doc.docx"))
        }
    }

    @Test func movingWithinOneMemberAsksNothing() async throws {
        // Same member: the same Drive, whatever the folder or the alias over it.
        #expect(try await Self.check("comb", "g/Doc.docx", "g/Sub/Doc.docx", file: Self.file("g/Doc.docx")) == 0)
        #expect(try await Self.check("comb", "g/Doc.docx", "w/Doc.docx", file: Self.file("g/Doc.docx")) == 0)
        #expect(try await Self.check("comb", "a/Doc.docx", "g/Doc.docx", file: Self.file("a/Doc.docx")) == 0)
        #expect(try await Self.check("gdrive", "Doc.docx", "Sub/Doc.docx", file: Self.file("Doc.docx")) == 0)
    }

    @Test(arguments: ["gone/Doc.docx", "l/Doc.docx"])
    func movingIntoADeletedOrLocalMemberIsRefused(destination: String) async {
        await #expect(throws: BrowserActionError.serviceDocumentMove("Doc.docx")) {
            _ = try await Self.check("comb", "g/Doc.docx", destination, file: Self.file("g/Doc.docx"))
        }
    }

    @Test func anUnroutedCombineIsNeverTrustedWithADocument() async {
        await #expect(throws: BrowserActionError.serviceDocumentMove("Doc.docx")) {
            _ = try await Self.check("unrouted", "g/Doc.docx", "w/Doc.docx", file: Self.file("g/Doc.docx"))
        }
    }

    @Test func anOrdinaryFileMovesBetweenMembersAfterOneLookup() async throws {
        let plain = Self.file("g/a.txt", size: 10, mimeType: "text/plain")
        #expect(try await Self.check("comb", "g/a.txt", "sw/a.txt", file: plain) == 1)
    }

    @Test func aFileThatIsNotThereIsLeftToRclone() async throws {
        _ = try await Self.check("comb", "g/Doc.docx", "sw/Doc.docx", file: nil)
    }
}
