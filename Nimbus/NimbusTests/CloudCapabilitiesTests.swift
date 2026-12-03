import Testing
import Foundation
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
}
