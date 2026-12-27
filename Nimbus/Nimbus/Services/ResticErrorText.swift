import Foundation
import ResticKit

/// The words for `ResticError`, which `UserFacingError` reads through
/// `localizedDescription`. Kept in the app: the Finder extension, which
/// shares `UserFacingError`, doesn't link ResticKit.
extension ResticError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .couldNotStart(let reason):
            String(localized: "restic couldn't be started: \(reason)",
                   comment: "Error. restic is the name of a backup program. The text after the colon is the reason the system gave.")
        case .unsupportedVersion:
            String(localized: "Nimbus needs restic \(ResticVersion.minimum.description) or later. Update restic and try again.",
                   comment: "Error. restic is the name of a backup program. The text is a version number, such as 0.17.0.")
        case .invalidPassword:
            String(localized: "restic can't use this password. It may be empty or contain a line break.",
                   comment: "Error. restic is the name of a backup program.")
        case .wrongPassword:
            String(localized: "The password doesn't open this repository.",
                   comment: "Error. A repository is a folder of backups made with restic.")
        case .repositoryNotFound:
            String(localized: "There is no restic repository in this folder.",
                   comment: "Error. A repository is a folder of backups made with restic.")
        case .repositoryLocked:
            String(localized: "Another program is using this repository. Try again when it has finished.",
                   comment: "Error. A repository is a folder of backups made with restic.")
        case .pathNotFound(let path):
            String(localized: "“\(path)” isn't in this snapshot.",
                   comment: "Error. The text is a file or folder path. A snapshot is one backup, as it was at one time.")
        case .unusableRclonePath:
            String(localized: "restic can't use rclone from its current folder. Move rclone to a folder without quotation marks in its name.",
                   comment: "Error. restic and rclone are names of programs.")
        case .unreadableOutput:
            String(localized: "restic gave an answer Nimbus doesn't understand. A newer or older restic may help.",
                   comment: "Error. restic is the name of a backup program.")
        case .incompleteRestore(_, let message):
            String(localized: "Some files couldn't be restored: \(message)",
                   comment: "Error after restoring files from a backup. The text after the colon is what the restic program said.")
        case .failed(_, let message, let rcloneMessage):
            String(localized: "restic stopped: \(rcloneMessage ?? message)",
                   comment: "Error. restic is the name of a backup program. The text after the colon is what the program said.")
        }
    }
}
