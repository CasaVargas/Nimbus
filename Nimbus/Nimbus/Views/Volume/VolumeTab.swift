import Foundation

/// The four faces of a volume pane. Order is the tab order.
enum VolumeTab: String, CaseIterable, Identifiable {
    case files
    case transfers
    case finder
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .files: String(localized: "Files", comment: "Files, as a plain noun: the tab of a cloud that lists its files, the label before a count of files, and a Shortcuts parameter.")
        case .transfers: String(localized: "Transfers")
        case .finder: String(localized: "Finder")
        case .settings: String(localized: "Settings")
        }
    }
}
