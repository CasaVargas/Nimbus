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
                title: LocalizedStringResource("Cloud Location", comment: "Heading above the choice of which cloud to show in Finder."),
                footer: "Choose the remote you want to make available from Finder."
            ) {
                FormRow(labelText: String(localized: "Remote", comment: "Label of the cloud shown in Finder or connected as a network drive. Remote is rclone's word for a cloud."), help: nil) {
                    Picker(String(localized: "Remote", comment: "Label of the cloud shown in Finder or connected as a network drive. Remote is rclone's word for a cloud."), selection: $selectedRemote) {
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
                title: LocalizedStringResource("Integration", comment: "Heading above the choice of how a cloud is shown in Finder: by macOS's File Provider or as a network drive."),
                footer: backend == .fileProvider
                    ? "Recommended. macOS manages downloads, local storage, and Finder status."
                    : "Advanced. Connects the remote as a traditional network volume."
            ) {
                FormRow(labelText: String(localized: "Show Files Using", comment: "Label of the choice of how a cloud is shown in Finder: Finder (Recommended) or Network Drive (NFS)."), help: nil) {
                    Picker(String(localized: "Backend", comment: "Label of the way Nimbus shows a cloud in Finder: macOS's File Provider or a network drive."), selection: $backend) {
                        Text("Finder (Recommended)").tag(MountBackend.fileProvider)
                        Text("Network Drive (NFS)").tag(MountBackend.nfs)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
                if backend == .nfs {
                    FormRow(labelText: String(localized: "Access", comment: "Label of a menu: whether a network drive can be changed or only read. A noun."), help: "Whether Nimbus can change files here or only read them.") {
                        Picker(String(localized: "Access", comment: "Label of a menu: whether a network drive can be changed or only read. A noun."), selection: $vfsMode) {
                            Text("Read-only").tag(VFSMode.readOnly)
                            Text("Read and write").tag(VFSMode.readWrite)
                        }
                        .labelsHidden()
                        .frame(maxWidth: 240)
                    }
                    FormRow(labelText: String(localized: "Connect at Login", comment: "Setting: the network drive is connected when the person logs in to the Mac."), help: nil) {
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
            backend: backend,
            // Fixed when the volume is added; an edit keeps it (#206).
            cacheDrive: backend == .nfs
                ? (editing?.cacheDrive ?? (editing == nil ? NetworkVolumeCache.driveForNewVolume(readOnly: vfsMode == .readOnly) : nil))
                : nil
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
