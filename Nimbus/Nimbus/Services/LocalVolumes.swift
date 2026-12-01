import Darwin
import Foundation

/// The mounted disks, from the kernel's table. Unlike asking for a volume's
/// resource values it never waits for a network drive that doesn't answer,
/// such as Nimbus's own while rclone is stopped.
enum LocalVolumes {
    /// Where disks that Finder shows are mounted: no network drives, no
    /// system volumes.
    static func paths() -> [String] {
        paths(flagsByPath: mountFlags())
    }

    static func paths(flagsByPath: [String: UInt32]) -> [String] {
        flagsByPath
            .filter { $0.value & UInt32(MNT_LOCAL) != 0 && $0.value & UInt32(MNT_DONTBROWSE) == 0 }
            .keys.sorted()
    }

    private static func mountFlags() -> [String: UInt32] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [:] }
        // Room for one that is mounted in between.
        let blank: Darwin.statfs = .init()
        var table = Array(repeating: blank, count: Int(count) + 8)
        let found = getfsstat(&table, Int32(table.count * MemoryLayout.stride(ofValue: blank)), MNT_NOWAIT)
        guard found > 0 else { return [:] }
        return table.prefix(Int(found)).reduce(into: [:]) { flags, entry in
            let path = withUnsafeBytes(of: entry.f_mntonname) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            flags[path] = entry.f_flags
        }
    }
}
