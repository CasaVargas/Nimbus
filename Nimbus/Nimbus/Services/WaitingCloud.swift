import Foundation

/// A cloud kept on a drive whose domain macOS doesn't list, so turning it off
/// in Finder lets go of that drive. The user is asked first: edits on the
/// drive that weren't uploaded are out of reach then.
struct WaitingCloud: Equatable, Sendable {
    var name: String
    /// nil when Nimbus can't read which drives clouds are kept on.
    var driveName: String?

    init(name: String, driveName: String?) {
        self.name = name
        self.driveName = driveName
    }

    /// nil when turning the cloud off lets go of nothing.
    init?(remote: String, listed: Bool, defaults: UserDefaults = .standard) {
        guard !listed else { return nil }
        if let drive = DriveAssignments.drive(for: remote, defaults: defaults) {
            self.init(name: remote, driveName: drive.name)
        } else if DriveAssignments.mayBeOnAnUnknownDrive(remote, defaults: defaults) {
            self.init(name: remote, driveName: nil)
        } else {
            return nil
        }
    }

    static func needsConfirmation(remote: String, listed: Bool, defaults: UserDefaults = .standard) -> Bool {
        WaitingCloud(remote: remote, listed: listed, defaults: defaults) != nil
    }

    // MARK: Text

    static func title(_ clouds: [WaitingCloud]) -> String {
        guard clouds.count == 1, let cloud = clouds.first else {
            return String(localized: "Stop waiting for the drives of \(clouds.count) clouds?",
                          comment: "Alert title when turning off clouds in Finder that are kept on external drives. The number is how many clouds.")
        }
        if let drive = cloud.driveName {
            return String(localized: "Stop waiting for \(drive)?",
                          comment: "Alert title when turning off a cloud in Finder. The text is the name of the external drive it is kept on, which isn't available.")
        }
        return String(localized: "Turn off \(cloud.name) in Finder?",
                      comment: "Alert title. The text is the name of a cloud.")
    }

    static func message(_ clouds: [WaitingCloud]) -> String {
        guard clouds.count == 1, let cloud = clouds.first else {
            let lines = clouds.map { cloud in
                cloud.driveName.map { drive in
                    String(localized: "Waiting cloud and its drive", defaultValue: "\(cloud.name): \(drive)",
                           comment: "A line in an alert about clouds kept on external drives. First: the name of a cloud. Second: the name of its drive.")
                } ?? cloud.name
            }.joined(separator: "\n")
            if clouds.contains(where: { $0.driveName == nil }) {
                return String(localized: """
                    These clouds are kept on a drive, or may be:

                    \(lines)

                    Nimbus stops waiting for the drives, and changes on them that weren't uploaded may never be uploaded. If you show these clouds again, they're added where new Finder drives go.
                    """, comment: "Alert text when turning off several clouds in Finder. The text is one line for each cloud: its name, then its drive if Nimbus knows it. The drives are external disks; Finder drives are clouds shown in Finder.")
            }
            return String(localized: """
                These clouds are kept on a drive and wait for it:

                \(lines)

                Nimbus stops waiting for the drives, and changes on them that weren't uploaded may never be uploaded. If you show these clouds again, they're added where new Finder drives go.
                """, comment: "Alert text when turning off several clouds in Finder. The text is one line for each cloud: its name, then its drive. The drives are external disks; Finder drives are clouds shown in Finder.")
        }
        if let drive = cloud.driveName {
            return String(localized: "\(cloud.name) is kept on \(drive) and waits for it. Nimbus stops waiting for the drive, and changes on it that weren't uploaded may never be uploaded. If you show \(cloud.name) again, it's added where new Finder drives go.",
                          comment: "Alert text when turning off a cloud in Finder. First and third: the name of the cloud. Second: the name of the external drive its files are kept on. Finder drives are clouds shown in Finder.")
        }
        return String(localized: "Nimbus can't read whether \(cloud.name) is kept on a drive. If it is, Nimbus stops waiting for that drive, and changes on it that weren't uploaded may never be uploaded. If you show \(cloud.name) again, it's added where new Finder drives go.",
                      comment: "Alert text when turning off a cloud in Finder. Both texts are the name of the cloud. The drive is an external disk; Finder drives are clouds shown in Finder.")
    }

    /// What removing the cloud from Nimbus loses besides.
    var lossSentence: String {
        if let driveName {
            return String(localized: "\(name) waits for \(driveName). Changes on the drive that weren't uploaded may never be uploaded.",
                          comment: "Warning when removing a cloud from Nimbus, shown after the reassurance in an alert or alone in a warning box in the Remove Cloud sheet. First: the name of the cloud (or a combine — a cloud made of other clouds — removed with it). Second: the name of the external drive its files are kept on.")
        }
        return String(localized: "If \(name) is kept on a drive, changes on the drive that weren't uploaded may never be uploaded.",
                      comment: "Warning when removing a cloud from Nimbus, shown after the reassurance in an alert or alone in a warning box in the Remove Cloud sheet. The text is the name of the cloud (or a combine — a cloud made of other clouds — removed with it). The drive is an external disk.")
    }

    static func removalMessage(_ waiting: WaitingCloud?) -> String {
        let message = String(
            localized: "Nimbus forgets how to reach this cloud. Files stored in the cloud aren't affected.",
            comment: "Reassurance shown before Nimbus forgets a cloud, in the confirmation dialog, Remove Cloud sheet, and cloud settings. No files in the cloud are deleted."
        )
        guard let waiting else { return message }
        return String(localized: "\(message) \(waiting.lossSentence)", comment: "Two sentences, one after the other.")
    }
}
