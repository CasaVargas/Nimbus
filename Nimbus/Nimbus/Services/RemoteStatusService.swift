import Foundation
import Observation
import RcloneKit

/// Owner of per-remote connectivity / auth state. Runs `operations/about`
/// (or a top-level listing, for services without `about`) probes on RemotesSidebarSection appear and on Reconnect. Probes are fire-once;
/// no timers, no polling. Status is cleared when a remote is deleted.
///
/// Reference: macOS Disk Utility's volume-info refresh-on-appear pattern.
@Observable
@MainActor
final class RemoteStatusService {
    private(set) var statuses: [String: RemoteStatus] = [:]
    /// Capacity per remote, filled from the same `operations/about` call the
    /// probe makes. Absent when the backend reports nothing usable.
    private(set) var quotas: [String: StorageQuota] = [:]

    /// When each remote last answered a probe. Persisted so Home can say
    /// "Last connected Friday" for a NAS that is only reachable at home.
    private(set) var lastConnected: [String: Date]
    @ObservationIgnored private var activeProbes: [String: UUID] = [:]
    /// iCloud has no quota API. Combine roots get quotas from their members.
    private(set) var listProbed: Set<String> = []

    private let client: RemoteProbeClient
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private static let lastConnectedKey = "remoteLastConnected"

    init(client: RemoteProbeClient, defaults: UserDefaults = .standard,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.defaults = defaults
        self.now = now
        let stored = defaults.dictionary(forKey: Self.lastConnectedKey) as? [String: Date] ?? [:]
        lastConnected = stored
    }

    private func recordConnected(_ name: String) {
        lastConnected[name] = now()
        defaults.set(lastConnected, forKey: Self.lastConnectedKey)
    }

    // Finder or the capability lookup may have seen expiry before this
    // monitor did. Keep the sign-in action visible throughout refreshes.
    private func paused(_ name: String) -> Bool {
        guard client.needsSignIn(name) else { return false }
        statuses[name] = .authNeeded
        quotas.removeValue(forKey: name)
        return true
    }

    func markUnknown(_ name: String) {
        guard !name.isEmpty, !paused(name) else { return }
        // A routine refresh shouldn't hide a confirmed connection.
        if listProbed.contains(name), statuses[name] == .connected { return }
        statuses[name] = .unknown
    }

    func updateTopology(remotes: [Remote]) {
        listProbed = Set(remotes.filter {
            $0.type == "iclouddrive" || CloudTopology.isCombineRoot($0, in: remotes)
        }.map(\.name))
    }

    /// A fresh browser response is stronger evidence than an older probe
    /// still waiting on the root. Never infer connectivity from cached rows.
    func listingSucceeded(_ name: String) {
        guard listProbed.contains(name), !paused(name) else { return }
        activeProbes[name] = nil
        quotas[name] = nil
        statuses[name] = .connected
        recordConnected(name)
    }

    func probe(_ name: String) async {
        guard !name.isEmpty, !paused(name) else { return }
        markUnknown(name)
        let id = UUID()
        activeProbes[name] = id
        defer {
            if activeProbes[name] == id { activeProbes[name] = nil }
        }

        if !listProbed.contains(name) {
            do {
                let about = try await client.about(fs: "\(name):")
                guard activeProbes[name] == id, !paused(name) else { return }
                quotas[name] = StorageQuota(about: about)
                statuses[name] = .connected
                recordConnected(name)
                return
            } catch {
                guard activeProbes[name] == id, !paused(name) else { return }
                guard Self.isUnsupportedAbout(error) else {
                    quotas[name] = nil
                    statuses[name] = Self.classify(error)
                    return
                }
            }
        }

        quotas[name] = nil
        do {
            try await client.probeRoot(fs: "\(name):")
            guard activeProbes[name] == id, !paused(name) else { return }
            statuses[name] = .connected
            recordConnected(name)
        } catch {
            guard activeProbes[name] == id, !paused(name) else { return }
            // A slow quota calculation is inconclusive, but a timed-out
            // listing is a failed connectivity check. Let Home offer retry.
            if (error as? URLError)?.code == .timedOut {
                statuses[name] = .unreachable(reason: UserFacingError.text(error))
            } else {
                statuses[name] = Self.classify(error)
            }
        }
    }

    /// rclone answers `operations/about` with a 500 reading
    /// "<fs> doesn't support about" when the service has no such call.
    static func isUnsupportedAbout(_ error: Error) -> Bool {
        guard let rcloneError = error as? RcloneError,
              case .requestFailed(_, let message) = rcloneError else { return false }
        return message.localizedCaseInsensitiveContains("doesn't support about")
    }

    /// Refresh only the capacity numbers, leaving the status dot alone. A
    /// failure here is not a connectivity verdict; it just clears the gauge.
    func refreshQuota(_ name: String) async {
        guard !name.isEmpty, !paused(name), !listProbed.contains(name) else { return }
        do {
            let about = try await client.about(fs: "\(name):")
            quotas[name] = StorageQuota(about: about)
        } catch {
            quotas.removeValue(forKey: name)
            if client.needsSignIn(name) { statuses[name] = .authNeeded }
        }
    }

    /// Update topology from the full remote list, then probe every remote.
    func probeAll(remotes: [Remote]) async {
        updateTopology(remotes: remotes)
        await probeAll(remotes.map(\.name))
    }

    /// Probe many remotes in parallel via a TaskGroup. Each entry is
    /// independently set; a failure on one remote does not abort the others.
    func probeAll(_ names: [String]) async {
        for name in names {
            markUnknown(name)
        }
        await withTaskGroup(of: Void.self) { group in
            for name in names where !name.isEmpty {
                group.addTask {
                    await self.probe(name)
                }
            }
        }
    }

    /// Drop the cached status for `name` (e.g., on remote deletion).
    func clear(_ name: String) {
        activeProbes[name] = nil
        statuses.removeValue(forKey: name)
        quotas.removeValue(forKey: name)
        listProbed.remove(name)
        if lastConnected.removeValue(forKey: name) != nil {
            defaults.set(lastConnected, forKey: Self.lastConnectedKey)
        }
    }

    /// Classifies a probe failure into a RemoteStatus. Pulled out as a
    /// `static` so the tests can exercise the classifier without spinning
    /// up the service.
    static func classify(_ error: Error) -> RemoteStatus {
        if let rcloneError = error as? RcloneError, case .requestFailed(let status, _) = rcloneError {
            if status == 401 || status == 403 {
                return .authNeeded
            }
        }
        let message = ErrorSignals.rcloneText(error)?.lowercased() ?? ""
        let authSignals = ["oauth", "token", "unauthorized", "forbidden", "sign in", "401", "403"]
        if authSignals.contains(where: { message.contains($0) }) {
            return .authNeeded
        }
        // Host-level failures mean "not reachable from here right now" (a
        // NAS off the home network, a server that is down), not a broken
        // configuration. Home words these differently, so split them out.
        if let urlError = error as? URLError,
           [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
            .networkConnectionLost].contains(urlError.code) {
            return .unreachable(reason: UserFacingError.text(error))
        }
        if ErrorSignals.hasPOSIXCode(error, [.ECONNREFUSED, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN]) {
            return .unreachable(reason: UserFacingError.text(error))
        }
        let unreachableSignals = [
            "connection refused", "no route to host", "network is unreachable",
            "no such host", "host is down", "i/o timeout", "connection timed out",
        ]
        if unreachableSignals.contains(where: { message.contains($0) }) {
            return .unreachable(reason: UserFacingError.text(error))
        }
        // A request timeout is NOT a hard failure — `operations/about` can be
        // genuinely slow on large accounts, and the remote is still configured
        // and authenticated. Painting a red error dot here is a false alarm, so
        // fall back to the neutral "unknown" state instead.
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return .unknown
        }
        return .error(reason: UserFacingError.text(error))
    }
}

/// Protocol for the rclone RC methods `RemoteStatusService` needs.
/// Lets tests inject a mock without depending on URLSession.
protocol RemoteProbeClient: Sendable {
    func needsSignIn(_ name: String) -> Bool
    func about(fs: String) async throws -> AboutResponse
    func probeRoot(fs: String) async throws
}

extension RemoteProbeClient {
    func needsSignIn(_ name: String) -> Bool { false }
}

extension RcloneClient: RemoteProbeClient {
    func probeRoot(fs: String) async throws {
        _ = try await listFiles(fs: fs, remote: "", timeout: DomainFS.listTimeout)
    }
}
