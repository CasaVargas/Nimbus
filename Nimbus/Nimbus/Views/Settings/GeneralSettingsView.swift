import AppKit
import SwiftUI

/// Everyday preferences: how Nimbus starts and looks, what happens to clouds
/// you add later, and About. Network-drive defaults and troubleshooting live
/// in Advanced.
struct GeneralSettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                ApplicationSettingsSection()
                ConnectionSection()
                NewCloudsSection()
                UpdatesSection()
            }
            .padding(DesignSystem.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
        .accessibilityIdentifier("settings-general")
    }
}

private struct ApplicationSettingsSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LaunchAtLoginService.self) private var launchAtLogin

    var body: some View {
        @Bindable var settings = settings

        FormSection(title: "Nimbus", footer: nil) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                FormRow(labelText: String(localized: "Open at Login", comment: "Setting: Nimbus opens when the person logs in to the Mac."), help: nil) {
                    Toggle("", isOn: launchAtLoginBinding)
                        .settingsSwitch()
                        .labelsHidden()
                        .accessibilityLabel(String(localized: "Open at Login", comment: "Setting: Nimbus opens when the person logs in to the Mac."))
                }
                if let error = launchAtLogin.lastError {
                    Text(verbatim: error)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(DesignSystem.Color.semantic.statusError)
                        .accessibilityLabel(String(localized: "Open at Login error: \(error)", comment: "VoiceOver label of the error under the Open at Login setting. The text is the error."))
                }
            }
            RunBackupsWhenClosedRow()
            FormRow(label: "Show in Dock", help: "When this is off, Nimbus lives in the menu bar only.") {
                Toggle("", isOn: $settings.showsDockIcon)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Show in Dock")
            }
            .onChange(of: settings.showsDockIcon) { _, shows in
                DockPolicy.settingChanged(to: shows)
            }
            FormRow(labelText: String(localized: "Appearance", comment: "Setting: light, dark, or the same as macOS."), help: nil) {
                Picker(String(localized: "Appearance", comment: "Setting: light, dark, or the same as macOS."), selection: $settings.appearance) {
                    Text("System", comment: "Choice in the Appearance menu: the same appearance as macOS.").tag(Appearance.system)
                    Text("Light", comment: "Choice in the Appearance menu: the light appearance, not weight.").tag(Appearance.light)
                    Text("Dark", comment: "Choice in the Appearance menu: the dark appearance.").tag(Appearance.dark)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 120, alignment: .trailing)
                .accessibilityLabel(String(localized: "Appearance", comment: "Setting: light, dark, or the same as macOS."))
            }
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
            if backgroundBackups.needsApproval {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text("Allow Nimbus in Login Items so backups can run while it's closed.")
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(.themeText(.secondary))
                    Button("Open Login Items") { backgroundBackups.openLoginItems() }
                        .controlSize(.small)
                }
            }
            if let error = backgroundBackups.lastError {
                Text(verbatim: error)
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(DesignSystem.Color.semantic.statusError)
                    .accessibilityLabel(String(localized: "Run Backups When Nimbus Is Closed error: \(error)",
                                               comment: "VoiceOver label of the error under the Run Backups When Nimbus Is Closed switch. The text is the error."))
            }
        }
        .task { backgroundBackups.refresh() }
    }
}

/// Idle disconnect and reconnecting from Finder (spec 2026-11-14).
private struct ConnectionSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        FormSection(
            title: "Connection",
            footer: "While Nimbus is disconnected, opening Nimbus or a drive in Finder connects again. Transfers, backups and network drives keep it connected."
        ) {
            FormRow(labelText: String(localized: "Disconnect when idle", comment: "Label of a menu: after how long without use Nimbus stops its connection engine. Followed by a choice such as After 5 minutes."), help: nil) {
                Picker(String(localized: "Disconnect when idle", comment: "Label of a menu: after how long without use Nimbus stops its connection engine. Followed by a choice such as After 5 minutes."), selection: $settings.idleDisconnect) {
                    Text(verbatim: String(localized: "Never disconnect", defaultValue: "Never",
                                          comment: "Choice in the Disconnect when idle menu: Nimbus stays connected."))
                        .tag(IdleDisconnect.never)
                    Text("After 5 minutes").tag(IdleDisconnect.fiveMinutes)
                    Text("After 15 minutes").tag(IdleDisconnect.fifteenMinutes)
                    Text("After 30 minutes").tag(IdleDisconnect.thirtyMinutes)
                    Text("After 1 hour").tag(IdleDisconnect.oneHour)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 160, alignment: .trailing)
                .accessibilityLabel(String(localized: "Disconnect when idle", comment: "Label of a menu: after how long without use Nimbus stops its connection engine. Followed by a choice such as After 5 minutes."))
            }
            FormRow(label: "Open Nimbus when a drive is used in Finder",
                    help: "If Nimbus isn't running, it opens in the menu bar so your Finder drives work.") {
                Toggle("", isOn: $settings.opensAppFromFinder)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Open Nimbus when a drive is used in Finder")
            }
            .onChange(of: settings.opensAppFromFinder) { _, opens in
                // The extension can't read Nimbus's preferences.
                NimbusWake.writePrefs(opensApp: opens, in: AppGroup.containerURL)
            }
        }
    }
}

private struct NewCloudsSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        FormSection(
            title: LocalizedStringResource("New clouds", comment: "Heading in Settings above what happens with clouds added from now on."),
            footer: "Clouds you already have keep their own setting. Change one from its page in Nimbus."
        ) {
            FormRow(label: "Show new clouds in Finder", help: nil) {
                Toggle("", isOn: $settings.addNewRemotesToFinder)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Show new clouds in Finder")
            }
        }
    }
}

/// Updates through Sparkle (#100). Off until the user turns them on.
private struct UpdatesSection: View {
    /// Optional so a host that has no updater (a preview) shows no section.
    @Environment(UpdaterService.self) private var updater: UpdaterService?

    var body: some View {
        if let updater {
            FormSection(
                title: LocalizedStringResource("Updates", comment: "Heading or label above what checks for new versions, of Nimbus or of rclone. A noun."),
                footer: updater.isAvailable
                    ? "Nimbus looks for a new version on GitHub only when this is on or when you check."
                    : "This build of Nimbus does not update itself."
            ) {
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
                FormRow(label: "Check for a new version", help: nil) {
                    Button(String(localized: "Check Now", comment: "Button that checks for a new version of Nimbus.")) { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                }
            }
        }
    }
}

#Preview {
    GeneralSettingsView()
        .environment(AppSettings())
        .environment(LaunchAtLoginService())
        .environment(BackgroundBackupsService(refreshOnInit: false))
        .frame(width: 680, height: 520)
}
