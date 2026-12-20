import SwiftUI
import RcloneKit

struct CopySyncView: View {
    /// Remote to preselect as the source when opened from a volume's Sync… button.
    var initialSource: String? = nil
    var initialSourcePath: String? = nil
    /// "Save as Backup…": a pre-filled new backup for the Backups screen.
    var onSaveAsBackup: (BackupJob) -> Void = { _ in }
    @Environment(RcloneDaemon.self) private var daemon
    @Environment(TransferStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @State private var viewModel: CopySyncViewModel?

    @State private var operation: TransferOperation = .copy
    @State private var source: TransferEndpoint?
    @State private var destination: TransferEndpoint?
    @State private var isRunning = false
    @State private var isPreviewing = false
    /// The sync safety choices; they reach the view model through `pushOptions()`.
    @State private var limitEnabled = true
    @State private var limit = CopySyncOptions.defaultRemovalLimit
    @State private var versionsEnabled = false
    @State private var versionsInside = true
    @State private var versionsFolder: TransferEndpoint?

    @Environment(\.stratosphere) private var palette

    private typealias S = DesignSystem.Stratosphere

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                pageHeader
                wells
                if operation == .copy {
                    existingFilesSection
                }
                if operation == .sync {
                    DestructiveCallout(
                        message: "Sync will make the destination identical to the source. Files in the destination not in the source will be deleted."
                    )
                    versionsSection
                    safetySection
                }
                if let error = viewModel?.error {
                    EmptyState(
                        icon: "exclamationmark.triangle",
                        title: LocalizedStringResource("Couldn't start", comment: "Title of an error: a copy or sync between clouds couldn't start."),
                        messageVerbatim: error.message,
                        action: .init(label: LocalizedStringResource("Dismiss", comment: "Button that puts away an error message."), perform: { viewModel?.clearError() })
                    )
                    .frame(maxHeight: 160)
                }
                runRow
            }
            .padding(.horizontal, DesignSystem.Spacing.xl)
            .padding(.vertical, DesignSystem.Spacing.l)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(String(localized: "Copy Between Clouds", comment: "Name of the screen that copies files from one cloud or folder to another. Copy is a verb."))
        .sheet(isPresented: $isPreviewing) {
            if let source, let destination, let viewModel {
                BackupPreviewSheet(
                    subject: .transfer(
                        viewModel.request(operation: operation, source: source, destination: destination, dryRun: true),
                        startLabel: operation == .copy
                            ? String(localized: "Start Copy", comment: "Button that starts copying files between two places. Copy is a noun here, and isn't a backup.")
                            : String(localized: "Start Sync", comment: "Button that starts making the destination the same as the source, which can delete files there. Sync is a noun here.")
                    ),
                    client: daemon.client,
                    onStart: { Task { await run() } }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if let initialSource, source == nil {
                source = .cloud(remote: initialSource, path: initialSourcePath ?? "")
            }
        }
        .onChange(of: initialSource) { _, newValue in
            if let newValue {
                source = .cloud(remote: newValue, path: initialSourcePath ?? "")
            }
        }
        .task(id: daemon.status) {
            guard daemon.status == .connected else { return }
            if viewModel == nil {
                viewModel = CopySyncViewModel(client: daemon.client, conflictPolicy: settings.defaultConflictPolicy)
            }
            await viewModel?.loadRemotes()
        }
    }

    private var pageHeader: some View {
        HStack(alignment: .center, spacing: DesignSystem.Spacing.m) {
            IconTile(systemImage: "arrow.left.arrow.right", color: S.CloudColors.copy, size: 42)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: operation == .copy
                     ? String(localized: "Copy between clouds", comment: "Title of the Copy Between Clouds screen when it copies. Copy is a verb.")
                     : String(localized: "Keep two places in sync", comment: "Title of the Copy Between Clouds screen when it syncs: the destination is made the same as the source, and files there can be deleted."))
                    .font(S.Typography.pageTitle)
                    .foregroundStyle(palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(operation == .copy
                     ? "Choose below what happens to a file that is already at the destination."
                     : "The destination becomes an exact mirror of the source.")
                    .font(S.Typography.lead)
                    .foregroundStyle(palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            GlassSegmented(
                options: [.init(value: TransferOperation.copy, title: String(localized: "Copy mode", defaultValue: "Copy", comment: "Mode of the Copy Between Clouds screen: copy files, leaving the destination's other files alone. Next to Sync.")),
                          .init(value: TransferOperation.sync, title: String(localized: "Sync", comment: "Mode of the Copy Between Clouds screen: make two places the same"))],
                selection: $operation
            )
            .accessibilityLabel("Mode")
        }
    }

    /// From and To, side by side, each washed in its cloud's colour.
    private var wells: some View {
        HStack(alignment: .center, spacing: DesignSystem.Spacing.m) {
            EndpointWell(title: LocalizedStringResource("From", comment: "Copy Between Clouds: heading of the side files are copied from. A Sync leaves this side alone and deletes from the other, To."),
                         label: LocalizedStringResource("Source", comment: "The side files are copied from, in Copy Between Clouds and in the question before a copy. A Sync leaves this side alone and deletes from the destination."),
                         remoteNames: viewModel?.remoteNames ?? [],
                         client: daemon.client, endpoint: $source)
            WellConnector(systemImage: "arrow.right")
            EndpointWell(title: LocalizedStringResource("To", comment: "The side files are copied to, in Copy Between Clouds, a backup or a send. A Sync or a mirror backup deletes from this side."),
                         label: LocalizedStringResource("Destination", comment: "The side files are copied to, in Copy Between Clouds. A Sync deletes from this side. Also the heading above the folder on this Mac where a network drive appears."),
                         remoteNames: viewModel?.remoteNames ?? [],
                         client: daemon.client, endpoint: $destination)
        }
    }

    /// The same choice, wording and default as Settings and a drag and drop.
    private var existingFilesSection: some View {
        TransferOptionsSection(title: LocalizedStringResource("If a file already exists", comment: "Heading above the choice of what a copy does when a file with the same name is already at the destination.")) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                GlassSegmented(
                    options: [
                        .init(value: ConflictPolicy.rename, title: String(localized: "Keep Both", comment: "Choice or button for when a file already exists at the destination: both files are kept, the new one under another name.")),
                        .init(value: .skip, title: String(localized: "Skip", comment: "Choice for when a file already exists at the destination: that file is not copied, and the existing one stays as it is.")),
                        .init(value: .overwrite, title: String(localized: "Replace", comment: "Choice or button for when a file already exists at the destination: it is replaced by the new one.")),
                    ],
                    selection: Binding(
                        get: { viewModel?.options.conflictPolicy ?? settings.defaultConflictPolicy },
                        set: { viewModel?.options.conflictPolicy = $0 }
                    )
                )
                .accessibilityLabel(String(localized: "If a file already exists"))
                Text(existingFilesHelp)
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var existingFilesHelp: String {
        switch viewModel?.options.conflictPolicy ?? settings.defaultConflictPolicy {
        case .rename:
            ConflictPolicy.keepBothExplanation
        case .skip:
            String(localized: "Files already at the destination are left as they are.", comment: "Explains Skip for a copy.")
        case .overwrite:
            String(localized: "Files already at the destination are replaced by the ones being copied.", comment: "Explains Replace for a copy.")
        }
    }

    private var versionsSection: some View {
        TransferOptionsSection(title: "Versions") {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                Toggle("Keep replaced and removed files", isOn: $versionsEnabled)
                if versionsEnabled {
                    Picker(String(localized: "Keep them", comment: "Label before two choices of where a backup keeps replaced and removed files: Inside the destination, or In another folder."), selection: $versionsInside) {
                        Text("Inside the destination", comment: "Choice of where a backup keeps replaced and removed files, after the label Keep them: in a folder inside the destination.").tag(true)
                        Text("In another folder", comment: "Choice of where a backup keeps replaced and removed files, after the label Keep them: in a folder the person chooses.").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    if !versionsInside {
                        LocationPicker(
                            label: "Folder",
                            remoteNames: destination?.cloudName.map { [$0] } ?? [],
                            client: daemon.client,
                            endpoint: $versionsFolder
                        )
                    }
                    if let problem = versionsProblem {
                        Text(verbatim: problem)
                            .font(DesignSystem.Typography.caption)
                            .foregroundStyle(DesignSystem.Color.semantic.statusError)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var safetySection: some View {
        TransferOptionsSection(title: LocalizedStringResource("Safety", comment: "Heading in the backup editor above the limit on how many files a run may remove.")) {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Toggle(String(localized: "Stop a run that would remove more than", comment: "Switch in the backup editor, followed by a number field and the word files. A run is one time the backup runs."), isOn: $limitEnabled)
                    TextField("", value: $limit, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .disabled(!limitEnabled)
                        .accessibilityLabel(String(localized: "Removal limit", comment: "VoiceOver label of the number of files after which a backup stops removing."))
                    Text("files", comment: "A unit after the number field for the removal limit, read together with the switch before it: Stop a run that would remove more than [number] files")
                }
                Text("A run that reaches the limit stops after removing that many files. With versions on, those files are kept in versions.")
                    .font(DesignSystem.Typography.caption)
                    .foregroundStyle(palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var versionsProblem: String? {
        guard versionsEnabled, !versionsInside else { return nil }
        guard versionsFolder != nil else { return String(localized: "Choose a folder for versions.") }
        return CopySyncRequest.versionsProblem(destination: destination, location: versionsLocation)
    }

    private var versionsLocation: BackupJob.Versions.Location? {
        guard versionsEnabled else { return nil }
        if versionsInside { return .insideDestination }
        return versionsFolder.map { .custom($0) }
    }

    /// Hands the screen's sync safety choices to the view model, so Preview
    /// and Start build the same request.
    private func pushOptions() {
        viewModel?.options.removalLimit = limitEnabled ? max(limit, 0) : nil
        viewModel?.options.versions = versionsLocation
    }

    private var runRow: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Button(String(localized: "Save as Backup…", comment: "Button that makes a saved backup with the places and mode chosen on the Copy Between Clouds screen.")) {
                guard let source, let destination else { return }
                var draft = BackupJob.new(source: source, destination: destination, now: Date())
                draft.mode = operation == .sync ? .mirror : .addOnly
                onSaveAsBackup(draft)
            }
            .buttonStyle(.glassCapsule)
            .disabled(!isValid)
            Spacer()
            Button(String(localized: "Preview…", comment: "Button that shows what a backup, copy or sync would change. A verb.")) {
                pushOptions()
                isPreviewing = true
            }
                .buttonStyle(.glassCapsule)
                .disabled(!isValid || isRunning)
            Button(isRunning ? String(localized: "Starting…", comment: "Status: the connection engine, a copy or a sync is starting.")
                   : operation == .copy ? String(localized: "Start Copy", comment: "Button that starts copying files between two places. Copy is a noun here, and isn't a backup.")
                   : String(localized: "Start Sync", comment: "Button that starts making the destination the same as the source, which can delete files there. Sync is a noun here.")) {
                Task { await run() }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.primaryPill)
            .disabled(!isValid || isRunning)
        }
    }

    private var isValid: Bool {
        guard let source, let destination else { return false }
        if operation == .sync, versionsProblem != nil { return false }
        return source != destination
    }

    private func run() async {
        guard let viewModel, let source, let destination else { return }
        isRunning = true
        defer { isRunning = false }
        pushOptions()

        await viewModel.startOperation(
            operation: operation,
            source: source,
            destination: destination,
            store: store
        )
    }
}

private struct TransferOptionsSection<Content: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let content: () -> Content
    @Environment(\.stratosphere) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            Text(title)
                .font(DesignSystem.Stratosphere.Typography.sectionTitle)
                .foregroundStyle(palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            content()
                .padding(DesignSystem.Spacing.l)
                .glassSurface()
        }
    }
}

#Preview {
    CopySyncView()
        .environment(RcloneDaemon())
        .environment(TransferStore())
        .environment(AppSettings(defaults: UserDefaults(suiteName: "CopySyncPreview")!))
        .frame(width: 820, height: 540)
        .background { StratosphereBackdrop() }
        .preferredColorScheme(.dark)
}
