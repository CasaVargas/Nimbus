import Foundation
import Testing
@testable import Nimbus

@Suite("OrphanProcesses")
struct OrphanProcessesTests {
    private let rclone = "/opt/homebrew/bin/rclone"

    private func daemon(
        pid: pid_t = 500, parent: pid_t = 1, port: Int = 5572, bandwidthLimit: String = "", transfers: Int = 4
    ) -> RunningProcess {
        RunningProcess(pid: pid, parentPID: parent, arguments: [rclone] + RcloneDaemon.launchArguments(
            port: port, bandwidthLimit: bandwidthLimit, concurrentTransfers: transfers
        ))
    }

    private func process(_ arguments: String..., pid: pid_t = 500, parent: pid_t = 1) -> RunningProcess {
        RunningProcess(pid: pid, parentPID: parent, arguments: [rclone] + arguments)
    }

    private func daemons(_ processes: RunningProcess...) -> [pid_t] {
        OrphanProcesses.daemons(in: processes, ports: 5572...5580)
    }

    private func nfsServers(_ processes: RunningProcess...) -> [pid_t] {
        OrphanProcesses.nfsServers(in: processes, ports: 19049...19149)
    }

    // MARK: Daemons

    @Test func endsOurOrphanedDaemon() {
        #expect(daemons(daemon(pid: 42)) == [42])
        #expect(daemons(daemon(pid: 43, port: 5580, bandwidthLimit: "08:00,512k 12:00,off", transfers: 32)) == [43])
    }

    @Test func endsDaemonsOrphanedByEarlierVersions() {
        #expect(daemons(
            process("rcd", "--rc-addr", "127.0.0.1:5572", "--rc-serve", "--bwlimit", "off", "--transfers", "4"),
            process("rcd", "--rc-no-auth", "--rc-addr", "127.0.0.1:5573", "--rc-allow-origin=*", "--rc-serve",
                    "--bwlimit", "1M", "--transfers", "8", pid: 501)
        ) == [500, 501])
    }

    @Test func keepsAnotherRunningBuildsDaemon() {
        #expect(daemons(daemon(parent: 78318)).isEmpty)
    }

    @Test func keepsTheUsersOwnDaemon() {
        // Parent 1 alone proves nothing: launchd agents and nohup'd commands
        // have it too.
        #expect(daemons(
            process("rcd"),
            process("rcd", "--rc-no-auth"),
            process("rcd", "--rc-addr", "127.0.0.1:5572"),
            process("rcd", "--rc-web-gui", "--rc-addr", "127.0.0.1:5572", "--rc-serve")
        ).isEmpty)
    }

    @Test func keepsDaemonsWithExtraArguments() {
        var own = daemon().arguments
        own += ["--config", "/Users/me/other.conf"]
        #expect(daemons(RunningProcess(pid: 500, parentPID: 1, arguments: own)).isEmpty)
    }

    @Test func keepsDaemonsOutsideOurPorts() {
        #expect(daemons(daemon(port: 5571), daemon(port: 5581)).isEmpty)
    }

    @Test func keepsProcessesThatOnlyMentionOurCommand() {
        let joined = daemon().arguments.joined(separator: " ")
        #expect(daemons(
            RunningProcess(pid: 500, parentPID: 1, arguments: ["/bin/sh", "-c", joined]),
            RunningProcess(pid: 501, parentPID: 1, arguments: [])
        ).isEmpty)
    }

    // MARK: NFS servers

    @Test func endsOurOrphanedNFSServers() {
        #expect(nfsServers(
            process("serve", "nfs", "gdrive:My Files", "--addr", "localhost:19049", "--vfs-cache-mode", "writes"),
            process("serve", "nfs", "s3:bucket", "--addr", "localhost:19149", "--read-only", pid: 501)
        ) == [500, 501])
    }

    @Test @MainActor func matchesWhatMountManagerLaunches() {
        let server = MountManager.makeNFSProcess(
            binaryPath: rclone, remote: "gdrive:", port: 19050, readOnly: true, baseEnvironment: [:]
        )
        #expect(nfsServers(
            RunningProcess(pid: 7, parentPID: 1, arguments: [rclone] + (server.arguments ?? []))
        ) == [7])
    }

    @Test func keepsNFSServersThatAreNotOurOrphans() {
        #expect(nfsServers(
            process("serve", "nfs", "gdrive:", "--addr", "localhost:19049", "--read-only", parent: 78318),
            process("serve", "nfs", "gdrive:"),
            process("serve", "nfs", "gdrive:", "--addr", "localhost:2049", "--read-only"),
            process("serve", "nfs", "gdrive:", "--addr", "0.0.0.0:19049", "--read-only"),
            process("serve", "nfs", "gdrive:", "--addr", "localhost:19049", "--read-only", "--config", "/x"),
            process("serve", "webdav", "gdrive:", "--addr", "localhost:19049", "--read-only")
        ).isEmpty)
    }

    // MARK: Volumes of servers that are kept

    @Test func keptServerPortsLeaveOutTheOnesBeingEnded() {
        let processes = [
            process("serve", "nfs", "a:", "--addr", "localhost:19049", "--read-only", pid: 1001),
            process("serve", "nfs", "b:", "--addr", "localhost:19050", "--read-only", pid: 1002, parent: 900),
            process("serve", "nfs", "c:", "--addr=127.0.0.1:2049", pid: 1003, parent: 901),
            process("serve", "nfs", "d:", pid: 1004, parent: 902),
        ]
        #expect(OrphanProcesses.nfsPorts(of: processes, excluding: [1001]) == [19050, 2049])
    }

    @Test func findsVolumesServedFromAPort() {
        // Captured from `nfsstat -m` on macOS 27, trimmed.
        let output = """
        /Users/me/My Files from localhost:/
          -- Original mount options:
             General mount flags: 0x100018 nodev,nosuid,nobrowse
             NFS parameters: vers=3,tcp,port=19050,mountport=19050,soft,noresvport,nolocks,timeo=50
             File system locations:
               / @ localhost (127.0.0.1,::1)
          -- Current mount parameters:
             General mount flags: 0x4100018 nodev,nosuid,nobrowse,multilabel
             NFS parameters: vers=3,tcp,port=19050,mountport=19050,nomntudp,soft
             Status flags: 0x0

        /Users/me/S3 from localhost:/
          -- Original mount options:
             NFS parameters: vers=3,tcp,port=19051,mountport=19051,soft
        """
        #expect(OrphanProcesses.mountPoints(servedFrom: [19050], nfsstatOutput: output) == ["/Users/me/My Files"])
        #expect(OrphanProcesses.mountPoints(servedFrom: [9050, 1905], nfsstatOutput: output).isEmpty)
        #expect(OrphanProcesses.mountPoints(servedFrom: [19050], nfsstatOutput: "garbage port=19050").isEmpty)
    }

    // MARK: Reading the process table

    private func argumentBlock(count: Int32, _ strings: String...) -> [UInt8] {
        withUnsafeBytes(of: count) { Array($0) }
            + Array("/opt/homebrew/bin/rclone".utf8) + [0, 0, 0, 0]
            + strings.flatMap { Array($0.utf8) + [0] }
    }

    @Test func parsesArgumentsAndStopsBeforeTheEnvironment() {
        let block = argumentBlock(count: 3, "rclone", "", "a b", "RCLONE_RC_PASS=x")
        #expect(OrphanProcesses.parseArguments(block) == ["rclone", "", "a b"])
    }

    @Test func unparsableArgumentsYieldNothing() {
        #expect(OrphanProcesses.parseArguments([]) == nil)
        #expect(OrphanProcesses.parseArguments([1, 0]) == nil)
        #expect(OrphanProcesses.parseArguments(argumentBlock(count: 0, "rclone")) == nil)
        #expect(OrphanProcesses.parseArguments(argumentBlock(count: -1, "rclone")) == nil)
        #expect(OrphanProcesses.parseArguments(argumentBlock(count: 5, "rclone", "rcd")) == nil)
        #expect(OrphanProcesses.parseArguments(Array(argumentBlock(count: 2, "rclone", "rcd").dropLast())) == nil)
        #expect(OrphanProcesses.parseArguments(argumentBlock(count: 1, "x").dropLast(2) + [0xFF, 0]) == nil)
    }

    @Test func snapshotSeesALiveChildUnderItsParent() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        let found = try #require(OrphanProcesses.snapshot().first { $0.pid == child.processIdentifier })
        #expect(found.parentPID == getpid())
        #expect(found.arguments == ["/bin/sleep", "30"])
    }

    /// The assumption everything above rests on: macOS hands a child whose
    /// parent has exited to launchd, pid 1.
    @Test func snapshotSeesAnOrphanUnderLaunchd() throws {
        let parent = Process()
        let output = Pipe()
        parent.executableURL = URL(fileURLWithPath: "/bin/sh")
        parent.arguments = ["-c", "/bin/sleep 30 >/dev/null 2>&1 & echo $!"]
        parent.standardOutput = output
        try parent.run()
        parent.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let orphan = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(orphan, SIGTERM) }
        // `sh` can exit before its forked child has exec'd `sleep`; until
        // then the child still carries the shell's arguments.
        func snapshotEntry() -> RunningProcess? {
            OrphanProcesses.snapshot().first { $0.pid == orphan }
        }
        var entry = snapshotEntry()
        let deadline = Date.now.addingTimeInterval(5)
        while entry?.arguments != ["/bin/sleep", "30"], Date.now < deadline {
            usleep(10_000)
            entry = snapshotEntry()
        }
        let found = try #require(entry)
        #expect(found.parentPID == 1)
        #expect(found.arguments == ["/bin/sleep", "30"])
    }
}
