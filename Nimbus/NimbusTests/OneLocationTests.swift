import Foundation
import Testing
@testable import Nimbus

@Suite("OneLocation identity")
struct OneLocationIdentityTests {
    @Test func identifiersAreUnderTheMembersFolder() {
        #expect(OneLocation.identifier(remote: "gdrive") == "#clouds:gdrive")
        #expect(OneLocation.identifier(remote: "gdrive", path: "a/b.txt") == "#clouds:gdrive/a/b.txt")
    }

    @Test func memberIsReadBack() {
        #expect(OneLocation.member(of: "#clouds:gdrive")! == ("gdrive", ""))
        #expect(OneLocation.member(of: "#clouds:my cloud/a/b")! == ("my cloud", "a/b"))
        #expect(OneLocation.member(of: PinPolicy.rootKey) == nil)
        #expect(OneLocation.member(of: "gdrive:a") == nil)
        #expect(OneLocation.member(of: "#clouds:") == nil)
        #expect(OneLocation.member(of: "#clouds:/a") == nil)
    }
}

@Suite("OneLocationMembership")
struct OneLocationMembershipTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func plan(
        _ remotes: [String],
        disabled: Set<String> = [],
        assigned: Set<String> = [],
        previous: Set<String> = [],
        pending: [String: Date] = [:],
        at time: Date? = nil
    ) -> OneLocationMembership {
        OneLocationMembership.plan(
            remotes: remotes, disabled: disabled, assigned: assigned,
            previousMembers: previous, pendingStale: pending, now: time ?? now
        )
    }

    @Test func shownCloudsAreMembers() {
        let result = plan(["s3", "gdrive"])
        #expect(result.members == ["gdrive", "s3"])
        #expect(result.separate.isEmpty)
        #expect(result.leaving.isEmpty)
    }

    @Test func hiddenCloudsAreNeither() {
        let result = plan(["gdrive", "s3"], disabled: ["s3"])
        #expect(result.members == ["gdrive"])
        #expect(result.separate.isEmpty)
    }

    @Test func cloudsOnADriveStaySeparate() {
        let result = plan(["gdrive", "s3"], assigned: ["s3"])
        #expect(result.members == ["gdrive"])
        #expect(result.separate == ["s3"])
    }

    @Test func dotNamesStaySeparate() {
        let result = plan(["gdrive", ".hidden"])
        #expect(result.members == ["gdrive"])
        #expect(result.separate == [".hidden"])
    }

    @Test func namesDifferingOnlyInCapitalsKeepTheFirstSorted() {
        let result = plan(["docs", "Docs", "DOCS", "s3"])
        #expect(result.members == ["DOCS", "s3"])
        #expect(result.separate == ["Docs", "docs"])
    }

    @Test func anExistingMemberKeepsItsFolderWhenAClashingCloudIsAdded() {
        let result = plan(["docs", "Docs"], previous: ["docs"])
        #expect(result.members == ["docs"])
        #expect(result.separate == ["Docs"])
    }

    @Test func aBrieflyMissingMemberStays() {
        let first = plan(["s3"], previous: ["gdrive", "s3"])
        #expect(first.members == ["gdrive", "s3"])
        #expect(first.leaving == ["gdrive"])
        #expect(first.nextPendingStale == ["gdrive": now])

        let back = plan(["gdrive", "s3"], previous: Set(first.members), pending: first.nextPendingStale,
                        at: now.addingTimeInterval(30))
        #expect(back.members == ["gdrive", "s3"])
        #expect(back.leaving.isEmpty)
        #expect(back.nextPendingStale.isEmpty)
    }

    @Test func aMemberMissingForTheIntervalLeaves() {
        let interval = FileProviderDomainReconciler.staleConfirmationInterval
        let still = plan(["s3"], previous: ["gdrive", "s3"], pending: ["gdrive": now],
                         at: now.addingTimeInterval(interval - 1))
        #expect(still.members == ["gdrive", "s3"])
        #expect(still.nextPendingStale == ["gdrive": now])

        let gone = plan(["s3"], previous: ["gdrive", "s3"], pending: ["gdrive": now],
                        at: now.addingTimeInterval(interval))
        #expect(gone.members == ["s3"])
        #expect(gone.leaving.isEmpty)
        #expect(gone.nextPendingStale.isEmpty)
    }

    @Test func aMissingCloudThatWasntAMemberIsntWaitedFor() {
        let result = plan(["s3"], previous: ["s3"])
        #expect(result.members == ["s3"])
        #expect(result.nextPendingStale.isEmpty)
    }

    @Test func turningShowInFinderOffTakesEffectAtOnce() {
        let result = plan(["gdrive", "s3"], disabled: ["gdrive"], previous: ["gdrive", "s3"])
        #expect(result.members == ["s3"])
        #expect(result.leaving.isEmpty)
    }

    @Test func anEmptyListKeepsEveryMemberForNow() {
        let result = plan([], previous: ["gdrive", "s3"])
        #expect(result.members == ["gdrive", "s3"])
        #expect(result.leaving == ["gdrive", "s3"])
    }
}

@Suite("OneLocationPins")
struct OneLocationPinsTests {
    let root = PinPolicy.rootKey
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("OneLocationPinsTests-\(UUID().uuidString)", isDirectory: true)

    @Test func joiningMapsRootAndPaths() {
        let pins: Set<String> = [root, "gdrive:Photos", "gdrive:a/b.txt", "s3:stray"]
        #expect(OneLocationPins.joining(pins, remote: "gdrive")
            == ["#clouds:gdrive", "#clouds:gdrive/Photos", "#clouds:gdrive/a/b.txt"])
    }

    @Test func leavingMapsBackAndTakesTheTopLevelAsEachRoot() {
        let pins: Set<String> = ["#clouds:gdrive", "#clouds:gdrive/Photos", "#clouds:s3/x"]
        #expect(OneLocationPins.leaving(pins, remote: "gdrive") == [root, "gdrive:Photos"])
        #expect(OneLocationPins.leaving(pins, remote: "s3") == ["s3:x"])
        #expect(OneLocationPins.leaving([root], remote: "s3") == [root])
        #expect(OneLocationPins.leaving([root], remote: "gdrive") == [root])
    }

    @Test func aMemberNamedLikeTheStartOfAnotherIsntMixedUp() {
        let pins: Set<String> = ["#clouds:g/a", "#clouds:gdrive/b"]
        #expect(OneLocationPins.leaving(pins, remote: "g") == ["g:a"])
        #expect(OneLocationPins.joining(["gdrive:b"], remote: "g").isEmpty)
    }

    @Test func pinsSurviveASwitchAndBack() throws {
        let store = PinStore(directory: directory)
        try store.setPinned(true, identifiers: [root, "gdrive:Photos/2026"], domain: "gdrive")
        try store.setPinned(true, identifiers: ["s3:bucket/a.txt"], domain: "s3")
        let before = (store.pins(domain: "gdrive"), store.pins(domain: "s3"))

        try OneLocationPins.copyIntoOneLocation(members: ["gdrive", "s3"], store: store)
        #expect(store.pins(domain: OneLocation.domain)
            == ["#clouds:gdrive", "#clouds:gdrive/Photos/2026", "#clouds:s3/bucket/a.txt"])

        // The switch removes the old files once the old domains are gone.
        store.removeAll(domain: "gdrive")
        store.removeAll(domain: "s3")

        try OneLocationPins.copyOutOfOneLocation(members: ["gdrive", "s3"], store: store)
        #expect(store.pins(domain: "gdrive") == before.0)
        #expect(store.pins(domain: "s3") == before.1)
    }

    @Test func hiddenCloudsPinsStayPut() throws {
        let store = PinStore(directory: directory)
        try store.setPinned(true, identifiers: ["gdrive:a"], domain: "gdrive")
        try store.setPinned(true, identifiers: [root, "hidden:b"], domain: "hidden")

        try OneLocationPins.copyIntoOneLocation(members: ["gdrive"], store: store)
        #expect(store.pins(domain: OneLocation.domain) == ["#clouds:gdrive/a"])

        try store.setPinned(true, identifiers: [root], domain: OneLocation.domain)
        try OneLocationPins.copyOutOfOneLocation(members: ["gdrive"], store: store)
        #expect(store.pins(domain: "hidden") == [root, "hidden:b"])
        #expect(store.pins(domain: "gdrive") == [root, "gdrive:a"])
    }

    @Test func copyingTwiceIsHarmless() throws {
        let store = PinStore(directory: directory)
        try store.setPinned(true, identifiers: ["gdrive:a"], domain: "gdrive")
        try store.setPinned(true, identifiers: ["#clouds:s3/kept"], domain: OneLocation.domain)

        try OneLocationPins.copyIntoOneLocation(members: ["gdrive"], store: store)
        let once = store.pins(domain: OneLocation.domain)
        try OneLocationPins.copyIntoOneLocation(members: ["gdrive"], store: store)
        #expect(store.pins(domain: OneLocation.domain) == once)
        #expect(once == ["#clouds:gdrive/a", "#clouds:s3/kept"])

        try OneLocationPins.copyOutOfOneLocation(members: ["gdrive"], store: store)
        try OneLocationPins.copyOutOfOneLocation(members: ["gdrive"], store: store)
        #expect(store.pins(domain: "gdrive") == ["gdrive:a"])
    }
}
