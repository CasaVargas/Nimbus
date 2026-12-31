import AppKit
import RcloneKit
import SwiftUI

/// Settings > Finder: which clouds are in Finder, how Finder and Nimbus
/// work together, and the defaults for network drives. These used to be
/// split between General and Advanced.
struct FinderSettingsView: View {
    /// Clouds to show instead of reading them from rclone, for previews
    /// and tests.
    var remotes: [Remote]?

    var body: some View {
        SettingsPane(tab: .finder, identifier: "settings-finder") {
            CloudsInFinderSection(fixed: remotes)
            FinderBehaviorSection()
            NetworkDriveDefaultsSection()
        }
    }
}

/// Each cloud with whether it's in Finder. A cloud that isn't gets the
/// pane's one primary button.
private struct CloudsInFinderSection: View {
    let fixed: [Remote]?
    @Environment(AppSettings.self) private var settings
    @Environment(RcloneDaemon.self) private var daemon
    @Environment(ProviderDirectory.self) private var providers: ProviderDirectory?
    @Environment(FileProviderBridge.self) private var bridge: FileProviderBridge?
    @Environment(MountConfigStore.self) private var mountConfigs: MountConfigStore?
    @Environment(FinderModeModel.self) private var finderMode: FinderModeModel?
    @Environment(CloudMonitor.self) private var monitor: CloudMonitor?

    @State private var remotes: [Remote]?
    @State private var adding: String?
    @State private var finderError: NimbusError?

    var body: some View {
        FormSection(
            title: LocalizedStringResource("Your clouds in Finder", comment: "Heading in Settings > Finder above the list of clouds and whether each shows in Finder."),
            footer: "Shown clouds appear under Locations in Finder's sidebar. To take one out of Finder, open it in Nimbus."
        ) {
            if let remotes = fixed ?? remotes {
                if remotes.isEmpty {
                    Text("No clouds yet. Add one in Nimbus and it shows up here.",
                         comment: "In Settings > Finder when there are no clouds at all.")
                        .font(DesignSystem.Typography.body)
                        .foregroundStyle(.themeText(.secondary))
                } else {
                    ForEach(remotes, id: \.name) { remote in
                        row(for: remote)
                            .finderOptions(for: remote.name)
                    }
                }
            } else {
                HStack(spacing: DesignSystem.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Loading clouds…", comment: "Status while Settings > Finder reads the list of clouds.")
                        .font(DesignSystem.Typography.body)
                        .foregroundStyle(.themeText(.secondary))
                }
            }
        }
        .task(id: daemon.status) { await load() }
        // Clouds were added, removed or read again while this is open.
        .onChange(of: monitor?.capabilitiesRevision) { Task { await load() } }
        .alert(
            "Couldn't update Finder",
            isPresented: Binding(get: { finderError != nil }, set: { if !$0 { finderError = nil } }),
            presenting: finderError
        ) { _ in
            Button("OK", role: .cancel) { finderError = nil }
        } message: { error in
            Text(verbatim: error.message)
        }
    }

    private func row(for remote: Remote) -> some View {
        let shown = FinderIntegration.isShown(remote: remote.name, settings: settings)
        return HStack(spacing: DesignSystem.Spacing.m) {
            LogoTile(provider: remote.type, size: .small)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: remote.name)
                    .font(DesignSystem.Stratosphere.Typography.label)
                    .foregroundStyle(.themeText(.primary))
                Text(verbatim: providerName(remote.type))
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(.themeText(.tertiary))
                if shown, finderMode?.combine == true, let drive = DriveAssignments.drive(for: remote.name) {
                    Text(verbatim: FinderModeModel.staysSeparateNote(driveName: drive.name))
                        .font(DesignSystem.Typography.caption)
                        .foregroundStyle(.themeText(.secondary))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if shown {
                FinderBadge()
            } else if adding == remote.name {
                ProgressView().controlSize(.small)
            } else {
                Button(String(localized: "Show in Finder", comment: "Button or row that adds a cloud to Finder, so its files appear there. Not for showing a file in its folder.")) {
                    Task { await show(remote.name) }
                }
                .buttonStyle(.primaryPill(.small))
                .disabled(bridge == nil || adding != nil)
            }
        }
        .frame(minHeight: 30)
        .accessibilityElement(children: .combine)
    }

    private func providerName(_ type: String) -> String {
        guard let providers else { return type }
        return CloudNaming.providerName(forType: type, directory: providers)
    }

    private func load() async {
        guard fixed == nil, daemon.status == .connected else { return }
        let model = RemotesViewModel(client: daemon.client)
        await model.loadRemotes()
        remotes = model.remotes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func show(_ name: String) async {
        guard let bridge else { return }
        adding = name
        defer { adding = nil }
        do {
            try await FinderIntegration.show(remote: name, settings: settings, bridge: bridge)
            if let mountConfigs {
                FinderIntegration.ensureConfig(remote: name, store: mountConfigs, settings: settings)
            }
        } catch {
            finderError = NimbusError.classify(error)
        }
    }
}

private struct FinderBadge: View {
    @Environment(\.stratosphere) private var palette

    var body: some View {
        HStack(spacing: 5) {
            SettingsStatusDot(color: palette.ok.color, size: 7)
            Text("In Finder", comment: "Small badge on a cloud that is shown in Finder.")
        }
        .font(DesignSystem.Stratosphere.Typography.chip)
        .foregroundStyle(palette.textSecondary.color)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Capsule().fill(palette.chipFill.color))
    }
}

/// What happens with clouds added later, and Finder waking Nimbus.
private struct FinderBehaviorSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        FormSection(
            title: LocalizedStringResource("Finder behavior", comment: "Heading in Settings > Finder above how Nimbus and Finder work together."),
            footer: nil
        ) {
            FormRow(label: "Show new clouds in Finder",
                    help: "Clouds you already have keep their own setting. Change one from its page in Nimbus.") {
                Toggle("", isOn: $settings.addNewRemotesToFinder)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Show new clouds in Finder")
            }
            .icon("plus.rectangle.on.folder")
            CombineLocationsRow()
            FormRow(label: "Open Nimbus when a drive is used in Finder",
                    help: "If Nimbus isn't running, it opens in the menu bar so your Finder drives work.") {
                Toggle("", isOn: $settings.opensAppFromFinder)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Open Nimbus when a drive is used in Finder")
            }
            .icon("macwindow.badge.plus")
            .onChange(of: settings.opensAppFromFinder) { _, opens in
                // The extension can't read Nimbus's preferences.
                NimbusWake.writePrefs(opensApp: opens, in: AppGroup.containerURL)
            }
            RefreshOpenFoldersRow()
        }
    }
}

/// Refresh Open Folders: asks Finder which folders it shows, which macOS
/// has the person allow first.
private struct RefreshOpenFoldersRow: View {
    @Environment(AppSettings.self) private var settings
    /// Optional so a host without it (a preview) shows no permission hint.
    @Environment(OpenFolderRefresher.self) private var refresher: OpenFolderRefresher?

    private static var label: String {
        String(localized: "Refresh folders open in Finder",
               comment: "Setting in Settings > Finder. On: folders shown in a Finder window are checked for changes every few seconds.")
    }

    var body: some View {
        @Bindable var settings = settings

        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            FormRow(labelText: Self.label,
                    helpText: String(localized: "Changes made elsewhere show up in the folder you're looking at. macOS asks you to let Nimbus control Finder.",
                                     comment: "Under the Refresh folders open in Finder setting.")) {
                Toggle("", isOn: $settings.refreshesOpenFinderFolders)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel(Self.label)
            }
            .icon("arrow.clockwise")
            if settings.refreshesOpenFinderFolders, refresher?.needsPermission == true {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text("Allow Nimbus to control Finder in Privacy & Security, under Automation.",
                         comment: "Shown under the Refresh folders open in Finder setting while macOS doesn't allow it. Automation is the name of a list in System Settings.")
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(.themeText(.secondary))
                    Button(String(localized: "Open Privacy Settings", comment: "Button that opens the Automation list in System Settings.")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                    }
                }
                .padding(.leading, 40)
            }
        }
    }
}

/// Combine clouds into one Finder location (#244): asks before switching,
/// then says what the switch reported. Off and disabled while new Finder
/// drives go on an external drive: the one location is on this Mac.
private struct CombineLocationsRow: View {
    @Environment(FinderModeModel.self) private var model: FinderModeModel?
    @Environment(AppSettings.self) private var settings

    private static var label: String {
        String(localized: "Combine clouds into one Finder location",
               comment: "Setting in Settings > Finder. On: every cloud shown in Finder is a folder in one Finder location instead of a location of its own.")
    }

    var body: some View {
        if let model {
            row(model)
        }
    }

    private func row(_ model: FinderModeModel) -> some View {
        // A drive chosen while the option is on (an older Nimbus) leaves it
        // on, so it can still be turned off.
        let reason = model.combine ? nil : FinderModeModel.disabledReason(driveName: driveName)
        let help = reason ?? String(localized: "Each cloud is a folder in one location, \(FinderModeModel.locationName), instead of a location of its own.",
                                    comment: "Under Combine clouds into one Finder location in Settings > Finder. The text is the location's name, All Clouds, which isn't translated.")
        return FormRow(labelText: Self.label, helpText: help) {
            HStack(spacing: DesignSystem.Spacing.s) {
                if model.isSwitching {
                    ProgressView().controlSize(.small)
                }
                Toggle("", isOn: Binding(get: { model.combine }, set: { model.request($0) }))
                    .settingsSwitch()
                    .labelsHidden()
                    .disabled(reason != nil || model.isSwitching)
                    .accessibilityLabel(Self.label)
            }
        }
        .icon("square.stack.3d.up")
        .task { model.refresh() }
        .alert(
            confirmTitle(model),
            isPresented: Binding(get: { model.confirming != nil }, set: { if !$0 { model.confirming = nil } }),
            presenting: model.confirming
        ) { target in
            Button(target
                   ? String(localized: "Combine", comment: "Button that confirms turning on Combine clouds into one Finder location.")
                   : String(localized: "Separate", comment: "Button that confirms turning off Combine clouds into one Finder location, giving each cloud its own Finder location again.")) {
                // `target`, not `model.confirming`: closing the alert has
                // cleared that by the time the task runs.
                Task { await model.confirm(target) }
            }
            Button("Cancel", role: .cancel) { model.confirming = nil }
        } message: { _ in
            Text("Files you downloaded are downloaded again when you open them. Files set to Keep Downloaded stay downloaded.",
                 comment: "In the question before turning Combine clouds into one Finder location on or off.")
        }
        .background {
            // The report's alert on a view of its own, apart from the question's.
            Color.clear
                .alert(
                    model.report?.title ?? "",
                    isPresented: Binding(get: { model.report != nil }, set: { if !$0 { model.report = nil } }),
                    presenting: model.report
                ) { report in
                    if report.canRetry {
                        Button(String(localized: "Try Again", comment: "Button that tries switching Combine clouds into one Finder location again.")) {
                            Task { await model.retry() }
                        }
                        Button("Cancel", role: .cancel) { model.report = nil }
                    } else {
                        if !report.keptAt.isEmpty {
                            Button(String(localized: "Show Kept Changes in Finder", defaultValue: "Show in Finder", comment: "Button that shows the folders where macOS kept changes that weren't uploaded.")) {
                                NSWorkspace.shared.activateFileViewerSelecting(report.keptAt)
                                model.report = nil
                            }
                        }
                        Button("OK", role: .cancel) { model.report = nil }
                    }
                } message: { report in
                    Text(verbatim: report.message)
                }
        }
    }

    private func confirmTitle(_ model: FinderModeModel) -> String {
        model.confirming == false
            ? String(localized: "Give each cloud its own Finder location?",
                     comment: "Title of the question before turning off Combine clouds into one Finder location.")
            : String(localized: "Combine your clouds into one Finder location?",
                     comment: "Title of the question before turning on Combine clouds into one Finder location.")
    }

    private var driveName: String? {
        settings.externalStoragePath.isEmpty ? nil : URL(fileURLWithPath: settings.externalStoragePath).lastPathComponent
    }
}

/// Defaults for NFS network drives: most people use Show in Finder, and
/// these only apply to drives added later.
private struct NetworkDriveDefaultsSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings

        FormSection(
            title: "Network drives",
            footer: "Applies to network drives you add later. Most people use Show in Finder instead."
        ) {
            FormRow(label: "Access for new network drives", help: nil) {
                SettingsSegmented(
                    label: String(localized: "Access for new network drives"),
                    options: [
                        .init(value: MountAccessDefault.readWrite, title: String(localized: "Read & write")),
                        .init(value: .readOnly, title: String(localized: "Read only")),
                    ],
                    selection: $settings.newMountAccess
                )
            }
            .icon("externaldrive.connected.to.line.below")
            FormRow(label: "Connect new network drives at login", help: nil) {
                Toggle("", isOn: $settings.newMountAutoMount)
                    .settingsSwitch()
                    .labelsHidden()
                    .accessibilityLabel("Connect new network drives at login")
            }
            .icon("power")
        }
    }
}

#Preview {
    FinderSettingsView(remotes: [
        Remote(name: "Personal", type: "drive", config: [:]),
        Remote(name: "Work", type: "onedrive", config: [:]),
        Remote(name: "Photo Archive", type: "b2", config: [:]),
    ])
        .environment(AppSettings())
        .environment(RcloneDaemon())
        .frame(width: 688, height: 640)
        .background(StratosphereBackdrop())
}
