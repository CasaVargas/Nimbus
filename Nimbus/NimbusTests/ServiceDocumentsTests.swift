import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("Service documents memo")
@MainActor
struct ServiceDocumentsTests {
    private static let docxMime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    @Test func memoIsForgottenWhenRouterOrMD5RequestedChanges() {
        let s3Entries: [String: CloudCapabilities.Entry] = [
            "cloud": .init(shareLinks: false, backendType: "s3", schemaVersion: 1),
        ]
        let driveEntries: [String: CloudCapabilities.Entry] = [
            "cloud": .init(shareLinks: false, backendType: "drive", schemaVersion: 1),
        ]
        let doc = FileItem(
            path: "Doc.docx", name: "Doc.docx", size: -1, mimeType: Self.docxMime,
            modTime: nil, isDir: false, fileID: "1AbC", qualifiedRemotePath: "cloud:Doc.docx"
        )
        let link = FileItem(
            path: "Form.webloc", name: "Form.webloc", size: 120, mimeType: "application/x-link-webloc",
            modTime: nil, isDir: false, fileID: "1AbC", qualifiedRemotePath: "cloud:Form.webloc"
        )

        let docs = ServiceDocuments(router: MemberRouter(remoteName: "cloud", entries: s3Entries), md5Requested: false)
        // Populate memo with nil while routed to a non-document backend.
        #expect(docs.document(for: doc) == nil)
        #expect(!docs.isServiceDocument(doc))

        // Updating router invalidates the memo.
        docs.router = MemberRouter(remoteName: "cloud", entries: driveEntries)
        #expect(docs.document(for: doc)?.name == "Doc")
        #expect(docs.isServiceDocument(doc))

        // Without MD5, a link export is memoized as nil.
        #expect(docs.document(for: link) == nil)
        #expect(!docs.isServiceDocument(link))

        // Updating md5Requested invalidates the memo.
        docs.md5Requested = true
        #expect(docs.document(for: link)?.name == "Form")
        #expect(docs.isServiceDocument(link))

        // Clearing md5Requested invalidates the memo again.
        docs.md5Requested = false
        #expect(docs.document(for: link) == nil)
    }
}
