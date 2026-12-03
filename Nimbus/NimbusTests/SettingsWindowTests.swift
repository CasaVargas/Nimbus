import Foundation
import RcloneKit
import SwiftUI
import Testing
@testable import Nimbus

/// Each Settings pane in the real window: chrome, backdrop and header. The
/// sidebar is hidden, because its List renders differently on each Mac; check
/// it in the Xcode previews.
@Suite("Settings window", .serialized)
@MainActor
struct SettingsWindowTests {
    @Test(arguments: [SettingsTab.general, .finder, .transfers, .storage, .advanced, .about])
    func rendersPaneInWindow(_ tab: SettingsTab) async throws {
        try await render(tab, scheme: .dark, named: "Settings-Window-\(tab.rawValue)")
    }

    @Test func rendersGeneralInLight() async throws {
        try await render(.general, scheme: .light, named: "Settings-Window-general-light")
    }

    private func render(_ tab: SettingsTab, scheme: Appearance, named name: String) async throws {
        let settings = AppSettings(defaults: ScratchDefaults.make("SettingsWindow-\(name)"))
        settings.appearance = scheme
        settings.disabledFileProviderDomains = ["Photo Archive"]
        let daemon = RcloneDaemon(
            testStatus: .connected,
            activeBinaryPath: settings.rcloneBinaryPath,
            rcloneVersion: "rclone v1.74.0",
            port: 5572
        )
        let storage = await Self.storageModel()

        try SnapshotHelpers.assertWindowSnapshot(
            SceneAppearanceRoot(settings: settings) {
                SettingsView(
                    generalModel: GeneralSettingsModel(cacheUsage: .available(4_194_304)),
                    storageModel: storage,
                    initialTab: tab,
                    finderRemotes: [
                        Remote(name: "Personal", type: "drive", config: [:]),
                        Remote(name: "Work", type: "onedrive", config: [:]),
                        Remote(name: "Photo Archive", type: "b2", config: [:]),
                    ],
                    showsSidebar: false
                )
                .environment(daemon)
                .environment(LaunchAtLoginService(refreshOnInit: false))
                .environment(BackgroundBackupsService(refreshOnInit: false))
                .environment(\.transferNotifier, NotificationFixture())
                .environment(\.diagnosticsService, DiagnosticsService(info: .init(
                    nimbusVersion: "1.7.0", buildNumber: "1.7.0", macOSVersion: "macOS 15.0", architecture: "arm64")))
            },
            contentSize: SettingsView.windowSize,
            configureWindow: { window in
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
            },
            named: name
        )
    }

    private static func storageModel() async -> DownloadedStorageModel {
        let entry = { (id: String, size: Int64) in
            MaterializedEntry(identifier: id, filename: id, size: size, isFolder: false)
        }
        let model = DownloadedStorageModel(source: .init(
            domains: { ["Personal", "Work", "Dropbox"] },
            entries: { remote in
                switch remote {
                case "Personal": [entry("p:a.mov", 9_200_000_000)]
                case "Work": [entry("w:b.key", 5_100_000_000), entry("w:c.pdf", 2_300_000)]
                default: [entry("d:c.zip", 3_600_000_000)]
                }
            },
            pins: { _ in [] },
            evict: { _, _ in 0 }
        ))
        await model.load()
        return model
    }
}

private actor NotificationFixture: TransferNotifying {
    func authorizationStatus() async -> NotificationAuthorizationStatus { .authorized }
    func requestAuthorization() async throws -> Bool { true }
    func deliver(_ record: TransferRecord, mode: TransferNotificationMode) async {}
}
