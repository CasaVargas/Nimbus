import Foundation

/// Which drive each Finder drive kept on an external drive lives on (#206).
///
/// While its drive is away, macOS forgets such a domain: `domains()` no
/// longer lists it. Without a record of its own, Nimbus would take the cloud
/// for one that isn't in Finder and add it again, on this Mac if This Mac is
/// chosen by then. The copy on the drive, with any edits not yet uploaded,
/// would then lose to the new one. So a cloud on a drive waits for that
/// drive, whatever drive is chosen now.
enum DriveAssignments {
    static let settingKey = "fpDriveAssignments"

    struct Drive: Codable, Equatable, Sendable {
        /// Where the drive was mounted when the cloud was added.
        var path: String
        /// Tells the drive from another with the same name.
        var volumeUUID: String?

        var name: String { URL(fileURLWithPath: path).lastPathComponent }

        /// By UUID when both are known: another drive can have the name, and
        /// the same one can be mounted elsewhere.
        func isSame(as other: Drive) -> Bool {
            if let volumeUUID, let theirs = other.volumeUUID {
                return volumeUUID.caseInsensitiveCompare(theirs) == .orderedSame
            }
            return URL(fileURLWithPath: path).standardizedFileURL.path
                == URL(fileURLWithPath: other.path).standardizedFileURL.path
        }
    }

    static func all(defaults: UserDefaults = .standard) -> [String: Drive] {
        guard let data = defaults.data(forKey: settingKey),
              let decoded = try? JSONDecoder().decode([String: Drive].self, from: data) else { return [:] }
        return decoded
    }

    static func drive(for remote: String, defaults: UserDefaults = .standard) -> Drive? {
        all(defaults: defaults)[remote]
    }

    static func assign(_ remote: String, to drive: Drive, defaults: UserDefaults = .standard) {
        var current = all(defaults: defaults)
        guard current[remote] != drive else { return }
        current[remote] = drive
        save(current, defaults: defaults)
    }

    /// The cloud no longer has a domain on a drive: removed, or hidden.
    static func forget(_ remote: String, defaults: UserDefaults = .standard) {
        var current = all(defaults: defaults)
        guard current.removeValue(forKey: remote) != nil else { return }
        save(current, defaults: defaults)
    }

    private static func save(_ assignments: [String: Drive], defaults: UserDefaults) {
        if assignments.isEmpty {
            defaults.removeObject(forKey: settingKey)
        } else if let data = try? JSONEncoder().encode(assignments) {
            defaults.set(data, forKey: settingKey)
        }
    }

    /// Whether `drive` is mounted now, at its path and with its UUID.
    typealias MountCheck = (Drive) -> Bool

    static func systemIsMounted(_ drive: Drive) -> Bool {
        let url = URL(fileURLWithPath: drive.path, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey]),
              values.volume?.standardizedFileURL.path == url.standardizedFileURL.path else { return false }
        guard let expected = drive.volumeUUID else { return true }
        return values.volumeUUIDString == expected
    }

    /// The drive a volume is, for recording an assignment.
    static func drive(at volume: URL) -> Drive {
        let uuid = (try? volume.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
        return Drive(path: volume.path, volumeUUID: uuid)
    }

    /// The mounted volume with `uuid`, for a domain made before Nimbus kept
    /// assignments.
    static func mountedDrive(uuid: UUID) -> Drive? {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                            options: [.skipHiddenVolumes]) ?? []
        for volume in volumes {
            let found = (try? volume.resourceValues(forKeys: Set(keys)))?.volumeUUIDString
            if found?.caseInsensitiveCompare(uuid.uuidString) == .orderedSame {
                return Drive(path: volume.path, volumeUUID: found)
            }
        }
        return nil
    }

    /// Why `remote` can't be added now, or nil if it can. A cloud with an
    /// assignment that macOS doesn't list waits: for its drive if that is
    /// away, otherwise for macOS to find the domain on it again.
    static func blockingReason(
        for remote: String, listed: Bool, defaults: UserDefaults = .standard,
        isMounted: MountCheck = systemIsMounted
    ) -> ExternalStorage.Unavailable? {
        guard !listed, let drive = drive(for: remote, defaults: defaults) else { return nil }
        if isMounted(drive) {
            return .notFoundOnDrive(volumeName: drive.name)
        }
        return .waitingForDrive(volumeName: drive.name)
    }

    /// Where a Finder drive is, for its row in Settings › Storage.
    enum Location: Equatable, Sendable {
        case thisMac
        /// On a connected drive, turned on. The name is nil when macOS
        /// doesn't say which drive.
        case onDrive(String?)
        /// On a connected drive, turned off in System Settings, so every
        /// request times out until the user turns it on.
        case turnedOff(String?)
        /// Its drive isn't connected.
        case waiting(String)
    }

    /// - Parameters:
    ///   - domain: the listed domain's facts, or nil if macOS doesn't list it.
    static func location(
        domain: (isExternal: Bool, userEnabled: Bool)?, drive: Drive?, isMounted: MountCheck = systemIsMounted
    ) -> Location {
        guard let domain else {
            guard let drive else { return .thisMac }
            return isMounted(drive) ? .onDrive(drive.name) : .waiting(drive.name)
        }
        guard domain.isExternal else { return .thisMac }
        return domain.userEnabled ? .onDrive(drive?.name) : .turnedOff(drive?.name)
    }
}
