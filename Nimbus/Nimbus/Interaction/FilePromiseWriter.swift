import AppKit
import UniformTypeIdentifiers

/// A list row dragged out of the browser. Finder and other apps get a file
/// promise; Nimbus's own drop targets still get the JSON bundle they read
/// (`BrowserDrop`), so moving and copying between clouds work as before.
/// A promise adds no file URL to the pasteboard, so `BrowserDrop` doesn't
/// take an in-app drag for a Finder upload.
final class BrowserFilePromiseProvider: NSFilePromiseProvider {
    static let bundleType = NSPasteboard.PasteboardType(UTType.json.identifier)

    /// The encoded `NimbusFileBundle`.
    var bundleJSON = Data()

    /// The promise for `ref`, written by `writer`. `NSFilePromiseProvider`
    /// holds its delegate weakly; the caller keeps `writer` alive.
    convenience init(ref: NimbusFileRef, bundleJSON: Data, writer: FilePromiseWriter) {
        self.init(fileType: Self.fileType(for: ref), delegate: writer)
        userInfo = ref
        self.bundleJSON = bundleJSON
    }

    static func fileType(for ref: NimbusFileRef) -> String {
        if ref.isDir { return UTType.folder.identifier }
        let ext = (ref.path as NSString).pathExtension
        return (UTType(filenameExtension: ext) ?? .data).identifier
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [Self.bundleType]
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType,
        pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        type == Self.bundleType ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == Self.bundleType ? bundleJSON : super.pasteboardPropertyList(forType: type)
    }
}

/// Keeps the promise of a dragged-out item: when the drop lands, it
/// downloads the item through rclone into the folder the receiver chose
/// (a normal transfer) and reports back once rclone is done. A failed or
/// stopped transfer is reported to the receiver as an error.
final class FilePromiseWriter: NSObject, NSFilePromiseProviderDelegate {
    private let downloader: MacDownloader
    /// Read when a drop lands, so a change in Settings counts.
    private let policy: @MainActor @Sendable () -> ConflictPolicy
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "app.casavargas.nimbus.file-promises"
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(downloader: MacDownloader, policy: @escaping @MainActor @Sendable () -> ConflictPolicy) {
        self.downloader = downloader
        self.policy = policy
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        guard let ref = filePromiseProvider.userInfo as? NimbusFileRef else { return "" }
        return (ref.path as NSString).lastPathComponent
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        queue
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard let ref = filePromiseProvider.userInfo as? NimbusFileRef else {
            completionHandler(CocoaError(.fileWriteUnknown))
            return
        }
        let done = Completion(handler: completionHandler)
        let downloader = downloader
        let policy = policy
        Task { @MainActor in
            do {
                try await downloader.write(ref, at: url, policy: policy())
                done.handler(nil)
            } catch {
                done.handler(error)
            }
        }
    }

    /// AppKit's completion handler may be called from any thread.
    private struct Completion: @unchecked Sendable {
        let handler: (Error?) -> Void
    }
}
