import Testing
import Foundation
import os
import RcloneKit
@testable import Nimbus

@Suite("CloudCapabilities")
struct CloudCapabilitiesTests {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("caps-\(UUID().uuidString)/capabilities.json")

    @Test func unknownCloudsCannotShare() {
        #expect(!CloudCapabilities(url: url).canShare(cloud: "gdrive"))
    }

    @Test func unknownCloudsDoNotHaveFixedTopLevel() {
        #expect(!CloudCapabilities(url: url).hasFixedTopLevel(cloud: "clouds"))
    }

    @Test func replaceRecordsAndDropsClouds() throws {
        let store = CloudCapabilities(url: url)
        try store.replace(with: ["gdrive": .init(shareLinks: true), "nas": .init(shareLinks: false)])
        #expect(store.canShare(cloud: "gdrive"))
        #expect(!store.canShare(cloud: "nas"))
        try store.replace(with: ["nas": .init(shareLinks: false)])
        #expect(!CloudCapabilities(url: url).canShare(cloud: "gdrive"))
    }

    @Test func fixedTopLevelRoundTrips() throws {
        let store = CloudCapabilities(url: url)
        try store.replace(with: [
            "clouds": .init(shareLinks: false, fixedTopLevel: true),
            "gdrive": .init(shareLinks: true),
        ])
        let reloaded = CloudCapabilities(url: url)
        #expect(reloaded.hasFixedTopLevel(cloud: "clouds"))
        #expect(!reloaded.hasFixedTopLevel(cloud: "gdrive"))
        #expect(reloaded.canShare(cloud: "gdrive"))
    }

    /// The extension keeps one store for its whole life, so it must see the
    /// app's later rewrites without a run-loop turn in between.
    @Test func aLongLivedStoreSeesALaterRewrite() throws {
        try CloudCapabilities(url: url).replace(with: ["clouds": .init(shareLinks: false)])
        let reader = CloudCapabilities(url: url)
        #expect(!reader.hasFixedTopLevel(cloud: "clouds"))
        try CloudCapabilities(url: url).replace(with: ["clouds": .init(shareLinks: false, fixedTopLevel: true)])
        #expect(reader.hasFixedTopLevel(cloud: "clouds"))
    }

    @Test func oldJSONWithoutFixedTopLevelDecodesAsFalse() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"gdrive":{"shareLinks":true}}"#.utf8).write(to: url, options: .atomic)
        let store = CloudCapabilities(url: url)
        #expect(store.canShare(cloud: "gdrive"))
        #expect(!store.hasFixedTopLevel(cloud: "gdrive"))
        #expect(!store.routesSharingThroughMembers(cloud: "gdrive"))
    }

    @Test func memberRemotesRoundTripsAndRoutesPerMemberSharing() throws {
        let store = CloudCapabilities(url: url)
        try store.replace(with: [
            "clouds": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: [
                "gdrive": "gdrive",
                "tax": "tax",
                "gone": "missing",
                "nested": "inner",
            ]),
            "inner": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: ["g": "gdrive"]),
            "gdrive": .init(shareLinks: true),
            "tax": .init(shareLinks: false),
        ])
        let reloaded = CloudCapabilities(url: url)
        #expect(reloaded.routesSharingThroughMembers(cloud: "clouds"))
        #expect(!reloaded.routesSharingThroughMembers(cloud: "gdrive"))
        #expect(reloaded.canShare(cloud: "clouds", path: "gdrive/doc.pdf"))
        #expect(!reloaded.canShare(cloud: "clouds", path: "gdrive"))
        #expect(!reloaded.canShare(cloud: "clouds", path: "tax/return.pdf"))
        #expect(!reloaded.canShare(cloud: "clouds", path: "local/notes.txt"))
        #expect(!reloaded.canShare(cloud: "clouds", path: "gone/file.txt"))
        #expect(!reloaded.canShare(cloud: "clouds", path: "nested/g/file.txt"))
        #expect(reloaded.canShare(cloud: "gdrive", path: "anything.pdf"))
    }

    @Test func pureCanShareDecidesOrdinaryAndCombinePaths() {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true),
            "tax": .init(shareLinks: false),
            "clouds": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: [
                "gdrive": "gdrive",
                "tax": "tax",
                "deleted": "ghost",
            ]),
        ]
        #expect(CloudCapabilities.canShare(cloud: "gdrive", path: "a/b.txt", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "tax", path: "a/b.txt", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "clouds", path: "", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "clouds", path: "gdrive", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "clouds", path: "gdrive/", entries: entries))
        #expect(CloudCapabilities.canShare(cloud: "clouds", path: "gdrive/a.txt", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "clouds", path: "tax/a.txt", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "clouds", path: "local/a.txt", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "clouds", path: "deleted/a.txt", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "unknown", path: "a.txt", entries: entries))
    }

    @Test func memberTargetsDecodeWhenPresent() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"c":{"shareLinks":false,"fixedTopLevel":true,"memberTargets":{"docs":"gdrive:Work","pics":"/Volumes/x/p"}}}"#
        try Data(json.utf8).write(to: url, options: .atomic)
        let entries = CloudCapabilities(url: url).entries()
        #expect(entries["c"]?.memberTargets == [
            "docs": "gdrive:Work",
            "pics": "/Volumes/x/p",
        ])
    }

    @Test func memberTargetsNilWhenAbsent() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = #"{"c":{"shareLinks":false,"fixedTopLevel":true}}"#
        try Data(json.utf8).write(to: url, options: .atomic)
        let entries = CloudCapabilities(url: url).entries()
        #expect(entries["c"]?.memberTargets == nil)
    }

    @Test func memberTargetsFromUpstreams() {
        let upstreams = [
            CombineUpstream(folder: "docs", target: "gdrive:Work"),
            CombineUpstream(folder: "pics", target: "/Volumes/x/p"),
            CombineUpstream(folder: "odd", target: ":s3,provider=AWS:bucket"),
            CombineUpstream(folder: "docs", target: "other:"),
        ]
        #expect(CloudCapabilities.Entry.memberTargets(from: upstreams) == [
            "docs": "gdrive:Work",
            "pics": "/Volumes/x/p",
            "odd": ":s3,provider=AWS:bucket",
        ])
    }

    @Test func memberTargetsFromNoUpstreams() {
        #expect(CloudCapabilities.Entry.memberTargets(from: []) == nil)
    }

    // MARK: - The one location

    private func capabilities(members: [String]?) -> CloudCapabilities {
        CloudCapabilities(url: url, savedMembers: { members })
    }

    @Test func theOneLocationEntryComesFromTheSavedMembers() {
        let entry = capabilities(members: ["gdrive", "nas"]).entries()[OneLocation.domain]
        #expect(entry?.memberTargets == ["gdrive": "gdrive:", "nas": "nas:"])
        #expect(entry?.memberRemotes == ["gdrive": "gdrive", "nas": "nas"])
        #expect(entry?.fixedTopLevel == true)
        #expect(entry?.shareLinks == false)
    }

    @Test func unreadableMembersMakeNoEntryButSavedEmptyMakesAnEmptyOne() {
        #expect(capabilities(members: nil).entries()[OneLocation.domain] == nil)
        let entry = capabilities(members: []).entries()[OneLocation.domain]
        #expect(entry?.memberTargets == [:])
    }

    @Test func duplicateAndEmptyMemberNamesAreTolerated() {
        let entry = capabilities(members: ["gdrive", "", "gdrive"]).entries()[OneLocation.domain]
        #expect(entry?.memberTargets == ["gdrive": "gdrive:"])
    }

    @Test func theOneLocationAlwaysHasAFixedTopLevel() {
        #expect(capabilities(members: nil).hasFixedTopLevel(cloud: OneLocation.domain))
        #expect(CloudCapabilities.hasFixedTopLevel(cloud: OneLocation.domain, entries: [:]))
        #expect(!CloudCapabilities.hasFixedTopLevel(cloud: "gdrive", entries: [:]))
    }

    @Test func replaceDoesNotRewriteTheFileForTheSyntheticEntry() throws {
        let store = capabilities(members: ["gdrive"])
        let stored: [String: CloudCapabilities.Entry] = ["gdrive": .init(shareLinks: true)]
        try store.replace(with: stored)
        let first = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.05)
        try store.replace(with: stored)
        let second = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(first == second)
        #expect(try JSONDecoder().decode([String: CloudCapabilities.Entry].self, from: Data(contentsOf: url)) == stored)
    }

    @Test func shareLinksInTheOneLocationFollowTheMemberThroughCombines() throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true),
            "work": .init(
                shareLinks: false, fixedTopLevel: true,
                memberRemotes: ["docs": "gdrive"], memberTargets: ["docs": "gdrive:Work"]
            ),
        ]
        let store = CloudCapabilities(url: url, savedMembers: { ["gdrive", "work"] })
        try store.replace(with: entries)
        let merged = store.entries()
        #expect(CloudCapabilities.canShare(cloud: OneLocation.domain, path: "gdrive/a.pdf", entries: merged))
        #expect(CloudCapabilities.canShare(cloud: OneLocation.domain, path: "work/docs/a.pdf", entries: merged))
        #expect(!CloudCapabilities.canShare(cloud: OneLocation.domain, path: "work/docs", entries: merged))
        #expect(!CloudCapabilities.canShare(cloud: OneLocation.domain, path: "gdrive", entries: merged))
    }

    @Test func aRealStoreWithTheModeOffStillMakesTheEntry() {
        let suite = "CloudCapabilitiesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)
        defer { defaults?.removePersistentDomain(forName: suite) }
        let store = FinderModeStore(defaults: defaults)
        store.members = ["gdrive", "nas"]
        #expect(!store.combine)

        let reader = CloudCapabilities(url: url, savedMembers: { FinderModeStore(defaults: UserDefaults(suiteName: suite)).savedMembers })
        let entries = reader.entries()
        #expect(entries[OneLocation.domain]?.memberTargets == ["gdrive": "gdrive:", "nas": "nas:"])
    }

    @Test func neverSavedMembersReadAsNil() {
        let suite = "CloudCapabilitiesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)
        defer { defaults?.removePersistentDomain(forName: suite) }
        let store = FinderModeStore(defaults: defaults)
        #expect(store.savedMembers == nil)
        #expect(store.members.isEmpty)
        store.members = []
        #expect(store.savedMembers == [])
        #expect(FinderModeStore(defaults: nil).savedMembers == nil)
    }

    @Test func anUnroutedCombineMemberDecidesByItsOwnMemberRemotes() {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true),
            "#clouds": .init(
                shareLinks: false, fixedTopLevel: true,
                memberRemotes: ["work": "work"], memberTargets: ["work": "work:"]
            ),
            // Saved by an older build: memberRemotes, no memberTargets.
            "work": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: ["docs": "gdrive"]),
        ]
        #expect(CloudCapabilities.canShare(cloud: "work", path: "docs/a.pdf", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "work", path: "docs", entries: entries))
        #expect(CloudCapabilities.canShare(cloud: "#clouds", path: "work/docs/a.pdf", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "#clouds", path: "work/docs", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "#clouds", path: "work", entries: entries))
    }

    @Test func anUnroutedCombineStopsAfterOneHop() {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true),
            "a": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: ["b": "b"]),
            "b": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: ["g": "gdrive"]),
        ]
        // `b` is a combine itself: `publicLinkLocation` doesn't go on into it.
        #expect(!CloudCapabilities.canShare(cloud: "a", path: "b/g/f.txt", entries: entries))
        #expect(!CloudCapabilities.canShare(cloud: "a", path: "b", entries: entries))
    }

    @Test func theOneLocationsFixedTopLevelReadsNothing() {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let store = CloudCapabilities(url: url, savedMembers: { reads.withLock { $0 += 1 }; return ["gdrive"] })
        #expect(store.hasFixedTopLevel(cloud: OneLocation.domain))
        #expect(reads.withLock { $0 } == 0)
    }

    @Test func entriesAreCachedWhileTheFileAndMembersAreUnchanged() throws {
        try CloudCapabilities(url: url).replace(with: ["gdrive": .init(shareLinks: true)])
        let store = capabilities(members: ["gdrive"])
        let first = store.entries()
        #expect(store.entries() == first)
        try store.replace(with: ["gdrive": .init(shareLinks: false)])
        #expect(store.entries()["gdrive"]?.shareLinks == false)
    }

    @Test func aMembersChangeShowsWithoutTouchingTheFile() throws {
        try CloudCapabilities(url: url).replace(with: ["gdrive": .init(shareLinks: true)])
        let members = OSAllocatedUnfairLock<[String]?>(initialState: ["gdrive"])
        let store = CloudCapabilities(url: url, savedMembers: { members.withLock { $0 } })
        #expect(store.entries()[OneLocation.domain]?.memberTargets == ["gdrive": "gdrive:"])
        members.withLock { $0 = ["gdrive", "nas"] }
        #expect(store.entries()[OneLocation.domain]?.memberTargets == ["gdrive": "gdrive:", "nas": "nas:"])
        members.withLock { $0 = nil }
        #expect(store.entries()[OneLocation.domain] == nil)
    }

    @Test func aRoutedMemberPointingIntoAnUnroutedCombineFolderIsNotShareable() {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true),
            "outer": .init(
                shareLinks: false, fixedTopLevel: true,
                memberRemotes: ["sub": "inner", "root": "inner"],
                memberTargets: ["sub": "inner:docs", "root": "inner:"]
            ),
            "inner": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: ["docs": "gdrive"]),
        ]
        // `publicLinkLocation` only follows a combine given at its root.
        #expect(!CloudCapabilities.canShare(cloud: "outer", path: "sub/a.pdf", entries: entries))
        #expect(CloudCapabilities.canShare(cloud: "outer", path: "root/docs/a.pdf", entries: entries))
    }

    @Test func oneLetterMemberWithAbsoluteSubpathDoesNotOfferShareLink() {
        let entries = CloudCapabilities.entries(
            from: [
                Remote(name: "g", type: "drive", config: [:]),
                Remote(name: "gdrive", type: "drive", config: [:]),
                Remote(name: "comb", type: "combine", config: [
                    "upstreams": "abs=g:/Docs rel=g:Docs param=g,shared_with_me=true:/Docs other=gdrive:",
                ]),
            ],
            shareLinks: ["g": true, "gdrive": true],
            fixedTopLevel: ["comb": true]
        )
        #expect(entries["comb"]?.memberRemotes == ["rel": "g", "param": "g", "other": "gdrive"])
        #expect(!CloudCapabilities.canShare(cloud: "comb", path: "abs/a.pdf", entries: entries))
        #expect(CloudCapabilities.canShare(cloud: "comb", path: "rel/a.pdf", entries: entries))
        #expect(CloudCapabilities.canShare(cloud: "comb", path: "param/a.pdf", entries: entries))
        #expect(CloudCapabilities.canShare(cloud: "comb", path: "other/a.pdf", entries: entries))
    }
}
