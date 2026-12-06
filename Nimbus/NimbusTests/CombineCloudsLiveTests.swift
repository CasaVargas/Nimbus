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
            downloadedSizeStore: nil,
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

    /// Builds `Remote`s from the live daemon the way `RemotesViewModel.loadRemotes` does.
    private func loadRemotes(_ client: RcloneClient) async throws -> [Remote] {
        let names = try await client.listRemotes()
        let configs = try await client.configDump()
        return names.map { name in
            let config = configs[name] ?? [:]
            return Remote(name: name, type: config["type"] ?? "unknown", config: config)
        }
    }

    @Test func removingACloudUpdatesAndRemovesItsCombinesAndReloadsFromDisk() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("CombineRemovalLive-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let alphaDir = root.appendingPathComponent("alpha")
        let betaDir = root.appendingPathComponent("beta")
        try fm.createDirectory(at: alphaDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: betaDir, withIntermediateDirectories: true)
        try Data("hello alpha".utf8).write(to: alphaDir.appendingPathComponent("alpha.txt"))
        try Data("hello beta".utf8).write(to: betaDir.appendingPathComponent("beta.txt"))

        let config = root.appendingPathComponent("rclone.conf")
        let initialConfig = """
        [alpha]
        type = alias
        remote = \(alphaDir.path)

        [beta]
        type = alias
        remote = \(betaDir.path)

        [both]
        type = combine
        upstreams = a=alpha: b=beta:

        [solo]
        type = combine
        upstreams = a=alpha:

        """
        try Data(initialConfig.utf8).write(to: config)
        let port = Self.port + 1

        // 1. Remove alpha through CloudMonitor against a first daemon.
        do {
            let (firstDaemon, firstClient) = try await startDaemon(configPath: config.path, port: port)
            defer {
                firstDaemon.terminate()
                firstDaemon.waitUntilExit()
            }
            let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CombineRemovalLive"))
            let monitor = CloudMonitor(loadRemotes: { try? await self.loadRemotes(firstClient) }, status: status)
            await monitor.refresh()
            #expect(monitor.remotes.map(\.name).sorted() == ["alpha", "beta", "both", "solo"])

            let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
            #expect(plan.steps == [
                .update(combine: "both", upstreams: "b=beta:", droppedFolders: ["a"]),
                .remove(combine: "solo", droppedFolders: ["a"]),
            ])
            try await monitor.remove(confirmed: plan, client: firstClient, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)

            #expect(monitor.remotes.map(\.name).sorted() == ["beta", "both"])
            let dump = try await firstClient.configDump()
            #expect(dump["alpha"] == nil)
            #expect(dump["solo"] == nil)
            #expect(dump["both"]?["upstreams"] == "b=beta:")
            let listed = try await firstClient.listFiles(fs: "both:", remote: "")
            #expect(listed.map(\.name) == ["b"])
        }

        // 2. A fresh rclone process on the same config reads the same from disk.
        let (reloadedDaemon, reloadedClient) = try await startDaemon(configPath: config.path, port: port)
        defer {
            reloadedDaemon.terminate()
            reloadedDaemon.waitUntilExit()
        }
        #expect(try await reloadedClient.listRemotes().sorted() == ["beta", "both"])
        let dump = try await reloadedClient.configDump()
        #expect(dump["both"]?["upstreams"] == "b=beta:")
        let listed = try await reloadedClient.listFiles(fs: "both:", remote: "")
        #expect(listed.map(\.name) == ["b"])
        let betaFiles = try await reloadedClient.listFiles(fs: "both:", remote: "b")
        #expect(betaFiles.map(\.name) == ["beta.txt"])
    }
}
