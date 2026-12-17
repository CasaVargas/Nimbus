import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("Service document")
struct ServiceDocumentTests {
    private static let docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    private static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    private static let pptx = "application/vnd.openxmlformats-officedocument.presentationml.presentation"

    private static func display(
        _ name: String, mimeType: String = xlsx, size: Int64 = -1, fileID: String? = "1AbC",
        isDir: Bool = false, hashes: [String: String]? = nil, backendType: String = "drive"
    ) -> ServiceDocument? {
        let file = FileItem(path: name, name: name, size: size, mimeType: mimeType, modTime: nil, isDir: isDir,
                            fileID: fileID, qualifiedRemotePath: "r:\(name)", hashes: hashes)
        let state = ServiceDocumentItemState(file: file, backendType: backendType, md5Requested: true)
        return ServiceDocument(googleFile: file, state: state)
    }

    @Test func resolveShowsOnlyDocumentsOnADriveLeaf() {
        let file = FileItem(path: "Budget 2027.xlsx", name: "Budget 2027.xlsx", size: -1, mimeType: Self.xlsx,
                            modTime: nil, isDir: false, fileID: "1AbC", qualifiedRemotePath: "r:Budget 2027.xlsx", hashes: nil)
        func resolved(on backendType: String) -> ServiceDocument? {
            let router = MemberRouter(
                remoteName: "r", entries: ["r": .init(shareLinks: true, backendType: backendType, schemaVersion: 1)])
            return ServiceDocument.resolve(file, router: router, md5Requested: true)
        }
        #expect(resolved(on: "drive")?.name == "Budget 2027")
        #expect(resolved(on: "s3") == nil)
        #expect(resolved(on: "dropbox") == nil)
    }

    @Test func aSheetShowsItsBareNameAndKind() throws {
        let sheet = try #require(Self.display("Budget 2027.xlsx"))
        #expect(sheet.name == "Budget 2027")
        #expect(sheet.suffix == ".xlsx")
        #expect(sheet.kindLabel == GoogleDocumentKind.sheets.label)
        #expect(sheet.symbol == GoogleDocumentKind.sheets.symbol)
        #expect(sheet.target.kind == .googleSheets)
    }

    @Test func docsSlidesAndDrawingsAreToldApart() throws {
        let docs = try #require(Self.display("A.docx", mimeType: Self.docx))
        #expect(docs.kindLabel == GoogleDocumentKind.docs.label)
        #expect(docs.symbol == GoogleDocumentKind.docs.symbol)

        let slides = try #require(Self.display("A.pptx", mimeType: Self.pptx))
        #expect(slides.kindLabel == GoogleDocumentKind.slides.label)
        #expect(slides.symbol == GoogleDocumentKind.slides.symbol)

        let drawings = try #require(Self.display("Diagram.svg", mimeType: "image/svg+xml"))
        #expect(drawings.kindLabel == GoogleDocumentKind.drawings.label)
        #expect(drawings.symbol == GoogleDocumentKind.drawings.symbol)

        let other = try #require(Self.display("Notes.txt", mimeType: "text/plain"))
        #expect(other.kindLabel == GoogleDocumentKind.other.label)
        #expect(other.symbol == GoogleDocumentKind.other.symbol)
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

    @Test func noExportForANativeKindWithoutFileExports() throws {
        let form = try #require(Self.display("Survey", mimeType: "application/vnd.google-apps.form"))
        #expect(!form.offersExport)
        let doc = try #require(Self.display("Notes", mimeType: "application/vnd.google-apps.document"))
        #expect(doc.offersExport)
    }

    @Test func offersExportForNonLinkDocumentOfAnyKind() throws {
        let doc = try #require(Self.display("Notes.pdf", mimeType: "application/pdf"))
        #expect(doc.kindLabel == GoogleDocumentKind.other.label)
        #expect(doc.offersExport)
        let link = try #require(Self.display("Notes.docx.webloc", mimeType: "application/x-link-webloc"))
        #expect(!link.offersExport)
        #expect(try #require(Self.display("Budget.xlsx")).offersExport)
    }

    @Test func kindLabels() {
        #expect(GoogleDocumentKind.docs.label == "Google Docs")
        #expect(GoogleDocumentKind.sheets.label == "Google Sheets")
        #expect(GoogleDocumentKind.slides.label == "Google Slides")
        #expect(GoogleDocumentKind.drawings.label == "Google Drawings")
        #expect(GoogleDocumentKind.other.label == "Google document")
    }

    @Test func linkNameForGoogleDocuments() throws {
        let doc = try #require(Self.display("Report.docx", mimeType: Self.docx))
        #expect(doc.linkName == "Report.webloc")

        let dotted = try #require(Self.display("Report.v2.docx", mimeType: Self.docx))
        #expect(dotted.linkName == "Report.v2.webloc")

        let form = try #require(Self.display("Form.webloc", mimeType: "application/x-link-webloc", size: 120))
        #expect(form.linkName == "Form.webloc")

        let native = try #require(Self.display("Q1.2026", mimeType: "application/vnd.google-apps.document"))
        #expect(native.linkName == "Q1.2026.webloc")

        let missingSuffix = try #require(Self.display("Report", mimeType: Self.docx))
        #expect(missingSuffix.linkName == nil)
    }
}
