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
        case .files: String(localized: "Files")
        case .transfers: String(localized: "Transfers")
        case .finder: String(localized: "Finder")
        case .settings: String(localized: "Settings")
        }
    }
}
