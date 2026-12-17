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
}
