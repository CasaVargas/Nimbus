import Foundation

/// When the working set re-lists folders, and which ones (#76). Pure: the
/// extension persists a `RemoteChangeCadence.State` per cloud and asks
/// `decide` on every working-set pass. See
/// `docs/superpowers/specs/2026-11-11-faster-remote-changes-design.md`.
enum RemoteChangeCadence {
    /// Every known folder is re-listed at least this often.
    static let fullInterval: TimeInterval = 600
    /// First wait before a hot scan, and the wait after a change.
    static let baseHotInterval: TimeInterval = 30
    /// Longest wait between hot scans that keep finding nothing.
    static let maxHotInterval: TimeInterval = 300
    /// A folder stops being hot this long after its last activity.
    static let hotLifetime: TimeInterval = 30 * 60
    /// Most hot folders scanned per cloud per pass.
    static let maxHotFolders = 50
    /// Most folders whose activity is kept. Only `maxHotFolders` are ever
    /// scanned; the rest is room for folders without a snapshot.
    static let maxActivity = 100
    /// `maxActivity` folders listed inside this window are macOS walking the
    /// cloud, not a person opening folders.
    static let crawlWindow: TimeInterval = 60
    /// An open-folders request older than this is no longer about what's on screen.
    static let openRequestLifetime: TimeInterval = 60

    enum Scope: Equatable, Sendable {
        case full
        case hot([String])
        /// The folders open in Finder, as the app asked at `requestedAt`.
        case open([String], requestedAt: TimeInterval)
        case none
    }

    struct State: Codable, Equatable, Sendable {
        /// Container identifier → last activity (seconds since 1970).
        var activity: [String: TimeInterval] = [:]
        var lastFullScan: TimeInterval?
        /// When that scan began. Nil in state written by older builds.
        var lastFullScanStart: TimeInterval?
        var lastScan: TimeInterval?
        /// `requestedAt` of the last open-folders request that was read.
        var lastOpenScan: TimeInterval?
        var hotInterval: TimeInterval = RemoteChangeCadence.baseHotInterval

        /// Records activity in `container`. Activity after the last scan
        /// resets the wait, so a folder the user is in gets checked soon.
        mutating func touch(_ container: String, at now: Date) {
            let t = now.timeIntervalSince1970
            activity[container] = t
            if let lastScan, t > lastScan { hotInterval = RemoteChangeCadence.baseHotInterval }
        }

        /// Drops activity older than `hotLifetime`, and all but the most
        /// recent `maxActivity` folders. The whole state is written on every
        /// touch, so an uncapped one made a walk over a big cloud write
        /// gigabytes.
        mutating func expire(at now: Date) {
            let cutoff = now.timeIntervalSince1970 - RemoteChangeCadence.hotLifetime
            activity = activity.filter { $0.value >= cutoff }
            guard activity.count > RemoteChangeCadence.maxActivity else { return }
            let kept = activity
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(RemoteChangeCadence.maxActivity)
            activity = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }

        /// Whether so many folders were listed just now that one more says
        /// nothing about what the person is looking at.
        func isBeingCrawled(at now: Date) -> Bool {
            let since = now.timeIntervalSince1970 - RemoteChangeCadence.crawlWindow
            return activity.values.filter { $0 > since }.count >= RemoteChangeCadence.maxActivity
        }

        /// Hot folders, pinned first, then most recent, capped. `isKnown`
        /// keeps only folders with a listing snapshot.
        func hotFolders(at now: Date, pinned: Set<String>, isKnown: (String) -> Bool) -> [String] {
            let cutoff = now.timeIntervalSince1970 - RemoteChangeCadence.hotLifetime
            let recent = activity
                .filter { $0.value >= cutoff && !pinned.contains($0.key) }
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map(\.key)
            var seen = Set<String>()
            return (pinned.sorted() + recent)
                .filter { isKnown($0) && seen.insert($0).inserted }
                .prefix(RemoteChangeCadence.maxHotFolders)
                .map { $0 }
        }

        /// Records a finished scan. Changes reset the wait; a quiet hot
        /// scan doubles it up to `maxHotInterval`. An open-folders scan only
        /// keeps its folders hot.
        mutating func recordScan(_ scope: Scope, foundChanges: Bool, startedAt: Date? = nil, at now: Date) {
            let t = now.timeIntervalSince1970
            switch scope {
            case .none: return
            case .open(let containers, let requestedAt):
                lastOpenScan = requestedAt
                for container in containers { activity[container] = t }
                return
            case .full:
                lastFullScan = t
                lastFullScanStart = startedAt?.timeIntervalSince1970
            case .hot: break
            }
            if foundChanges {
                hotInterval = RemoteChangeCadence.baseHotInterval
            } else if case .hot = scope {
                hotInterval = min(hotInterval * 2, RemoteChangeCadence.maxHotInterval)
            }
            lastScan = t
        }
    }

    /// The scope of this pass. `fullRequestedAt` is the app's last request
    /// (`FullScanRequest`); one made while a full scan ran is still due, since
    /// that scan may have passed the folder already. An unread `openRequest`
    /// comes first: it's what the person is looking at, and the next pass runs
    /// whatever else is due.
    static func decide(
        state: State,
        hotFolders: [String],
        fullRequestedAt: Date?,
        openRequest: OpenFoldersRequest? = nil,
        now: Date
    ) -> Scope {
        let t = now.timeIntervalSince1970
        if let openRequest, !openRequest.containers.isEmpty,
           openRequest.requestedAt > (state.lastOpenScan ?? 0),
           t - openRequest.requestedAt < openRequestLifetime {
            return .open(openRequest.containers, requestedAt: openRequest.requestedAt)
        }
        guard let lastFull = state.lastFullScan else { return .full }
        if t - lastFull >= fullInterval { return .full }
        if let requested = fullRequestedAt?.timeIntervalSince1970,
           requested > (state.lastFullScanStart ?? lastFull) { return .full }
        guard !hotFolders.isEmpty else { return .none }
        let due = (state.lastScan ?? 0) + state.hotInterval
        return t >= due ? .hot(hotFolders) : .none
    }

    /// Folders to treat as pinned-hot for a set of pinned identifiers: each
    /// pinned item (a folder, if it has a snapshot) and its parent.
    static func pinnedContainers(_ pins: Set<String>, rootKey: String) -> Set<String> {
        var result = Set<String>()
        for pin in pins {
            result.insert(pin)
            result.insert(PinPolicy.parentIdentifier(of: pin) ?? rootKey)
        }
        return result
    }
}

/// The app's "re-list everything on the next pass" request, a timestamp
/// file next to the cloud's snapshots. The app writes it before signalling
/// the working set (refresh, ⌘R); the extension compares it with the
/// start of its last full scan.
enum FullScanRequest {
    static func url(remote: String, base: URL? = AppGroup.containerURL) -> URL? {
        base?
            .appendingPathComponent("FileProviderSync", isDirectory: true)
            .appendingPathComponent(remote, isDirectory: true)
            .appendingPathComponent("full-scan-requested", isDirectory: false)
    }

    static func request(remote: String, at now: Date = Date(), base: URL? = AppGroup.containerURL) {
        guard let url = url(remote: remote, base: base) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? String(now.timeIntervalSince1970).write(to: url, atomically: true, encoding: .utf8)
    }

    static func requestedAt(remote: String, base: URL? = AppGroup.containerURL) -> Date? {
        guard let url = url(remote: remote, base: base),
              let text = try? String(contentsOf: url, encoding: .utf8),
              let seconds = TimeInterval(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

/// The folders of one cloud that are open in Finder, written by the app next
/// to the cloud's snapshots before it signals the working set.
struct OpenFoldersRequest: Codable, Equatable, Sendable {
    /// Container identifiers, as the extension's snapshots key them.
    var containers: [String]
    /// Seconds since 1970.
    var requestedAt: TimeInterval

    static func url(remote: String, base: URL? = AppGroup.containerURL) -> URL? {
        base?
            .appendingPathComponent("FileProviderSync", isDirectory: true)
            .appendingPathComponent(remote, isDirectory: true)
            .appendingPathComponent("open-folders", isDirectory: false)
    }

    func write(remote: String, base: URL? = AppGroup.containerURL) {
        guard let url = Self.url(remote: remote, base: base) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func read(remote: String, base: URL? = AppGroup.containerURL) -> OpenFoldersRequest? {
        guard let url = url(remote: remote, base: base), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(OpenFoldersRequest.self, from: data)
    }
}

extension RemoteChangeWalk {
    /// Visits a flat list of folders, at most `width` at a time, in order.
    static func visitAll<Payload: Sendable>(
        _ containers: [String],
        width: Int = 4,
        visit: @escaping @Sendable (String) async -> RemoteChangeVisit<Payload>?
    ) async -> [RemoteChangeVisit<Payload>] {
        let width = max(width, 1)
        var results: [RemoteChangeVisit<Payload>] = []
        for start in stride(from: 0, to: containers.count, by: width) {
            let chunk = Array(containers[start..<min(start + width, containers.count)])
            let visits = await withTaskGroup(of: (Int, RemoteChangeVisit<Payload>?).self) { group in
                for (offset, container) in chunk.enumerated() {
                    group.addTask { (offset, await visit(container)) }
                }
                var collected = [RemoteChangeVisit<Payload>?](repeating: nil, count: chunk.count)
                for await (offset, result) in group { collected[offset] = result }
                return collected
            }
            results.append(contentsOf: visits.compactMap { $0 })
        }
        return results
    }
}
