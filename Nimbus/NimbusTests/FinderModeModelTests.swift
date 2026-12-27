import FileProvider
import Foundation
import Testing
@testable import Nimbus

private struct ListingFailed: Error {}

@MainActor
@Suite("FinderModeModel")
struct FinderModeModelTests {
    let store = FinderModeStore(defaults: UserDefaults(suiteName: "FinderModeModelTests-\(UUID().uuidString)"))

    /// A model whose switch saves `target` when `outcome` is `.switched`.
    private func model(_ outcomes: [FinderModeSwitch.Outcome?], targets: Recorder = Recorder()) -> FinderModeModel {
        var queue = outcomes
        let store = self.store
        return FinderModeModel(store: store) { target in
            targets.values.append(target)
            let next = queue.isEmpty ? .switched(keptAt: [], held: []) : queue.removeFirst()
            guard let next else { throw ListingFailed() }
            if case .switched = next { store.combine = target }
            return next
        }
    }

    @MainActor final class Recorder { var values: [Bool] = [] }

    // MARK: Asking first

    @Test func togglingAsksBeforeSwitching() async {
        let targets = Recorder()
        let model = model([], targets: targets)
        model.request(true)
        #expect(model.confirming == true)
        #expect(targets.values.isEmpty)
        #expect(model.combine == false)

        await model.confirm(true)
        #expect(targets.values == [true])
        #expect(model.combine == true)
        #expect(model.confirming == nil)
        #expect(model.report == nil)
    }

    @Test func askingForTheSavedModeDoesNothing() {
        let model = model([])
        model.request(false)
        #expect(model.confirming == nil)
    }

    @Test func cancellingChangesNothing() {
        let targets = Recorder()
        let model = model([], targets: targets)
        model.request(true)
        model.confirming = nil
        #expect(targets.values.isEmpty)
        #expect(model.combine == false)
    }

    /// The alert clears `confirming` as it closes, before the button's task
    /// runs: confirming must still switch (found in the signed-build check).
    @Test func confirmingAfterTheAlertClosedStillSwitches() async {
        let targets = Recorder()
        let model = model([], targets: targets)
        model.request(true)
        model.confirming = nil
        await model.confirm(true)
        #expect(targets.values == [true])
        #expect(model.combine == true)
    }

    @Test func confirmingTheSavedModeDoesNothing() async {
        let targets = Recorder()
        let model = model([], targets: targets)
        await model.confirm(false)
        #expect(targets.values.isEmpty)
    }

    // MARK: Outcomes

    @Test func refusedNamesTheCloudsAndRetries() async {
        let targets = Recorder()
        let model = model([.refused(clouds: ["Personal", "Work"]), .switched(keptAt: [], held: [])], targets: targets)
        model.request(true)
        await model.confirm(true)
        #expect(model.combine == false)
        let report = try? #require(model.report)
        #expect(report?.canRetry == true)
        #expect(report?.message.contains("Personal") == true)
        #expect(report?.message.contains("Work") == true)

        await model.retry()
        #expect(targets.values == [true, true])
        #expect(model.combine == true)
        #expect(model.report == nil)
    }

    @Test func listingFailureChangesNothingAndRetries() async {
        let model = model([nil])
        model.request(true)
        await model.confirm(true)
        #expect(model.combine == false)
        #expect(model.report?.canRetry == true)
    }

    @Test func turningOffKeepsTheTarget() async {
        store.combine = true
        let targets = Recorder()
        let model = model([.unavailable], targets: targets)
        model.request(false)
        await model.confirm(false)
        #expect(model.combine == true)
        await model.retry()
        #expect(targets.values == [false, false])
        #expect(model.combine == false)
    }

    @Test func addFailedNamesTheOneLocation() {
        let report = FinderModeModel.report(for: .addFailed(domain: OneLocation.domain), turningOn: true)
        #expect(report?.message.contains("All Clouds") == true)
        #expect(report?.message.contains(OneLocation.domain) == false)
        #expect(report?.canRetry == true)
    }

    @Test func aCleanSwitchSaysNothing() {
        #expect(FinderModeModel.report(for: .switched(keptAt: [], held: []), turningOn: true) == nil)
    }

    @Test func keptEditsSayWhere() {
        let url = URL(fileURLWithPath: "/tmp/Recovered Files", isDirectory: true)
        let report = FinderModeModel.report(for: .switched(keptAt: [url], held: []), turningOn: false)
        #expect(report?.message.contains("/tmp/Recovered Files") == true)
        #expect(report?.keptAt == [url])
        #expect(report?.canRetry == false)
    }

    @Test func heldLocationsAreNamed() {
        let report = FinderModeModel.report(for: .switched(keptAt: [], held: [OneLocation.domain]), turningOn: false)
        #expect(report?.message.contains("All Clouds") == true)
    }

    // MARK: Drives

    @Test func disabledOnlyWhileADriveIsChosen() {
        #expect(FinderModeModel.disabledReason(driveName: nil) == nil)
        #expect(FinderModeModel.disabledReason(driveName: "Archive")?.contains("Archive") == true)
    }

    @Test func refreshReadsTheSavedMode() {
        let model = model([])
        store.combine = true
        model.refresh()
        #expect(model.combine == true)
    }
}

/// Show in Finder for a cloud while the one location is on.
@Suite("One location: Show in Finder")
struct OneLocationShowTests {
    @Test func offNothingJoins() {
        #expect(!FinderModeSwitch.joinsOneLocation("gdrive", combine: false, members: [], assigned: []))
    }

    @Test func aPlainCloudJoins() {
        #expect(FinderModeSwitch.joinsOneLocation("gdrive", combine: true, members: ["s3"], assigned: []))
        #expect(FinderModeSwitch.joinsOneLocation("s3", combine: true, members: ["s3"], assigned: []))
    }

    @Test func separateCloudsKeepTheirOwnLocation() {
        #expect(!FinderModeSwitch.joinsOneLocation("gdrive", combine: true, members: [], assigned: ["gdrive"]))
        #expect(!FinderModeSwitch.joinsOneLocation(".hidden", combine: true, members: [], assigned: []))
        // The member keeps the folder name; the newcomer differing in capitals stays separate.
        #expect(!FinderModeSwitch.joinsOneLocation("Work", combine: true, members: ["work"], assigned: []))
    }

    @Test func hidingWaitsForItsOwnEdits() {
        let mine: FinderModeSwitch.Waiting = .items([OneLocation.identifier(remote: "gdrive", path: "a.txt")])
        let theirs: FinderModeSwitch.Waiting = .items([OneLocation.identifier(remote: "s3", path: "b.txt")])
        #expect(FinderModeSwitch.editsWaiting(in: "gdrive", oneLocation: mine))
        #expect(!FinderModeSwitch.editsWaiting(in: "gdrive", oneLocation: theirs))
        #expect(!FinderModeSwitch.editsWaiting(in: "gdrive", oneLocation: .none))
        #expect(FinderModeSwitch.editsWaiting(in: "gdrive", oneLocation: .unknown))
    }

    /// A new file has the system's identifier until its upload finishes, so
    /// it could be any member's, whatever else is waiting.
    @Test func aNewFileHoldsEveryMember() {
        let waiting: FinderModeSwitch.Waiting = .items([
            "__fp/fs/docID(42)", OneLocation.identifier(remote: "s3", path: "b.txt"),
        ])
        #expect(FinderModeSwitch.editsWaiting(in: "gdrive", oneLocation: waiting))
        #expect(FinderModeSwitch.cloudsWithWaitingEdits(
            retiring: [OneLocation.domain], waiting: [OneLocation.domain: waiting], members: ["box", "gdrive"]
        ) == ["box", "gdrive", "s3"])
    }
}

private final class FailingEnumerator: NSObject, NSFileProviderEnumerator {
    func invalidate() {}
    func enumerateItems(for observer: any NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
    }
}

@Suite("Finder enumeration")
struct FinderEnumerationTests {
    @Test @MainActor func aFailedPageIsNotAnEmptyOne() async {
        let page = await FileProviderBridge().enumeratePage(
            enumerator: FailingEnumerator(), startingAt: NSFileProviderPage(rawValue: Data()))
        #expect(page.entries.isEmpty && page.nextPage == nil)
        #expect(page.error != nil)
    }
}

/// macOS returns a "kept" URL even when nothing was kept.
@Suite("One location: kept edits")
struct OneLocationKeptEditsTests {
    let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("KeptEdits-\(UUID().uuidString)", isDirectory: true)

    @Test func noURLOrNoFolderIsNothingKept() {
        #expect(FinderModeSwitch.keptEdits(at: nil) == nil)
        #expect(FinderModeSwitch.keptEdits(at: base.appendingPathComponent("missing")) == nil)
    }

    @Test func anEmptyFolderIsNothingKept() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        #expect(FinderModeSwitch.keptEdits(at: base) == nil)
    }

    @Test func aFolderWithAnEditIsReported() throws {
        let folder = base.appendingPathComponent("Nimbus-GoogleDrive (kept)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("edit".utf8).write(to: folder.appendingPathComponent("a.txt"))
        #expect(FinderModeSwitch.keptEdits(at: folder) == folder)
    }
}
