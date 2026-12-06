import CryptoKit
import Foundation

/// Downloaded byte counts and SHA-256 digests for files whose listed size
/// rclone doesn't know, keyed per domain by item identifier and paired with
/// the item's content version. Compiled into both the app and the File
/// Provider extension, which share the directory through the app-group
/// container: the extension records entries when handing over or keeping local
/// contents, reads sizes when building items, and checks digests in
/// `modifyItem` to catch echoed downloads; the app drops a cloud's file or
/// folder entries on removal or rename.
///
/// `fileproviderd` compares an item's reported `documentSize` with the file
/// on disk and treats a mismatch as a local edit to upload. For files whose
/// listing can't supply a byte count, remembering the downloaded size lets
/// later listings agree with disk until a remote edit advances the content
/// version. During an in-place content update, `fileproviderd` can still
/// compare disk against the listing's 1-byte placeholder and echo our own
/// freshly downloaded bytes back to `modifyItem`; remembering the SHA-256 lets
/// `matches(_:contentVersion:contentsAt:domain:)` recognize that echo so
/// `modifyItem` doesn't upload unchanged bytes back over the cloud file.
///
/// Keys are File Provider item identifiers' raw values (`"<remote>:<path>"`).
/// One JSON file per domain; writes are coordinated and atomic, and reads are
/// cached against a `stat(2)` file stamp (device, inode, nanosecond mtime,
/// size) so an atomic replace never serves a stale entry even within a single
/// clock tick.
final class DownloadedSizeStore: @unchecked Sendable {
    private struct Entry: Codable, Equatable, Sendable {
        let contentVersion: Data
        let size: Int64
        let sha256: Data
    }

    private struct FileStamp: Equatable, Sendable {
        let dev: dev_t
        let ino: ino_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: off_t
    }

    private static let hashChunkSize = 1024 * 1024

    private let directory: URL
    private let lock = NSLock()
    private var cache: [String: (stamp: FileStamp, entries: [String: Entry])] = [:]

    init(directory: URL) {
        self.directory = directory
    }

    /// The store in the shared app-group container, or nil when the group
    /// container isn't available (unsigned test builds).
    static let shared: DownloadedSizeStore? = AppGroup.containerURL
        .map { DownloadedSizeStore(directory: $0.appendingPathComponent("DownloadedSizes", isDirectory: true)) }

    // MARK: - Reading

    /// Returns the recorded byte count for `identifier` if its stored content
    /// version matches `contentVersion`, or `nil` otherwise.
    func size(of identifier: String, contentVersion: Data, domain: String) -> Int64? {
        guard let entry = entries(domain: domain)[identifier],
              entry.contentVersion == contentVersion else { return nil }
        return entry.size
    }

    /// Returns true when `identifier` is recorded at `contentVersion` in
    /// `domain` and the file at `url` has the exact recorded byte count and
    /// SHA-256 digest. Checks the identifier, content version, and on-disk
    /// size before reading or hashing `url`.
    func matches(_ identifier: String, contentVersion: Data, contentsAt url: URL, domain: String) throws -> Bool {
        guard let entry = entries(domain: domain)[identifier],
              entry.contentVersion == contentVersion else {
            return false
        }
        guard try ItemSize.onDisk(url) == entry.size else {
            return false
        }
        let (size, sha256) = try Self.measure(contentsAt: url)
        return size == entry.size && sha256 == entry.sha256
    }

    private func entries(domain: String) -> [String: Entry] {
        let url = fileURL(domain: domain)
        guard let stamp = Self.fileStamp(at: url) else {
            lock.lock()
            cache[domain] = nil
            lock.unlock()
            return [:]
        }
        lock.lock()
        if let cached = cache[domain], cached.stamp == stamp {
            lock.unlock()
            return cached.entries
        }
        lock.unlock()
        guard let data = try? Data(contentsOf: url) else {
            return [:]
        }
        let decoded = Self.decode(data) ?? [:]
        lock.lock()
        cache[domain] = (stamp, decoded)
        lock.unlock()
        return decoded
    }

    // MARK: - Writing

    /// Computes the byte count and SHA-256 digest of the file at `url` in one
    /// streaming pass and records them for `identifier` at `contentVersion`,
    /// replacing any earlier entry for that identifier.
    func record(_ identifier: String, contentVersion: Data, contentsAt url: URL, domain: String) throws {
        let (size, sha256) = try Self.measure(contentsAt: url)
        try update(domain: domain) { entries in
            entries[identifier] = Entry(contentVersion: contentVersion, size: size, sha256: sha256)
        }
    }

    /// A rename or move: the item and everything under it keep their recorded
    /// sizes and digests at the new path, replacing whatever was recorded at or
    /// under it. Nothing recorded at the old path changes nothing: a retried
    /// move whose first attempt already carried the entries must keep them.
    func moved(from old: String, to new: String, domain: String) throws {
        guard old != new else { return }
        try update(domain: domain) { entries in
            let oldPrefix = old + "/"
            let newPrefix = new + "/"
            let affected = entries.filter { $0.key == old || $0.key.hasPrefix(oldPrefix) }
            guard !affected.isEmpty else { return }
            entries = entries.filter {
                $0.key != old && !$0.key.hasPrefix(oldPrefix)
                && $0.key != new && !$0.key.hasPrefix(newPrefix)
            }
            for (key, entry) in affected {
                entries[new + String(key.dropFirst(old.count))] = entry
            }
        }
    }

    /// A delete: the item and everything under it no longer have recorded
    /// entries.
    func removed(_ identifier: String, domain: String) throws {
        try removed([identifier], domain: domain)
    }

    /// Batch delete: each identifier and everything under it no longer have
    /// recorded entries, applied in one coordinated update.
    func removed(_ identifiers: [String], domain: String) throws {
        guard !identifiers.isEmpty else { return }
        let exact = Set(identifiers)
        let prefixes = exact.map { $0 + "/" }
        try update(domain: domain) { entries in
            entries = entries.filter { key, _ in
                !exact.contains(key) && !prefixes.contains(where: { key.hasPrefix($0) })
            }
        }
    }

    /// The cloud or domain itself was removed from Nimbus.
    func removeAll(domain: String) {
        let url = fileURL(domain: domain)
        let clear: (URL) -> Void = { url in
            try? FileManager.default.removeItem(at: url)
            self.lock.lock()
            self.cache[domain] = nil
            self.lock.unlock()
        }
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError, byAccessor: clear)
        if coordinationError != nil {
            clear(url)
        }
    }

    // MARK: - Storage

    /// Applies `change` under file coordination; writes nothing when the map
    /// didn't change, and refreshes the cache inside the coordinated block so
    /// concurrent writers update it in write order.
    private func update(domain: String, _ change: (inout [String: Entry]) -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = fileURL(domain: domain)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { url in
            var entries = (try? Data(contentsOf: url)).flatMap(Self.decode) ?? [:]
            let before = entries
            change(&entries)
            guard entries != before else { return }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                try encoder.encode(entries).write(to: url, options: .atomic)
                let stamp = Self.fileStamp(at: url)
                lock.lock()
                cache[domain] = stamp.map { ($0, entries) }
                lock.unlock()
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    private func fileURL(domain: String) -> URL {
        // Cloud names can contain characters that aren't safe in a file name.
        let safe = domain.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? domain
        return directory.appendingPathComponent("\(safe).json")
    }

    /// Streams the file at `url` in chunks, returning its exact byte count and
    /// SHA-256 digest from one read pass. Checks task cancellation between chunks.
    private static func measure(contentsAt url: URL) throws -> (size: Int64, sha256: Data) {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while true {
            try Task.checkCancellation()
            let finished: Bool = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: hashChunkSize), !chunk.isEmpty else {
                    return true
                }
                size += Int64(chunk.count)
                hasher.update(data: chunk)
                return false
            }
            if finished { break }
        }
        return (size, Data(hasher.finalize()))
    }

    private static func fileStamp(at url: URL) -> FileStamp? {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return nil }
            var st = stat()
            guard stat(path, &st) == 0 else { return nil }
            return FileStamp(
                dev: st.st_dev,
                ino: st.st_ino,
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec,
                size: st.st_size
            )
        }
    }

    private static func decode(_ data: Data) -> [String: Entry]? {
        try? JSONDecoder().decode([String: Entry].self, from: data)
    }
}
