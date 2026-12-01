import Foundation

/// Whether a volume that was just mounted can bring a cloud back to Finder.
/// Disk images, backup disks and Nimbus's own network drives can't.
enum MountedVolume {
    /// - Parameter drive: read only for a local volume that may matter.
    static func matters(
        path: String, localPaths: [String], drive: () -> DriveAssignments.Drive,
        assigned: [DriveAssignments.Drive], failures: FinderAddFailures, chosenPath: String?,
        hasUnreadableRecords: Bool
    ) -> Bool {
        guard localPaths.contains(path) else { return false }
        if hasUnreadableRecords { return true }
        let failed = failures.byCloud.values
        guard !assigned.isEmpty || !failed.isEmpty else { return false }
        if !failed.isEmpty, chosenPath == path { return true }
        let mounted = drive()
        return assigned.contains { $0.isSame(as: mounted) }
            || failed.contains { $0.drive?.isSame(as: mounted) == true }
    }
}
