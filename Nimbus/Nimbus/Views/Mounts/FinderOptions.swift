import SwiftUI

extension View {
    /// Puts what can be chosen about a cloud in Finder under its row, in line
    /// with the text after the row's icon.
    func finderOptions(for cloud: String, iconWidth: CGFloat = LogoTile.Size.small.rawValue) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            self
            FinderOptions(cloud: cloud)
                .padding(.leading, iconWidth + DesignSystem.Spacing.m)
        }
    }

    /// The same under a `MountRow`; a network drive has no such options.
    @ViewBuilder
    func finderOptions(for config: MountConfig) -> some View {
        switch config.backend {
        case .fileProvider: finderOptions(for: config.remoteNameOnly, iconWidth: 32)
        case .nfs: self
        }
    }
}

/// Every provider's options for a cloud shown in Finder, listed only here.
private struct FinderOptions: View {
    let cloud: String
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if FinderIntegration.isShown(remote: cloud, settings: settings) {
            // Each checks the cloud itself and shows nothing if it's another provider's.
            GoogleDocumentsMenu(cloud: cloud)
        }
    }
}
