import Foundation

/// Uploads the File Provider extension is running, per Finder location
/// (#269). Compiled into both the extension, which marks each upload while
/// it runs, and the app, which won't switch Finder modes or hide a cloud's
/// folder while one runs.
///
/// The system has no signal for this that the app can use: its pending set
/// leaves out new files until they're known to the provider, and
/// `waitForChanges(below:)` fails when the app calls it. Removing a domain
/// mid-upload cuts the upload off; `.preserveDirtyUserData` keeps the file,
/// but only in a folder beside the location, not in the cloud.
///
/// One marker file per upload, in the app group container:
/// `UploadsInProgress/<location, percent-encoded>/<UUID>`, holding the
/// item identifier. The extension touches it while the upload runs and
/// removes it when it ends. A marker that wasn't touched for `liveFor`
/// belongs to an extension that was killed mid-upload, and is ignored and
/// removed.
enum UploadsInProgress {
    static let folderName = "UploadsInProgress"
    /// How often a running upload touches its marker.
    static let heartbeat: TimeInterval = 20
    /// A marker untouched for this long is dead.
    static let liveFor: TimeInterval = 90

    static func folder(domain: String, in container: URL) -> URL {
        // Location names can contain characters that aren't safe in a file
        // name; the same encoding as `PinStore`.
        let safe = domain.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? domain
        return container.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(safe, isDirectory: true)
    }

    /// Marks an upload of `identifier` as running. Returns the marker.
    static func begin(identifier: String, domain: String, in container: URL) throws -> URL {
        let folder = folder(domain: domain, in: container)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let marker = folder.appendingPathComponent(UUID().uuidString, isDirectory: false)
        try Data(identifier.utf8).write(to: marker, options: .atomic)
        return marker
    }

    static func touch(_ marker: URL, now: Date = Date()) {
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: marker.path)
    }

    static func end(_ marker: URL) {
        try? FileManager.default.removeItem(at: marker)
    }

    /// Item identifiers of the uploads running in `domain`. Dead markers
    /// are removed on the way.
    static func running(domain: String, in container: URL, now: Date = Date()) -> Set<String> {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let markers = (try? manager.contentsOfDirectory(
            at: folder(domain: domain, in: container), includingPropertiesForKeys: Array(keys))) ?? []
        var identifiers = Set<String>()
        for marker in markers {
            let touched = (try? marker.resourceValues(forKeys: keys))?.contentModificationDate
            guard let touched, now.timeIntervalSince(touched) <= liveFor else {
                try? manager.removeItem(at: marker)
                continue
            }
            if let data = try? Data(contentsOf: marker), !data.isEmpty {
                identifiers.insert(String(decoding: data, as: UTF8.self))
            }
        }
        return identifiers
    }

    /// Runs `upload` with a marker for it, touched every `heartbeat` while
    /// it runs. Without the app group container it just runs `upload`.
    static func marking<T: Sendable>(
        identifier: String, domain: String, in container: URL?,
        _ upload: () async throws -> T
    ) async throws -> T {
        guard let container, let marker = try? begin(identifier: identifier, domain: domain, in: container) else {
            return try await upload()
        }
        let beat = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(heartbeat))
                if Task.isCancelled { break }
                touch(marker)
            }
        }
        defer {
            beat.cancel()
            end(marker)
        }
        return try await upload()
    }
}
