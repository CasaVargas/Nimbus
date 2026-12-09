import Foundation
import Testing
import RcloneKit
@testable import Nimbus

@Suite("MacDownloader")
@MainActor
struct MacDownloaderTests {
    private let uuid = UUID(uuidString: "12345678-9ABC-DEF0-1234-56789ABCDEF0")!
    private let file = NimbusFileRef(remoteName: "gdrive", path: "Photos/a.jpg", size: 100, isDir: false)
    private let folder = NimbusFileRef(remoteName: "gdrive", path: "Photos/Trip", size: 0, isDir: true)

    // MARK: - Which call, with what

    @Test func fileIsCopiedIntoTheFolderUnderItsName() {
        let step = MacDownloader.step(for: file, into: "/Users/me/Downloads", policy: .rename, nimbusUUID: uuid)
        #expect(step == .file(.init(
            srcFs: "gdrive:", srcRemote: "Photos/a.jpg",
            dstFs: "/Users/me/Downloads", dstRemote: "a.jpg",
            suffix: "_conflict-12345678", ignoreExisting: false
        )))
        #expect(step.srcFs == "gdrive:Photos/a.jpg")
        #expect(step.dstFs == "/Users/me/Downloads/a.jpg")
    }

    @Test func folderIsCopiedIntoAFolderOfItsName() {
        let step = MacDownloader.step(for: folder, into: "/Users/me/Downloads", policy: .rename, nimbusUUID: uuid)
        guard case .folder(let request) = step else {
            Issue.record("Expected a sync/copy, got \(step)")
            return
        }
        #expect(request.operation == .copy)
        #expect(request.srcFs == "gdrive:Photos/Trip")
        #expect(request.dstFs == "/Users/me/Downloads/Trip")
        #expect(request.suffix == "_conflict-12345678")
        #expect(!request.ignoreExisting)
        #expect(!request.dryRun)
        #expect(request.maxDelete == nil)
    }

    @Test func folderRequestIsTheSameAsCopyBetweenClouds() {
        for policy in [ConflictPolicy.rename, .skip, .overwrite] {
            let step = MacDownloader.step(for: folder, into: "/Users/me/Downloads", policy: policy, nimbusUUID: uuid)
            let copySync = CopySyncRequest.make(
                operation: .copy,
                source: .cloud(remote: "gdrive", path: "Photos/Trip"),
                destination: .local(path: "/Users/me/Downloads/Trip"),
                options: CopySyncOptions(conflictPolicy: policy),
                nimbusUUID: uuid,
                stamp: ""
            )
            #expect(step == .folder(copySync))
        }
    }

    @Test func skipLeavesExistingFilesAlone() {
        let step = MacDownloader.step(for: file, into: "/Users/me/Downloads", policy: .skip, nimbusUUID: uuid)
        guard case .file(let request) = step else {
            Issue.record("Expected a copyfile, got \(step)")
            return
        }
        #expect(request.suffix == nil)
        #expect(request.ignoreExisting)
        let config = request.parameters["_config"] as? [String: any Sendable]
        #expect(config?["IgnoreExisting"] as? Bool == true)
        #expect(config?["Suffix"] == nil)
        #expect(config?.count == 1)
    }

    @Test func keepBothPutsTheSuffixInConfig() {
        let step = MacDownloader.step(for: file, into: "/Users/me/Downloads", policy: .rename, nimbusUUID: uuid)
        guard case .file(let request) = step else {
            Issue.record("Expected a copyfile, got \(step)")
            return
        }
        let params = request.parameters
        #expect(params["_async"] as? Bool == true)
        #expect(params["srcFs"] as? String == "gdrive:")
        #expect(params["srcRemote"] as? String == "Photos/a.jpg")
        #expect(params["dstFs"] as? String == "/Users/me/Downloads")
        #expect(params["dstRemote"] as? String == "a.jpg")
        let config = params["_config"] as? [String: any Sendable]
        #expect(config?["Suffix"] as? String == "_conflict-12345678")
        #expect(config?["SuffixKeepExtension"] as? Bool == true)
        #expect(config?.count == 2)
        // Never as a top-level key: rclone reads the option from `_config`.
        #expect(params["suffix"] == nil)
    }

    @Test func replaceHasNoConflictOptions() {
        let step = MacDownloader.step(for: file, into: "/Users/me/Downloads", policy: .overwrite, nimbusUUID: uuid)
        guard case .file(let request) = step else {
            Issue.record("Expected a copyfile, got \(step)")
            return
        }
        #expect(request.parameters["_config"] == nil)
    }

    @Test func folderPathDropsTheTrailingSlash() {
        #expect(MacDownloader.folderPath(URL(filePath: "/Users/me/Downloads/", directoryHint: .isDirectory)) == "/Users/me/Downloads")
        #expect(MacDownloader.folderPath(URL(filePath: "/Volumes/My Disk/a b")) == "/Volumes/My Disk/a b")
        #expect(MacDownloader.folderPath(URL(filePath: "/")) == "/")
    }

    // MARK: - Existing names

    @Test func findsTheNamesAlreadyInTheFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nimbus-download-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "Trip"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: dir.appending(path: "b.txt"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let refs = [
            file,
            folder,
            NimbusFileRef(remoteName: "gdrive", path: "Docs/b.txt", size: 1, isDir: false),
        ]
        #expect(MacDownloader.existingNames(of: refs, in: dir) == ["Trip", "b.txt"])
        #expect(MacDownloader.existingNames(of: [file], in: dir).isEmpty)
    }

    // MARK: - Starting the jobs

    @Test func downloadStartsOneTransferPerItem() async throws {
        let store = TransferStore()
        let rclone = RecordingMacDownloadClient()
        let downloader = MacDownloader(transferStore: store, rclone: rclone)

        let jobs = try await downloader.download(
            [file, folder], to: URL(filePath: "/Users/me/Downloads", directoryHint: .isDirectory), policy: .skip)

        #expect(jobs == [1000, 1001])
        #expect(rclone.copyFileCalls.map(\.dstRemote) == ["a.jpg"])
        #expect(rclone.copyFileCalls.allSatisfy { $0.ignoreExisting && $0.dstFs == "/Users/me/Downloads" })
        #expect(rclone.syncCalls.map(\.dstFs) == ["/Users/me/Downloads/Trip"])
        #expect(rclone.syncCalls.allSatisfy { $0.ignoreExisting })
        #expect(store.transfers.map(\.jobID) == [1000, 1001])
        #expect(store.transfers.allSatisfy { $0.operation == .copy && $0.status.isActive })
        #expect(store.transfers.map(\.srcFs) == ["gdrive:Photos/a.jpg", "gdrive:Photos/Trip"])
        #expect(store.transfers.map(\.dstFs) == ["/Users/me/Downloads/a.jpg", "/Users/me/Downloads/Trip"])
        // The browser refreshes when a transfer of its cloud ends.
        #expect(store.transfers.allSatisfy { $0.involves(remote: "gdrive") })
    }

    @Test func keepBothSuffixMatchesTheTransferRow() async throws {
        let store = TransferStore()
        let rclone = RecordingMacDownloadClient()
        let downloader = MacDownloader(transferStore: store, rclone: rclone)

        try await downloader.download([file], to: URL(filePath: "/tmp/x"), policy: .rename)

        let suffix = try #require(rclone.copyFileCalls.first?.suffix)
        let row = try #require(store.transfers.first)
        #expect(suffix == ConflictPolicy.conflictSuffix(for: row.nimbusUUID))
    }

    @Test func aFailedStartStopsAndLeavesNoRow() async {
        let store = TransferStore()
        let rclone = RecordingMacDownloadClient()
        rclone.failure = RcloneError.requestFailed(status: 500, message: "boom")
        let downloader = MacDownloader(transferStore: store, rclone: rclone)

        await #expect(throws: RcloneError.self) {
            try await downloader.download([file, folder], to: URL(filePath: "/tmp/x"), policy: .rename)
        }
        #expect(store.transfers.isEmpty)
        #expect(rclone.syncCalls.isEmpty)
    }

    // MARK: - Text

    @Test func titleNamesTheItemOrCountsThem() {
        #expect(BrowserView.existingTitle(names: ["a.jpg"], folder: "Downloads") == "“a.jpg” already exists in “Downloads”.")
        #expect(BrowserView.existingTitle(names: ["a.jpg", "Trip"], folder: "Downloads") == "2 items already exist in “Downloads”.")
    }
}

@MainActor
final class RecordingMacDownloadClient: MacDownloader.RcloneInterface {
    var copyFileCalls: [CopyFileRequest] = []
    var syncCalls: [SyncRequest] = []
    var statusCalls: [Int] = []
    var failure: Error?
    /// `job/status` answers in order; the last one repeats.
    var statuses: [Job] = [RecordingMacDownloadClient.job(finished: true, success: true)]
    private var nextJobID = 1000

    func jobStatus(id: Int) async throws -> Job {
        statusCalls.append(id)
        return statuses.count > 1 ? statuses.removeFirst() : statuses[0]
    }

    static func job(finished: Bool, success: Bool, error: String = "") -> Job {
        let json = """
        {"id": 1, "group": "job/1", "startTime": "", "endTime": "", "error": "\(error)",
         "finished": \(finished), "success": \(success), "duration": 0}
        """
        return try! JSONDecoder().decode(Job.self, from: Data(json.utf8))
    }

    func startCopyFile(_ request: CopyFileRequest) async throws -> Int {
        if let failure { throw failure }
        copyFileCalls.append(request)
        defer { nextJobID += 1 }
        return nextJobID
    }

    func startSync(_ request: SyncRequest) async throws -> Int {
        if let failure { throw failure }
        syncCalls.append(request)
        defer { nextJobID += 1 }
        return nextJobID
    }
}
