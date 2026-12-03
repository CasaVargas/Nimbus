import Foundation
import Testing
@testable import Nimbus

@Suite("FinderModePlanner")
struct FinderModePlannerTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func membership(_ remotes: [String], disabled: Set<String> = [], assigned: Set<String> = [])
        -> OneLocationMembership {
        OneLocationMembership.plan(remotes: remotes, disabled: disabled, assigned: assigned,
                                   previousMembers: [], pendingStale: [:], now: now)
    }

    private func plan(combine: Bool, remotes: [String], disabled: Set<String> = [], assigned: Set<String> = [],
                      registered: Set<String>, adds: [String]) -> FinderModePlanner.Plan {
        FinderModePlanner.plan(combine: combine, remotes: remotes, disabled: disabled,
                               membership: membership(remotes, disabled: disabled, assigned: assigned),
                               registered: registered, reconcilerAdds: adds)
    }

    @Test func offLeavesTheReconcilersDomainsUnchanged() {
        let result = plan(combine: false, remotes: ["gdrive", "s3", "box"], disabled: ["box"],
                          registered: ["gdrive"], adds: ["s3"])
        #expect(result.wanted == ["gdrive", "s3"])
        #expect(result.toAdd == ["s3"])
        #expect(result.retiring.isEmpty)
    }

    @Test func onPlansOneLocationForTheMembers() {
        let result = plan(combine: true, remotes: ["gdrive", "s3"], registered: [], adds: ["gdrive", "s3"])
        #expect(result.wanted == ["#clouds"])
        #expect(result.toAdd == ["#clouds"])
        #expect(result.retiring.isEmpty)
    }

    @Test func onRetiresMembersOwnDomains() {
        let result = plan(combine: true, remotes: ["gdrive", "s3"], registered: ["gdrive", "s3", "#clouds"],
                          adds: [])
        #expect(result.toAdd.isEmpty)
        #expect(result.retiring == ["gdrive", "s3"])
    }

    @Test func separateCloudsKeepTheirOwnDomainsWhenOn() {
        let result = plan(combine: true, remotes: ["gdrive", "s3", ".dot", "GDrive"], assigned: ["s3"],
                          registered: ["s3"], adds: [".dot", "GDrive", "gdrive"])
        #expect(result.wanted == ["#clouds", "s3", ".dot", "gdrive"])
        #expect(result.toAdd == [".dot", "gdrive", "#clouds"])
        #expect(result.retiring.isEmpty)
    }

    @Test func hiddenCloudsAreNeitherWhenOn() {
        let result = plan(combine: true, remotes: ["gdrive", "box"], disabled: ["box"],
                          registered: ["#clouds"], adds: [])
        #expect(result.wanted == ["#clouds"])
        #expect(result.retiring.isEmpty)
    }

    @Test func offRetiresTheOneLocation() {
        let result = plan(combine: false, remotes: ["gdrive"], registered: ["#clouds"], adds: ["gdrive"])
        #expect(result.wanted == ["gdrive"])
        #expect(result.toAdd == ["gdrive"])
        #expect(result.retiring == ["#clouds"])
    }
}

@Suite("FileProviderDomainReconciler and the one location")
struct ReconcilerOneLocationTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test func theOneLocationIsNeverStale() {
        let first = FileProviderDomainReconciler.plan(
            remotes: ["gdrive"], registered: ["gdrive", "#clouds"], disabled: [], known: ["gdrive", "#clouds"],
            pendingStale: ["#clouds": .distantPast], addNewRemotesToFinder: true, now: now)
        #expect(first.toRemove.isEmpty)
        #expect(first.confirmedGone.isEmpty)
        #expect(first.nextPendingStale.isEmpty)
        #expect(!first.nextKnown.contains("#clouds"))
        #expect(first.toAdd.isEmpty)
    }

    @Test func finalizedNeverKeepsTheOneLocationAsKnown() {
        let plan = FileProviderDomainReconciler.plan(
            remotes: ["gdrive"], registered: ["gdrive"], disabled: [], known: ["gdrive"],
            pendingStale: [:], addNewRemotesToFinder: true, now: now)
        let saved = FileProviderDomainReconciler.finalized(
            plan: plan, liveKnown: ["gdrive", "#clouds"], previousPendingStale: [:], failedRemovals: [], now: now)
        #expect(saved.known == ["gdrive"])
    }
}
