import Foundation
import UserNotifications
import os

enum NotificationAuthorizationStatus: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
}

struct TransferNotificationRequest: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    /// Set for backup notifications, so a click can open that backup.
    var backupID: UUID? = nil

    static let backupIDKey = "backupID"

    var userInfo: [String: String] {
        backupID.map { [Self.backupIDKey: $0.uuidString] } ?? [:]
    }

    static func backupID(fromUserInfo userInfo: [AnyHashable: Any]) -> UUID? {
        (userInfo[backupIDKey] as? String).flatMap(UUID.init(uuidString:))
    }
}

protocol TransferNotificationCenter: Sendable {
    func authorizationStatus() async -> NotificationAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func add(_ request: TransferNotificationRequest) async throws
}

protocol TransferNotifying: Sendable {
    func authorizationStatus() async -> NotificationAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func deliver(_ record: TransferRecord, mode: TransferNotificationMode) async
}

struct TransferNotificationService: TransferNotifying, Sendable {
    private let center: any TransferNotificationCenter
    private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "transfer-notifications")

    init(center: any TransferNotificationCenter = UserNotificationCenterAdapter()) {
        self.center = center
    }

    func authorizationStatus() async -> NotificationAuthorizationStatus {
        await center.authorizationStatus()
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization()
    }

    func deliver(_ record: TransferRecord, mode: TransferNotificationMode) async {
        // Finder transfers are not wired to notifications.
        guard record.origin != .finder, shouldDeliver(record.outcome, mode: mode) else { return }

        do {
            let status = await center.authorizationStatus()
            switch status {
            case .authorized:
                break
            case .denied:
                return
            case .notDetermined:
                guard try await center.requestAuthorization() else { return }
            }
            try await center.add(request(for: record))
        } catch {
            logger.error("Unable to deliver transfer notification: \(error.localizedDescription)")
        }
    }

    /// Posts a notice that isn't a transfer (a backup that needs a preview,
    /// say). Silent only when notifications are off.
    func deliverNotice(_ request: TransferNotificationRequest, mode: TransferNotificationMode) async {
        guard mode != .off else { return }
        do {
            switch await center.authorizationStatus() {
            case .authorized: break
            case .denied: return
            case .notDetermined:
                guard try await center.requestAuthorization() else { return }
            }
            try await center.add(request)
        } catch {
            logger.error("Unable to deliver notice: \(error.localizedDescription)")
        }
    }

    private func shouldDeliver(_ outcome: TransferOutcome, mode: TransferNotificationMode) -> Bool {
        switch (mode, outcome) {
        case (.off, _), (_, .cancelled), (.failuresOnly, .completed):
            false
        case (.failuresOnly, .failed), (.allTransfers, .completed), (.allTransfers, .failed):
            true
        }
    }

    private func request(for record: TransferRecord) -> TransferNotificationRequest {
        if record.origin == .backup, let backupID = record.backupID {
            return backupRequest(for: record, backupID: backupID)
        }
        let isFailure: Bool
        switch record.outcome {
        case .completed, .cancelled:
            isFailure = false
        case .failed:
            isFailure = true
        }

        return TransferNotificationRequest(
            identifier: record.id.uuidString,
            title: isFailure ? String(localized: "Transfer Failed") : String(localized: "Transfer Complete"),
            body: record.origin == .restic
                ? Self.restoreBody(failed: isFailure)
                : Self.transferBody(operation: record.operation, failed: isFailure)
        )
    }

    static func restoreBody(failed: Bool) -> String {
        failed
            ? String(localized: "Restoring from a restic backup failed.", comment: "Notification text. restic is the name of a backup program.")
            : String(localized: "Files were restored from a restic backup.", comment: "Notification text. restic is the name of a backup program.")
    }

    /// One whole sentence per operation and outcome; the operation's raw
    /// value (`copy`, `sync`, `move`) is what's saved and never shown.
    /// Finder operations never reach here (`deliver` skips them), so they map
    /// to the closest existing notice instead of carrying dead strings.
    static func transferBody(operation: TransferOperation, failed: Bool) -> String {
        enum NoticeKind { case copy, sync, move }
        let kind: NoticeKind = switch operation {
        case .copy, .upload: .copy
        case .sync, .download, .delete, .createFolder: .sync
        case .move, .rename: .move
        }
        return switch (kind, failed) {
        case (.copy, false): String(localized: "Copy transfer completed.", comment: "Notification text: a copy between two places finished")
        case (.copy, true): String(localized: "Copy transfer failed.", comment: "Notification text: a copy between two places failed")
        case (.sync, false): String(localized: "Sync transfer completed.", comment: "Notification text: a sync that makes two places the same finished")
        case (.sync, true): String(localized: "Sync transfer failed.", comment: "Notification text: a sync that makes two places the same failed")
        case (.move, false): String(localized: "Move transfer completed.", comment: "Notification text: files moved from one place to another")
        case (.move, true): String(localized: "Move transfer failed.", comment: "Notification text: moving files from one place to another failed")
        }
    }
}

extension TransferNotificationService {
    private func backupRequest(for record: TransferRecord, backupID: UUID) -> TransferNotificationRequest {
        let name = record.title ?? ""
        let title: String
        let body: String
        switch record.summary?.outcome {
        case .limitHit:
            title = String(localized: "Backup \(name) stopped")
            if let limit = record.summary?.removalLimit {
                body = String(localized: "It would have removed more than \(limit) files. Open Nimbus to preview it.",
                              comment: "Notification text. The number is the backup's removal limit, as a count of files.")
            } else {
                body = String(localized: "It would have removed more files than the limit allows. Open Nimbus to preview it.", comment: "Notification text. It is a backup that stopped.")
            }
        default:
            if case .failed(let jobError) = record.outcome {
                title = String(localized: "Backup \(name) failed")
                // The summary carries the real reason (e.g. the stats' last
                // error for delete failures); the job error is rclone's raw one.
                var message = jobError
                if case .failed(let reason)? = record.summary?.outcome { message = reason }
                message = BackupErrorText.friendly(message)
                body = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
            } else {
                title = String(localized: "Backed up \(name)")
                body = Self.backupBody(copied: record.summary?.copied ?? 0,
                                       replaced: record.summary?.replaced ?? 0,
                                       removed: record.summary?.removed ?? 0,
                                       versions: record.summary?.movesToVersions ?? false)
            }
        }
        return TransferNotificationRequest(identifier: record.id.uuidString, title: title, body: body, backupID: backupID)
    }

    /// "13 files backed up, 2 moved to versions." Replaced files count as
    /// backed up. Removals are moves into versions only for a mirror with
    /// versions; otherwise they are real deletes. A run that only removed
    /// says just that: "40 moved to versions." or "40 removed."
    static func backupBody(copied: Int, replaced: Int, removed: Int, versions: Bool) -> String {
        let backedUp = copied + replaced
        let gone = versions ? replaced + removed : removed
        switch (backedUp > 0, gone > 0, versions) {
        case (false, false, _):
            return String(localized: "No changes.", comment: "Notification text: a backup finished and had nothing to copy or remove.")
        case (true, false, _):
            return String(localized: "\(backedUp) files backed up.",
                          comment: "Notification text. The number is how many files were backed up.")
        case (false, true, true):
            return String(localized: "\(gone) moved to versions.",
                          comment: "Notification text. The number is how many files were moved into the versions folder.")
        case (false, true, false):
            return String(localized: "\(gone) removed.",
                          comment: "Notification text. The number is how many files were removed from the backup's destination.")
        case (true, true, true):
            return String(localized: "\(backedUp) files backed up, \(gone) moved to versions.",
                          comment: "Notification text. First: how many files were backed up. Second: how many files were moved into the versions folder.")
        case (true, true, false):
            return String(localized: "\(backedUp) files backed up, \(gone) removed.",
                          comment: "Notification text. First: how many files were backed up. Second: how many files were removed from the backup's destination.")
        }
    }
}

struct NoopTransferNotifier: TransferNotifying, Sendable {
    func authorizationStatus() async -> NotificationAuthorizationStatus {
        .denied
    }

    func requestAuthorization() async throws -> Bool {
        false
    }

    func deliver(_ record: TransferRecord, mode: TransferNotificationMode) async {}
}

private final class UserNotificationCenterAdapter: @unchecked Sendable, TransferNotificationCenter {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func authorizationStatus() async -> NotificationAuthorizationStatus {
        let settings = await center.notificationSettings()
        return switch settings.authorizationStatus {
        case .notDetermined:
            .notDetermined
        case .denied:
            .denied
        case .authorized, .provisional, .ephemeral:
            .authorized
        @unknown default:
            .denied
        }
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func add(_ request: TransferNotificationRequest) async throws {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.sound = .default
        content.userInfo = request.userInfo

        try await center.add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
    }
}
