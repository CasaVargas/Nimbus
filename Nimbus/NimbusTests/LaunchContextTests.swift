import Foundation
import Testing
@testable import Nimbus

@Suite("LaunchContext")
@MainActor
struct LaunchContextTests {
    @Test func plainEnvironmentIsANormalLaunch() {
        let context = LaunchContext.detect(
            environment: ["HOME": "/Users/someone", "XCODE_RUNNING_FOR_PREVIEWS": "0"],
            isXCTestLoaded: false
        )

        #expect(context == .normal)
        #expect(context.managesSystemProcesses)
    }

    @Test(arguments: ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"])
    func testEnvironmentKeyMarksATestHost(key: String) {
        let context = LaunchContext.detect(environment: [key: ""], isXCTestLoaded: false)

        #expect(context == .testHost)
        #expect(!context.managesSystemProcesses)
    }

    @Test func loadedXCTestMarksATestHost() {
        #expect(LaunchContext.detect(environment: [:], isXCTestLoaded: true) == .testHost)
    }

    @Test func previewFlagMarksAPreviewHost() {
        let context = LaunchContext.detect(
            environment: ["XCODE_RUNNING_FOR_PREVIEWS": "1"],
            isXCTestLoaded: false
        )

        #expect(context == .previewHost)
        #expect(!context.managesSystemProcesses)
    }

    /// The process running this test is the real test host.
    @Test func runningTestHostIsDetected() {
        #expect(LaunchContext.current == .testHost)
    }

    /// The environment alone must identify the host: `NimbusApp.bootstrap()`
    /// can run before XCTest is loaded into the process.
    @Test func runningTestHostIsDetectedFromEnvironmentAlone() {
        let context = LaunchContext.detect(
            environment: ProcessInfo.processInfo.environment,
            isXCTestLoaded: false
        )

        #expect(context == .testHost)
    }

    /// `start()` without injected hooks is the production path. In a test
    /// host it must not run the binary (or the cleanup that precedes it).
    @Test func daemonDoesNotStartInATestHost() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Nimbus-LaunchContextTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("ran")
        let binary = directory.appendingPathComponent("rclone")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)

        let daemon = RcloneDaemon()
        await daemon.start(binaryPath: binary.path)

        #expect(daemon.status == .idle)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    /// A test or preview that mounts a view with the default store must not
    /// edit the mounts of the app installed on this Mac. Checks locations
    /// only, so it can never touch that file itself.
    @Test func mountsStoreStaysOutOfRealDataInATestHost() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
        #expect(MountConfigStore.defaultURL(context: .normal).path == support + "/Nimbus/mount-configs.json")
        for url in [MountConfigStore.defaultURL(), MountConfigStore.defaultURL(context: .previewHost)] {
            #expect(!url.path.hasPrefix(support))
            #expect(url.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        }
        // Each store gets its own file, so one test's mounts never reach another's.
        #expect(MountConfigStore.defaultURL() != MountConfigStore.defaultURL())
    }

    /// The transfer history used to be the user's own file in a test host, so
    /// the restic tests listed a made-up restore in the installed app.
    @Test func transferHistoryStaysOutOfRealDataInATestHost() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
        #expect(TransferHistoryFile.defaultURL(context: .normal).path == support + "/Nimbus/transfer-history-v1.json")
        for url in [TransferHistoryFile.defaultURL(), TransferHistoryFile.defaultURL(context: .previewHost)] {
            #expect(!url.path.hasPrefix(support))
            #expect(url.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        }
        #expect(TransferHistoryFile.defaultURL() != TransferHistoryFile.defaultURL())
    }
}
