import RcloneKit
import SwiftUI

/// Asks where local files should go (a cloud and a folder) and starts the
/// copies. Reached from the Services menu's "Send to Nimbus…".
struct SendToNimbusSheet: View {
    let remoteNames: [String]
    let client: RcloneClient
    let onAddCloud: () -> Void
    /// Called with the destination once the copies have started.
    let onSent: (_ remote: String, _ path: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(TransferStore.self) private var transferStore
    @State private var model: SendViewModel
    @State private var isBrowsing = false
    @State private var didSend = false

    init(
        request: SendRequest, remoteNames: [String], lastRemote: String?, lastPath: String?,
        client: RcloneClient, sendClient: (any SendClient)? = nil,
        onAddCloud: @escaping () -> Void, onSent: @escaping (String, String) -> Void
    ) {
        self.remoteNames = remoteNames
        self.client = client
        self.onAddCloud = onAddCloud
        self.onSent = onSent
        _model = State(initialValue: SendViewModel(
            request: request, remoteNames: remoteNames, lastRemote: lastRemote, lastPath: lastPath,
            client: sendClient ?? RcloneSendClient(client: client)
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
            Text("Send to Nimbus")
                .font(DesignSystem.Typography.titleEmphasized)

            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text(model.request.summary)
                    .font(DesignSystem.Typography.bodyEmphasized)
                Text(model.request.nameList)
                    .font(DesignSystem.Typography.callout)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }

            if remoteNames.isEmpty {
                noClouds
            } else {
                destination
                if !model.clashes.isEmpty { clashes }
                if let error = model.error {
                    Label(error.message, systemImage: "exclamationmark.triangle.fill")
                        .font(DesignSystem.Typography.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            footer
        }
        .padding(DesignSystem.Spacing.xl)
        .frame(width: 480)
        .onDisappear {
            // A cancelled share has no use for its staged copies.
            if !didSend, let inbox = model.request.inboxID, let container = AppGroup.containerURL {
                ShareInbox.remove(id: inbox, in: container)
            }
        }
        .sheet(isPresented: $isBrowsing) {
            FolderBrowserSheet(remote: model.remote, client: client) { chosen in
                model.path = chosen
            }
        }
    }

    private var noClouds: some View {
        Text("Add a cloud first, then send these again.")
            .font(DesignSystem.Typography.body)
            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
    }

    private var destination: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Text("To")
                .font(DesignSystem.Typography.body)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
            Picker(String(localized: "Cloud", comment: "Heading or label for one of the person's clouds, an account in Nimbus."), selection: $model.remote) {
                ForEach(remoteNames, id: \.self) { name in
                    Text(verbatim: name).tag(name)
                }
            }
            .labelsHidden()
            .frame(width: 150)
            .onChange(of: model.remote) { model.remoteChanged() }

            TextField(String(localized: "Top level", comment: "Where a file is when it's in no folder of its cloud; also the placeholder for the folder to send files to."), text: $model.path)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Folder")

            Button("Choose…") { isBrowsing = true }
                .buttonStyle(.glassCapsule)
        }
    }

    /// One name when one file clashes, a count when several do.
    static func clashHeadline(_ clashes: [String]) -> String {
        if clashes.count == 1 {
            return String(localized: "“\(clashes[0])” is already in that folder.",
                          comment: "Sheet for sending files to a folder. The name is the one file that is already there.")
        }
        return String(localized: "\(clashes.count) of these are already in that folder.",
                      comment: "Sheet for sending files to a folder. The number is how many of the files being sent are already there.")
    }

    /// The names that clash: all of them, or the first five.
    static func clashNames(_ clashes: [String]) -> String {
        guard clashes.count > 5 else { return NameList.complete(clashes) }
        return String(localized: "File names cut short", defaultValue: "\(NameList.cutShort(clashes.prefix(5)))…",
                      comment: "The names of the first five files that are already in a folder; the … says there are more. The text is the names.")
    }

    private var clashes: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text(verbatim: Self.clashHeadline(model.clashes))
                .font(DesignSystem.Typography.bodyEmphasized)
            if model.clashes.count > 1 {
                Text(verbatim: Self.clashNames(model.clashes))
                    .font(DesignSystem.Typography.callout)
                    .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(DesignSystem.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Radius.card, style: .continuous)
                .fill(DesignSystem.Color.semantic.surfaceSubtle)
        )
    }

    private var footer: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            if model.isWorking { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glassCapsule)
            if remoteNames.isEmpty {
                Button("Add Cloud…") {
                    dismiss()
                    onAddCloud()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primaryPill(.small))
            } else if model.clashes.isEmpty {
                Button("Send") { send(nil) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
                    .disabled(!model.canSend)
            } else {
                Button(String(localized: "Replace", comment: "Choice or button for when a file already exists at the destination: it is replaced by the new one.")) { send(.replace) }
                    .buttonStyle(.glassCapsule)
                    .disabled(!model.canSend)
                Button(String(localized: "Keep Both", comment: "Choice or button for when a file already exists at the destination: both files are kept, the new one under another name.")) { send(.keepBoth) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryPill(.small))
                    .disabled(!model.canSend)
            }
        }
    }

    private func send(_ policy: SendClashPolicy?) {
        Task {
            if await model.send(policy: policy, store: transferStore) {
                didSend = true
                onSent(model.remote, model.path)
                dismiss()
            }
        }
    }
}
