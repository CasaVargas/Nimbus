import Foundation

/// Keeps what rclone prints (notices, warnings, errors) in a file. It used
/// to go to /dev/null, which hid the one line that explained why Google
/// Drive folders timed out. Capped: when the file passes `limit` the older
/// half is dropped.
final class DaemonLog: @unchecked Sendable {
    static let defaultLimit = 1_000_000

    let url: URL
    private let limit: Int
    private let queue = DispatchQueue(label: "app.casavargas.nimbus.daemon-log")

    init(url: URL, limit: Int = DaemonLog.defaultLimit) {
        self.url = url
        self.limit = limit
    }

    /// `~/Library/Logs/Nimbus/rclone.log`.
    static func standard() -> DaemonLog? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first.map {
            DaemonLog(url: $0.appendingPathComponent("Logs/Nimbus/rclone.log"))
        }
    }

    /// A pipe to give the process as stderr; everything written to it is
    /// appended to the file until the process closes it.
    func makePipe() -> Pipe {
        let pipe = Pipe()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil // end of file: the process exited
                return
            }
            self?.append(data)
        }
        return pipe
    }

    /// Appends synchronously. The pipe's readability handler calls this, so a
    /// process that writes faster than the disk keeps up blocks on its own
    /// stderr instead of piling chunks up in memory. (An async queue here
    /// grew without bound: one rclone listing that failed per object queued
    /// 14 million 16 KB chunks, 230 GB, while each one rewrote the whole file.)
    func append(_ data: Data) {
        queue.sync { write(data) }
    }

    private func write(_ data: Data) {
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            manager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.write(contentsOf: data)
        try? handle.close()
        if Int(size) + data.count > limit { trim() }
    }

    /// Keeps the newer half, starting on a line boundary. Runs only when the
    /// file passes `limit`, not on every append.
    private func trim() {
        guard let contents = try? Data(contentsOf: url) else { return }
        let tail = contents.suffix(limit / 2)
        let start = tail.firstIndex(of: UInt8(ascii: "\n")).map { tail.index(after: $0) } ?? tail.startIndex
        try? Data(tail[start...]).write(to: url, options: .atomic)
    }

    /// Waits for pending writes. For tests.
    func flush() {
        queue.sync {}
    }
}
