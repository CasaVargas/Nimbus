import Testing
import Foundation
@testable import Nimbus

@Suite("MemberRouter")
struct MemberRouterTests {
    @Test func notCombineIsWhole() {
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, fixedTopLevel: false),
        ]
        let router = MemberRouter(remoteName: "gdrive", entries: entries)
        #expect(router.topLevelFolders.isEmpty)
        #expect(router.route("a/b") == .whole(MemberLocation(fs: "gdrive:", remote: "a/b", prefix: "")))
        #expect(router.route("") == .whole(MemberLocation(fs: "gdrive:", remote: "", prefix: "")))
    }

    @Test func combineWithoutTargetsIsWhole() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: ["docs": "gdrive"], memberTargets: nil),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)
        #expect(router.topLevelFolders.isEmpty)
        #expect(router.route("docs/a") == .whole(MemberLocation(fs: "work:", remote: "docs/a", prefix: "")))
        #expect(router.route("") == .whole(MemberLocation(fs: "work:", remote: "", prefix: "")))
    }

    @Test func rootAndTopLevel() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["pics": "photos:", "docs": "gdrive:Work"]
            ),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)
        #expect(router.topLevelFolders == ["docs", "pics"])
        #expect(router.route("") == .root)
        #expect(router.route("docs") == .topLevel(folder: "docs"))
        #expect(router.route("pics") == .topLevel(folder: "pics"))
    }

    @Test func memberPath() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work"]
            ),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)
        #expect(
            router.route("docs/a/b")
                == .member(MemberLocation(fs: "gdrive:Work", remote: "a/b", prefix: "docs"))
        )
    }

    @Test func memberRootTarget() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["pics": "photos:"]
            ),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)
        #expect(
            router.route("pics/x")
                == .member(MemberLocation(fs: "photos:", remote: "x", prefix: "pics"))
        )
    }

    @Test func unknownFolder() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work"]
            ),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)
        #expect(router.route("nope/x") == .unknownFolder)
        #expect(router.route("nope") == .unknownFolder)
    }

    @Test func qualifiedJoinsTargets() {
        #expect(MemberLocation(fs: "gdrive:Work", remote: "a/b", prefix: "docs").qualified == "gdrive:Work/a/b")
        #expect(MemberLocation(fs: "photos:", remote: "x", prefix: "pics").qualified == "photos:x")
        #expect(MemberLocation(fs: "/Volumes/x/p", remote: "a", prefix: "local").qualified == "/Volumes/x/p/a")
        #expect(
            MemberLocation(fs: ":s3,provider=AWS:bucket", remote: "a", prefix: "s3").qualified
                == ":s3,provider=AWS:bucket/a"
        )
        #expect(MemberLocation(fs: "gdrive:Work", remote: "", prefix: "docs").qualified == "gdrive:Work")
        #expect(MemberLocation(fs: "photos:", remote: "", prefix: "pics").qualified == "photos:")
        #expect(MemberLocation(fs: "/Volumes/x/p", remote: "", prefix: "local").qualified == "/Volumes/x/p")
        #expect(MemberLocation(fs: "/Volumes/x/p/", remote: "a", prefix: "local").qualified == "/Volumes/x/p/a")
        #expect(MemberLocation(fs: "gdrive:Work/", remote: "a", prefix: "docs").qualified == "gdrive:Work/a")
    }

    @Test func domainPathMapsBack() {
        let member = MemberLocation(fs: "gdrive:Work", remote: "a", prefix: "docs")
        #expect(member.domainPath("a/x") == "docs/a/x")
        #expect(member.domainPath("") == "docs")

        let whole = MemberLocation(fs: "gdrive:", remote: "a", prefix: "")
        #expect(whole.domainPath("a/x") == "a/x")
        #expect(whole.domainPath("") == "")
    }

    @Test func folderNamesKeptExactly() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: [
                    "My Drive": "gdrive:Work",
                    "über": "s3:bucket",
                ]
            ),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)
        let driveRoute = router.route("My Drive/notes/a.txt")
        #expect(driveRoute == .member(MemberLocation(fs: "gdrive:Work", remote: "notes/a.txt", prefix: "My Drive")))
        if case .member(let loc) = driveRoute {
            #expect(loc.domainPath("notes/a.txt") == "My Drive/notes/a.txt")
        }

        let unicodeRoute = router.route("über/café.pdf")
        #expect(unicodeRoute == .member(MemberLocation(fs: "s3:bucket", remote: "café.pdf", prefix: "über")))
        if case .member(let loc) = unicodeRoute {
            #expect(loc.domainPath("café.pdf") == "über/café.pdf")
        }
    }

    @Test func nestedCombineResolves() {
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["in": "inner:"]),
            "inner": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["x": "gdrive:X"]),
        ]
        let router = MemberRouter(remoteName: "outer", entries: entries)
        #expect(router.route("in") == .topLevel(folder: "in"))
        #expect(router.route("in/x") == .topLevel(folder: "in/x"))
        #expect(
            router.route("in/x/f")
                == .member(MemberLocation(fs: "gdrive:X", remote: "f", prefix: "in/x"))
        )
        #expect(router.route("in/missing/f") == .unknownFolder)
    }

    @Test func nestedHopLimitAndCycle() {
        // Chain of 5 combines: c1 -> c2 -> c3 -> c4 -> c5 -> leaf:
        let chainEntries: [String: CloudCapabilities.Entry] = [
            "c1": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f1": "c2:"]),
            "c2": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f2": "c3:"]),
            "c3": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f3": "c4:"]),
            "c4": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f4": "c5:"]),
            "c5": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f5": "leaf:"]),
        ]
        let chainRouter = MemberRouter(remoteName: "c1", entries: chainEntries)
        // Stops after 4 hops: c1(1)->c2(2)->c3(3)->c4(4), returning c5: as fs.
        #expect(
            chainRouter.route("f1/f2/f3/f4/f5/file.txt")
                == .member(MemberLocation(fs: "c5:", remote: "f5/file.txt", prefix: "f1/f2/f3/f4"))
        )

        // Cycle: a -> b -> a
        let cycleEntries: [String: CloudCapabilities.Entry] = [
            "a": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "b:"]),
            "b": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "a:"]),
        ]
        let cycleRouter = MemberRouter(remoteName: "a", entries: cycleEntries)
        #expect(
            cycleRouter.route("m/m/file.txt")
                == .member(MemberLocation(fs: "a:", remote: "file.txt", prefix: "m/m"))
        )
    }

    @Test func bypassPoint() {
        let entries: [String: CloudCapabilities.Entry] = [
            "routed": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["docs": "gdrive:"]),
            "empty": .init(shareLinks: false, fixedTopLevel: true, memberTargets: [:]),
            "unrouted": .init(shareLinks: false, fixedTopLevel: true, memberTargets: nil),
            "plain": .init(shareLinks: true, fixedTopLevel: false),
        ]
        #expect(MemberRouter.routesMembers(of: "routed", entries: entries))
        #expect(!MemberRouter.routesMembers(of: "empty", entries: entries))
        #expect(!MemberRouter.routesMembers(of: "unrouted", entries: entries))
        #expect(!MemberRouter.routesMembers(of: "plain", entries: entries))
        #expect(!MemberRouter.routesMembers(of: "missing", entries: entries))
    }

    @Test func listingTargetCoversWholeRootMemberAndNested() {
        let plainEntries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, fixedTopLevel: false),
        ]
        let plain = MemberRouter(remoteName: "gdrive", entries: plainEntries)
        #expect(plain.listingTarget("") == .location(MemberLocation(fs: "gdrive:", remote: "", prefix: "")))
        #expect(plain.listingTarget("a/b") == .location(MemberLocation(fs: "gdrive:", remote: "a/b", prefix: "")))

        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["pics": "photos:", "docs": "gdrive:Work", "in": "inner:"]
            ),
            "inner": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["y": "photos:", "x": "gdrive:X"]
            ),
        ]
        let router = MemberRouter(remoteName: "outer", entries: entries)
        #expect(router.listingTarget("") == .virtualFolders(prefix: "", folders: ["docs", "in", "pics"]))
        #expect(router.listingTarget("docs") == .location(MemberLocation(fs: "gdrive:Work", remote: "", prefix: "docs")))
        #expect(router.listingTarget("docs/a") == .location(MemberLocation(fs: "gdrive:Work", remote: "a", prefix: "docs")))
        #expect(router.listingTarget("pics") == .location(MemberLocation(fs: "photos:", remote: "", prefix: "pics")))
        #expect(router.listingTarget("nope") == .unknownFolder)
        #expect(router.listingTarget("nope/a") == .unknownFolder)

        #expect(router.listingTarget("in") == .virtualFolders(prefix: "in", folders: ["x", "y"]))
        #expect(router.listingTarget("in/x") == .location(MemberLocation(fs: "gdrive:X", remote: "", prefix: "in/x")))
        #expect(router.listingTarget("in/x/sub") == .location(MemberLocation(fs: "gdrive:X", remote: "sub", prefix: "in/x")))
        #expect(router.listingTarget("in/missing") == .unknownFolder)
    }

    @Test func nestedCombineWithSubpathTarget() {
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: [
                    "sub": "inner:x/deep",
                    "exact": "inner:x",
                    "bad": "inner:missing",
                ]
            ),
            "inner": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["x": "gdrive:X"]
            ),
        ]
        let router = MemberRouter(remoteName: "outer", entries: entries)

        #expect(router.route("sub") == .topLevel(folder: "sub"))
        #expect(
            router.route("sub/file.txt")
                == .member(MemberLocation(fs: "gdrive:X/deep", remote: "file.txt", prefix: "sub"))
        )
        #expect(
            router.listingTarget("sub")
                == .location(MemberLocation(fs: "gdrive:X/deep", remote: "", prefix: "sub"))
        )
        #expect(
            router.listingTarget("sub/a")
                == .location(MemberLocation(fs: "gdrive:X/deep", remote: "a", prefix: "sub"))
        )

        #expect(
            router.route("exact/file.txt")
                == .member(MemberLocation(fs: "gdrive:X", remote: "file.txt", prefix: "exact"))
        )
        #expect(
            router.listingTarget("exact")
                == .location(MemberLocation(fs: "gdrive:X", remote: "", prefix: "exact"))
        )

        #expect(router.route("bad") == .topLevel(folder: "bad"))
        #expect(router.route("bad/file.txt") == .unknownFolder)
        #expect(router.listingTarget("bad") == .unknownFolder)
        #expect(router.listingTarget("bad/a") == .unknownFolder)
    }

    @Test func localAndOnTheFlyTargetsRouteAndList() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: [
                    "local": "/Volumes/x/dir",
                    "s3": ":s3,provider=AWS:bucket",
                ]
            ),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)

        #expect(router.route("local") == .topLevel(folder: "local"))
        #expect(
            router.route("local/a/b.txt")
                == .member(MemberLocation(fs: "/Volumes/x/dir", remote: "a/b.txt", prefix: "local"))
        )
        #expect(
            router.listingTarget("local")
                == .location(MemberLocation(fs: "/Volumes/x/dir", remote: "", prefix: "local"))
        )
        #expect(
            router.listingTarget("local/a")
                == .location(MemberLocation(fs: "/Volumes/x/dir", remote: "a", prefix: "local"))
        )

        #expect(router.route("s3") == .topLevel(folder: "s3"))
        #expect(
            router.route("s3/k/v")
                == .member(MemberLocation(fs: ":s3,provider=AWS:bucket", remote: "k/v", prefix: "s3"))
        )
        #expect(
            router.listingTarget("s3")
                == .location(MemberLocation(fs: ":s3,provider=AWS:bucket", remote: "", prefix: "s3"))
        )
        #expect(
            router.listingTarget("s3/k")
                == .location(MemberLocation(fs: ":s3,provider=AWS:bucket", remote: "k", prefix: "s3"))
        )
    }

    @Test func listingTargetRespectsHopLimitAndCycle() {
        let chainEntries: [String: CloudCapabilities.Entry] = [
            "c1": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f1": "c2:"]),
            "c2": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f2": "c3:"]),
            "c3": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f3": "c4:"]),
            "c4": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f4": "c5:"]),
            "c5": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["f5": "leaf:"]),
        ]
        let chainRouter = MemberRouter(remoteName: "c1", entries: chainEntries)
        #expect(chainRouter.listingTarget("f1/f2/f3") == .virtualFolders(prefix: "f1/f2/f3", folders: ["f4"]))
        #expect(
            chainRouter.listingTarget("f1/f2/f3/f4")
                == .location(MemberLocation(fs: "c5:", remote: "", prefix: "f1/f2/f3/f4"))
        )

        let cycleEntries: [String: CloudCapabilities.Entry] = [
            "a": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "b:"]),
            "b": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "a:"]),
        ]
        let cycleRouter = MemberRouter(remoteName: "a", entries: cycleEntries)
        #expect(
            cycleRouter.listingTarget("m/m")
                == .location(MemberLocation(fs: "a:", remote: "", prefix: "m/m"))
        )
    }

    @Test func topLevelFoldersAreFoundAtEveryDepth() {
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["docs": "gdrive:Work", "in": "inner:"]),
            "inner": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["x": "gdrive:X"]),
        ]
        let router = MemberRouter(remoteName: "outer", entries: entries)
        #expect(router.isTopLevelFolder("docs"))
        #expect(router.isTopLevelFolder("in"))
        #expect(router.isTopLevelFolder("in/x"))
        #expect(!router.isTopLevelFolder("in/x/y"))
        #expect(!router.isTopLevelFolder("docs/a"))
        #expect(!router.isTopLevelFolder("nope"))
        #expect(!MemberRouter(remoteName: "gdrive", entries: entries).isTopLevelFolder("a"))
    }

    @Test func theOneLocationIsRoutedEvenWithoutMembers() {
        let entries: [String: CloudCapabilities.Entry] = [
            "#clouds": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: [:], memberTargets: [:]),
            "work": .init(shareLinks: false, fixedTopLevel: true, memberTargets: [:]),
        ]
        #expect(MemberRouter(remoteName: "#clouds", entries: entries).route("") == .root)
        #expect(MemberRouter(remoteName: "#clouds", entries: entries).route("a") == .unknownFolder)
        #expect(!MemberRouter(remoteName: "work", entries: entries).isRouted)
    }
}
