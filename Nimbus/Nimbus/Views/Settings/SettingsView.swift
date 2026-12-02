import RcloneKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Hashable {
    case general
    case finder
    case transfers
    case storage
    case advanced
    case about

    var title: String {
        switch self {
        case .general:
            String(localized: "Settings general tab", defaultValue: "General",
                   comment: "Name of the Settings tab for everyday preferences.")
        case .finder:
            String(localized: "Settings Finder tab", defaultValue: "Finder",
                   comment: "Name of the Settings tab for which clouds show in Finder and how Finder drives behave. Finder is the macOS app.")
        case .transfers:
            String(localized: "Settings transfers tab", defaultValue: "Transfers",
                   comment: "Name of the Settings tab for copy speed, conflicts and notifications. Not the list of transfers.")
        case .storage:
            String(localized: "Settings storage tab", defaultValue: "Storage",
                   comment: "Name of the Settings tab that shows how much space downloaded files take on this Mac.")
        case .advanced:
            String(localized: "Settings advanced tab", defaultValue: "Advanced",
                   comment: "Name of the Settings tab for the connection engine, saved sign-ins and troubleshooting.")
        case .about:
            String(localized: "Settings about tab", defaultValue: "About",
                   comment: "Name of the Settings tab that says what Nimbus is and who made it.")
        }
    }

    /// The sentence under the pane's name.
    var subtitle: String {
        switch self {
        case .general:
            String(localized: "Nimbus opens when you log in and keeps your clouds a click away.",
                   comment: "Sentence under the name of Settings > General.")
        case .finder:
            String(localized: "Which clouds show in Finder, and how their drives behave.",
                   comment: "Sentence under the name of Settings > Finder. Finder is the macOS app.")
        case .transfers:
            String(localized: "How fast Nimbus copies, and what it does when files collide.",
                   comment: "Sentence under the name of Settings > Transfers. Collide: a file with the same name is already there.")
        case .storage:
            String(localized: "Space that downloaded copies of your cloud files take on this Mac.",
                   comment: "Sentence under the name of Settings > Storage.")
        case .advanced:
            String(localized: "The engine under Nimbus, and tools for when something goes wrong.",
                   comment: "Sentence under the name of Settings > Advanced. The engine is rclone, which talks to the clouds.")
        case .about:
            String(localized: "Free and open source, from a one-person studio.",
                   comment: "Sentence under the name of Settings > About. The studio is CasaVargas.")
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape.fill"
        case .finder: "folder.fill"
        case .transfers: "arrow.up.arrow.down"
        case .storage: "internaldrive.fill"
        case .advanced: "slider.horizontal.3"
        case .about: "info"
        }
    }

    /// The pane's colour: its sidebar tile and its header.
    var color: DesignSystem.Stratosphere.CloudColor {
        switch self {
        case .general: DesignSystem.Stratosphere.CloudColors.settings
        case .finder: DesignSystem.Stratosphere.CloudColor(0x4C9BFF, 0x2563FF)
        case .transfers: DesignSystem.Stratosphere.CloudColors.backups
        case .storage: DesignSystem.Stratosphere.CloudColor(0xFFB340, 0xFF6A3D)
        case .advanced: DesignSystem.Stratosphere.CloudColors.copy
        case .about: DesignSystem.Stratosphere.CloudColor(0xFF7EB6, 0xD9408A)
        }
    }
}

struct SettingsView: View {
    private let generalModel: GeneralSettingsModel
    private let storageModel: DownloadedStorageModel?
    private let locationModel: StorageLocationModel?
    private let finderRemotes: [Remote]?
    private let autoFreeRules: Binding<[String: AutoFreeRule]>?
    @State private var selectedTab: SettingsTab?
    @State private var columns: NavigationSplitViewVisibility

    static let windowSize = CGSize(width: 900, height: 640)

    init(generalModel: GeneralSettingsModel = GeneralSettingsModel(),
         storageModel: DownloadedStorageModel? = nil,
         locationModel: StorageLocationModel? = nil,
         initialTab: SettingsTab = .general,
         finderRemotes: [Remote]? = nil,
         showsSidebar: Bool = true,
         autoFreeRules: Binding<[String: AutoFreeRule]>? = nil) {
        self.generalModel = generalModel
        self.finderRemotes = finderRemotes
        self.storageModel = storageModel
        self.locationModel = locationModel
        _selectedTab = State(initialValue: initialTab)
        // Snapshot tests hide the sidebar: an AppKit-backed sidebar List draws
        // differently, or not at all, depending on the Mac that renders it.
        _columns = State(initialValue: showsSidebar ? .all : .detailOnly)
        self.autoFreeRules = autoFreeRules
    }

    /// The tabs on offer: Storage only when there is a model for it.
    var tabs: [SettingsTab] {
        SettingsTab.allCases.filter { $0 != .storage || storageModel != nil }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SettingsSidebar(tabs: tabs, selection: $selectedTab)
                .navigationSplitViewColumnWidth(212)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            pane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .accessibilityIdentifier("settings-shell")
        .toolbar(removing: .title)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        // The same backdrop as the main window, behind the sidebar and the
        // title bar too.
        .containerBackground(for: .window) { StratosphereBackdrop() }
        // Drawn here too: hosts that ignore the container background (Xcode
        // previews, snapshot windows) would otherwise show plain grey.
        .background { StratosphereBackdrop() }
        .toolbarBackground(.hidden, for: .windowToolbar)
    }
}

extension SettingsView {
    @ViewBuilder
    fileprivate var pane: some View {
        switch selectedTab ?? .general {
        case .general: GeneralSettingsView()
        case .finder: FinderSettingsView(remotes: finderRemotes)
        case .transfers: TransferSettingsView()
        case .storage:
            if let storageModel { StorageSettingsView(model: storageModel, location: locationModel, autoFreeRules: autoFreeRules) }
        case .advanced: AdvancedSettingsView(storageModel: generalModel)
        case .about: AboutSettingsView()
        }
    }
}

/// The pane list, grouped like the main window's sidebar, with the app and
/// its version at the foot.
private struct SettingsSidebar: View {
    let tabs: [SettingsTab]
    @Binding var selection: SettingsTab?

    var body: some View {
        List(selection: $selection) {
            ForEach(groups, id: \.self) { group in
                Section {
                    ForEach(group, id: \.self) { tab in
                        SettingsSidebarLabel(tab: tab)
                            .tag(tab)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // The window's backdrop shows through the sidebar.
        .scrollContentBackground(.hidden)
        .accessibilityLabel(String(localized: "Settings sections", comment: "VoiceOver label of the tabs of the Settings window."))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SettingsSidebarFooter()
                .padding(DesignSystem.Spacing.s)
        }
    }

    /// General alone; then Finder, Transfers and Storage; then Advanced and About.
    private var groups: [[SettingsTab]] {
        [[.general], [.finder, .transfers, .storage], [.advanced, .about]]
            .map { $0.filter(tabs.contains) }
            .filter { !$0.isEmpty }
    }
}

private struct SettingsSidebarLabel: View {
    let tab: SettingsTab

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            IconTile(systemImage: tab.systemImage, color: tab.color)
            Text(verbatim: tab.title)
                .font(DesignSystem.Stratosphere.Typography.control)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct SettingsSidebarFooter: View {
    @Environment(\.stratosphere) private var palette

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Nimbus")
                    .font(DesignSystem.Stratosphere.Typography.actionSmall)
                    .foregroundStyle(palette.textPrimary.color)
                Text(verbatim: AboutSettingsSection.versionLine(
                    version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String))
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(palette.textTertiary.color)
            }
            Spacer(minLength: 0)
        }
        .padding(DesignSystem.Spacing.s + 2)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.chipFill.color))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.glassBorder.color, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// A Settings switch: the system switch in the theme's action blue.
    func settingsSwitch() -> some View {
        toggleStyle(.switch)
            .tint(DesignSystem.Stratosphere.Palette.dark.actionTop.color)
    }
}

#Preview("General") { SettingsPreview(tab: .general) }
#Preview("Finder") { SettingsPreview(tab: .finder) }
#Preview("Transfers") { SettingsPreview(tab: .transfers) }
#Preview("Advanced") { SettingsPreview(tab: .advanced) }
#Preview("About") { SettingsPreview(tab: .about) }

private struct SettingsPreview: View {
    let tab: SettingsTab
    @State private var settings = AppSettings()

    var body: some View {
        SceneAppearanceRoot(settings: settings) {
            SettingsView(initialTab: tab, finderRemotes: [
                Remote(name: "Personal", type: "drive", config: [:]),
                Remote(name: "Work", type: "onedrive", config: [:]),
            ])
            .environment(RcloneDaemon())
            .environment(LaunchAtLoginService(refreshOnInit: false))
            .environment(BackgroundBackupsService(refreshOnInit: false))
        }
    }
}
