import SwiftUI
import AppKit

struct MountDraft: Equatable {
    var vfsMode: VFSMode
    var autoMount: Bool

    static func make(settings: AppSettings, editing: MountConfig?) -> Self {
        if let editing {
            return Self(vfsMode: editing.vfsMode, autoMount: editing.autoMount)
        }
        return Self(
            vfsMode: settings.newMountAccess == .readOnly ? .readOnly : .readWrite,
            autoMount: settings.newMountAutoMount
        )
    }
}

/// Add / edit a mount configuration. Same sheet handles both flows: pass
/// `editing: MountConfig?` to pre-fill state and lock the Remote picker.
///
/// Layout: SheetChrome (title + action bar) wrapping three FormSections —
/// Source (Remote), Destination (Mount Point — NFS only), Options (Backend,
/// VFS Mode, Mount-at-Launch).
struct AddMountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MountConfigStore.self) private var configStore
    @Environment(AppSettings.self) private var settings

    var viewModel: MountsViewModel
    var editing: MountConfig?
    /// Preselected remote when opened from a volume's Finder tab.
    var initialRemote: String? = nil

    @State private var selectedRemote = ""
    @State private var mountPoint = ""
    @State private var vfsMode: VFSMode = .readWrite
    @State private var backend: MountBackend = .fileProvider
    @State private var autoMount = false
    @State private var showingFolderPicker = false

    var body: some View {
        SheetChrome(
            title: editing == nil ? "Add to Finder" : "Edit Finder Location",
            subtitle: editing.map { LocalizedStringKey("\($0.remoteNameOnly)") },
            body: { form },
            actions: {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Add to Finder" : "Save") {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primaryPill(.small))
                .disabled(!isValid)
            }
        )
        .frame(minWidth: 540, minHeight: 420)
        .task {
            let draft = MountDraft.make(settings: settings, editing: editing)
            vfsMode = draft.vfsMode
            autoMount = draft.autoMount
            if let editing {
                selectedRemote = editing.remoteNameOnly
                mountPoint = editing.mountPoint
                backend = editing.backend
            } else if let initialRemote {
                selectedRemote = initialRemote
            }
        }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder]
        ) { result in
            switch result {
            case .success(let url):
                // Folder picker returns an absolute URL; use its path directly.
                mountPoint = url.path
            case .failure:
                break
            }
        }
    }

    @ViewBuilder
    private var form: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
            FormSection(
                title: "Cloud Location",
                footer: "Choose the remote you want to make available from Finder."
            ) {
                FormRow(label: "Remote", help: nil) {
                    Picker("Remote", selection: $selectedRemote) {
                        Text("Choose…").tag("")
                        ForEach(viewModel.remoteNames, id: \.self) { name in
                            Text(verbatim: name).tag(name)
                        }
                    }
                    .labelsHidden()
                    .disabled(editing != nil)
                    .frame(maxWidth: 240)
                }
            }
            if backend == .nfs {
                FormSection(
                    title: "Destination",
                    footer: "Local folder where the remote appears in Finder."
                ) {
                    FormRow(label: "Mount Point", help: nil) {
                        HStack(spacing: DesignSystem.Spacing.s) {
                            Text(verbatim: mountPoint.isEmpty ? String(localized: "Not selected", comment: "Shown where a folder would be named, before one is chosen") : mountPoint)
                                .font(DesignSystem.Typography.caption)
                                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Choose…") { showingFolderPicker = true }
                                .controlSize(.small)
                        }
                        .frame(maxWidth: 320, alignment: .trailing)
                    }
                }
            }
            FormSection(
                title: "Integration",
                footer: backend == .fileProvider
                    ? "Recommended. macOS manages downloads, local storage, and Finder status."
                    : "Advanced. Connects the remote as a traditional network volume."
            ) {
                FormRow(label: "Show Files Using", help: nil) {
                    Picker("Backend", selection: $backend) {
                        Text("Finder (Recommended)").tag(MountBackend.fileProvider)
                        Text("Network Drive (NFS)").tag(MountBackend.nfs)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
                if backend == .nfs {
                    FormRow(label: "Access", help: "Whether Nimbus can change files here or only read them.") {
                        Picker("Access", selection: $vfsMode) {
                            Text("Read-only").tag(VFSMode.readOnly)
                            Text("Read and write").tag(VFSMode.readWrite)
                        }
                        .labelsHidden()
                        .frame(maxWidth: 240)
                    }
                    FormRow(label: "Connect at Login", help: nil) {
                        Toggle("", isOn: $autoMount)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }
                }
            }
        }
    }

    private var isValid: Bool {
        guard !selectedRemote.isEmpty else { return false }
        if backend == .nfs && mountPoint.isEmpty { return false }
        return true
    }

    private func save() {
        let newConfig = MountConfig(
            remote: "\(selectedRemote):",
            mountPoint: expandTilde(mountPoint),
            vfsMode: vfsMode,
            autoMount: autoMount,
            backend: backend
        )
        if let editing {
            configStore.removeConfig(id: editing.id)
        }
        configStore.addConfig(newConfig)
        dismiss()
    }

    private func expandTilde(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}
