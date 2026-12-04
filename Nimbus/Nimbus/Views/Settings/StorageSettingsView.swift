import ServiceManagement
import SwiftUI

/// Settings → Storage: where new Finder drives keep their files (#206), how
/// much each Finder drive's downloaded files take, and removing those
/// downloads. Files stay in the cloud and in Finder; they download again
/// when opened.
struct StorageSettingsView: View {
    @State private var model: DownloadedStorageModel
    private let location: StorageLocationModel?
    /// Each cloud's rule for freeing downloads on its own (#207). nil hides
    /// the menu.
    private let autoFreeRules: Binding<[String: AutoFreeRule]>?
    @State private var confirmation: Confirmation?
    /// Each cloud's provider, for its logo and colour. Empty until read,
    /// and in hosts without a daemon.
    @State private var providerTypes: [String: String] = [:]
    @Environment(RcloneDaemon.self) private var daemon: RcloneDaemon?
    @Environment(\.stratosphere) private var palette

    private enum Confirmation: Identifiable {
        case drive(String)
        case all
        var id: String {
            switch self {
            case .drive(let remote): "drive:\(remote)"
            case .all: "all"
            }
        }
    }

    init(model: DownloadedStorageModel, location: StorageLocationModel? = nil,
         autoFreeRules: Binding<[String: AutoFreeRule]>? = nil) {
        _model = State(initialValue: model)
        self.location = location
        self.autoFreeRules = autoFreeRules
    }

    var body: some View {
        SettingsPane(tab: .storage, identifier: "settings-storage") {
            FormSection(
                title: nil,
                footer: autoFreeRules == nil
                    ? "Removing downloads frees space on this Mac. Files stay in your clouds and in Finder, and download again when you open them. Files you keep downloaded aren't removed."
                    : "Removing downloads frees space on this Mac. Files stay in your clouds and in Finder, and download again when you open them. Files you keep downloaded aren't removed. The menu next to a drive removes downloads on its own: files you haven't used for a while, or the oldest ones when the drive is over a size."
            ) {
                content
            }
            if let location {
                LocationSection(model: location)
            }
        }
        .task(id: daemon?.status) { await loadProviderTypes() }
        .task {
            location?.refresh()
            await model.load()
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible,
            presenting: confirmation
        ) { target in
            Button(String(localized: "Remove Downloads", comment: "Button that confirms removing downloaded copies from this Mac. The files stay in the clouds."), role: .destructive) {
                Task {
                    switch target {
                    case .drive(let remote): await model.removeDownloads(remote: remote)
                    case .all: await model.removeAllDownloads()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Files stay in your clouds and in Finder, and download again when you open them.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.state != .loaded && model.drives.isEmpty {
            HStack(spacing: DesignSystem.Spacing.s) {
                ProgressView().controlSize(.small)
                Text("Measuring…", comment: "Status while Nimbus adds up how much space downloaded files take.")
                    .font(DesignSystem.Typography.body)
                    .foregroundStyle(.themeText(.secondary))
            }
            .padding(.vertical, DesignSystem.Spacing.xs)
        } else if model.drives.isEmpty {
            Text("No clouds are in Finder.")
                .font(DesignSystem.Typography.body)
                .foregroundStyle(.themeText(.secondary))
                .padding(.vertical, DesignSystem.Spacing.xs)
        } else {
            hero
            ForEach(model.drives) { drive in
                DriveRow(drive: drive, provider: providerTypes[drive.remote], color: colors[drive.remote],
                         isRemoving: model.removing.contains(drive.remote),
                         rule: autoFreeRules.map { rules in
                             Binding(get: { rules.wrappedValue[drive.remote] ?? AutoFreeRule() },
                                     set: { rules.wrappedValue[drive.remote] = $0.isOff ? nil : $0 })
                         }) {
                    confirmation = .drive(drive.remote)
                }
            }
        }
    }

    /// The total, the Remove All button, and a bar split by cloud.
    private var hero: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
            HStack(alignment: .bottom, spacing: DesignSystem.Spacing.l) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: ByteText.format(model.totalBytes))
                        .font(DesignSystem.Stratosphere.Typography.ringValue)
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary.color)
                    Text("downloaded on this Mac", comment: "Under the total in Settings > Storage, such as 18.4 GB: how much the clouds in Finder have downloaded.")
                        .font(DesignSystem.Typography.body)
                        .foregroundStyle(palette.textSecondary.color)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: DesignSystem.Spacing.m)
                Button(role: .destructive) { confirmation = .all } label: {
                    Label {
                        Text(verbatim: String(localized: "Remove All Downloads…", comment: "Button that asks before removing the downloaded copies of every cloud's files from this Mac. The files stay in the clouds. Files kept downloaded, open or not yet uploaded are left alone."))
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .disabled(model.totalBytes == 0 || model.isRemoving)
            }
            if model.totalBytes > 0 {
                SegmentBar(segments: model.drives.map {
                    .init(id: $0.remote,
                          fraction: Double($0.bytes) / Double(max(model.totalBytes, 1)),
                          color: colors[$0.remote] ?? DesignSystem.Stratosphere.CloudColors.sequence[0])
                })
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
    }

    /// The same colour per cloud as the main window when the providers are
    /// known; a stable one per name until then.
    private var colors: [String: DesignSystem.Stratosphere.CloudColor] {
        DesignSystem.Stratosphere.CloudColors.assign(model.drives.map {
            (name: $0.remote, provider: providerTypes[$0.remote] ?? $0.remote)
        })
    }

    private func loadProviderTypes() async {
        guard let daemon, daemon.status == .connected,
              let dump = try? await daemon.client.configDump() else { return }
        providerTypes = dump.compactMapValues { $0["type"] }
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .drive(let remote): String(localized: "Remove downloaded files from \(remote)?", comment: "Title of the question before removing one cloud's downloaded copies from this Mac; the files stay in the cloud. The text is the cloud's name.")
        case .all, nil: String(localized: "Remove all downloaded files?", comment: "Title of the question before removing the downloaded copies of every cloud's files from this Mac. The files stay in the clouds. Files kept downloaded, open or not yet uploaded are left alone.")
        }
    }
}

/// Where Finder drives added from now on keep their files.
private struct LocationSection: View {
    let model: StorageLocationModel
    @Environment(\.stratosphere) private var palette
    @Environment(FinderModeModel.self) private var finderMode: FinderModeModel?

    /// The one Finder location is on this Mac (#244), so no drive is chosen
    /// while it's on.
    private var combined: Bool { finderMode?.combine == true }

    var body: some View {
        FormSection(
            title: "Location",
            footer: "Applies to clouds you show in Finder from now on. Clouds already in Finder stay where they are. A drive set up on this Mac stays disconnected on another Mac."
        ) {
            FormRow(labelText: String(localized: "Keep new Finder drives on",
                                      comment: "Label in Settings > Storage. After it comes where they are kept: This Mac, or the name of a disk. Finder drives are clouds shown in Finder."),
                    help: nil) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text(verbatim: model.driveName ?? String(localized: "This Mac"))
                        .font(DesignSystem.Typography.body)
                        .foregroundStyle(.themeText(.secondary))
                    Button(String(localized: "Choose Drive…", comment: "Button in Settings > Storage. It opens a panel to pick the disk that new Finder drives are kept on."),
                           action: choose)
                        .disabled(combined)
                    if model.drive != nil {
                        Button(String(localized: "Use This Mac", comment: "Button in Settings > Storage: keep new Finder drives on this Mac instead of the chosen drive.")) { model.useThisMac() }
                    }
                }
            }
            .icon("internaldrive")
            if combined, model.drive == nil {
                Text("Clouds are combined into one Finder location on this Mac. To choose a drive, turn off Combine clouds into one Finder location in Settings › Finder.",
                     comment: "Settings > Storage, under the disabled Choose Drive… button.")
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(.themeText(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, DesignSystem.Spacing.xs)
                    .accessibilityIdentifier("storage-location-combined")
            }
            if let text = model.choiceProblem ?? model.status?.text {
                Text(verbatim: text)
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(isProblem ? AnyShapeStyle(palette.warning.color) : AnyShapeStyle(.themeText(.secondary)))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, DesignSystem.Spacing.xs)
                    .accessibilityIdentifier("storage-location-status")
            }
        }
    }

    private var isProblem: Bool { model.choiceProblem != nil || model.status?.isProblem == true }

    /// Picking through the panel is what grants access to a removable drive;
    /// without it adding a domain there fails with Cocoa 513.
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.message = String(localized: "Choose the drive to keep new Finder drives on.",
                               comment: "Message in the panel for picking a disk. The first drive is that disk; Finder drives are clouds shown in Finder.")
        panel.prompt = String(localized: "Choose Drive", comment: "Button in the panel for picking the disk that new Finder drives are kept on.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.choose(url, volumeRoot: ExternalStorage.volumeRoot(of: url))
    }
}

private struct DriveRow: View {
    let drive: DownloadedStorageModel.Drive
    let provider: String?
    let color: DesignSystem.Stratosphere.CloudColor?
    let isRemoving: Bool
    var rule: Binding<AutoFreeRule>?
    let remove: () -> Void

    @Environment(\.stratosphere) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sizeRow
            if let note = locationNote {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text(verbatim: note.text)
                        .font(DesignSystem.Stratosphere.Typography.detail)
                        .foregroundStyle(note.isProblem ? AnyShapeStyle(palette.warning.color) : AnyShapeStyle(.themeText(.tertiary)))
                        .fixedSize(horizontal: false, vertical: true)
                    if case .turnedOff = drive.location {
                        Spacer()
                        Button(String(localized: "Open System Settings", comment: "Button")) { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                .padding(.bottom, DesignSystem.Spacing.xs)
            }
        }
    }

    private var locationNote: (text: String, isProblem: Bool)? {
        switch drive.location {
        case .thisMac:
            nil
        case .onDrive(let name?):
            (String(localized: "On \(name)", comment: "Under a cloud in Settings > Storage. The text is the name of the drive its files are kept on."), false)
        case .onDrive(nil):
            (String(localized: "On a drive", comment: "Under a cloud in Settings > Storage: its files are kept on an external drive with an unknown name."), false)
        case .turnedOff:
            (String(localized: "Turned off for Finder. Turn it on in System Settings.",
                    comment: "Under a cloud in Settings > Storage. What is turned off is the cloud."), true)
        case .waiting(let name):
            (String(localized: "On \(name), which isn't connected.",
                    comment: "Under a cloud in Settings > Storage. The text is the name of the drive its files are kept on."), true)
        }
    }

    private var sizeRow: some View {
        FormRow(labelText: drive.remote,
                helpText: DownloadedFilesText.help(fileCount: drive.fileCount, keptCount: drive.keptCount)) {
            HStack(spacing: DesignSystem.Spacing.s) {
                if isRemoving {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(String(localized: "Removing downloads from \(drive.remote)", comment: "VoiceOver label while downloaded copies are removed from this Mac; the files stay in the cloud. The text is the cloud's name."))
                }
                Text(verbatim: DownloadedFilesText.sizeText(drive.bytes))
                    .font(DesignSystem.Typography.body)
                    .monospacedDigit()
                    .foregroundStyle(.themeText(.secondary))
                Button(String(localized: "Remove Downloads…", comment: "Button that asks before removing the downloaded copies of one cloud's files from this Mac. The files stay in the cloud."), action: remove)
                    .disabled(drive.fileCount == 0 || isRemoving)
                    .accessibilityLabel(String(localized: "Remove downloads from \(drive.remote)", comment: "VoiceOver label of a button that removes downloaded copies from this Mac; the files stay in the cloud. The text is the cloud's name."))
                if let rule {
                    AutoFreeMenu(rule: rule, remote: drive.remote)
                }
            }
        }
        .leading {
            ZStack(alignment: .bottomTrailing) {
                if let provider {
                    LogoTile(provider: provider, size: .small)
                } else {
                    SettingsIconChip(systemImage: "cloud.fill")
                }
                if let color {
                    Circle()
                        .fill(color.gradient)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(palette.textPrimary.withAlpha(0.8).color, lineWidth: 1.5))
                        .offset(x: 4, y: 4)
                }
            }
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
        }
    }

}

/// The rule for removing one drive's downloads on its own (#207).
private struct AutoFreeMenu: View {
    @Binding var rule: AutoFreeRule
    let remote: String

    var body: some View {
        Menu {
            Picker(String(localized: "Remove files not used for",
                          comment: "Heading in a menu in Settings > Storage. After it come: Off, or a number of days. Files not opened or edited for that long are removed from this Mac; they stay in the cloud."),
                   selection: $rule.unopenedDays) {
                Text(AutoFreeText.off).tag(Int?.none)
                ForEach(AutoFreeText.dayChoices, id: \.self) { days in
                    Text(AutoFreeText.days(days)).tag(Int?.some(days))
                }
            }
            .pickerStyle(.inline)
            Picker(String(localized: "Keep downloads under",
                          comment: "Heading in a menu in Settings > Storage. After it come: Off, or a size. When the drive's downloads are over that size, the oldest are removed from this Mac; they stay in the cloud."),
                   selection: $rule.limitBytes) {
                Text(AutoFreeText.off).tag(Int64?.none)
                ForEach(AutoFreeText.limitChoices, id: \.self) { bytes in
                    Text(verbatim: AutoFreeText.size(bytes)).tag(Int64?.some(bytes))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(verbatim: AutoFreeText.title(rule))
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel(String(localized: "Remove downloads from \(remote) on their own",
                                   comment: "VoiceOver label of a menu in Settings > Storage that sets when downloaded copies are removed from this Mac without asking. The text is the cloud's name."))
        .accessibilityValue(Text(verbatim: AutoFreeText.title(rule)))
    }
}

/// The words for an auto-free rule (#207).
enum AutoFreeText {
    static let dayChoices = [7, 30, 90]
    static let limitChoices: [Int64] = [10, 50, 100, 250].map { $0 * 1_000_000_000 }

    static var off: String {
        String(localized: "Auto free off", defaultValue: "Off",
               comment: "Menu item in Settings > Storage: this rule for removing downloads on their own is off.")
    }

    static func days(_ days: Int) -> String {
        String(localized: "\(days) days", comment: "Menu item in Settings > Storage, under Remove files not used for. The number is days.")
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// The menu's title: what the rule does, or that it keeps everything.
    static func title(_ rule: AutoFreeRule) -> String {
        switch (rule.unopenedDays, rule.limitBytes) {
        case (nil, nil):
            String(localized: "Keep all", comment: "Title of a menu in Settings > Storage when no downloads are removed on their own.")
        case let (days?, nil):
            String(localized: "Unused \(days) days", comment: "Title of a menu in Settings > Storage: downloads not used for this many days are removed on their own. The number is days.")
        case let (nil, bytes?):
            String(localized: "Over \(size(bytes))", comment: "Title of a menu in Settings > Storage: when the drive's downloads are over this size, the oldest are removed on their own. The text is a size such as 50 GB.")
        case let (days?, bytes?):
            String(localized: "Unused \(days) days, over \(size(bytes))", comment: "Title of a menu in Settings > Storage with both rules on. The number is days; the text is a size such as 50 GB.")
        }
    }
}

/// What a drive row says about its files. Each count is a plural of its own;
/// two sentences are joined, never one built from the other's parts.
enum DownloadedFilesText {
    /// How much a drive has downloaded.
    static func sizeText(_ bytes: Int64) -> String {
        bytes == 0
            ? String(localized: "Downloaded size none", defaultValue: "None",
                     comment: "Shown in Settings > Storage when a drive has no downloaded files on this Mac.")
            : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func help(fileCount: Int, keptCount: Int) -> String? {
        guard fileCount > 0 else { return nil }
        guard keptCount > 0 else {
            return String(localized: "\(fileCount) files downloaded",
                          comment: "Under a drive in Settings > Storage. The number is how many files are downloaded to this Mac.")
        }
        let downloaded = String(localized: "\(fileCount) files downloaded.",
                                comment: "First sentence under a drive in Settings > Storage. The number is how many files are downloaded to this Mac.")
        let kept = String(localized: "\(keptCount) files not removed: kept downloaded, open, or not yet uploaded.",
                          comment: "Second sentence under a drive in Settings > Storage. The number is how many of those files removing downloads left alone, because they are kept downloaded, open in an app, or not uploaded yet.")
        return String(localized: "\(downloaded) \(kept)", comment: "Two sentences, one after the other.")
    }
}

#Preview {
    StorageSettingsView(model: DownloadedStorageModel(source: .init(
        domains: { ["Google Drive", "Dropbox", "S3"] },
        entries: { remote in
            remote == "S3" ? [] : [
                MaterializedEntry(identifier: "\(remote):a.mov", filename: "a.mov", size: 1_400_000_000, isFolder: false),
                MaterializedEntry(identifier: "\(remote):b.pdf", filename: "b.pdf", size: 2_300_000, isFolder: false),
            ]
        },
        pins: { _ in [] },
        evict: { _, _ in 0 }
    )))
    .frame(width: 680, height: 520)
}
