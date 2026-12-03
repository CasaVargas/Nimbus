import Foundation
import SwiftUI
import Testing
@testable import Nimbus

@Suite("Settings shell", .serialized)
@MainActor
struct SettingsViewTests {
    @Test func shellUsesSixDestinations() {
        #expect(SettingsTab.allCases == [.general, .finder, .transfers, .storage, .advanced, .about])
    }

    @Test func storageTabIsOfferedOnlyWithAStorageModel() {
        #expect(SettingsView().tabs == [.general, .finder, .transfers, .advanced, .about])
    }

    @Test func sceneRootAppliesLightAppearanceFromSettings() {
        let settings = settings()
        settings.appearance = .light
        let recorder = ColorSchemeRecorder()

        _ = SnapshotHelpers.renderHostedPNG(
            SceneAppearanceRoot(settings: settings) {
                ColorSchemeProbe(recorder: recorder)
            },
            size: CGSize(width: 40, height: 40)
        )

        #expect(recorder.colorScheme == .light)
    }

    @Test func rendersThreePaneShell() throws {
        let settings = settings()
        let daemon = RcloneDaemon(
            testStatus: .connected,
            activeBinaryPath: settings.rcloneBinaryPath,
            rcloneVersion: "rclone v1.74.0",
            port: 5572
        )
        let model = GeneralSettingsModel(
            cacheStore: SettingsCacheStoreFixture(bytes: 4_194_304),
            cacheUsage: .available(4_194_304)
        )

        try SnapshotHelpers.assertWindowSnapshot(
            SceneAppearanceRoot(settings: settings) {
                SettingsView(generalModel: model, showsSidebar: false)
                    .environment(daemon)
                    .environment(LaunchAtLoginService(refreshOnInit: false))
                    .environment(BackgroundBackupsService(refreshOnInit: false))
                    .environment(\.transferNotifier, NotificationAuthorizationFixture(status: .authorized))
                    .environment(\.diagnosticsService, diagnosticsService)
            },
            contentSize: SettingsView.windowSize,
            configureWindow: { window in
                window.toolbarStyle = .preference
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
            },
            named: "Settings-Shell"
        )
    }

    private var diagnosticsService: DiagnosticsService {
        DiagnosticsService(
            info: .init(
                nimbusVersion: "1.0.0",
                buildNumber: "42",
                macOSVersion: "macOS 15.0",
                architecture: "arm64"
            )
        )
    }

    private func settings() -> AppSettings {
        let defaults = ScratchDefaults.make("SettingsShell")
        return AppSettings(defaults: defaults)
    }
}

@MainActor
private final class ColorSchemeRecorder {
    var colorScheme: ColorScheme?
}

private struct ColorSchemeProbe: View {
    @Environment(\.colorScheme) private var colorScheme
    let recorder: ColorSchemeRecorder

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .task(id: colorScheme) {
                recorder.colorScheme = colorScheme
            }
    }
}

private actor NotificationAuthorizationFixture: TransferNotifying {
    private let status: NotificationAuthorizationStatus

    init(status: NotificationAuthorizationStatus) {
        self.status = status
    }

    func authorizationStatus() async -> NotificationAuthorizationStatus {
        status
    }

    func requestAuthorization() async throws -> Bool {
        status == .authorized
    }

    func deliver(_ record: TransferRecord, mode: TransferNotificationMode) async {}
}

private struct SettingsCacheStoreFixture: LocalCacheManaging {
    let bytes: Int64

    func cachedBytes() async throws -> Int64 {
        bytes
    }

    func clearCache() async throws {}
}

/// The wording of Settings and the services behind it, exactly as a person
/// reads it in English. These pin the text before and after it moved into
/// the catalogs; none re-records a fixture.
@Suite("Settings text")
@MainActor
struct SettingsTextTests {
    @Test func tabTitles() {
        #expect(SettingsTab.allCases.map(\.title) == ["General", "Finder", "Transfers", "Storage", "Advanced", "About"])
    }

    @Test func speedLimitTitles() {
        #expect(SpeedLimitChoice.unlimited.title == "No limit")
        #expect(SpeedLimitChoice.mb1.title == "1 MB/s")
        #expect(SpeedLimitChoice.mb50.title == "50 MB/s")
        #expect(SpeedLimitChoice.custom.title == "Custom…")
    }

    @Test func studioAppWording() {
        let beltr = StudioApp.all[0]
        #expect(beltr.tagline == "Karaoke from the music you already own, on your TV.")
        #expect(beltr.model == "Bought once, yours to keep.")
        #expect(beltr.buttonTitle == "See Beltr")
        let scribe = StudioApp.all[1]
        #expect(scribe.tagline == "A scanner for iPhone and iPad that reads what it scans.")
        #expect(scribe.model == "Free to try, Pro bought once.")
        #expect(scribe.buttonTitle == "View in the App Store")
    }

    @Test func installerMessages() {
        typealias F = RcloneInstaller.Failure
        #expect(F.network.message == "Couldn't reach rclone.org. Check your connection and try again.")
        #expect(F.unexpectedVersion.message == "rclone.org returned an unexpected version.")
        #expect(F.checksumMismatch.message == "The download didn't match rclone's published checksum, so it wasn't installed.")
        #expect(F.wontRun.message == "The downloaded rclone didn't run.")
    }

    @Test func configEncryptionMessages() {
        typealias E = ConfigEncryptionError
        #expect(E.keychain("").errorDescription == "Keychain refused to save the password.")
        #expect(E.keychain("denied").errorDescription == "Keychain: denied")
        #expect(E.configNotFound.errorDescription == "Couldn't find rclone.conf.")
        #expect(E.rclone("").errorDescription == "rclone couldn't change rclone.conf.")
        #expect(E.rclone("bad password").errorDescription == "bad password")
        #expect(E.notApplied.errorDescription == "rclone.conf didn't change. Nothing was lost; it's back as it was.")
        #expect(ConfigEncryptionState.lockedWithoutKeyMessage == "rclone.conf is locked with a password Nimbus doesn't have.")
    }

    @Test func updateStatusLines() {
        typealias P = RcloneInstaller.Phase
        func status(_ phase: P) -> String? { RcloneUpdateRow.statusText(for: phase) }
        #expect(status(.idle) == nil)
        #expect(status(.checking) == "Checking rclone.org…")
        #expect(status(.downloading(version: "1.76.0")) == "Downloading 1.76.0…")
        #expect(status(.verifying) == "Verifying…")
        #expect(status(.installing) == "Installing…")
        #expect(status(.installed(version: "1.76.0")) == "Updated to 1.76.0.")
        #expect(status(.upToDate(version: "1.76.0")) == "1.76.0 is the latest.")
        #expect(status(.failed(.wontRun)) == "The downloaded rclone didn't run.")
    }

    /// Each reason Nimbus gives itself is a whole sentence; only the
    /// system's own text is inserted.
    @Test func installFailuresAreWholeSentences() {
        typealias F = RcloneInstaller.Failure
        #expect(F.install(.couldNotUnpack).message == "Couldn't install rclone: the download couldn't be unpacked.")
        #expect(F.install(.noRcloneInside).message == "Couldn't install rclone: the download has no rclone in it.")
        #expect(F.install(.system("Disk full.")).message == "Couldn't install rclone: Disk full.")
    }

    @Test func daemonProblemsKeepTheirEnglish() {
        typealias P = RcloneDaemon.StartProblem
        // 5572 would print as "5,572" if it were a number in the sentence.
        #expect(P.noFreePort(5572...5580).text == "No available port in range 5572...5580")
        #expect(P.couldNotStart(reason: "no such file").text == "Failed to start rclone: no such file")
        #expect(P.exited.text == "Rclone process exited unexpectedly")
        for (attempts, text) in [(0, "0 health checks"), (1, "1 health checks"), (2, "2 health checks"), (30, "30 health checks")] {
            #expect(P.noAnswer(attempts: attempts).text == "Rclone failed to respond after \(text)")
        }
    }

    @Test func versionDetailLinesKeepTheirEnglish() {
        typealias T = RcloneVersionText
        // 5572 would print as "5,572" if it were a number in the sentence.
        #expect(T.detail(version: "v1.76.0", port: 5572, connected: true) == "rclone v1.76.0 on port 5572")
        #expect(T.detail(version: nil, port: 5572, connected: true) == "rclone Unknown on port 5572")
        #expect(T.detail(version: "v1.76.0", port: 5572, connected: false) == "rclone v1.76.0")
        #expect(T.detail(version: nil, port: 5572, connected: false) == "rclone Unknown")
        #expect(T.row("v1.76.0") == "v1.76.0")
        #expect(T.row(nil) == "Unknown")
        #expect(T.accessibility("v1.76.0") == "rclone version v1.76.0")
        #expect(T.accessibility(nil) == "rclone version Unknown")
    }

    @Test func anUnreadableRcloneVersionIsNilNotAWord() {
        let service = DiagnosticsService()
        #expect(service.sanitizedRcloneVersion(nil) == nil)
        #expect(service.sanitizedRcloneVersion("rclone v1.76.0-beta.1") == nil)
        #expect(service.sanitizedRcloneVersion("rclone 1.76.0") == nil)
        #expect(service.sanitizedRcloneVersion("garbage") == nil)
        #expect(service.sanitizedRcloneVersion("rclone v1.76.0") == "v1.76.0")
    }

    @Test func downloadedFilesHelpAgreesWithEachCount() {
        func help(_ files: Int, _ kept: Int = 0) -> String? { DownloadedFilesText.help(fileCount: files, keptCount: kept) }
        #expect(help(0) == nil)
        #expect(help(1) == "1 file downloaded")
        #expect(help(2) == "2 files downloaded")
        #expect(help(0, 3) == nil)
        #expect(help(1, 1) == "1 file downloaded. 1 file not removed: kept downloaded, open, or not yet uploaded.")
        #expect(help(2, 1) == "2 files downloaded. 1 file not removed: kept downloaded, open, or not yet uploaded.")
        #expect(help(1, 2) == "1 file downloaded. 2 files not removed: kept downloaded, open, or not yet uploaded.")
        #expect(help(5, 2) == "5 files downloaded. 2 files not removed: kept downloaded, open, or not yet uploaded.")
    }

    @Test func downloadedSizeSaysNoneForZero() {
        #expect(DownloadedFilesText.sizeText(0) == "None")
        #expect(DownloadedFilesText.sizeText(1_000_000) == ByteCountFormatter.string(fromByteCount: 1_000_000, countStyle: .file))
    }

    @Test func aboutVersionLine() {
        typealias A = AboutSettingsSection
        #expect(A.versionLine(version: "1.6.0", build: "1.6.0") == "Version 1.6.0")
        #expect(A.versionLine(version: "1.6.0", build: "42") == "Version 1.6.0 (42)")
        #expect(A.versionLine(version: nil, build: "42") == "Version Unknown (42)")
        #expect(A.versionLine(version: nil, build: nil) == "Version Unknown")
        #expect(A.versionLine(version: "1.6.0", build: nil) == "Version 1.6.0 (Unknown)")
    }

    @Test func launchAtLoginHint() {
        struct Boom: Error, LocalizedError { var errorDescription: String? { "boom" } }
        #expect(LaunchAtLoginService.message(for: Boom(), inApplicationsFolder: false)
                == "Move Nimbus to your Applications folder, then try again.")
        #expect(LaunchAtLoginService.message(for: Boom(), inApplicationsFolder: true) == "boom")
    }

    @Test func clashHeadline() {
        #expect(SendToNimbusSheet.clashHeadline(["a.txt"]) == "“a.txt” is already in that folder.")
        #expect(SendToNimbusSheet.clashHeadline(["a", "b"]) == "2 of these are already in that folder.")
        #expect(SendToNimbusSheet.clashHeadline(["a", "b", "c"]) == "3 of these are already in that folder.")
    }

    @Test func idleAndNotificationChoicesKeepTheirEnglish() {
        #expect(String(localized: "Never disconnect", defaultValue: "Never") == "Never")
        #expect(String(localized: "Never notify", defaultValue: "Never") == "Never")
    }
}
