import SwiftUI

/// Inline detail pane shown under the selected `MountRow`.
/// Reference: Disk Utility's right-hand inspector pane.
struct MountInspector: View {
    let config: MountConfig
    let lastMountedAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            detail(label: "Mount Point", value: Self.mountPointText(config.mountPoint))
            detail(label: LocalizedStringResource("Remote", comment: "Label of the cloud shown in Finder or connected as a network drive. Remote is rclone's word for a cloud."), value: config.remote)
            detail(label: LocalizedStringResource("Backend", comment: "Label of the way Nimbus shows a cloud in Finder: macOS's File Provider or a network drive."), value: config.backend.displayName)
            detail(label: LocalizedStringResource("VFS Mode", comment: "Label of how a network drive handles changes. VFS (virtual file system) is rclone's term."), value: config.vfsMode.displayName)
            detail(label: LocalizedStringResource("Mount at Launch", comment: "Label of a setting that is on or off, for a Finder location or a network drive: it is mounted when Nimbus starts."), value: Self.autoMountText(config.autoMount))
            if let date = lastMountedAt {
                detail(label: LocalizedStringResource("Last Mounted", comment: "Label before the date a cloud was last shown in Finder or connected as a network drive."), value: Self.formatter.string(from: date))
            }
        }
        .padding(DesignSystem.Spacing.m)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Radius.card, style: .continuous)
                .fill(DesignSystem.Color.semantic.surfaceSubtle)
        )
        .padding(.leading, DesignSystem.Spacing.l)
        .padding(.vertical, DesignSystem.Spacing.xs)
    }

    /// Finder hosts a File Provider mount under CloudStorage, so it has no mount point of its own.
    static func mountPointText(_ mountPoint: String) -> String {
        mountPoint.isEmpty
            ? String(localized: "Finder (CloudStorage)", comment: "Where a cloud shown in Finder lives. CloudStorage is the name of a macOS folder and stays as it is.")
            : mountPoint
    }

    static func autoMountText(_ on: Bool) -> String {
        on ? String(localized: "Setting on", defaultValue: "On", comment: "The state of a switch or setting: on")
           : String(localized: "Off", comment: "The state of a switch or setting: off")
    }

    private func detail(label: LocalizedStringResource, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.m) {
            Text(label)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .frame(width: 100, alignment: .trailing)
            Text(verbatim: value)
                .font(DesignSystem.Typography.body)
                .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
                .textSelection(.enabled)
            Spacer()
        }
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}

#Preview("MountInspector") {
    MountInspector(
        config: MountConfig(
            remote: "gdrive:",
            mountPoint: "/Users/me/Cloud/gdrive",
            vfsMode: .readWrite,
            autoMount: true,
            backend: .nfs
        ),
        lastMountedAt: Date()
    )
    .frame(width: 600)
    .padding()
}
