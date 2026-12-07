import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
import RcloneKit
@testable import Nimbus

@Suite("Drag out to Finder")
@MainActor
struct FilePromiseWriterTests {
    private let file = NimbusFileRef(remoteName: "gdrive", path: "Photos/a.jpg", size: 100, isDir: false)
    private let folder = NimbusFileRef(remoteName: "gdrive", path: "Photos/Trip", size: 0, isDir: true)

    private func writer(_ rclone: RecordingMacDownloadClient, store: TransferStore = TransferStore(),
                        policy: ConflictPolicy = .rename) -> FilePromiseWriter {
        FilePromiseWriter(
            downloader: MacDownloader(transferStore: store, rclone: rclone),
            policy: { policy }
        )
    }

    // MARK: - Existing files

    @Test func aDropNeverReplaces() {
        #expect(MacDownloader.dropPolicy(.overwrite) == .rename)
        #expect(MacDownloader.dropPolicy(.rename) == .rename)
        #expect(MacDownloader.dropPolicy(.skip) == .skip)
    }

    // MARK: - Writing the promise

    @Test func writeUsesTheReceiversFolderAndNameAndWaits() async throws {
        let store = TransferStore()
        let rclone = RecordingMacDownloadClient()
        rclone.statuses = [
            RecordingMacDownloadClient.job(finished: false, success: false),
            RecordingMacDownloadClient.job(finished: true, success: true),
        ]
        let downloader = MacDownloader(transferStore: store, rclone: rclone)

        try await downloader.write(file, at: URL(filePath: "/Users/me/Desktop/a 2.jpg"),
                                   policy: .skip, pollInterval: .zero)

        let call = try #require(rclone.copyFileCalls.first)
        #expect(call.dstFs == "/Users/me/Desktop")
        #expect(call.dstRemote == "a 2.jpg")
        #expect(call.ignoreExisting)
        #expect(rclone.statusCalls == [1000, 1000])
        #expect(store.transfers.map(\.dstFs) == ["/Users/me/Desktop/a 2.jpg"])
    }

    @Test func writeOfAFolderCopiesItsContentsThere() async throws {
        let rclone = RecordingMacDownloadClient()
        let downloader = MacDownloader(transferStore: TransferStore(), rclone: rclone)

        try await downloader.write(folder, at: URL(filePath: "/Users/me/Desktop/Trip"),
                                   policy: .rename, pollInterval: .zero)

        #expect(rclone.copyFileCalls.isEmpty)
        #expect(rclone.syncCalls.map(\.srcFs) == ["gdrive:Photos/Trip"])
        #expect(rclone.syncCalls.map(\.dstFs) == ["/Users/me/Desktop/Trip"])
    }

    @Test func aFailedOrStoppedJobFailsThePromise() async {
        let rclone = RecordingMacDownloadClient()
        rclone.statuses = [RecordingMacDownloadClient.job(finished: true, success: false, error: "context canceled")]
        let downloader = MacDownloader(transferStore: TransferStore(), rclone: rclone)

        await #expect(throws: MacDownloader.JobFailed.self) {
            try await downloader.write(file, at: URL(filePath: "/tmp/a.jpg"), policy: .rename, pollInterval: .zero)
        }
    }

    @Test func delegateNamesTheFileAndReportsCompletion() async throws {
        let rclone = RecordingMacDownloadClient()
        let writer = writer(rclone, policy: .skip)
        let provider = BrowserFilePromiseProvider(ref: file, bundleJSON: Data(), writer: writer)

        #expect(writer.filePromiseProvider(provider, fileNameForType: provider.fileType) == "a.jpg")

        let error: (any Error)? = await withCheckedContinuation { continuation in
            writer.filePromiseProvider(provider, writePromiseTo: URL(filePath: "/tmp/drop/a.jpg")) { error in
                continuation.resume(returning: error)
            }
        }
        #expect(error == nil)
        #expect(rclone.copyFileCalls.map(\.dstFs) == ["/tmp/drop"])
        #expect(rclone.copyFileCalls.allSatisfy { $0.ignoreExisting })
    }

    @Test func delegatePassesAFailureOn() async {
        let rclone = RecordingMacDownloadClient()
        rclone.failure = RcloneError.requestFailed(status: 500, message: "boom")
        let writer = writer(rclone)
        let provider = BrowserFilePromiseProvider(ref: file, bundleJSON: Data(), writer: writer)

        let error: (any Error)? = await withCheckedContinuation { continuation in
            writer.filePromiseProvider(provider, writePromiseTo: URL(filePath: "/tmp/drop/a.jpg")) { error in
                continuation.resume(returning: error)
            }
        }
        #expect(error != nil)
    }

    // MARK: - The pasteboard

    @Test func fileTypeFollowsTheItem() {
        #expect(BrowserFilePromiseProvider.fileType(for: file) == UTType.jpeg.identifier)
        #expect(BrowserFilePromiseProvider.fileType(for: folder) == UTType.folder.identifier)
        let odd = NimbusFileRef(remoteName: "gdrive", path: "notes.zzqx", size: 1, isDir: false)
        #expect(BrowserFilePromiseProvider.fileType(for: odd) != UTType.folder.identifier)
    }

    /// Inside Nimbus a dragged row must still read as the JSON bundle, and
    /// never as a file URL, or `BrowserDrop` would treat it as a Finder upload.
    @Test func pasteboardHasThePromiseAndTheBundleButNoFileURL() throws {
        let rclone = RecordingMacDownloadClient()
        let writer = writer(rclone)
        let bundle = NimbusFileBundle(refs: [file, folder])
        let json = try JSONEncoder().encode(bundle)
        let provider = BrowserFilePromiseProvider(ref: file, bundleJSON: json, writer: writer)

        let pasteboard = NSPasteboard(name: .init("nimbus-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([provider]))

        let item = try #require(pasteboard.pasteboardItems?.first)
        let types = item.types.map(\.rawValue)
        #expect(types.contains(UTType.json.identifier))
        #expect(types.contains("com.apple.NSFilePromiseItemMetaData"))
        #expect(!types.contains { UTType($0)?.conforms(to: .url) == true })
        let decoded = try JSONDecoder().decode(NimbusFileBundle.self, from: try #require(item.data(forType: BrowserFilePromiseProvider.bundleType)))
        #expect(decoded == bundle)
        // Nothing is written until a receiver asks.
        #expect(rclone.copyFileCalls.isEmpty)
    }

    // MARK: - The list

    @Test func listRowsArePromisesOnlyWithAWriter() throws {
        let coordinator = FileTableCoordinator(
            selection: Selection<String>(),
            keyboard: KeyboardCoordinator(),
            onOpen: { _ in },
            onContextAction: { _, _ in },
            onQuickLook: { _ in },
            onSortHeaderClick: { _ in }
        )
        coordinator.remote = "gdrive"
        coordinator.files = [
            FileItem(path: "Photos/a.jpg", name: "a.jpg", size: 100, mimeType: "image/jpeg",
                     modTime: nil, isDir: false, fileID: nil, qualifiedRemotePath: "gdrive:Photos/a.jpg"),
        ]
        let table = NSTableView()

        #expect(coordinator.tableView(table, pasteboardWriterForRow: 0) is NSPasteboardItem)

        let writer = writer(RecordingMacDownloadClient())
        coordinator.promiseWriter = writer
        let provider = try #require(coordinator.tableView(table, pasteboardWriterForRow: 0) as? BrowserFilePromiseProvider)
        #expect(provider.userInfo as? NimbusFileRef == file)
        #expect(provider.delegate === writer)
        let bundle = try JSONDecoder().decode(NimbusFileBundle.self, from: provider.bundleJSON)
        #expect(bundle.refs == [file])
    }
}
