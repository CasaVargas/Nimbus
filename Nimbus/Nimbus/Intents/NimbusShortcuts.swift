import AppIntents

/// The actions Spotlight and the Shortcuts gallery offer without the user
/// building a shortcut.
struct NimbusShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunBackupIntent(),
            phrases: [
                "Run \(\.$backup) in \(.applicationName)",
                "Back up \(\.$backup) with \(.applicationName)",
                "Run a \(.applicationName) backup",
            ],
            shortTitle: LocalizedStringResource("Run Backup", comment: "Name of an action that runs a saved backup. Run is a verb."),
            systemImageName: "clock.arrow.circlepath")
        AppShortcut(
            intent: CopyShareLinkIntent(),
            phrases: ["Copy a \(.applicationName) share link"],
            shortTitle: LocalizedStringResource("Copy Share Link", comment: "Name of an action and a button: makes a share link and puts it on the clipboard. Copy is a verb."),
            systemImageName: "link")
        AppShortcut(
            intent: KeepDownloadedIntent(),
            phrases: ["Keep downloaded with \(.applicationName)"],
            shortTitle: LocalizedStringResource("Keep Downloaded", comment: "Name of an action: files or folders stay downloaded to this Mac."),
            systemImageName: "arrow.down.circle")
        AppShortcut(
            intent: AllowRemovingDownloadIntent(),
            phrases: ["Allow removing download with \(.applicationName)"],
            shortTitle: LocalizedStringResource("Allow Removing Download", comment: "Name of an action, the opposite of Keep Downloaded: macOS may again remove the downloaded copy from this Mac. The file stays in the cloud."),
            systemImageName: "icloud.and.arrow.up")
    }

    static let shortcutTileColor: ShortcutTileColor = .blue
}
