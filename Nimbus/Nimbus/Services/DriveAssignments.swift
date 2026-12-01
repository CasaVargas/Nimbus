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

    // Read, changed and written back, so only ever on the main actor: two
    // calls at once would lose one's change.

    @MainActor
    static func assign(_ remote: String, to drive: Drive, defaults: UserDefaults = .standard) {
        var current = all(defaults: defaults)
        guard current[remote] != drive else { return }
        current[remote] = drive
        save(current, defaults: defaults)
    }

    /// The cloud no longer has a domain on a drive: removed, or hidden.
    @MainActor
    static func forget(_ remote: String, defaults: UserDefaults = .standard) {
        var current = all(defaults: defaults)
        guard current.removeValue(forKey: remote) != nil else { return }
        save(current, defaults: defaults)
    }

    @MainActor
    private static func save(_ assignments: [String: Drive], defaults: UserDefaults) {
        if assignments.isEmpty {
            defaults.removeObject(forKey: settingKey)
        } else if let data = try? JSONEncoder().encode(assignments) {
            defaults.set(data, forKey: settingKey)
        }
    }

    /// The drive as it is mounted now, or nil while it is away. Its path and
    /// name can differ from what was recorded.
    typealias MountLookup = (Drive) -> Drive?

    /// By UUID when it is known, wherever the volume is mounted: a drive can
    /// be renamed, or get "Photos SSD 1" because another has its name.
    static func systemMounted(_ drive: Drive) -> Drive? {
        if let uuid = drive.volumeUUID { return mountedDrive(uuid: uuid) }
        let url = URL(fileURLWithPath: drive.path, isDirectory: true)
        // A folder left behind in /Volumes is not a mount point.
        guard let values = try? url.resourceValues(forKeys: [.volumeURLKey]),
              values.volume?.standardizedFileURL.path == url.standardizedFileURL.path else { return nil }
        return drive
    }

    /// The drive a volume is, for recording an assignment.
    static func drive(at volume: URL) -> Drive {
        let uuid = (try? volume.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
        return Drive(path: volume.path, volumeUUID: uuid)
    }

    /// The mounted volume with `uuid`.
    static func mountedDrive(uuid: String) -> Drive? {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                            options: [.skipHiddenVolumes]) ?? []
        for volume in volumes {
            let found = (try? volume.resourceValues(forKeys: Set(keys)))?.volumeUUIDString
            if found?.caseInsensitiveCompare(uuid) == .orderedSame {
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
        mounted: MountLookup = systemMounted
    ) -> ExternalStorage.Unavailable? {
        guard !listed, let drive = drive(for: remote, defaults: defaults) else { return nil }
        if let current = mounted(drive) {
            return .notFoundOnDrive(volumeName: current.name)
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
        domain: (isExternal: Bool, userEnabled: Bool)?, drive: Drive?, mounted: MountLookup = systemMounted
    ) -> Location {
        guard let domain else {
            guard let drive else { return .thisMac }
            return mounted(drive).map { .onDrive($0.name) } ?? .waiting(drive.name)
        }
        guard domain.isExternal else { return .thisMac }
        let name = drive.map { mounted($0)?.name ?? $0.name }
        return domain.userEnabled ? .onDrive(name) : .turnedOff(name)
    }
}
