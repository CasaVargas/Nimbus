import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("DragDropCoordinator")
@MainActor
struct DragDropCoordinatorTests {
    private func makeRef(remote: String, path: String, size: Int64 = 1000) -> NimbusFileRef {
        NimbusFileRef(remoteName: remote, path: path, size: size, isDir: false)
    }

    @Test func dropOfSameRemoteResolvesToWithinRemote() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let refs = [makeRef(remote: "gdrive", path: "/Photos/a.jpg")]
        let intent = try coord.resolve(drop: refs, onto: .init(remote: "gdrive", path: "/Backup"))
        if case .withinRemote(let items, let dest, _) = intent {
            #expect(items.count == 1)
            #expect(dest == "/Backup")
        } else {
            Issue.record("Expected .withinRemote, got \(intent)")
        }
    }

    @Test func dropOfDifferentRemoteResolvesToCrossRemote() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let refs = [makeRef(remote: "gdrive", path: "/Photos/a.jpg")]
        let intent = try coord.resolve(drop: refs, onto: .init(remote: "s3", path: "/Backup"))
        if case .crossRemote(let items, let src, let target) = intent {
            #expect(items.count == 1)
            #expect(src == "gdrive")
            #expect(target.remote == "s3")
            #expect(target.path == "/Backup")
        } else {
            Issue.record("Expected .crossRemote, got \(intent)")
        }
    }

    @Test func mixedSourceRemotesThrowsError() {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let refs = [
            makeRef(remote: "gdrive", path: "/a.jpg"),
            makeRef(remote: "s3", path: "/b.jpg"),
        ]
        #expect(throws: DragDropError.self) {
            _ = try coord.resolve(drop: refs, onto: .init(remote: "dropbox", path: "/"))
        }
    }

    @Test func applyCrossRemoteWithFewItemsEnqueuesOnePerItem() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let intent: DropIntent = .crossRemote(
            items: [
                .init(name: "a.jpg", path: "/a.jpg", size: 100, isDir: false),
                .init(name: "b.jpg", path: "/b.jpg", size: 100, isDir: false),
            ],
            sourceRemote: "gdrive",
            target: .init(remote: "s3", path: "/Backup")
        )
        try await coord.apply(intent, conflictPolicy: .rename)

        #expect(client.copyFileCalls.count == 2)
        #expect(client.syncCopyCalls.isEmpty)
        #expect(store.transfers.count == 2)
        #expect(store.transfers.allSatisfy { $0.origin == .crossRemoteDrop })
    }

    @Test func applyWithinRemoteCallsMoveByDefault() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let intent: DropIntent = .withinRemote(
            items: [.init(name: "a.jpg", path: "/Pics/a.jpg", size: 100, isDir: false)],
            destPath: "/Archive",
            sourceRemote: "gdrive"
        )
        try await coord.apply(intent, conflictPolicy: .overwrite)

        #expect(client.moveFileCalls.count == 1)
        #expect(client.copyFileCalls.isEmpty)
    }

    @Test func applyCrossRemoteFewItemsWithRenameSetsSuffixInConfig() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let intent: DropIntent = .crossRemote(
            items: [.init(name: "a.jpg", path: "/a.jpg", size: 100, isDir: false)],
            sourceRemote: "gdrive",
            target: .init(remote: "s3", path: "/Backup")
        )
        try await coord.apply(intent, conflictPolicy: .rename)

        #expect(client.copyFileCalls.count == 1)
        let params = client.copyFileCalls[0].parameters
        let config = try #require(params["_config"] as? [String: any Sendable])
        let suffix = config["Suffix"] as? String
        #expect(suffix?.hasPrefix("_conflict-") == true)
        #expect(config["SuffixKeepExtension"] as? Bool == true)
        #expect(config["IgnoreExisting"] == nil)
        #expect(config.count == 2)
        // rclone ignores these as top-level parameters (#302).
        #expect(params["suffix"] == nil)
        #expect(params["ignore-existing"] == nil)
    }

    @Test func applyCrossRemoteFewItemsWithSkipSetsIgnoreExistingInConfig() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let intent: DropIntent = .crossRemote(
            items: [.init(name: "a.jpg", path: "/a.jpg", size: 100, isDir: false)],
            sourceRemote: "gdrive",
            target: .init(remote: "s3", path: "/Backup")
        )
        try await coord.apply(intent, conflictPolicy: .skip)

        let params = try #require(client.copyFileCalls.first).parameters
        let config = try #require(params["_config"] as? [String: any Sendable])
        #expect(config["IgnoreExisting"] as? Bool == true)
        #expect(config.count == 1)
        #expect(params["ignore-existing"] == nil)
    }

    @Test func applyCrossRemoteWithOverwriteSendsNoConfig() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let intent: DropIntent = .crossRemote(
            items: [.init(name: "a.jpg", path: "/a.jpg", size: 100, isDir: false)],
            sourceRemote: "gdrive",
            target: .init(remote: "s3", path: "/Backup")
        )
        try await coord.apply(intent, conflictPolicy: .overwrite)

        let params = try #require(client.copyFileCalls.first).parameters
        #expect(params["_config"] == nil)
    }

    /// Six files picked out of a full folder: only those six are copied,
    /// never the folder they are in.
    @Test func applyCrossRemoteWithManyItemsCopiesOnlyThoseItems() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let items = (0..<6).map { DropIntent.Item(name: "\($0).jpg", path: "Photos/\($0).jpg", size: 100, isDir: false) }
        try await coord.apply(
            .crossRemote(items: items, sourceRemote: "gdrive", target: .init(remote: "s3", path: "Backup")),
            conflictPolicy: .overwrite)

        #expect(client.syncCopyCalls.isEmpty)
        #expect(client.copyFileCalls.map(\.srcRemote) == items.map(\.path))
        #expect(client.copyFileCalls.map(\.dstRemote) == items.map { "Backup/\($0.name)" })
        #expect(store.transfers.count == 6)
    }

    @Test func applyCrossRemoteCopiesAFolderIntoItsOwnFolder() async throws {
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: TransferStore(), rclone: client)

        try await coord.apply(
            .crossRemote(items: [.init(name: "Trip", path: "Photos/Trip", size: -1, isDir: true)],
                         sourceRemote: "gdrive", target: .init(remote: "s3", path: "")),
            conflictPolicy: .skip)

        #expect(client.copyFileCalls.isEmpty)
        let call = try #require(client.syncCopyCalls.first)
        #expect(call.operation == .copy)
        #expect(call.srcFs == "gdrive:Photos/Trip")
        #expect(call.dstFs == "s3:Trip")
        #expect(call.ignoreExisting)
        #expect(call.createEmptySrcDirs)
    }

    @Test func applyCrossRemoteStartsTheOthersAndReportsAFailure() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        client.failingSource = "a.jpg"
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        await #expect(throws: URLError.self) {
            try await coord.apply(
                .crossRemote(items: [.init(name: "a.jpg", path: "a.jpg", size: 1, isDir: false),
                                     .init(name: "b.jpg", path: "b.jpg", size: 1, isDir: false)],
                             sourceRemote: "gdrive", target: .init(remote: "s3", path: "")),
                conflictPolicy: .rename)
        }
        #expect(store.transfers.count == 1)
        #expect(client.copyFileCalls.map(\.dstRemote) == ["b.jpg"])
    }

    @Test func applyWithinRemoteRecordsOperationAsMove() async throws {
        let store = TransferStore()
        let client = RecordingRcloneClient()
        let coord = DragDropCoordinator(transferStore: store, rclone: client)

        let intent: DropIntent = .withinRemote(
            items: [.init(name: "a.jpg", path: "/Pics/a.jpg", size: 100, isDir: false)],
            destPath: "/Archive",
            sourceRemote: "gdrive"
        )
        try await coord.apply(intent, conflictPolicy: .overwrite)

        #expect(store.transfers.count == 1)
        #expect(store.transfers[0].operation == .move)
    }
}

// MARK: - Recording stub

@MainActor
private final class RecordingRcloneClient: DragDropCoordinator.RcloneInterface {
    var copyFileCalls: [CopyFileRequest] = []
    var moveFileCalls: [(src: String, srcPath: String, dst: String, dstPath: String)] = []
    var syncCopyCalls: [SyncRequest] = []
    var failingSource: String?
    private var nextJobID = 1000

    func operationsCopyFile(_ request: CopyFileRequest) async throws -> Int {
        if request.srcRemote == failingSource { throw URLError(.cannotConnectToHost) }
        copyFileCalls.append(request)
        defer { nextJobID += 1 }
        return nextJobID
    }

    func operationsMoveFile(
        srcFs: String, srcRemote: String,
        dstFs: String, dstRemote: String
    ) async throws -> Int {
        moveFileCalls.append((srcFs, srcRemote, dstFs, dstRemote))
        defer { nextJobID += 1 }
        return nextJobID
    }

    func syncCopy(_ request: SyncRequest) async throws -> Int {
        syncCopyCalls.append(request)
        defer { nextJobID += 1 }
        return nextJobID
    }
}
