import Testing
import Foundation
import RcloneKit
import os
@testable import Nimbus

private final class FakeDomainRclone: DomainRclone, @unchecked Sendable {
    enum Call: Equatable, Sendable {
        case listFiles(fs: String, remote: String, timeout: TimeInterval?)
        case item(fs: String, remote: String)
        case search(fs: String, query: String)
        case combineUpstreams(fs: String)
    }

    struct State: Sendable {
        var calls: [Call] = []
        var listResults: [String: Result<[FileItem], any Error>] = [:]
        var itemResults: [String: Result<FileItem?, any Error>] = [:]
        var searchResults: [String: Result<[FileItem], any Error>] = [:]
        var combineUpstreamsResults: [String: Result<[CombineUpstream]?, any Error>] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var calls: [Call] {
        state.withLock { $0.calls }
    }

    func stubList(fs: String, remote: String, result: Result<[FileItem], any Error>) {
        state.withLock { $0.listResults["\(fs)|\(remote)"] = result }
    }

    func stubItem(fs: String, remote: String, result: Result<FileItem?, any Error>) {
        state.withLock { $0.itemResults["\(fs)|\(remote)"] = result }
    }

    func stubSearch(fs: String, result: Result<[FileItem], any Error>) {
        state.withLock { $0.searchResults[fs] = result }
    }

    func stubCombineUpstreams(fs: String, result: Result<[CombineUpstream]?, any Error>) {
        state.withLock { $0.combineUpstreamsResults[fs] = result }
    }

    func listFiles(fs: String, remote: String, timeout: TimeInterval?) async throws -> [FileItem] {
        let result = state.withLock { state -> Result<[FileItem], any Error> in
            state.calls.append(.listFiles(fs: fs, remote: remote, timeout: timeout))
            return state.listResults["\(fs)|\(remote)"] ?? .success([])
        }
        return try result.get()
    }

    func item(fs: String, remote: String) async throws -> FileItem? {
        let result = state.withLock { state -> Result<FileItem?, any Error> in
            state.calls.append(.item(fs: fs, remote: remote))
            return state.itemResults["\(fs)|\(remote)"] ?? .success(nil)
        }
        return try result.get()
    }

    func search(fs: String, query: String) async throws -> [FileItem] {
        let result = state.withLock { state -> Result<[FileItem], any Error> in
            state.calls.append(.search(fs: fs, query: query))
            return state.searchResults[fs] ?? .success([])
        }
        return try result.get()
    }

    /// As `RcloneClient` does: one hop through a combine given at its root.
    func publicLinkLocation(fs: String, remote: String) async throws -> (fs: String, remote: String) {
        guard let upstreams = try await combineUpstreams(fs: fs),
              let located = CombineUpstreams.locate(remote, in: upstreams) else {
            return (fs, remote)
        }
        return (located.upstream.target, located.remote)
    }

    func combineUpstreams(fs: String) async throws -> [CombineUpstream]? {
        let result = state.withLock { state -> Result<[CombineUpstream]?, any Error> in
            state.calls.append(.combineUpstreams(fs: fs))
            return state.combineUpstreamsResults[fs] ?? .success(nil)
        }
        return try result.get()
    }
}

private enum FakeSearchError: Error, Equatable {
    case memberDown
}

@Suite("DomainFS")
struct DomainFSTests {
    private static func makeFile(
        path: String,
        name: String? = nil,
        size: Int64 = 42,
        isDir: Bool = false,
        modTime: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        fileID: String? = "id-1",
        qualifiedRemotePath: String? = nil
    ) -> FileItem {
        let resolvedName = name ?? (path as NSString).lastPathComponent
        return FileItem(
            path: path,
            name: resolvedName,
            size: size,
            mimeType: isDir ? "inode/directory" : "text/plain",
            modTime: modTime,
            isDir: isDir,
            fileID: fileID,
            qualifiedRemotePath: qualifiedRemotePath ?? path
        )
    }

    @Test func listMapsMemberPathsBack() async throws {
        let fake = FakeDomainRclone()
        let mod = Date(timeIntervalSince1970: 1_700_000_123)
        fake.stubList(fs: "gdrive:Work", remote: "a", result: .success([
            Self.makeFile(path: "a/x", name: "x", size: 99, modTime: mod, fileID: "f1"),
        ]))
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["docs": "gdrive:Work"]),
        ]
        let fs = DomainFS(client: fake, remoteName: "work", entries: entries)

        let items = try await fs.list("docs/a")
        #expect(fake.calls == [.listFiles(fs: "gdrive:Work", remote: "a", timeout: DomainFS.listTimeout)])
        #expect(items.count == 1)
        #expect(items[0].path == "docs/a/x")
        #expect(items[0].name == "x")
        #expect(items[0].size == 99)
        #expect(items[0].modTime == mod)
        #expect(items[0].fileID == "f1")
        #expect(items[0].qualifiedRemotePath == "work:docs/a/x")
    }

    @Test func rootListedWithoutRclone() async throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["pics": "photos:", "docs": "gdrive:Work"]
            ),
        ]
        let fs = DomainFS(client: fake, remoteName: "work", entries: entries)

        let items = try await fs.list("")
        #expect(fake.calls.isEmpty)
        #expect(items.map(\.path) == ["docs", "pics"])
        #expect(items.map(\.name) == ["docs", "pics"])
        #expect(items.allSatisfy {
            $0.isDir
                && $0.size == -1
                && $0.mimeType == "inode/directory"
                && $0.modTime == DomainFS.defaultSynthesizedModTime
        })
        #expect(items.map(\.qualifiedRemotePath) == ["work:docs", "work:pics"])
    }

    @Test func topLevelItemWithoutRclone() async throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["docs": "gdrive:Work"]),
        ]
        let fs = DomainFS(client: fake, remoteName: "work", entries: entries)

        let docs = try await fs.item("docs")
        #expect(docs?.path == "docs")
        #expect(docs?.name == "docs")
        #expect(docs?.isDir == true)
        #expect(docs?.qualifiedRemotePath == "work:docs")

        let nope = try await fs.item("nope")
        #expect(nope == nil)
        #expect(fake.calls.isEmpty)
    }

    @Test func topLevelWritesRefusedWithoutRclone() throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["docs": "gdrive:Work"]),
        ]
        let fs = DomainFS(client: fake, remoteName: "work", entries: entries)

        #expect(throws: DomainFSRefusal.fixedTopLevel) {
            _ = try fs.location("")
        }
        #expect(throws: DomainFSRefusal.fixedTopLevel) {
            _ = try fs.location("docs")
        }
        #expect(throws: DomainFSRefusal.unknownFolder) {
            _ = try fs.location("nope/x")
        }
        #expect(try fs.refusesWrite(at: "") == true)
        #expect(try fs.refusesWrite(at: "docs") == true)
        #expect(try fs.refusesWrite(at: "docs/a") == false)
        #expect(fake.calls.isEmpty)
    }

    @Test func noEntryFallsBackToWhole() async throws {
        let fake = FakeDomainRclone()
        let raw = Self.makeFile(path: "docs", name: "docs", isDir: true, qualifiedRemotePath: "docs")
        fake.stubList(fs: "work:", remote: "", result: .success([raw]))
        let fs = DomainFS(client: fake, remoteName: "work", entries: [:])

        #expect(!fs.isRouted)
        #expect(try fs.refusesWrite(at: "docs") == nil)
        let items = try await fs.list("")
        #expect(fake.calls == [.listFiles(fs: "work:", remote: "", timeout: DomainFS.listTimeout)])
        #expect(items.count == 1)
        #expect(items[0].path == "docs")
        #expect(items[0].qualifiedRemotePath == "docs")
    }

    @Test func wholeDomainUnchanged() async throws {
        let fake = FakeDomainRclone()
        let file = Self.makeFile(path: "a/b.txt", name: "b.txt", qualifiedRemotePath: "a/b.txt")
        fake.stubList(fs: "gdrive:", remote: "a", result: .success([file]))
        fake.stubItem(fs: "gdrive:", remote: "a/b.txt", result: .success(file))
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, fixedTopLevel: false),
        ]
        let fs = DomainFS(client: fake, remoteName: "gdrive", entries: entries)

        #expect(!fs.isRouted)
        #expect(try fs.refusesWrite(at: "a") == nil)
        #expect(try fs.location("a/b.txt") == MemberLocation(fs: "gdrive:", remote: "a/b.txt", prefix: ""))
        let listed = try await fs.list("a")
        #expect(listed.map(\.path) == ["a/b.txt"])
        let stat = try await fs.item("a/b.txt")
        #expect(stat?.path == "a/b.txt")
        #expect(fake.calls == [
            .listFiles(fs: "gdrive:", remote: "a", timeout: DomainFS.listTimeout),
            .item(fs: "gdrive:", remote: "a/b.txt"),
        ])
    }

    @Test func synthesizedFolderDatesAreStableAndWholeSecond() async throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work", "in": "inner:"]
            ),
            "inner": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["x": "gdrive:X"]
            ),
        ]

        // Default static timestamp is non-nil, whole-second, and stable across instances and calls.
        #expect(DomainFS.defaultSynthesizedModTime.timeIntervalSince1970.truncatingRemainder(dividingBy: 1) == 0)
        let defaultA = DomainFS(client: fake, remoteName: "outer", entries: entries)
        let defaultB = DomainFS(client: fake, remoteName: "outer", entries: entries)
        let firstRoot = try await defaultA.list("")
        let secondRoot = try await defaultB.list("")
        #expect(firstRoot.map(\.modTime) == secondRoot.map(\.modTime))
        #expect(firstRoot.allSatisfy { $0.modTime == DomainFS.defaultSynthesizedModTime })

        // Injected timestamp (truncated to whole seconds) applies to root, top-level, and nested virtual folders.
        let expected = Date(timeIntervalSince1970: 1_700_000_500)
        let injected = Date(timeIntervalSince1970: 1_700_000_500.75)
        let fs = DomainFS(client: fake, remoteName: "outer", entries: entries, synthesizedModTime: injected)

        let rootFirst = try await fs.list("")
        let rootSecond = try await fs.list("")
        #expect(rootFirst.allSatisfy { $0.modTime == expected })
        #expect(rootSecond.map(\.modTime) == rootFirst.map(\.modTime))

        let nestedFirst = try await fs.list("in")
        let nestedSecond = try await fs.list("in")
        #expect(nestedFirst.map(\.modTime) == [expected])
        #expect(nestedSecond.map(\.modTime) == nestedFirst.map(\.modTime))

        #expect(try await fs.item("")?.modTime == expected)
        #expect(try await fs.item("docs")?.modTime == expected)
        #expect(try await fs.item("in/x")?.modTime == expected)
        #expect(fake.calls.isEmpty)
    }

    @Test func refusesCreateChecksCombineRoots() throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work", "in": "inner:"]
            ),
            "inner": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["x": "gdrive:X"]
            ),
        ]
        let routed = DomainFS(client: fake, remoteName: "outer", entries: entries)
        #expect(try routed.refusesCreate(in: "") == true)
        #expect(try routed.refusesCreate(in: "docs") == false)
        #expect(try routed.refusesCreate(in: "docs/sub") == false)
        #expect(try routed.refusesCreate(in: "in") == true)
        #expect(try routed.refusesCreate(in: "in/x") == false)

        let unrouted = DomainFS(client: fake, remoteName: "outer", entries: [:])
        #expect(try unrouted.refusesCreate(in: "") == nil)
        #expect(try unrouted.refusesCreate(in: "docs") == nil)
    }

    @Test func listMemberRootNestedRootAndUnknown() async throws {
        let fake = FakeDomainRclone()
        let stamp = Date(timeIntervalSince1970: 1_700_000_900)
        fake.stubList(fs: "gdrive:Work", remote: "", result: .success([
            Self.makeFile(path: "report.pdf", name: "report.pdf"),
        ]))
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work", "in": "inner:"]
            ),
            "inner": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["x": "gdrive:X", "y": "photos:"]
            ),
        ]
        let fs = DomainFS(client: fake, remoteName: "outer", entries: entries, synthesizedModTime: stamp)

        let memberRoot = try await fs.list("docs")
        #expect(fake.calls == [.listFiles(fs: "gdrive:Work", remote: "", timeout: DomainFS.listTimeout)])
        #expect(memberRoot.map(\.path) == ["docs/report.pdf"])
        #expect(memberRoot.map(\.qualifiedRemotePath) == ["outer:docs/report.pdf"])

        let nestedRoot = try await fs.list("in")
        #expect(fake.calls.count == 1)
        #expect(nestedRoot.map(\.path) == ["in/x", "in/y"])
        #expect(nestedRoot.map(\.name) == ["x", "y"])
        #expect(nestedRoot.map(\.qualifiedRemotePath) == ["outer:in/x", "outer:in/y"])
        #expect(nestedRoot.allSatisfy { $0.isDir && $0.modTime == stamp })

        await #expect(throws: DomainFSRefusal.unknownFolder) {
            _ = try await fs.list("nope")
        }
        #expect(fake.calls.count == 1)
    }

    @Test func itemMapsMemberPathAndNestedTopLevel() async throws {
        let fake = FakeDomainRclone()
        let stamp = Date(timeIntervalSince1970: 1_700_000_950)
        let mod = Date(timeIntervalSince1970: 1_700_000_200)
        fake.stubItem(fs: "gdrive:Work", remote: "a/x", result: .success(
            Self.makeFile(path: "a/x", name: "x", size: 77, modTime: mod, fileID: "id-x")
        ))
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work", "in": "inner:"]
            ),
            "inner": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["x": "gdrive:X"]
            ),
        ]
        let fs = DomainFS(client: fake, remoteName: "outer", entries: entries, synthesizedModTime: stamp)

        let memberItem = try await fs.item("docs/a/x")
        #expect(memberItem?.path == "docs/a/x")
        #expect(memberItem?.name == "x")
        #expect(memberItem?.qualifiedRemotePath == "outer:docs/a/x")
        #expect(memberItem?.modTime == mod)
        #expect(fake.calls == [.item(fs: "gdrive:Work", remote: "a/x")])

        let nestedTop = try await fs.item("in/x")
        #expect(nestedTop?.name == "x")
        #expect(nestedTop?.path == "in/x")
        #expect(nestedTop?.isDir == true)
        #expect(nestedTop?.modTime == stamp)
        #expect(nestedTop?.qualifiedRemotePath == "outer:in/x")
        #expect(fake.calls.count == 1)
    }

    @Test func searchUnroutedCombineFansOutPerUpstream() async throws {
        let fake = FakeDomainRclone()
        fake.stubCombineUpstreams(fs: "work:", result: .success([
            CombineUpstream(folder: "docs", target: "gdrive:Work"),
            CombineUpstream(folder: "gone", target: "broken:"),
        ]))
        fake.stubSearch(fs: "gdrive:Work", result: .success([
            Self.makeFile(path: "sub/report.pdf", name: "report.pdf"),
        ]))
        fake.stubSearch(fs: "broken:", result: .failure(FakeSearchError.memberDown))

        let fs = DomainFS(client: fake, remoteName: "work", entries: [:])
        let failures = OSAllocatedUnfairLock(initialState: [String]())

        let results = try await fs.search("report") { folder, _ in
            failures.withLock { $0.append(folder) }
        }

        #expect(!fs.isRouted)
        #expect(results.map(\.path) == ["docs/sub/report.pdf"])
        #expect(results.map(\.qualifiedRemotePath) == ["work:docs/sub/report.pdf"])
        #expect(failures.withLock { $0 } == ["gone"])
        #expect(fake.calls.contains(.combineUpstreams(fs: "work:")))
        #expect(!fake.calls.contains(.search(fs: "work:", query: "report")))
    }

    @Test func searchPlainCloudRunsSingleSearch() async throws {
        let fake = FakeDomainRclone()
        fake.stubSearch(fs: "gdrive:", result: .success([
            Self.makeFile(path: "notes.txt", name: "notes.txt", qualifiedRemotePath: "gdrive:notes.txt"),
        ]))
        let entries: [String: CloudCapabilities.Entry] = [
            "gdrive": .init(shareLinks: true, fixedTopLevel: false),
        ]
        let fs = DomainFS(client: fake, remoteName: "gdrive", entries: entries)
        let failures = OSAllocatedUnfairLock(initialState: [String]())

        let results = try await fs.search("notes") { folder, _ in
            failures.withLock { $0.append(folder) }
        }

        #expect(results.map(\.path) == ["notes.txt"])
        #expect(failures.withLock { $0 }.isEmpty)
        #expect(fake.calls == [
            .combineUpstreams(fs: "gdrive:"),
            .search(fs: "gdrive:", query: "notes"),
        ])
    }

    @Test func searchUnroutedCombineUpstreamsErrorAndCancellation() async throws {
        let fake = FakeDomainRclone()
        fake.stubCombineUpstreams(fs: "work:", result: .failure(FakeSearchError.memberDown))
        fake.stubSearch(fs: "work:", result: .success([
            Self.makeFile(path: "fallback.txt", name: "fallback.txt", qualifiedRemotePath: "work:fallback.txt"),
        ]))
        let fs = DomainFS(client: fake, remoteName: "work", entries: [:])

        let results = try await fs.search("fallback") { _, _ in }
        #expect(results.map(\.path) == ["fallback.txt"])
        #expect(fake.calls == [
            .combineUpstreams(fs: "work:"),
            .search(fs: "work:", query: "fallback"),
        ])

        let cancellingFake = FakeDomainRclone()
        cancellingFake.stubCombineUpstreams(fs: "work:", result: .failure(CancellationError()))
        let cancellingFS = DomainFS(client: cancellingFake, remoteName: "work", entries: [:])
        await #expect(throws: CancellationError.self) {
            _ = try await cancellingFS.search("anything") { _, _ in }
        }
        #expect(cancellingFake.calls == [.combineUpstreams(fs: "work:")])
    }

    @Test func searchFansOutPerMember() async throws {
        let fake = FakeDomainRclone()
        fake.stubSearch(fs: "gdrive:Work", result: .success([
            Self.makeFile(path: "sub/report.pdf", name: "report.pdf"),
        ]))
        fake.stubSearch(fs: "broken:", result: .failure(FakeSearchError.memberDown))
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work", "gone": "broken:"]
            ),
        ]
        let fs = DomainFS(client: fake, remoteName: "work", entries: entries)
        let failures = OSAllocatedUnfairLock(initialState: [String]())

        let results = try await fs.search("report") { folder, _ in
            failures.withLock { $0.append(folder) }
        }

        #expect(results.map(\.path) == ["docs/sub/report.pdf"])
        #expect(results.map(\.qualifiedRemotePath) == ["work:docs/sub/report.pdf"])
        #expect(failures.withLock { $0 } == ["gone"])
    }

    @Test func folderMoveBetweenMembers() throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work", "pics": "photos:"]
            ),
        ]
        let fs = DomainFS(client: fake, remoteName: "work", entries: entries)

        let src = try fs.location("docs/a")
        let dst = try fs.location("pics/b")
        #expect(src.qualified == "gdrive:Work/a")
        #expect(dst.qualified == "photos:b")

        let fileSrc = try fs.location("docs/a/note.txt")
        let fileDst = try fs.location("pics/b/note.txt")
        #expect(fileSrc == MemberLocation(fs: "gdrive:Work", remote: "a/note.txt", prefix: "docs"))
        #expect(fileDst == MemberLocation(fs: "photos:", remote: "b/note.txt", prefix: "pics"))
    }

    @Test func alreadyMovedAcrossMembers() async throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "work": .init(
                shareLinks: false,
                fixedTopLevel: true,
                memberTargets: ["docs": "gdrive:Work", "pics": "photos:"]
            ),
        ]
        let fs = DomainFS(client: fake, remoteName: "work", entries: entries)

        // Source gone in docs, destination exists as a directory in pics -> already moved.
        fake.stubItem(fs: "gdrive:Work", remote: "a", result: .success(nil))
        fake.stubItem(fs: "photos:", remote: "b", result: .success(
            Self.makeFile(path: "b", name: "b", size: -1, isDir: true)
        ))
        #expect(try await fs.alreadyMoved(from: "docs/a", to: "pics/b", isDirectory: true))
        #expect(fake.calls == [
            .item(fs: "gdrive:Work", remote: "a"),
            .item(fs: "photos:", remote: "b"),
        ])

        // Type mismatch (expecting a file, destination is a directory) -> not already moved.
        #expect(try await !fs.alreadyMoved(from: "docs/a", to: "pics/b", isDirectory: false))

        // Source still present -> not already moved.
        fake.stubItem(fs: "gdrive:Work", remote: "a", result: .success(
            Self.makeFile(path: "a", name: "a", size: -1, isDir: true)
        ))
        #expect(try await !fs.alreadyMoved(from: "docs/a", to: "pics/b", isDirectory: true))

        // Neither source nor destination exists -> not already moved.
        fake.stubItem(fs: "gdrive:Work", remote: "a", result: .success(nil))
        fake.stubItem(fs: "photos:", remote: "b", result: .success(nil))
        #expect(try await !fs.alreadyMoved(from: "docs/a", to: "pics/b", isDirectory: true))
    }

    // MARK: - The one location

    /// `#clouds` as `CloudCapabilities` publishes it, over a combine member `work`.
    private static let cloudsEntries: [String: CloudCapabilities.Entry] = [
        "#clouds": .init(
            shareLinks: false, fixedTopLevel: true,
            memberRemotes: ["a": "a", "work": "work"], memberTargets: ["a": "a:", "work": "work:"]
        ),
        "work": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["docs": "gdrive:Work"]),
    ]

    @Test func oneLocationRootListsMembersWithoutRclone() async throws {
        let fake = FakeDomainRclone()
        let fs = DomainFS(client: fake, remoteName: "#clouds", entries: Self.cloudsEntries)

        let items = try await fs.list("")
        #expect(items.map(\.path) == ["a", "work"])
        #expect(items.map(\.qualifiedRemotePath) == ["#clouds:a", "#clouds:work"])
        #expect(fake.calls.isEmpty)
    }

    @Test func oneLocationMemberPathsRouteToTheMember() async throws {
        let fake = FakeDomainRclone()
        fake.stubList(fs: "a:", remote: "x", result: .success([Self.makeFile(path: "x/f", name: "f")]))
        let fs = DomainFS(client: fake, remoteName: "#clouds", entries: Self.cloudsEntries)

        let items = try await fs.list("a/x")
        #expect(fake.calls == [.listFiles(fs: "a:", remote: "x", timeout: DomainFS.listTimeout)])
        #expect(items.map(\.path) == ["a/x/f"])
        #expect(items.map(\.qualifiedRemotePath) == ["#clouds:a/x/f"])
    }

    @Test func savedEmptyMembersListNothing() async throws {
        let fake = FakeDomainRclone()
        let entries: [String: CloudCapabilities.Entry] = [
            "#clouds": .init(shareLinks: false, fixedTopLevel: true, memberRemotes: [:], memberTargets: [:]),
        ]
        let fs = DomainFS(client: fake, remoteName: "#clouds", entries: entries)

        #expect(try await fs.list("").isEmpty)
        #expect(try await fs.item("") != nil)
        #expect(try await fs.search("q", onMemberFailure: { _, _ in }).isEmpty)
        #expect(fake.calls.isEmpty)
    }

    @Test func aCombineMemberRoutesThroughItsOwnMembers() async throws {
        let fake = FakeDomainRclone()
        fake.stubList(fs: "gdrive:Work", remote: "f", result: .success([Self.makeFile(path: "f/g", name: "g")]))
        let fs = DomainFS(client: fake, remoteName: "#clouds", entries: Self.cloudsEntries)

        let items = try await fs.list("work/docs/f")
        #expect(fake.calls == [.listFiles(fs: "gdrive:Work", remote: "f", timeout: DomainFS.listTimeout)])
        #expect(items.map(\.path) == ["work/docs/f/g"])
        #expect(try fs.refusesWrite(at: "work/docs") == true)
        #expect(try fs.refusesWrite(at: "work/docs/f") == false)
        #expect(try fs.refusesWrite(at: "work") == true)
    }

    @Test func aLeavingMemberStaysListedAndItsFolderFails() async throws {
        let fake = FakeDomainRclone()
        fake.stubList(fs: "gone:", remote: "", result: .failure(FakeSearchError.memberDown))
        let entries: [String: CloudCapabilities.Entry] = [
            "#clouds": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["gone": "gone:"]),
        ]
        let fs = DomainFS(client: fake, remoteName: "#clouds", entries: entries)

        #expect(try await fs.list("").map(\.path) == ["gone"])
        await #expect(throws: FakeSearchError.memberDown) { _ = try await fs.list("gone") }
        #expect(try await fs.item("gone")?.isDir == true)
        #expect(try await fs.item("gone/x") == nil)
        #expect(fake.calls.contains(.item(fs: "gone:", remote: "x")))
    }

    @Test func refusesMoveChecksSourceDestinationAndItsParent() throws {
        let fs = DomainFS(client: FakeDomainRclone(), remoteName: "#clouds", entries: Self.cloudsEntries)

        #expect(try fs.refusesMove(from: "a/x", to: "a/y", inParent: "a") == false)
        #expect(try fs.refusesMove(from: "a", to: "b", inParent: "") == true)
        #expect(try fs.refusesMove(from: "a/x", to: "x", inParent: "") == true)
        #expect(try fs.refusesMove(from: "a/x", to: "work/x", inParent: "work") == true)
        #expect(try fs.refusesMove(from: "a/x", to: "work/docs/x", inParent: "work/docs") == false)
        let plain = DomainFS(client: FakeDomainRclone(), remoteName: "gdrive", entries: [:])
        #expect(try plain.refusesMove(from: "a", to: "b", inParent: "") == nil)
        let missing = DomainFS(client: FakeDomainRclone(), remoteName: "#clouds", entries: [:])
        #expect(throws: DomainFSRefusal.membersUnavailable) {
            _ = try missing.refusesMove(from: "a", to: "b", inParent: "")
        }
    }

    @Test func withoutMembersEveryEntryPointRefuses() async {
        let fake = FakeDomainRclone()
        let fs = DomainFS(client: fake, remoteName: "#clouds", entries: [:])

        await #expect(throws: DomainFSRefusal.membersUnavailable) { _ = try await fs.list("") }
        await #expect(throws: DomainFSRefusal.membersUnavailable) { _ = try await fs.item("a") }
        await #expect(throws: DomainFSRefusal.membersUnavailable) {
            _ = try await fs.search("q", onMemberFailure: { _, _ in })
        }
        await #expect(throws: DomainFSRefusal.membersUnavailable) {
            _ = try await fs.alreadyMoved(from: "a", to: "b", isDirectory: false)
        }
        #expect(throws: DomainFSRefusal.membersUnavailable) { _ = try fs.location("a/x") }
        #expect(throws: DomainFSRefusal.membersUnavailable) { _ = try fs.refusesWrite(at: "a") }
        #expect(throws: DomainFSRefusal.membersUnavailable) { _ = try fs.refusesCreate(in: "") }
        await #expect(throws: DomainFSRefusal.membersUnavailable) { _ = try await fs.shareLinkLocation("a/x") }
        #expect(fake.calls.isEmpty)
    }

    @Test func aPlainCloudWithNoEntriesStillRoutesWhole() async throws {
        let fake = FakeDomainRclone()
        let fs = DomainFS(client: fake, remoteName: "gdrive", entries: [:])

        #expect(try fs.location("a/b") == MemberLocation(fs: "gdrive:", remote: "a/b", prefix: ""))
        _ = try await fs.list("a")
        #expect(fake.calls == [.listFiles(fs: "gdrive:", remote: "a", timeout: DomainFS.listTimeout)])
    }

    // MARK: - Share link location

    @Test func shareLinkLocationOfAPlainCloudIsItsOwn() async throws {
        let fs = DomainFS(client: FakeDomainRclone(), remoteName: "gdrive", entries: [:])
        let target = try await fs.shareLinkLocation("a/b.pdf")
        #expect(target == ("gdrive:", "a/b.pdf"))
    }

    @Test func shareLinkLocationFollowsRoutedNestedCombines() async throws {
        let entries: [String: CloudCapabilities.Entry] = [
            "outer": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["in": "inner:"]),
            "inner": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["g": "gdrive:Work"]),
        ]
        let fake = FakeDomainRclone()
        let fs = DomainFS(client: fake, remoteName: "outer", entries: entries)
        let target = try await fs.shareLinkLocation("in/g/a.pdf")
        #expect(target == ("gdrive:Work", "a.pdf"))
    }

    @Test func shareLinkLocationTakesOneMoreHopThroughAnUnroutedCombine() async throws {
        let fake = FakeDomainRclone()
        fake.stubCombineUpstreams(fs: "work:", result: .success([CombineUpstream(folder: "docs", target: "gdrive:Work")]))
        let fs = DomainFS(client: fake, remoteName: "#clouds", entries: Self.cloudsEntries.filter { $0.key == "#clouds" })
        let target = try await fs.shareLinkLocation("work/docs/a.pdf")
        #expect(target == ("gdrive:Work", "a.pdf"))
    }

    @Test func shareLinkLocationRefusesTopLevelFolders() async {
        let fs = DomainFS(client: FakeDomainRclone(), remoteName: "#clouds", entries: Self.cloudsEntries)
        await #expect(throws: DomainFSRefusal.fixedTopLevel) { _ = try await fs.shareLinkLocation("a") }
        await #expect(throws: DomainFSRefusal.unknownFolder) { _ = try await fs.shareLinkLocation("nope/x") }
    }
}
