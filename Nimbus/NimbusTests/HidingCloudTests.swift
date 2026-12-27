import Foundation
import Testing
@testable import Nimbus

@MainActor
private final class FakeHidingHost: CloudHidingHost {
    var waiting: [String: FinderModeSwitch.Waiting] = [:]
    var keptAt: URL?
    struct Removal: Equatable {
        var name: String
        var lettingGo: Bool
    }
    var removals: [Removal] = []
    var failRemoving = false

    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting { waiting[key] ?? .none }

    func removeDomain(identifier: String, lettingGo: Bool) async throws -> URL? {
        if failRemoving { throw CocoaError(.fileWriteUnknown) }
        removals.append(Removal(name: identifier, lettingGo: lettingGo))
        return keptAt
    }
}

@MainActor
@Suite("HidingCloud")
struct HidingCloudTests {
    private let edits: FinderModeSwitch.Waiting = .items(["gdrive:notes.txt"])

    @Test func noEditsRemovesTheDomainAsBefore() async throws {
        let host = FakeHidingHost()
        let outcome = try await HidingCloud.remove("gdrive", lettingGo: false, keepingEdits: false, host: host)
        #expect(outcome == .removed(keptAt: nil))
        #expect(host.removals == [.init(name: "gdrive", lettingGo: false)])
    }

    @Test func editsWaitingAsksAndRemovesNothing() async throws {
        let host = FakeHidingHost()
        host.waiting["gdrive"] = edits
        let outcome = try await HidingCloud.remove("gdrive", lettingGo: false, keepingEdits: false, host: host)
        #expect(outcome == .editsWaiting)
        #expect(host.removals.isEmpty)
    }

    @Test func unreadablePendingSetCountsAsEdits() async throws {
        let host = FakeHidingHost()
        host.waiting["gdrive"] = .unknown
        #expect(await HidingCloud.cloudsWithEdits(["gdrive"], host: host) == ["gdrive"])
        let outcome = try await HidingCloud.remove("gdrive", lettingGo: false, keepingEdits: false, host: host)
        #expect(outcome == .editsWaiting)
    }

    /// The drive is gone, so its pending set may never be readable.
    @Test func lettingGoOfADriveSkipsTheCheck() async throws {
        let host = FakeHidingHost()
        host.waiting["gdrive"] = .unknown
        let outcome = try await HidingCloud.remove("gdrive", lettingGo: true, keepingEdits: false, host: host)
        #expect(outcome == .removed(keptAt: nil))
    }

    @Test func keepingRemovesWithTheKeepModeAndReturnsTheFolder() async throws {
        let host = FakeHidingHost()
        host.waiting["gdrive"] = edits
        let folder = URL(fileURLWithPath: "/tmp/kept-gdrive")
        host.keptAt = folder
        let outcome = try await HidingCloud.remove("gdrive", lettingGo: true, keepingEdits: true, host: host)
        #expect(outcome == .removed(keptAt: folder))
        #expect(host.removals == [.init(name: "gdrive", lettingGo: true)])
    }

    @Test func editsThatArriveAfterTheCheckAreKeptAndShown() async throws {
        // Nothing waiting when checked, but macOS kept edits during the removal.
        let host = FakeHidingHost()
        let folder = URL(fileURLWithPath: "/tmp/kept-late")
        host.keptAt = folder
        let outcome = try await HidingCloud.remove("gdrive", lettingGo: false, keepingEdits: false, host: host)
        #expect(outcome == .removed(keptAt: folder))
    }

    @Test func onlyCloudsWithEditsAreAskedAbout() async {
        let host = FakeHidingHost()
        host.waiting["s3"] = edits
        host.waiting["box"] = .items(["box:a"])
        let asked = await HidingCloud.cloudsWithEdits(["gdrive", "s3", "box"], host: host)
        #expect(asked == ["s3", "box"])
        #expect(await HidingCloud.cloudsWithEdits(["gdrive"], host: host).isEmpty)
    }

    @Test func aFailedRemovalIsThrown() async {
        let host = FakeHidingHost()
        host.failRemoving = true
        await #expect(throws: CocoaError.self) {
            _ = try await HidingCloud.remove("gdrive", lettingGo: false, keepingEdits: false, host: host)
        }
    }
}
