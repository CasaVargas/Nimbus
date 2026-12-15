import Testing
import Foundation
@testable import Nimbus

@Suite("OpenFolderSchedule")
struct OpenFolderScheduleTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    private let a = OpenFolder(remote: "s3", container: "s3:a")
    private let b = OpenFolder(remote: "s3", container: "s3:b")
    private let other = OpenFolder(remote: "nas", container: "nas:x")

    @Test func newFolderIsRequestedAtOnce() {
        var schedule = OpenFolderSchedule()
        #expect(schedule.requests(for: [a], now: t0) == [.init(remote: "s3", containers: ["s3:a"], isNew: true)])
    }

    @Test func openFolderRepeatsAfterTheInterval() {
        var schedule = OpenFolderSchedule()
        _ = schedule.requests(for: [a], now: t0)
        #expect(schedule.requests(for: [a], now: at(19)).isEmpty)
        #expect(schedule.requests(for: [a], now: at(20)) == [.init(remote: "s3", containers: ["s3:a"], isNew: false)])
    }

    /// A later request replaces an unread one, so it must name every open folder.
    @Test func requestNamesAllOpenFoldersOfTheCloud() {
        var schedule = OpenFolderSchedule()
        _ = schedule.requests(for: [a], now: t0)
        #expect(schedule.requests(for: [a, b], now: at(5))
                == [.init(remote: "s3", containers: ["s3:a", "s3:b"], isNew: true)])
    }

    @Test func cloudsAreRequestedSeparately() {
        var schedule = OpenFolderSchedule()
        #expect(schedule.requests(for: [a, other], now: t0).map(\.remote) == ["nas", "s3"])
    }

    @Test func reopenedFolderIsNewAgain() {
        var schedule = OpenFolderSchedule()
        _ = schedule.requests(for: [a], now: t0)
        #expect(schedule.requests(for: [], now: at(2)).isEmpty)
        #expect(schedule.requests(for: [a], now: at(4)).first?.isNew == true)
    }
}
