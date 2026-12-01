import Foundation
import Testing
import RcloneKit
@testable import Nimbus

@Suite("CloudTopology")
struct CloudTopologyTests {
    private func remote(_ name: String, type: String = "drive", config: [String: String] = [:]) -> Remote {
        Remote(name: name, type: type, config: config)
    }

    // MARK: - upstreamTargets

    @Test func upstreamTargetsExtractsCombineAndUnionUpstreams() {
        let combine = remote("clouds", type: "combine", config: [
            "upstreams": "docs=gdrive:a=b photos=s3:bucket malformed"
        ])
        #expect(CloudTopology.upstreamTargets(of: combine) == ["gdrive:a=b", "s3:bucket"])

        let union = remote("merged", type: "union", config: [
            "upstreams": "a: b:sub c:path:ro"
        ])
        #expect(CloudTopology.upstreamTargets(of: union) == ["a:", "b:sub", "c:path:ro"])

        #expect(CloudTopology.upstreamTargets(of: remote("gdrive", type: "drive")).isEmpty)
        #expect(CloudTopology.upstreamTargets(of: remote("empty", type: "combine")).isEmpty)
    }

    @Test func plainRemoteNameRejectsInlineOptions() {
        #expect(CloudTopology.plainRemoteName(ofTarget: "gdrive:Docs") == "gdrive")
        #expect(CloudTopology.plainRemoteName(ofTarget: "gdrive,shared_with_me:") == nil)
        #expect(CloudTopology.plainRemoteName(ofTarget: "/local") == nil)
    }

    // MARK: - isCombineRoot

    @Test func isCombineRootFollowsEmptyPathWrappersAndStopsOnSubpathsOrCycles() {
        let gdrive = remote("gdrive")
        let clouds = remote("clouds", type: "combine", config: ["upstreams": "g=gdrive:"])
        let rootAlias = remote("all", type: "alias", config: ["remote": "clouds:"])
        let slashAlias = remote("allSlash", type: "alias", config: ["remote": "clouds:/"])
        let nestedCrypt = remote("secAll", type: "crypt", config: ["remote": "all:"])
        let subAlias = remote("onlyDrive", type: "alias", config: ["remote": "clouds:gdrive"])
        let loopA = remote("loopA", type: "alias", config: ["remote": "loopB:"])
        let loopB = remote("loopB", type: "alias", config: ["remote": "loopA:"])
        let all = [gdrive, clouds, rootAlias, slashAlias, nestedCrypt, subAlias, loopA, loopB]

        #expect(CloudTopology.isCombineRoot(clouds, in: all))
        #expect(CloudTopology.isCombineRoot(rootAlias, in: all))
        #expect(CloudTopology.isCombineRoot(slashAlias, in: all))
        #expect(CloudTopology.isCombineRoot(nestedCrypt, in: all))
        #expect(!CloudTopology.isCombineRoot(subAlias, in: all))
        #expect(!CloudTopology.isCombineRoot(gdrive, in: all))
        #expect(!CloudTopology.isCombineRoot(loopA, in: all))
    }

    // MARK: - reachesMultiUpstream

    @Test func reachesMultiUpstreamDetectsCombinesUnionsSubpathWrappersChainsAndCycles() {
        let gdrive = remote("gdrive")
        let s3 = remote("s3", type: "s3")
        let plainVault = remote("plainVault", type: "crypt", config: ["remote": "gdrive:Vault"])
        let plainAlias = remote("plainAlias", type: "alias", config: ["remote": "plainVault:Sub"])
        let localAlias = remote("localAlias", type: "alias", config: ["remote": "/Users/me/Docs"])
        let clouds = remote("clouds", type: "combine", config: ["upstreams": "g=gdrive: s=s3:"])
        let merged = remote("merged", type: "union", config: ["upstreams": "gdrive: s3:"])
        let aliasToRoot = remote("aliasRoot", type: "alias", config: ["remote": "clouds:"])
        let aliasToSub = remote("aliasSub", type: "alias", config: ["remote": "clouds:gdrive/Docs"])
        let cryptOverCombine = remote("cryptCombine", type: "crypt", config: ["remote": "clouds:gdrive/Vault"])
        let chainToUnion = remote("chainUnion", type: "chunker", config: ["remote": "aliasUnion:sub"])
        let aliasUnion = remote("aliasUnion", type: "alias", config: ["remote": "merged:"])
        let loopA = remote("loopA", type: "alias", config: ["remote": "loopB:"])
        let loopB = remote("loopB", type: "alias", config: ["remote": "loopA:"])
        let all = [
            gdrive, s3, plainVault, plainAlias, localAlias,
            clouds, merged, aliasToRoot, aliasToSub, cryptOverCombine,
            chainToUnion, aliasUnion, loopA, loopB,
        ]

        #expect(CloudTopology.reachesMultiUpstream(clouds, in: all))
        #expect(CloudTopology.reachesMultiUpstream(merged, in: all))
        #expect(CloudTopology.reachesMultiUpstream(aliasToRoot, in: all))
        #expect(CloudTopology.reachesMultiUpstream(aliasToSub, in: all))
        #expect(CloudTopology.reachesMultiUpstream(cryptOverCombine, in: all))
        #expect(CloudTopology.reachesMultiUpstream(aliasUnion, in: all))
        #expect(CloudTopology.reachesMultiUpstream(chainToUnion, in: all))

        #expect(!CloudTopology.reachesMultiUpstream(gdrive, in: all))
        #expect(!CloudTopology.reachesMultiUpstream(plainVault, in: all))
        #expect(!CloudTopology.reachesMultiUpstream(plainAlias, in: all))
        #expect(!CloudTopology.reachesMultiUpstream(localAlias, in: all))
        #expect(!CloudTopology.reachesMultiUpstream(loopA, in: all))
    }

    // MARK: - storageRoots

    @Test func storageRootsResolvesWrappersCombinesDeduplicatesAndHandlesCycles() {
        let gdrive = remote("gdrive")
        let s3 = remote("s3", type: "s3")
        let b2 = remote("b2", type: "b2")
        let alias = remote("work", type: "alias", config: ["remote": "gdrive:Work"])
        let alias2 = remote("work2", type: "alias", config: ["remote": "work:Sub"])
        let vault = remote("vault", type: "crypt", config: ["remote": "gdrive:Vault"])
        let plainCombine = remote("three", type: "combine", config: ["upstreams": "g=gdrive: s=s3: b=b2:"])
        let dedupCombine = remote("dedup", type: "combine", config: ["upstreams": "v=vault: w=work:"])
        let nestedCombine = remote("nested", type: "combine", config: ["upstreams": "t=three: w=work:"])
        let withLocal = remote("withLocal", type: "combine", config: ["upstreams": "g=gdrive: d=/Users/me/Docs"])
        let withMissing = remote("withMissing", type: "combine", config: ["upstreams": "g=gdrive: x=ghost:"])
        let loopA = remote("loopA", type: "alias", config: ["remote": "loopB:"])
        let loopB = remote("loopB", type: "alias", config: ["remote": "loopA:"])
        let all = [gdrive, s3, b2, alias, alias2, vault, plainCombine, dedupCombine,
                   nestedCombine, withLocal, withMissing, loopA, loopB]

        #expect(CloudTopology.storageRoots(of: gdrive, in: all) == .init(clouds: ["gdrive"], hasOtherStorage: false))
        #expect(CloudTopology.storageRoots(of: plainCombine, in: all) == .init(clouds: ["gdrive", "s3", "b2"], hasOtherStorage: false))
        #expect(CloudTopology.storageRoots(of: alias, in: all) == .init(clouds: ["gdrive"], hasOtherStorage: false))
        #expect(CloudTopology.storageRoots(of: alias2, in: all) == .init(clouds: ["gdrive"], hasOtherStorage: false))
        #expect(CloudTopology.storageRoots(of: vault, in: all) == .init(clouds: ["gdrive"], hasOtherStorage: false))
        #expect(CloudTopology.storageRoots(of: dedupCombine, in: all) == .init(clouds: ["gdrive"], hasOtherStorage: false))
        #expect(CloudTopology.storageRoots(of: nestedCombine, in: all) == .init(clouds: ["gdrive", "s3", "b2"], hasOtherStorage: false))
        #expect(CloudTopology.storageRoots(of: withLocal, in: all) == .init(clouds: ["gdrive"], hasOtherStorage: true))
        #expect(CloudTopology.storageRoots(of: withMissing, in: all) == .init(clouds: ["gdrive"], hasOtherStorage: true))
        #expect(CloudTopology.storageRoots(of: loopA, in: all) == .init(clouds: [], hasOtherStorage: true))
    }

    // MARK: - countsTowardTotals

    @Test func countsTowardTotalsExcludesDoubleCountedRemotes() {
        let gdrive = remote("gdrive")
        let combine = remote("clouds", type: "combine", config: ["upstreams": "g=gdrive:"])
        let union = remote("merged", type: "union", config: ["upstreams": "gdrive:"])
        let cloudAlias = remote("work", type: "alias", config: ["remote": "gdrive:Work"])
        let localAlias = remote("desk", type: "alias", config: ["remote": "/Users/me/Desktop"])
        let vault = remote("vault", type: "crypt", config: ["remote": "gdrive:Vault"])
        let emptyWrapper = remote("broken", type: "alias", config: [:])
        let all = [gdrive, combine, union, cloudAlias, localAlias, vault, emptyWrapper]

        #expect(CloudTopology.countsTowardTotals(gdrive, in: all))
        #expect(!CloudTopology.countsTowardTotals(combine, in: all))
        #expect(!CloudTopology.countsTowardTotals(union, in: all))
        #expect(!CloudTopology.countsTowardTotals(cloudAlias, in: all))
        #expect(CloudTopology.countsTowardTotals(localAlias, in: all))
        #expect(!CloudTopology.countsTowardTotals(vault, in: all))
        #expect(CloudTopology.countsTowardTotals(emptyWrapper, in: all))
    }

    @Test func countsTowardTotalsExcludesWrappersOverMixedCombinesAndUnions() {
        let gdrive = remote("gdrive")
        let mixedUnion = remote("mixed", type: "union", config: ["upstreams": "gdrive: /Users/me/Local"])
        let unionAlias = remote("mixedAlias", type: "alias", config: ["remote": "mixed:Sub"])
        let unionCrypt = remote("mixedVault", type: "crypt", config: ["remote": "mixed:Vault"])
        let brokenCombine = remote("clouds", type: "combine", config: ["upstreams": "g=gdrive: f=missing:"])
        let combineSubAlias = remote("myDrive", type: "alias", config: ["remote": "clouds:gdrive"])
        let missingAlias = remote("dangling", type: "alias", config: ["remote": "ghost:Docs"])
        let localAlias = remote("desk", type: "alias", config: ["remote": "/Users/me/Desktop"])
        let all = [gdrive, mixedUnion, unionAlias, unionCrypt, brokenCombine, combineSubAlias, missingAlias, localAlias]

        #expect(!CloudTopology.countsTowardTotals(unionAlias, in: all))
        #expect(!CloudTopology.countsTowardTotals(unionCrypt, in: all))
        #expect(!CloudTopology.countsTowardTotals(combineSubAlias, in: all))
        #expect(CloudTopology.countsTowardTotals(missingAlias, in: all))
        #expect(CloudTopology.countsTowardTotals(localAlias, in: all))
    }

    // MARK: - combinedQuota

    @Test func combinedQuotaSumsMembersAndFormatsCloudsText() {
        let tax = remote("tax", type: "sharefile")
        let gdrive = remote("gdrive")
        let nimbus = remote("nimbus-mg", type: "s3")
        let files = remote("files", type: "sftp")
        let clouds = remote("clouds", type: "combine", config: [
            "upstreams": "tax=tax: gdrive=gdrive: nimbus-mg=nimbus-mg: files=files:"
        ])
        let all = [tax, gdrive, nimbus, files, clouds]

        // Real-world mix: one without about, one with used+total, two used-only.
        let mixed = CloudTopology.combinedQuota(of: clouds, in: all, quotas: [
            "gdrive": StorageQuota(used: 100, total: 500),
            "nimbus-mg": StorageQuota(used: 200, total: nil),
            "files": StorageQuota(used: 50, total: nil),
        ], status: .connected)
        #expect(mixed == .init(quota: StorageQuota(used: 350, total: nil), reporting: 3, members: 4, hasOtherStorage: false))
        #expect(mixed?.cloudsText == "3 of 4 clouds")

        // All four report finite totals -> sums both.
        let complete = CloudTopology.combinedQuota(of: clouds, in: all, quotas: [
            "tax": StorageQuota(used: 10, total: 100),
            "gdrive": StorageQuota(used: 100, total: 500),
            "nimbus-mg": StorageQuota(used: 200, total: 1_000),
            "files": StorageQuota(used: 50, total: 400),
        ], status: .connected)
        #expect(complete == .init(quota: StorageQuota(used: 360, total: 2_000), reporting: 4, members: 4, hasOtherStorage: false))
        #expect(complete?.cloudsText == "4 clouds")

        // One pooled total drops the summed total.
        let pooled = CloudTopology.combinedQuota(of: clouds, in: all, quotas: [
            "tax": StorageQuota(used: 10, total: 100),
            "gdrive": StorageQuota(used: 100, total: StorageTotals.pooledLimitBytes),
            "nimbus-mg": StorageQuota(used: 200, total: 1_000),
            "files": StorageQuota(used: 50, total: 400),
        ], status: .connected)
        #expect(pooled == .init(quota: StorageQuota(used: 360, total: nil), reporting: 4, members: 4, hasOtherStorage: false))

        // A member with total == 0 or nil used drops the summed total.
        let zeroTotal = CloudTopology.combinedQuota(of: clouds, in: all, quotas: [
            "tax": StorageQuota(used: 10, total: 0),
            "gdrive": StorageQuota(used: 100, total: 500),
            "nimbus-mg": StorageQuota(used: 200, total: 1_000),
            "files": StorageQuota(used: 50, total: 400),
        ], status: .connected)
        #expect(zeroTotal?.quota == StorageQuota(used: 360, total: nil))

        let nilUsed = CloudTopology.combinedQuota(of: clouds, in: all, quotas: [
            "tax": StorageQuota(used: nil, total: 100),
            "gdrive": StorageQuota(used: 100, total: 500),
            "nimbus-mg": StorageQuota(used: 200, total: 1_000),
            "files": StorageQuota(used: 50, total: 400),
        ], status: .connected)
        #expect(nilUsed?.quota == StorageQuota(used: 350, total: nil))

        // None report -> nil quota.
        let none = CloudTopology.combinedQuota(of: clouds, in: all, quotas: [:], status: .connected)
        #expect(none == .init(quota: nil, reporting: 0, members: 4, hasOtherStorage: false))
        #expect(none?.cloudsText == "0 of 4 clouds")

        // Non-multi remote -> nil.
        #expect(CloudTopology.combinedQuota(of: gdrive, in: all, quotas: [:], status: .connected) == nil)
    }

    @Test func combinedQuotaSingularizesOneCloudAndSumsLocalFolderAliases() {
        let gdrive = remote("gdrive")
        let single = remote("one", type: "combine", config: ["upstreams": "g=gdrive:"])
        let singleAll = [gdrive, single]
        #expect(
            CloudTopology.combinedQuota(of: single, in: singleAll, quotas: ["gdrive": StorageQuota(used: 10, total: 50)], status: .connected)?.cloudsText
                == "1 cloud"
        )
        #expect(
            CloudTopology.combinedQuota(of: single, in: singleAll, quotas: [:], status: .connected)?.cloudsText
                == "0 of 1 cloud"
        )

        // Combine over two aliases to local folders sums their quotas.
        let desk = remote("desk", type: "alias", config: ["remote": "/Users/me/Desktop"])
        let docs = remote("docs", type: "alias", config: ["remote": "/Users/me/Documents"])
        let localCombine = remote("mac", type: "combine", config: ["upstreams": "desk=desk: docs=docs:"])
        let localAll = [desk, docs, localCombine]
        let combined = CloudTopology.combinedQuota(of: localCombine, in: localAll, quotas: [
            "desk": StorageQuota(used: 30, total: 100),
            "docs": StorageQuota(used: 40, total: 100),
        ], status: .connected)
        #expect(combined == .init(quota: StorageQuota(used: 70, total: 200), reporting: 2, members: 2, hasOtherStorage: false))
        #expect(combined?.cloudsText == "2 clouds")
    }

    @Test func combinedQuotaNotesOtherStorageAndHidesOnFailureStatus() {
        let gdrive = remote("gdrive")
        let s3 = remote("s3", type: "s3")
        let tax = remote("tax", type: "sharefile")
        let onePlusLocal = remote("oneLocal", type: "combine", config: ["upstreams": "g=gdrive: d=/Users/me/Docs"])
        let threePlusMissing = remote("clouds", type: "combine", config: [
            "upstreams": "tax=tax: g=gdrive: s=s3: f=missing:"
        ])
        let all = [gdrive, s3, tax, onePlusLocal, threePlusMissing]
        let quotas: [String: StorageQuota] = [
            "gdrive": StorageQuota(used: 100, total: 500),
            "s3": StorageQuota(used: 200, total: 1_000),
        ]

        // hasOtherStorage drops total even when every configured member has a finite total.
        let one = CloudTopology.combinedQuota(of: onePlusLocal, in: all, quotas: quotas, status: .connected)
        #expect(one == .init(quota: StorageQuota(used: 100, total: nil), reporting: 1, members: 1, hasOtherStorage: true))
        #expect(one?.cloudsText == "1 cloud + other storage")

        let partial = CloudTopology.combinedQuota(of: threePlusMissing, in: all, quotas: quotas, status: .connected)
        #expect(partial == .init(quota: StorageQuota(used: 300, total: nil), reporting: 2, members: 3, hasOtherStorage: true))
        #expect(partial?.cloudsText == "2 of 3 clouds + other storage")

        // Unknown and connected keep combined quota; every failure case hides it.
        #expect(CloudTopology.combinedQuota(of: onePlusLocal, in: all, quotas: quotas, status: .unknown) != nil)
        #expect(CloudTopology.combinedQuota(of: onePlusLocal, in: all, quotas: quotas, status: .connected) != nil)
        #expect(CloudTopology.combinedQuota(of: onePlusLocal, in: all, quotas: quotas, status: .authNeeded) == nil)
        #expect(CloudTopology.combinedQuota(of: onePlusLocal, in: all, quotas: quotas, status: .unreachable(reason: "offline")) == nil)
        #expect(CloudTopology.combinedQuota(of: onePlusLocal, in: all, quotas: quotas, status: .error(reason: "broken")) == nil)
    }

    @Test func displayQuotaIgnoresStaleRawCombineQuotaAndHidesWhenFailing() {
        let gdrive = remote("gdrive")
        let clouds = remote("clouds", type: "combine", config: ["upstreams": "g=gdrive:"])
        let all = [gdrive, clouds]
        let stale = StorageQuota(used: 999, total: 1_000)

        // Combine with no reporting members returns nil even if a stale raw entry exists.
        #expect(CloudTopology.displayQuota(of: clouds, in: all, quotas: ["clouds": stale], status: .connected) == nil)
        // Non-multi remote returns its own quota.
        #expect(CloudTopology.displayQuota(of: gdrive, in: all, quotas: ["gdrive": stale], status: .connected) == stale)
        // Failing combine returns nil even when members report quotas.
        #expect(CloudTopology.displayQuota(of: clouds, in: all, quotas: ["gdrive": stale], status: .error(reason: "boom")) == nil)
    }
}
