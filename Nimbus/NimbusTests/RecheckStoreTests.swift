import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@Suite("Recheck store")
struct RecheckStoreTests {
    private let store = RecheckStore(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("rechecks-\(UUID().uuidString)", isDirectory: true))

    @Test func keepsItemsPerLocationUntilRemoved() throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        #expect(store.items(domain: "a/b").isEmpty)
        try store.add(["a/b:x", "a/b:y"], domain: "a/b")
        try store.add(["a/b:z"], domain: "a/b")
        try store.add(["other:x"], domain: "other")
        try store.remove(["a/b:x", "a/b:unknown"], domain: "a/b")
        #expect(store.items(domain: "a/b") == ["a/b:y", "a/b:z"])
        #expect(store.items(domain: "other") == ["other:x"])
    }
}

@Suite("Recheck pass")
struct RecheckTests {
    /// Folder path to the names in it; a folder that isn't here can't be listed.
    private func run(
        _ items: Set<String>, domain: String = "c", folderLimit: Int = 20, cloud: [String: [String]],
        failure: any Error = URLError(.notConnectedToInternet)
    ) async -> Recheck.Outcome {
        await Recheck.run(items, domain: domain, folderLimit: folderLimit, list: { folder in
            guard let names = cloud[folder] else { throw failure }
            return names.map { name in
                let path = folder.isEmpty ? name : "\(folder)/\(name)"
                return FileItem(path: path, name: name, size: 1, mimeType: "", modTime: nil, isDir: false,
                                fileID: nil, qualifiedRemotePath: path)
            }
        }, uploads: { [] })
    }

    @Test func onlyWhatTheCloudLacksIsGone() async {
        let items: Set = ["c:top.docx", "c:kept.docx", "c:a/b/deep.docx"]
        let outcome = await run(items, cloud: ["": ["kept.docx"], "a/b": ["other.docx"]])
        #expect(outcome == .init(gone: ["c:top.docx", "c:a/b/deep.docx"], settled: items))
    }

    @Test(arguments: [true, false])
    func anItemWhoseUploadEndsOrBeginsDuringTheListingIsNeverGone(uploadingFirst: Bool) async {
        var listed = false
        let outcome = await Recheck.run(["c:new.docx"], domain: "c", list: { _ in
            listed = true
            return []
        }, uploads: { listed != uploadingFirst ? ["c:new.docx"] : [] })
        #expect(outcome == .init(gone: [], settled: ["c:new.docx"]))
    }

    @Test func anOutageEndsThePassAndKeepsTheItems() async {
        var calls = 0
        let outcome = await Recheck.run(["c:a/x.docx", "c:b/y.docx"], domain: "c", list: { _ in
            calls += 1
            throw URLError(.notConnectedToInternet)
        }, uploads: { [] })
        #expect(outcome == .init())
        #expect(calls == 1)
    }

    @Test(arguments: [
        DomainFSRefusal.unknownFolder as any Error,
        RcloneError.requestFailed(status: 500, message: "error in ListJSON: directory not found"),
        RcloneError.requestFailed(status: 500, message: "is a file not a directory"),
    ])
    func aMissingFolderSettlesItsItemsWithoutReportingThem(_ failure: any Error) async {
        #expect(await run(["c:a/x.docx"], cloud: [:], failure: failure) == .init(gone: [], settled: ["c:a/x.docx"]))
    }

    @Test func aPassListsALimitedNumberOfFolders() async {
        let items = Set((1...5).map { "c:\($0)/x.docx" })
        let cloud = Dictionary(uniqueKeysWithValues: (1...5).map { ("\($0)", [String]()) })
        let outcome = await run(items, folderLimit: 2, cloud: cloud)
        #expect(outcome.settled.count == 2)
        #expect(outcome.gone == outcome.settled)
    }

    @Test func aMemberOfTheOneLocationIsListedThroughItsFolder() async {
        let gone = OneLocation.identifier(remote: "gdrive", path: "x.docx")
        let kept = OneLocation.identifier(remote: "gdrive", path: "y.docx")
        let outcome = await run([gone, kept], domain: OneLocation.domain, cloud: ["gdrive": ["y.docx"]])
        #expect(outcome == .init(gone: [gone], settled: [gone, kept]))
    }

    @Test func anIdentifierOfAnotherLocationIsDroppedUnreported() async {
        #expect(await run(["d:x.docx", "temporary-id"], cloud: ["": []])
                == .init(gone: [], settled: ["d:x.docx", "temporary-id"]))
    }
}
