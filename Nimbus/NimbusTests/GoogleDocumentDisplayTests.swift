import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("Google document display")
struct GoogleDocumentDisplayTests {
    private static let docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    private static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    private static let pptx = "application/vnd.openxmlformats-officedocument.presentationml.presentation"

    private static func display(
        _ name: String, mimeType: String = xlsx, size: Int64 = -1, fileID: String? = "1AbC",
        isDir: Bool = false, hashes: [String: String]? = nil, backendType: String = "drive"
    ) -> GoogleDocumentDisplay? {
        let file = FileItem(path: name, name: name, size: size, mimeType: mimeType, modTime: nil, isDir: isDir,
                            fileID: fileID, qualifiedRemotePath: "r:\(name)", hashes: hashes)
        let state = ServiceDocumentItemState(file: file, backendType: backendType, md5Requested: true)
        return GoogleDocumentDisplay(file: file, state: state)
    }

    @Test func aSheetShowsItsBareNameAndKind() throws {
        let sheet = try #require(Self.display("Budget 2027.xlsx"))
        #expect(sheet.name == "Budget 2027")
        #expect(sheet.suffix == ".xlsx")
        #expect(sheet.kind == .sheets)
        #expect(sheet.target.kind == .googleSheets)
    }

    @Test func docsSlidesAndDrawingsAreToldApart() {
        #expect(Self.display("A.docx", mimeType: Self.docx)?.kind == .docs)
        #expect(Self.display("A.pptx", mimeType: Self.pptx)?.kind == .slides)
        #expect(Self.display("Diagram.svg", mimeType: "image/svg+xml")?.kind == .drawings)
        #expect(Self.display("Notes.txt", mimeType: "text/plain")?.kind == .other)
    }

    @Test func aTitleWithDotsKeepsThemWhenRenamed() throws {
        let sheet = try #require(Self.display("Q1.2026 plan.xlsx"))
        #expect(sheet.name == "Q1.2026 plan")
        #expect(sheet.fileName(forTyped: "Q2.2026 plan") == "Q2.2026 plan.xlsx")
    }

    @Test func aTypedExtensionBecomesPartOfTheTitle() throws {
        let sheet = try #require(Self.display("Budget.xlsx"))
        #expect(sheet.fileName(forTyped: "Budget.xlsx") == "Budget.xlsx.xlsx")
        #expect(sheet.fileName(forTyped: "") == nil)
        #expect(sheet.fileName(forTyped: "  ") == nil)
    }

    @Test func aNativeDocumentHasNoSuffix() throws {
        let native = try #require(Self.display("Q1.2026", mimeType: "application/vnd.google-apps.document"))
        #expect(native.suffix == "")
        #expect(native.name == "Q1.2026")
    }

    @Test func itemsThatDoNotOpenInGoogleAreNotShownAsDocuments() {
        #expect(Self.display("Real.xlsx", size: 3492, hashes: ["md5": "abc"]) == nil)
        #expect(Self.display("A.xlsx", fileID: nil) == nil)
        #expect(Self.display("A.xlsx", fileID: "bad id") == nil)
        #expect(Self.display("Folder", isDir: true) == nil)
        #expect(Self.display("Paper.paper", mimeType: "text/plain", backendType: "dropbox") == nil)
    }

    @Test func kindLabels() {
        #expect(GoogleDocumentKind.docs.label == "Google Docs")
        #expect(GoogleDocumentKind.sheets.label == "Google Sheets")
        #expect(GoogleDocumentKind.slides.label == "Google Slides")
        #expect(GoogleDocumentKind.drawings.label == "Google Drawings")
        #expect(GoogleDocumentKind.other.label == "Google document")
    }
}
