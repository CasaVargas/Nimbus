import Foundation
import Testing
@testable import Nimbus

@Suite("Google document modes")
final class GoogleDocumentModesTests {
    private let directory: URL
    private let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("gdoc-modes-\(UUID().uuidString)", isDirectory: true)
        url = directory.appendingPathComponent("google-documents.json")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ json: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url, options: .atomic)
    }

    @Test func missingFileMeansCopies() {
        let store = GoogleDocumentModeStore(url: url)
        let modes = store.modes()
        #expect(modes == .unrecorded)
        #expect(modes.mode(for: "gdrive") == .copies)
    }

    @Test func missingEntryMeansLinks() throws {
        try write(#"{"Work":"copies"}"#)
        let modes = GoogleDocumentModeStore(url: url).modes()
        #expect(modes.mode(for: "Work") == .copies)
        #expect(modes.mode(for: "gdrive") == .links)
    }

    @Test func linksEntry() throws {
        try write(#"{"gdrive":"links"}"#)
        let modes = GoogleDocumentModeStore(url: url).modes()
        #expect(modes.mode(for: "gdrive") == .links)
    }

    @Test func emptyObjectMeansAllLinks() throws {
        try write("{}")
        let modes = GoogleDocumentModeStore(url: url).modes()
        #expect(modes.mode(for: "anything") == .links)
    }

    @Test func unreadableFileMeansCopies() throws {
        try write(#"{"gdrive":"#)
        let modes = GoogleDocumentModeStore(url: url).modes()
        #expect(modes == .unrecorded)
        #expect(modes.mode(for: "gdrive") == .copies)
    }

    @Test func unknownValueMeansCopies() throws {
        try write(#"{"gdrive":"shortcuts","Work":"links"}"#)
        let modes = GoogleDocumentModeStore(url: url).modes()
        #expect(modes.mode(for: "gdrive") == .copies)
        #expect(modes.mode(for: "Work") == .links)
    }

    @Test func rereadsAfterRewrite() throws {
        let store = GoogleDocumentModeStore(url: url)
        try write(#"{"gdrive":"copies"}"#)
        #expect(store.modes().mode(for: "gdrive") == .copies)

        // Same-second rewrite without changing attributes (subsecond mtime).
        try write(#"{"gdrive":"links"}"#)
        #expect(store.modes().mode(for: "gdrive") == .links)

        // Rewrite with an explicit later modification date.
        try write(#"{"gdrive":"copies"}"#)
        let later = Date().addingTimeInterval(1)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: url.path)
        #expect(store.modes().mode(for: "gdrive") == .copies)

        try write(#"{"gdrive":"links"}"#)
        try FileManager.default.setAttributes([.modificationDate: later.addingTimeInterval(1)], ofItemAtPath: url.path)
        #expect(store.modes().mode(for: "gdrive") == .links)
    }

    @Test func transitionsAcrossCreationAndDeletion() throws {
        let store = GoogleDocumentModeStore(url: url)
        #expect(store.modes() == .unrecorded)

        try write(#"{"gdrive":"links"}"#)
        #expect(store.modes().mode(for: "gdrive") == .links)

        try FileManager.default.removeItem(at: url)
        #expect(store.modes() == .unrecorded)
    }

    private func rawFile() throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }

    @Test func stateTellsMissingUnreadableAndLoadedApart() throws {
        let store = GoogleDocumentModeStore(url: url)
        #expect(store.state() == .missing)
        try write("{")
        #expect(store.state() == .unreadable)
        try write(#"{"gdrive":"links"}"#)
        #expect(store.state() == .loaded(GoogleDocumentModes(recorded: ["gdrive": .links])))
    }

    @Test func writesAreSeenAtOnceByEveryReader() throws {
        try write("{}")
        let app = GoogleDocumentModeStore(url: url)
        let finder = GoogleDocumentModeStore(url: url)
        for mode in [GoogleDocumentMode.copies, .links, .copies] {
            try app.set(mode, for: "gdrive")
            #expect(app.modes().recorded == ["gdrive": mode])
            #expect(finder.modes().recorded == ["gdrive": mode])
        }
        app.remove("gdrive")
        #expect(app.modes().recorded == [:])
        #expect(finder.modes().recorded == [:])
    }

    @Test func writesKeepOtherEntriesAndUnknownValues() throws {
        try write(#"{"gdrive":"copies","Work":"shortcuts","Home":"copies"}"#)
        let store = GoogleDocumentModeStore(url: url)
        try store.set(.links, for: "gdrive")
        store.remove("Home")
        #expect(try rawFile() == ["gdrive": "links", "Work": "shortcuts"])
    }

    @Test func recordingKeepsExistingCloudsOnCopiesAndGivesOthersLinks() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = GoogleDocumentModeStore(url: url)
        store.recordExisting(["gdrive", "Work"])
        #expect(try rawFile() == ["gdrive": "copies", "Work": "copies"])
        #expect(store.modes().mode(for: "new") == .links)
    }

    @Test func recordingOnAFreshInstallGivesEveryCloudLinks() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = GoogleDocumentModeStore(url: url)
        store.recordExisting([])
        #expect(store.state() == .loaded(GoogleDocumentModes(recorded: [:])))
    }

    @Test func aFailedRecordKeepsCopiesAndIsTriedAgain() throws {
        // The folder is missing, so the first write fails.
        let store = GoogleDocumentModeStore(url: url)
        store.recordExisting(["gdrive"])
        #expect(store.state() == .missing)
        #expect(store.modes().mode(for: "gdrive") == .copies)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store.recordExisting(["gdrive"])
        #expect(try rawFile() == ["gdrive": "copies"])
    }

    @Test(arguments: [#"{"gdrive":"links"}"#, "{}", #"{"gdrive":"#])
    func recordingLeavesAnExistingFileAlone(contents: String) throws {
        try write(contents)
        GoogleDocumentModeStore(url: url).recordExisting(["gdrive", "new"])
        #expect(try String(contentsOf: url, encoding: .utf8) == contents)
    }

    @Test func switchingNeverCreatesTheFile() throws {
        // The folder exists, so only the store's own rule prevents the write.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = GoogleDocumentModeStore(url: url)
        #expect(throws: (any Error).self) { try store.set(.links, for: "gdrive") }
        store.remove("gdrive")
        #expect(store.state() == .missing)
    }

    @Test func writesLeaveADamagedFileAlone() throws {
        let damaged = #"{"gdrive":"#
        try write(damaged)
        let store = GoogleDocumentModeStore(url: url)
        #expect(throws: (any Error).self) { try store.set(.links, for: "gdrive") }
        store.remove("gdrive")
        #expect(try String(contentsOf: url, encoding: .utf8) == damaged)
    }
}
