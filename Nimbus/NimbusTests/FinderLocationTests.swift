import FileProvider
import Foundation
import Testing
@testable import Nimbus

@Suite("FinderLocation")
struct FinderLocationTests {
    let root = NSFileProviderItemIdentifier.rootContainer.rawValue
    let combined = FinderLocation.Mode.combined(members: ["gdrive", "s3"])

    @Test func theAppRunsSeparateUntilTheSettingExists() {
        #expect(FinderLocation.current == .separate)
    }

    @Test func separateResolvesExactlyAsBefore() {
        #expect(FinderLocation.resolve(remote: "gdrive", path: "a/b.txt", mode: .separate)
            == .init(domain: "gdrive", path: "a/b.txt", identifier: "gdrive:a/b.txt"))
        #expect(FinderLocation.resolve(remote: "gdrive", path: "/a", mode: .separate)
            == .init(domain: "gdrive", path: "a", identifier: "gdrive:a"))
        #expect(FinderLocation.resolve(remote: "gdrive", path: "", mode: .separate)
            == .init(domain: "gdrive", path: "", identifier: root))
    }

    @Test func aMemberResolvesIntoItsFolderInTheOneLocation() {
        #expect(FinderLocation.resolve(remote: "gdrive", path: "a/b.txt", mode: combined)
            == .init(domain: "#clouds", path: "gdrive/a/b.txt", identifier: "#clouds:gdrive/a/b.txt"))
        #expect(FinderLocation.resolve(remote: "gdrive", path: "", mode: combined)
            == .init(domain: "#clouds", path: "gdrive", identifier: "#clouds:gdrive"))
    }

    @Test func aNonMemberKeepsItsOwnLocationWhenCombined() {
        #expect(FinderLocation.resolve(remote: "box", path: "x", mode: combined)
            == FinderLocation.resolve(remote: "box", path: "x", mode: .separate))
    }

    @Test func sourceReadsSeparateIdentifiersBack() {
        #expect(FinderLocation.source(identifier: "gdrive:a/b", domain: "gdrive")! == ("gdrive", "a/b"))
        #expect(FinderLocation.source(identifier: root, domain: "gdrive")! == ("gdrive", ""))
        #expect(FinderLocation.source(identifier: "s3:a", domain: "gdrive") == nil)
        #expect(FinderLocation.source(identifier: root, domain: "") == nil)
    }

    @Test func sourceReadsOneLocationIdentifiersBack() {
        #expect(FinderLocation.source(identifier: "#clouds:gdrive/a/b", domain: "#clouds")! == ("gdrive", "a/b"))
        #expect(FinderLocation.source(identifier: "#clouds:gdrive", domain: "#clouds")! == ("gdrive", ""))
        #expect(FinderLocation.source(identifier: root, domain: "#clouds") == nil)
    }

    @Test func resolveAndSourceRoundTrip() {
        for mode in [FinderLocation.Mode.separate, combined] {
            for (remote, path) in [("gdrive", ""), ("gdrive", "a/b c.txt"), ("box", "x")] {
                let item = FinderLocation.resolve(remote: remote, path: path, mode: mode)
                let back = FinderLocation.source(identifier: item.identifier, domain: item.domain)
                #expect(back?.remote == remote)
                #expect(back?.path == path)
            }
        }
    }

    @Test func shortcutTargetsMatchTheResolver() {
        // ShortcutTarget.from keeps its own copy until it moves here (#243 part c).
        for id in ["gdrive:a/b", root, "s3:x"] {
            let target = ShortcutTarget.from(itemIdentifier: id, domain: "gdrive")
            let source = FinderLocation.source(identifier: id, domain: "gdrive")
            #expect(target?.remote == source?.remote)
            #expect(target?.path == source?.path)
        }
    }
}
