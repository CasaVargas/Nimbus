import FileProvider
import Foundation

/// The drive chosen to hold Finder drives (#206). Finder drives added from
/// then on keep their downloaded files there. No drive chosen: this Mac, as
/// before.
enum ExternalStorage {
    static let settingKey = "externalStoragePath"

    /// The chosen drive's root, or nil for this Mac.
    static func configuredVolume(defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: settingKey), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The root of the volume that holds `url`, so any folder the user picks
    /// names its drive.
    static func volumeRoot(of url: URL) -> URL? {
        (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume
    }

    enum Eligibility: Equatable {
        case thisMac
        case eligible
        case notConnected
        case unsupported([Problem])
        case checkFailed(String)
    }

    enum Problem: String, Equatable, CaseIterable {
        case notAPFS, notEncrypted, readOnly, network, quarantined, unknown

        var explanation: String {
            switch self {
            case .notAPFS: String(localized: "The drive isn't formatted as APFS.")
            case .notEncrypted: String(localized: "The drive isn't encrypted.")
            case .readOnly: String(localized: "The drive is read-only.")
            case .network: String(localized: "Network drives can't hold Finder drives.")
            case .quarantined: String(localized: "macOS has quarantined the drive.")
            case .unknown: String(localized: "macOS doesn't allow this drive.")
            }
        }
    }

    static func problems(from reason: NSFileProviderVolumeUnsupportedReason) -> [Problem] {
        var found: [Problem] = []
        if reason.contains(.nonAPFS) { found.append(.notAPFS) }
        if reason.contains(.nonEncrypted) { found.append(.notEncrypted) }
        if reason.contains(.readOnly) { found.append(.readOnly) }
        if reason.contains(.network) { found.append(.network) }
        if reason.contains(.quarantined) { found.append(.quarantined) }
        if found.isEmpty || reason.contains(.unknown) { found.append(.unknown) }
        return found
    }

    /// Checks one chosen drive. Tests pass their own.
    typealias VolumeCheck = (URL) -> Eligibility

    /// Asks macOS whether `volume` can hold File Provider domains.
    static func systemCheck(_ volume: URL) -> Eligibility {
        guard FileManager.default.fileExists(atPath: volume.path) else { return .notConnected }
        do {
            switch try NSFileProviderManager.checkDomainsCanBeStoredOnVolume(at: volume) {
            case .eligible: return .eligible
            case .ineligible(let reason): return .unsupported(problems(from: reason))
            @unknown default: return .unsupported([.unknown])
            }
        } catch {
            return .checkFailed(UserFacingError.text(error))
        }
    }

    static func eligibility(of volume: URL?, check: VolumeCheck = systemCheck) -> Eligibility {
        guard let volume else { return .thisMac }
        return check(volume)
    }

    /// Why a Finder drive wasn't added: the chosen drive can't take it.
    /// Nimbus never falls back to this Mac, which would fill the disk the
    /// setting exists to spare.
    struct Unavailable: LocalizedError {
        let volumeName: String
        let reason: String
        /// What was wrong with the drive, by type, so nothing has to read `reason`.
        var problems: [Problem] = []
        /// A cause that has its own whole sentence, instead of a `reason`.
        var cause: Cause?

        enum Cause: String, Equatable {
            /// The drive chosen for Finder drives isn't plugged in.
            case notConnected
            /// The drive this cloud lives on isn't plugged in, or was erased,
            /// which gives it another UUID (`DriveAssignments`).
            case waitingForDrive
            /// That very drive is plugged in, so it wasn't erased, but macOS doesn't list the cloud on it.
            case notFoundOnDrive
            /// Nimbus can't read which clouds live on a drive, so this one may.
            case unreadableRecords
        }

        static func notConnected(volumeName: String) -> Unavailable {
            Unavailable(volumeName: volumeName, reason: "", cause: .notConnected)
        }

        static func waitingForDrive(volumeName: String) -> Unavailable {
            Unavailable(volumeName: volumeName, reason: "", cause: .waitingForDrive)
        }

        static func unreadableRecords() -> Unavailable {
            Unavailable(volumeName: "", reason: "", cause: .unreadableRecords)
        }

        static func notFoundOnDrive(volumeName: String) -> Unavailable {
            Unavailable(volumeName: volumeName, reason: "", cause: .notFoundOnDrive)
        }

        var errorDescription: String? {
            switch cause {
            case .notConnected:
                String(localized: "Can't put this cloud on \(volumeName): the drive isn't connected.",
                       comment: "Why a cloud can't be shown in Finder. The text is the name of the drive.")
            case .waitingForDrive:
                String(localized: "Can't put this cloud on \(volumeName): the drive isn't connected. Connect it to use this cloud. If you erased it or no longer have it, turn the cloud off in Finder and on again. Changes on it that weren't uploaded are lost then.",
                       comment: "Why a cloud can't be shown in Finder: its files are kept on an external drive. The text is the name of the drive. Erased, or no longer had, is the drive. Changes are edits to files on the drive, lost by turning the cloud off and on.")
            case .notFoundOnDrive:
                String(localized: "Can't put this cloud on \(volumeName): macOS hasn't found this cloud on the drive yet. Wait a moment, or disconnect the drive and connect it again.",
                       comment: "Why a cloud can't be shown in Finder: its files are kept on an external drive. The text is the name of the drive, which is connected.")
            case .unreadableRecords:
                String(localized: "Nimbus can't read which clouds are kept on a drive, so it doesn't add this one. If it isn't kept on one, turn the cloud off in Finder and on again. Changes on a drive that weren't uploaded may be lost.",
                       comment: "Why a cloud can't be shown in Finder. The drive is an external disk. The changes are edits to this cloud's files on it, if it is kept on one after all.")
            case nil:
                String(localized: "Can't put this cloud on \(volumeName): \(reason)",
                       comment: "Why a cloud can't be shown in Finder. First: the name of the drive. Second: the reason, one or more sentences.")
            }
        }
    }

    /// The domain to register for `remote`: on the chosen drive if there is
    /// one, otherwise on this Mac under the remote's own name, as before.
    static func makeDomain(
        remote: String,
        displayName: String,
        defaults: UserDefaults = .standard,
        check: VolumeCheck = systemCheck
    ) throws -> NSFileProviderDomain {
        let onThisMac = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: remote),
            displayName: displayName
        )
        guard let volume = configuredVolume(defaults: defaults) else { return onThisMac }
        let name = volume.lastPathComponent
        switch eligibility(of: volume, check: check) {
        case .thisMac:
            return onThisMac
        case .eligible:
            // The system makes up the identifier of a domain on another
            // volume, so the remote name goes into userInfo, with this
            // install's id to tell it from another Mac's (`DomainRemote`).
            return NSFileProviderDomain(
                displayName: displayName,
                userInfo: [
                    DomainRemote.userInfoKey: remote,
                    DomainRemote.ownerKey: FinderDomains.installID(defaults: defaults),
                ],
                volumeURL: volume
            )
        case .notConnected:
            throw Unavailable.notConnected(volumeName: name)
        case .unsupported(let problems):
            throw Unavailable(volumeName: name, reason: problems.map(\.explanation).joined(separator: " "), problems: problems)
        case .checkFailed(let message):
            throw Unavailable(volumeName: name, reason: message)
        }
    }
}
