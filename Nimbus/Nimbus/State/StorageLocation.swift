import Foundation
import Observation

/// Settings › Storage › Location: where Finder drives added from now on keep
/// their files, and one sentence on whether that works now (#206).
enum StorageLocation {
    struct Status: Equatable {
        var text: String
        /// Drawn as a problem: nothing is added until it is fixed.
        var isProblem: Bool
    }

    /// The sentence under the Location row; nil for This Mac.
    static func status(
        eligibility: ExternalStorage.Eligibility, driveName: String, freeBytes: Int64?, noAccess: Bool
    ) -> Status? {
        switch eligibility {
        case .thisMac:
            return nil
        case .eligible:
            if noAccess {
                return Status(text: String(localized: "Nimbus has no access to \(driveName). Choose it again with Choose Drive…",
                                           comment: "Settings > Storage, about the drive chosen for new Finder drives. The text is the name of the drive. Choose Drive… is the name of a button."),
                              isProblem: true)
            }
            guard let freeBytes else {
                return Status(text: String(localized: "Ready on \(driveName).",
                                           comment: "Settings > Storage: new Finder drives can be kept on the chosen drive. The text is the name of the drive."),
                              isProblem: false)
            }
            let free = ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
            return Status(text: String(localized: "\(free) free on \(driveName).",
                                       comment: "Settings > Storage, about the drive chosen for new Finder drives. First: free space, such as 412 GB. Second: the name of the drive."),
                          isProblem: false)
        case .notConnected:
            return Status(
                text: String(localized: "\(driveName) isn't connected. Clouds you show in Finder now are added when you connect it, or when you choose This Mac.",
                             comment: "Settings > Storage, about the drive chosen for new Finder drives. The text is the name of the drive."),
                isProblem: true
            )
        case .unsupported(let problems):
            var parts = problems.map(\.explanation)
            parts.append(String(localized: "A drive for Finder drives must be APFS, encrypted and writable.",
                                comment: "Settings > Storage, after what is wrong with the chosen drive. The first drive is a disk; Finder drives are clouds shown in Finder."))
            if problems.contains(.notEncrypted) {
                parts.append(String(localized: "You can add an encrypted APFS volume to the drive in Disk Utility without erasing it.",
                                    comment: "Settings > Storage, when the chosen drive isn't encrypted. What isn't erased is the drive."))
            }
            return Status(text: parts.joined(separator: " "), isProblem: true)
        case .checkFailed(let message):
            return Status(text: message, isProblem: true)
        }
    }

    enum Choice: Equatable {
        case thisMac
        case drive(URL)
        /// A folder on a drive. Only the drive itself is accepted: whether
        /// picking a folder grants access to the whole drive isn't known.
        case notDriveRoot
    }

    /// What picking `url` in the open panel means. The startup disk counts
    /// as This Mac.
    static func choice(for url: URL, volumeRoot: URL?) -> Choice {
        guard let volumeRoot else { return .notDriveRoot }
        if volumeRoot.standardizedFileURL.path == "/" { return .thisMac }
        guard url.standardizedFileURL.path == volumeRoot.standardizedFileURL.path else { return .notDriveRoot }
        return .drive(volumeRoot)
    }
}

/// The Location section's state, from the setting and the chosen drive.
@MainActor
@Observable
final class StorageLocationModel {
    struct Source {
        var current: () -> URL?
        var set: (URL?) -> Void
        var check: ExternalStorage.VolumeCheck = ExternalStorage.systemCheck
        var freeBytes: (URL) -> Int64? = StorageLocationModel.systemFreeBytes
        /// The last add to this drive failed for lack of access.
        var noAccess: (URL) -> Bool = { _ in false }
    }

    private(set) var drive: URL?
    /// Read again on every use: an add that fails or succeeds while the tab
    /// is open changes it.
    var status: StorageLocation.Status? {
        StorageLocation.status(eligibility: eligibility, driveName: driveName ?? "", freeBytes: freeBytes,
                               noAccess: drive.map(source.noAccess) ?? false)
    }
    private var eligibility: ExternalStorage.Eligibility = .thisMac
    private var freeBytes: Int64?
    /// Shown under the row after a pick that wasn't a drive.
    private(set) var choiceProblem: String?
    @ObservationIgnored private let source: Source

    init(source: Source) {
        self.source = source
        refresh()
    }

    var driveName: String? { drive?.lastPathComponent }

    func refresh() {
        drive = source.current()
        eligibility = ExternalStorage.eligibility(of: drive, check: source.check)
        freeBytes = eligibility == .eligible ? drive.flatMap(source.freeBytes) : nil
    }

    func choose(_ url: URL, volumeRoot: URL?) {
        switch StorageLocation.choice(for: url, volumeRoot: volumeRoot) {
        case .thisMac:
            choiceProblem = nil
            source.set(nil)
        case .drive(let root):
            choiceProblem = nil
            source.set(root)
        case .notDriveRoot:
            choiceProblem = String(localized: "Choose the drive itself, not a folder on it.",
                                   comment: "Settings > Storage, after a folder was picked where a whole drive is needed.")
        }
        refresh()
    }

    func useThisMac() {
        choiceProblem = nil
        source.set(nil)
        refresh()
    }

    nonisolated static func systemFreeBytes(_ volume: URL) -> Int64? {
        (try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }
}

extension StorageLocationModel.Source {
    /// The live setting. A change lets clouds waiting to be added try again.
    @MainActor
    static func live(settings: AppSettings, bridge: FileProviderBridge) -> Self {
        Self(
            current: { ExternalStorage.configuredVolume() },
            set: { url in
                settings.externalStoragePath = url?.path ?? ""
                bridge.driveWasChosen()
                NotificationCenter.default.post(name: .nimbusRemotesChanged, object: nil)
            },
            noAccess: { bridge.addFailures.hasNoAccess(to: DriveAssignments.drive(at: $0)) }
        )
    }
}
