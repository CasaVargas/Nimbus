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
        #expect(router.routing("a/b").route == .whole(MemberLocation(fs: "gdrive:", remote: "a/b", prefix: "")))
        #expect(router.routing("").route == .whole(MemberLocation(fs: "gdrive:", remote: "", prefix: "")))
    }

    @Test func combineWithoutTargetsIsWhole() {
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: ["docs": "gdrive"], memberTargets: nil),
        ]
        let router = MemberRouter(remoteName: "work", entries: entries)
        #expect(router.topLevelFolders.isEmpty)
        #expect(router.routing("docs/a").route == .whole(MemberLocation(fs: "work:", remote: "docs/a", prefix: "")))
        #expect(router.routing("").route == .whole(MemberLocation(fs: "work:", remote: "", prefix: "")))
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
        #expect(router.routing("").route == .root)
        #expect(router.routing("docs").route == .topLevel(folder: "docs"))
        #expect(router.routing("pics").route == .topLevel(folder: "pics"))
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
            router.routing("docs/a/b").route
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
            router.routing("pics/x").route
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
        #expect(router.routing("nope/x").route == .unknownFolder)
        #expect(router.routing("nope").route == .unknownFolder)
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
        let driveRoute = router.routing("My Drive/notes/a.txt").route
        #expect(driveRoute == .member(MemberLocation(fs: "gdrive:Work", remote: "notes/a.txt", prefix: "My Drive")))
        if case .member(let loc) = driveRoute {
            #expect(loc.domainPath("notes/a.txt") == "My Drive/notes/a.txt")
        }

        let unicodeRoute = router.routing("über/café.pdf").route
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
        #expect(router.routing("in").route == .topLevel(folder: "in"))
        #expect(router.routing("in/x").route == .topLevel(folder: "in/x"))
        #expect(
            router.routing("in/x/f").route
                == .member(MemberLocation(fs: "gdrive:X", remote: "f", prefix: "in/x"))
        )
        #expect(router.routing("in/missing/f").route == .unknownFolder)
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
        // Five combines deep now routes to the leaf (was handed to rclone at c5: with 4 hops).
        #expect(
            chainRouter.routing("f1/f2/f3/f4/f5/file.txt").route
                == .member(MemberLocation(fs: "leaf:", remote: "file.txt", prefix: "f1/f2/f3/f4/f5"))
        )

        // Past `maxHops` (8) a chain stops as a chain past 4 did: c1..c8 are followed,
        // c9: is handed to rclone with the rest of the path.
        var deepEntries: [String: CloudCapabilities.Entry] = [:]
        for level in 1...10 {
            deepEntries["c\(level)"] = .init(
                shareLinks: false, fixedTopLevel: true, memberTargets: ["f\(level)": "c\(level + 1):"])
        }
        let deepRouter = MemberRouter(remoteName: "c1", entries: deepEntries)
        #expect(
            deepRouter.routing("f1/f2/f3/f4/f5/f6/f7/f8/f9/file.txt").route
                == .member(MemberLocation(fs: "c9:", remote: "f9/file.txt", prefix: "f1/f2/f3/f4/f5/f6/f7/f8"))
        )
        #expect(deepRouter.routing("f1/f2/f3/f4/f5/f6/f7/f8/f9/file.txt").leaf == .unresolved)

        // Cycle: a -> b -> a
        let cycleEntries: [String: CloudCapabilities.Entry] = [
            "a": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "b:"]),
            "b": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "a:"]),
        ]
        let cycleRouter = MemberRouter(remoteName: "a", entries: cycleEntries)
        #expect(
            cycleRouter.routing("m/m/file.txt").route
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
        #expect(plain.listing("").target == .location(MemberLocation(fs: "gdrive:", remote: "", prefix: "")))
        #expect(plain.listing("a/b").target == .location(MemberLocation(fs: "gdrive:", remote: "a/b", prefix: "")))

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
        #expect(router.listing("").target == .virtualFolders(prefix: "", folders: ["docs", "in", "pics"]))
        #expect(router.listing("docs").target == .location(MemberLocation(fs: "gdrive:Work", remote: "", prefix: "docs")))
        #expect(router.listing("docs/a").target == .location(MemberLocation(fs: "gdrive:Work", remote: "a", prefix: "docs")))
        #expect(router.listing("pics").target == .location(MemberLocation(fs: "photos:", remote: "", prefix: "pics")))
        #expect(router.listing("nope").target == .unknownFolder)
        #expect(router.listing("nope/a").target == .unknownFolder)

        #expect(router.listing("in").target == .virtualFolders(prefix: "in", folders: ["x", "y"]))
        #expect(router.listing("in/x").target == .location(MemberLocation(fs: "gdrive:X", remote: "", prefix: "in/x")))
        #expect(router.listing("in/x/sub").target == .location(MemberLocation(fs: "gdrive:X", remote: "sub", prefix: "in/x")))
        #expect(router.listing("in/missing").target == .unknownFolder)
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

        #expect(router.routing("sub").route == .topLevel(folder: "sub"))
        #expect(
            router.routing("sub/file.txt").route
                == .member(MemberLocation(fs: "gdrive:X/deep", remote: "file.txt", prefix: "sub"))
        )
        #expect(
            router.listing("sub").target
                == .location(MemberLocation(fs: "gdrive:X/deep", remote: "", prefix: "sub"))
        )
        #expect(
            router.listing("sub/a").target
                == .location(MemberLocation(fs: "gdrive:X/deep", remote: "a", prefix: "sub"))
        )

        #expect(
            router.routing("exact/file.txt").route
                == .member(MemberLocation(fs: "gdrive:X", remote: "file.txt", prefix: "exact"))
        )
        #expect(
            router.listing("exact").target
                == .location(MemberLocation(fs: "gdrive:X", remote: "", prefix: "exact"))
        )

        #expect(router.routing("bad").route == .topLevel(folder: "bad"))
        #expect(router.routing("bad/file.txt").route == .unknownFolder)
        #expect(router.listing("bad").target == .unknownFolder)
        #expect(router.listing("bad/a").target == .unknownFolder)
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

        #expect(router.routing("local").route == .topLevel(folder: "local"))
        #expect(
            router.routing("local/a/b.txt").route
                == .member(MemberLocation(fs: "/Volumes/x/dir", remote: "a/b.txt", prefix: "local"))
        )
        #expect(
            router.listing("local").target
                == .location(MemberLocation(fs: "/Volumes/x/dir", remote: "", prefix: "local"))
        )
        #expect(
            router.listing("local/a").target
                == .location(MemberLocation(fs: "/Volumes/x/dir", remote: "a", prefix: "local"))
        )

        #expect(router.routing("s3").route == .topLevel(folder: "s3"))
        #expect(
            router.routing("s3/k/v").route
                == .member(MemberLocation(fs: ":s3,provider=AWS:bucket", remote: "k/v", prefix: "s3"))
        )
        #expect(
            router.listing("s3").target
                == .location(MemberLocation(fs: ":s3,provider=AWS:bucket", remote: "", prefix: "s3"))
        )
        #expect(
            router.listing("s3/k").target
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
        #expect(chainRouter.listing("f1/f2/f3").target == .virtualFolders(prefix: "f1/f2/f3", folders: ["f4"]))
        // Within `maxHops` (8) the fifth combine is virtual too, as the shallower ones are.
        #expect(chainRouter.listing("f1/f2/f3/f4").target == .virtualFolders(prefix: "f1/f2/f3/f4", folders: ["f5"]))
        #expect(
            chainRouter.listing("f1/f2/f3/f4/f5").target
                == .location(MemberLocation(fs: "leaf:", remote: "", prefix: "f1/f2/f3/f4/f5"))
        )

        let cycleEntries: [String: CloudCapabilities.Entry] = [
            "a": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "b:"]),
            "b": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["m": "a:"]),
        ]
        let cycleRouter = MemberRouter(remoteName: "a", entries: cycleEntries)
        #expect(
            cycleRouter.listing("m/m").target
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
        #expect(MemberRouter(remoteName: "#clouds", entries: entries).routing("").route == .root)
        #expect(MemberRouter(remoteName: "#clouds", entries: entries).routing("a").route == .unknownFolder)
        #expect(!MemberRouter(remoteName: "work", entries: entries).isRouted)
    }
}
