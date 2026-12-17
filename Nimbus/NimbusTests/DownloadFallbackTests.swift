import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("DownloadFallback")
struct DownloadFallbackTests {
    private static let injected = "export_formats='docx,xlsx,pptx,svg,webloc',formats='',import_formats=''"

    private func decide(_ fs: String, link: Bool = false, appended: Bool = false) -> DownloadFallback.Decision {
        DownloadFallback.decision(fs: fs, isLinkExport: link, appendedLinkFormat: appended)
    }

    @Test func stripsOnlyTheInjectedKeys() {
        #expect(decide("gdrive,\(Self.injected):") == .download("gdrive:"))
        #expect(decide("gdrive:Work") == .download("gdrive:Work"))
        #expect(decide("/Volumes/x/p") == .download("/Volumes/x/p"))
    }

    @Test func refusesTheUsersOwnParameters() {
        #expect(decide("gdrive,\(Self.injected),shared_with_me='true':") == .refuse)
        #expect(decide("gdrive,team_drive='0ABC':Work") == .refuse)
    }

    @Test func refusesOnTheFlyRemotesExceptLocal() {
        #expect(decide(":s3,provider=AWS:bucket") == .refuse)
        #expect(decide(":drive:") == .refuse)
        #expect(decide(":local:/tmp") == .download(":local:/tmp"))
    }

    @Test func refusesALinkExportThatOnlyTheOverrideLists() {
        let fs = "gdrive,\(Self.injected):"
        #expect(decide(fs, link: true, appended: true) == .refuse)
        // A Doc exported as .docx has the same name and bytes on the user's fs.
        #expect(decide(fs, link: false, appended: true) == .download("gdrive:"))
        // The user's own list has a link format: main lists and downloads it.
        #expect(decide(fs, link: true, appended: false) == .download("gdrive:"))
    }

    @Test func refusesALinkInLinksMode() {
        #expect(
            DownloadFallback.decision(
                fs: "gdrive,export_formats='webloc',formats='',import_formats='':",
                isLinkExport: true,
                appendedLinkFormat: true
            ) == .refuse
        )
    }
}

@Suite("Drive link format carrier")
struct DriveLinkFormatCarrierTests {
    private static let entries: [String: CloudCapabilities.Entry] = [
        "plain": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
        "withLinks": .init(shareLinks: true, backendType: "drive", exportFormats: "docx,url", schemaVersion: 1),
        "odt": .init(shareLinks: true, backendType: "drive", exportFormats: "odt", schemaVersion: 1),
        "s3": .init(shareLinks: false, backendType: "s3", schemaVersion: 1),
        "alias": .init(shareLinks: true, backendType: "alias", aliasTarget: "plain:Base", schemaVersion: 1),
        "comb": .init(shareLinks: false, fixedTopLevel: true,
                      memberTargets: ["p": "plain:", "l": "withLinks:", "s": "s3:b"], backendType: "combine", schemaVersion: 1),
    ]

    private func appended(_ remote: String, _ path: String, overrides: Bool = true) throws -> Bool {
        let fs = DomainFS(client: NoopDomainRclone(), remoteName: remote, entries: Self.entries, applyingOverrides: overrides)
        return try fs.downloadLocation(path).appendedLinkFormat
    }

    @Test func aListWithoutALinkFormatIsAppendedTo() throws {
        #expect(try appended("plain", "x"))
        #expect(try appended("odt", "x"))
        #expect(try appended("alias", "x"))
        #expect(try appended("comb", "p/x"))
    }

    @Test func aListWithALinkFormatOrAnotherBackendIsNot() throws {
        #expect(try !appended("withLinks", "x"))
        #expect(try !appended("s3", "x"))
        #expect(try !appended("comb", "l/x"))
        #expect(try !appended("comb", "s/x"))
    }

    @Test func nothingIsAppendedWithoutOverrides() throws {
        #expect(try !appended("plain", "x", overrides: false))
    }

    @Test func theLocationIsTheOneLocationGives() throws {
        let fs = DomainFS(client: NoopDomainRclone(), remoteName: "comb", entries: Self.entries, applyingOverrides: true)
        #expect(try fs.downloadLocation("p/x").location == fs.location("p/x"))
        #expect(throws: DomainFSRefusal.self) { try fs.downloadLocation("p") }
    }

    @Test func linksDomainRefusesLinkFallbackAndDownloadsPlainFiles() throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
        ]
        let domainFS = DomainFS(
            client: NoopDomainRclone(),
            remoteName: "gdrive",
            entries: entries,
            applyingOverrides: true,
            documentModes: GoogleDocumentModes(recorded: ["gdrive": .links])
        )
        let (loc, appended) = try domainFS.downloadLocation("Report.webloc")
        #expect(DownloadFallback.decision(fs: loc.fs, isLinkExport: true, appendedLinkFormat: appended) == .refuse)
        #expect(DownloadFallback.decision(fs: loc.fs, isLinkExport: false, appendedLinkFormat: appended) == .download("gdrive:"))
    }
}
