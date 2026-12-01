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
        stored(defaults) ?? [:]
    }

    /// nil when something is stored that can't be read.
    private static func stored(_ defaults: UserDefaults) -> [String: Drive]? {
        guard defaults.object(forKey: settingKey) != nil else { return [:] }
        return defaults.data(forKey: settingKey).flatMap { try? JSONDecoder().decode([String: Drive].self, from: $0) }
    }

    // MARK: Records that can't be read

    private static let unreadableKey = "fpDriveAssignmentsUnreadable"
    private static let letGoKey = "fpDriveAssignmentsLetGo"

    /// Records that couldn't be read when new ones were written, as they were.
    static func keptUnreadable(defaults: UserDefaults = .standard) -> [Any] {
        defaults.array(forKey: unreadableKey) ?? []
    }

    static func hasUnreadable(defaults: UserDefaults = .standard) -> Bool {
        stored(defaults) == nil || !keptUnreadable(defaults: defaults).isEmpty
    }

    /// Some cloud may be on a drive without Nimbus knowing, so no cloud that
    /// macOS doesn't list is added, until the user turns it off and on.
    static func mayBeOnAnUnknownDrive(_ remote: String, defaults: UserDefaults) -> Bool {
        guard hasUnreadable(defaults: defaults) else { return false }
        return !(defaults.stringArray(forKey: letGoKey) ?? []).contains(remote)
    }

    static func drive(for remote: String, defaults: UserDefaults = .standard) -> Drive? {
        all(defaults: defaults)[remote]
    }

    // Read, changed and written back, so only ever on the main actor: two
    // calls at once would lose one's change.

    @MainActor
    @discardableResult
    static func assign(_ remote: String, to drive: Drive, defaults: UserDefaults = .standard) -> Bool {
        var current = all(defaults: defaults)
        guard current[remote] != drive else { return false }
        current[remote] = drive
        save(current, defaults: defaults)
        return true
    }

    /// Runs `add`, with the drive on record before macOS has the domain: one
    /// without a record is added elsewhere once its drive is away. A failed
    /// add takes back its own record, not one written by anything else.
    @MainActor
    static func recording(
        _ remote: String, on drive: Drive?, defaults: UserDefaults = .standard, add: () async throws -> Void
    ) async throws {
        let wrote = drive.map { assign(remote, to: $0, defaults: defaults) } ?? false
        do {
            try await add()
        } catch {
            if wrote, self.drive(for: remote, defaults: defaults) == drive {
                forget(remote, defaults: defaults)
            }
            throw error
        }
    }

    /// The cloud no longer has a domain on a drive: removed, or hidden.
    @MainActor
    static func forget(_ remote: String, defaults: UserDefaults = .standard) {
        if mayBeOnAnUnknownDrive(remote, defaults: defaults) {
            defaults.set((defaults.stringArray(forKey: letGoKey) ?? []) + [remote], forKey: letGoKey)
        }
        var current = all(defaults: defaults)
        guard current.removeValue(forKey: remote) != nil else { return }
        save(current, defaults: defaults)
    }

    private static let drivesLetGoKey = "fpDrivesLetGo"

    /// Drives a hidden cloud no longer waits for, with its domain still on them.
    static func drivesLetGo(defaults: UserDefaults = .standard) -> [Drive] {
        defaults.data(forKey: drivesLetGoKey).flatMap { try? JSONDecoder().decode([Drive].self, from: $0) } ?? []
    }

    /// The user let go of the drive the cloud waits for.
    @MainActor
    static func letGo(_ remote: String, defaults: UserDefaults = .standard) {
        if let drive = drive(for: remote, defaults: defaults) {
            let known = drivesLetGo(defaults: defaults)
            if !known.contains(where: { $0.isSame(as: drive) }), let data = try? JSONEncoder().encode(known + [drive]) {
                defaults.set(data, forKey: drivesLetGoKey)
            }
        }
        forget(remote, defaults: defaults)
    }

    @MainActor
    private static func save(_ assignments: [String: Drive], defaults: UserDefaults) {
        if stored(defaults) == nil, let raw = defaults.object(forKey: settingKey) {
            defaults.set(keptUnreadable(defaults: defaults) + [raw], forKey: unreadableKey)
        }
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

    /// The mounted disk with `uuid`.
    static func mountedDrive(uuid: String) -> Drive? {
        LocalVolumes.paths().lazy
            .map { drive(at: URL(fileURLWithPath: $0, isDirectory: true)) }
            .first { $0.volumeUUID?.caseInsensitiveCompare(uuid) == .orderedSame }
    }

    /// Why `remote` can't be added now, or nil if it can. A cloud with an
    /// assignment that macOS doesn't list waits: for its drive if that is
    /// away, otherwise for macOS to find the domain on it again.
    static func blockingReason(
        for remote: String, listed: Bool, defaults: UserDefaults = .standard,
        mounted: MountLookup = systemMounted
    ) -> ExternalStorage.Unavailable? {
        guard !listed else { return nil }
        guard let drive = drive(for: remote, defaults: defaults) else {
            return mayBeOnAnUnknownDrive(remote, defaults: defaults) ? .unreadableRecords() : nil
        }
        if let current = mounted(drive) {
            return .notFoundOnDrive(volumeName: current.name)
        }
        return .waitingForDrive(volumeName: drive.name)
    }

    /// Whether taking a cloud out of Finder ends its wait for `drive`: the
    /// user let go of it, or its domain was removed with the drive here. A
    /// hide that isn't the user's decision never does.
    static func endsWait(
        lettingGo: Bool, removedDomain: Bool, drive: Drive?, mounted: MountLookup = systemMounted
    ) -> Bool {
        if lettingGo { return true }
        guard removedDomain else { return false }
        return drive.map { mounted($0) != nil } ?? true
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
