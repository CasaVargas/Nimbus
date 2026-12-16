import Testing
import Foundation
import RcloneKit
@testable import Nimbus

@Suite("DriveFinderFS")
struct DriveFinderFSTests {
    private static let overrides = DriveFinderFS.Options(documents: .copies, forcesTrash: false)

    private static func fs(
        _ target: String,
        entry: CloudCapabilities.Entry? = nil,
        options: DriveFinderFS.Options = overrides
    ) throws -> String {
        DriveFinderFS.fs(for: try RcloneConnectionString(parsing: target), entry: entry, options: options)
    }

    private static func exportFormats(
        _ target: String = "g:",
        entry: CloudCapabilities.Entry? = nil
    ) throws -> String? {
        let fs = try Self.fs(target, entry: entry)
        return try RcloneConnectionString(parsing: fs).params["export_formats"]
    }

    private static func drive(exportFormats: String? = nil, formats: String? = nil) -> CloudCapabilities.Entry {
        .init(shareLinks: true, backendType: "drive", exportFormats: exportFormats, legacyFormats: formats, schemaVersion: 1)
    }

    private static func params(_ fs: String) throws -> [String: String] {
        try RcloneConnectionString(parsing: fs).params
    }

    @Test func exportOnlySetsOneFormat() throws {
        let only = DriveFinderFS.Options(documents: nil, forcesTrash: false, exportOnly: "pdf")
        let params = try Self.params(try Self.fs("gdrive:", entry: Self.drive(exportFormats: "odt"), options: only))
        #expect(params["export_formats"] == "pdf")
        #expect(params["formats"] == "")
        #expect(params["import_formats"] == nil)
    }

    @Test func exportOnlyWinsOverOverrides() throws {
        let only = DriveFinderFS.Options(documents: .copies, forcesTrash: false, exportOnly: "pdf")
        let params = try Self.params(try Self.fs("gdrive:", entry: Self.drive(exportFormats: "odt"), options: only))
        #expect(params["export_formats"] == "pdf")
        #expect(params["formats"] == "")
        #expect(params["import_formats"] == "")
    }

    @Test func exportOnlyKeepsTrash() throws {
        let options = DriveFinderFS.Options(documents: nil, forcesTrash: true, exportOnly: "pdf")
        let params = try Self.params(try Self.fs("gdrive:", options: options))
        #expect(params["export_formats"] == "pdf")
        #expect(params["use_trash"] == "true")
    }

    @Test func exportOnlyIsNotEmpty() {
        #expect(DriveFinderFS.Options(documents: nil, forcesTrash: false).isEmpty)
        #expect(!DriveFinderFS.Options(documents: nil, forcesTrash: false, exportOnly: "pdf").isEmpty)
    }

    @Test func configuredFormatsOrder() throws {
        let entry = Self.drive(exportFormats: "odt", formats: "ods")
        let leaf = try RcloneConnectionString(parsing: "g,export_formats='.docx, pdf,':")
        #expect(DriveFinderFS.configuredExportFormats(for: leaf, entry: entry) == ["docx", "pdf"])
        // The leaf's `formats` also beats the entry's `export_formats`.
        let legacy = try RcloneConnectionString(parsing: "g,formats=ods:")
        #expect(DriveFinderFS.configuredExportFormats(for: legacy, entry: entry) == ["ods"])
        let plain = try RcloneConnectionString(parsing: "g:")
        #expect(DriveFinderFS.configuredExportFormats(for: plain, entry: entry) == ["odt"])
        #expect(DriveFinderFS.configuredExportFormats(for: plain, entry: Self.drive(formats: "ods")) == ["ods"])
        #expect(DriveFinderFS.configuredExportFormats(for: plain, entry: nil).isEmpty)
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
        #expect(try Self.exportFormats(entry: Self.drive(exportFormats: " .odt , .pdf "))
                == "odt,pdf,docx,xlsx,pptx,svg,webloc")
    }

    @Test func aLinkFormatAlreadyThereKeepsTheList() throws {
        for list in ["odt, webloc", ".webloc", "WEBLOC", "link.html", "docx,url", "desktop"] {
            #expect(try Self.exportFormats(entry: Self.drive(exportFormats: list)) == list)
        }
    }

    @Test func legacyFormatsFallback() throws {
        #expect(try Self.exportFormats(entry: Self.drive(formats: "ods"))
                == "ods,docx,xlsx,pptx,svg,webloc")
    }

    @Test func targetParamsWinOverConfig() throws {
        #expect(try Self.exportFormats("g,export_formats=rtf:", entry: Self.drive(exportFormats: "odt"))
                == "rtf,docx,xlsx,pptx,svg,webloc")
        #expect(try Self.exportFormats("g,formats=ods:", entry: Self.drive(exportFormats: "odt"))
                == "ods,docx,xlsx,pptx,svg,webloc")
    }

    @Test func combineMemberTargetKeepsParamsAndSubpath() throws {
        #expect(try Self.fs("gdrive,shared_with_me=true:Work", entry: Self.drive())
                == "gdrive,export_formats='docx,xlsx,pptx,svg,webloc',formats='',import_formats='',shared_with_me='true':Work")
    }

    @Test func forcesTrash() throws {
        let trash = DriveFinderFS.Options(documents: nil, forcesTrash: true)
        #expect(try Self.fs("gdrive,shared_with_me=true:Work", options: trash)
                == "gdrive,shared_with_me='true',use_trash='true':Work")
        let both = DriveFinderFS.Options(documents: .copies, forcesTrash: true)
        #expect(try Self.fs("gdrive:", entry: Self.drive(), options: both)
                == "gdrive,export_formats='docx,xlsx,pptx,svg,webloc',formats='',import_formats='',use_trash='true':")
    }

    @Test func linksSetsOnlyWebloc() throws {
        let links = DriveFinderFS.Options(documents: .links, forcesTrash: false)
        #expect(try Self.fs("gdrive:", entry: Self.drive(exportFormats: "odt"), options: links)
                == "gdrive,export_formats='webloc',formats='',import_formats='':")
        #expect(try Self.fs("g,export_formats=rtf:Work", entry: Self.drive(exportFormats: "odt"), options: links)
                == "g,export_formats='webloc',formats='',import_formats='':Work")
    }

    @Test func linksKeepsUseTrash() throws {
        let linksTrash = DriveFinderFS.Options(documents: .links, forcesTrash: true)
        #expect(try Self.fs("gdrive:", entry: Self.drive(exportFormats: "odt"), options: linksTrash)
                == "gdrive,export_formats='webloc',formats='',import_formats='',use_trash='true':")
    }

    @Test func linksAlwaysReportsAppendedLinkFormat() throws {
        let links = DriveFinderFS.Options(documents: .links, forcesTrash: false)
        let leaf = try RcloneConnectionString(parsing: "gdrive:")
        for list: String? in [nil, "webloc", " .WEBLOC ,docx", "docx,webloc", "url"] {
            let applied = DriveFinderFS.applying(links, to: leaf, entry: Self.drive(exportFormats: list))
            #expect(applied.appendedLinkFormat)
        }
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
