import Foundation

/// Why a Shortcuts action couldn't run, in the sentence Shortcuts shows.
enum ShortcutError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case notRunning
    case engineNotReady
    case backupsNotLoaded
    case backup(BackupRunner.Refusal)
    case noFile
    case notInCloud(name: String)
    case topFolder
    case cannotShare(cloud: String)
    case noLink
    case service(String)

    var message: String {
        switch self {
        case .notRunning:
            String(localized: "Nimbus isn't ready yet. Open Nimbus and try again.")
        case .engineNotReady:
            String(localized: "Nimbus couldn't start its rclone engine. Open Nimbus to see what's wrong.")
        case .backupsNotLoaded:
            String(localized: "Nimbus couldn't read your backups. Open Backups in Nimbus to see what's wrong.")
        case .backup(.notApproved):
            String(localized: "Preview this backup once in Nimbus before it can run.")
        case .backup(.alreadyQueuedOrRunning):
            String(localized: "This backup is already running.")
        case .backup(.storeReadOnly):
            String(localized: "Your backups were saved by a newer Nimbus, so this one can't run them.")
        case .backup(.daemonNotConnected):
            String(localized: "Nimbus couldn't start its rclone engine. Open Nimbus to see what's wrong.")
        case .backup(.unknownJob):
            String(localized: "That backup no longer exists.")
        case .noFile:
            String(localized: "Choose a file or folder in one of your clouds in Finder.")
        case .notInCloud(let name):
            String(localized: "“\(name)” isn't in a Nimbus cloud in Finder.",
                   comment: "Shown by a Shortcuts action. The text is the name of a file or folder.")
        case .topFolder:
            String(localized: "Choose a file or folder inside the cloud, not the cloud itself.")
        case .cannotShare(let cloud):
            String(localized: "\(cloud)'s service doesn't make share links.",
                   comment: "Shown by a Shortcuts action. The text is the name of a cloud.")
        case .noLink:
            String(localized: "The service didn't return a link.")
        case .service(let text):
            text
        }
    }

    var localizedStringResource: LocalizedStringResource { "\(message)" }
}
