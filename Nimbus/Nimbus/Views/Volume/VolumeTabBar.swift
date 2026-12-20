import SwiftUI

/// A cloud's four tabs, as a glass segmented control.
struct VolumeTabBar: View {
    @Binding var selection: VolumeTab

    private func tabs(withIcons: Bool) -> some View {
        GlassSegmented(
            options: VolumeTab.allCases.map { tab in
                let symbol = switch tab {
                case .files: "folder.fill"
                case .transfers: "arrow.up.arrow.down"
                case .finder: "macwindow"
                case .settings: "gearshape"
                }
                return .init(value: tab, title: tab.title, systemImage: withIcons ? symbol : nil)
            },
            selection: $selection
        )
    }

    var body: some View {
        HStack {
            ViewThatFits(in: .horizontal) {
                tabs(withIcons: true)
                tabs(withIcons: false)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Cloud sections", comment: "VoiceOver label of the tabs of a cloud's page: Files, Transfers, Finder, Settings."))
    }
}

/// The spacing and margins of a cloud's page: header, tabs, content. One
/// place, so the live pane and the screenshot previews can't drift.
struct VolumePaneLayout<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m, content: content)
            .padding(.horizontal, 20)
            .padding(.top, DesignSystem.Spacing.xs)
            .padding(.bottom, DesignSystem.Spacing.l)
    }
}

#Preview {
    @Previewable @State var tab: VolumeTab = .files
    VolumeTabBar(selection: $tab).padding().frame(width: 500).background { StratosphereBackdrop() }
}
