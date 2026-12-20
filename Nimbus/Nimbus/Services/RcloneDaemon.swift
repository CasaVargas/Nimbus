import Foundation
import Observation
import RcloneKit
import os

@Observable
@MainActor
final class RcloneDaemon {
    enum Status: Equatable {
        case idle
        case starting
        case connected
        /// Stopped after sitting unused (`IdleDisconnectController`); any
        /// use wakes it. Not an error.
        case asleep
        case error(String)
    }

    /// Why the engine did not come up, in a whole sentence each. The text
    /// goes into `Status.error`.
    enum StartProblem: Equatable {
        case noFreePort(ClosedRange<Int>)
        /// `reason` is the system's own text.
        case couldNotStart(reason: String)
        case noAnswer(attempts: Int)
        case exited

        var text: String {
            switch self {
            case .noFreePort(let range):
                // Built first: a number inside the sentence would get a thousands separator.
                let ports = "\(range.lowerBound)...\(range.upperBound)"
                return String(localized: "No available port in range \(ports)",
                              comment: "Why the connection engine did not start. The text after “range” is the first and last port number, such as 5572...5580.")
            case .couldNotStart(let reason):
                return String(localized: "Failed to start rclone: \(reason)",
                              comment: "Why the connection engine did not start. The text after the colon is the reason the system gave.")
            case .noAnswer(let attempts):
                return String(localized: "Rclone failed to respond after \(attempts) health checks",
                              comment: "Why the connection engine is not usable: it started but did not answer. The number is how many times Nimbus asked it.")
            case .exited:
                return String(localized: "Rclone process exited unexpectedly",
                              comment: "Why the connection engine is not running: it started and then quit by itself.")
            }
        }
    }

    private(set) var status: Status = .idle
    private(set) var port: Int = 5572
    private(set) var activeBinaryPath: String?
    private(set) var rcloneVersion: String?
    /// True when the current engine was started by `wake`: the one before it
    /// was idle, so there are no transfers of its to abandon.
    private(set) var wokeFromSleep = false
    let client: RcloneClient

    private var process: Process?
    private var healthTask: Task<Void, Never>?
    private var lifecycleID: UUID?
    private var staleDaemonCleanupTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "app.casavargas.nimbus", category: "daemon")
#if DEBUG
    private let testStartupHooks: TestStartupHooks?
#endif

    private static let portRange = 5572...5580
    private static let log = DaemonLog.standard()

    init() {
        client = RcloneClient(authDefaults: AppGroup.defaults ?? .standard)
#if DEBUG
        testStartupHooks = nil
#endif
    }

#if DEBUG
    struct TestStartupHooks {
        let staleDaemonCleanup: () async -> Void
        let availablePort: () async -> Int?
        let rcloneVersion: (String) async -> String?
        let healthCheck: () async -> Bool
        let healthRetryDelay: (() async -> Void)?
        let maxHealthCheckAttempts: Int

        init(
            staleDaemonCleanup: @escaping () async -> Void,
            availablePort: @escaping () async -> Int?,
            rcloneVersion: @escaping (String) async -> String?,
            healthCheck: @escaping () async -> Bool = { false },
            healthRetryDelay: (() async -> Void)? = nil,
            maxHealthCheckAttempts: Int = 30
        ) {
            self.staleDaemonCleanup = staleDaemonCleanup
            self.availablePort = availablePort
            self.rcloneVersion = rcloneVersion
            self.healthCheck = healthCheck
            self.healthRetryDelay = healthRetryDelay
            self.maxHealthCheckAttempts = maxHealthCheckAttempts
        }
    }

    /// Test fixture initializer. It is excluded from release builds.
    init(
        testStatus: Status,
        activeBinaryPath: String? = nil,
        rcloneVersion: String? = nil,
        port: Int = 5572,
        testStartupHooks: TestStartupHooks? = nil
    ) {
        client = RcloneClient()
        status = testStatus
        self.activeBinaryPath = activeBinaryPath
        self.rcloneVersion = rcloneVersion
        self.port = port
        self.testStartupHooks = testStartupHooks
    }
#endif

    func start(
        binaryPath: String = "/usr/local/bin/rclone",
        bandwidthLimit: String = "",
        concurrentTransfers: Int = 4
    ) async {
        guard status != .connected && status != .starting else { return }
        guard mayStartDaemon else {
            logger.info("Not starting rclone: this process is a test or preview host")
            return
        }
        let lifecycleID = UUID()
        self.lifecycleID = lifecycleID
        status = .starting

        // Every launch shares this gate so restarts cannot race a prior
        // session's still-running stale-daemon cleanup.
        await waitForStaleDaemonCleanup()
        guard isCurrent(lifecycleID) else { return }

        guard let availablePort = await findAvailablePort() else {
            guard isCurrent(lifecycleID) else { return }
            status = .error(StartProblem.noFreePort(Self.portRange).text)
            return
        }
        guard isCurrent(lifecycleID) else { return }
        port = availablePort
        client.updatePort(availablePort)
        // A fresh pair per launch: a leaked one dies with this daemon.
        let credentials = RCCredentials.random()
        client.updateCredentials(credentials)

        let proc = Self.makeProcess(
            binaryPath: binaryPath,
            port: availablePort,
            credentials: credentials,
            bandwidthLimit: bandwidthLimit,
            concurrentTransfers: concurrentTransfers
        )
        // rclone's notices and errors, kept for diagnosis. Not in hosted
        // (test) launches, which never start a real daemon.
        if let log = Self.log {
            proc.standardError = log.makePipe()
        }

        do {
            try proc.run()
            guard isCurrent(lifecycleID) else {
                proc.terminate()
                return
            }
            process = proc
            activeBinaryPath = binaryPath
            logger.info("Started rclone on port \(availablePort), pid \(proc.processIdentifier)")
        } catch {
            guard isCurrent(lifecycleID) else { return }
            status = .error(StartProblem.couldNotStart(reason: UserFacingError.text(error)).text)
            return
        }

        let version = await readRcloneVersion(at: binaryPath)
        guard isCurrent(lifecycleID) else { return }
        rcloneVersion = version

        let maxAttempts = maximumHealthCheckAttempts
        for attempt in 1...maxAttempts {
            if await healthCheck() {
                guard isCurrent(lifecycleID) else { return }
                status = .connected
                logger.info("Rclone healthy after \(attempt) attempts")
                return
            }
            guard isCurrent(lifecycleID) else { return }
            if !proc.isRunning {
                let locked = await Self.configLockedWithoutKey(binaryPath: binaryPath)
                guard isCurrent(lifecycleID) else { return }
                status = .error(locked ? ConfigEncryptionState.lockedWithoutKeyMessage
                                       : StartProblem.exited.text)
                return
            }
            await waitForHealthRetry()
            guard isCurrent(lifecycleID) else { return }
        }

        guard isCurrent(lifecycleID) else { return }
        status = .error(StartProblem.noAnswer(attempts: maxAttempts).text)
    }

    func stop() {
        wokeFromSleep = false
        lifecycleID = nil
        healthTask?.cancel()
        healthTask = nil

        if let proc = process, proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
            logger.info("Stopped rclone daemon")
        }
        process = nil
        activeBinaryPath = nil
        rcloneVersion = nil
        status = .idle
    }

    /// Stops an idle engine. Unlike `stop`, the status says it's asleep, so
    /// nothing shows an error and `wake` knows to start it again.
    func sleep() {
        guard status == .connected else { return }
        stop()
        status = .asleep
        logger.info("rclone asleep after idling")
    }

    /// Starts a sleeping engine. A no-op in any other state.
    func wake(
        binaryPath: String,
        bandwidthLimit: String = "",
        concurrentTransfers: Int = 4
    ) async {
        guard status == .asleep else { return }
        logger.info("Waking rclone")
        wokeFromSleep = true
        await start(
            binaryPath: binaryPath,
            bandwidthLimit: bandwidthLimit,
            concurrentTransfers: concurrentTransfers
        )
    }

    func retry(
        binaryPath: String = "/usr/local/bin/rclone",
        bandwidthLimit: String = "",
        concurrentTransfers: Int = 4
    ) async {
        await restart(
            binaryPath: binaryPath,
            bandwidthLimit: bandwidthLimit,
            concurrentTransfers: concurrentTransfers
        )
    }

    func restartRequired(for configuredPath: String) -> Bool {
        status == .connected && activeBinaryPath != configuredPath
    }

    func restart(
        binaryPath: String,
        bandwidthLimit: String = "",
        concurrentTransfers: Int = 4
    ) async {
        stop()
        await start(
            binaryPath: binaryPath,
            bandwidthLimit: bandwidthLimit,
            concurrentTransfers: concurrentTransfers
        )
    }

    /// The configured `rclone rcd` child. Its environment carries the
    /// Keychain password command (never the password) and the RC server's
    /// credentials (env, not argv: argv is visible to every user via `ps`),
    /// and stdin is /dev/null so a locked config fails fast instead of
    /// waiting for a typed password.
    static func makeProcess(
        binaryPath: String,
        port: Int,
        credentials: RCCredentials,
        bandwidthLimit: String,
        concurrentTransfers: Int,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = launchArguments(
            port: port,
            bandwidthLimit: bandwidthLimit,
            concurrentTransfers: concurrentTransfers
        )
        proc.environment = RcloneEnvironment.childEnvironment(base: baseEnvironment)
            .merging(credentials.environment) { _, rc in rc }
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        return proc
    }

    /// Explains an early rcd exit when the cause is a config Nimbus can't
    /// unlock. Runs off the main actor: it shells out to rclone and security.
    nonisolated private static func configLockedWithoutKey(binaryPath: String) async -> Bool {
        await Task.detached(priority: .utility) {
            ConfigEncryptionState.read(binaryPath: binaryPath) == .lockedWithoutKey
        }.value
    }

    /// Builds the rclone command line used for every daemon launch. The empty
    /// persisted bandwidth preference is intentionally represented as rclone's
    /// explicit `off` value, while transfer count is clamped to the UI range.
    ///
    /// No `--rc-no-auth` and no `--rc-allow-origin`: the RC API can dump
    /// every credential (`config/dump`) and `--rc-serve` serves file
    /// contents, so it requires the per-launch credentials `makeProcess`
    /// puts in the environment, and sends no CORS headers, so a web page
    /// can't read its responses. Every client is native code.
    nonisolated static func launchArguments(
        port: Int,
        bandwidthLimit: String,
        concurrentTransfers: Int
    ) -> [String] {
        [
            "rcd",
            "--rc-addr", "127.0.0.1:\(port)",
            "--rc-serve",
            "--bwlimit", bandwidthLimit.isEmpty ? "off" : bandwidthLimit,
            "--transfers", String(min(max(concurrentTransfers, 1), 32)),
            // rclone drops a remote it hasn't used for 5 minutes and sets it
            // up again (several requests on OneDrive) on the next call.
            // Editing or removing a remote still drops it at once.
            "--fs-cache-expire-duration", "30m",
        ]
    }

    /// A test or preview host never starts the real daemon or runs the
    /// stale-daemon cleanup. Tests that drive `start()` on purpose inject
    /// `TestStartupHooks`, which replace the cleanup and port probe.
    private var mayStartDaemon: Bool {
#if DEBUG
        if testStartupHooks != nil { return true }
#endif
        return LaunchContext.current.managesSystemProcesses
    }

    private func isCurrent(_ lifecycleID: UUID) -> Bool {
        self.lifecycleID == lifecycleID
    }

    private func waitForStaleDaemonCleanup() async {
        if staleDaemonCleanupTask == nil {
            staleDaemonCleanupTask = Task { [weak self] in
                guard let self else { return }
                await self.performStaleDaemonCleanup()
            }
        }
        await staleDaemonCleanupTask?.value
    }

    private func performStaleDaemonCleanup() async {
#if DEBUG
        if let cleanup = testStartupHooks?.staleDaemonCleanup {
            await cleanup()
            return
        }
#endif
        guard LaunchContext.current.managesSystemProcesses else { return }
        await Self.killStaleRcloneDaemons(in: Self.portRange, logger: logger)
    }

    private func findAvailablePort() async -> Int? {
#if DEBUG
        if let availablePort = testStartupHooks?.availablePort {
            return await availablePort()
        }
#endif
        return await Self.findAvailablePort(in: Self.portRange)
    }

    private func readRcloneVersion(at binaryPath: String) async -> String? {
#if DEBUG
        if let rcloneVersion = testStartupHooks?.rcloneVersion {
            return await rcloneVersion(binaryPath)
        }
#endif
        return await Self.rcloneVersion(at: binaryPath)
    }

    private func healthCheck() async -> Bool {
#if DEBUG
        if let healthCheck = testStartupHooks?.healthCheck {
            return await healthCheck()
        }
#endif
        return await client.healthCheck()
    }

    private var maximumHealthCheckAttempts: Int {
#if DEBUG
        testStartupHooks?.maxHealthCheckAttempts ?? 30
#else
        30
#endif
    }

    private func waitForHealthRetry() async {
#if DEBUG
        if let healthRetryDelay = testStartupHooks?.healthRetryDelay {
            await healthRetryDelay()
            return
        }
#endif
        try? await Task.sleep(for: .milliseconds(500))
    }

    /// Ends the rclone daemons a crashed Nimbus left on our ports. Daemons of
    /// other running builds, and ones the user started, are kept; launch
    /// takes the next free port instead (`findAvailablePort`).
    nonisolated private static func killStaleRcloneDaemons(in range: ClosedRange<Int>, logger: Logger) async {
        await Task.detached(priority: .userInitiated) {
            let pids = OrphanProcesses.daemons(in: OrphanProcesses.snapshot(), ports: range)
            for pid in pids {
                kill(pid, SIGTERM)
                logger.info("Killed stale rclone process: \(pid)")
            }

            // Brief pause to let ports free up
            if !pids.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
            }
        }.value
    }

    nonisolated private static func findAvailablePort(in range: ClosedRange<Int>) async -> Int? {
        await Task.detached(priority: .userInitiated) {
            for port in range {
                if Self.isPortAvailable(port) {
                    return port
                }
            }
            return nil
        }.value
    }

    /// Runs outside the main actor because `waitUntilExit()` blocks.
    nonisolated private static func rcloneVersion(at binaryPath: String) async -> String? {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: binaryPath)
            proc.arguments = ["version"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice

            do {
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { return nil }

                let output = String(
                    data: pipe.fileHandleForReading.readDataToEndOfFile(),
                    encoding: .utf8
                )
                return output?.split(whereSeparator: \.isNewline).first.map(String.init)
            } catch {
                return nil
            }
        }.value
    }

    nonisolated private static func isPortAvailable(_ port: Int) -> Bool {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return false }
        defer { close(socketFD) }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}
