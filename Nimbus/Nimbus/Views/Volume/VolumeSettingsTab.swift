import SwiftUI
import RcloneKit

/// Read-only view of the remote's rclone configuration plus the two things
/// you can do to it: edit, or remove it from Nimbus.
struct VolumeSettingsTab: View {
    let remote: Remote
    let onEdit: () -> Void

    @Environment(RcloneDaemon.self) private var daemon
    @Environment(RemoteStatusService.self) private var statusService
    /// Optional: previews and tests show the tab without one.
    @Environment(FileProviderBridge.self) private var fileProviderBridge: FileProviderBridge?
    @State private var confirmRemove = false
    @State private var waiting: WaitingCloud?
    @State private var isRemoving = false

    /// Config keys that are safe to show. Anything that smells like a
    /// credential is hidden even though rclone stores it in plain text.
    private static let secretFragments = ["token", "pass", "secret", "key", "client_id", "credentials"]

    private var visibleKeys: [String] {
        remote.config.keys
            .filter { key in
                key != "type" && !Self.secretFragments.contains { key.lowercased().contains($0) }
            }
            .sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                FormSection(title: "Configuration", footer: "Tokens, passwords, and keys are never shown here.") {
                    FormRow(labelText: String(localized: "Type", comment: "Label in a cloud's settings: what kind of service it is. A noun."), help: nil) {
                        Text(verbatim: remote.type)
                            .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                    }
                    ForEach(visibleKeys, id: \.self) { key in
                        FormRow(label: LocalizedStringKey(key), help: nil) {
                            Text(verbatim: remote.config[key] ?? "")
                                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 320, alignment: .trailing)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Edit Configuration…", action: onEdit)
                    }
                    .padding(.top, DesignSystem.Spacing.xs)
                }

                FormSection(title: LocalizedStringResource("Remove cloud heading", defaultValue: "Remove", comment: "Heading in a cloud's settings above the button that makes Nimbus forget the cloud. No files in the cloud are deleted."), footer: "Nimbus forgets how to reach this cloud. Files stored in the cloud aren't affected.") {
                    HStack {
                        Spacer()
                        Button(String(localized: "Remove Cloud…", comment: "Button that asks before making Nimbus forget a cloud. No files in the cloud are deleted."), role: .destructive) {
                            Task {
                                waiting = await fileProviderBridge?.waitingCloud(remote.name)
                                confirmRemove = true
                            }
                        }
                            .disabled(isRemoving)
                    }
                }
            }
            .padding(DesignSystem.Spacing.xl)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog(
            String(localized: "Remove \(remote.name)?", comment: "Title of the question before Nimbus forgets a cloud. The text is the cloud's name. No files in the cloud are deleted."),
            isPresented: $confirmRemove,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Remove", comment: "Button that makes Nimbus forget a cloud. No files in the cloud are deleted."), role: .destructive) { Task { await remove() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: WaitingCloud.removalMessage(waiting))
        }
    }

    private func remove() async {
        isRemoving = true
        defer { isRemoving = false }
        let viewModel = RemotesViewModel(client: daemon.client)
        if await viewModel.deleteRemote(name: remote.name) {
            fileProviderBridge?.forgetDrive(of: remote.name)
        }
        statusService.clear(remote.name)
        NotificationCenter.default.post(name: .nimbusRemotesChanged, object: nil)
    }
}
