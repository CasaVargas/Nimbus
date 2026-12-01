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
    @State private var viewModel: CopySyncViewModel?

    @State private var operation: TransferOperation = .copy
    @State private var source: TransferEndpoint?
    @State private var destination: TransferEndpoint?
    @State private var isRunning = false
    @State private var isPreviewing = false

    @Environment(\.stratosphere) private var palette

    private typealias S = DesignSystem.Stratosphere

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                pageHeader
                wells
                if operation == .sync {
                    DestructiveCallout(
                        message: "Sync will make the destination identical to the source. Files in the destination not in the source will be deleted."
                    )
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
            if let source, let destination {
                BackupPreviewSheet(
                    subject: .transfer(
                        SyncRequest(operation: operation == .sync ? .sync : .copy, srcFs: source.fs, dstFs: destination.fs),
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
                viewModel = CopySyncViewModel(client: daemon.client)
            }
            await viewModel?.loadRemotes()
        }
    }

    private var pageHeader: some View {
        HStack(alignment: .bottom, spacing: DesignSystem.Spacing.l) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: operation == .copy
                     ? String(localized: "Copy between clouds", comment: "Title of the Copy Between Clouds screen when it copies. Copy is a verb.")
                     : String(localized: "Keep two places in sync", comment: "Title of the Copy Between Clouds screen when it syncs: the destination is made the same as the source, and files there can be deleted."))
                    .font(S.Typography.pageTitle)
                    .foregroundStyle(palette.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(operation == .copy
                     ? "Existing destination files are preserved unless they share a name."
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
            Button(String(localized: "Preview…", comment: "Button that shows what a backup, copy or sync would change. A verb.")) { isPreviewing = true }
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
        return source != destination
    }

    private func run() async {
        guard let viewModel, let source, let destination else { return }
        isRunning = true
        defer { isRunning = false }

        await viewModel.startOperation(
            operation: operation,
            source: source,
            destination: destination,
            store: store
        )
    }
}

#Preview {
    CopySyncView()
        .environment(RcloneDaemon())
        .environment(TransferStore())
        .frame(width: 820, height: 540)
        .background { StratosphereBackdrop() }
        .preferredColorScheme(.dark)
}
