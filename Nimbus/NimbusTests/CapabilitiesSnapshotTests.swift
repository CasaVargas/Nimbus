import Testing
import Foundation
import FileProvider
import os
import RcloneKit
@testable import Nimbus

/// `CloudCapabilities.entries(from:)` and the readiness marker.
@Suite("Capabilities snapshot")
struct CapabilitiesSnapshotTests {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("caps-\(UUID().uuidString)/capabilities.json")

    private static func remote(_ name: String, _ type: String, _ config: [String: String] = [:]) -> Remote {
        Remote(name: name, type: type, config: config)
    }

    // MARK: entries(from:)

    /// Each row: the remotes, which of them have a fixed top level, and the
    /// members main's `recordCapabilities` recorded for `name` (its
    /// `combineUpstreams` walk), as (memberRemotes, memberTargets).
    @Test func membersMatchMainsWalk() {
        let comb = Self.remote("comb", "combine", ["upstreams": "a=gdrive:Work b=/Volumes/x"])
        let combMembers: ([String: String]?, [String: String]?) = (
            ["a": "gdrive"], ["a": "gdrive:Work", "b": "/Volumes/x"]
        )
        let gdrive = Self.remote("gdrive", "drive")
        let rows: [(String, [Remote], [String], ([String: String]?, [String: String]?))] = [
            ("gdrive", [gdrive], ["gdrive"], (nil, nil)),
            ("comb", [comb, gdrive], ["comb"], combMembers),
            ("comb", [comb, gdrive], [], (nil, nil)),
            ("al", [Self.remote("al", "alias", ["remote": "comb:"]), comb], ["al"], combMembers),
            ("al2", [Self.remote("al2", "alias", ["remote": "al:"]), Self.remote("al", "alias", ["remote": "comb:"]), comb],
             ["al2"], combMembers),
            ("sub", [Self.remote("sub", "alias", ["remote": "comb:a"]), comb], ["sub"], (nil, nil)),
            ("cr", [Self.remote("cr", "crypt", ["remote": "comb:"]), comb], ["cr"], (nil, nil)),
            ("h1", (1...6).map { Self.remote("h\($0)", "alias", ["remote": "h\($0 + 1):"]) } + [Self.remote("h7", "combine")],
             ["h1"], (nil, nil)),
            ("missing", [Self.remote("missing", "alias", ["remote": "nowhere:"])], ["missing"], (nil, nil)),
            ("loop1", [Self.remote("loop1", "alias", ["remote": "loop2:"]), Self.remote("loop2", "alias", ["remote": "loop1:"])],
             ["loop1"], (nil, nil)),
            ("withParams", [Self.remote("withParams", "alias", ["remote": "comb,x=y:"]), comb], ["withParams"], (nil, nil)),
            ("shared", [Self.remote("shared", "combine", ["upstreams": "s=gdrive,shared_with_me=true:"])], ["shared"],
             (["s": "gdrive"], ["s": "gdrive,shared_with_me=true:"])),
        ]
        for (name, remotes, fixed, members) in rows {
            let entries = CloudCapabilities.entries(
                from: remotes, fixedTopLevel: Dictionary(uniqueKeysWithValues: fixed.map { ($0, true) }))
            #expect(entries[name]?.memberRemotes == members.0, "\(name)")
            #expect(entries[name]?.memberTargets == members.1, "\(name)")
            #expect(entries[name]?.fixedTopLevel == fixed.contains(name), "\(name)")
        }
    }

    @Test func recordsTypesAliasTargetsAndDriveFormats() {
        let entries = CloudCapabilities.entries(
            from: [
                Self.remote("gdrive", "drive", ["export_formats": "odt", "formats": "ods", "client_secret": "x"]),
                Self.remote("al", "alias", ["remote": "gdrive:Base"]),
                Self.remote("s3", "s3", ["export_formats": "ignored"]),
            ],
            shareLinks: ["gdrive": true]
        )
        #expect(entries["gdrive"] == .init(
            shareLinks: true, backendType: "drive", exportFormats: "odt", legacyFormats: "ods", schemaVersion: 1))
        #expect(entries["al"] == .init(shareLinks: false, backendType: "alias", aliasTarget: "gdrive:Base", schemaVersion: 1))
        #expect(entries["s3"] == .init(shareLinks: false, backendType: "s3", schemaVersion: 1))
    }

    @Test func oldFilesDecodeWithoutTheNewFields() throws {
        let json = #"{"gdrive": {"shareLinks": true, "fixedTopLevel": false}}"#
        let entries = try JSONDecoder().decode([String: CloudCapabilities.Entry].self, from: Data(json.utf8))
        #expect(entries["gdrive"] == .init(shareLinks: true))
        #expect(entries["gdrive"]?.isMarked == false)
    }

    // MARK: Marker

    private func store(members: [String]? = nil) -> CloudCapabilities {
        CloudCapabilities(url: url, savedMembers: { members })
    }

    private func write(_ json: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    private static let marked: [String: CloudCapabilities.Entry] = CloudCapabilities.entries(
        from: [
            Self.remote("gdrive", "drive"),
            Self.remote("comb", "combine", ["upstreams": "g=gdrive:Work gone=deleted:"]),
            Self.remote("lost", "alias", ["remote": "deleted:"]),
        ],
        fixedTopLevel: ["comb": true]
    )

    @Test func readiness() throws {
        #expect(!CapabilitiesMarker.isReady(entries: store().entries(), remoteName: "gdrive"))
        try write(#"{"gdrive": {"shareLinks": true}}"#)
        #expect(!CapabilitiesMarker.isReady(entries: store().entries(), remoteName: "gdrive"))
        try store().replace(with: Self.marked)
        #expect(CapabilitiesMarker.isReady(entries: store().entries(), remoteName: "gdrive"))
    }

    @Test func aDeletedMemberLeavesTheCloudReady() throws {
        try store().replace(with: Self.marked)
        let entries = store().entries()
        #expect(CapabilitiesMarker.isReady(entries: entries, remoteName: "comb"))
        let router = MemberRouter(remoteName: "comb", entries: entries)
        #expect(router.routing("gone/x").leaf == .unresolved)
        #expect(router.routing("gone/x").route == .member(MemberLocation(fs: "deleted:", remote: "x", prefix: "gone")))
        #expect(router.routing("g/x").leaf == MemberLeaf(backendType: "drive", identity: "gdrive"))

        #expect(CapabilitiesMarker.isReady(entries: entries, remoteName: "lost"))
        #expect(MemberRouter(remoteName: "lost", entries: entries).routing("x").leaf == .unresolved)
    }

    @Test func oneLocationFollowsTheStoredSnapshot() throws {
        // Missing file, then a snapshot written by an older version (no marker): not ready.
        #expect(!CapabilitiesMarker.isReady(entries: store(members: ["gdrive"]).entries(), remoteName: OneLocation.domain))
        try write(#"{"gdrive": {"shareLinks": true}}"#)
        #expect(!CapabilitiesMarker.isReady(entries: store(members: ["gdrive"]).entries(), remoteName: OneLocation.domain))

        // A marked snapshot, with a saved member it doesn't know (known absent).
        try store().replace(with: Self.marked)
        let entries = store(members: ["gdrive", "newcomer"]).entries()
        #expect(CapabilitiesMarker.isReady(entries: entries, remoteName: OneLocation.domain))
        let router = MemberRouter(remoteName: OneLocation.domain, entries: entries)
        #expect(router.routing("newcomer/x").leaf == .unresolved)
        #expect(router.routing("newcomer/x").route == .member(MemberLocation(fs: "newcomer:", remote: "x", prefix: "newcomer")))
        #expect(router.routing("gdrive/x").leaf.backendType == "drive")
    }

    @Test func aPartiallyMarkedSnapshotIsNotReady() throws {
        var mixed = Self.marked
        mixed["old"] = .init(shareLinks: true)
        try store().replace(with: mixed)
        let entries = store(members: ["gdrive", "old"]).entries()
        #expect(CapabilitiesMarker.isReady(entries: entries, remoteName: "gdrive"))
        #expect(!CapabilitiesMarker.isReady(entries: entries, remoteName: "old"))
        #expect(!CapabilitiesMarker.isReady(entries: entries, remoteName: OneLocation.domain))
    }

    @Test func aCorruptFileLeavesTheOneLocationNotReady() throws {
        try write("{not json")
        let entries = store(members: ["gdrive"]).entries()
        #expect(!CapabilitiesMarker.isReady(entries: entries, remoteName: OneLocation.domain))
        #expect(!CapabilitiesMarker.isReady(entries: entries, remoteName: "gdrive"))
    }

    @Test func anEmptyConfigWritesAReadyFile() throws {
        let store = store(members: [])
        #expect(!CapabilitiesMarker.isReady(entries: store.entries(), remoteName: OneLocation.domain))
        try store.replace(with: [:])
        #expect(try String(contentsOf: url, encoding: .utf8) == "{}")
        #expect(CapabilitiesMarker.isReady(entries: store.entries(), remoteName: OneLocation.domain))

        // An existing equal file is not rewritten.
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        try store.replace(with: [:])
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(modified == past)
    }

    // MARK: resolvedFinder and the extension's wake

    @Test func resolvedFinderThrowsOnlyWithOverridesWhenNotReady() throws {
        let store = store()
        #expect(throws: NSFileProviderError(.serverUnreachable)) {
            try DomainFS.resolvedFinder(client: NoopDomainRclone(), remoteName: "gdrive", capabilities: store, applyingOverrides: true)
        }
        #expect(throws: Never.self) {
            try DomainFS.resolvedFinder(client: NoopDomainRclone(), remoteName: "gdrive", capabilities: store, applyingOverrides: false)
        }
        // Finder applies the overrides by default, so unreadable capabilities mean not ready.
        #expect(throws: NSFileProviderError(.serverUnreachable)) {
            try DomainFS.resolvedFinder(client: NoopDomainRclone(), remoteName: "gdrive", capabilities: nil)
        }
        #expect(throws: Never.self) {
            try DomainFS.resolvedFinder(client: NoopDomainRclone(), remoteName: "gdrive", capabilities: nil, applyingOverrides: false)
        }
        try store.replace(with: Self.marked)
        #expect(throws: Never.self) {
            try DomainFS.resolvedFinder(client: NoopDomainRclone(), remoteName: "gdrive", capabilities: store, applyingOverrides: true)
        }
    }

    @Test func trashingLocationRequiresReadyCapabilities() throws {
        let store = store()
        let missing = try DomainFS.resolvedFinder(
            client: NoopDomainRclone(), remoteName: "gdrive", capabilities: store, applyingOverrides: false)
        #expect(try missing.location("a") == MemberLocation(fs: "gdrive:", remote: "a", prefix: ""))
        #expect(throws: NSFileProviderError(.serverUnreachable)) {
            _ = try missing.location("a", trashing: true)
        }

        try write(#"{"gdrive": {"shareLinks": true}}"#)
        let legacy = try DomainFS.resolvedFinder(
            client: NoopDomainRclone(), remoteName: "gdrive", capabilities: store, applyingOverrides: false)
        #expect(throws: NSFileProviderError(.serverUnreachable)) {
            _ = try legacy.location("a", trashing: true)
        }

        let unreadyClouds = try DomainFS.resolvedFinder(
            client: NoopDomainRclone(), remoteName: OneLocation.domain,
            capabilities: self.store(members: ["gdrive"]), applyingOverrides: false)
        #expect(try unreadyClouds.location("gdrive/a") == MemberLocation(fs: "gdrive:", remote: "a", prefix: "gdrive"))
        #expect(throws: NSFileProviderError(.serverUnreachable)) {
            _ = try unreadyClouds.location("gdrive/a", trashing: true)
        }

        let directUnready = DomainFS(
            client: NoopDomainRclone(), remoteName: "gdrive", entries: store.entries(), applyingOverrides: true)
        #expect(throws: NSFileProviderError(.serverUnreachable)) {
            _ = try directUnready.location("a")
        }

        try store.replace(with: Self.marked)
        let ready = try DomainFS.resolvedFinder(
            client: NoopDomainRclone(), remoteName: "gdrive", capabilities: store, applyingOverrides: false)
        #expect(try ready.location("a", trashing: true) == MemberLocation(fs: "gdrive,use_trash='true':", remote: "a", prefix: ""))
        let readyClouds = try DomainFS.resolvedFinder(
            client: NoopDomainRclone(), remoteName: OneLocation.domain,
            capabilities: self.store(members: ["gdrive"]), applyingOverrides: false)
        #expect(try readyClouds.location("gdrive/a", trashing: true)
                == MemberLocation(fs: "gdrive,use_trash='true':", remote: "a", prefix: "gdrive"))
    }

    @Test func notReadyWakesOnceAndLogsOnce() {
        let wakes = OSAllocatedUnfairLock(initialState: 0)
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        #expect(throws: NSFileProviderError(.serverUnreachable)) {
            try CapabilitiesMarker.wakingWhenNotReady(
                remoteName: "gdrive",
                wake: { wakes.withLock { $0 += 1 } },
                log: { line in lines.withLock { $0.append(line) } }
            ) {
                try DomainFS.resolvedFinder(
                    client: NoopDomainRclone(), remoteName: "gdrive", capabilities: store(), applyingOverrides: true)
            }
        }
        #expect(wakes.withLock { $0 } == 1)
        #expect(lines.withLock { $0 } == [CapabilitiesMarker.notReadyMessage(remoteName: "gdrive")])

        let ready = CapabilitiesMarker.wakingWhenNotReady(
            remoteName: "gdrive",
            wake: { wakes.withLock { $0 += 1 } },
            log: { line in lines.withLock { $0.append(line) } }
        ) { 42 }
        #expect(ready == 42)
        #expect(wakes.withLock { $0 } == 1)
        #expect(lines.withLock { $0.count } == 1)
    }
}
