import SwiftUI
import RcloneKit

/// Read-only view of the remote's rclone configuration plus the two things
/// you can do to it: edit, or remove it from Nimbus.
struct VolumeSettingsTab: View {
    let remote: Remote
    let onEdit: () -> Void

    @Environment(CloudMonitor.self) private var monitor
    @State private var removalRequest: CloudRemovalRequest?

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
                            guard !monitor.isRemoving else { return }
                            removalRequest = CloudRemovalRequest(remote: remote)
                        }
                        .disabled(monitor.isRemoving)
                    }
                }
            }
            .padding(DesignSystem.Spacing.xl)
            .frame(maxWidth: 720, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cloudRemovalConfirmation(request: $removalRequest)
    }
}
