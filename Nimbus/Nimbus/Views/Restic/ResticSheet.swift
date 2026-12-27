import AppKit
import RcloneKit
import ResticKit
import SwiftUI

/// "Open as Restic Repository" (#360): asks for the folder and password,
/// then shows the repository's snapshots and their files, to restore from.
/// Logic lives in `ResticBrowserModel`.
struct ResticSheet: View {
    let remoteNames: [String]
    let client: RcloneClient

    @State private var model: ResticBrowserModel

    init(cloud: String, remoteNames: [String], client: RcloneClient, settings: AppSettings) {
        self.init(remoteNames: remoteNames, client: client, model: ResticBrowserModel(
            cloud: cloud, settings: settings, services: .live(rclonePath: settings.rcloneBinaryPath)))
    }

    init(remoteNames: [String], client: RcloneClient, model: ResticBrowserModel) {
        self.remoteNames = remoteNames
        self.client = client
        _model = State(initialValue: model)
    }

    var body: some View {
        Group {
            if model.phase == .open {
                ResticBrowser(model: model)
                    .frame(width: 900, height: 600)
            } else {
                ResticOpenForm(model: model, remoteNames: remoteNames, client: client)
                    .frame(width: 520, height: 470)
            }
        }
        .task { await model.openSaved() }
        .onDisappear { model.close() }
    }
}

/// The folder, the password, and what to do when restic isn't installed.
private struct ResticOpenForm: View {
    @Bindable var model: ResticBrowserModel
    let remoteNames: [String]
    let client: RcloneClient

    @Environment(\.dismiss) private var dismiss

    static let installCommand = "brew install restic"

    var body: some View {
        SheetChrome(title: "Open Restic Repository",
                    subtitle: "Browse backups made with restic and restore files from them. The repository is never changed.") {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                if model.isResticMissing {
                    missing
                } else {
                    form.disabled(model.phase == .opening)
                }
            }
        } actions: {
            if model.phase == .opening {
                ProgressView().controlSize(.small)
                Text("Reading the snapshots…", comment: "Shown while a restic repository is opened. A snapshot is one backup, as it was at one time.")
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            }
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(String(localized: "Open Repository", comment: "Button that opens a restic repository. A verb.")) { model.open() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primaryPill(.small))
                .disabled(!model.canOpen)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
            FormSection(title: LocalizedStringResource("Repository folder", comment: "Heading above the folder that holds a restic repository."), footer: nil) {
                LocationPicker(label: "Folder", remoteNames: remoteNames, client: client,
                               endpoint: $model.endpoint, layout: .stacked, allowsThisMac: false)
            }
            FormSection(title: "Password", footer: nil) {
                SecureField("Password", text: $model.password,
                            prompt: Text("The repository's password", comment: "Placeholder of a password field."))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Password")
                Toggle(String(localized: "Remember in Keychain", comment: "Checkbox: saves the password in the macOS Keychain."), isOn: $model.remembersPassword)
                    .toggleStyle(.checkbox)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem = model.problem {
                Label {
                    Text(verbatim: problem).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(DesignSystem.Typography.callout)
                .foregroundStyle(DesignSystem.Color.semantic.statusError)
            }
        }
    }

    private var missing: some View {
        FormSection(title: LocalizedStringResource("Install restic first", comment: "Heading. restic is the name of a backup program."), footer: nil) {
            Text("Nimbus uses the restic program to read these backups, and it isn't on this Mac. With Homebrew, run this in Terminal:", comment: "Followed by a command to copy.")
                .font(DesignSystem.Typography.callout)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text(verbatim: Self.installCommand)
                    .monospaced()
                    .textSelection(.enabled)
                Spacer()
                Button(String(localized: "Copy Command", comment: "Button that puts a Terminal command on the clipboard. A verb.")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.installCommand, forType: .string)
                }
                Button(String(localized: "Look Again", comment: "Button that checks again whether a program is installed.")) { model.lookForRestic() }
            }
            .controlSize(.small)
        }
    }
}

/// Snapshots on the left, the chosen snapshot's files on the right.
private struct ResticBrowser: View {
    @Bindable var model: ResticBrowserModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.stratosphere) private var palette
    @Environment(TransferStore.self) private var transfers

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.snapshots.isEmpty {
                EmptyState(icon: "clock.arrow.circlepath",
                           title: LocalizedStringResource("No Snapshots", comment: "Title when a restic repository holds no backups."),
                           messageVerbatim: String(localized: "This repository has no backups in it yet."), action: nil)
            } else {
                HStack(spacing: 0) {
                    snapshotColumn.frame(width: 290)
                    Divider()
                    fileColumn
                }
            }
            Divider()
            footer
        }
        .environment(\.isOnStratosphereSheet, true)
        .background(LinearGradient(colors: [palette.sheetTop.color, palette.sheetBottom.color],
                                   startPoint: .top, endPoint: .bottom))
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Restic Repository", comment: "Title of the window that shows the backups in a restic repository.")
                    .font(DesignSystem.Stratosphere.Typography.sheetTitle)
                    .foregroundStyle(palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: model.location?.fs ?? "")
                    .font(DesignSystem.Stratosphere.Typography.detail)
                    .foregroundStyle(palette.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button(String(localized: "Forget Password", comment: "Button that removes a repository's saved password from the Keychain and closes the repository.")) {
                Task { await model.forgetPassword() }
            }
            .buttonStyle(.glassCapsule)
        }
        .padding(.horizontal, DesignSystem.Spacing.xl)
        .padding(.vertical, DesignSystem.Spacing.l)
    }

    // MARK: Snapshots

    private var snapshotColumn: some View {
        VStack(spacing: 0) {
            GlassSegmented(options: ResticGrouping.allCases.map { .init(value: $0, title: title(of: $0)) },
                           selection: $model.grouping)
                .padding(DesignSystem.Spacing.s)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "Group snapshots by", comment: "VoiceOver label of a choice between date, computer and folder."))
            List(selection: Binding(get: { model.snapshot?.id }, set: { model.select(id: $0) })) {
                ForEach(model.groups) { group in
                    Section {
                        ForEach(group.snapshots) { snapshot in
                            row(snapshot).tag(snapshot.id)
                        }
                    } header: {
                        Text(verbatim: group.title).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    private func title(of grouping: ResticGrouping) -> String {
        switch grouping {
        case .date: String(localized: "Date", comment: "Groups backups by the day they were made.")
        case .host: String(localized: "Computer", comment: "Groups backups by the computer they came from.")
        case .folder: String(localized: "Folder")
        }
    }

    private func row(_ snapshot: ResticSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: snapshot.time.formatted(date: model.grouping == .date ? .omitted : .abbreviated, time: .shortened))
                .font(DesignSystem.Typography.body)
            Text(verbatim: ([snapshot.hostname] + snapshot.paths).filter { !$0.isEmpty }.joined(separator: " · "))
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2)
        .help(Text(verbatim: (snapshot.paths + snapshot.tags).joined(separator: "\n")))
        .accessibilityElement(children: .combine)
    }

    // MARK: Files

    private var fileColumn: some View {
        VStack(spacing: 0) {
            trail
            Divider()
            files.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var trail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignSystem.Spacing.xs) {
                Button { model.show(folder: "/") } label: {
                    Image(systemName: "externaldrive")
                }
                .accessibilityLabel(String(localized: "Top of the snapshot", comment: "VoiceOver label of the button that shows a backup's outermost folder."))
                ForEach(model.trail, id: \.path) { step in
                    Image(systemName: "chevron.right")
                        .font(DesignSystem.Typography.caption2)
                        .foregroundStyle(DesignSystem.Color.semantic.textTertiary)
                        .accessibilityHidden(true)
                    Button { model.show(folder: step.path) } label: { Text(verbatim: step.name) }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, DesignSystem.Spacing.m)
        }
        .frame(height: 42)
    }

    @ViewBuilder
    private var files: some View {
        switch model.listing {
        case .loading:
            ProgressView().controlSize(.small)
        case .failed(let message):
            EmptyState(icon: "exclamationmark.triangle",
                       title: LocalizedStringResource("Couldn't Open the Folder", comment: "Title when a folder in a backup can't be listed."),
                       messageVerbatim: message,
                       action: .init(label: LocalizedStringResource("Reload Folder", comment: "Button that lists a folder again. A verb."), perform: { model.reload() }))
        case .loaded(let entries) where entries.isEmpty:
            Text("This folder is empty.")
                .font(DesignSystem.Typography.callout)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
        case .loaded(let entries):
            List(entries, selection: $model.selection) { entry in
                fileRow(entry)
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { paths in
                if !paths.isEmpty {
                    Button(Self.restoreTitle) {
                        model.selection = paths
                        restore()
                    }
                }
            } primaryAction: { paths in
                if paths.count == 1, let path = paths.first { model.open(path: path) }
            }
        }
    }

    private func fileRow(_ entry: ResticEntry) -> some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Image(nsImage: entry.kind == .folder ? FileIcon.folder : FileIcon.image(forFilename: entry.name))
                .resizable()
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text(verbatim: entry.name)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Group {
                Text(verbatim: entry.modified?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    .frame(width: 160, alignment: .trailing)
                Text(verbatim: entry.size.map(ByteText.format) ?? "")
                    .frame(width: 76, alignment: .trailing)
            }
            .font(DesignSystem.Typography.caption)
            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            .monospacedDigit()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: Restoring

    private static let restoreTitle = String(localized: "Restore to Mac…", comment: "Button and menu item that saves files from a backup on this Mac, after asking where. A verb.")

    private var footer: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Text(model.startedRestore
                 ? String(localized: "Restoring. Follow it in Transfers.")
                 : String(localized: "Select files or folders to restore. Double-click a folder to open it."))
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            Spacer()
            Button("Close") { dismiss() }
                .buttonStyle(.glassCapsule)
                .keyboardShortcut(.cancelAction)
            Button(Self.restoreTitle) { restore() }
                .buttonStyle(.primaryPill(.small))
                .disabled(model.selectedNames.isEmpty)
        }
        .padding(.horizontal, DesignSystem.Spacing.xl)
        .padding(.vertical, DesignSystem.Spacing.m)
    }

    private func restore() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Restore Here", comment: "Button of the panel that chooses a folder for restored files. A verb.")
        panel.message = String(localized: "Choose a folder for the restored files. Files already there are kept.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.restore(to: folder, transfers: transfers)
    }
}
