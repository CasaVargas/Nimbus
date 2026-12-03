import AppKit
import SwiftUI

/// Everyday preferences: how Nimbus looks, how it starts, when it lets go of
/// its connection, and updates. Finder settings live in Finder; the engine
/// and troubleshooting in Advanced.
struct GeneralSettingsView: View {
    var body: some View {
        SettingsPane(tab: .general, identifier: "settings-general") {
            AppearanceSection()
            StartupSection()
            ConnectionAndUpdatesSection()
        }
    }
}

// MARK: - Appearance

private struct AppearanceSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        FormSection(title: LocalizedStringResource("Appearance", comment: "Setting: light, dark, or the same as macOS."), footer: nil) {
            HStack(spacing: DesignSystem.Spacing.m + 2) {
                AppearanceChoice(appearance: .system, selection: $settings.appearance)
                AppearanceChoice(appearance: .light, selection: $settings.appearance)
                AppearanceChoice(appearance: .dark, selection: $settings.appearance)
            }
            .padding(.bottom, DesignSystem.Spacing.xs)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(String(localized: "Appearance", comment: "Setting: light, dark, or the same as macOS."))
        }
    }
}

/// A small picture of the window in one appearance, with its name.
private struct AppearanceChoice: View {
    let appearance: Appearance
    @Binding var selection: Appearance
    @Environment(\.stratosphere) private var palette

    private var isSelected: Bool { selection == appearance }

    var body: some View {
        Button {
            selection = appearance
        } label: {
            VStack(spacing: DesignSystem.Spacing.s) {
                preview
                    .frame(height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? palette.actionTop.color : palette.glassBorder.color,
                                          lineWidth: isSelected ? 2 : 1)
                    }
                    .shadow(color: isSelected ? palette.actionGlow.color : .clear, radius: 8)
                Text(verbatim: title)
                    .font(DesignSystem.Stratosphere.Typography.chip)
                    .foregroundStyle(isSelected ? palette.textPrimary.color : palette.textSecondary.color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var title: String {
        switch appearance {
        case .system: String(localized: "System", comment: "Choice in the Appearance menu: the same appearance as macOS.")
        case .light: String(localized: "Light", comment: "Choice in the Appearance menu: the light appearance, not weight.")
        case .dark: String(localized: "Dark", comment: "Choice in the Appearance menu: the dark appearance.")
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch appearance {
        case .light: MiniWindow(palette: .light)
        case .dark: MiniWindow(palette: .dark)
        case .system:
            ZStack {
                MiniWindow(palette: .light)
                MiniWindow(palette: .dark)
                    .mask(DiagonalHalf())
            }
        }
    }
}

/// The left-hand half of a rectangle, cut on a slant.
private struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: rect.origin)
            path.addLine(to: CGPoint(x: rect.midX + rect.width * 0.12, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX - rect.width * 0.12, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// The Nimbus window in miniature: backdrop, sidebar, a title bar and cards.
private struct MiniWindow: View {
    let palette: DesignSystem.Stratosphere.Palette

    var body: some View {
        let base = palette.backdrop.base
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: base.map(\.color.color), startPoint: .top, endPoint: .bottom)
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(palette.glassTop.over(base[0].color).color)
                    .frame(width: width * 0.3)
                    .padding(7)
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(palette.actionTop.color).frame(height: 10)
                    RoundedRectangle(cornerRadius: 4).fill(palette.glassTop.over(base[0].color).color).frame(height: 18)
                    RoundedRectangle(cornerRadius: 4).fill(palette.glassTop.over(base[0].color).color)
                        .frame(width: width * 0.32, height: 18)
                }
                .padding(.top, 10)
                .padding(.leading, width * 0.3 + 14)
                .padding(.trailing, 9)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Startup

private struct StartupSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LaunchAtLoginService.self) private var launchAtLogin

    var body: some View {
        @Bindable var settings = settings

        FormSection(title: LocalizedStringResource("Startup", comment: "Heading in Settings above how Nimbus opens: at login, in the Dock, for backups."), footer: nil) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                FormRow(labelText: String(localized: "Open at Login", comment: "Setting: Nimbus opens when the person logs in to the Mac."), help: nil) {
                    Toggle("", isOn: launchAtLoginBinding)
                        .settingsSwitch()
                        .labelsHidden()
                        .accessibilityLabel(String(localized: "Open at Login", comment: "Setting: Nimbus opens when the person logs in to the Mac."))
                }
                .icon("power")
                if let error = launchAtLogin.lastError {
                    Text(verbatim: error)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(DesignSystem.Color.semantic.statusError)
                        .padding(.leading, 40)
                        .accessibilityLabel(String(localized: "Open at Login error: \(error)", comment: "VoiceOver label of the error under the Open at Login setting. The text is the error."))
                }
            }
            FormRow(label: "Show in Dock", help: "When this is off, Nimbus lives in the menu bar only.") {
                Toggle("", isOn: $settings.showsDockIcon)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Show in Dock")
            }
            .icon("dock.rectangle")
            .onChange(of: settings.showsDockIcon) { _, shows in
                DockPolicy.settingChanged(to: shows)
            }
            RunBackupsWhenClosedRow()
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin.isEnabled },
            set: { isEnabled in
                if isEnabled {
                    launchAtLogin.register()
                } else {
                    Task { await launchAtLogin.unregister() }
                }
            }
        )
    }
}

/// Run Backups When Nimbus Is Closed (#72): registers the backups agent.
private struct RunBackupsWhenClosedRow: View {
    @Environment(BackgroundBackupsService.self) private var backgroundBackups

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            FormRow(label: "Run Backups When Nimbus Is Closed",
                    help: "Every 15 minutes, if Nimbus is closed, it opens in the background, runs any backups that are due, then quits.") {
                Toggle("", isOn: backgroundBackups.enabledBinding)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel(OpenAtLoginNote.runsWhenClosedLabel)
            }
            .icon("clock.arrow.circlepath")
            if backgroundBackups.needsApproval {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text("Allow Nimbus in Login Items so backups can run while it's closed.")
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(.themeText(.secondary))
                    Button("Open Login Items") { backgroundBackups.openLoginItems() }
                }
                .padding(.leading, 40)
            }
            if let error = backgroundBackups.lastError {
                Text(verbatim: error)
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(DesignSystem.Color.semantic.statusError)
                    .padding(.leading, 40)
                    .accessibilityLabel(String(localized: "Run Backups When Nimbus Is Closed error: \(error)",
                                               comment: "VoiceOver label of the error under the Run Backups When Nimbus Is Closed switch. The text is the error."))
            }
        }
        .task { backgroundBackups.refresh() }
    }
}

// MARK: - Connection and updates

/// Idle disconnect (spec 2026-11-14) and updates through Sparkle (#100).
private struct ConnectionAndUpdatesSection: View {
    @Environment(AppSettings.self) private var settings
    /// Optional so a host that has no updater (a preview) shows no update rows.
    @Environment(UpdaterService.self) private var updater: UpdaterService?
    @Environment(\.stratosphere) private var palette

    var body: some View {
        @Bindable var settings = settings

        FormSection(
            title: LocalizedStringResource("Connection and updates", comment: "Heading in Settings above when Nimbus disconnects while idle and how it checks for new versions."),
            footer: footer
        ) {
            FormRow(labelText: String(localized: "Disconnect when idle", comment: "Label of a menu: after how long without use Nimbus stops its connection engine. Followed by a choice such as After 5 minutes."),
                    helpText: String(localized: "Opening Nimbus or a drive in Finder connects again. Transfers, backups and network drives keep it connected.",
                                     comment: "Under the Disconnect when idle menu in Settings.")) {
                SettingsMenu(
                    label: String(localized: "Disconnect when idle", comment: "Label of a menu: after how long without use Nimbus stops its connection engine. Followed by a choice such as After 5 minutes."),
                    options: [
                        .init(value: IdleDisconnect.never, title: String(localized: "Never disconnect", defaultValue: "Never",
                                                                         comment: "Choice in the Disconnect when idle menu: Nimbus stays connected.")),
                        .init(value: .fiveMinutes, title: String(localized: "After 5 minutes")),
                        .init(value: .fifteenMinutes, title: String(localized: "After 15 minutes")),
                        .init(value: .thirtyMinutes, title: String(localized: "After 30 minutes")),
                        .init(value: .oneHour, title: String(localized: "After 1 hour")),
                    ],
                    selection: $settings.idleDisconnect
                )
            }
            .icon("moon.zzz")
            if let updater {
                FormRow(label: "Check for updates automatically", help: nil) {
                    Toggle("", isOn: Binding(
                        get: { updater.automaticallyChecks },
                        set: { updater.setAutomaticallyChecks($0) }
                    ))
                    .settingsSwitch()
                    .labelsHidden()
                    .disabled(!updater.isAvailable)
                    .accessibilityLabel("Check for updates automatically")
                }
                .icon("arrow.triangle.2.circlepath")
                FormRow(label: "Check for a new version", help: nil) {
                    Button(String(localized: "Check Now", comment: "Button that checks for a new version of Nimbus.")) { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                }
                .icon("sparkles")
            }
        }
    }

    private var footer: LocalizedStringKey? {
        guard let updater else { return nil }
        return updater.isAvailable
            ? "Nimbus looks for a new version on GitHub only when this is on or when you check."
            : "This build of Nimbus does not update itself."
    }
}

#Preview {
    GeneralSettingsView()
        .environment(AppSettings())
        .environment(LaunchAtLoginService())
        .environment(BackgroundBackupsService(refreshOnInit: false))
        .frame(width: 688, height: 640)
        .background(StratosphereBackdrop())
}
