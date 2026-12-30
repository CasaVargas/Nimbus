import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("Finder path")
struct FinderPathTests {
    private static let docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    private static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

    private static func docItem(path: String, mimeType: String = docx) throws -> (file: FileItem, document: ServiceDocument) {
        let name = (path as NSString).lastPathComponent
        let file = FileItem(
            path: path,
            name: name,
            size: -1,
            mimeType: mimeType,
            modTime: nil,
            isDir: false,
            fileID: "1AbC",
            qualifiedRemotePath: "gdrive:\(path)",
            hashes: nil
        )
        let state = ServiceDocumentItemState(file: file, backendType: "drive", md5Requested: true)
        let document = try #require(ServiceDocument(googleFile: file, state: state))
        return (file, document)
    }

    private static func finderPath(
        of file: FileItem, document: ServiceDocument?, remote: String, modes: GoogleDocumentModes
    ) -> String {
        FinderIntegration.finderPath(of: file, finderName: document?.finderName(in: remote, modes: modes))
    }

    @Test func copiesKeepTheListedPath() throws {
        let (file, document) = try Self.docItem(path: "Work/Report.docx")
        let modes = GoogleDocumentModes(recorded: ["gdrive": .copies])
        #expect(Self.finderPath(of: file, document: document, remote: "gdrive", modes: modes)
                == "Work/Report.docx")
    }

    @Test func unrecordedKeepsTheListedPath() throws {
        let (file, document) = try Self.docItem(path: "Work/Report.docx")
        #expect(Self.finderPath(of: file, document: document, remote: "gdrive", modes: .unrecorded)
                == "Work/Report.docx")
    }

    @Test func linksMapTheName() throws {
        let modes = GoogleDocumentModes(recorded: ["gdrive": .links])
        let (nested, nestedDoc) = try Self.docItem(path: "Work/Report.docx")
        #expect(Self.finderPath(of: nested, document: nestedDoc, remote: "gdrive", modes: modes)
                == "Work/Report.webloc")

        let (root, rootDoc) = try Self.docItem(path: "Report.docx")
        #expect(Self.finderPath(of: root, document: rootDoc, remote: "gdrive", modes: modes)
                == "Report.webloc")
    }

    @Test func otherLocationsModeDoesntApply() throws {
        let (file, document) = try Self.docItem(path: "Work/Report.docx")
        let modes = GoogleDocumentModes(recorded: ["Work": .links, "gdrive": .copies])
        #expect(Self.finderPath(of: file, document: document, remote: "gdrive", modes: modes)
                == "Work/Report.docx")
    }

    @Test func plainFilesAndFoldersKeepTheirPath() {
        let modes = GoogleDocumentModes(recorded: ["gdrive": .links])
        let plain = FileItem(
            path: "Work/Notes.txt",
            name: "Notes.txt",
            size: 42,
            mimeType: "text/plain",
            modTime: nil,
            isDir: false,
            fileID: nil,
            qualifiedRemotePath: "gdrive:Work/Notes.txt",
            hashes: ["md5": "abc"]
        )
        let folder = FileItem(
            path: "Work/Sub",
            name: "Sub",
            size: -1,
            mimeType: "inode/directory",
            modTime: nil,
            isDir: true,
            fileID: nil,
            qualifiedRemotePath: "gdrive:Work/Sub",
            hashes: nil
        )
        #expect(Self.finderPath(of: plain, document: nil, remote: "gdrive", modes: modes)
                == "Work/Notes.txt")
        #expect(Self.finderPath(of: folder, document: nil, remote: "gdrive", modes: modes)
                == "Work/Sub")
    }

    @Test func titleWithDotsKeepsDotsBeforeWebloc() throws {
        let modes = GoogleDocumentModes(recorded: ["gdrive": .links])
        let (file, document) = try Self.docItem(path: "Work/Q1.2026 plan.xlsx", mimeType: Self.xlsx)
        #expect(Self.finderPath(of: file, document: document, remote: "gdrive", modes: modes)
                == "Work/Q1.2026 plan.webloc")
    }

    @Test func combineLocationUsesItsOwnMode() throws {
        let modes = GoogleDocumentModes(recorded: ["comb": .links, "gdrive": .copies])
        let (file, document) = try Self.docItem(path: "docs/Report.docx")
        #expect(Self.finderPath(of: file, document: document, remote: "comb", modes: modes)
                == "docs/Report.webloc")
    }

    @Test func absentEntryInRecordedFileMapsToLinks() throws {
        let modes = GoogleDocumentModes(recorded: ["Work": .copies])
        let (file, document) = try Self.docItem(path: "Work/Report.docx")
        #expect(Self.finderPath(of: file, document: document, remote: "gdrive", modes: modes)
                == "Work/Report.webloc")
    }
}
