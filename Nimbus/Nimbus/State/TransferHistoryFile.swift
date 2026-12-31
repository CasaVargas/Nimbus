import Foundation

enum TransferOutcome: Codable, Equatable, Sendable {
    case completed
    case failed(String)
    case cancelled
}

struct TransferRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    /// rclone's ephemeral job identifier. Restored records keep it for display
    /// parity, but only active rows may use it for RC calls.
    let jobID: Int?
    let operation: TransferOperation
    let source: String
    let destination: String
    let startedAt: Date
    let completedAt: Date
    let outcome: TransferOutcome
    let origin: TransferOrigin
    /// Backup runs only (history file version 2).
    var backupID: UUID? = nil
    var title: String? = nil
    var summary: BackupRunSummary? = nil
    /// Which check rclone ran (#75). Optional and additive, so it needs no
    /// version bump: older builds ignore the key.
    var verification: TransferVerification? = nil
}

protocol TransferHistoryPersisting: Sendable {
    func load() async throws -> [TransferRecord]
    func save(_ records: [TransferRecord]) async throws
    func quarantineCorruptFile() async
}

/// Owns the only save path. If an older disk write suspends, later terminal
/// updates replace its pending snapshot and are written immediately after it.
actor TransferHistoryWriter {
    private let history: any TransferHistoryPersisting
    private var latestSnapshot: [TransferRecord] = []
    private var isWriting = false

    init(history: any TransferHistoryPersisting) {
        self.history = history
    }

    /// A queued snapshot is not durable yet. Its caller must keep any inbox files.
    func save(_ records: [TransferRecord]) async throws -> Bool {
        latestSnapshot = records
        guard !isWriting else { return false }

        isWriting = true
        defer { isWriting = false }

        while true {
            let snapshot = latestSnapshot
            do {
                try await history.save(snapshot)
            } catch {
                guard snapshot != latestSnapshot else { throw error }
                continue
            }
            guard snapshot != latestSnapshot else { return snapshot == records }
        }
    }
}

enum TransferHistoryFileError: Error {
    case corrupt
    case unsupportedVersion(Int)
}

struct TransferHistoryFile: TransferHistoryPersisting {
    private struct Document: Codable {
        let version: Int
        let records: [TransferRecord]
    }

    private struct VersionEnvelope: Decodable {
        let version: Int
    }

    /// Version 2 adds the backup fields and the `.backup` origin. Version 3
    /// adds the Finder origin and its operation cases (upload, download,
    /// delete, rename, createFolder). Version 4 adds the restic origin. A file with nothing new in it keeps the
    /// lowest version that can represent it, so older builds keep reading it.
    private static let readableVersions: Set<Int> = [1, 2, 3, 4]
    private let url: URL

    init(url: URL = Self.defaultURL()) {
        self.url = url
    }

    func load() async throws -> [TransferRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        let envelope: VersionEnvelope
        do {
            envelope = try decoder.decode(VersionEnvelope.self, from: data)
        } catch {
            throw TransferHistoryFileError.corrupt
        }

        guard Self.readableVersions.contains(envelope.version) else {
            throw TransferHistoryFileError.unsupportedVersion(envelope.version)
        }

        do {
            return try decoder.decode(Document.self, from: data).records
        } catch {
            throw TransferHistoryFileError.corrupt
        }
    }

    func save(_ records: [TransferRecord]) async throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let version = Self.schemaVersion(for: records)
        let data = try encoder.encode(Document(version: version, records: records))
        try data.write(to: url, options: .atomic)
    }

    func quarantineCorruptFile() async {
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        let quarantined = url.deletingPathExtension()
            .appendingPathExtension("corrupt-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: url, to: quarantined)
        } catch {
            // Leave the original untouched; the next launch can retry.
        }
    }

    private static func schemaVersion(for records: [TransferRecord]) -> Int {
        if records.contains(where: { $0.origin == .restic }) { return 4 }
        let hasFinder = records.contains { record in
            if record.origin == .finder { return true }
            switch record.operation {
            case .upload, .download, .delete, .rename, .createFolder: return true
            case .copy, .sync, .move: return false
            }
        }
        if hasFinder { return 3 }
        return records.contains { $0.backupID != nil || $0.origin == .backup } ? 2 : 1
    }

    /// The user's own history, or a fresh temporary file in a process that only
    /// hosts tests or previews: those share the Mac with the installed app.
    static func defaultURL(context: LaunchContext = .current) -> URL {
        guard context.managesSystemProcesses else {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("Nimbus-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
                .appendingPathComponent("transfer-history-\(UUID().uuidString).json")
        }
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        return applicationSupport
            .appendingPathComponent("Nimbus", isDirectory: true)
            .appendingPathComponent("transfer-history-v1.json")
    }
}

enum TransferHistoryPolicy {
    static func prune(
        _ records: [TransferRecord],
        retention: TransferHistoryRetention,
        now: Date = Date()
    ) -> [TransferRecord] {
        let maximumAge: TimeInterval?
        switch retention {
        case .sevenDays:
            maximumAge = 7 * 86_400
        case .thirtyDays:
            maximumAge = 30 * 86_400
        case .forever, .untilQuit:
            maximumAge = nil
        }

        guard let maximumAge else { return records }
        let cutoff = now.addingTimeInterval(-maximumAge)
        return records.filter { $0.completedAt >= cutoff }
    }
}
