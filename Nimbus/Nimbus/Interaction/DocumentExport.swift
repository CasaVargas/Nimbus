import AppKit
import Observation
import RcloneKit

/// Export As… in the browser: checks the document, asks where to save it and
/// in which format, then starts the export as a transfer. Only Google
/// documents offer it so far (`ServiceDocument.offersExport`).
@MainActor
@Observable
final class DocumentExport {
    /// From checking the document until its transfer starts; another export
    /// meanwhile is ignored.
    private(set) var isRunning = false
    /// While the cloud is asked about the document, before the save panel.
    private(set) var isPreparing = false

    func run(
        _ file: FileItem, document: ServiceDocument, router: MemberRouter,
        transferStore: TransferStore, client: RcloneClient, window: NSWindow?
    ) async throws {
        guard !isRunning else { return }
        (isRunning, isPreparing) = (true, true)
        defer { (isRunning, isPreparing) = (false, false) }
        let exporter = GoogleExporter(transferStore: transferStore, rclone: client, router: router)
        let prepared = try await exporter.prepare(file: file, document: document)
        isPreparing = false
        guard let (format, url) = await ExportSavePanel.run(prepared: prepared, window: window) else { return }
        try await exporter.export(prepared, as: format, to: url)
    }
}
