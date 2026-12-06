import Darwin
import Foundation
import Testing
@testable import Nimbus

@Suite("DownloadedSizeStore")
struct DownloadedSizeStoreTests {
    private struct TestDirectories {
        let root: URL
        let store: URL
        let files: URL

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeDirectories() -> TestDirectories {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadedSizeStoreTests-\(UUID().uuidString)", isDirectory: true)
        return TestDirectories(
            root: root,
            store: root.appendingPathComponent("store", isDirectory: true),
            files: root.appendingPathComponent("files", isDirectory: true)
        )
    }

    private func writeFile(_ data: Data, named name: String = UUID().uuidString, in filesDir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        let url = filesDir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func writeFile(size: Int, byte: UInt8 = 0x41, in filesDir: URL) throws -> URL {
        try writeFile(Data(repeating: byte, count: size), in: filesDir)
    }

    @Test func recordAndReadMatchesOnlyTheRecordedContentVersion() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v1 = Data([1, 2, 3, 2])
        let v2 = Data([4, 5, 6, 2])
        let file1 = try writeFile(size: 6_557, byte: 0x11, in: dirs.files)
        let file2 = try writeFile(size: 8_192, byte: 0x22, in: dirs.files)

        try store.record("gdrive:Doc.docx", contentVersion: v1, contentsAt: file1, domain: "gdrive")
        #expect(store.size(of: "gdrive:Doc.docx", contentVersion: v1, domain: "gdrive") == 6_557)
        #expect(store.size(of: "gdrive:Doc.docx", contentVersion: v2, domain: "gdrive") == nil)

        // A second record replaces the first.
        try store.record("gdrive:Doc.docx", contentVersion: v2, contentsAt: file2, domain: "gdrive")
        #expect(store.size(of: "gdrive:Doc.docx", contentVersion: v1, domain: "gdrive") == nil)
        #expect(store.size(of: "gdrive:Doc.docx", contentVersion: v2, domain: "gdrive") == 8_192)
    }

    @Test func domainsAreKeptApartAndSpecialNamesWork() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2])
        let f1 = try writeFile(size: 1_234, in: dirs.files)
        let f2 = try writeFile(size: 5_678, in: dirs.files)

        try store.record("#clouds:gdrive/a.docx", contentVersion: v, contentsAt: f1, domain: "#clouds")
        try store.record("item31-http:page.html", contentVersion: v, contentsAt: f2, domain: "item31-http")

        #expect(store.size(of: "#clouds:gdrive/a.docx", contentVersion: v, domain: "#clouds") == 1_234)
        #expect(store.size(of: "item31-http:page.html", contentVersion: v, domain: "item31-http") == 5_678)
        #expect(store.size(of: "#clouds:gdrive/a.docx", contentVersion: v, domain: "item31-http") == nil)
        #expect(store.size(of: "item31-http:page.html", contentVersion: v, domain: "#clouds") == nil)
    }

    @Test func entriesSurviveAFreshStoreInstance() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let v = Data([9, 2])
        let file = try writeFile(size: 4_096, in: dirs.files)
        try DownloadedSizeStore(directory: dirs.store).record("gdrive:Spec.docx", contentVersion: v, contentsAt: file, domain: "gdrive")
        #expect(DownloadedSizeStore(directory: dirs.store).size(of: "gdrive:Spec.docx", contentVersion: v, domain: "gdrive") == 4_096)
        #expect(try DownloadedSizeStore(directory: dirs.store).matches("gdrive:Spec.docx", contentVersion: v, contentsAt: file, domain: "gdrive"))
    }

    @Test func writeFromAnotherInstanceIsVisibleImmediatelyWithoutSleeping() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let a = DownloadedSizeStore(directory: dirs.store)
        let b = DownloadedSizeStore(directory: dirs.store)
        let v1 = Data([1, 2])
        let v2 = Data([2, 2])
        let f1 = try writeFile(size: 100, in: dirs.files)
        let f2 = try writeFile(size: 200, in: dirs.files)

        try a.record("d:doc", contentVersion: v1, contentsAt: f1, domain: "d")
        #expect(a.size(of: "d:doc", contentVersion: v1, domain: "d") == 100)

        try b.record("d:doc", contentVersion: v2, contentsAt: f2, domain: "d")
        #expect(a.size(of: "d:doc", contentVersion: v2, domain: "d") == 200)
        #expect(a.size(of: "d:doc", contentVersion: v1, domain: "d") == nil)
    }

    @Test func concurrentRecordsAcrossInstancesLoseNoWrites() async throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let writers = (0..<4).map { _ in DownloadedSizeStore(directory: dirs.store) }
        let count = 40
        let v = Data([1, 2])
        let files = try (0..<count).map { i in try writeFile(size: i + 1, byte: UInt8(i), in: dirs.files) }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<count {
                let store = writers[i % writers.count]
                let file = files[i]
                group.addTask {
                    try store.record("d:file-\(i)", contentVersion: v, contentsAt: file, domain: "d")
                }
            }
            try await group.waitForAll()
        }

        let readers = writers + [DownloadedSizeStore(directory: dirs.store)]
        for reader in readers {
            for i in 0..<count {
                #expect(reader.size(of: "d:file-\(i)", contentVersion: v, domain: "d") == Int64(i + 1))
                #expect(try reader.matches("d:file-\(i)", contentVersion: v, contentsAt: files[i], domain: "d"))
            }
        }
    }

    @Test func movedCarriesItemAndDescendantsButNotSharedPrefixSiblings() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2])
        let f1 = try writeFile(size: 10, byte: 1, in: dirs.files)
        let f2 = try writeFile(size: 20, byte: 2, in: dirs.files)
        let f3 = try writeFile(size: 30, byte: 3, in: dirs.files)

        try store.record("d:a/b/one", contentVersion: v, contentsAt: f1, domain: "d")
        try store.record("d:a/b/sub/two", contentVersion: v, contentsAt: f2, domain: "d")
        try store.record("d:a/bc/three", contentVersion: v, contentsAt: f3, domain: "d")

        try store.moved(from: "d:a/b", to: "d:a/renamed", domain: "d")

        #expect(store.size(of: "d:a/b/one", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:a/b/sub/two", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:a/renamed/one", contentVersion: v, domain: "d") == 10)
        #expect(store.size(of: "d:a/renamed/sub/two", contentVersion: v, domain: "d") == 20)
        #expect(store.size(of: "d:a/bc/three", contentVersion: v, domain: "d") == 30)
    }

    @Test func movedFileOverStaleDestinationAndNoOpSelfMove() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let vA = Data([1, 2])
        let vStale = Data([9, 2])
        let fA = try writeFile(size: 111, byte: 0x0A, in: dirs.files)
        let fStale = try writeFile(size: 999, byte: 0x0B, in: dirs.files)

        try store.record("d:a", contentVersion: vA, contentsAt: fA, domain: "d")
        try store.record("d:b", contentVersion: vStale, contentsAt: fStale, domain: "d")

        // Moving to itself is a no-op.
        try store.moved(from: "d:a", to: "d:a", domain: "d")
        #expect(store.size(of: "d:a", contentVersion: vA, domain: "d") == 111)

        // Moving a file itself replaces any stale entry at the destination.
        try store.moved(from: "d:a", to: "d:b", domain: "d")
        #expect(store.size(of: "d:a", contentVersion: vA, domain: "d") == nil)
        #expect(store.size(of: "d:b", contentVersion: vStale, domain: "d") == nil)
        #expect(store.size(of: "d:b", contentVersion: vA, domain: "d") == 111)
    }

    @Test func movingSomethingUnrecordedKeepsTheDestination() throws {
        // A retried move whose first attempt already carried the entry finds
        // nothing at the old path; the entry at the new path is the file's own.
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([0, 2])
        let f0 = try writeFile(size: 0, in: dirs.files)
        let f12 = try writeFile(size: 12, in: dirs.files)
        let f34 = try writeFile(size: 34, in: dirs.files)

        try store.record("d:dst", contentVersion: v, contentsAt: f0, domain: "d")
        try store.record("d:dst/child", contentVersion: v, contentsAt: f12, domain: "d")
        try store.record("d:dst2/sibling", contentVersion: v, contentsAt: f34, domain: "d")

        try store.moved(from: "d:unrecorded", to: "d:dst", domain: "d")

        #expect(store.size(of: "d:dst", contentVersion: v, domain: "d") == 0)
        #expect(store.size(of: "d:dst/child", contentVersion: v, domain: "d") == 12)
        #expect(store.size(of: "d:dst2/sibling", contentVersion: v, domain: "d") == 34)
    }

    @Test func movedFolderDropsStaleDestinationDescendants() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([0, 2])
        let f10 = try writeFile(size: 10, in: dirs.files)
        let f99 = try writeFile(size: 99, in: dirs.files)
        let f88 = try writeFile(size: 88, in: dirs.files)
        let f77 = try writeFile(size: 77, in: dirs.files)

        try store.record("d:src/keep", contentVersion: v, contentsAt: f10, domain: "d")
        try store.record("d:dst", contentVersion: v, contentsAt: f99, domain: "d")
        try store.record("d:dst/stale", contentVersion: v, contentsAt: f88, domain: "d")
        try store.record("d:dst2/sibling", contentVersion: v, contentsAt: f77, domain: "d")

        try store.moved(from: "d:src", to: "d:dst", domain: "d")

        #expect(store.size(of: "d:src/keep", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:dst/keep", contentVersion: v, domain: "d") == 10)
        #expect(store.size(of: "d:dst", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:dst/stale", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:dst2/sibling", contentVersion: v, domain: "d") == 77)
    }

    @Test func removedDropsItemAndDescendantsOnly() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2])
        let f1 = try writeFile(size: 1, in: dirs.files)
        let f2 = try writeFile(size: 2, in: dirs.files)
        let f3 = try writeFile(size: 3, in: dirs.files)

        try store.record("d:A", contentVersion: v, contentsAt: f1, domain: "d")
        try store.record("d:A/b", contentVersion: v, contentsAt: f2, domain: "d")
        try store.record("d:AB", contentVersion: v, contentsAt: f3, domain: "d")

        try store.removed("d:A", domain: "d")

        #expect(store.size(of: "d:A", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:A/b", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:AB", contentVersion: v, domain: "d") == 3)
    }

    @Test func batchRemovedDropsItemsAndDescendantsAndCreatesNoFileWhenNothingMatches() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2])

        try store.removed([], domain: "empty")
        try store.removed(["empty:a", "empty:b"], domain: "empty")
        let filesBefore = (try? FileManager.default.contentsOfDirectory(atPath: dirs.store.path)) ?? []
        #expect(filesBefore.isEmpty)

        try store.record("d:A", contentVersion: v, contentsAt: try writeFile(size: 1, in: dirs.files), domain: "d")
        try store.record("d:A/child", contentVersion: v, contentsAt: try writeFile(size: 2, in: dirs.files), domain: "d")
        try store.record("d:B/sub/file", contentVersion: v, contentsAt: try writeFile(size: 3, in: dirs.files), domain: "d")
        try store.record("d:AB", contentVersion: v, contentsAt: try writeFile(size: 4, in: dirs.files), domain: "d")
        try store.record("d:C", contentVersion: v, contentsAt: try writeFile(size: 5, in: dirs.files), domain: "d")

        try store.removed(["d:A", "d:B"], domain: "d")

        #expect(store.size(of: "d:A", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:A/child", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:B/sub/file", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "d:AB", contentVersion: v, domain: "d") == 4)
        #expect(store.size(of: "d:C", contentVersion: v, domain: "d") == 5)
    }

    @Test func removeAllForgetsTheDomain() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2])
        let fX = try writeFile(size: 42, in: dirs.files)
        let fY = try writeFile(size: 99, in: dirs.files)

        try store.record("d:x", contentVersion: v, contentsAt: fX, domain: "d")
        try store.record("other:y", contentVersion: v, contentsAt: fY, domain: "other")

        store.removeAll(domain: "d")

        #expect(store.size(of: "d:x", contentVersion: v, domain: "d") == nil)
        #expect(DownloadedSizeStore(directory: dirs.store).size(of: "d:x", contentVersion: v, domain: "d") == nil)
        #expect(store.size(of: "other:y", contentVersion: v, domain: "other") == 99)
    }

    @Test func noOpMoveAndRemoveOnEmptyDomainCreateNoFile() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        try store.moved(from: "d:a", to: "d:b", domain: "d")
        try store.removed("d:a", domain: "d")

        let files = (try? FileManager.default.contentsOfDirectory(atPath: dirs.store.path)) ?? []
        #expect(files.isEmpty)
    }

    // MARK: - Content matching (echo detection)

    @Test func matchesRecordedBytesIncludingMultiChunkAndEmptyFiles() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2, 3, 2])

        // Multi-chunk file (> 1 MiB) to exercise streaming hash.
        var payload = Data(count: 1_200_000)
        for i in payload.indices {
            payload[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7)
        }
        let recordedFile = try writeFile(payload, named: "original.bin", in: dirs.files)
        let identicalCopy = try writeFile(payload, named: "echo.bin", in: dirs.files)

        try store.record("gdrive:Big.docx", contentVersion: v, contentsAt: recordedFile, domain: "gdrive")
        #expect(try store.matches("gdrive:Big.docx", contentVersion: v, contentsAt: identicalCopy, domain: "gdrive"))

        // Changing a single byte near the end breaks the match even with identical size.
        var editedEnd = payload
        editedEnd[editedEnd.count - 1] ^= 0xFF
        let editedEndFile = try writeFile(editedEnd, named: "edited-end.bin", in: dirs.files)
        #expect(try !store.matches("gdrive:Big.docx", contentVersion: v, contentsAt: editedEndFile, domain: "gdrive"))

        // Empty (0-byte) files also match cleanly.
        let emptyA = try writeFile(Data(), named: "emptyA", in: dirs.files)
        let emptyB = try writeFile(Data(), named: "emptyB", in: dirs.files)
        let oneByte = try writeFile(Data([0]), named: "oneByte", in: dirs.files)
        try store.record("gdrive:Empty.docx", contentVersion: v, contentsAt: emptyA, domain: "gdrive")
        #expect(try store.matches("gdrive:Empty.docx", contentVersion: v, contentsAt: emptyB, domain: "gdrive"))
        #expect(try !store.matches("gdrive:Empty.docx", contentVersion: v, contentsAt: oneByte, domain: "gdrive"))
    }

    @Test func matchesReturnsFalseOnDifferentBytesSameSizeDifferentSizeVersionOrUnknownID() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v1 = Data([1, 2])
        let v2 = Data([3, 2])

        let original = try writeFile(Data("hello world!".utf8), named: "orig", in: dirs.files)
        let sameSizeDifferentBytes = try writeFile(Data("hello world?".utf8), named: "same-size", in: dirs.files)
        let differentSize = try writeFile(Data("hello".utf8), named: "diff-size", in: dirs.files)
        let missingURL = dirs.files.appendingPathComponent("does-not-exist")

        try store.record("gdrive:Doc.docx", contentVersion: v1, contentsAt: original, domain: "gdrive")

        // Same size, different bytes -> no match.
        #expect(try !store.matches("gdrive:Doc.docx", contentVersion: v1, contentsAt: sameSizeDifferentBytes, domain: "gdrive"))
        // Different size -> no match.
        #expect(try !store.matches("gdrive:Doc.docx", contentVersion: v1, contentsAt: differentSize, domain: "gdrive"))
        // Different content version -> no match (checked before touching the URL).
        #expect(try !store.matches("gdrive:Doc.docx", contentVersion: v2, contentsAt: original, domain: "gdrive"))
        #expect(try !store.matches("gdrive:Doc.docx", contentVersion: v2, contentsAt: missingURL, domain: "gdrive"))
        // Unknown identifier or wrong domain -> no match (checked before touching the URL).
        #expect(try !store.matches("gdrive:Unknown.docx", contentVersion: v1, contentsAt: original, domain: "gdrive"))
        #expect(try !store.matches("gdrive:Unknown.docx", contentVersion: v1, contentsAt: missingURL, domain: "gdrive"))
        #expect(try !store.matches("gdrive:Doc.docx", contentVersion: v1, contentsAt: original, domain: "other"))
    }

    @Test func matchesThrowsWhenEntryMatchesButFileIsMissingOrUnreadable() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2])
        let original = try writeFile(Data("hello".utf8), named: "orig", in: dirs.files)
        let missingURL = dirs.files.appendingPathComponent("does-not-exist")

        try store.record("gdrive:Doc.docx", contentVersion: v, contentsAt: original, domain: "gdrive")

        let unreadable = try writeFile(Data("hello".utf8), named: "unreadable", in: dirs.files)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }

        #expect(throws: (any Error).self) {
            try store.matches("gdrive:Doc.docx", contentVersion: v, contentsAt: missingURL, domain: "gdrive")
        }
        // Same on-disk size, unreadable when opened for hashing -> throws from measure.
        #expect(throws: (any Error).self) {
            try store.matches("gdrive:Doc.docx", contentVersion: v, contentsAt: unreadable, domain: "gdrive")
        }
    }

    @Test func recordThrowsWhenFileIsMissingAndLeavesExistingEntryIntact() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v1 = Data([1, 2])
        let v2 = Data([2, 2])
        let original = try writeFile(Data("original bytes".utf8), named: "orig", in: dirs.files)
        let missingURL = dirs.files.appendingPathComponent("does-not-exist")

        try store.record("gdrive:Doc.docx", contentVersion: v1, contentsAt: original, domain: "gdrive")

        #expect(throws: (any Error).self) {
            try store.record("gdrive:Doc.docx", contentVersion: v2, contentsAt: missingURL, domain: "gdrive")
        }
        #expect(store.size(of: "gdrive:Doc.docx", contentVersion: v1, domain: "gdrive") == Int64("original bytes".utf8.count))
        #expect(try store.matches("gdrive:Doc.docx", contentVersion: v1, contentsAt: original, domain: "gdrive"))
    }

    @Test func reRecordingSameContentVersionReplacesRecordedBytes() throws {
        // Remotes without a modTime (e.g. http with no_head) keep the same
        // contentVersion across edits; recording new bytes must replace the digest.
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([0, 2])
        let bytesA = try writeFile(Data("version alpha".utf8), named: "a", in: dirs.files)
        let bytesB = try writeFile(Data("version bravo".utf8), named: "b", in: dirs.files)
        let bytesC = try writeFile(Data("longer version charlie".utf8), named: "c", in: dirs.files)

        try store.record("http:data.bin", contentVersion: v, contentsAt: bytesA, domain: "http")
        #expect(try store.matches("http:data.bin", contentVersion: v, contentsAt: bytesA, domain: "http"))

        // Same size, different bytes at the same contentVersion.
        try store.record("http:data.bin", contentVersion: v, contentsAt: bytesB, domain: "http")
        #expect(try !store.matches("http:data.bin", contentVersion: v, contentsAt: bytesA, domain: "http"))
        #expect(try store.matches("http:data.bin", contentVersion: v, contentsAt: bytesB, domain: "http"))

        // Different size at the same contentVersion.
        try store.record("http:data.bin", contentVersion: v, contentsAt: bytesC, domain: "http")
        #expect(store.size(of: "http:data.bin", contentVersion: v, domain: "http") == Int64("longer version charlie".utf8.count))
        #expect(try !store.matches("http:data.bin", contentVersion: v, contentsAt: bytesB, domain: "http"))
        #expect(try store.matches("http:data.bin", contentVersion: v, contentsAt: bytesC, domain: "http"))
    }

    @Test func matchesSeesSameVersionUpdateFromAnotherInstanceImmediately() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let a = DownloadedSizeStore(directory: dirs.store)
        let b = DownloadedSizeStore(directory: dirs.store)
        let v = Data([0, 2])
        let bytesA = try writeFile(Data("payload alpha".utf8), named: "a", in: dirs.files)
        let bytesB = try writeFile(Data("payload bravo".utf8), named: "b", in: dirs.files)

        try a.record("http:data.bin", contentVersion: v, contentsAt: bytesA, domain: "http")
        #expect(try a.matches("http:data.bin", contentVersion: v, contentsAt: bytesA, domain: "http"))

        try b.record("http:data.bin", contentVersion: v, contentsAt: bytesB, domain: "http")
        #expect(try !a.matches("http:data.bin", contentVersion: v, contentsAt: bytesA, domain: "http"))
        #expect(try a.matches("http:data.bin", contentVersion: v, contentsAt: bytesB, domain: "http"))
    }

    @Test func recordAndMatchesRespectTaskCancellation() async throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([1, 2])
        let bytesA = try writeFile(Data("keep me".utf8), named: "a", in: dirs.files)
        let bytesB = try writeFile(Data("updated".utf8), named: "b", in: dirs.files)
        try store.record("d:doc", contentVersion: v, contentsAt: bytesA, domain: "d")

        let cancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) {
                try store.record("d:doc", contentVersion: v, contentsAt: bytesB, domain: "d")
            }
            #expect(throws: CancellationError.self) {
                try store.matches("d:doc", contentVersion: v, contentsAt: bytesA, domain: "d")
            }
        }
        await cancelledTask.value

        // Cancelled record left the previous entry intact.
        #expect(try store.matches("d:doc", contentVersion: v, contentsAt: bytesA, domain: "d"))
    }

    @Test func digestSurvivesMovedAndStopsMatchingAfterRemovedAndRemoveAll() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        let store = DownloadedSizeStore(directory: dirs.store)
        let v = Data([5, 2])
        let bytesA = try writeFile(Data("document alpha".utf8), named: "a", in: dirs.files)
        let bytesB = try writeFile(Data("document beta!".utf8), named: "b", in: dirs.files)
        let bytesC = try writeFile(Data("document gamma".utf8), named: "c", in: dirs.files)

        try store.record("d:dir/a.docx", contentVersion: v, contentsAt: bytesA, domain: "d")
        try store.record("d:dir/b.docx", contentVersion: v, contentsAt: bytesB, domain: "d")
        try store.record("d:other.docx", contentVersion: v, contentsAt: bytesC, domain: "d")

        // After moved, matches under the new identifier and not the old (and still checks bytes).
        try store.moved(from: "d:dir", to: "d:moved", domain: "d")
        #expect(try !store.matches("d:dir/a.docx", contentVersion: v, contentsAt: bytesA, domain: "d"))
        #expect(try store.matches("d:moved/a.docx", contentVersion: v, contentsAt: bytesA, domain: "d"))
        #expect(try !store.matches("d:moved/a.docx", contentVersion: v, contentsAt: bytesB, domain: "d"))

        // After removed, no longer matches.
        try store.removed("d:moved/a.docx", domain: "d")
        #expect(try !store.matches("d:moved/a.docx", contentVersion: v, contentsAt: bytesA, domain: "d"))
        #expect(try store.matches("d:moved/b.docx", contentVersion: v, contentsAt: bytesB, domain: "d"))

        // After removeAll, nothing in the domain matches.
        store.removeAll(domain: "d")
        #expect(try !store.matches("d:moved/b.docx", contentVersion: v, contentsAt: bytesB, domain: "d"))
        #expect(try !store.matches("d:other.docx", contentVersion: v, contentsAt: bytesC, domain: "d"))
    }

    @Test func undecodableStoreFileReadsAsEmptyIsCachedUnderStampAndCanBeOverwritten() throws {
        let dirs = makeDirectories()
        defer { dirs.cleanup() }

        try FileManager.default.createDirectory(at: dirs.store, withIntermediateDirectories: true)
        let storeURL = dirs.store.appendingPathComponent("d.json")

        let v = Data([1, 2])
        let file = try writeFile(size: 100, in: dirs.files)

        // Build a valid store file via a scratch store so we know its exact byte
        // length, then write undecodable JSON (an entry without a digest) of the same length.
        let scratchDir = dirs.root.appendingPathComponent("scratch-store", isDirectory: true)
        try DownloadedSizeStore(directory: scratchDir).record("d:doc", contentVersion: v, contentsAt: file, domain: "d")
        let validBytes = try Data(contentsOf: scratchDir.appendingPathComponent("d.json"))

        let undecodableBase = #"{"d:doc":{"contentVersion":"AQI=","size":100}}"#
        let padding = max(0, validBytes.count - undecodableBase.utf8.count)
        let undecodableBytes = Data((undecodableBase + String(repeating: " ", count: padding)).utf8)
        #expect(undecodableBytes.count == validBytes.count)
        try undecodableBytes.write(to: storeURL)

        var st = stat()
        #expect(stat(storeURL.path, &st) == 0)

        let store = DownloadedSizeStore(directory: dirs.store)
        #expect(store.size(of: "d:doc", contentVersion: v, domain: "d") == nil)

        // Overwrite the same inode in place with valid bytes and restore mtime
        // so the FileStamp is unchanged: a cached empty decode stays empty
        // instead of re-reading and decoding from disk.
        let handle = try FileHandle(forWritingTo: storeURL)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: validBytes)
        try handle.close()
        var times = [st.st_atimespec, st.st_mtimespec]
        #expect(utimensat(AT_FDCWD, storeURL.path, &times, 0) == 0)

        #expect(store.size(of: "d:doc", contentVersion: v, domain: "d") == nil)
        #expect(try !store.matches("d:doc", contentVersion: v, contentsAt: file, domain: "d"))

        // Reset back to the undecodable file on disk (new inode) and verify mutating
        // operations and overwriting work cleanly.
        try undecodableBytes.write(to: storeURL, options: .atomic)
        #expect(store.size(of: "d:doc", contentVersion: v, domain: "d") == nil)
        try store.moved(from: "d:doc", to: "d:doc2", domain: "d")
        try store.removed("d:doc", domain: "d")

        try store.record("d:doc", contentVersion: v, contentsAt: file, domain: "d")
        #expect(store.size(of: "d:doc", contentVersion: v, domain: "d") == 100)
        #expect(try store.matches("d:doc", contentVersion: v, contentsAt: file, domain: "d"))
    }
}
