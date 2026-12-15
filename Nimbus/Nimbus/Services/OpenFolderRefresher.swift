import FileProvider
import Foundation
import Observation
import os

/// Keeps the folders open in Finder current. A replicated File Provider is
/// never told what Finder shows, so the app asks Finder and has the extension
/// list those folders again (spec 2026-12-14).
@MainActor
@Observable
final class OpenFolderRefresher {
    static let interval: Duration = .seconds(2)
    private static let logger = Logger(subsystem: "app.casavargas.nimbus", category: "open-folders")

    /// macOS hasn't allowed Nimbus to control Finder.
    private(set) var needsPermission = false

    @ObservationIgnored private let isEnabled: @MainActor () -> Bool
    @ObservationIgnored private let isAsleep: @MainActor () -> Bool
    @ObservationIgnored private let openFolders: @Sendable () async throws -> [URL]
    @ObservationIgnored private let resolve: @Sendable (URL) async -> OpenFolder?
    @ObservationIgnored private let refresh: @Sendable (String, [String]) async -> Void
    @ObservationIgnored private let wake: @MainActor () async -> Void
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var schedule = OpenFolderSchedule()
    /// Items of the folders that are open now, so each URL is resolved once.
    @ObservationIgnored private var resolved: [URL: OpenFolder] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    init(isEnabled: @escaping @MainActor () -> Bool,
         isAsleep: @escaping @MainActor () -> Bool,
         openFolders: @escaping @Sendable () async throws -> [URL],
         resolve: @escaping @Sendable (URL) async -> OpenFolder?,
         refresh: @escaping @Sendable (String, [String]) async -> Void,
         wake: @escaping @MainActor () async -> Void,
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.isEnabled = isEnabled
        self.isAsleep = isAsleep
        self.openFolders = openFolders
        self.resolve = resolve
        self.refresh = refresh
        self.wake = wake
        self.now = now
    }

    /// Production wiring: Finder, the File Provider and the working sets.
    static func live(
        isEnabled: @escaping @MainActor () -> Bool,
        isAsleep: @escaping @MainActor () -> Bool,
        wake: @escaping @MainActor () async -> Void
    ) -> OpenFolderRefresher {
        let finder = FinderWindowQuery()
        return OpenFolderRefresher(
            isEnabled: isEnabled,
            isAsleep: isAsleep,
            openFolders: { try await finder.openFolders() },
            resolve: { await Self.folder(at: $0) },
            refresh: { remote, containers in
                OpenFoldersRequest(containers: containers, requestedAt: Date().timeIntervalSince1970)
                    .write(remote: remote)
                await FileProviderBridge.signalWorkingSets(remote: remote, fullScan: false)
            },
            wake: wake
        )
    }

    /// Starts the loop once; later calls are no-ops. It runs while the
    /// setting is off too, and then asks nobody.
    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func tick() async {
        guard isEnabled() else {
            schedule = OpenFolderSchedule()
            resolved = [:]
            needsPermission = false
            return
        }
        let urls: [URL]
        do {
            urls = try await openFolders()
            needsPermission = false
        } catch FinderQueryError.notPermitted {
            if !needsPermission {
                Self.logger.info("macOS doesn't allow Nimbus to control Finder")
            }
            needsPermission = true
            return
        } catch {
            Self.logger.debug("Finder didn't say what's open: \(String(describing: error), privacy: .public)")
            // Finder is busy or gone: ask again on the next tick.
            return
        }
        var open: [URL: OpenFolder] = [:]
        for url in Set(urls) where Self.mayBeNimbus(url) {
            if let known = resolved[url] {
                open[url] = known
            } else if let folder = await resolve(url) {
                open[url] = folder
            }
        }
        resolved = open
        for request in schedule.requests(for: Set(open.values), now: now()) {
            // A window left open must not keep rclone awake.
            if request.isNew {
                await wake()
            } else if isAsleep() {
                continue
            }
            Self.logger.info("refresh \(request.remote, privacy: .public): \(request.containers.count) open folders, new: \(request.isNew)")
            await refresh(request.remote, request.containers)
        }
    }

    /// Finder drives live in CloudStorage.
    private static func mayBeNimbus(_ url: URL) -> Bool {
        url.path.contains("/Library/CloudStorage/")
    }

    /// The Nimbus folder at `url`, or nil for anything else.
    private nonisolated static func folder(at url: URL) async -> OpenFolder? {
        let ids: (NSFileProviderItemIdentifier, NSFileProviderDomainIdentifier)? = await withCheckedContinuation { continuation in
            NSFileProviderManager.getIdentifierForUserVisibleFile(at: url) { item, domain, _ in
                if let item, let domain {
                    continuation.resume(returning: (item, domain))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
        guard let ids,
              let remote = try? await FinderDomains.own().first(where: { $0.identifier == ids.1 })?.remoteName else {
            return nil
        }
        return OpenFolder(remote: remote, container: ids.0.rawValue)
    }
}
