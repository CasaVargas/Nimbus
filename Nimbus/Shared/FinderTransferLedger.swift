import FileProvider
import Foundation
import os

/// One cloud operation the File Provider extension ran for a Finder location.
/// Stored as a JSON file in the app group so the app can show Finder transfers
/// in the Transfers list, a cloud's Transfers tab and the persisted history.
struct FinderTransferLedgerRecord: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case upload
        case download
        case delete
        case rename
        case createFolder
    }

    enum State: Codable, Equatable, Sendable {
        case active
        case completed
        case failed(String)
        case cancelled
    }

    /// What is known about rclone's own check of an upload (#396).
    enum UploadCheck: Codable, Equatable, Sendable {
        /// rclone copied the file to this fs itself, and so compared the two
        /// sides. Which check that was depends on the hash types they share.
        case copied(toFs: String)
        /// The upload failed because the checksums didn't match.
        case hashesDiffer
    }

    let id: UUID
    let kind: Kind
    let remote: String
    /// Display fs strings. The remote side is `"<remote>:<path>"`; a local
    /// Finder side is `"/Finder/<name>"` (never a temporary staging path).
    let source: String
    var destination: String
    let startedAt: Date
    var updatedAt: Date
    var completedAt: Date?
    var state: State
    var progress: Double
    /// nil when unknown: not an upload, sent over the HTTP API, or written by
    /// a version of the extension that didn't record it.
    var uploadCheck: UploadCheck?

    init(
        id: UUID = UUID(),
        kind: Kind,
        remote: String,
        source: String,
        destination: String,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.remote = remote
        self.source = source
        self.destination = destination
        self.startedAt = startedAt
        self.updatedAt = startedAt
        self.completedAt = nil
        self.state = .active
        self.progress = 0
    }
}

/// File-backed transfer ledger shared by the app and its File Provider
/// extension through the app group container.
struct FinderTransferLedger: Sendable {
    let directory: URL?

    init(directory: URL?) {
        self.directory = directory
    }

    static let live = FinderTransferLedger(
        directory: AppGroup.containerURL?.appendingPathComponent("FinderTransfers", isDirectory: true)
    )

    private var recordsDirectory: URL? {
        directory?.appendingPathComponent("records", isDirectory: true)
    }

    private var cancelDirectory: URL? {
        directory?.appendingPathComponent("cancel", isDirectory: true)
    }

    private func recordURL(_ id: UUID) -> URL? {
        recordsDirectory?.appendingPathComponent("\(id.uuidString).json")
    }

    private func cancelURL(_ id: UUID) -> URL? {
        cancelDirectory?.appendingPathComponent(id.uuidString)
    }

    // MARK: Records

    /// Reads all records. Returns nil when the records directory itself
    /// cannot be listed (a transient read failure must not look like an
    /// empty ledger); a missing directory is an empty ledger, and an
    /// unreadable or corrupt record file is skipped.
    func loadResult() -> [FinderTransferLedgerRecord]? {
        guard let recordsDirectory else { return [] }
        guard FileManager.default.fileExists(atPath: recordsDirectory.path) else { return [] }
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: recordsDirectory, includingPropertiesForKeys: nil
        ) else { return nil }
        let decoder = JSONDecoder()
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(FinderTransferLedgerRecord.self, from: data)
            }
            .sorted { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }
    }

    func load() -> [FinderTransferLedgerRecord] {
        loadResult() ?? []
    }

    func record(id: UUID) -> FinderTransferLedgerRecord? {
        guard let url = recordURL(id), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FinderTransferLedgerRecord.self, from: data)
    }

    func save(_ record: FinderTransferLedgerRecord) {
        guard let recordsDirectory, let url = recordURL(record.id) else { return }
        do {
            try FileManager.default.createDirectory(at: recordsDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(record)
            try data.write(to: url, options: .atomic)
        } catch {
            // The ledger is best effort; a failed write must not fail the
            // Finder operation itself.
        }
    }

    func remove(ids: Set<UUID>) {
        for id in ids {
            if let url = recordURL(id) {
                try? FileManager.default.removeItem(at: url)
            }
            clearCancel(id: id)
        }
    }

    /// Removes finished records that ended before `cutoff`.
    func removeFinished(olderThan cutoff: Date) {
        for record in load() where record.state != .active {
            let ended = record.completedAt ?? record.updatedAt
            if ended < cutoff { remove(ids: [record.id]) }
        }
    }

    /// Removes active records whose last heartbeat is before `cutoff`.
    func removeStaleActive(olderThan cutoff: Date) {
        for record in load() where record.state == .active && record.updatedAt < cutoff {
            remove(ids: [record.id])
        }
    }

    func removeAllFinished() {
        let finished = load().filter { $0.state != .active }.map(\.id)
        remove(ids: Set(finished))
    }

    // MARK: Cancel requests

    func requestCancel(id: UUID) {
        guard let cancelDirectory, let url = cancelURL(id) else { return }
        do {
            try FileManager.default.createDirectory(at: cancelDirectory, withIntermediateDirectories: true)
            try Data().write(to: url, options: .atomic)
        } catch {
            // Best effort, like saving a record.
        }
    }

    func isCancelRequested(id: UUID) -> Bool {
        guard let url = cancelURL(id) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func clearCancel(id: UUID) {
        guard let url = cancelURL(id) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Finder can immediately reissue Download Now after Nimbus cancels a fetch.
/// Cover that burst only. A replay must never extend the cancellation window.
final class FinderDownloadCancellations: Sendable {
    private let deadlines = OSAllocatedUnfairLock(initialState: [String: ContinuousClock.Instant]())

    func record(source: String, now: ContinuousClock.Instant = .now) {
        deadlines.withLock { entries in
            entries = entries.filter { $0.value > now }
            entries[source] = now.advanced(by: .seconds(2))
        }
    }

    func shouldDecline(
        source: String, isSystemRequest: Bool, isFileViewerRequest: Bool,
        now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard isSystemRequest, !isFileViewerRequest else { return false }
        return deadlines.withLock { entries in
            guard let deadline = entries[source] else { return false }
            if now < deadline { return true }
            entries[source] = nil
            return false
        }
    }
}

/// Wraps one running File Provider operation, keeping its ledger record alive
/// and honouring cancellation requested in the Nimbus app.
final class FinderTransferRun: @unchecked Sendable {
    /// `Progress` is not Sendable, but the watcher only reads its counters,
    /// which Foundation updates under the progress object's own lock.
    private final class ProgressBox: @unchecked Sendable {
        let progress: Progress
        init(_ progress: Progress) { self.progress = progress }
    }

    private let lock = NSLock()
    private let ledger: FinderTransferLedger
    private var record: FinderTransferLedgerRecord
    private var watcher: Task<Void, Never>?
    private var finished = false

    init(
        ledger: FinderTransferLedger = .live,
        kind: FinderTransferLedgerRecord.Kind,
        remote: String,
        source: String,
        destination: String,
        id: UUID = UUID()
    ) {
        self.ledger = ledger
        let record = FinderTransferLedgerRecord(
            id: id, kind: kind, remote: remote, source: source, destination: destination
        )
        self.record = record
        ledger.save(record)
    }

    private static func finderPath(_ name: String) -> String { "/Finder/\(name)" }

    static func upload(ledger: FinderTransferLedger = .live, remote: String, name: String, path: String) -> FinderTransferRun {
        FinderTransferRun(
            ledger: ledger, kind: .upload, remote: remote,
            source: finderPath(name), destination: "\(remote):\(path)"
        )
    }

    static func createFolder(ledger: FinderTransferLedger = .live, remote: String, name: String, path: String) -> FinderTransferRun {
        FinderTransferRun(
            ledger: ledger, kind: .createFolder, remote: remote,
            source: finderPath(name), destination: "\(remote):\(path)"
        )
    }

    static func download(ledger: FinderTransferLedger = .live, remote: String, path: String) -> FinderTransferRun {
        FinderTransferRun(
            ledger: ledger, kind: .download, remote: remote,
            source: "\(remote):\(path)",
            destination: finderPath((path as NSString).lastPathComponent)
        )
    }

    static func delete(ledger: FinderTransferLedger = .live, remote: String, path: String) -> FinderTransferRun {
        FinderTransferRun(
            ledger: ledger, kind: .delete, remote: remote,
            source: "\(remote):\(path)",
            destination: finderPath((path as NSString).lastPathComponent)
        )
    }

    static func rename(ledger: FinderTransferLedger = .live, remote: String, from: String, to: String) -> FinderTransferRun {
        FinderTransferRun(
            ledger: ledger, kind: .rename, remote: remote,
            source: "\(remote):\(from)", destination: "\(remote):\(to)"
        )
    }

    var id: UUID {
        lock.lock()
        defer { lock.unlock() }
        return record.id
    }

    /// Starts watching the operation's `Progress` and the cancel marker. The
    /// watcher updates progress/heartbeat in the ledger and cancels `task`
    /// when Nimbus asked to stop the transfer.
    func watch(progress: Progress, task: Task<Void, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        lock.unlock()

        let box = ProgressBox(progress)
        let watcher = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                switch self.tick(progress: box.progress) {
                case .keepGoing:
                    continue
                case .stop:
                    return
                case .cancelTask:
                    task.cancel()
                    return
                }
            }
        }

        lock.lock()
        if finished {
            lock.unlock()
            watcher.cancel()
        } else {
            self.watcher = watcher
            lock.unlock()
        }
    }

    private enum TickResult {
        case keepGoing
        case stop
        case cancelTask
    }

    /// Checks progress, heartbeat and the cancel marker.
    private func tick(progress: Progress) -> TickResult {
        lock.lock()
        defer { lock.unlock() }
        if finished { return .stop }
        let now = Date()
        var changed = false
        let total = progress.totalUnitCount
        let done = progress.completedUnitCount
        if total > 1 {
            let fraction = max(0, min(1, Double(done) / Double(total)))
            if fraction > record.progress + 0.005 {
                record.progress = fraction
                changed = true
            }
        }
        if now.timeIntervalSince(record.updatedAt) >= 5 {
            record.updatedAt = now
            changed = true
        }
        if changed { ledger.save(record) }
        return ledger.isCancelRequested(id: record.id) ? .cancelTask : .keepGoing
    }

    /// Finder may keep the original identifier when we upload a conflict copy.
    func resolveDestination(path: String) {
        lock.lock()
        defer { lock.unlock() }
        let destination = "\(record.remote):\(path)"
        guard !finished, record.destination != destination else { return }
        record.destination = destination
        record.updatedAt = Date()
        ledger.save(record)
    }

    /// The latest upload of this operation went through: `fs` is where rclone
    /// copied the file, or nil when rclone can't be said to have checked it.
    /// Saved with the outcome by `finish`.
    func uploaded(copiedTo fs: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        record.uploadCheck = fs.map { .copied(toFs: $0) }
    }

    /// Check the marker before finish clears it. Finder's own cancellation
    /// must not interfere with a new download requested by the system.
    func rememberCancelledDownload(in cancellations: FinderDownloadCancellations) {
        lock.lock()
        defer { lock.unlock() }
        guard record.kind == .download, ledger.isCancelRequested(id: record.id) else { return }
        cancellations.record(source: record.source)
    }

    func finish(error: (any Error)?, taskCancelled: Bool) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let watcher = self.watcher
        self.watcher = nil
        let cancelRequested = ledger.isCancelRequested(id: record.id)
        let now = Date()
        if let error {
            record.uploadCheck = nil
            // A cancel marker that lands just as the operation succeeds must
            // not turn a finished cloud change into "Cancelled".
            if cancelRequested || taskCancelled {
                record.state = .cancelled
            } else {
                record.state = .failed(UserFacingError.text(error))
                if record.kind == .upload, ErrorSignals.isHashMismatch(ErrorSignals.rcloneText(error)) {
                    record.uploadCheck = .hashesDiffer
                }
            }
            record.completedAt = now
        } else {
            record.state = .completed
            record.completedAt = now
            record.progress = 1
        }
        record.updatedAt = now
        ledger.save(record)
        ledger.clearCancel(id: record.id)
        lock.unlock()
        watcher?.cancel()
    }

    /// Finishes from a File Provider completion handler. `error` is the raw
    /// operation error whose text the app shows; `providerError` is the error
    /// handed to the system, checked for `.excludedFromSync`. Operations the
    /// system excluded from sync (Mac junk, fixed top-level refusals) had
    /// nothing to transfer, so their record is discarded instead of failed.
    func finishReporting(error: (any Error)?, providerError: (any Error)? = nil, taskCancelled: Bool) {
        let systemError = providerError ?? error
        if let provider = systemError as? NSFileProviderError, provider.code == .excludedFromSync {
            discard()
            return
        }
        finish(error: error, taskCancelled: taskCancelled)
    }

    /// Drops the record for an operation that turned out to have nothing to
    /// transfer (for example Mac junk excluded from sync).
    func discard() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let watcher = self.watcher
        self.watcher = nil
        let id = record.id
        ledger.remove(ids: [id])
        lock.unlock()
        watcher?.cancel()
    }
}
