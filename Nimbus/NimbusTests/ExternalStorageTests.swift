import FileProvider
import Foundation
import Testing

@testable import Nimbus

@Suite("ExternalStorage")
struct ExternalStorageTests {
    private func scratchDefaults(drive: String? = nil) -> UserDefaults {
        let defaults = UserDefaults(suiteName: "nimbus-external-storage-tests-\(UUID().uuidString)")!
        if let drive { defaults.set(drive, forKey: ExternalStorage.settingKey) }
        return defaults
    }

    // MARK: Domain and remote

    @Test func domainOnThisMacIsNamedByItsIdentifier() {
        #expect(DomainRemote.name(identifier: "gdrive", userInfo: nil) == "gdrive")
        #expect(DomainRemote.name(identifier: "gdrive", userInfo: ["other": "x"]) == "gdrive")
    }

    @Test func domainOnAnExternalDriveIsNamedByItsUserInfo() {
        #expect(DomainRemote.userInfoKey == "remoteName")
        let info: [AnyHashable: Any] = [DomainRemote.userInfoKey: "gdrive"]
        #expect(DomainRemote.name(identifier: "8F2C-random", userInfo: info) == "gdrive")
    }

    private func external(
        _ remote: String, id: String = "8F2C", owner: String? = "me", disconnected: Bool = false
    ) -> DomainRemote {
        var info: [AnyHashable: Any] = [DomainRemote.userInfoKey: remote]
        if let owner { info[DomainRemote.ownerKey] = owner }
        return DomainRemote(identifier: id, userInfo: info, isDisconnected: disconnected)
    }

    private func onThisMac(_ remote: String) -> DomainRemote {
        DomainRemote(identifier: remote, userInfo: nil)
    }

    @Test func anotherMacsDomainIsNotOurs() {
        #expect(onThisMac("gdrive").isOwn(installID: "me"))
        #expect(onThisMac("gdrive").isOwn(installID: nil))
        #expect(external("gdrive").isOwn(installID: "me"))
        #expect(!external("gdrive", owner: "other").isOwn(installID: "me"))
        #expect(!external("gdrive", owner: nil).isOwn(installID: "me"))
        #expect(!external("gdrive").isOwn(installID: nil))
    }

    @Test func externalDomainConnectsOnlyForThisInstall() {
        func connects(_ domain: DomainRemote, installID: String? = "me",
                      others: [DomainRemote] = []) -> Bool {
            DomainRemote.shouldConnect(domain, installID: installID, others: others)
        }
        let mine = external("gdrive")
        #expect(connects(mine, others: [mine]))
        // An unknown owner means no.
        #expect(!connects(mine, installID: nil))
        // Same remote name, another Mac's account.
        #expect(!connects(external("gdrive", owner: "other")))
        // Already shown by another domain of this install.
        #expect(!connects(mine, others: [onThisMac("gdrive")]))
        #expect(!connects(mine, others: [external("gdrive", id: "B")]))
        #expect(connects(mine, others: [external("gdrive", id: "B", disconnected: true)]))
        #expect(connects(mine, others: [external("gdrive", id: "B", owner: "other")]))
    }

    @Test func aDomainOnThisMacWinsOverOneOnADrive() {
        let local = onThisMac("gdrive")
        let drive = external("gdrive", id: "A")
        #expect(DomainRemote.isPreferred(local, over: drive))
        #expect(!DomainRemote.isPreferred(drive, over: local))
        #expect(DomainRemote.isPreferred(external("gdrive", id: "B"),
                                         over: external("gdrive", id: "A", disconnected: true)))
        #expect(DomainRemote.isPreferred(drive, over: external("gdrive", id: "B")))
    }

    @Test func connectionsFollowThePreferredDomain() {
        // Parked earlier, now the only one.
        var changes = FinderDomains.connectionChanges([external("gdrive", disconnected: true)], shown: ["gdrive"])
        #expect(changes.reconnect == ["8F2C"])
        #expect(changes.disconnect.isEmpty)
        // Hidden or missing remote: left as it is.
        changes = FinderDomains.connectionChanges([external("gdrive", disconnected: true)], shown: [])
        #expect(changes.reconnect.isEmpty)
        // A duplicate on a drive is parked, never reconnected.
        changes = FinderDomains.connectionChanges([external("gdrive"), onThisMac("gdrive")], shown: ["gdrive"])
        #expect(changes.disconnect == ["8F2C"])
        #expect(changes.reconnect.isEmpty)
        changes = FinderDomains.connectionChanges(
            [external("gdrive", disconnected: true), onThisMac("gdrive")], shown: ["gdrive"])
        #expect(changes.disconnect.isEmpty)
        #expect(changes.reconnect.isEmpty)
    }

    @Test func aHiddenCloudsDomainOnAReturningDriveStaysOff() {
        // The drive is back, with the domain connected by the system.
        var changes = FinderDomains.connectionChanges([external("gdrive")], shown: ["box"], hidden: ["gdrive"])
        #expect(changes.hide == ["8F2C"])
        #expect(changes.reconnect.isEmpty && changes.disconnect.isEmpty)
        // Later reconciles leave it off.
        for _ in 0..<2 {
            changes = FinderDomains.connectionChanges(
                [external("gdrive", disconnected: true)], shown: ["box"], hidden: ["gdrive"])
            #expect(changes.hide.isEmpty && changes.reconnect.isEmpty && changes.disconnect.isEmpty)
        }
        // Even if the list still has it as shown.
        changes = FinderDomains.connectionChanges(
            [external("gdrive", disconnected: true)], shown: ["gdrive"], hidden: ["gdrive"])
        #expect(changes.reconnect.isEmpty)
        // Shown again.
        changes = FinderDomains.connectionChanges([external("gdrive", disconnected: true)], shown: ["gdrive"])
        #expect(changes.reconnect == ["8F2C"])
        // Only missing from the list, which may be incomplete: untouched.
        changes = FinderDomains.connectionChanges([external("gdrive")], shown: [])
        #expect(changes.hide.isEmpty && changes.disconnect.isEmpty)
        // Domains on this Mac are never disconnected.
        changes = FinderDomains.connectionChanges([onThisMac("gdrive")], shown: [], hidden: ["gdrive"])
        #expect(changes.hide.isEmpty)
    }

    @Test func anotherInstallsDomainsAreUntouched() {
        let listed = [external("gdrive", id: "A", owner: "other"), external("gdrive", id: "B"),
                      external("box", id: "C", owner: nil), onThisMac("box")]
        let own = FinderDomains.own(listed, installID: "me")
        #expect(own.map(\.identifier) == ["box", "B"])
        let changes = FinderDomains.connectionChanges(own, shown: [], hidden: ["gdrive", "box"])
        #expect(changes.hide == ["B"])
        #expect(changes.reconnect.isEmpty && changes.disconnect.isEmpty)
    }

    @Test func aDisconnectedDomainIsNotActive() {
        #expect(FinderDomains.active([external("gdrive", disconnected: true), onThisMac("box"), external("s3", id: "C")])
            == ["box", "s3"])
        // A parked duplicate doesn't take its cloud out of Finder.
        #expect(FinderDomains.active([onThisMac("gdrive"), external("gdrive", disconnected: true)]) == ["gdrive"])
    }

    @Test func installIDIsMadeOnceAndReachesTheExtension() throws {
        let defaults = scratchDefaults()
        let id = FinderDomains.installID(defaults: defaults)
        #expect(!id.isEmpty)
        #expect(FinderDomains.installID(defaults: defaults) == id)
        let data = try DaemonConnectionState(port: 5572, remotes: ["gdrive"], installID: id).encoded()
        #expect(DaemonConnectionState(data: data)?.installID == id)
    }

    /// macOS refuses domains on other volumes without it.
    @Test func theExtensionAllowsExternalVolumes() throws {
        let url = try #require(Bundle.main.builtInPlugInsURL?.appendingPathComponent("FileProviderExtension.appex"))
        let info = try #require(Bundle(url: url)?.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])
        #expect(info["NSExtensionFileProviderAllowsExternalVolumes"] as? Bool == true)
    }

    // MARK: Setting

    @Test func noDriveChosenMeansThisMac() {
        let defaults = scratchDefaults()
        #expect(ExternalStorage.configuredVolume(defaults: defaults) == nil)
        defaults.set("", forKey: ExternalStorage.settingKey)
        #expect(ExternalStorage.configuredVolume(defaults: defaults) == nil)
        #expect(ExternalStorage.eligibility(of: nil) == .thisMac)
    }

    @Test func settingPersists() {
        let defaults = scratchDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(settings.externalStoragePath.isEmpty)
        settings.externalStoragePath = "/Volumes/Data"
        #expect(AppSettings(defaults: defaults).externalStoragePath == "/Volumes/Data")
        #expect(ExternalStorage.configuredVolume(defaults: defaults)?.path == "/Volumes/Data")
    }

    // MARK: Domain creation

    @Test func withoutADriveTheDomainIsNamedAfterTheRemote() throws {
        let domain = try ExternalStorage.makeDomain(
            remote: "gdrive", displayName: "gdrive", defaults: scratchDefaults(),
            check: { _ in Issue.record("no drive chosen, nothing to check"); return .eligible }
        )
        #expect(domain.identifier.rawValue == "gdrive")
        #expect(domain.remoteName == "gdrive")
    }

    @Test func anEligibleDriveGetsTheDomainWithTheRemoteInUserInfo() throws {
        var checked: URL?
        let defaults = scratchDefaults(drive: "/Volumes/Data")
        let domain = try ExternalStorage.makeDomain(
            remote: "gdrive", displayName: "Google Drive", defaults: defaults,
            check: { checked = $0; return .eligible }
        )
        #expect(checked?.path == "/Volumes/Data")
        #expect(domain.userInfo?[DomainRemote.userInfoKey] as? String == "gdrive")
        #expect(DomainRemote(domain).isOwn(installID: FinderDomains.installID(defaults: defaults)))
        #expect(!DomainRemote(domain).isOwn(installID: "another Mac"))
        #expect(domain.remoteName == "gdrive")
        #expect(domain.identifier.rawValue != "gdrive")
        #expect(domain.displayName == "Google Drive")
    }

    @Test func aDisconnectedDriveRefusesInsteadOfFallingBackToThisMac() {
        let defaults = scratchDefaults(drive: "/Volumes/Data")
        #expect(throws: ExternalStorage.Unavailable.self) {
            try ExternalStorage.makeDomain(remote: "gdrive", displayName: "gdrive", defaults: defaults,
                                           check: { _ in .notConnected })
        }
    }

    @Test func theSystemCheckSeesAMissingDrive() {
        let missing = URL(fileURLWithPath: "/Volumes/nimbus-no-such-drive-\(UUID().uuidString)")
        #expect(ExternalStorage.systemCheck(missing) == .notConnected)
    }

    @Test func anIneligibleDriveRefusesWithItsReasons() throws {
        let defaults = scratchDefaults(drive: "/Volumes/Data")
        do {
            _ = try ExternalStorage.makeDomain(remote: "gdrive", displayName: "gdrive", defaults: defaults,
                                               check: { _ in .unsupported([.notAPFS, .notEncrypted]) })
            Issue.record("expected Unavailable")
        } catch let error as ExternalStorage.Unavailable {
            #expect(error.volumeName == "Data")
            #expect(error.reason.contains(ExternalStorage.Problem.notAPFS.explanation))
            #expect(error.reason.contains(ExternalStorage.Problem.notEncrypted.explanation))
        }
    }

    @Test func everyReasonIsExplained() {
        #expect(ExternalStorage.problems(from: [.nonEncrypted]) == [.notEncrypted])
        #expect(ExternalStorage.problems(from: [.nonAPFS, .readOnly]) == [.notAPFS, .readOnly])
        #expect(ExternalStorage.problems(from: [.network]) == [.network])
        #expect(ExternalStorage.problems(from: [.quarantined]) == [.quarantined])
        #expect(ExternalStorage.problems(from: []) == [.unknown])
        for problem in ExternalStorage.Problem.allCases {
            #expect(!problem.explanation.isEmpty)
        }
    }
}
