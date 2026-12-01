import SwiftUI

/// Settings → Storage: how much of this Mac each Finder drive's downloaded
/// files take, and removing those downloads. Files stay in the cloud and in
/// Finder; they download again when opened.
struct StorageSettingsView: View {
    @State private var model: DownloadedStorageModel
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

    init(model: DownloadedStorageModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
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
        .task { await model.load() }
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
            FormRow(labelText: String(localized: "All drives", comment: "Row in Settings > Storage: the total for every cloud shown in Finder."), help: nil) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    sizeText(model.totalBytes)
                    Button(String(localized: "Remove All Downloads…", comment: "Button that asks before removing the downloaded copies of every cloud's files from this Mac. The files stay in the clouds. Files kept downloaded, open or not yet uploaded are left alone."), role: .destructive) { confirmation = .all }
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
        case .drive(let remote): String(localized: "Remove downloaded files from \(remote)?", comment: "Title of the question before removing one cloud's downloaded copies from this Mac; the files stay in the cloud. The text is the cloud's name.")
        case .all, nil: String(localized: "Remove all downloaded files?", comment: "Title of the question before removing the downloaded copies of every cloud's files from this Mac. The files stay in the clouds. Files kept downloaded, open or not yet uploaded are left alone.")
        }
    }

    private func sizeText(_ bytes: Int64) -> some View {
        Text(verbatim: DownloadedFilesText.sizeText(bytes))
            .font(DesignSystem.Typography.body)
            .monospacedDigit()
            .foregroundStyle(.themeText(.secondary))
    }
}

private struct DriveRow: View {
    let drive: DownloadedStorageModel.Drive
    let isRemoving: Bool
    let remove: () -> Void

    var body: some View {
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
                    .controlSize(.small)
                    .disabled(drive.fileCount == 0 || isRemoving)
                    .accessibilityLabel(String(localized: "Remove downloads from \(drive.remote)", comment: "VoiceOver label of a button that removes downloaded copies from this Mac; the files stay in the cloud. The text is the cloud's name."))
            }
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
