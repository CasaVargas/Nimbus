import Foundation
import Testing
@testable import ResticKit

/// Runs the real restic and rclone against a repository made on the spot.
/// Skipped where either is missing, unless `RESTICKIT_REQUIRE_LIVE` is set
/// (CI sets it, so a broken install there fails instead of skipping).
private enum Tools {
    static let restic = find("restic")
    static let rclone = find("rclone")
    static let isRequired = ProcessInfo.processInfo.environment["RESTICKIT_REQUIRE_LIVE"] != nil
    static var shouldRun: Bool { isRequired || (restic != nil && rclone != nil) }

    private static func find(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return (path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"])
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// A folder with spaces in its name, holding an rclone.conf with one remote,
/// some files, and a repository with a snapshot of them.
private struct Fixture {
    let root: URL
    let environment: [String: String]
    let restic: String
    let rclone: String
    static let password = "pässword 'with' \"quotes\""

    init() async throws {
        restic = try #require(Tools.restic)
        let realRclone = try #require(Tools.rclone)
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("restic kit \(UUID().uuidString)")
        let docs = root.appendingPathComponent("home/docs")
        try fm.createDirectory(at: docs.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("cloud"), withIntermediateDirectories: true)
        rclone = root.appendingPathComponent("rclone").path
        try fm.createSymbolicLink(atPath: rclone, withDestinationPath: realRclone)
        for (name, text) in ["a[1]*.txt": "starred", "a1z.txt": "plain", "sub/deep.txt": "deep"] {
            try Data(text.utf8).write(to: docs.appendingPathComponent(name))
        }
        let config = root.appendingPathComponent("rclone.conf")
        try Data("[My Cloud]\ntype = alias\nremote = \(root.path)/cloud\n".utf8).write(to: config)
        environment = ProcessInfo.processInfo.environment.merging([
            "RCLONE_CONFIG": config.path,
            "RESTIC_CACHE_DIR": root.appendingPathComponent("cache").path,
        ]) { $1 }
        try await write(["init"])
        try await write(["backup", "--host", "studio", "--tag", "daily", docs.path])
    }

    var docs: String { root.appendingPathComponent("home/docs").path }

    /// Runs restic with the lock ResticKit never takes.
    private func write(_ command: [String]) async throws {
        let options = try repository().globalArguments().filter { $0 != "--no-lock" }
        let result = try await ResticProcess.run(restic, options + command, input: Self.password + "\n",
                                                 environment: environment)
        try #require(result.exitCode == 0, "\(result.errorOutput)")
    }

    func repository(password: String = password, remote: String = "My Cloud",
                    path: String = "backups/restic") throws -> ResticRepository {
        ResticRepository(resticPath: restic, rclonePath: rclone, remote: remote, path: path,
                         password: try ResticPassword(password), environment: environment)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    /// Every file of the repository, to show that nothing was written.
    func repositoryFiles() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: root.appendingPathComponent("cloud").path).sorted()
    }
}

@Suite(.enabled(if: Tools.shouldRun))
struct ResticLiveTests {
    @Test func browsesAndRestoresWithoutTouchingTheRepository() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let before = try fixture.repositoryFiles()
        let repository = try fixture.repository()
        try await ResticRepository.checkVersion(resticPath: fixture.restic)

        let snapshots = try await repository.snapshots()
        let snapshot = try #require(snapshots.first)
        #expect(snapshots.count == 1)
        #expect(snapshot.hostname == "studio")
        #expect(snapshot.tags == ["daily"])
        #expect(abs(snapshot.time.timeIntervalSinceNow) < 120)

        let docs = try #require(snapshot.paths.first)
        #expect(try await !repository.contents(in: snapshot.id).isEmpty)
        let entries = try await repository.contents(of: docs, in: snapshot.id)
        #expect(Set(entries.map(\.name)) == ["a[1]*.txt", "a1z.txt", "sub"])
        #expect(entries.first { $0.name == "a1z.txt" }?.size == 5)

        // One file whose name is a pattern that would match the other too.
        let target = fixture.root.appendingPathComponent("restored")
        let first = try await repository.restore(names: ["a[1]*.txt"], from: docs, in: snapshot.id, to: target)
        #expect(first.itemsRestored == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["a[1]*.txt"])
        let restored = target.appendingPathComponent("a[1]*.txt")
        #expect(try Data(contentsOf: restored) == Data("starred".utf8))

        // An edited file is kept unless replacing was asked for.
        try Data("edited!".utf8).write(to: restored)
        let second = try await repository.restore(names: ["a[1]*.txt"], from: docs, in: snapshot.id, to: target)
        #expect(second.filesSkipped == 1)
        #expect(try Data(contentsOf: restored) == Data("edited!".utf8))
        try await repository.restore(names: ["a[1]*.txt", "sub"], from: docs, in: snapshot.id, to: target,
                                     existingFiles: .replace)
        #expect(try Data(contentsOf: restored) == Data("starred".utf8))
        #expect(try Data(contentsOf: target.appendingPathComponent("sub/deep.txt")) == Data("deep".utf8))

        #expect(try fixture.repositoryFiles() == before)
    }

    @Test func namesWhatWentWrong() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        await #expect(throws: ResticError.wrongPassword) {
            try await fixture.repository(password: "nope").snapshots()
        }
        await #expect(throws: ResticError.repositoryNotFound) {
            try await fixture.repository(path: "elsewhere").snapshots()
        }
        await #expect {
            try await fixture.repository(remote: "Missing").snapshots()
        } throws: { error in
            guard case ResticError.failed(_, _, let rclone) = error else { return false }
            return rclone?.contains("Missing") == true
        }
        let repository = try fixture.repository()
        await #expect(throws: ResticError.pathNotFound("/nope")) {
            try await repository.contents(of: "/nope", in: "latest")
        }
        await #expect(throws: ResticError.pathNotFound("\(fixture.docs)/nope")) {
            try await repository.restore(names: ["nope"], from: fixture.docs, in: "latest",
                                         to: fixture.root.appendingPathComponent("out"))
        }
    }
}
