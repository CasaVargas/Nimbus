import Darwin
import Foundation

/// One entry of the process table. `arguments` includes `argv[0]`.
struct RunningProcess: Equatable, Sendable {
    let pid: pid_t
    let parentPID: pid_t
    let arguments: [String]
}

/// Decides which rclone processes a crashed Nimbus left behind.
///
/// A process is ours to end only when it is orphaned (macOS hands a child
/// whose parent exited to launchd, pid 1) AND its arguments are exactly what
/// Nimbus launches. Either alone is not enough: a daemon the user runs from a
/// launch agent also has parent 1, and another running Nimbus build launches
/// the same arguments. Anything unclear is kept; the port probes step over it.
enum OrphanProcesses {
    private static let launchdPID: pid_t = 1

    /// Orphaned `rclone rcd` processes of ours listening in `ports`.
    static func daemons(in processes: [RunningProcess], ports: ClosedRange<Int>) -> [pid_t] {
        processes.filter { isOrphan($0) && isOurDaemon(Array($0.arguments.dropFirst()), ports: ports) }.map(\.pid)
    }

    /// Orphaned `rclone serve nfs` processes of ours listening in `ports`.
    static func nfsServers(in processes: [RunningProcess], ports: ClosedRange<Int>) -> [pid_t] {
        processes.filter { isOrphan($0) && isOurNFSServer(Array($0.arguments.dropFirst()), ports: ports) }.map(\.pid)
    }

    private static func isOrphan(_ process: RunningProcess) -> Bool {
        process.parentPID == launchdPID
    }

    private static func isOurDaemon(_ arguments: [String], ports: ClosedRange<Int>) -> Bool {
        guard let address = value(of: "--rc-addr", in: arguments),
              let port = port(in: address), ports.contains(port),
              let limit = value(of: "--bwlimit", in: arguments),
              let transfers = value(of: "--transfers", in: arguments).flatMap({ Int($0) })
        else { return false }
        let tail = ["--rc-serve", "--bwlimit", limit, "--transfers", String(transfers)]
        return [
            RcloneDaemon.launchArguments(port: port, bandwidthLimit: limit, concurrentTransfers: transfers),
            // What 1.2.2 to 1.4.2 launched, then 1.2.1 and earlier: an
            // update can follow a crash of the version before it.
            ["rcd", "--rc-addr", "127.0.0.1:\(port)"] + tail,
            ["rcd", "--rc-no-auth", "--rc-addr", "127.0.0.1:\(port)", "--rc-allow-origin=*"] + tail,
        ].contains(arguments)
    }

    private static func isOurNFSServer(_ arguments: [String], ports: ClosedRange<Int>) -> Bool {
        guard arguments.count > 2,
              let address = value(of: "--addr", in: arguments),
              let port = port(in: address), ports.contains(port)
        else { return false }
        return [true, false].contains {
            MountManager.nfsArguments(remote: arguments[2], port: port, readOnly: $0) == arguments
        }
    }

    // MARK: Volumes of servers that are kept

    /// Ports of the `rclone serve nfs` processes that will still be running
    /// once `ended` are gone.
    static func nfsPorts(of processes: [RunningProcess], excluding ended: [pid_t]) -> Set<Int> {
        Set(processes.compactMap { process in
            guard !ended.contains(process.pid),
                  process.arguments.dropFirst().starts(with: ["serve", "nfs"])
            else { return nil }
            return value(of: "--addr", in: process.arguments).flatMap(port(in:))
        })
    }

    /// Mount points of the localhost NFS volumes served from `ports`, read
    /// from `nfsstat -m` (`mount` does not print the port).
    static func mountPoints(servedFrom ports: Set<Int>, nfsstatOutput: String) -> Set<String> {
        var served: Set<String> = []
        var mountPoint: String?
        for line in nfsstatOutput.split(separator: "\n") {
            if !line.hasPrefix(" ") {
                mountPoint = line.range(of: " from localhost:", options: .backwards)
                    .map { String(line[..<$0.lowerBound]) }
            } else if let mountPoint, let parameters = line.range(of: "NFS parameters: ") {
                let options = line[parameters.upperBound...].split(separator: ",")
                if ports.contains(where: { options.contains("port=\($0)") }) {
                    served.insert(mountPoint)
                }
            }
        }
        return served
    }

    private static func value(of flag: String, in arguments: [String]) -> String? {
        if let index = arguments.firstIndex(of: flag) {
            return arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
        }
        return arguments.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }
    }

    private static func port(in address: String) -> Int? {
        address.split(separator: ":").last.flatMap { Int($0) }
    }

    // MARK: Reading the process table

    /// This user's processes whose arguments could be read. Uses sysctl
    /// rather than `ps`, which joins arguments with spaces.
    static func snapshot() -> [RunningProcess] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        let stride = MemoryLayout<kinfo_proc>.stride
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return [] }
        // Room for processes started between the two calls.
        var table = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = table.count * stride
        guard sysctl(&mib, u_int(mib.count), &table, &size, nil, 0) == 0 else { return [] }
        return table.prefix(size / stride).compactMap { entry in
            let pid = entry.kp_proc.p_pid
            guard let arguments = arguments(of: pid) else { return nil }
            return RunningProcess(pid: pid, parentPID: entry.kp_eproc.e_ppid, arguments: arguments)
        }
    }

    private static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var block = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &block, &size, nil, 0) == 0 else { return nil }
        return parseArguments(Array(block.prefix(size)))
    }

    /// Parses a `KERN_PROCARGS2` block: the argument count, the executable's
    /// path, NUL padding, then the NUL-terminated arguments (and after them
    /// the environment, which is not read). Nil when it isn't well formed.
    static func parseArguments(_ block: [UInt8]) -> [String]? {
        let header = MemoryLayout<Int32>.size
        guard block.count > header else { return nil }
        let count = block.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0 else { return nil }
        var rest = block[header...]
        guard let pathEnd = rest.firstIndex(of: 0),
              let start = rest[pathEnd...].firstIndex(where: { $0 != 0 })
        else { return nil }
        rest = rest[start...]
        var arguments: [String] = []
        for _ in 0..<count {
            guard let end = rest.firstIndex(of: 0),
                  let argument = String(bytes: rest[..<end], encoding: .utf8)
            else { return nil }
            arguments.append(argument)
            rest = rest[(end + 1)...]
        }
        return arguments
    }
}
