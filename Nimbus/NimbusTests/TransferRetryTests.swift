import Foundation
import RcloneKit
import Testing
@testable import Nimbus

/// Records what Retry starts.
@MainActor
private final class RecordingStarter: TransferRequestStarting {
    var started: [TransferRequest] = []
    var error: Error?

    func start(_ request: TransferRequest) async throws -> Int {
        if let error { throw error }
        started.append(request)
        return 500 + started.count
    }
}

/// History with rows from an earlier launch.
private actor LoadedHistory: TransferHistoryPersisting {
    let records: [TransferRecord]
    init(_ records: [TransferRecord]) { self.records = records }
    func load() async throws -> [TransferRecord] { records }
    func save(_ records: [TransferRecord]) async throws {}
    func quarantineCorruptFile() async {}
}

private struct StartFailed: Error {}

@Suite("Transfer Retry")
@MainActor
struct TransferRetryTests {
    /// A sync from Copy Between Clouds with every option set.
    private let syncRequest = SyncRequest(
        operation: .sync,
        srcFs: "/Users/j/Documents",
        dstFs: "b2:mac/Docs",
        backupDir: "b2:mac/Docs/.nimbus-versions/2026-12-09",
        maxDelete: 25,
        excludeRules: ["/.nimbus-versions/**"]
    )

    private func store() -> TransferStore {
        TransferStore(history: InMemoryTransferHistory())
    }

    private func failedSync(in store: TransferStore) async -> Transfer {
        store.addTransfer(jobId: 7, operation: .sync, srcFs: syncRequest.srcFs, dstFs: syncRequest.dstFs,
                          origin: .copySyncJob, removalLimit: 25, request: .sync(syncRequest))
        await store.failTransfer(jobId: 7, error: "network down")
        return store.transfers[0]
    }

    // MARK: - Retry

    @Test func retryStartsARequestEqualToTheOriginal() async throws {
        let store = store()
        let original = await failedSync(in: store)
        let starter = RecordingStarter()

        let newID = try await store.retry(id: original.id, using: starter)

        #expect(starter.started == [.sync(syncRequest)])
        let retried = try #require(store.transfers.first { $0.id == newID })
        #expect(retried.request == .sync(syncRequest))
        #expect(retried.status.isActive)
        #expect(retried.jobID == 501)
        #expect(retried.operation == .sync)
        #expect(retried.srcFs == original.srcFs)
        #expect(retried.dstFs == original.dstFs)
        #expect(retried.origin == .copySyncJob)
        #expect(retried.removalLimit == 25)
    }

    @Test func retryKeepsTheOldRowInTheHistory() async throws {
        let store = store()
        let original = await failedSync(in: store)

        try await store.retry(id: original.id, using: RecordingStarter())

        #expect(store.transfers.count == 2)
        #expect(store.completedTransfers.map(\.id) == [original.id])
        #expect(store.activeTransfers.count == 1)
    }

    @Test func cancelledTransferCanBeRetried() async throws {
        let store = store()
        let copy = CopyFileRequest(srcFs: "gdrive:", srcRemote: "a.jpg", dstFs: "s3:", dstRemote: "In/a.jpg",
                                   suffix: "_conflict-1A2B3C4D")
        store.addTransfer(jobId: 3, operation: .copy, srcFs: "gdrive:a.jpg", dstFs: "s3:In/a.jpg",
                          origin: .crossRemoteDrop, request: .copyFile(copy))
        await store.cancelTransfer(jobId: 3)
        let starter = RecordingStarter()

        try await store.retry(id: store.transfers[0].id, using: starter)

        #expect(starter.started == [.copyFile(copy)])
    }

    @Test func aFailedStartAddsNoRow() async {
        let store = store()
        let original = await failedSync(in: store)
        let starter = RecordingStarter()
        starter.error = StartFailed()

        await #expect(throws: StartFailed.self) {
            try await store.retry(id: original.id, using: starter)
        }
        #expect(store.transfers.count == 1)
    }

    @Test func historyRowsCannotBeRetried() async throws {
        let record = TransferRecord(
            id: UUID(), jobID: 4, operation: .copy, source: "gdrive:a.jpg", destination: "s3:In/a.jpg",
            startedAt: Date().addingTimeInterval(-60), completedAt: Date(),
            outcome: .failed("network down"), origin: .crossRemoteDrop
        )
        let store = TransferStore(history: LoadedHistory([record]))
        await store.restoreHistory(retention: .forever)
        let restored = try #require(store.transfers.first)
        let starter = RecordingStarter()

        #expect(restored.retryRequest == nil)
        let newID = try await store.retry(id: restored.id, using: starter)
        #expect(newID == nil)
        #expect(starter.started.isEmpty)
        #expect(store.transfers.count == 1)
    }

    @Test func backupsCannotBeRetried() async throws {
        let store = store()
        store.addTransfer(
            jobId: 9, operation: .sync, srcFs: "/Users/j/Documents", dstFs: "b2:mac", origin: .backup,
            backup: Transfer.BackupContext(backupID: UUID(), title: "Mac", trigger: .manual,
                                           isMirrorWithVersions: false, hadRemovalLimit: false),
            request: .sync(syncRequest)
        )
        await store.failTransfer(jobId: 9, error: "network down")
        let starter = RecordingStarter()

        #expect(store.transfers[0].retryRequest == nil)
        try await store.retry(id: store.transfers[0].id, using: starter)
        #expect(starter.started.isEmpty)
    }

    @Test func activeAndCompletedTransfersOfferNoRetry() async {
        let store = store()
        store.addTransfer(jobId: 1, operation: .sync, srcFs: "a:", dstFs: "b:", request: .sync(syncRequest))
        #expect(store.transfers[0].retryRequest == nil)
        await store.completeTransfer(jobId: 1)
        #expect(store.transfers[0].retryRequest == nil)
    }

    // MARK: - Show Destination

    private func completed(_ dstFs: String, operation: TransferOperation = .copy,
                           request: TransferRequest? = nil) -> Transfer {
        Transfer(jobID: 1, operation: operation, srcFs: "gdrive:x", dstFs: dstFs, startedAt: Date(),
                 completedAt: Date(), status: .completed, origin: .manual, nimbusUUID: UUID(), request: request)
    }

    @Test func folderDestinationOpensTheFolder() {
        let transfer = completed("b2:mac/Docs", operation: .sync, request: .sync(syncRequest))
        #expect(transfer.showableDestination?.route == .browse(cloud: "b2", path: "mac/Docs", select: nil))
    }

    @Test func fileDestinationOpensItsFolderAndSelectsIt() {
        let copy = CopyFileRequest(srcFs: "gdrive:", srcRemote: "IMG.heic", dstFs: "s3:", dstRemote: "/Backup/IMG.heic")
        let transfer = completed("s3:/Backup/IMG.heic", request: .copyFile(copy))
        #expect(transfer.showableDestination?.route == .browse(cloud: "s3", path: "Backup", select: "IMG.heic"))
    }

    @Test func fileAtTheCloudRootOpensTheRoot() {
        let move = MoveFileRequest(srcFs: "drive:", srcRemote: "Old/a.txt", dstFs: "drive:", dstRemote: "a.txt")
        let transfer = completed("drive:a.txt", operation: .move, request: .moveFile(move))
        #expect(transfer.showableDestination?.route == .browse(cloud: "drive", path: "", select: "a.txt"))
    }

    @Test func historyRowsUseTheOperationToTellFolderFromItem() {
        #expect(completed("b2:mac/Docs", operation: .sync).showableDestination?.route
            == .browse(cloud: "b2", path: "mac/Docs", select: nil))
        #expect(completed("b2:mac/Docs/a.txt", operation: .copy).showableDestination?.route
            == .browse(cloud: "b2", path: "mac/Docs", select: "a.txt"))
    }

    @Test func destinationOnThisMacIsRevealedNotRouted() {
        let destination = completed("/Users/j/Downloads/a.txt").showableDestination
        #expect(destination == .local(path: "/Users/j/Downloads/a.txt"))
        #expect(destination?.route == nil)
    }

    @Test func onlyCompletedTransfersShowTheirDestination() {
        var transfer = completed("b2:mac/Docs")
        transfer.status = .active
        #expect(transfer.showableDestination == nil)
        transfer.status = .failed("network down")
        #expect(transfer.showableDestination == nil)
        transfer.status = .cancelled
        #expect(transfer.showableDestination == nil)
    }
}

// MARK: - Origins keep their request

@MainActor
private final class RecordingDropRclone: DragDropCoordinator.RcloneInterface {
    var copyFileCalls: [CopyFileRequest] = []
    var moveFileCalls: [MoveFileRequest] = []
    var syncCopyCalls: [SyncRequest] = []

    func operationsCopyFile(_ request: CopyFileRequest) async throws -> Int {
        copyFileCalls.append(request)
        return 1
    }

    func operationsMoveFile(srcFs: String, srcRemote: String, dstFs: String, dstRemote: String) async throws -> Int {
        moveFileCalls.append(MoveFileRequest(srcFs: srcFs, srcRemote: srcRemote, dstFs: dstFs, dstRemote: dstRemote))
        return 2
    }

    func syncCopy(_ request: SyncRequest) async throws -> Int {
        syncCopyCalls.append(request)
        return 3
    }
}

@MainActor
private final class RecordingPaste: BrowserPaste.Rclone {
    var files: [CopyFileRequest] = []
    var folders: [SyncRequest] = []

    func startCopyFile(_ request: CopyFileRequest) async throws -> Int {
        files.append(request)
        return 10
    }

    func startSync(_ request: SyncRequest) async throws -> Int {
        folders.append(request)
        return 11
    }
}

@Suite("Transfers keep the request they started with")
@MainActor
struct TransferRequestOriginTests {
    @Test func dropBetweenCloudsKeepsEachCopyFileRequest() async throws {
        let store = TransferStore(history: InMemoryTransferHistory())
        let rclone = RecordingDropRclone()
        let coordinator = DragDropCoordinator(transferStore: store, rclone: rclone)
        try await coordinator.apply(.crossRemote(
            items: [.init(name: "a.jpg", path: "/a.jpg", size: 1, isDir: false)],
            sourceRemote: "gdrive", target: .init(remote: "s3", path: "/In")
        ), conflictPolicy: .rename)

        #expect(store.transfers.map(\.request) == rclone.copyFileCalls.map(TransferRequest.copyFile))
    }

    @Test func moveInsideACloudKeepsItsMoveRequest() async throws {
        let store = TransferStore(history: InMemoryTransferHistory())
        let rclone = RecordingDropRclone()
        let coordinator = DragDropCoordinator(transferStore: store, rclone: rclone)
        try await coordinator.apply(.withinRemote(
            items: [.init(name: "a.txt", path: "Old/a.txt", size: 1, isDir: false)],
            destPath: "New", sourceRemote: "drive"
        ), conflictPolicy: .rename)

        #expect(store.transfers.map(\.request) == rclone.moveFileCalls.map(TransferRequest.moveFile))
    }

    @Test func pasteKeepsFileAndFolderRequests() async throws {
        let store = TransferStore(history: InMemoryTransferHistory())
        let rclone = RecordingPaste()
        try await BrowserPaste.run([
            .init(source: NimbusFileRef(remoteName: "gdrive", path: "Docs/a.txt", size: 1, isDir: false),
                  folder: .init(remote: "s3", path: "In"), name: "a.txt"),
            .init(source: NimbusFileRef(remoteName: "gdrive", path: "Docs/Photos", size: 0, isDir: true),
                  folder: .init(remote: "s3", path: "In"), name: "Photos"),
        ], policy: .skip, rclone: rclone, transfers: store)

        #expect(store.transfers.map(\.request) == [.copyFile(rclone.files[0]), .sync(rclone.folders[0])])
    }

    @Test func sendRequestsMatchWhatTheSendClientStarts() {
        let file = SendViewModel.copyFileRequest(localDirectory: "/Users/j/Desktop", name: "a.txt",
                                                 remote: "b2", destinationPath: "In/a.txt")
        #expect(file == CopyFileRequest(srcFs: "/Users/j/Desktop", srcRemote: "a.txt", dstFs: "b2:", dstRemote: "In/a.txt"))
        #expect(file.parameters["_config"] == nil)
        let folder = SendViewModel.copyFolderRequest(localPath: "/Users/j/Photos", remote: "b2", destinationPath: "In/Photos")
        #expect(folder == SyncRequest(operation: .copy, srcFs: "/Users/j/Photos", dstFs: "b2:In/Photos"))
    }
}

// MARK: - Copy Between Clouds and Download keep their request

/// Mock rclone transport for the Copy Between Clouds start: answers every
/// call with a job id and records the body of each.
private final class CopySyncStartURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [(endpoint: String, body: Data)] = []

    static func reset() { lock.withLock { recorded = [] } }
    static var requests: [(endpoint: String, body: Data)] { lock.withLock { recorded } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "http://127.0.0.1")!
        let endpoint = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        Self.lock.withLock { Self.recorded.append((endpoint, body)) }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"jobid": 42}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Copy Between Clouds and Download keep the request they started", .serialized)
@MainActor
struct TransferRequestStartTests {
    private func copySyncViewModel() -> CopySyncViewModel {
        CopySyncStartURLProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CopySyncStartURLProtocol.self]
        return CopySyncViewModel(client: RcloneClient(port: 5572, session: URLSession(configuration: config)))
    }

    private func json(_ data: Data) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    @Test func copyBetweenCloudsSyncKeepsItsRemovalLimitAndFilters() async throws {
        let store = TransferStore(history: InMemoryTransferHistory())
        let vm = copySyncViewModel()
        vm.options.removalLimit = 250
        vm.options.versions = .insideDestination
        await vm.startOperation(
            operation: .sync,
            source: .local(path: "/Users/j/Documents"),
            destination: .cloud(remote: "b2", path: "mac/Docs"),
            store: store
        )
        #expect(vm.error == nil)

        let row = try #require(store.transfers.first)
        guard case .sync(let kept)? = row.request else {
            Issue.record("Expected a kept sync request, got \(String(describing: row.request))")
            return
        }
        #expect(kept.operation == .sync)
        #expect(kept.srcFs == "/Users/j/Documents")
        #expect(kept.dstFs == "b2:mac/Docs")
        #expect(kept.maxDelete == 250)
        #expect(kept.excludeRules == [BackupRequest.versionsExcludeRule])
        #expect(kept.backupDir?.hasPrefix("b2:mac/Docs/\(BackupJob.versionsFolderName)") == true)
        #expect(row.retryRequest == nil) // still running

        // The kept request is exactly what was sent to rclone.
        let sent = try #require(CopySyncStartURLProtocol.requests.first { $0.endpoint == "sync/sync" })
        let keptBody = try JSONSerialization.data(withJSONObject: kept.parameters)
        #expect(try json(sent.body) == json(keptBody))
    }

    @Test func copyBetweenCloudsCopyKeepsItsConflictSuffix() async throws {
        let store = TransferStore(history: InMemoryTransferHistory())
        let vm = copySyncViewModel()
        await vm.startOperation(
            operation: .copy,
            source: .cloud(remote: "gdrive", path: "Photos"),
            destination: .cloud(remote: "s3", path: "Backup"),
            store: store
        )
        let row = try #require(store.transfers.first)
        let expected = vm.request(
            operation: .copy,
            source: .cloud(remote: "gdrive", path: "Photos"),
            destination: .cloud(remote: "s3", path: "Backup"),
            nimbusUUID: row.nimbusUUID
        )
        #expect(row.request == .sync(expected))
    }

    @Test func downloadKeepsFileAndFolderRequests() async throws {
        let store = TransferStore(history: InMemoryTransferHistory())
        let rclone = RecordingMacDownloadClient()
        let downloader = MacDownloader(transferStore: store, rclone: rclone)
        try await downloader.download([
            NimbusFileRef(remoteName: "gdrive", path: "Photos/a.jpg", size: 100, isDir: false),
            NimbusFileRef(remoteName: "gdrive", path: "Photos/Trip", size: 0, isDir: true),
        ], to: URL(filePath: "/Users/me/Downloads", directoryHint: .isDirectory), policy: .rename)

        #expect(store.transfers.map(\.request) == [.copyFile(rclone.copyFileCalls[0]), .sync(rclone.syncCalls[0])])
    }
}
