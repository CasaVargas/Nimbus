import SwiftUI

/// The nudge that scheduled backups only run while Nimbus is open, with the
/// Open at Login and Run Backups When Nimbus Is Closed toggles. Shared by
/// the editor and the Backups screen footer.
enum OpenAtLoginNote {
    static var text: String {
        String(localized: "Scheduled backups run while Nimbus is open, including from the menu bar.")
    }

    static var runsWhenClosedLabel: String {
        String(localized: "Run Backups When Nimbus Is Closed",
               comment: "A switch that lets scheduled backups run in the background while the Nimbus app is not open")
    }

    /// True while any of the schedules runs on its own and both Open at
    /// Login and Run Backups When Nimbus Is Closed are off.
    static func isShown(schedules: [BackupSchedule], openAtLoginIsOn: Bool, runsWhenClosed: Bool = false) -> Bool {
        !openAtLoginIsOn && !runsWhenClosed && schedules.contains { $0 != .manual }
    }
}

struct OpenAtLoginNoteView: View {
    @Binding var isOn: Bool
    /// Run Backups When Nimbus Is Closed; nil hides the toggle (previews).
    var runsWhenClosed: Binding<Bool>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            Text(verbatim: OpenAtLoginNote.text)
                .font(DesignSystem.Typography.caption)
                .foregroundStyle(DesignSystem.Color.semantic.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(String(localized: "Open at Login", comment: "Setting: Nimbus opens when the person logs in to the Mac."), isOn: $isOn)
                .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
            if let runsWhenClosed {
                Toggle(isOn: runsWhenClosed) { Text(verbatim: OpenAtLoginNote.runsWhenClosedLabel) }
                    .foregroundStyle(DesignSystem.Color.semantic.textPrimary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension LaunchAtLoginService {
    /// A toggle binding that registers or unregisters the login item.
    var enabledBinding: Binding<Bool> {
        Binding(
            get: { self.isEnabled },
            set: { on in
                if on { self.register() } else { Task { await self.unregister() } }
            }
        )
    }
}

extension BackgroundBackupsService {
    /// A toggle binding that registers or unregisters the backups agent.
    var enabledBinding: Binding<Bool> {
        Binding(
            get: { self.isEnabled },
            set: { on in
                if on { self.register() } else { Task { await self.unregister() } }
            }
        )
    }
}
