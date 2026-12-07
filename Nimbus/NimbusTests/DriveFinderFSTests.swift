import Testing
import Foundation
import RcloneKit
@testable import Nimbus

@Suite("DriveFinderFS")
struct DriveFinderFSTests {
    private static let overrides = DriveFinderFS.Options(overrides: true, forcesTrash: false)

    private static func fs(
        _ target: String,
        entry: CloudCapabilities.Entry? = nil,
        options: DriveFinderFS.Options = overrides
    ) throws -> String {
        DriveFinderFS.fs(for: try RcloneConnectionString(parsing: target), entry: entry, options: options)
    }

    private static func drive(exportFormats: String? = nil, formats: String? = nil) -> CloudCapabilities.Entry {
        .init(shareLinks: true, backendType: "drive", exportFormats: exportFormats, legacyFormats: formats, schemaVersion: 1)
    }

    @Test func defaultFormats() throws {
        #expect(try Self.fs("gdrive:", entry: Self.drive())
                == "gdrive,export_formats='docx,xlsx,pptx,svg,webloc',formats='',import_formats='':")
    }

    @Test func userFormatsComeFirstThenDefaultsThenWebloc() throws {
        #expect(try Self.fs("gdrive:", entry: Self.drive(exportFormats: "odt"))
                == "gdrive,export_formats='odt,docx,xlsx,pptx,svg,webloc',formats='',import_formats='':")
        // Duplicates of the defaults are dropped, case-insensitively.
        #expect(try Self.fs("gdrive:", entry: Self.drive(exportFormats: "XLSX, odt"))
                == "gdrive,export_formats='XLSX,odt,docx,pptx,svg,webloc',formats='',import_formats='':")
    }

    @Test func whitespaceAndDotsAreNormalized() throws {
        #expect(DriveFinderFS.exportFormats(for: RcloneConnectionString(name: "g", path: ""),
                                            entry: Self.drive(exportFormats: " .odt , .pdf "))
                == "odt,pdf,docx,xlsx,pptx,svg,webloc")
    }

    @Test func aLinkFormatAlreadyThereKeepsTheList() throws {
        for list in ["odt, webloc", ".webloc", "WEBLOC", "link.html", "docx,url", "desktop"] {
            #expect(DriveFinderFS.exportFormats(for: RcloneConnectionString(name: "g", path: ""),
                                                entry: Self.drive(exportFormats: list)) == list)
        }
    }

    @Test func legacyFormatsFallback() throws {
        #expect(DriveFinderFS.exportFormats(for: RcloneConnectionString(name: "g", path: ""),
                                            entry: Self.drive(formats: "ods"))
                == "ods,docx,xlsx,pptx,svg,webloc")
    }

    @Test func targetParamsWinOverConfig() throws {
        #expect(DriveFinderFS.exportFormats(for: try RcloneConnectionString(parsing: "g,export_formats=rtf:"),
                                            entry: Self.drive(exportFormats: "odt"))
                == "rtf,docx,xlsx,pptx,svg,webloc")
        #expect(DriveFinderFS.exportFormats(for: try RcloneConnectionString(parsing: "g,formats=ods:"),
                                            entry: Self.drive(exportFormats: "odt"))
                == "ods,docx,xlsx,pptx,svg,webloc")
    }

    @Test func combineMemberTargetKeepsParamsAndSubpath() throws {
        #expect(try Self.fs("gdrive,shared_with_me=true:Work", entry: Self.drive())
                == "gdrive,export_formats='docx,xlsx,pptx,svg,webloc',formats='',import_formats='',shared_with_me='true':Work")
    }

    @Test func forcesTrash() throws {
        let trash = DriveFinderFS.Options(overrides: false, forcesTrash: true)
        #expect(try Self.fs("gdrive,shared_with_me=true:Work", options: trash)
                == "gdrive,shared_with_me='true',use_trash='true':Work")
        let both = DriveFinderFS.Options(overrides: true, forcesTrash: true)
        #expect(try Self.fs("gdrive:", entry: Self.drive(), options: both)
                == "gdrive,export_formats='docx,xlsx,pptx,svg,webloc',formats='',import_formats='',use_trash='true':")
    }

    @Test func quotesALiteralQuote() throws {
        let fs = try Self.fs("gdrive:", entry: Self.drive(exportFormats: "o'dt"))
        #expect(fs == "gdrive,export_formats='o''dt,docx,xlsx,pptx,svg,webloc',formats='',import_formats='':")
        #expect(try RcloneConnectionString(parsing: fs).params["export_formats"] == "o'dt,docx,xlsx,pptx,svg,webloc")
    }

    @Test func stripInjectedKeys() {
        #expect(DriveFinderFS.stripInjectedKeys(
            "gdrive,export_formats='docx,webloc',formats='',import_formats='',shared_with_me='true':Work")
                == "gdrive,shared_with_me='true':Work")
        #expect(DriveFinderFS.stripInjectedKeys("gdrive,use_trash='true':") == "gdrive,use_trash='true':")
        #expect(DriveFinderFS.stripInjectedKeys("gdrive,shared_with_me:Work") == "gdrive,shared_with_me:Work")
        #expect(DriveFinderFS.stripInjectedKeys("/Volumes/x") == "/Volumes/x")
    }
}
