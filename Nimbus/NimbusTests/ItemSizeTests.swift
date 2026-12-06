import Foundation
import Testing
@testable import Nimbus

@Suite("ItemSize")
struct ItemSizeTests {
    @Test func anUnknownSizeIsNotPassedOn() {
        // rclone lists Google Docs, Sheets and Slides with size -1; the
        // system showed that as Int64.max, which crashed Time Machine.
        #expect(ItemSize.documentSize(listed: -1) == nil)
        #expect(ItemSize.documentSize(listed: .min) == nil)
        #expect(ItemSize.documentSize(listed: -1, downloaded: nil) == nil)
    }

    @Test func knownSizesArePassedOn() {
        #expect(ItemSize.documentSize(listed: 0) == 0)
        #expect(ItemSize.documentSize(listed: 39_520) == 39_520)
        #expect(ItemSize.documentSize(listed: .max) == .max)
        #expect(ItemSize.documentSize(listed: 10, downloaded: nil) == 10)
    }

    @Test func downloadedSizeWinsOverListedSize() {
        #expect(ItemSize.documentSize(listed: -1, downloaded: 6_557) == 6_557)
        #expect(ItemSize.documentSize(listed: 10, downloaded: 20) == 20)
        #expect(ItemSize.documentSize(listed: -1, downloaded: 0) == 0)
        #expect(ItemSize.documentSize(listed: 10, downloaded: 0) == 0)
    }

    @Test func onDiskReadsFileSizeAndThrowsWhenMissing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ItemSizeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let empty = directory.appendingPathComponent("empty")
        try Data().write(to: empty)
        #expect(try ItemSize.onDisk(empty) == 0)

        let bytes = directory.appendingPathComponent("doc")
        try Data(repeating: 0x41, count: 6_557).write(to: bytes)
        #expect(try ItemSize.onDisk(bytes) == 6_557)

        let missing = directory.appendingPathComponent("missing")
        #expect(throws: (any Error).self) {
            _ = try ItemSize.onDisk(missing)
        }
    }

    @Test func onlyAnUnknownSizeHasNoKnownSize() {
        #expect(ItemSize.knownSize(listed: -1) == nil)
        #expect(ItemSize.knownSize(listed: .min) == nil)
        #expect(ItemSize.knownSize(listed: 0) == 0)
        #expect(ItemSize.knownSize(listed: 39_520) == 39_520)
        #expect(ItemSize.knownSize(listed: .max) == .max)
    }

    @Test func anUnknownSizeMarksTheContentVersion() {
        // Placeholders the system already has keep their Int64.max size
        // unless the content version changes.
        #expect(ItemSize.contentVersionSuffix(listed: -1) == [1])
        #expect(ItemSize.contentVersionSuffix(listed: .min) == [1])
    }

    @Test func knownSizesLeaveTheContentVersionAlone() {
        // Every other item keeps the version it had, so nothing re-downloads.
        #expect(ItemSize.contentVersionSuffix(listed: 0) == [])
        #expect(ItemSize.contentVersionSuffix(listed: 39_520) == [])
        #expect(ItemSize.contentVersionSuffix(listed: .max) == [])
    }
}
