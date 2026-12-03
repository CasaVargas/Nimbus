import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// For people who want to see under the hood: the connection engine's
/// health, which rclone it runs, saved sign-ins, and troubleshooting.
/// Network-drive defaults moved to Finder.
struct AdvancedSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(RcloneDaemon.self) private var daemon
    @Environment(\.diagnosticsService) private var environmentDiagnosticsService
    @Environment(MountManager.self) private var mountManager: MountManager?
    @Environment(TransferStore.self) private var transferStore: TransferStore?
    @Environment(BackupRunner.self) private var backupRunner: BackupRunner?

    @State private var storageModel: GeneralSettingsModel
    @State private var encryptionModel: ConfigEncryptionModel
    @State private var showingFilePicker = false
    @State private var diagnosticsMessage: String?
    @State private var installer = RcloneInstaller()

    init(
        storageModel: GeneralSettingsModel = GeneralSettingsModel(),
        encryptionModel: ConfigEncryptionModel = ConfigEncryptionModel()
    ) {
        _storageModel = State(initialValue: storageModel)
        _encryptionModel = State(initialValue: encryptionModel)
    }

    var body: some View {
        SettingsPane(tab: .advanced, identifier: "settings-advanced") {
                DaemonSettingsSection(
                    status: daemon.status,
                    version: diagnosticsService.sanitizedRcloneVersion(daemon.rcloneVersion),
                    port: daemon.port,
                    restartRequired: daemon.restartRequired(for: settings.rcloneBinaryPath),
                    actionTitle: daemonActionTitle,
                    action: runDaemonAction
                )
                RcloneSettingsSection(
                    binaryPath: settings.rcloneBinaryPath,
                    version: diagnosticsService.sanitizedRcloneVersion(daemon.rcloneVersion),
                    showFilePicker: { showingFilePicker = true },
                    revealBinary: revealBinary,
                    update: isManagedRclone ? RcloneUpdateRow.Model(
                        phase: installer.phase,
                        check: { Task { await updateRclone() } }
                    ) : nil
                )
                SavedSignInsSection(
                    model: encryptionModel,
                    blockReason: ConfigEncryptionModel.blockReason(
                        state: encryptionModel.state,
                        connectedNetworkDrives: mountManager?.activeMounts.count ?? 0,
                        transfersRunning: !(transferStore?.activeTransfers.isEmpty ?? true),
                        backupsRunning: backupRunner?.isRunningAnything ?? false
                    ),
                    setLocked: setConfigLocked
                )
                DiagnosticsSettingsSection(
                    storageModel: storageModel,
                    message: diagnosticsMessage,
                    openLogs: diagnosticsService.openLogs,
                    copySystemInformation: copySystemInformation
                )
        }
        .task(id: settings.rcloneBinaryPath) {
            await encryptionModel.refresh(binaryPath: settings.rcloneBinaryPath)
        }
        .fileImporter(
            isPresented: $showingFilePicker,
            allowedContentTypes: [.unixExecutable]
        ) { result in
            if case .success(let url) = result {
                settings.rcloneBinaryPath = url.path
            }
        }
    }

    @MainActor
    private var diagnosticsService: DiagnosticsService {
        environmentDiagnosticsService ?? DiagnosticsService()
    }

    private var daemonActionTitle: String? {
        switch daemon.status {
        case .starting:
            nil
        case .idle, .asleep:
            String(localized: "Start", comment: "Button: starts the connection engine, or the copy or sync being previewed.")
        case .connected:
            daemon.restartRequired(for: settings.rcloneBinaryPath)
                ? String(localized: "Restart Now", comment: "Button that restarts the connection engine so it uses the rclone the person chose.")
                : String(localized: "Restart", comment: "Button that restarts the connection engine.")
        case .error:
            String(localized: "Retry")
        }
    }

    /// Only the copy Nimbus downloaded gets an update button; Homebrew
    /// updates its own.
    private var isManagedRclone: Bool {
        settings.rcloneBinaryPath == RcloneInstaller.managedBinaryPath
    }

    private func updateRclone() async {
        let installed = daemon.rcloneVersion.flatMap(RcloneRelease.parseVersion)
        guard await installer.update(installedVersion: installed) != nil else { return }
        await daemon.restart(
            binaryPath: settings.rcloneBinaryPath,
            bandwidthLimit: settings.bandwidthLimit,
            concurrentTransfers: settings.concurrentTransfers
        )
    }

    private func revealBinary() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: settings.rcloneBinaryPath)])
    }

    @MainActor
    private func runDaemonAction() {
        diagnosticsMessage = nil
        Task { @MainActor in
            switch daemon.status {
            case .starting:
                break
            case .idle, .asleep:
                await daemon.start(
                    binaryPath: settings.rcloneBinaryPath,
                    bandwidthLimit: settings.bandwidthLimit,
                    concurrentTransfers: settings.concurrentTransfers
                )
            case .connected, .error:
                await daemon.restart(
                    binaryPath: settings.rcloneBinaryPath,
                    bandwidthLimit: settings.bandwidthLimit,
                    concurrentTransfers: settings.concurrentTransfers
                )
            }
        }
    }

    @MainActor
    private func setConfigLocked(_ locked: Bool) {
        Task { @MainActor in
            await encryptionModel.setLocked(
                locked,
                binaryPath: settings.rcloneBinaryPath,
                stopEngine: { daemon.stop() },
                startEngine: {
                    await daemon.start(
                        binaryPath: settings.rcloneBinaryPath,
                        bandwidthLimit: settings.bandwidthLimit,
                        concurrentTransfers: settings.concurrentTransfers
                    )
                }
            )
        }
    }

    private func copySystemInformation() {
        let text = diagnosticsService.systemInformation(daemon: daemon)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        diagnosticsMessage = String(localized: "Copied system information.", comment: "Shown after system information was put on the clipboard.")
    }
}

/// The rclone version as text. An unknown version is its own whole string in
/// each place, never the word "Unknown" put into another sentence.
enum RcloneVersionText {
    static func row(_ version: String?) -> String {
        version ?? String(localized: "Unknown rclone version", defaultValue: "Unknown",
                          comment: "Shown as the rclone version in Settings > Advanced when it can't be read, such as while the engine is stopped.")
    }

    static func accessibility(_ version: String?) -> String {
        guard let version else {
            return String(localized: "rclone version Unknown",
                          comment: "VoiceOver label of the rclone version row when the version can't be read.")
        }
        return String(localized: "rclone version \(version)",
                      comment: "VoiceOver label of the rclone version row. The text is the version, such as v1.76.0.")
    }

    /// The line under the engine's status while it starts or runs.
    static func detail(version: String?, port: Int, connected: Bool) -> String {
        // The port as text: a number in a sentence gets a thousands separator.
        let port = String(port)
        switch (connected, version) {
        case (true, let version?):
            return String(localized: "rclone \(version) on port \(port)",
                          comment: "Detail under the connection engine's status. First: rclone's version. Second: the port number it listens on.")
        case (true, nil):
            return String(localized: "rclone Unknown on port \(port)",
                          comment: "Detail under the connection engine's status when rclone's version can't be read. The text is the port number it listens on.")
        case (false, let version?):
            return String(localized: "rclone \(version)",
                          comment: "Detail under the connection engine's status while it starts. The text is rclone's version.")
        case (false, nil):
            return String(localized: "rclone Unknown",
                          comment: "Detail under the connection engine's status while it starts, when rclone's version can't be read.")
        }
    }
}

private struct RcloneSettingsSection: View {
    let binaryPath: String
    let version: String?
    let showFilePicker: () -> Void
    let revealBinary: () -> Void
    var update: RcloneUpdateRow.Model?

    var body: some View {
        FormSection(
            title: "rclone",
            footer: update == nil ? nil : "Nimbus downloaded this rclone from rclone.org. It only checks for a newer one when you ask."
        ) {
            FormRow(label: "Location", help: nil) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text(verbatim: binaryPath)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(.themeText(.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Choose…", action: showFilePicker)
                    Button(String(localized: "Reveal", comment: "Button that shows the rclone program in Finder."), action: revealBinary)
                }
                .frame(maxWidth: 380, alignment: .trailing)
            }
            .icon("terminal")
            FormRow(label: "Version", help: nil) {
                Text(verbatim: RcloneVersionText.row(version))
                    .font(DesignSystem.Typography.body)
                    .foregroundStyle(.themeText(.secondary))
                    .accessibilityLabel(RcloneVersionText.accessibility(version))
            }
            .icon("number")
            if let update {
                RcloneUpdateRow(model: update)
            }
        }
    }
}

/// "Check for Update" for the rclone Nimbus downloaded, with the outcome.
struct RcloneUpdateRow: View {
    struct Model {
        let phase: RcloneInstaller.Phase
        let check: () -> Void
    }

    let model: Model

    var body: some View {
        FormRow(labelText: String(localized: "Updates", comment: "Heading or label above what checks for new versions, of Nimbus or of rclone. A noun."), help: nil) {
            HStack(spacing: DesignSystem.Spacing.s) {
                if model.phase.isBusy {
                    ProgressView().controlSize(.small)
                }
                if let status {
                    Text(verbatim: status)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(.themeText(.secondary))
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
                Button("Check for Update", action: model.check)
                    .disabled(model.phase.isBusy)
            }
            .frame(maxWidth: 380, alignment: .trailing)
        }
        .icon("arrow.down.circle")
    }

    private var status: String? { Self.statusText(for: model.phase) }

    static func statusText(for phase: RcloneInstaller.Phase) -> String? {
        switch phase {
        case .idle: nil
        case .checking:
            String(localized: "Checking rclone.org…")
        case .downloading(let version):
            String(localized: "Downloading \(version)…",
                   comment: "Status while the rclone update downloads. The text is the version number, such as 1.76.0.")
        case .verifying:
            String(localized: "Verifying…", comment: "Status while the rclone update is checked against its checksum.")
        case .installing:
            String(localized: "Installing…", comment: "Status while the rclone update is installed.")
        case .installed(let version):
            String(localized: "Updated to \(version).",
                   comment: "Status after rclone was updated. The text is the new version number, such as 1.76.0.")
        case .upToDate(let version):
            String(localized: "\(version) is the latest.",
                   comment: "Status when the rclone Nimbus downloaded is already the newest. The text is the version number, such as 1.76.0.")
        case .failed(let failure): failure.message
        }
    }
}

/// One status line for the engine that talks to every cloud, with the one
/// action that fits its state. Port and version are detail, not headline.
private struct DaemonSettingsSection: View {
    let status: RcloneDaemon.Status
    let version: String?
    let port: Int
    let restartRequired: Bool
    let actionTitle: String?
    let action: () -> Void

    @Environment(\.stratosphere) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            Text("Connection engine")
                .font(DesignSystem.Stratosphere.Typography.sectionTitle)
                .foregroundStyle(.themeText(.primary))
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .center, spacing: DesignSystem.Spacing.l) {
                statusLight
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: headline)
                        .font(DesignSystem.Stratosphere.Typography.sheetTitle)
                        .foregroundStyle(.themeText(.primary))
                        .lineLimit(2)
                    Text(verbatim: detail)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(restartRequired
                            ? AnyShapeStyle(DesignSystem.Color.semantic.statusWarning)
                            : AnyShapeStyle(.themeText(.secondary)))
                        .lineLimit(2)
                }
                Spacer(minLength: DesignSystem.Spacing.m)
                if let actionTitle {
                    Button(action: action) {
                        Label { Text(verbatim: actionTitle) } icon: { Image(systemName: "arrow.clockwise") }
                    }
                    .accessibilityLabel(actionTitle)
                }
            }
            .accessibilityElement(children: .contain)
            Text("Nimbus uses rclone to talk to your clouds. It starts with Nimbus and restarts on its own after most problems.")
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(.themeText(.tertiary))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignSystem.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard()
    }

    /// A dot in a soft halo of its own colour, or a spinner while starting.
    @ViewBuilder
    private var statusLight: some View {
        ZStack {
            Circle()
                .fill(dotColor.opacity(0.16))
                .frame(width: 46, height: 46)
                .shadow(color: dotColor.opacity(0.35), radius: 12)
            if case .starting = status {
                ProgressView().controlSize(.small)
            } else {
                SettingsStatusDot(color: dotColor, size: 14)
            }
        }
        .accessibilityHidden(true)
    }

    private var headline: String {
        switch status {
        case .idle: String(localized: "Stopped", comment: "Status of the connection engine: it is not running.")
        case .asleep: String(localized: "Asleep", comment: "Status of the connection engine: Nimbus stopped it because nothing was using it.")
        case .starting: String(localized: "Starting…", comment: "Status: the connection engine, a copy or a sync is starting.")
        case .connected: String(localized: "Running", comment: "Status of the connection engine: it is up.")
        case .error(let message): message
        }
    }

    private var detail: String {
        if restartRequired { return String(localized: "Restart to use the rclone you chose.") }
        switch status {
        case .connected:
            return RcloneVersionText.detail(version: version, port: port, connected: true)
        case .starting:
            return RcloneVersionText.detail(version: version, port: port, connected: false)
        case .idle: return String(localized: "Start it to reach your clouds.", comment: "Under the connection engine's status. It is the connection engine.")
        case .asleep: return String(localized: "Stopped while unused. It starts again when you use Nimbus or a drive in Finder.", comment: "Under the connection engine's status. The connection engine stopped because nothing used it.")
        case .error: return String(localized: "Try again, or choose a different rclone below.")
        }
    }

    private var dotColor: Color {
        switch status {
        case .connected: palette.ok.color
        case .error: palette.error.color
        case .idle, .starting, .asleep: palette.muted.color
        }
    }
}

/// Whether rclone.conf keeps sign-ins in plain text or locked with a key in
/// the Keychain (#67). Locking costs plain `rclone` CLI use, so the section
/// shows the one environment variable the CLI then needs.
private struct SavedSignInsSection: View {
    let model: ConfigEncryptionModel
    let blockReason: String?
    let setLocked: (Bool) -> Void

    var body: some View {
        FormSection(title: "Saved sign-ins", footer: nil) {
            FormRow(labelText: String(localized: "Lock with Keychain", comment: "Setting: the sign-ins in rclone.conf are encrypted with a key kept in the Keychain."), help: nil) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    if model.activity != .idle {
                        ProgressView().controlSize(.small)
                    }
                    Toggle("", isOn: Binding(
                        get: { model.isLocked },
                        set: { setLocked($0) }
                    ))
                    .settingsSwitch()
                    .labelsHidden()
                    .disabled(model.state == nil || model.activity != .idle || blockReason != nil)
                    .accessibilityLabel("Lock saved sign-ins with Keychain")
                }
            }
            .icon("lock.fill")
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                Text(verbatim: explanation)
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(.themeText(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                if model.isLocked {
                    HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.s) {
                        Text(verbatim: model.password.exportLine)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.themeText(.primary))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(action: copyExportLine) { Text("Copy", comment: "Button that puts text on the clipboard") }
                            .accessibilityLabel(String(localized: "Copy the rclone command line setting", comment: "VoiceOver label of a button that puts the setting on the clipboard. Copy is a verb."))
                    }
                }
                if let note {
                    Text(verbatim: note.text)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(note.isError ? DesignSystem.Color.semantic.statusError
                                                      : DesignSystem.Color.semantic.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, DesignSystem.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var explanation: String {
        switch model.activity {
        case .locking: return String(localized: "Locking rclone.conf. The connection engine restarts…")
        case .unlocking: return String(localized: "Unlocking rclone.conf. The connection engine restarts…")
        case .idle: break
        }
        if model.isLocked {
            return String(localized: "Sign-ins in rclone.conf are encrypted with a key in your Keychain. To use the rclone command line, set:",
                          comment: "Explanation under the Lock with Keychain switch. A line of Terminal text follows it.")
        }
        if model.state == .lockedWithoutKey {
            return String(localized: "Sign-ins in rclone.conf are encrypted, but not with a key in your Keychain. To unlock it, run rclone config encryption remove in Terminal with its password, then reopen Settings.",
                          comment: "Explanation under the Lock with Keychain switch. “rclone config encryption remove” is a command the person types in Terminal and stays as it is.")
        }
        return String(localized: "Sign-ins are saved in rclone.conf as plain text, where the rclone command line can read them. Locking encrypts them with a key kept in your Keychain.")
    }

    private var note: (text: String, isError: Bool)? {
        if let error = model.errorMessage { return (error, true) }
        if model.activity == .idle, let blockReason { return (blockReason, model.state == .lockedWithoutKey) }
        return nil
    }

    private func copyExportLine() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.password.exportLine, forType: .string)
    }
}

private struct DiagnosticsSettingsSection: View {
    let storageModel: GeneralSettingsModel
    let message: String?
    let openLogs: () -> Void
    let copySystemInformation: () -> Void

    var body: some View {
        FormSection(
            title: "Troubleshooting",
            footer: "System information leaves out cloud names, passwords, and file paths."
        ) {
            FinderChangeRecordsRow(model: storageModel)
            FormRow(labelText: String(localized: "Logs", comment: "Label of the row with the button that opens Nimbus's logs. A noun."), help: nil) {
                Button(String(localized: "Open in Console", comment: "Button that opens Nimbus's logs in macOS's Console app."), action: openLogs)
                    .accessibilityLabel(String(localized: "Open logs in Console", comment: "VoiceOver label of the button that opens Nimbus's logs in macOS's Console app."))
            }
            .icon("doc.text.magnifyingglass")
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                FormRow(label: "System information", help: nil) {
                    Button(action: copySystemInformation) { Text("Copy", comment: "Button that puts text on the clipboard") }
                        .accessibilityLabel(String(localized: "Copy system information", comment: "VoiceOver label of a button that puts system information on the clipboard. Copy is a verb."))
                }
                .icon("info.circle")
                if let message {
                    Text(verbatim: message)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(.themeText(.secondary))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityLabel(message)
                }
            }
        }
    }
}

#Preview {
    AdvancedSettingsView(storageModel: GeneralSettingsModel(cacheUsage: .available(4_200_000)))
        .environment(AppSettings())
        .environment(RcloneDaemon())
        .environment(\.diagnosticsService, DiagnosticsService())
        .frame(width: 688, height: 640)
        .background(StratosphereBackdrop())
}
