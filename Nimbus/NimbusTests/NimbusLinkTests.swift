import Foundation
import Testing

@testable import Nimbus

@Suite("Nimbus links")
struct NimbusLinkTests {
    @Test func urlOfAFile() {
        let link = NimbusLink(remote: "gdrive", path: "foo/bar.txt")
        #expect(link.url.absoluteString == "nimbus://show/gdrive:foo/bar.txt")
    }

    @Test func urlOfTheRoot() {
        #expect(NimbusLink(remote: "gdrive", path: "").url.absoluteString == "nimbus://show/gdrive:")
    }

    @Test func urlEncodesWhatURLsCannotHold() {
        let link = NimbusLink(remote: "My Drive", path: "a b/50%?#.txt")
        #expect(link.url.absoluteString == "nimbus://show/My%20Drive:a%20b/50%25%3F%23.txt")
    }

    @Test func pathLosesItsOuterSlashes() {
        #expect(NimbusLink(remote: "gdrive", path: "/foo/").path == "foo")
        #expect(NimbusLink(remote: "gdrive", path: "foo/bar").rclonePath == "gdrive:foo/bar")
    }

    @Test func roundTrips() {
        let links = [
            NimbusLink(remote: "gdrive", path: "foo/bar.txt"),
            NimbusLink(remote: "gdrive", path: ""),
            NimbusLink(remote: "My Drive", path: "Résumé 2026.pdf"),
            NimbusLink(remote: "Work", path: "a b/50%?#.txt"),
            NimbusLink(remote: "w@x.y+z", path: "日本/ファイル"),
        ]
        for link in links {
            #expect(NimbusLink(url: link.url) == link)
        }
    }

    @Test func parsesTypedLinks() throws {
        let url = try #require(URL(string: "NIMBUS://SHOW/gdrive:foo/"))
        #expect(NimbusLink(url: url) == NimbusLink(remote: "gdrive", path: "foo"))
    }

    @Test func anExportLinkRoundTripsAndIsNotAShowLink() throws {
        let link = NimbusLink(remote: "My Drive", path: "Plans/Q1 plan.webloc", action: .export)
        #expect(link.url.absoluteString == "nimbus://export/My%20Drive:Plans/Q1%20plan.webloc")
        let parsed = try #require(NimbusLink(url: link.url))
        #expect(parsed == link)
        #expect(parsed.route == .export(link))
        let shown = NimbusLink(remote: link.remote, path: link.path)
        #expect(shown != link)
        #expect(shown.route == .show(shown))
    }

    @Test func refuses() throws {
        let refused = [
            "nimbus://send?inbox=x",
            "nimbus://open/gdrive:a",
            "nimbus://show/gdrive",
            "nimbus://show/:gdrive:a",
            "nimbus://show/:s3,env_auth=true:bucket/x",
            "nimbus://show/a=b:x",
            "nimbus://show/dir/gdrive:x",
            "nimbus://show/gdrive:a?x=1",
            "nimbus://show/gdrive:a#f",
            "nimbus://u:p@show/gdrive:a",
            "nimbus://show:80/gdrive:a",
            "nimbus://show/gdrive:../x",
            "nimbus://show/gdrive:a/../../b",
            "nimbus://show/gdrive:a%2F..%2Fb",
            "nimbus://export/:s3,env_auth=true:bucket/x",
            "nimbus://export/gdrive:../x",
            "nimbus://export/gdrive:a?format=pdf",
            "http://show/gdrive:a",
            "nimbus:gdrive:a",
        ]
        for string in refused {
            let url = try #require(URL(string: string))
            #expect(NimbusLink(url: url) == nil, "\(string)")
        }
    }

    /// Answers `isDirectory` from `entries` (true = folder, false = file,
    /// absent = missing) and records what it was asked.
    private final class FakeLookup: @unchecked Sendable {
        let entries: [String: Bool]
        let fails: Bool
        private(set) var lookups: [String] = []

        init(_ entries: [String: Bool], fails: Bool = false) {
            self.entries = entries
            self.fails = fails
        }

        func isDirectory(_ path: String) throws -> Bool? {
            lookups.append(path)
            if fails { throw URLError(.cannotConnectToHost) }
            return entries[path]
        }
    }

    private func resolve(_ link: NimbusLink, known: Set<String> = ["Work"], _ lookup: FakeLookup) async
        -> AppRouter.Route? {
        await link.resolve(knownRemotes: known, isDirectory: lookup.isDirectory)
    }

    @Test func resolveFileSelectsItInItsFolder() async {
        let lookup = FakeLookup(["Docs/a.txt": false])
        let route = await resolve(NimbusLink(remote: "Work", path: "Docs/a.txt"), lookup)
        #expect(route == .browse(cloud: "Work", path: "Docs", select: "a.txt"))
    }

    @Test func resolveFolderOpensIt() async {
        let lookup = FakeLookup(["Docs": true])
        let route = await resolve(NimbusLink(remote: "Work", path: "Docs"), lookup)
        #expect(route == .browse(cloud: "Work", path: "Docs", select: nil))
    }

    @Test func resolveMissingItemShowsNearestFolder() async {
        let lookup = FakeLookup(["Docs": true])
        let route = await resolve(NimbusLink(remote: "Work", path: "Docs/Old/a.txt"), lookup)
        #expect(route == .browse(cloud: "Work", path: "Docs", select: nil))
        #expect(lookup.lookups == ["Docs/Old/a.txt", "Docs/Old", "Docs"])
    }

    @Test func resolveStopsAfterMaxLookups() async {
        let lookup = FakeLookup([:])
        let path = (1...40).map { "d\($0)" }.joined(separator: "/")
        let route = await resolve(NimbusLink(remote: "Work", path: path), lookup)
        #expect(route == .browse(cloud: "Work", path: ""))
        #expect(lookup.lookups.count == NimbusLink.maxLookups)
    }

    @Test func resolveRootNeverLooksUp() async {
        let lookup = FakeLookup([:])
        let route = await resolve(NimbusLink(remote: "Work", path: ""), lookup)
        #expect(route == .browse(cloud: "Work", path: ""))
        #expect(lookup.lookups.isEmpty)
    }

    @Test func resolveUnknownRemoteIsRefused() async {
        let lookup = FakeLookup([:])
        let route = await resolve(NimbusLink(remote: "Other", path: "Docs"), lookup)
        #expect(route == nil)
        #expect(lookup.lookups.isEmpty)
    }

    @Test func resolveLookupFailureFallsBackToParent() async {
        let lookup = FakeLookup([:], fails: true)
        let route = await resolve(NimbusLink(remote: "Work", path: "Docs/a.txt"), lookup)
        #expect(route == .browse(cloud: "Work", path: "Docs", select: "a.txt"))
    }

    @Test func resolveLookupFailureOnARootLinkShowsTheRoot() async {
        let lookup = FakeLookup([:], fails: true)
        let route = await resolve(NimbusLink(remote: "Work", path: ""), lookup)
        #expect(route == .browse(cloud: "Work", path: ""))
    }

    @Test func resolveMissingChainShowsRoot() async {
        let lookup = FakeLookup([:])
        let route = await resolve(NimbusLink(remote: "Work", path: "Old/a.txt"), lookup)
        #expect(route == .browse(cloud: "Work", path: ""))
        #expect(lookup.lookups == ["Old/a.txt", "Old"])
    }

    @Test func resolveFileAncestorIsSelectedInItsFolder() async {
        let lookup = FakeLookup(["Docs/a.txt": false])
        let route = await resolve(NimbusLink(remote: "Work", path: "Docs/a.txt/b"), lookup)
        #expect(route == .browse(cloud: "Work", path: "Docs", select: "a.txt"))
    }
}
