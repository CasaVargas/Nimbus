import Foundation
import Testing
@testable import Nimbus

@MainActor
private final class FakeHost: FinderModeHost {
    var registered: Set<String>
    var waiting: [String: FinderModeSwitch.Waiting] = [:]
    var failAdding: Set<String> = []
    var keptAt: [String: URL] = [:]
    var calls: [String] = []

    init(registered: Set<String>) { self.registered = registered }

    func registeredDomains() async throws -> Set<String> { registered }

    func addDomain(_ key: String) async throws {
        calls.append("add \(key)")
        if failAdding.contains(key) { throw CocoaError(.fileWriteUnknown) }
        registered.insert(key)
    }

    func removeDomainKeepingEdits(_ key: String) async throws -> URL? {
        calls.append("remove \(key)")
        registered.remove(key)
        return keptAt[key]
    }

    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting { waiting[key] ?? .none }
}

@MainActor
@Suite("FinderModeSwitch")
final class FinderModeSwitchTests {
    let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let root = PinPolicy.rootKey
    let store = FinderModeStore(defaults: UserDefaults(suiteName: "FinderModeSwitchTests-\(UUID().uuidString)"))
    let tempRoot: URL
    let pins: PinStore
    let downloadedSizes: DownloadedSizeStore

    init() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinderModeSwitchTests-\(UUID().uuidString)", isDirectory: true)
        self.tempRoot = tempRoot
        self.pins = PinStore(directory: tempRoot.appendingPathComponent("Pins", isDirectory: true))
        self.downloadedSizes = DownloadedSizeStore(directory: tempRoot.appendingPathComponent("Sizes", isDirectory: true))
    }

    deinit {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    var inputs: FinderModeSwitch.Inputs {
        .init(remotes: ["gdrive", "s3", "box"], disabled: ["box"], assigned: [], now: now)
    }

    /// What every reconcile does after a crash: plan from the saved mode and
    /// add what's missing, then run step 4.
    private func reconcile(_ host: FakeHost) async {
        let membership = FinderModeSwitch.membership(inputs, store: store)
        let plan = FinderModeSwitch.plan(combine: store.combine, inputs: inputs, membership: membership,
                                         registered: host.registered)
        for domain in plan.toAdd { try? await host.addDomain(domain) }
        _ = await FinderModeSwitch.converge(retiring: plan.retiring, members: membership.members,
                                            host: host, pins: pins, downloadedSizes: downloadedSizes)
    }

    // MARK: Switching

    @Test func turningOnAddsOneLocationAndRemovesMembersOwnDomains() async {
        let host = FakeHost(registered: ["gdrive", "s3"])
        let outcome = await FinderModeSwitch.run(to: true, inputs: inputs, host: host, store: store,
                                                 pins: pins, downloadedSizes: downloadedSizes)
        #expect(outcome == .switched(keptAt: [], held: []))
        #expect(host.registered == ["#clouds"])
        #expect(store.combine)
        #expect(store.mode == .combined(members: ["gdrive", "s3"]))
        // Added before anything is removed.
        #expect(host.calls == ["add #clouds", "remove gdrive", "remove s3"])
    }

    @Test func turningOffBringsEachCloudBack() async {
        store.combine = true
        let host = FakeHost(registered: ["#clouds"])
        let outcome = await FinderModeSwitch.run(to: false, inputs: inputs, host: host, store: store,
                                                 pins: pins, downloadedSizes: downloadedSizes)
        #expect(outcome == .switched(keptAt: [], held: []))
        #expect(host.registered == ["gdrive", "s3"])
        #expect(!store.combine)
        #expect(store.mode == .separate)
    }

    @Test func pinsSurviveOnOffAndOnAgain() async throws {
        try pins.setPinned(true, identifiers: [root, "gdrive:a"], domain: "gdrive")
        try pins.setPinned(true, identifiers: ["s3:b/c"], domain: "s3")
        let host = FakeHost(registered: ["gdrive", "s3"])

        _ = await FinderModeSwitch.run(to: true, inputs: inputs, host: host, store: store,
                                       pins: pins, downloadedSizes: downloadedSizes)
        #expect(pins.pins(domain: "#clouds") == ["#clouds:gdrive", "#clouds:gdrive/a", "#clouds:s3/b/c"])
        #expect(pins.pins(domain: "gdrive").isEmpty)

        _ = await FinderModeSwitch.run(to: false, inputs: inputs, host: host, store: store,
                                       pins: pins, downloadedSizes: downloadedSizes)
        #expect(pins.pins(domain: "gdrive") == [root, "gdrive:a"])
        #expect(pins.pins(domain: "s3") == ["s3:b/c"])
        #expect(pins.pins(domain: "#clouds").isEmpty)

        _ = await FinderModeSwitch.run(to: true, inputs: inputs, host: host, store: store,
                                       pins: pins, downloadedSizes: downloadedSizes)
        #expect(pins.pins(domain: "#clouds") == ["#clouds:gdrive", "#clouds:gdrive/a", "#clouds:s3/b/c"])
    }

    @Test func hiddenCloudsAreLeftAlone() async throws {
        let v = Data([1, 2])
        try pins.setPinned(true, identifiers: ["box:x"], domain: "box")
        try downloadedSizes.recordSample("gdrive:doc", contentVersion: v, size: 6_557, domain: "gdrive")
        try downloadedSizes.recordSample("box:doc", contentVersion: v, size: 1_024, domain: "box")
        let host = FakeHost(registered: ["gdrive", "s3"])
        _ = await FinderModeSwitch.run(to: true, inputs: inputs, host: host, store: store,
                                       pins: pins, downloadedSizes: downloadedSizes)
        #expect(downloadedSizes.size(of: "gdrive:doc", contentVersion: v, domain: "gdrive") == nil)
        #expect(downloadedSizes.size(of: "box:doc", contentVersion: v, domain: "box") == 1_024)
        try downloadedSizes.recordSample("#clouds:gdrive/doc", contentVersion: v, size: 6_557, domain: "#clouds")
        _ = await FinderModeSwitch.run(to: false, inputs: inputs, host: host, store: store,
                                       pins: pins, downloadedSizes: downloadedSizes)
        #expect(downloadedSizes.size(of: "#clouds:gdrive/doc", contentVersion: v, domain: "#clouds") == nil)
        #expect(pins.pins(domain: "box") == ["box:x"])
        #expect(downloadedSizes.size(of: "box:doc", contentVersion: v, domain: "box") == 1_024)
        #expect(!host.calls.contains { $0.hasSuffix(" box") })
    }

    // MARK: Refusing

    @Test func refusesWhileEditsWaitNamingTheClouds() async {
        let host = FakeHost(registered: ["gdrive", "s3"])
        host.waiting = ["s3": .items(["s3:draft.txt"])]
        let outcome = await FinderModeSwitch.run(to: true, inputs: inputs, host: host, store: store,
                                                 pins: pins, downloadedSizes: downloadedSizes)
        #expect(outcome == .refused(clouds: ["s3"]))
        #expect(host.calls.isEmpty)
        #expect(!store.combine)
    }

    @Test func refusesWhenThePendingSetCantBeRead() async {
        let host = FakeHost(registered: ["gdrive", "s3"])
        host.waiting = ["gdrive": .unknown]
        #expect(await FinderModeSwitch.run(to: true, inputs: inputs, host: host, store: store,
                                           pins: pins, downloadedSizes: downloadedSizes)
            == .refused(clouds: ["gdrive"]))
    }

    @Test func turningOffNamesTheMembersWithEdits() async {
        store.combine = true
        let host = FakeHost(registered: ["#clouds"])
        host.waiting = ["#clouds": .items(["#clouds:s3/a"])]
        #expect(await FinderModeSwitch.run(to: false, inputs: inputs, host: host, store: store,
                                           pins: pins, downloadedSizes: downloadedSizes)
            == .refused(clouds: ["s3"]))
        host.waiting = ["#clouds": .unknown]
        #expect(await FinderModeSwitch.run(to: false, inputs: inputs, host: host, store: store,
                                           pins: pins, downloadedSizes: downloadedSizes)
            == .refused(clouds: ["gdrive", "s3"]))
        #expect(host.registered == ["#clouds"])
    }

    @Test func aFailedAddUndoesWhatWasAddedAndKeepsTheMode() async throws {
        let v = Data([1, 2])
        store.combine = true
        try downloadedSizes.recordSample("gdrive:doc", contentVersion: v, size: 123, domain: "gdrive")
        try downloadedSizes.recordSample("#clouds:gdrive/doc", contentVersion: v, size: 456, domain: "#clouds")
        let host = FakeHost(registered: ["#clouds"])
        host.failAdding = ["s3"]
        let outcome = await FinderModeSwitch.run(to: false, inputs: inputs, host: host, store: store,
                                                 pins: pins, downloadedSizes: downloadedSizes)
        #expect(outcome == .addFailed(domain: "s3"))
        #expect(host.registered == ["#clouds"])
        #expect(store.combine)
        #expect(downloadedSizes.size(of: "gdrive:doc", contentVersion: v, domain: "gdrive") == nil)
        #expect(downloadedSizes.size(of: "#clouds:gdrive/doc", contentVersion: v, domain: "#clouds") == 456)
    }

    @Test func editsThatArriveAfterTheCheckAreKept() async {
        let host = FakeHost(registered: ["gdrive", "s3"])
        let kept = URL(fileURLWithPath: "/tmp/kept")
        host.keptAt = ["gdrive": kept]
        #expect(await FinderModeSwitch.run(to: true, inputs: inputs, host: host, store: store,
                                           pins: pins, downloadedSizes: downloadedSizes)
            == .switched(keptAt: [kept], held: []))
    }

    // MARK: Crashes

    @Test func aCrashBeforeSavingGoesBackToTheOldMode() async throws {
        try pins.setPinned(true, identifiers: ["gdrive:a"], domain: "gdrive")
        // Pins copied and the one location added, mode not saved yet.
        try OneLocationPins.copyIntoOneLocation(members: ["gdrive", "s3"], store: pins)
        let host = FakeHost(registered: ["gdrive", "s3", "#clouds"])
        await reconcile(host)
        #expect(host.registered == ["gdrive", "s3"])
        #expect(pins.pins(domain: "gdrive") == ["gdrive:a"])
        #expect(pins.pins(domain: "#clouds").isEmpty)
    }

    @Test func aCrashAfterSavingFinishesTheSwitch() async throws {
        try pins.setPinned(true, identifiers: ["gdrive:a"], domain: "gdrive")
        try OneLocationPins.copyIntoOneLocation(members: ["gdrive", "s3"], store: pins)
        store.combine = true
        let host = FakeHost(registered: ["gdrive", "s3", "#clouds"])
        await reconcile(host)
        #expect(host.registered == ["#clouds"])
        #expect(pins.pins(domain: "#clouds") == ["#clouds:gdrive/a"])
        #expect(pins.pins(domain: "gdrive").isEmpty)
    }

    @Test func aCrashHalfwayThroughRemovingFinishes() async {
        store.combine = true
        let host = FakeHost(registered: ["s3", "#clouds"])
        await reconcile(host)
        #expect(host.registered == ["#clouds"])
    }

    @Test func aCrashBeforeAddingAddsOnTheNextPass() async {
        store.combine = true
        let host = FakeHost(registered: ["gdrive", "s3"])
        await reconcile(host)
        #expect(host.registered == ["#clouds"])
    }

    @Test func aDomainWithWaitingEditsIsHeldUntilTheyreGone() async {
        store.combine = true
        let host = FakeHost(registered: ["gdrive", "s3", "#clouds"])
        host.waiting = ["s3": .items(["s3:late.txt"])]
        await reconcile(host)
        #expect(host.registered == ["s3", "#clouds"])
        host.waiting = [:]
        await reconcile(host)
        #expect(host.registered == ["#clouds"])
    }

    @Test func offWithNothingRegisteredDoesNothingNew() async {
        let host = FakeHost(registered: ["gdrive", "s3"])
        await reconcile(host)
        #expect(host.calls.isEmpty)
    }

    // MARK: Names

    @Test func theDisplayNameAvoidsATakenOne() {
        #expect(FinderModePlanner.displayName(taken: ["gdrive"]) == "All Clouds")
        #expect(FinderModePlanner.displayName(taken: ["allclouds"]) == "All Clouds 2")
        #expect(FinderModePlanner.displayName(taken: ["All  Clouds", "ALL CLOUDS 2"]) == "All Clouds 3")
    }

    @Test func theSavedModeIsWhatTheAppAndExtensionRead() {
        #expect(store.mode == .separate)
        store.members = ["gdrive"]
        #expect(store.mode == .separate)
        store.combine = true
        #expect(store.mode == .combined(members: ["gdrive"]))
        #expect(FinderModeStore(defaults: nil).mode == .separate)
    }
}
