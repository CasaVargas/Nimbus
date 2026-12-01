import Foundation
import Testing
import RcloneKit
@testable import Nimbus

/// "Combine Clouds" against a real rclone on a scratch config and scratch local
/// folders, including a fresh rclone process reload to verify goconfig
/// round-tripping. Opt-in, like the other live suites:
///
///     TEST_RUNNER_NIMBUS_LIVE_RCLONE=$(which rclone) xcodebuild test \
///       -only-testing:NimbusTests/CombineCloudsLiveTests …
@Suite("CombineCloudsLive", .serialized, .enabled(if: LiveRclone.path != nil))
@MainActor
struct CombineCloudsLiveTests {
    static let port = 5599

    private func startDaemon(configPath: String, port: Int) async throws -> (Process, RcloneClient) {
        let daemon = Process()
        daemon.executableURL = URL(fileURLWithPath: LiveRclone.path!)
        daemon.arguments = ["rcd", "--config", configPath, "--rc-no-auth", "--rc-addr", "127.0.0.1:\(port)"]
        daemon.standardOutput = FileHandle.nullDevice
        daemon.standardError = FileHandle.nullDevice
        try daemon.run()
        let client = RcloneClient(port: port)
        for _ in 0..<50 where (try? await client.listJobs()) == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        return (daemon, client)
    }

    @Test func createsCombineWithSpacesAndBacktickAndReloadsFromDisk() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CombineCloudsLive-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let alphaDir = root.appendingPathComponent("My Docs")
        let betaDir = root.appendingPathComponent("notes`2026")
        try fm.createDirectory(at: alphaDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: betaDir, withIntermediateDirectories: true)
        try Data("hello alpha".utf8).write(to: alphaDir.appendingPathComponent("alpha.txt"))
        try Data("hello beta".utf8).write(to: betaDir.appendingPathComponent("beta.txt"))

        let config = root.appendingPathComponent("rclone.conf")
        let initialConfig = """
        [localroot]
        type = alias
        remote = \(root.path)

        """
        try Data(initialConfig.utf8).write(to: config)

        // 1. Start first rclone daemon and create the combine through CombineCloudsSetup.
        let (firstDaemon, firstClient) = try await startDaemon(configPath: config.path, port: Self.port)
        let localRemote = Remote(name: "localroot", type: "alias", config: ["remote": root.path])
        let setup = CombineCloudsSetup(
            client: firstClient,
            remotes: [localRemote],
            combineInitiallyInFinder: false,
            isInFinder: { _ in false },
            pinStore: nil,
            uploadFailureStore: nil,
            initialRows: []
        )
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "localroot", path: "My Docs"), for: setup.rows[0].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "localroot", path: "notes`2026"), for: setup.rows[1].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "localroot", path: "Created Folder"), for: setup.rows[2].id)

        await setup.submit()
        firstDaemon.terminate()
        firstDaemon.waitUntilExit()

        #expect(setup.phase == .done(name: "Clouds", wroteConfig: true))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("Created Folder").path))

        // 2. Start a fresh rclone process on the same config so goconfig reloads it from disk.
        let (reloadedDaemon, reloadedClient) = try await startDaemon(configPath: config.path, port: Self.port)
        defer {
            reloadedDaemon.terminate()
            reloadedDaemon.waitUntilExit()
        }

        let topLevel = try await reloadedClient.listFiles(fs: "Clouds:", remote: "")
        #expect(Set(topLevel.map(\.name)) == ["My Docs", "notes 2026", "Created Folder"])

        let alphaFiles = try await reloadedClient.listFiles(fs: "Clouds:", remote: "My Docs")
        #expect(alphaFiles.map(\.name) == ["alpha.txt"])

        let betaFiles = try await reloadedClient.listFiles(fs: "Clouds:", remote: "notes 2026")
        #expect(betaFiles.map(\.name) == ["beta.txt"])

        let createdFiles = try await reloadedClient.listFiles(fs: "Clouds:", remote: "Created Folder")
        #expect(createdFiles.isEmpty)
    }
}
