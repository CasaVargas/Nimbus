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

    @Test func externalDomainConnectsOnlyForAKnownRemote() {
        #expect(DomainRemote.shouldConnect(remote: "gdrive", knownRemotes: ["gdrive", "s3"]))
        #expect(!DomainRemote.shouldConnect(remote: "gdrive", knownRemotes: ["s3"]))
        // No published list yet: connect, as the system would.
        #expect(DomainRemote.shouldConnect(remote: "gdrive", knownRemotes: nil))
        #expect(DomainRemote.shouldConnect(remote: "gdrive", knownRemotes: []))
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
        let domain = try ExternalStorage.makeDomain(
            remote: "gdrive", displayName: "Google Drive", defaults: scratchDefaults(drive: "/Volumes/Data"),
            check: { checked = $0; return .eligible }
        )
        #expect(checked?.path == "/Volumes/Data")
        #expect(domain.userInfo?[DomainRemote.userInfoKey] as? String == "gdrive")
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
