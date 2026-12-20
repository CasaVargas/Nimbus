import Testing
import Foundation
@testable import Nimbus
@testable import RcloneKit

@Suite("RemoteStatusService")
@MainActor
struct RemoteStatusServiceTests {
    /// Every service gets throwaway defaults. The test host runs as
    /// app.casavargas.nimbus, so `.standard` here is the real app's settings
    /// file: probes used to leave `remoteLastConnected` entries for test
    /// remotes ("gdrive", "s3") in the user's Nimbus preferences.
    static func isolatedDefaults() -> UserDefaults {
        let defaults = ScratchDefaults.make("RemoteStatus")
        return defaults
    }

    @Test func expiredTrustKeepsSignInVisibleWithoutPolling() async {
        let client = MockRcloneClient()
        client.setExpired(["Apple"])
        client.aboutResults["Apple:"] = .success(MockRcloneClient.emptyAbout())
        client.aboutResults["Other:"] = .success(MockRcloneClient.emptyAbout())
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probeAll(["Apple", "Other"])
        await service.refreshQuota("Apple")
        service.markUnknown("Apple")
        #expect(service.statuses["Apple"] == .authNeeded)
        #expect(client.calls == ["Other:"])
        client.setExpired([])
        await service.probe("Apple")
        #expect(service.statuses["Apple"] == .connected)
    }

    @Test func probeSetsConnectedOnSuccess() async {
        let client = MockRcloneClient()
        client.aboutResults["gdrive:"] = .success(MockRcloneClient.emptyAbout())
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("gdrive")
        #expect(service.statuses["gdrive"] == .connected)
        #expect(client.calls == ["gdrive:"])
    }

    @Test func probeSetsUnknownBeforeCompletion() async {
        let client = MockRcloneClient()
        client.aboutResults["slow:"] = .success(MockRcloneClient.emptyAbout())
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        service.markUnknown("slow")  // simulates the initial set before probeAll launches
        #expect(service.statuses["slow"] == .unknown)
    }

    @Test func probeSetsAuthNeededOn401() async {
        let client = MockRcloneClient()
        client.aboutResults["s3:"] = .failure(
            RcloneError.requestFailed(status: 401, message: "Unauthorized")
        )
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("s3")
        #expect(service.statuses["s3"] == .authNeeded)
    }

    @Test func probeSetsAuthNeededOn403() async {
        let client = MockRcloneClient()
        client.aboutResults["s3:"] = .failure(
            RcloneError.requestFailed(status: 403, message: "Forbidden")
        )
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("s3")
        #expect(service.statuses["s3"] == .authNeeded)
    }

    @Test func probeSetsAuthNeededOnTokenMessage() async {
        let client = MockRcloneClient()
        client.aboutResults["gdrive:"] = .failure(
            RcloneError.requestFailed(status: 500, message: "couldn't fetch info: oauth token expired")
        )
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("gdrive")
        #expect(service.statuses["gdrive"] == .authNeeded)
    }

    @Test func probeSetsUnreachableOnConnectionRefused() async {
        let client = MockRcloneClient()
        client.aboutResults["s3:"] = .failure(
            RcloneError.requestFailed(status: 500, message: "couldn't fetch info: connection refused")
        )
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("s3")
        if case .unreachable(let reason) = service.statuses["s3"] {
            #expect(reason.contains("connection refused"))
        } else {
            Issue.record("Expected .unreachable, got \(String(describing: service.statuses["s3"]))")
        }
    }

    @Test func probeAllRunsInParallel() async {
        let client = MockRcloneClient()
        client.aboutResults["gdrive:"] = .success(MockRcloneClient.emptyAbout())
        client.aboutResults["s3:"] = .success(MockRcloneClient.emptyAbout())
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probeAll(["gdrive", "s3"])
        #expect(service.statuses["gdrive"] == .connected)
        #expect(service.statuses["s3"] == .connected)
        #expect(Set(client.calls) == ["gdrive:", "s3:"])
    }

    @Test func clearRemovesStatus() async {
        let client = MockRcloneClient()
        client.aboutResults["gdrive:"] = .success(MockRcloneClient.emptyAbout())
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("gdrive")
        #expect(service.statuses["gdrive"] == .connected)
        service.clear("gdrive")
        #expect(service.statuses["gdrive"] == nil)
    }

    @Test func probeIgnoresEmptyName() async {
        let client = MockRcloneClient()
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("")
        #expect(client.calls.isEmpty)
        #expect(service.statuses[""] == nil)
    }

    @Test func classifyDetectsAuthOnUnauthorizedSubstring() {
        let err = RcloneError.requestFailed(status: 500, message: "request: unauthorized client")
        #expect(RemoteStatusService.classify(err) == .authNeeded)
    }

    @Test func classifyDetectsAuthOnForbiddenSubstring() {
        let err = RcloneError.requestFailed(status: 500, message: "got 'forbidden' from backend")
        #expect(RemoteStatusService.classify(err) == .authNeeded)
    }
    @Test func classifyKeepsConfigFailuresAsError() {
        let err = RcloneError.requestFailed(status: 500, message: "didn't find section in config file")
        if case .error = RemoteStatusService.classify(err) {} else {
            Issue.record("expected .error, got \(RemoteStatusService.classify(err))")
        }
    }

    @Test func classifyMapsCannotConnectToUnreachable() {
        let err = URLError(.cannotConnectToHost)
        if case .unreachable = RemoteStatusService.classify(err) {} else {
            Issue.record("expected .unreachable, got \(RemoteStatusService.classify(err))")
        }
    }

    @Test(arguments: [POSIXErrorCode.ECONNREFUSED, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN])
    func classifyMapsHostLevelPOSIXToUnreachable(code: POSIXErrorCode) {
        for err in [POSIXError(code) as Error, NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue))] {
            if case .unreachable = RemoteStatusService.classify(err) {} else {
                Issue.record("expected .unreachable for \(code), got \(RemoteStatusService.classify(err))")
            }
        }
    }

    /// Old behavior, from the English text of every code: only these four POSIX
    /// codes and the five URL codes below were unreachable; timedOut was unknown.
    @Test func everyPOSIXAndURLCodeKeepsItsStatus() {
        for raw in Int32(1) ... 106 {
            guard let code = POSIXErrorCode(rawValue: raw) else { continue }
            let status = RemoteStatusService.classify(POSIXError(code))
            let unreachable = [61, 64, 65, 51].contains(raw)
            if case .unreachable = status { #expect(unreachable, "POSIX \(raw)") }
            else if case .error = status { #expect(!unreachable, "POSIX \(raw)") }
            else { Issue.record("POSIX \(raw): \(status)") }
        }
        for raw in -3010 ... -990 {
            let status = RemoteStatusService.classify(URLError(URLError.Code(rawValue: raw)))
            if [-1004, -1003, -1006, -1009, -1005].contains(raw) {
                if case .unreachable = status {} else { Issue.record("URL \(raw): \(status)") }
            } else if raw == -1001 {
                #expect(status == .unknown)
            } else if case .error = status {} else { Issue.record("URL \(raw): \(status)") }
        }
    }

    /// Codes decide, whatever language the description is in.
    @Test(arguments: [URLError.Code.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                      .notConnectedToInternet, .networkConnectionLost])
    func spanishURLErrorStaysUnreachable(code: URLError.Code) {
        let err = URLError(code, userInfo: [NSLocalizedDescriptionKey: "No se pudo conectar con el servidor."])
        if case .unreachable = RemoteStatusService.classify(err) {} else {
            Issue.record("expected .unreachable, got \(RemoteStatusService.classify(err))")
        }
    }

    @Test func spanishTimeoutStaysUnknown() {
        let err = URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "Se agotó el tiempo de espera."])
        #expect(RemoteStatusService.classify(err) == .unknown)
    }

    @Test(arguments: [POSIXErrorCode.ECONNREFUSED, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN])
    func spanishPOSIXErrorStaysUnreachable(code: POSIXErrorCode) {
        let err = NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue),
                          userInfo: [NSLocalizedDescriptionKey: "Conexión rechazada."])
        if case .unreachable = RemoteStatusService.classify(err) {} else {
            Issue.record("expected .unreachable, got \(RemoteStatusService.classify(err))")
        }
    }

    @Test(arguments: [401, 403])
    func spanishRcloneStatusStaysAuthNeeded(status: Int) {
        let err = RcloneError.requestFailed(status: status, message: "Falta la autorización.")
        #expect(RemoteStatusService.classify(err) == .authNeeded)
    }

    @Test func classifyKeepsOtherPOSIXAsError() {
        if case .error = RemoteStatusService.classify(POSIXError(.EACCES)) {} else {
            Issue.record("expected .error")
        }
    }

    @Test func classifyReadsRcloneTextNotDisplayText() {
        struct Localized: LocalizedError { var errorDescription: String? { "connection refused, token, 401" } }
        if case .error = RemoteStatusService.classify(Localized()) {} else {
            Issue.record("display text decided")
        }
        let mount = MountError.mountFailed("Network is unreachable")
        if case .unreachable = RemoteStatusService.classify(mount) {} else {
            Issue.record("expected .unreachable for mount text")
        }
    }

    @Test func successfulProbeRecordsAndPersistsLastConnected() async throws {
        let defaults = ScratchDefaults.make("RemoteStatus")
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let client = MockRcloneClient()
        client.aboutResults["nas:"] = .success(MockRcloneClient.emptyAbout())
        let service = RemoteStatusService(client: client, defaults: defaults, now: { stamp })
        await service.probe("nas")
        #expect(service.lastConnected["nas"] == stamp)
        let reloaded = RemoteStatusService(client: client, defaults: defaults)
        #expect(reloaded.lastConnected["nas"] == stamp)
        reloaded.clear("nas")
        #expect(RemoteStatusService(client: client, defaults: defaults).lastConnected["nas"] == nil)
    }

    @Test func failedProbeKeepsPreviousLastConnected() async throws {
        let defaults = ScratchDefaults.make("RemoteStatus")
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let client = MockRcloneClient()
        client.aboutResults["nas:"] = .success(MockRcloneClient.emptyAbout())
        let service = RemoteStatusService(client: client, defaults: defaults, now: { stamp })
        await service.probe("nas")
        client.aboutResults["nas:"] = .failure(RcloneError.requestFailed(status: 500, message: "dial tcp: no route to host"))
        await service.probe("nas")
        #expect(service.lastConnected["nas"] == stamp)
    }

    // MARK: - Services without `about` (issue #139: Backblaze B2)

    static let unsupportedAbout = RcloneError.requestFailed(
        status: 500, message: "B2 root doesn't support about")

    @Test func probeFallsBackToListingWhenAboutIsUnsupported() async {
        let defaults = Self.isolatedDefaults()
        let client = MockRcloneClient()
        client.aboutResults["b2:"] = .failure(Self.unsupportedAbout)
        let service = RemoteStatusService(client: client, defaults: defaults)
        await service.probe("b2")
        #expect(service.statuses["b2"] == .connected)
        #expect(service.quotas["b2"] == nil)
        #expect(service.lastConnected["b2"] != nil)
        #expect(client.listCalls == ["b2:"])
    }

    @Test func unsupportedAboutStillReportsBadCredentials() async {
        let client = MockRcloneClient()
        client.aboutResults["b2:"] = .failure(Self.unsupportedAbout)
        client.listResults["b2:"] = .failure(
            RcloneError.requestFailed(status: 500, message: "failed to authorize account: 401 unauthorized"))
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("b2")
        #expect(service.statuses["b2"] == .authNeeded)
    }

    @Test func otherAboutFailuresDoNotFallBackToListing() async {
        let client = MockRcloneClient()
        client.aboutResults["s3:"] = .failure(
            RcloneError.requestFailed(status: 500, message: "didn't find section in config file"))
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        await service.probe("s3")
        if case .error = service.statuses["s3"] {} else {
            Issue.record("expected .error, got \(String(describing: service.statuses["s3"]))")
        }
        #expect(client.listCalls.isEmpty)
    }

    @Test func iCloudChecksAnEmptyRootWithoutQuotaAndStaysReadyDuringRefresh() async {
        let client = MockRcloneClient()
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        let apple = Remote(name: "Personal", type: "iclouddrive", config: [:])
        await service.probeAll(remotes: [apple])
        await service.refreshQuota(apple.name)
        service.markUnknown(apple.name)
        #expect(service.statuses[apple.name] == .connected)
        #expect(service.lastConnected[apple.name] != nil)
        #expect(service.quotas[apple.name] == nil)
        #expect(client.calls.isEmpty)
        #expect(client.listCalls == ["Personal:"])
    }

    @Test func iCloudTimeoutAllowsRetryAndExpiredTrustStillBlocksBrowsing() async {
        let client = MockRcloneClient()
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        client.listResults["Personal:"] = .failure(URLError(.timedOut))
        await service.probeAll(remotes: [Remote(name: "Personal", type: "iclouddrive", config: [:])])
        guard case .unreachable = service.statuses["Personal"] else {
            Issue.record("A timed-out root listing must leave Checking")
            return
        }
        #expect(service.lastConnected["Personal"] == nil)
        client.listResults["Personal:"] = .failure(
            RcloneError.requestFailed(status: 500, message: "trust token expired, please reauth"))
        await service.probe("Personal")
        #expect(service.statuses["Personal"] == .authNeeded)
        client.setExpired(["Personal"])
        service.listingSucceeded("Personal")
        #expect(service.statuses["Personal"] == .authNeeded)
        #expect(service.lastConnected["Personal"] == nil)
    }

    // MARK: - Combine root probing

    @Test func probeAllRemotesListsCombineAndCombineRootAliasInsteadOfAbout() async {
        let client = MockRcloneClient()
        client.aboutResults["gdrive:"] = .success(AboutResponse(total: 1_000, used: 400, trashed: nil, free: 600))
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        let remotes = [
            Remote(name: "gdrive", type: "drive", config: [:]),
            Remote(name: "clouds", type: "combine", config: ["upstreams": "g=gdrive:"]),
            Remote(name: "all", type: "alias", config: ["remote": "clouds:"]),
        ]
        await service.probeAll(remotes: remotes)

        #expect(service.statuses["gdrive"] == .connected)
        #expect(service.quotas["gdrive"] == StorageQuota(used: 400, total: 1_000))
        #expect(service.statuses["clouds"] == .connected)
        #expect(service.quotas["clouds"] == nil)
        #expect(service.statuses["all"] == .connected)
        #expect(service.quotas["all"] == nil)
        #expect(client.calls == ["gdrive:"])
        #expect(Set(client.listCalls) == ["clouds:", "all:"])

        // refreshQuota on list-probed remotes makes no call.
        await service.refreshQuota("clouds")
        await service.refreshQuota("all")
        #expect(client.calls == ["gdrive:"])

        // clear forgets listProbed too.
        service.clear("clouds")
        #expect(!service.listProbed.contains("clouds"))
    }

    @Test func failingCombineListingClassifiesNormally() async {
        let client = MockRcloneClient()
        client.listResults["clouds:"] = .failure(
            RcloneError.requestFailed(status: 500, message: "didn't find section in config file")
        )
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())
        let remotes = [
            Remote(name: "clouds", type: "combine", config: ["upstreams": "g=missing:"]),
        ]
        await service.probeAll(remotes: remotes)

        if case .error = service.statuses["clouds"] {} else {
            Issue.record("expected .error, got \(String(describing: service.statuses["clouds"]))")
        }
        #expect(service.quotas["clouds"] == nil)
        #expect(client.calls.isEmpty)
        #expect(client.listCalls == ["clouds:"])
    }

    @Test func updateTopologyRoutesProbeAndRefreshQuotaAndHandlesTypeChanges() async {
        let client = MockRcloneClient()
        client.aboutResults["clouds:"] = .success(AboutResponse(total: 1_000, used: 400, trashed: nil, free: 600))
        let service = RemoteStatusService(client: client, defaults: Self.isolatedDefaults())

        // updateTopology before any probeAll routes probe to listing and skips refreshQuota.
        service.updateTopology(remotes: [
            Remote(name: "clouds", type: "combine", config: ["upstreams": "g=gdrive:"]),
            Remote(name: "other", type: "combine", config: ["upstreams": "g=gdrive:"]),
        ])
        await service.probe("clouds")
        await service.refreshQuota("clouds")
        #expect(service.statuses["clouds"] == .connected)
        #expect(service.quotas["clouds"] == nil)
        #expect(client.calls.isEmpty)
        #expect(client.listCalls == ["clouds:"])

        // Type change combine -> drive, and updateTopology replaces (not appends to) listProbed.
        service.updateTopology(remotes: [
            Remote(name: "clouds", type: "drive", config: [:]),
        ])
        #expect(service.listProbed.isEmpty)
        await service.probe("clouds")
        #expect(service.statuses["clouds"] == .connected)
        #expect(service.quotas["clouds"] == StorageQuota(used: 400, total: 1_000))
        #expect(client.calls == ["clouds:"])

        // Type change drive -> combine clears the previously stored quota on the next probe.
        service.updateTopology(remotes: [
            Remote(name: "clouds", type: "combine", config: ["upstreams": "g=gdrive:"]),
        ])
        #expect(service.listProbed == ["clouds"])
        await service.probe("clouds")
        #expect(service.statuses["clouds"] == .connected)
        #expect(service.quotas["clouds"] == nil)
        #expect(client.calls == ["clouds:"])
        #expect(client.listCalls == ["clouds:", "clouds:"])
    }
}

/// The words a cloud's status is shown in, on screen and to VoiceOver.
@Suite("RemoteStatus text")
struct RemoteStatusTextTests {
    @Test func shortTextReadsAsBefore() {
        #expect(RemoteStatus.unknown.shortText == "Checking…")
        #expect(RemoteStatus.connected.shortText == "Ready")
        #expect(RemoteStatus.authNeeded.shortText == "Needs sign-in")
        #expect(RemoteStatus.unreachable(reason: "refused").shortText == "Can't reach this server right now")
        #expect(RemoteStatus.error(reason: "boom").shortText == "Can't connect")
    }

    @Test func accessibilityLabelReadsAsBefore() {
        #expect(RemoteStatus.unknown.accessibilityLabel == "Status checking")
        #expect(RemoteStatus.connected.accessibilityLabel == "Ready")
        #expect(RemoteStatus.authNeeded.accessibilityLabel == "Sign in required")
        #expect(RemoteStatus.unreachable(reason: "refused").accessibilityLabel == "Can't reach this server right now")
        #expect(RemoteStatus.error(reason: "boom").accessibilityLabel == "Can't connect: boom")
    }
}
