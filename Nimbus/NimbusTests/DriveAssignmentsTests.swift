import FileProvider
import Foundation
import RcloneKit
import SwiftUI
import Testing

@testable import Nimbus

/// #206 part 2: which drive a cloud lives on, the Location section's
/// sentences, and where an add that failed is shown.
@Suite("Drive assignments")
@MainActor
struct DriveAssignmentsTests {
    private func scratchDefaults() -> UserDefaults {
        ScratchDefaults.make("DriveAssignments")
    }

    private let drive = DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "E9A0-C4")

    @Test func assignmentsRoundTripAndForget() {
        let defaults = scratchDefaults()
        #expect(DriveAssignments.all(defaults: defaults).isEmpty)
        DriveAssignments.assign("gdrive", to: drive, defaults: defaults)
        #expect(DriveAssignments.drive(for: "gdrive", defaults: defaults) == drive)
        #expect(drive.name == "Photos SSD")
        DriveAssignments.forget("gdrive", defaults: defaults)
        #expect(DriveAssignments.drive(for: "gdrive", defaults: defaults) == nil)
        #expect(defaults.object(forKey: DriveAssignments.settingKey) == nil)
    }

    @Test func aCloudOnAMissingDriveWaitsForItEvenWithThisMacChosen() {
        let defaults = scratchDefaults()
        // This Mac is chosen: no `ExternalStorage.settingKey`.
        DriveAssignments.assign("gdrive", to: drive, defaults: defaults)
        let blocked = DriveAssignments.blockingReason(for: "gdrive", listed: false, defaults: defaults,
                                                      mounted: { _ in nil })
        #expect(blocked?.volumeName == "Photos SSD")
        #expect(blocked?.cause == .waitingForDrive)
        #expect(blocked?.errorDescription
            == "Can't put this cloud on Photos SSD: the drive isn't connected. Connect it to use this cloud. If you erased it or no longer have it, turn the cloud off in Finder and on again. Changes on it that weren't uploaded are lost then.")
    }

    @Test func aCloudWhoseDriveIsBackButNotYetListedStillWaits() {
        let defaults = scratchDefaults()
        DriveAssignments.assign("gdrive", to: drive, defaults: defaults)
        let blocked = DriveAssignments.blockingReason(for: "gdrive", listed: false, defaults: defaults,
                                                      mounted: { $0 })
        #expect(blocked?.cause == .notFoundOnDrive)
        #expect(blocked?.errorDescription
            == "Can't put this cloud on Photos SSD: macOS hasn't found this cloud on the drive yet. Wait a moment, or disconnect the drive and connect it again.")
        #expect(blocked?.errorDescription?.contains("turn the cloud off") == false)
    }

    @Test func listedOrUnassignedCloudsAreNotBlocked() {
        let defaults = scratchDefaults()
        DriveAssignments.assign("gdrive", to: drive, defaults: defaults)
        #expect(DriveAssignments.blockingReason(for: "gdrive", listed: true, defaults: defaults,
                                                mounted: { _ in nil }) == nil)
        #expect(DriveAssignments.blockingReason(for: "dropbox", listed: false, defaults: defaults,
                                                mounted: { _ in nil }) == nil)
    }

    @Test func aMountedDriveMustMatchItsUUID() {
        // The startup disk is mounted at "/", under some UUID other than this one.
        let other = DriveAssignments.Drive(path: "/", volumeUUID: "not-this-volume")
        #expect(DriveAssignments.systemMounted(other) == nil)
        #expect(DriveAssignments.systemMounted(DriveAssignments.Drive(path: "/", volumeUUID: nil)) != nil)
        // A folder is not a mount point.
        #expect(DriveAssignments.systemMounted(DriveAssignments.Drive(path: NSTemporaryDirectory(), volumeUUID: nil)) == nil)
    }

    @Test func aRenamedDriveIsFoundByItsUUID() throws {
        let startup = DriveAssignments.drive(at: URL(fileURLWithPath: "/", isDirectory: true))
        let uuid = try #require(startup.volumeUUID)
        let recorded = DriveAssignments.Drive(path: "/Volumes/nimbus-old-name", volumeUUID: uuid.lowercased())
        #expect(DriveAssignments.systemMounted(recorded)?.path == "/")
        // Rows and messages say its name now.
        let renamed = DriveAssignments.Drive(path: "/Volumes/New name", volumeUUID: drive.volumeUUID)
        #expect(DriveAssignments.location(domain: nil, drive: drive, mounted: { _ in renamed }) == .onDrive("New name"))
        #expect(DriveAssignments.location(domain: (true, false), drive: drive, mounted: { _ in renamed }) == .turnedOff("New name"))
        let defaults = scratchDefaults()
        DriveAssignments.assign("gdrive", to: drive, defaults: defaults)
        #expect(DriveAssignments.blockingReason(for: "gdrive", listed: false, defaults: defaults,
                                                mounted: { _ in renamed })?.volumeName == "New name")
    }

    private struct Refused: Error {}

    @Test func theDriveIsOnRecordBeforeMacOSAddsTheDomain() async throws {
        let defaults = scratchDefaults()
        var during: DriveAssignments.Drive?
        try await DriveAssignments.recording("gdrive", on: drive, defaults: defaults) {
            during = DriveAssignments.drive(for: "gdrive", defaults: defaults)
        }
        #expect(during == drive)
        #expect(DriveAssignments.drive(for: "gdrive", defaults: defaults) == drive)
        try await DriveAssignments.recording("box", on: nil, defaults: defaults) {}
        #expect(DriveAssignments.drive(for: "box", defaults: defaults) == nil)
    }

    @Test func aFailedAddTakesBackOnlyItsOwnRecord() async {
        let defaults = scratchDefaults()
        await #expect(throws: Refused.self) {
            try await DriveAssignments.recording("gdrive", on: drive, defaults: defaults) { throw Refused() }
        }
        #expect(DriveAssignments.drive(for: "gdrive", defaults: defaults) == nil)
        // On record already.
        DriveAssignments.assign("gdrive", to: drive, defaults: defaults)
        await #expect(throws: Refused.self) {
            try await DriveAssignments.recording("gdrive", on: drive, defaults: defaults) { throw Refused() }
        }
        #expect(DriveAssignments.drive(for: "gdrive", defaults: defaults) == drive)
        // Recorded anew, elsewhere, meanwhile.
        let other = DriveAssignments.Drive(path: "/Volumes/Archive", volumeUUID: "77B1-02")
        await #expect(throws: Refused.self) {
            try await DriveAssignments.recording("box", on: drive, defaults: defaults) {
                await DriveAssignments.assign("box", to: other, defaults: defaults)
                throw Refused()
            }
        }
        #expect(DriveAssignments.drive(for: "box", defaults: defaults) == other)
    }

    @Test(arguments: [Data("garbage".utf8), Data()])
    func unreadableRecordsBlockInsteadOfReadingAsNone(raw: Data) {
        let defaults = scratchDefaults()
        defaults.set(raw, forKey: DriveAssignments.settingKey)
        func blocked(_ name: String) -> ExternalStorage.Unavailable? {
            DriveAssignments.blockingReason(for: name, listed: false, defaults: defaults, mounted: { _ in nil })
        }
        #expect(blocked("gdrive")?.cause == .unreadableRecords)
        #expect(blocked("gdrive")?.errorDescription
            == "Nimbus can't read which clouds are kept on a drive, so it doesn't add this one. If it isn't kept on one, turn the cloud off in Finder and on again. Changes on a drive that weren't uploaded may be lost.")
        #expect(DriveAssignments.blockingReason(for: "gdrive", listed: true, defaults: defaults,
                                                mounted: { _ in nil }) == nil)
        // New records don't lose the old data, and don't unblock the others.
        DriveAssignments.assign("box", to: drive, defaults: defaults)
        #expect(DriveAssignments.keptUnreadable(defaults: defaults).contains { $0 as? Data == raw })
        #expect(DriveAssignments.drive(for: "box", defaults: defaults) == drive)
        #expect(blocked("box")?.cause == .waitingForDrive)
        #expect(blocked("gdrive")?.cause == .unreadableRecords)
        // The user lets go of one: off in Finder and on again.
        DriveAssignments.forget("gdrive", defaults: defaults)
        #expect(blocked("gdrive") == nil)
        #expect(blocked("dropbox")?.cause == .unreadableRecords)
        DriveAssignments.forget("box", defaults: defaults)
        #expect(blocked("box") == nil)
        #expect(DriveAssignments.keptUnreadable(defaults: defaults).count == 1)
    }

    @Test func recordsOfAnotherTypeAreUnreadableToo() {
        let defaults = scratchDefaults()
        defaults.set("text", forKey: DriveAssignments.settingKey)
        #expect(DriveAssignments.blockingReason(for: "gdrive", listed: false, defaults: defaults,
                                                mounted: { _ in nil })?.cause == .unreadableRecords)
    }

    @Test func onlyLocalVolumesAreLookedAt() {
        let paths = LocalVolumes.paths()
        #expect(paths.contains("/"))
        #expect(!paths.contains("/dev"))
        #expect(LocalVolumes.paths(flagsByPath: [
            "/": UInt32(MNT_LOCAL), "/Volumes/SSD": UInt32(MNT_LOCAL),
            "/Volumes/nas": 0, "/System/Volumes/VM": UInt32(MNT_LOCAL | MNT_DONTBROWSE),
        ]) == ["/", "/Volumes/SSD"])
    }

    @Test func locationOfEachDrive() {
        let mounted: DriveAssignments.MountLookup = { $0 }
        let away: DriveAssignments.MountLookup = { _ in nil }
        #expect(DriveAssignments.location(domain: (false, true), drive: nil, mounted: mounted) == .thisMac)
        #expect(DriveAssignments.location(domain: (true, true), drive: drive, mounted: mounted) == .onDrive("Photos SSD"))
        #expect(DriveAssignments.location(domain: (true, false), drive: drive, mounted: mounted) == .turnedOff("Photos SSD"))
        #expect(DriveAssignments.location(domain: (true, true), drive: nil, mounted: mounted) == .onDrive(nil))
        // macOS doesn't list a domain whose drive is away.
        #expect(DriveAssignments.location(domain: nil, drive: drive, mounted: away) == .waiting("Photos SSD"))
        #expect(DriveAssignments.location(domain: nil, drive: nil, mounted: away) == .thisMac)
    }
}

/// A deleted cloud no longer waits for its drive, on the reconciler's evidence.
@Suite("Forgetting a deleted cloud's drive")
@MainActor
struct ForgetDeletedCloudTests {
    private let drive = DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "E9A0-C4")
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @MainActor
    private final class Install {
        let defaults = ScratchDefaults.make("ForgetDrive")
        var known: Set<String>? = ["gdrive", "box"]
        var pending: [String: Date] = [:]
        var failures = FinderAddFailures()
        var mounted: [DriveAssignments.Drive] = []
        /// Runs between the two halves, where the bridge awaits macOS.
        var whileWaiting: () -> Void = {}
        /// The clouds the last `sync` forgot.
        var forgotten: Set<String> = []

        private var steps: DriveReconcile {
            DriveReconcile(defaults: defaults, mounted: { drive in
                self.mounted.first { $0.isSame(as: drive) }
            })
        }

        /// One reconcile: the two halves `FileProviderBridge.performReconcile` runs.
        func sync(_ remotes: [String], registered: Set<String> = ["box"], listed: [DriveReconcile.Listed] = [],
                  disabled: Set<String> = [], failedRemovals: Set<String> = [], at now: Date) -> FileProviderDomainPlan {
            let onThisMac = registered.map {
                DriveReconcile.Listed(domain: DomainRemote(identifier: $0, userInfo: nil), volumeUUID: nil)
            }
            let pass = steps.begin(
                remotes: remotes, listed: onThisMac + listed, disabled: disabled, known: known,
                pendingStale: pending, addNewRemotesToFinder: true, failures: &failures, now: now
            )
            whileWaiting()
            forgotten = steps.forget(after: pass, failedRemovals: failedRemovals, failures: &failures)
            let saved = FileProviderDomainReconciler.finalized(
                plan: pass.plan, liveKnown: [], previousPendingStale: pending, failedRemovals: failedRemovals, now: now
            )
            known = saved.known
            pending = saved.pendingStale
            return pass.plan
        }

        func waits(_ name: String) -> Bool {
            DriveAssignments.blockingReason(for: name, listed: false, defaults: defaults,
                                            mounted: { _ in nil }) != nil
        }
    }

    private func install() -> Install {
        let install = Install()
        DriveAssignments.assign("gdrive", to: drive, defaults: install.defaults)
        return install
    }

    @Test func deletedInNimbusIsForgottenAtOnce() {
        let install = install()
        DriveAssignments.forget("gdrive", defaults: install.defaults)
        // Added again under the same name before any sync.
        #expect(!install.waits("gdrive"))
        #expect(install.sync(["box", "gdrive"], at: start).toAdd == ["gdrive"])
    }

    @Test func deletedInNimbusIsAnnounced() {
        let bridge = FileProviderBridge()
        var deleted: [String] = []
        bridge.onCloudDeleted = { deleted.append($0) }
        let name = "test-\(UUID().uuidString)"
        bridge.forgetDrive(of: name)
        #expect(deleted == [name])
    }

    @Test func missingOnceIsKept() {
        let install = install()
        _ = install.sync(["box"], at: start)
        #expect(install.waits("gdrive"))
        // Two syncs right after each other read the same partial list.
        _ = install.sync(["box"], at: start.addingTimeInterval(1))
        #expect(install.waits("gdrive"))
        #expect(install.forgotten.isEmpty)
        // Back again: the wait starts over.
        _ = install.sync(["box", "gdrive"], at: start.addingTimeInterval(70))
        _ = install.sync(["box"], at: start.addingTimeInterval(80))
        #expect(install.waits("gdrive"))
    }

    @Test func missingPastTheSafeguardIsForgotten() {
        let install = install()
        _ = install.sync(["box"], at: start)
        let plan = install.sync(["box"], at: start.addingTimeInterval(61))
        #expect(plan.confirmedGone == ["gdrive"])
        #expect(!install.waits("gdrive"))
        #expect(install.forgotten == ["gdrive"])
        #expect(install.pending.isEmpty)
        #expect(install.known == ["box"])
    }

    @Test func anAssignmentOfAnUnknownCloudIsForgottenToo() {
        let install = install()
        install.known = ["box"]
        _ = install.sync(["box"], at: start)
        #expect(install.waits("gdrive"))
        _ = install.sync(["box"], at: start.addingTimeInterval(61))
        #expect(!install.waits("gdrive"))
    }

    @Test func aRenamedOrReaddedCloudIsNotBlocked() {
        let install = install()
        _ = install.sync(["box", "photos"], at: start)
        _ = install.sync(["box", "photos"], registered: ["box", "photos"], at: start.addingTimeInterval(61))
        #expect(!install.waits("photos"))
        // The old name, added anew.
        let plan = install.sync(["box", "photos", "gdrive"], registered: ["box", "photos"],
                                at: start.addingTimeInterval(120))
        #expect(plan.toAdd == ["gdrive"])
        #expect(!install.waits("gdrive"))
    }

    @Test func aHiddenCloudKeepsItsDrive() {
        let install = install()
        _ = install.sync(["box", "gdrive"], disabled: ["gdrive"], at: start)
        _ = install.sync(["box", "gdrive"], disabled: ["gdrive"], at: start.addingTimeInterval(120))
        #expect(install.waits("gdrive"))
        #expect(install.forgotten.isEmpty)
    }

    @Test func aDomainThatCouldNotBeRemovedKeepsItsDrive() {
        let install = install()
        _ = install.sync(["box"], registered: ["box", "gdrive"], at: start)
        let plan = install.sync(["box"], registered: ["box", "gdrive"], failedRemovals: ["gdrive"],
                                at: start.addingTimeInterval(61))
        #expect(plan.toRemove == ["gdrive"])
        #expect(install.waits("gdrive"))
        #expect(install.forgotten.isEmpty)
        _ = install.sync(["box"], registered: ["box", "gdrive"], at: start.addingTimeInterval(122))
        #expect(!install.waits("gdrive"))
    }

    private func listed(_ remote: String, uuid: String? = "E9A0-C4", disconnected: Bool = false) -> DriveReconcile.Listed {
        .init(domain: DomainRemote(
            identifier: "8F2C", userInfo: [DomainRemote.userInfoKey: remote, DomainRemote.ownerKey: "me"],
            isDisconnected: disconnected), volumeUUID: uuid)
    }

    @Test func aWaitingCloudThatIsBackHasNoFailure() {
        let install = install()
        install.failures.record(.init(message: "Waits."), for: "gdrive")
        _ = install.sync(["box", "gdrive"], at: start)
        #expect(install.failures.byCloud.keys.contains("gdrive"))
        install.mounted = [drive]
        _ = install.sync(["box", "gdrive"], listed: [listed("gdrive", disconnected: true)], at: start)
        #expect(install.failures.byCloud.keys.contains("gdrive"))
        _ = install.sync(["box", "gdrive"], listed: [listed("gdrive")], at: start)
        #expect(install.failures == FinderAddFailures())
    }

    @Test func aDomainMadeBeforeAssignmentsIsRecordedBeforeThePlan() {
        let install = Install()
        install.mounted = [drive]
        _ = install.sync(["box", "gdrive"], listed: [listed("gdrive")], at: start)
        #expect(install.waits("gdrive"))
        // Not a hidden or a deleted cloud's.
        let other = Install()
        other.mounted = [drive]
        _ = other.sync(["box", "gdrive"], listed: [listed("gdrive")], disabled: ["gdrive"], at: start)
        _ = other.sync(["box"], listed: [listed("gdrive")], at: start)
        #expect(!other.waits("gdrive"))
    }

    @Test func aDriveAssignedDuringTheReconcileIsKept() {
        let install = install()
        _ = install.sync(["box"], at: start)
        // Added again, on another drive, while macOS was asked.
        let other = DriveAssignments.Drive(path: "/Volumes/Archive", volumeUUID: "77B1-02")
        install.whileWaiting = { DriveAssignments.assign("gdrive", to: other, defaults: install.defaults) }
        let plan = install.sync(["box"], at: start.addingTimeInterval(61))
        #expect(plan.confirmedGone == ["gdrive"])
        #expect(DriveAssignments.drive(for: "gdrive", defaults: install.defaults) == other)
    }

    @Test func aRecordIsRefreshedButNotReplacedWhileItsDriveIsAway() {
        let install = install()
        let renamed = DriveAssignments.Drive(path: "/Volumes/New name", volumeUUID: "e9a0-c4")
        install.mounted = [renamed]
        _ = install.sync(["box", "gdrive"], listed: [listed("gdrive")], at: start)
        #expect(DriveAssignments.drive(for: "gdrive", defaults: install.defaults) == renamed)
        // A second domain of it turns up on another drive; its own is away.
        let other = DriveAssignments.Drive(path: "/Volumes/Archive", volumeUUID: "77B1-02")
        install.mounted = [other]
        _ = install.sync(["box", "gdrive"], listed: [listed("gdrive", uuid: "77B1-02")], at: start)
        #expect(DriveAssignments.drive(for: "gdrive", defaults: install.defaults) == renamed)
        // Both are here: macOS lists the one in use.
        install.mounted = [other, renamed]
        _ = install.sync(["box", "gdrive"], listed: [listed("gdrive", uuid: "77B1-02")], at: start)
        #expect(DriveAssignments.drive(for: "gdrive", defaults: install.defaults) == other)
    }

    /// With "Show new clouds in Finder" off, a cloud kept on a drive isn't new.
    @Test func anAssignedCloudIsNotNew() {
        let plan = FileProviderDomainReconciler.plan(
            remotes: ["gdrive"], registered: [], disabled: [], known: [], pendingStale: [:],
            addNewRemotesToFinder: false, assigned: ["gdrive"], now: start
        )
        #expect(plan.newlyDisabled.isEmpty)
    }
}

@Suite("Storage location")
@MainActor
struct StorageLocationTests {
    @Test func statusSentences() {
        #expect(StorageLocation.status(eligibility: .thisMac, driveName: "", freeBytes: nil, noAccess: false) == nil)

        let free = StorageLocation.status(eligibility: .eligible, driveName: "Photos SSD",
                                          freeBytes: 412_000_000_000, noAccess: false)
        #expect(free?.isProblem == false)
        #expect(free?.text.hasSuffix("free on Photos SSD.") == true)

        let noAccess = StorageLocation.status(eligibility: .eligible, driveName: "Photos SSD", freeBytes: 1, noAccess: true)
        #expect(noAccess?.isProblem == true)
        #expect(noAccess?.text.contains("no access to Photos SSD") == true)

        let away = StorageLocation.status(eligibility: .notConnected, driveName: "Photos SSD", freeBytes: nil, noAccess: false)
        #expect(away?.text.hasPrefix("Photos SSD isn't connected.") == true)

        let failed = StorageLocation.status(eligibility: .checkFailed("Boom."), driveName: "X", freeBytes: nil, noAccess: false)
        #expect(failed == .init(text: "Boom.", isProblem: true))
    }

    @Test func unsupportedNamesEachProblemAndTheWayOutForEncryption() {
        let plain = StorageLocation.status(eligibility: .unsupported([.notAPFS]), driveName: "X", freeBytes: nil, noAccess: false)
        #expect(plain?.text == "The drive isn't formatted as APFS. A drive for Finder drives must be APFS, encrypted and writable.")

        let unencrypted = StorageLocation.status(eligibility: .unsupported([.notEncrypted]), driveName: "X",
                                                 freeBytes: nil, noAccess: false)
        #expect(unencrypted?.text.hasSuffix("in Disk Utility without erasing it.") == true)
    }

    @Test func onlyADrivesRootIsAccepted() {
        let root = URL(fileURLWithPath: "/Volumes/Photos SSD", isDirectory: true)
        #expect(StorageLocation.choice(for: root, volumeRoot: root) == .drive(root))
        #expect(StorageLocation.choice(for: root.appendingPathComponent("Clouds"), volumeRoot: root) == .notDriveRoot)
        #expect(StorageLocation.choice(for: URL(fileURLWithPath: "/Users/me"), volumeRoot: URL(fileURLWithPath: "/")) == .thisMac)
        #expect(StorageLocation.choice(for: root, volumeRoot: nil) == .notDriveRoot)
    }

    @Test func modelChoosesAndFallsBackToThisMac() {
        var stored: URL?
        let model = StorageLocationModel(source: .init(
            current: { stored },
            set: { stored = $0 },
            check: { _ in .eligible },
            freeBytes: { _ in 1_000 },
            noAccess: { _ in false }
        ))
        #expect(model.drive == nil && model.status == nil)

        let root = URL(fileURLWithPath: "/Volumes/Photos SSD", isDirectory: true)
        model.choose(root.appendingPathComponent("Clouds"), volumeRoot: root)
        #expect(stored == nil)
        #expect(model.choiceProblem != nil)

        model.choose(root, volumeRoot: root)
        #expect(stored == root)
        #expect(model.choiceProblem == nil)
        #expect(model.driveName == "Photos SSD")
        #expect(model.status?.isProblem == false)

        model.useThisMac()
        #expect(stored == nil && model.status == nil)
    }

    @Test func theNoAccessNoteFollowsTheFailuresWhileTheTabIsOpen() {
        let root = URL(fileURLWithPath: "/Volumes/Photos SSD", isDirectory: true)
        var refused: URL?
        let model = StorageLocationModel(source: .init(
            current: { root },
            set: { _ in },
            check: { _ in .eligible },
            freeBytes: { _ in 1_000 },
            noAccess: { $0 == refused }
        ))
        #expect(model.status?.isProblem == false)
        refused = root
        #expect(model.status?.text.hasPrefix("Nimbus has no access to Photos SSD.") == true)
        refused = URL(fileURLWithPath: "/Volumes/Archive", isDirectory: true)
        #expect(model.status?.isProblem == false)
    }
}

@Suite("Finder add failures on Home")
@MainActor
struct FinderAddFailureSummaryTests {
    private func build(failures: [String: FinderAddFailures.Failure], dismissed: Set<String> = [],
                       inFinder: Bool = true) -> CloudSummary {
        CloudSummaryBuilder.build(
            remotes: [Remote(name: "Photos", type: "s3", config: [:])],
            statuses: ["Photos": .connected], quotas: [:], activeTransfers: [],
            isInFinder: { _ in inFinder }, providerName: { $0 },
            lastConnected: [:], dismissedSuggestions: dismissed, daemon: .connected,
            now: Date(timeIntervalSince1970: 1_800_000_000),
            finderFailures: failures
        )
    }

    @Test func aFailedAddIsSuggestedWithItsReason() {
        let summary = build(failures: ["Photos": .init(ExternalStorage.Unavailable.notConnected(volumeName: "X"))])
        #expect(summary.suggestions.map(\.id) == ["finderfail:Photos:notConnected:"])
        guard case .finderUnavailable(_, let reason, _) = summary.suggestions.first else {
            Issue.record("expected finderUnavailable")
            return
        }
        #expect(reason.hasPrefix("Can't put this cloud on X"))
    }

    /// The id says what failed and where, in no language, so dismissing one
    /// failure doesn't hide the next.
    @Test func dismissingOneFailureDoesNotHideAnother() {
        let ssd = DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "E9A0-C4")
        let waits = FinderAddFailures.Failure(ExternalStorage.Unavailable.waitingForDrive(volumeName: "Photos SSD"), drive: ssd)
        let refused = FinderAddFailures.Failure(NSError(domain: NSCocoaErrorDomain, code: 513), drive: ssd)
        let readOnly = FinderAddFailures.Failure(
            ExternalStorage.Unavailable(volumeName: "Photos SSD", reason: "x", problems: [.readOnly]), drive: ssd)
        var elsewhere = waits
        elsewhere.drive?.volumeUUID = "77B1-02"
        let id = build(failures: ["Photos": waits]).suggestions[0].id
        #expect(id == "finderfail:Photos:waitingForDrive:E9A0-C4")
        #expect(build(failures: ["Photos": waits], dismissed: [id]).suggestions.isEmpty)
        for other in [refused, readOnly, elsewhere] {
            #expect(build(failures: ["Photos": other], dismissed: [id]).suggestions.count == 1)
        }
        // Renaming the drive isn't another failure.
        var renamed = waits
        renamed.drive?.path = "/Volumes/New name"
        #expect(build(failures: ["Photos": renamed], dismissed: [id]).suggestions.isEmpty)
    }

    @Test func itReplacesTheNotInFinderTip() {
        #expect(build(failures: [:], inFinder: false).suggestions.map(\.id) == ["finder:Photos"])
        #expect(build(failures: ["Photos": .init(message: "No.")], inFinder: false).suggestions.map(\.id)
            == ["finderfail:Photos::"])
    }

    @Test func retryIntervalFollowsTheMonitor() {
        #expect(SuggestionView.retryMinutes == 10)
        #expect(SuggestionView.retryText(minutes: 10)
            == "Nimbus tries again when a drive is connected and every 10 minutes.")
        #expect(SuggestionView.retryText(minutes: 1)
            == "Nimbus tries again when a drive is connected and every 1 minute.")
    }
}

@Suite("Finder add failure")
struct FinderAddFailureTests {
    /// Spanish text, as Foundation's own is on a Mac set to Spanish.
    private func error(_ domain: String, _ code: Int) -> NSError {
        NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: "No tienes permiso."])
    }

    @Test func theMessageIsForPeople() {
        let failure = FinderAddFailures.Failure(error("SomeDomain", 1))
        #expect(failure.message == "No tienes permiso.")
        #expect(!failure.message.contains("SomeDomain"))
        #expect(FinderAddFailures.Failure(error(NSFileProviderErrorDomain, -2001)).message
            == "Nimbus is not the File Provider for this location")
        #expect(FinderAddFailures.Failure(error(NSFileProviderErrorDomain, -42)).message == "No tienes permiso.")
        #expect(FinderAddFailures.Failure(NSError(domain: NSFileProviderErrorDomain, code: -4000)).message
            == "File Provider error -4000")
        #expect(FinderAddFailures.Failure(RcloneError.serverNotRunning).message == "Rclone daemon is not running")
        #expect(FinderAddFailures.Failure(ExternalStorage.Unavailable.notConnected(volumeName: "Photos SSD")).message
            == "Can't put this cloud on Photos SSD: the drive isn't connected.")
    }

    @Test func noAccessIsReadFromDomainAndCode() {
        #expect(FinderAddFailures.Failure(error(NSCocoaErrorDomain, NSFileWriteNoPermissionError)).noAccess)
        #expect(!FinderAddFailures.Failure(error(NSFileProviderErrorDomain, NSFileWriteNoPermissionError)).noAccess)
        #expect(!FinderAddFailures.Failure(error(NSCocoaErrorDomain, NSFileNoSuchFileError)).noAccess)
        #expect(!FinderAddFailures.Failure(ExternalStorage.Unavailable.notConnected(volumeName: "X")).noAccess)
    }

    @Test @MainActor func aCloudThatWaitsForItsDriveStaysShown() {
        let away = ExternalStorage.Unavailable.waitingForDrive(volumeName: "Photos SSD")
        #expect(FinderIntegration.staysShown(after: away, wasHidden: true))
        #expect(FinderIntegration.staysShown(after: ExternalStorage.Unavailable.notConnected(volumeName: "X"), wasHidden: true))
        // Any other failure puts a hidden cloud back; one that was shown stays.
        let other = ExternalStorage.Unavailable(volumeName: "X", reason: "The drive is read-only.", problems: [.readOnly])
        #expect(!FinderIntegration.staysShown(after: other, wasHidden: true))
        #expect(FinderIntegration.staysShown(after: other, wasHidden: false))
        #expect(!FinderIntegration.staysShown(after: error(NSCocoaErrorDomain, 513), wasHidden: true))
    }

    @Test func aCloudInFinderHasNoFailure() {
        var failures = FinderAddFailures()
        failures.record(refused(ssd), for: "gdrive")
        failures.record(refused(ssd), for: "box")
        failures.clear(inFinder: ["gdrive", "s3"])
        #expect(Set(failures.byCloud.keys) == ["box"])
    }

    private let ssd = DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "E9A0-C4")
    private let other = DriveAssignments.Drive(path: "/Volumes/Archive", volumeUUID: "77B1-02")

    private func refused(_ drive: DriveAssignments.Drive?) -> FinderAddFailures.Failure {
        .init(error(NSCocoaErrorDomain, NSFileWriteNoPermissionError), drive: drive)
    }

    @Test func noAccessIsForTheDriveItConcerned() {
        var failures = FinderAddFailures()
        failures.record(refused(other), for: "gdrive")
        failures.record(.init(message: "No.", drive: ssd), for: "box")
        #expect(failures.hasNoAccess(to: other))
        #expect(!failures.hasNoAccess(to: ssd))
        // On this Mac: no drive to choose again.
        failures = FinderAddFailures()
        failures.record(refused(nil), for: "gdrive")
        #expect(!failures.hasNoAccess(to: ssd))
    }

    @Test func aDriveIsTheSameByUUIDThenByPath() {
        #expect(ssd.isSame(as: .init(path: "/Volumes/Renamed", volumeUUID: "e9a0-c4")))
        #expect(!ssd.isSame(as: .init(path: "/Volumes/Photos SSD", volumeUUID: "other")))
        #expect(ssd.isSame(as: .init(path: "/Volumes/Photos SSD/", volumeUUID: nil)))
        #expect(!ssd.isSame(as: .init(path: "/Volumes/Archive", volumeUUID: nil)))
    }

    @Test func noAccessEndsOnSuccessOnChoosingAndWithTheCloud() {
        var failures = FinderAddFailures()
        failures.record(refused(ssd), for: "gdrive")
        failures.driveWasChosen()
        #expect(!failures.hasNoAccess(to: ssd))
        // Still not in Finder, so Home still says why.
        #expect(failures.shown(hidden: []).mapValues(\.message) == ["gdrive": "No tienes permiso."])
        #expect(failures.shown(hidden: ["gdrive"]).isEmpty)
        // Added, hidden or deleted.
        failures.record(refused(ssd), for: "gdrive")
        failures.clear("gdrive")
        #expect(failures == FinderAddFailures())
    }
}

@Suite("Letting go of a waiting cloud")
@MainActor
struct WaitingCloudTests {
    private let drive = DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "E9A0-C4")
    private let other = DriveAssignments.Drive(path: "/Volumes/Archive", volumeUUID: "77B1-02")

    @Test func onlyAWaitingCloudNeedsConfirmation() {
        let defaults = ScratchDefaults.make("WaitingCloud")
        DriveAssignments.assign("gdrive", to: drive, defaults: defaults)
        #expect(WaitingCloud.needsConfirmation(remote: "gdrive", listed: false, defaults: defaults))
        #expect(WaitingCloud(remote: "gdrive", listed: false, defaults: defaults)
            == WaitingCloud(name: "gdrive", driveName: "Photos SSD"))
        // Connected, or never on a drive.
        #expect(!WaitingCloud.needsConfirmation(remote: "gdrive", listed: true, defaults: defaults))
        #expect(!WaitingCloud.needsConfirmation(remote: "box", listed: false, defaults: defaults))
        // Let go of.
        DriveAssignments.forget("gdrive", defaults: defaults)
        #expect(!WaitingCloud.needsConfirmation(remote: "gdrive", listed: false, defaults: defaults))
    }

    @Test func aCloudThatMayBeOnAnUnknownDriveNeedsItToo() {
        let defaults = ScratchDefaults.make("WaitingCloud")
        defaults.set(Data("garbage".utf8), forKey: DriveAssignments.settingKey)
        #expect(WaitingCloud(remote: "gdrive", listed: false, defaults: defaults)
            == WaitingCloud(name: "gdrive", driveName: nil))
        #expect(!WaitingCloud.needsConfirmation(remote: "gdrive", listed: true, defaults: defaults))
    }

    /// Only the user lets go. A hide by the reconciler, a rollback, or one
    /// whose drive went away before macOS answered keeps the record.
    @Test func aWaitEndsOnlyWhenLetGoOrItsDomainWasRemoved() {
        let here: DriveAssignments.MountLookup = { $0 }
        let away: DriveAssignments.MountLookup = { _ in nil }
        func ends(_ lettingGo: Bool, removed: Bool, _ drive: DriveAssignments.Drive?, _ mounted: DriveAssignments.MountLookup) -> Bool {
            DriveAssignments.endsWait(lettingGo: lettingGo, removedDomain: removed, drive: drive, mounted: mounted)
        }
        #expect(ends(true, removed: false, drive, away))
        #expect(!ends(false, removed: false, drive, away))
        #expect(!ends(false, removed: false, drive, here))
        #expect(ends(false, removed: true, drive, here))
        // Another domain of it was removed; its own drive is away.
        #expect(!ends(false, removed: true, drive, away))
        #expect(ends(false, removed: true, nil, away))
    }

    @Test func texts() {
        let one = [WaitingCloud(name: "Photos", driveName: "Photos SSD")]
        #expect(WaitingCloud.title(one) == "Stop waiting for Photos SSD?")
        #expect(WaitingCloud.message(one)
            == "Photos is kept on Photos SSD and waits for it. Nimbus stops waiting for the drive, and changes on it that weren't uploaded may never be uploaded. If you show Photos again, it's added where new Finder drives go.")
        let unknown = [WaitingCloud(name: "Photos", driveName: nil)]
        #expect(WaitingCloud.title(unknown) == "Turn off Photos in Finder?")
        #expect(WaitingCloud.message(unknown).hasPrefix("Nimbus can't read whether Photos is kept on a drive."))
        let known = one + [WaitingCloud(name: "Box", driveName: "Archive")]
        #expect(WaitingCloud.message(known).hasPrefix("These clouds are kept on a drive and wait for it:\n\nPhotos"))
        let two = one + [WaitingCloud(name: "Box", driveName: "Archive"), WaitingCloud(name: "S3", driveName: nil)]
        #expect(WaitingCloud.title(two) == "Stop waiting for the drives of 3 clouds?")
        #expect(WaitingCloud.message(two).hasPrefix("These clouds are kept on a drive, or may be:\n\nPhotos"))
        #expect(WaitingCloud.message(two).contains("Photos: Photos SSD\nBox: Archive\nS3\n"))
        #expect(one[0].lossSentence
            == "Photos waits for Photos SSD. Changes on the drive that weren't uploaded may never be uploaded.")
        #expect(WaitingCloud.removalMessage(nil)
            == "Nimbus forgets how to reach this cloud. Files stored in the cloud aren't affected.")
        #expect(WaitingCloud.removalMessage(one[0]).hasSuffix("aren't affected. \(one[0].lossSentence)"))
    }

    /// A cloud turned off during its first add is on record and not listed
    /// yet; it isn't waiting, so the add is waited for first.
    @Test func anAddInFlightIsWaitedForAndRunsOnce() async throws {
        let adds = RunningAdds()
        var release: CheckedContinuation<Void, Never>?
        var runs = 0
        let first = Task {
            try await adds.run("gdrive") {
                runs += 1
                await withCheckedContinuation { release = $0 }
                return true
            }
        }
        while release == nil { await Task.yield() }
        let second = Task { try await adds.run("gdrive") { runs += 1; return true } }
        var waited = false
        let waiter = Task { await adds.wait(for: "gdrive"); waited = true }
        for _ in 0..<20 { await Task.yield() }
        #expect(!waited)
        // Another cloud's add isn't waited for.
        await adds.wait(for: "box")
        release?.resume()
        #expect(try await first.value)
        // The add was the first one's.
        #expect(try await !second.value)
        await waiter.value
        #expect(waited && runs == 1)
        await adds.wait(for: "gdrive")
    }

    @Test func combineHidesWhatItAsksAbout() {
        func hides(_ action: CombineCloudsFinderSteps.CombineAction) -> [String] {
            CombineCloudsFinderSteps.hides(combineName: "Clouds", combineAction: action, cloudsToHide: ["gdrive"])
        }
        #expect(hides(.hide) == ["Clouds"])
        #expect(hides(.show) == ["gdrive"])
        #expect(hides(.integrateNew(addToFinder: true)) == ["gdrive"])
        #expect(hides(.unchanged(inFinder: true)) == ["gdrive"])
        #expect(hides(.integrateNew(addToFinder: false)).isEmpty)
        #expect(hides(.unchanged(inFinder: false)).isEmpty)
    }
}

@Suite("Which mounted volume matters")
struct MountedVolumeTests {
    private let ssd = DriveAssignments.Drive(path: "/Volumes/Photos SSD", volumeUUID: "E9A0-C4")
    private let dmg = DriveAssignments.Drive(path: "/Volumes/Installer", volumeUUID: "0D0D-01")

    private func matters(
        _ path: String, _ drive: DriveAssignments.Drive, local: [String]? = nil,
        assigned: [DriveAssignments.Drive] = [], letGo: [DriveAssignments.Drive] = [], failed: FinderAddFailures = .init(), chosen: String? = nil,
        unreadable: Bool = false
    ) -> Bool {
        MountedVolume.matters(
            path: path, localPaths: local ?? [path], drive: { drive }, assigned: assigned + letGo, failures: failed,
            chosenPath: chosen, hasUnreadableRecords: unreadable
        )
    }

    @Test func onlyADriveACloudWaitsFor() {
        #expect(matters(ssd.path, ssd, assigned: [ssd]))
        #expect(!matters(dmg.path, dmg, assigned: [ssd]))
        #expect(!matters(ssd.path, ssd))
        // Renamed, or mounted elsewhere.
        #expect(matters("/Volumes/New", .init(path: "/Volumes/New", volumeUUID: "e9a0-c4"), assigned: [ssd]))
    }

    /// The let-go cloud's domain comes back with its drive and is still hidden.
    @Test @MainActor func aDriveThatWasLetGoOf() {
        let defaults = ScratchDefaults.make("LetGo")
        DriveAssignments.assign("gdrive", to: ssd, defaults: defaults)
        DriveAssignments.assign("box", to: dmg, defaults: defaults)
        #expect(DriveAssignments.drivesLetGo(defaults: defaults).isEmpty)
        // Forgotten with its domain gone: nothing comes back.
        DriveAssignments.forget("box", defaults: defaults)
        DriveAssignments.letGo("gdrive", defaults: defaults)
        #expect(DriveAssignments.all(defaults: defaults).isEmpty)
        #expect(DriveAssignments.drivesLetGo(defaults: defaults) == [ssd])
        #expect(matters(ssd.path, ssd, letGo: DriveAssignments.drivesLetGo(defaults: defaults)))
        #expect(!matters(dmg.path, dmg, letGo: DriveAssignments.drivesLetGo(defaults: defaults)))
        // Once per drive.
        DriveAssignments.assign("gdrive", to: ssd, defaults: defaults)
        DriveAssignments.letGo("gdrive", defaults: defaults)
        #expect(DriveAssignments.drivesLetGo(defaults: defaults).count == 1)
        #expect(!DriveAssignments.hasUnreadable(defaults: defaults))
    }

    @Test func aDriveAnAddFailedOn() {
        var failed = FinderAddFailures()
        // It was away, so its UUID wasn't known.
        failed.record(.init(message: "No.", drive: .init(path: ssd.path, volumeUUID: nil)), for: "box")
        #expect(matters(ssd.path, ssd, failed: failed))
        #expect(!matters(dmg.path, dmg, failed: failed))
        failed = FinderAddFailures()
        failed.record(.init(message: "No."), for: "box")
        #expect(!matters(ssd.path, ssd, failed: failed))
        #expect(matters(ssd.path, ssd, failed: failed, chosen: ssd.path))
        #expect(!matters(ssd.path, ssd, chosen: ssd.path))
    }

    /// Nimbus's own drives among them: nothing is read from one, since it
    /// may not answer.
    @Test func neverANetworkDrive() {
        var read = false
        #expect(!MountedVolume.matters(
            path: "/Volumes/nas", localPaths: ["/", "/Volumes/Photos SSD"], drive: { read = true; return ssd },
            assigned: [ssd], failures: .init(), chosenPath: "/Volumes/nas", hasUnreadableRecords: true))
        #expect(!read)
    }

    @Test func anyDiskWhileRecordsCannotBeRead() {
        #expect(matters(dmg.path, dmg, unreadable: true))
    }
}

@Suite("Turned-off note")
struct TurnedOffNoticeTests {
    private func external(_ remote: String, on: Bool) -> TurnedOffNotice.Domain {
        .init(remote: remote, isExternal: true, userEnabled: on)
    }

    @Test func everyAddedCloudThatIsOffIsNamed() {
        let domains = [external("Photos", on: false), external("Box", on: false), external("Archive", on: false)]
        #expect(TurnedOffNotice.names(shown: [], added: ["Photos", "Box"], domains: domains) == ["Photos", "Box"])
        // One still waiting to be shown is kept, and none is named twice.
        #expect(TurnedOffNotice.names(shown: ["Photos"], added: ["Photos", "Box"], domains: domains) == ["Photos", "Box"])
    }

    @Test func aCloudThatIsOnOrOnThisMacOrGoneIsNot() {
        let domains = [external("Photos", on: true), .init(remote: "Box", isExternal: false, userEnabled: false)]
        #expect(TurnedOffNotice.names(shown: [], added: ["Photos", "Box", "Gone"], domains: domains).isEmpty)
        #expect(TurnedOffNotice.names(shown: [], added: [], domains: [external("Photos", on: false)]).isEmpty)
    }

    @Test func text() {
        #expect(TurnedOffNotice.title(["Photos"]) == "Turn on Photos in System Settings")
        #expect(TurnedOffNotice.title(["Photos", "Box"]) == "Turn on Photos, Box in System Settings")
        // Too many to name in a title; Settings lists them.
        #expect(TurnedOffNotice.title(["A", "B", "C", "D"]) == "Turn on 4 clouds in System Settings")
        #expect(TurnedOffNotice.message(count: 1).contains("Turn it on under General"))
        #expect(TurnedOffNotice.message(count: 2).contains("Turn them on under General"))
    }

    @Test func itWaitsForTheWindow() {
        var pending = ["Photos"]
        var window = TurnedOffNotice.Presentation()
        // A background launch: the window is ordered out.
        window.update(pending: &pending, windowIsVisible: false)
        #expect(!window.isPresented && pending == ["Photos"])
        window.update(pending: &pending, windowIsVisible: true)
        #expect(window.isPresented && window.names == ["Photos"] && pending.isEmpty)
        // Minimized while it is up; another cloud waits for its turn.
        pending = ["Box"]
        window.update(pending: &pending, windowIsVisible: false)
        window.update(pending: &pending, windowIsVisible: true)
        #expect(window.isPresented && window.names == ["Photos"] && pending == ["Box"])
        // Going away it still says what it said: never "0 clouds".
        window.isPresented = false
        #expect(window.names == ["Photos"])
        window.update(pending: &pending, windowIsVisible: true)
        #expect(window.isPresented && window.names == ["Box"])
    }

    @Test func oneWindowShowsIt() {
        var pending = ["Photos"]
        var first = TurnedOffNotice.Presentation(), second = TurnedOffNotice.Presentation()
        first.update(pending: &pending, windowIsVisible: true)
        second.update(pending: &pending, windowIsVisible: true)
        #expect(first.isPresented && !second.isPresented)
    }
}

@Suite("Downloaded files with drives")
@MainActor
struct DownloadedStorageLocationTests {
    @Test func aCloudWaitingForItsDriveIsListedWithoutMeasuring() async {
        var measured: [String] = []
        let model = DownloadedStorageModel(source: .init(
            domains: { ["Box"] },
            entries: { remote in
                measured.append(remote)
                return []
            },
            pins: { _ in [] },
            evict: { _, _ in 0 },
            locations: { ["Box": .thisMac, "Photos": .waiting("Photos SSD")] }
        ))
        await model.load()
        #expect(model.drives.map(\.remote) == ["Box", "Photos"])
        #expect(model.drives.last?.location == .waiting("Photos SSD"))
        #expect(measured == ["Box"])
    }

    @Test func aHiddenCloudIsNotListed() async {
        let model = DownloadedStorageModel(source: .init(
            domains: { ["Box", "Photos"] },
            entries: { _ in [] },
            pins: { _ in [] },
            evict: { _, _ in 0 },
            locations: { ["Box": .thisMac, "Photos": .onDrive("Photos SSD")] },
            hidden: { ["Photos"] }
        ))
        await model.load()
        #expect(model.drives.map(\.remote) == ["Box"])
    }
}

@Suite("Storage settings with a drive", .serialized)
@MainActor
struct StorageLocationSnapshotTests {
    private func models(
        drive: URL?, eligibility: ExternalStorage.Eligibility,
        locations: [String: DriveAssignments.Location]
    ) async -> (DownloadedStorageModel, StorageLocationModel) {
        let entry = { (id: String, size: Int64) in
            MaterializedEntry(identifier: id, filename: id, size: size, isFolder: false)
        }
        let storage = DownloadedStorageModel(source: .init(
            domains: { ["Google Drive", "Dropbox"] },
            entries: { remote in
                remote == "Google Drive" ? [entry("g:a.mov", 1_400_000_000)] : [entry("d:c.zip", 86_000_000)]
            },
            pins: { _ in [] },
            evict: { _, _ in 0 },
            locations: { locations }
        ))
        await storage.load()
        let location = StorageLocationModel(source: .init(
            current: { drive },
            set: { _ in },
            check: { _ in eligibility },
            freeBytes: { _ in 412_000_000_000 },
            noAccess: { _ in false }
        ))
        return (storage, location)
    }

    private func snapshot(_ name: String, drive: URL?, eligibility: ExternalStorage.Eligibility,
                          locations: [String: DriveAssignments.Location] = [:]) async throws {
        let (storage, location) = await models(drive: drive, eligibility: eligibility, locations: locations)
        try SnapshotHelpers.assertHostedSnapshot(
            StorageSettingsView(model: storage, location: location).preferredColorScheme(.dark),
            size: CGSize(width: 680, height: 520),
            named: name
        )
    }

    private let ssd = URL(fileURLWithPath: "/Volumes/Photos SSD", isDirectory: true)

    @Test func thisMac() async throws {
        try await snapshot("Settings-Storage-Location-ThisMac", drive: nil, eligibility: .thisMac)
    }

    @Test func eligibleDrive() async throws {
        try await snapshot("Settings-Storage-Location-Eligible", drive: ssd, eligibility: .eligible,
                           locations: ["Google Drive": .onDrive("Photos SSD")])
    }

    @Test func driveNotConnected() async throws {
        try await snapshot("Settings-Storage-Location-NotConnected", drive: ssd, eligibility: .notConnected,
                           locations: ["Photos": .waiting("Photos SSD")])
    }

    @Test func unsupportedDrive() async throws {
        try await snapshot("Settings-Storage-Location-Unsupported", drive: ssd,
                           eligibility: .unsupported([.notEncrypted]))
    }

    @Test func turnedOff() async throws {
        try await snapshot("Settings-Storage-Location-TurnedOff", drive: ssd, eligibility: .eligible,
                           locations: ["Google Drive": .turnedOff("Photos SSD")])
    }
}
