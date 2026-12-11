import FileProvider
import Foundation
import RcloneKit
import Testing
import os
@testable import Nimbus

private final class StubDomainRclone: DomainRclone, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (items: [String: FileItem](), lists: [String: [FileItem]]()))

    func stubItem(_ remote: String, _ item: FileItem?) { state.withLock { $0.items[remote] = item } }
    func stubList(_ remote: String, _ items: [FileItem]) { state.withLock { $0.lists[remote] = items } }

    func listFiles(fs: String, remote: String, recurse: Bool, filesOnly: Bool, hashTypes: [String], timeout: TimeInterval?) async throws -> [FileItem] { state.withLock { $0.lists[remote] ?? [] } }
    func item(fs: String, remote: String, hashTypes: [String]) async throws -> FileItem? { state.withLock { $0.items[remote] } }
    func search(fs: String, query: String, hashTypes: [String]) async throws -> [FileItem] { [] }
    func combineUpstreams(fs: String) async throws -> [CombineUpstream]? { nil }
    func publicLinkLocation(fs: String, remote: String) async throws -> (fs: String, remote: String) { (fs, remote) }
}

private final class DeleteCalls: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (files: [String](), purges: [String]()))
    var files: [String] { state.withLock { $0.files } }
    var purges: [String] { state.withLock { $0.purges } }
    func file(_ r: String) { state.withLock { $0.files.append(r) } }
    func purge(_ r: String) { state.withLock { $0.purges.append(r) } }
}

@Suite("DeleteGate")
struct DeleteGateTests {
    private static let remote = "cloud"
    private static let t = Date(timeIntervalSince1970: 1_700_000_000)

    private static func file(_ path: String, size: Int64 = 10, isDir: Bool = false, modTime: Date? = t) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: size,
                 mimeType: isDir ? "inode/directory" : "text/plain", modTime: modTime, isDir: isDir,
                 fileID: nil, qualifiedRemotePath: path)
    }

    private static func version(_ item: FileItem) -> Data {
        ItemVersionBytes.content(seconds: item.modTime?.timeIntervalSince1970, size: item.size, isDir: item.isDir)
    }

    private static func record(_ item: FileItem) -> SyncedItemRecord {
        SyncedItemRecord(identifier: "\(remote):\(item.path)", name: item.name, isDir: item.isDir,
                         size: item.size, modTime: item.modTime?.timeIntervalSince1970)
    }

    private struct Outcome {
        /// The server's item the rejection carries; nil when not rejected.
        var rejectedWith: FileItem?
        var rejected: Bool { rejectedWith != nil }
        let calls = DeleteCalls()
    }

    private static func run(
        _ stub: StubDomainRclone, path: String, base: Data, snapshot: [SyncedItemRecord]? = nil
    ) async throws -> Outcome {
        // An ordinary backend: no service document, no folder scan.
        let entries = [remote: CloudCapabilities.Entry(shareLinks: false, backendType: "s3", schemaVersion: 1)]
        let fs = DomainFS(client: stub, remoteName: remote, entries: entries)
        var outcome = Outcome()
        let calls = outcome.calls
        do {
            try await DeleteGate.run(
                domainFS: fs, path: path, baseContentVersion: base,
                snapshot: { snapshot },
                serviceDocuments: ServiceDocumentDeletion(scanOnce: FolderScanOnce()),
                deleteFile: { calls.file($0.remote) },
                purge: { calls.purge($0.remote) }
            )
        } catch let rejection as DeleteRejected {
            outcome.rejectedWith = rejection.item
        }
        return outcome
    }

    @Test func fileWithMatchingVersionIsDeleted() async throws {
        let stub = StubDomainRclone()
        let f = Self.file("a.txt")
        stub.stubItem("a.txt", f)
        let out = try await Self.run(stub, path: "a.txt", base: Self.version(f))
        #expect(!out.rejected)
        #expect(out.calls.files == ["a.txt"])
        #expect(out.calls.purges.isEmpty)
    }

    @Test func fileChangedOnServerIsRejectedAndNeverDeleted() async throws {
        let stub = StubDomainRclone()
        let base = Self.file("a.txt")
        // A size change alone is not a version change (known sizes add no
        // suffix); a size that became unknown is.
        stub.stubItem("a.txt", Self.file("a.txt", size: -1))
        let out = try await Self.run(stub, path: "a.txt", base: Self.version(base))
        #expect(out.rejected)
        #expect(out.calls.files.isEmpty && out.calls.purges.isEmpty)

        stub.stubItem("a.txt", Self.file("a.txt", modTime: Self.t.addingTimeInterval(60)))
        let out2 = try await Self.run(stub, path: "a.txt", base: Self.version(base))
        #expect(out2.rejected)
        #expect(out2.calls.files.isEmpty)
    }

    @Test func rejectionCarriesTheServersCurrentItem() async throws {
        // The system restores the item from this version (#307).
        let stub = StubDomainRclone()
        let base = Self.file("d/a.txt")
        let changed = Self.file("d/a.txt", size: 42, modTime: Self.t.addingTimeInterval(60))
        stub.stubItem("d/a.txt", changed)
        let out = try await Self.run(stub, path: "d/a.txt", base: Self.version(base))
        let item = try #require(out.rejectedWith)
        #expect(item.path == "d/a.txt")
        #expect(item.size == 42)
        #expect(item.modTime == changed.modTime)
        #expect(out.calls.files.isEmpty)
    }

    @Test func beforeFirstSyncBaseSkipsTheCheck() async throws {
        let stub = StubDomainRclone()
        stub.stubItem("a.txt", Self.file("a.txt", size: 99))
        let out = try await Self.run(stub, path: "a.txt", base: NSFileProviderItemVersion.beforeFirstSyncComponent)
        #expect(!out.rejected)
        #expect(out.calls.files == ["a.txt"])
    }

    @Test func missingItemSucceedsWithoutDeleting() async throws {
        let stub = StubDomainRclone()
        let out = try await Self.run(stub, path: "gone.txt", base: Data([1]))
        #expect(!out.rejected)
        #expect(out.calls.files.isEmpty && out.calls.purges.isEmpty)
    }

    @Test func folderMatchingSnapshotIsPurged() async throws {
        let stub = StubDomainRclone()
        let dir = Self.file("d", size: -1, isDir: true)
        let child = Self.file("d/x.txt")
        stub.stubItem("d", dir)
        stub.stubList("d", [child])
        let out = try await Self.run(stub, path: "d", base: Self.version(dir), snapshot: [Self.record(child)])
        #expect(!out.rejected)
        #expect(out.calls.purges == ["d"])
    }

    @Test func folderWithNewEntryIsRejectedAndNeverPurged() async throws {
        let stub = StubDomainRclone()
        let dir = Self.file("d", size: -1, isDir: true)
        let child = Self.file("d/x.txt")
        stub.stubItem("d", dir)
        stub.stubList("d", [child, Self.file("d/new.txt")])
        let out = try await Self.run(stub, path: "d", base: Self.version(dir), snapshot: [Self.record(child)])
        #expect(out.rejected)
        #expect(out.calls.purges.isEmpty && out.calls.files.isEmpty)
    }

    @Test func folderWithChangedEntryIsRejected() async throws {
        let stub = StubDomainRclone()
        let dir = Self.file("d", size: -1, isDir: true)
        let child = Self.file("d/x.txt")
        stub.stubItem("d", dir)
        stub.stubList("d", [Self.file("d/x.txt", size: 11)])
        let out = try await Self.run(stub, path: "d", base: Self.version(dir), snapshot: [Self.record(child)])
        #expect(out.rejected)
        #expect(out.calls.purges.isEmpty)
    }

    @Test func folderWithFewerEntriesThanSnapshotIsPurged() async throws {
        let stub = StubDomainRclone()
        let dir = Self.file("d", size: -1, isDir: true)
        stub.stubItem("d", dir)
        stub.stubList("d", [])
        let out = try await Self.run(stub, path: "d", base: Self.version(dir),
                                     snapshot: [Self.record(Self.file("d/x.txt"))])
        #expect(!out.rejected)
        #expect(out.calls.purges == ["d"])
    }

    @Test func folderWithoutSnapshotFallsBackToModtimeVersion() async throws {
        let stub = StubDomainRclone()
        let base = Self.file("d", size: -1, isDir: true)
        stub.stubItem("d", base)
        let ok = try await Self.run(stub, path: "d", base: Self.version(base))
        #expect(!ok.rejected)
        #expect(ok.calls.purges == ["d"])

        stub.stubItem("d", Self.file("d", size: -1, isDir: true, modTime: Self.t.addingTimeInterval(5)))
        let stale = try await Self.run(stub, path: "d", base: Self.version(base))
        #expect(stale.rejected)
        #expect(stale.calls.purges.isEmpty)
    }

    @Test func folderWithBeforeFirstSyncBaseIsPurgedDespiteNewEntries() async throws {
        let stub = StubDomainRclone()
        stub.stubItem("d", Self.file("d", size: -1, isDir: true))
        stub.stubList("d", [Self.file("d/new.txt")])
        let out = try await Self.run(stub, path: "d", base: NSFileProviderItemVersion.beforeFirstSyncComponent, snapshot: [])
        #expect(!out.rejected)
        #expect(out.calls.purges == ["d"])
    }
}
