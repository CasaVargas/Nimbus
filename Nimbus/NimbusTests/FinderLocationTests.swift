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
        // ShortcutTarget.from answers through the resolver.
        for id in ["gdrive:a/b", root, "s3:x"] {
            let target = ShortcutTarget.from(itemIdentifier: id, domain: "gdrive")
            let source = FinderLocation.source(identifier: id, domain: "gdrive")
            #expect(target?.remote == source?.remote)
            #expect(target?.path == source?.path)
        }
    }

    @Test func cloudsInFinderAreTheDomainsWhenSeparate() {
        #expect(FinderLocation.clouds(inDomains: ["gdrive", "s3"], mode: .separate) == ["gdrive", "s3"])
        #expect(FinderLocation.clouds(inDomains: ["gdrive", "s3"], mode: combined) == ["gdrive", "s3"])
    }

    @Test func theOneLocationStandsForItsMembers() {
        #expect(FinderLocation.clouds(inDomains: ["#clouds", "box"], mode: combined) == ["gdrive", "s3", "box"])
        #expect(FinderLocation.clouds(inDomains: ["#clouds"], mode: .separate) == [])
    }

    @Test func ownIdentifiersAreUnchangedWhenSeparate() {
        let ids: Set<String> = ["gdrive:a", root]
        #expect(FinderLocation.ownIdentifiers(of: "gdrive", in: ids, mode: .separate) == ids)
        #expect(FinderLocation.ownIdentifiers(of: "box", in: ["box:x"], mode: combined) == ["box:x"])
    }

    @Test func ownIdentifiersPickTheMembersFolderAndRespellIt() {
        let ids: Set<String> = ["#clouds:gdrive/a/b", "#clouds:gdrive", "#clouds:s3/c", root]
        #expect(FinderLocation.ownIdentifiers(of: "gdrive", in: ids, mode: combined) == ["gdrive:a/b", root])
        #expect(FinderLocation.ownIdentifiers(of: "s3", in: ids, mode: combined) == ["s3:c"])
    }

    @Test func ownEntriesReadTheResolvedDomain() {
        var asked: [String] = []
        let read: (String) -> Set<String> = { asked.append($0); return ["#clouds:gdrive/x"] }
        #expect(FinderLocation.ownEntries(of: "gdrive", mode: combined, read) == ["gdrive:x"])
        _ = FinderLocation.ownEntries(of: "box", mode: combined, read)
        #expect(asked == ["#clouds", "box"])
    }

    @Test func forgettingACloudClearsOnlyItsEntries() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinderLocationTests-\(UUID().uuidString)", isDirectory: true)
        let pins = PinStore(directory: directory.appendingPathComponent("Pins"))
        let failures = UploadFailureStore(directory: directory.appendingPathComponent("Failures"))

        try pins.setPinned(true, identifiers: ["#clouds:gdrive/a", "#clouds:s3/b"], domain: "#clouds")
        _ = try failures.record("#clouds:gdrive/up", domain: "#clouds")
        try pins.setPinned(true, identifiers: ["box:c"], domain: "box")

        FinderLocation.forget(remote: "gdrive", pinStore: pins, uploadFailureStore: failures, mode: combined)
        #expect(pins.pins(domain: "#clouds") == ["#clouds:s3/b"])
        #expect(failures.failures(domain: "#clouds").isEmpty)

        FinderLocation.forget(remote: "box", pinStore: pins, uploadFailureStore: failures, mode: combined)
        #expect(pins.pins(domain: "box").isEmpty)
        #expect(pins.pins(domain: "#clouds") == ["#clouds:s3/b"])
    }
}
