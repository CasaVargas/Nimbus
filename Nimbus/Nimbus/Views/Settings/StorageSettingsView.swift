import ServiceManagement
import SwiftUI

/// Settings → Storage: where new Finder drives keep their files (#206), how
/// much each Finder drive's downloaded files take, and removing those
/// downloads. Files stay in the cloud and in Finder; they download again
/// when opened.
struct StorageSettingsView: View {
    @State private var model: DownloadedStorageModel
    private let location: StorageLocationModel?
    @State private var confirmation: Confirmation?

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

    init(model: DownloadedStorageModel, location: StorageLocationModel? = nil) {
        _model = State(initialValue: model)
        self.location = location
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                if let location {
                    LocationSection(model: location)
                }
                FormSection(
                    title: "Downloaded files",
                    footer: "Removing downloads frees space on this Mac. Files stay in your clouds and in Finder, and download again when you open them. Files you keep downloaded aren't removed."
                ) {
                    content
                }
            }
            .padding(DesignSystem.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
        .accessibilityIdentifier("settings-storage")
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
            Button("Remove Downloads", role: .destructive) {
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
                Text("Measuring…")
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
            FormRow(label: "All drives", help: nil) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    sizeText(model.totalBytes)
                    Button("Remove All Downloads…", role: .destructive) { confirmation = .all }
                        .controlSize(.small)
                        .disabled(model.totalBytes == 0 || model.isRemoving)
                }
            }
            ForEach(model.drives) { drive in
                DriveRow(drive: drive, isRemoving: model.removing.contains(drive.remote)) {
                    confirmation = .drive(drive.remote)
                }
            }
        }
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .drive(let remote): String(localized: "Remove downloaded files from \(remote)?")
        case .all, nil: String(localized: "Remove all downloaded files?")
        }
    }

    private func sizeText(_ bytes: Int64) -> some View {
        Text(verbatim: bytes == 0 ? String(localized: "None") : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
            .font(DesignSystem.Typography.body)
            .monospacedDigit()
            .foregroundStyle(.themeText(.secondary))
    }
}

/// Where Finder drives added from now on keep their files.
private struct LocationSection: View {
    let model: StorageLocationModel
    @Environment(\.stratosphere) private var palette

    var body: some View {
        FormSection(
            title: "Location",
            footer: "Applies to clouds you show in Finder from now on. Clouds already in Finder stay where they are. A drive set up on this Mac stays disconnected on another Mac."
        ) {
            FormRow(label: "Keep new Finder drives on", help: nil) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Text(verbatim: model.driveName ?? String(localized: "This Mac"))
                        .font(DesignSystem.Typography.body)
                        .foregroundStyle(.themeText(.secondary))
                    Button("Choose Drive…", action: choose)
                        .controlSize(.small)
                    if model.drive != nil {
                        Button("Use This Mac") { model.useThisMac() }
                            .controlSize(.small)
                    }
                }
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
        panel.message = String(localized: "Choose the drive to keep new Finder drives on.")
        panel.prompt = String(localized: "Choose Drive")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.choose(url, volumeRoot: ExternalStorage.volumeRoot(of: url))
    }
}

private struct DriveRow: View {
    let drive: DownloadedStorageModel.Drive
    let isRemoving: Bool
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
                        Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                            .controlSize(.small)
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
        case .onDrive(let name):
            (String(localized: "On \(name)"), false)
        case .turnedOff:
            (String(localized: "Turned off for Finder. Turn it on in System Settings."), true)
        case .waiting(let name):
            (String(localized: "On \(name), which isn't connected."), true)
        }
    }

    private var sizeRow: some View {
        FormRow(label: LocalizedStringKey(stringLiteral: drive.remote), help: help) {
            HStack(spacing: DesignSystem.Spacing.s) {
                if isRemoving {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Removing downloads from \(drive.remote)")
                }
                Text(verbatim: drive.bytes == 0 ? String(localized: "None")
                     : ByteCountFormatter.string(fromByteCount: drive.bytes, countStyle: .file))
                    .font(DesignSystem.Typography.body)
                    .monospacedDigit()
                    .foregroundStyle(.themeText(.secondary))
                Button("Remove Downloads…", action: remove)
                    .controlSize(.small)
                    .disabled(drive.fileCount == 0 || isRemoving)
                    .accessibilityLabel("Remove downloads from \(drive.remote)")
            }
        }
    }

    private var help: LocalizedStringKey? {
        guard drive.fileCount > 0 else { return nil }
        if drive.keptCount > 0 {
            return "^[\(drive.fileCount) file](inflect: true) downloaded. ^[\(drive.keptCount) file](inflect: true) not removed: kept downloaded, open, or not yet uploaded."
        }
        return "^[\(drive.fileCount) file](inflect: true) downloaded"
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
