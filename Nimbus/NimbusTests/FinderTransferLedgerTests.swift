import FileProvider
import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("Finder transfer ledger")
struct FinderTransferLedgerTests {
    private func temporaryLedger() -> (FinderTransferLedger, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nimbus-finder-ledger-\(UUID().uuidString)", isDirectory: true)
        return (FinderTransferLedger(directory: directory), directory)
    }

    @Test func recordsRoundTripAndReplace() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        var record = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf"
        )
        ledger.save(record)
        #expect(ledger.load() == [record])

        record.progress = 0.5
        record.state = .failed("Request failed (500): boom")
        record.updatedAt = Date().addingTimeInterval(1)
        ledger.save(record)
        #expect(ledger.load().first?.progress == 0.5)
        #expect(ledger.load().first?.state == .failed("Request failed (500): boom"))
        #expect(ledger.record(id: record.id) == record)
    }

    @Test func cancelRequestIsMarkerPerRecord() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let id = UUID()
        #expect(!ledger.isCancelRequested(id: id))
        ledger.requestCancel(id: id)
        #expect(ledger.isCancelRequested(id: id))
        ledger.clearCancel(id: id)
        #expect(!ledger.isCancelRequested(id: id))
    }

    @Test func removeFinishedByAgeKeepsActiveAndFreshRecords() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let now = Date()
        let active = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3", source: "/Finder/a", destination: "PVE3:a"
        )
        var fresh = FinderTransferLedgerRecord(
            kind: .download, remote: "PVE3", source: "PVE3:a", destination: "/Finder/a"
        )
        fresh.state = .completed
        fresh.completedAt = now.addingTimeInterval(-60)
        var old = FinderTransferLedgerRecord(
            kind: .delete, remote: "PVE3", source: "PVE3:b", destination: "/Finder/b"
        )
        old.state = .failed("Request failed (500): boom")
        old.completedAt = now.addingTimeInterval(-8 * 86_400)
        for record in [active, fresh, old] { ledger.save(record) }

        ledger.removeFinished(olderThan: now.addingTimeInterval(-7 * 86_400))
        #expect(Set(ledger.load().map(\.id)) == [active.id, fresh.id])

        ledger.removeAllFinished()
        #expect(Set(ledger.load().map(\.id)) == [active.id])
    }

    @Test func runRecordsCompletionAndProgress() async throws {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun(
            ledger: ledger, kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf"
        )
        let progress = Progress(totalUnitCount: 100)
        let task = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(5))
        }
        run.watch(progress: progress, task: task)
        #expect(ledger.record(id: run.id)?.state == .active)

        progress.completedUnitCount = 40
        try await Task.sleep(for: .milliseconds(400))
        #expect((ledger.record(id: run.id)?.progress ?? 0) > 0.3)

        run.finish(error: nil, taskCancelled: false)
        task.cancel()
        let record = ledger.record(id: run.id)
        #expect(record?.state == .completed)
        #expect(record?.progress == 1)
        #expect(record?.completedAt != nil)
    }

    @Test func cancelRequestCancelsWatchedTaskAndMarksCancelled() async throws {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun(
            ledger: ledger, kind: .download, remote: "PVE3",
            source: "PVE3:docs/report.pdf", destination: "/Finder/report.pdf"
        )
        let progress = Progress(totalUnitCount: 100)
        let task = Task<Void, Never> {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        run.watch(progress: progress, task: task)
        ledger.requestCancel(id: run.id)

        let deadline = Date().addingTimeInterval(2)
        while !task.isCancelled, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(task.isCancelled)

        run.finish(error: CancellationError(), taskCancelled: task.isCancelled)
        #expect(ledger.record(id: run.id)?.state == .cancelled)
        #expect(!ledger.isCancelRequested(id: run.id))
    }

    @Test func downloadCancellationIsScopedAndDoesNotSlide() {
        let cancellations = FinderDownloadCancellations()
        let start = ContinuousClock.now
        let source = "Drive:docs/report.pdf"
        cancellations.record(source: source, now: start)
        func declines(_ item: String, after delay: Duration) -> Bool {
            cancellations.shouldDecline(source: item, isSystemRequest: true, isFileViewerRequest: false,
                                        now: start + delay)
        }
        #expect(declines(source, after: .milliseconds(12)))
        #expect(!declines("Box:docs/report.pdf", after: .zero))
        #expect(!declines("Drive:report.pdf", after: .zero))
        #expect(!cancellations.shouldDecline(source: source, isSystemRequest: false,
                                             isFileViewerRequest: false, now: start))
        #expect(!cancellations.shouldDecline(source: source, isSystemRequest: true,
                                             isFileViewerRequest: true, now: start))
        #expect(declines(source, after: .seconds(1)))
        #expect(!declines(source, after: .seconds(2)))
    }

    @Test func onlyNimbusCancelledDownloadsSuppressImmediateReplay() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cancellations = FinderDownloadCancellations()
        func declined() -> Bool {
            cancellations.shouldDecline(source: "Drive:a", isSystemRequest: true, isFileViewerRequest: false)
        }
        let run = FinderTransferRun.download(ledger: ledger, remote: "Drive", path: "a")
        run.rememberCancelledDownload(in: cancellations)
        #expect(!declined())
        ledger.requestCancel(id: run.id)
        run.rememberCancelledDownload(in: cancellations)
        run.finish(error: CancellationError(), taskCancelled: true)
        #expect(declined())
        #expect(!ledger.isCancelRequested(id: run.id))
    }

    @MainActor @Test func completedMetricCountsSuccessesInScopeOnly() {
        func row(_ status: TransferStatus, _ remote: String, _ origin: TransferOrigin = .finder) -> Transfer {
            Transfer(jobID: nil, operation: origin == .manual ? .copy : .download,
                     srcFs: "\(remote):report.pdf", dstFs: "/Finder/report.pdf",
                     startedAt: Date(), status: status, origin: origin, nimbusUUID: UUID())
        }
        let rows = [row(.cancelled, "Drive"), row(.failed("offline"), "Drive"),
                    row(.active, "Drive"), row(.completed, "Drive"), row(.completed, "Drive2"),
                    row(.completed, "Drive", .manual)]
        #expect(TransferFilter.all.successfulCount(in: rows, remote: nil) == 3)
        #expect(TransferFilter.all.successfulCount(in: rows, remote: "Drive") == 2)
        #expect(TransferFilter.manualCopies.successfulCount(in: rows, remote: "Drive") == 1)
        #expect(TransferFilter.backups.successfulCount(in: rows, remote: "Drive") == 0)
    }

    @Test func discardRemovesRecordAndCancelMarker() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun(
            ledger: ledger, kind: .createFolder, remote: "PVE3",
            source: "/Finder/Empty", destination: "PVE3:Empty"
        )
        ledger.requestCancel(id: run.id)
        run.discard()
        #expect(ledger.load().isEmpty)
        #expect(!ledger.isCancelRequested(id: run.id))
    }

    @Test func excludedFromSyncDiscardsRecord() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun(
            ledger: ledger, kind: .upload, remote: "PVE3",
            source: "/Finder/.DS_Store", destination: "PVE3:.DS_Store"
        )
        run.finishReporting(error: NSFileProviderError(.excludedFromSync), taskCancelled: false)
        #expect(ledger.load().isEmpty)
    }

    @Test func providerErrorStoresReadableText() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun.delete(ledger: ledger, remote: "PVE3", path: "docs/report.pdf")
        run.finishReporting(error: NSFileProviderError(.deletionRejected), taskCancelled: false)
        #expect(ledger.record(id: run.id)?.state == .failed("The cloud refused to delete this item"))
    }

    @Test func cancelMarkerAloneDoesNotOverrideSuccess() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun.upload(ledger: ledger, remote: "PVE3", name: "report.pdf", path: "docs/report.pdf")
        ledger.requestCancel(id: run.id)
        run.finish(error: nil, taskCancelled: false)
        #expect(ledger.record(id: run.id)?.state == .completed)
        #expect(!ledger.isCancelRequested(id: run.id))
    }

    @Test func failedRunStoresUserFacingText() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun(
            ledger: ledger, kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf"
        )
        run.finish(error: RcloneError.requestFailed(status: 500, message: "boom"), taskCancelled: false)
        #expect(ledger.record(id: run.id)?.state == .failed("Request failed (500): boom"))
    }

    @Test func reportingUsesRawErrorTextAndMappedExclusion() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let failed = FinderTransferRun(
            ledger: ledger, kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf"
        )
        failed.finishReporting(
            error: RcloneError.requestFailed(status: 500, message: "boom"),
            providerError: NSFileProviderError(.serverUnreachable),
            taskCancelled: false
        )
        #expect(ledger.record(id: failed.id)?.state == .failed("Request failed (500): boom"))

        let excluded = FinderTransferRun(
            ledger: ledger, kind: .upload, remote: "PVE3",
            source: "/Finder/root", destination: "PVE3:root"
        )
        excluded.finishReporting(
            error: DomainFSRefusal.fixedTopLevel,
            providerError: NSFileProviderError(.excludedFromSync),
            taskCancelled: false
        )
        #expect(ledger.record(id: excluded.id) == nil)
    }

    /// What the extension records about rclone's check of an upload (#396).
    @Test func uploadCheckFollowsTheLastUploadAndTheOutcome() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        func check(_ body: (FinderTransferRun) -> Void) -> FinderTransferLedgerRecord.UploadCheck? {
            let run = FinderTransferRun.upload(ledger: ledger, remote: "Drive", name: "a.mov", path: "a.mov")
            body(run)
            return ledger.record(id: run.id)?.uploadCheck
        }
        func failure(_ message: String) -> RcloneError { .requestFailed(status: 500, message: message) }

        #expect(check { $0.uploaded(copiedTo: "Drive:"); $0.finish(error: nil, taskCancelled: false) }
            == .copied(toFs: "Drive:"))
        // Sent over the HTTP API, also after an earlier direct copy.
        #expect(check { $0.uploaded(copiedTo: nil); $0.finish(error: nil, taskCancelled: false) } == nil)
        #expect(check {
            $0.uploaded(copiedTo: "Drive:")
            $0.uploaded(copiedTo: nil)
            $0.finish(error: nil, taskCancelled: false)
        } == nil)
        // Copied, but the operation failed afterwards.
        #expect(check { $0.uploaded(copiedTo: "Drive:"); $0.finish(error: failure("boom"), taskCancelled: false) } == nil)
        #expect(check { $0.finish(error: failure("corrupted on transfer: md5 hashes differ"), taskCancelled: false) }
            == .hashesDiffer)
        #expect(check { $0.finish(error: failure("corrupted on transfer: sizes differ 10 vs 12"), taskCancelled: false) } == nil)
        #expect(check { $0.finish(error: failure("md5 hashes differ"), taskCancelled: true) } == nil)
    }

    @Test func recordWithoutUploadCheckDecodes() throws {
        var record = FinderTransferLedgerRecord(
            kind: .upload, remote: "Drive", source: "/Finder/a.mov", destination: "Drive:a.mov"
        )
        record.uploadCheck = .copied(toFs: "Drive:")
        let data = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(FinderTransferLedgerRecord.self, from: data) == record)

        var old = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "uploadCheck")
        let oldData = try JSONSerialization.data(withJSONObject: old)
        #expect(try JSONDecoder().decode(FinderTransferLedgerRecord.self, from: oldData).uploadCheck == nil)
    }

    @Test func watchAfterFinishDoesNotCancelTask() {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let run = FinderTransferRun(
            ledger: ledger, kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf"
        )
        run.finish(error: nil, taskCancelled: false)
        let task = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(5))
        }
        defer { task.cancel() }
        run.watch(progress: Progress(totalUnitCount: 10), task: task)
        #expect(!task.isCancelled)
    }

    @Test func corruptRecordFileIsIgnored() throws {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let records = directory.appendingPathComponent("records", isDirectory: true)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: records.appendingPathComponent("\(UUID().uuidString).json"))
        let valid = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3", source: "/Finder/a", destination: "PVE3:a"
        )
        ledger.save(valid)
        #expect(ledger.load() == [valid])
    }
}

@Suite("Finder transfers in TransferStore")
@MainActor
struct FinderTransferStoreTests {
    private func temporaryLedger() -> (FinderTransferLedger, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nimbus-finder-store-\(UUID().uuidString)", isDirectory: true)
        return (FinderTransferLedger(directory: directory), directory)
    }

    private func completedRecord(remote: String = "PVE3") -> FinderTransferLedgerRecord {
        var record = FinderTransferLedgerRecord(
            kind: .download, remote: remote,
            source: "\(remote):docs/report.pdf", destination: "/Finder/report.pdf"
        )
        record.state = .completed
        record.completedAt = Date()
        record.progress = 1
        record.updatedAt = Date()
        return record
    }

    @Test func mergesActiveAndCompletedRecordsIntoTransfersAndHistory() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let active = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf"
        )
        let done = completedRecord()
        ledger.save(active)
        ledger.save(done)

        let history = InMemoryTransferHistory()
        let store = TransferStore(history: history, retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers()

        #expect(store.transfers.count == 2)
        #expect(store.activeTransfers.map(\.id) == [active.id])
        #expect(store.completedTransfers.map(\.id) == [done.id])
        let upload = store.transfers.first { $0.id == active.id }
        #expect(upload?.operation == .upload)
        #expect(upload?.origin == .finder)
        #expect(upload?.involves(remote: "PVE3") == true)
        #expect(upload?.involves(remote: "PV") == false)
        #expect(upload?.showableDestination == nil)
        #expect(upload?.retryRequest == nil)

        let saved = await history.saved
        #expect(saved.last?.contains { $0.id == done.id } == true)
    }

    private func uploadedRecord(copiedTo fs: String? = "Drive:") -> FinderTransferLedgerRecord {
        var record = FinderTransferLedgerRecord(
            kind: .upload, remote: "Drive", source: "/Finder/a.mov", destination: "Drive:a.mov"
        )
        record.state = .completed
        record.completedAt = Date()
        record.progress = 1
        record.uploadCheck = fs.map { .copied(toFs: $0) }
        return record
    }

    /// Finder uploads say which check they got, like Nimbus's own (#396).
    @Test func finishedUploadShowsTheCheckRcloneRan() async {
        let cases: [(cloud: [String]?, copiedTo: String?, expected: TransferVerification?)] = [
            (["md5"], "Drive:", .verified(hash: "md5")),
            ([], "Drive:", .sizeOnly),
            (nil, "Drive:", nil),
            (["md5"], nil, nil),
        ]
        for item in cases {
            let (ledger, directory) = temporaryLedger()
            defer { try? FileManager.default.removeItem(at: directory) }
            let record = uploadedRecord(copiedTo: item.copiedTo)
            ledger.save(record)
            let history = InMemoryTransferHistory()
            let store = TransferStore(history: history, retention: .forever, finderLedger: ledger)
            await store.syncFinderTransfers { fs in fs == "Drive:" ? item.cloud : ["sha1", "md5"] }

            #expect(store.transfers.first?.verification == item.expected)
            #expect(await history.saved.last?.first?.verification == item.expected)
            #expect(ledger.load().isEmpty)
        }
    }

    @Test func uploadFinishedBeforeTheDaemonGetsItsCheckLater() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = uploadedRecord()
        ledger.save(record)
        let history = InMemoryTransferHistory()
        let store = TransferStore(history: history, retention: .forever, finderLedger: ledger)

        await store.syncFinderTransfers()
        #expect(store.completedTransfers.map(\.id) == [record.id])
        #expect(store.transfers.first?.verification == nil)
        #expect(ledger.load().map(\.id) == [record.id])

        await store.syncFinderTransfers { _ in ["md5"] }
        #expect(store.transfers.map(\.verification) == [.verified(hash: "md5")])
        #expect(await history.saved.last?.first?.verification == .verified(hash: "md5"))
        #expect(ledger.load().isEmpty)
    }

    @Test func uploadFinishingDuringALookupIsCheckedToo() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        ledger.save(uploadedRecord())
        let late = uploadedRecord(copiedTo: "Box:")
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers { fs in
            if fs == "Drive:" { ledger.save(late) }
            return fs == "Box:" ? ["sha1"] : ["md5", "sha1"]
        }
        #expect(store.transfers.count == 2)
        #expect(store.transfers.first { $0.id == late.id }?.verification == .verified(hash: "sha1"))
    }

    @Test func uploadWithDifferingHashesIsAMismatch() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let run = FinderTransferRun.upload(ledger: ledger, remote: "Drive", name: "a.mov", path: "a.mov")
        run.finish(error: RcloneError.requestFailed(status: 500, message: "corrupted on transfer: md5 hashes differ"),
                   taskCancelled: false)
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers()
        #expect(store.transfers.first?.verification == .mismatch)
        #expect(ledger.load().isEmpty)
    }

    @Test func collisionUpdatesActiveRowAndSavedHistory() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = InMemoryTransferHistory()
        let store = TransferStore(history: history, retention: .forever, finderLedger: ledger)
        let run = FinderTransferRun.upload(ledger: ledger, remote: "Drive", name: "a.pdf", path: "a.pdf")
        await store.syncFinderTransfers()
        run.resolveDestination(path: "a 2.pdf")
        await store.syncFinderTransfers()
        #expect(store.activeTransfers.first?.dstFs == "Drive:a 2.pdf")
        run.resolveDestination(path: "a conflict.pdf")
        run.finish(error: nil, taskCancelled: false)
        await store.syncFinderTransfers()
        #expect(await history.saved.last?.first?.destination == "Drive:a conflict.pdf")
    }

    @Test func untilQuitConsumesOnlyFinishedRecords() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .untilQuit, finderLedger: ledger)
        let run = FinderTransferRun.download(ledger: ledger, remote: "Drive", path: "file")
        let done = completedRecord()
        ledger.save(done)
        await store.syncFinderTransfers()
        #expect(ledger.load().map(\.id) == [run.id])
        await store.syncFinderTransfers()
        #expect(store.completedTransfers.map(\.id) == [done.id])
    }

    @Test func failedHistoryWriteKeepsInboxUntilRetry() async {
        actor FailOnce: TransferHistoryPersisting {
            var failed = false
            func load() async throws -> [TransferRecord] { [] }
            func quarantineCorruptFile() async {}
            func save(_ records: [TransferRecord]) async throws {
                if !failed {
                    failed = true
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        }
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TransferStore(history: FailOnce(), retention: .forever, finderLedger: ledger)
        let done = completedRecord()
        ledger.save(done)
        await store.syncFinderTransfers()
        #expect(ledger.record(id: done.id) != nil)
        await store.syncFinderTransfers()
        #expect(ledger.load().isEmpty)
        #expect(store.completedTransfers.count == 1)
    }

    @Test func progressUpdatesAndCancelRequestReachLedger() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        var record = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf"
        )
        ledger.save(record)
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers()
        #expect(store.transfers.first?.progress == 0)

        record.progress = 0.5
        record.updatedAt = Date()
        ledger.save(record)
        await store.syncFinderTransfers()
        #expect(store.transfers.first?.progress == 0.5)

        await store.cancel(id: record.id)
        #expect(ledger.isCancelRequested(id: record.id))
    }

    @Test func staleActiveRecordBecomesFailed() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let old = Date().addingTimeInterval(-120)
        var record = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf",
            startedAt: old
        )
        record.updatedAt = old
        ledger.save(record)

        let store = TransferStore(history: InMemoryTransferHistory(), retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers(now: Date())

        let transfer = store.transfers.first
        if case .failed(let message) = transfer?.status {
            #expect(message == TransferStore.lostRunMessage)
        } else {
            Issue.record("Expected a failed transfer for a stale ledger record")
        }
        // Stale is only an app-side view; the ledger keeps the active record
        // so a late extension finish can still win.
        #expect(ledger.record(id: record.id)?.state == .active)

        record.state = .completed
        record.completedAt = Date()
        record.progress = 1
        ledger.save(record)
        await store.syncFinderTransfers()
        if case .completed? = store.transfers.first?.status {
        } else {
            Issue.record("Expected the late terminal record to win over the stale failure")
        }
    }

    @Test func discardedRecordRemovesActiveRow() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let record = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3",
            source: "/Finder/.DS_Store", destination: "PVE3:.DS_Store"
        )
        ledger.save(record)
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers()
        #expect(store.activeTransfers.map(\.id) == [record.id])

        ledger.remove(ids: [record.id])
        await store.syncFinderTransfers()
        #expect(store.transfers.isEmpty)
    }

    @Test func deadActiveRecordIsNotResurrectedAfterAgeOut() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let old = Date().addingTimeInterval(-8 * 86_400)
        var record = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf",
            startedAt: old
        )
        record.updatedAt = old
        ledger.save(record)

        let store = TransferStore(history: InMemoryTransferHistory(), retention: .sevenDays, finderLedger: ledger)
        await store.syncFinderTransfers()
        #expect(store.transfers.isEmpty)
        #expect(ledger.load().isEmpty)

        await store.syncFinderTransfers()
        #expect(store.transfers.isEmpty)
    }

    @Test func untilQuitDropsStaleActiveRecordFromPreviousSession() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let old = Date().addingTimeInterval(-120)
        var record = FinderTransferLedgerRecord(
            kind: .upload, remote: "PVE3",
            source: "/Finder/report.pdf", destination: "PVE3:docs/report.pdf",
            startedAt: old
        )
        record.updatedAt = old
        ledger.save(record)

        let store = TransferStore(history: InMemoryTransferHistory(), retention: .untilQuit, finderLedger: ledger)
        await store.restoreHistory(retention: .untilQuit)
        #expect(store.transfers.isEmpty)
        #expect(ledger.load().isEmpty)
    }

    @Test func clearCompletedAndUntilQuitRemoveLedgerRecords() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let record = completedRecord()
        ledger.save(record)
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers()
        await store.clearCompleted()
        #expect(store.transfers.isEmpty)
        #expect(ledger.load().isEmpty)

        let old = completedRecord()
        ledger.save(old)
        let untilQuit = TransferStore(
            history: InMemoryTransferHistory(), retention: .untilQuit, finderLedger: ledger
        )
        await untilQuit.restoreHistory(retention: .untilQuit)
        #expect(untilQuit.transfers.isEmpty)
        #expect(ledger.load().isEmpty)
    }

    @Test func removingOneRowRemovesItsLedgerRecord() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let kept = completedRecord()
        let removed = completedRecord()
        ledger.save(kept)
        ledger.save(removed)
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .forever, finderLedger: ledger)
        await store.syncFinderTransfers()
        await store.remove(id: removed.id)
        #expect(ledger.load().isEmpty)
        #expect(store.transfers.map(\.id) == [kept.id])
    }

    @Test func retentionPrunesFinishedLedgerRecordsByAge() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        var monthOld = completedRecord()
        monthOld.completedAt = Date().addingTimeInterval(-31 * 86_400)
        var weekOld = completedRecord()
        weekOld.completedAt = Date().addingTimeInterval(-8 * 86_400)
        let fresh = completedRecord()
        for record in [monthOld, weekOld, fresh] { ledger.save(record) }

        let store = TransferStore(history: InMemoryTransferHistory(), retention: .thirtyDays, finderLedger: ledger)
        await store.applyRetention(.thirtyDays)
        #expect(Set(ledger.load().map(\.id)) == [weekOld.id, fresh.id])

        await store.applyRetention(.sevenDays)
        #expect(Set(ledger.load().map(\.id)) == [fresh.id])
    }

    @Test func unmergedFinishedRecordSurvivesPersist() async {
        let (ledger, directory) = temporaryLedger()
        defer { try? FileManager.default.removeItem(at: directory) }

        let done = completedRecord()
        ledger.save(done)
        let store = TransferStore(history: InMemoryTransferHistory(), retention: .sevenDays, finderLedger: ledger)
        await store.applyRetention(.sevenDays)
        #expect(Set(ledger.load().map(\.id)) == [done.id])

        await store.syncFinderTransfers()
        #expect(store.transfers.map(\.id) == [done.id])
    }
}
