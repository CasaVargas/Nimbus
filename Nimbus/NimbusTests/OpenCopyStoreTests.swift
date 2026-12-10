import Foundation
import RcloneKit
import Testing
@testable import Nimbus

struct OpenCopyStoreTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("nimbus-open-copies-\(UUID().uuidString)", isDirectory: true)

    private func isLocked(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.immutable] as? Bool) == true
    }

    /// Copies are locked, so they're unlocked (by a sweep) before the folder goes.
    private func cleanUp() {
        OpenCopyStore(root: root).sweep(olderThan: 0, now: .now + 1)
        try? FileManager.default.removeItem(at: root)
    }

    private func children() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    @Test func copyLandsInItsOwnFolderLocked() async throws {
        defer { cleanUp() }
        let client = RecordingDownloadClient()
        let url = try await OpenCopyStore(root: root).makeCopy(of: makeTestFileItem("a/b/c.txt"), remote: "r", client: client)

        #expect(client.requests.map(\.path) == ["a/b/c.txt"])
        #expect(client.requests.map(\.remote) == ["r"])
        #expect(url.lastPathComponent == "c.txt")
        #expect(url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
            == root.standardizedFileURL)
        #expect(isLocked(url))
    }

    @Test func twoCopiesOfTheSameNameDoNotCollide() async throws {
        defer { cleanUp() }
        let store = OpenCopyStore(root: root)
        let client = RecordingDownloadClient()
        let first = try await store.makeCopy(of: makeTestFileItem("x/c.txt"), remote: "r", client: client)
        let second = try await store.makeCopy(of: makeTestFileItem("y/c.txt"), remote: "r", client: client)

        #expect(first.deletingLastPathComponent() != second.deletingLastPathComponent())
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test func failedDownloadLeavesNothing() async {
        defer { cleanUp() }
        let client = RecordingDownloadClient(fails: true)
        await #expect(throws: (any Error).self) {
            try await OpenCopyStore(root: root).makeCopy(of: makeTestFileItem("a.txt"), remote: "r", client: client)
        }
        #expect(children().isEmpty)
    }

    @Test func sweepRemovesOldCopiesEvenWhenLocked() async throws {
        defer { cleanUp() }
        let store = OpenCopyStore(root: root)
        _ = try await store.makeCopy(of: makeTestFileItem("a.txt"), remote: "r", client: RecordingDownloadClient())
        store.sweep(olderThan: 60, now: .now + 120)
        #expect(children().isEmpty)
    }

    @Test func sweepKeepsRecentCopies() async throws {
        defer { cleanUp() }
        let store = OpenCopyStore(root: root)
        _ = try await store.makeCopy(of: makeTestFileItem("a.txt"), remote: "r", client: RecordingDownloadClient())
        store.sweep(olderThan: 86_400, now: .now)
        #expect(children().count == 1)
    }

    @Test func sweepRemovesOnlyTheExpiredFolders() async throws {
        defer { cleanUp() }
        let store = OpenCopyStore(root: root)
        let client = RecordingDownloadClient()
        let old = try await store.makeCopy(of: makeTestFileItem("old.txt"), remote: "r", client: client)
        let recent = try await store.makeCopy(of: makeTestFileItem("recent.txt"), remote: "r", client: client)
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-2 * 86_400)],
            ofItemAtPath: old.deletingLastPathComponent().path
        )
        store.sweep()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
    }

    @Test func removingACopyDeletesItsLockedFolder() async throws {
        defer { cleanUp() }
        let store = OpenCopyStore(root: root)
        let copy = try await store.makeCopy(of: makeTestFileItem("a.txt"), remote: "r", client: RecordingDownloadClient())
        store.remove(copy)
        #expect(children().isEmpty)
    }

    @Test func sweepOfMissingRootDoesNothing() {
        defer { cleanUp() }
        OpenCopyStore(root: root).sweep()
        #expect(children().isEmpty)
    }
}

/// Writes `"x"` where `download(into:)` is told and records what it was asked for.
private final class RecordingDownloadClient: RcloneClientProtocol, @unchecked Sendable {
    private let fails: Bool
    private let lock = NSLock()
    private var _requests: [(remote: String, path: String)] = []

    init(fails: Bool = false) {
        self.fails = fails
    }

    var requests: [(remote: String, path: String)] { lock.withLock { _requests } }

    func download(remote: String, path: String, into directory: URL) async throws -> URL {
        lock.withLock { _requests.append((remote, path)) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if fails { throw CocoaError(.fileReadUnknown) }
        let url = directory.appendingPathComponent((path as NSString).lastPathComponent)
        try Data("x".utf8).write(to: url)
        return url
    }
}
