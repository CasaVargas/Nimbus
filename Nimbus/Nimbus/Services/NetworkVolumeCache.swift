import Foundation

/// Where a network volume keeps rclone's file cache (#206): on the drive that
/// was chosen for Finder drives when the volume was added, or on this Mac.
///
/// The drive is fixed per volume (`MountConfig.cacheDrive`). rclone uploads
/// leftover writes only when it next runs with the same `--cache-dir`, so a
/// cache that followed the current setting could strand edits in the old one.
/// A volume whose drive is missing waits for it and never falls back to this
/// Mac. Read-only volumes cache no file contents and ignore the drive.
enum NetworkVolumeCache {
    enum Plan: Equatable {
        /// rclone's default cache on this Mac.
        case thisMac
        /// `--read-only`: no cache, no drive needed.
        case readOnly
        case drive(cacheDirectory: String)
        case waiting(driveName: String)
    }

    static func plan(
        for config: MountConfig, installID: String,
        mounted: DriveAssignments.MountLookup = DriveAssignments.systemMounted
    ) -> Plan {
        if config.vfsMode == .readOnly { return .readOnly }
        guard let drive = config.cacheDrive else { return .thisMac }
        // Found by UUID: the drive may be mounted under another name now.
        guard let now = mounted(drive) else { return .waiting(driveName: drive.name) }
        return .drive(cacheDirectory: cacheDirectory(root: now.path, installID: installID))
    }

    /// `<drive>/.Nimbus/<installID>/rclone-cache`: the install ID keeps two
    /// Macs from sharing one cache. Outside `.CloudStorage`, which macOS manages.
    static func cacheDirectory(root: String, installID: String) -> String {
        URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent(".Nimbus", isDirectory: true)
            .appendingPathComponent(installID, isDirectory: true)
            .appendingPathComponent("rclone-cache", isDirectory: true).path
    }

    /// Creates the cache directory and its `.Nimbus` parents, each mode 0700.
    static func prepare(_ directory: String) throws {
        let fm = FileManager.default
        var url = URL(fileURLWithPath: directory, isDirectory: true)
        var missing: [URL] = []
        while !fm.fileExists(atPath: url.path) {
            missing.insert(url, at: 0)
            url.deleteLastPathComponent()
        }
        for dir in missing {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        }
    }

    /// The drive a new read-write volume should use: the one chosen for
    /// Finder drives, if it can hold them now. Otherwise this Mac.
    static func driveForNewVolume(
        readOnly: Bool, defaults: UserDefaults = .standard,
        check: ExternalStorage.VolumeCheck = ExternalStorage.systemCheck
    ) -> DriveAssignments.Drive? {
        guard !readOnly, let volume = ExternalStorage.configuredVolume(defaults: defaults),
              ExternalStorage.eligibility(of: volume, check: check) == .eligible else { return nil }
        return DriveAssignments.drive(at: volume)
    }

    /// What the next launch restores: mounted volumes and those waiting for
    /// their drive, so mounting something else meanwhile keeps a waiting one.
    static func idsToRestore(mounted: Set<String>, waiting: Set<String>) -> [String] {
        Array(mounted.union(waiting)).sorted()
    }
}
