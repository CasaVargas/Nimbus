import AppKit
import RcloneKit
import Testing
@testable import Nimbus

@Suite("File icons")
@MainActor
struct FileIconTests {
    @Test(arguments: [GoogleDocumentKind.docs, .sheets, .slides, .drawings, .other])
    func everyGoogleKindHasASymbol(kind: GoogleDocumentKind) {
        // A misspelled symbol name gives an empty image instead of the square.
        let square = NSSize(width: FileIcon.squareSide, height: FileIcon.squareSide)
        #expect(FileIcon.image(for: kind).size == square)
        #expect(FileIcon.image(for: kind, onSelection: true).size == square)
        // The white variant is its own image, not the colored one again.
        #expect(FileIcon.image(for: kind) !== FileIcon.image(for: kind, onSelection: true))
    }

    @Test func anOrdinaryFileKeepsItsTypeIcon() {
        let file = FileItem(path: "a.pdf", name: "a.pdf", size: 5, mimeType: "application/pdf", modTime: nil,
                            isDir: false, fileID: nil, qualifiedRemotePath: "r:a.pdf")
        #expect(FileIcon.image(for: file, googleDocument: nil) === FileIcon.image(forFilename: "a.pdf"))
    }
}
