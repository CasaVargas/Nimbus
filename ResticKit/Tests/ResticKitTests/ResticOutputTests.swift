import Foundation
import Testing
@testable import ResticKit

private func repository(
    rclone: String = "/usr/local/bin/rclone", environment: [String: String] = [:]
) throws -> ResticRepository {
    ResticRepository(resticPath: "/opt/homebrew/bin/restic", rclonePath: rclone, remote: "My Cloud",
                     path: "backups/restic", password: try ResticPassword("hunter2"), environment: environment)
}

@Test func decodesASnapshot() throws {
    // restic 0.20.0; the second has no tags, username or fraction.
    let json = """
    [{"time":"2026-12-27T17:56:01.190726091Z","tree":"00","paths":["/Users/me/docs"],"hostname":"mac","username":"me",\
    "tags":["t1"],"program_version":"restic 0.20.0","id":"a106c3c8f72f","short_id":"a106c3c8"},
    {"time":"2026-12-27T18:56:01+01:00","tree":"00","paths":["/srv"],"hostname":"srv","id":"bc02977e344d","short_id":"bc02977e"}]
    """
    let snapshots = try JSONDecoder().decode([ResticSnapshot].self, from: Data(json.utf8))
    #expect(snapshots[0].hostname == "mac")
    #expect(snapshots[0].paths == ["/Users/me/docs"])
    #expect(snapshots[0].tags == ["t1"])
    #expect(snapshots[0].shortID == "a106c3c8")
    #expect(abs(snapshots[0].time.timeIntervalSince(snapshots[1].time) - 0.19) < 0.001)
    #expect(snapshots[1].tags.isEmpty)
}

@Test func listsAFolderWithoutTheFolderItself() throws {
    let lines = [
        #"{"id":"a1","struct_type":"snapshot"}"#,
        #"{"name":"docs","type":"dir","path":"/src/docs","mtime":"2026-12-27T17:55:58Z","struct_type":"node"}"#,
        #"{"name":"empty","type":"file","path":"/src/docs/empty","mtime":"2026-12-27T17:55:58Z","struct_type":"node"}"#,
        #"{"name":"b.txt","type":"file","path":"/src/docs/b.txt","size":6,"struct_type":"node"}"#,
        #"{"name":"link","type":"symlink","path":"/src/docs/link","struct_type":"node"}"#,
        #"{"name":"sub","type":"dir","path":"/src/docs/sub","struct_type":"node"}"#,
    ]
    let entries = try ResticRepository.entries(from: lines, inside: "/src/docs")
    #expect(entries.map(\.name) == ["empty", "b.txt", "link", "sub"])
    #expect(entries.map(\.kind) == [.file, .file, .symlink, .folder])
    #expect(entries.map(\.size) == [0, 6, nil, nil])
}

@Test func aMissingFolderIsAnError() {
    let lines = [#"{"id":"a1","struct_type":"snapshot"}"#]
    #expect(throws: ResticError.pathNotFound("/nope")) {
        try ResticRepository.entries(from: lines, inside: "/nope")
    }
}

@Test func neverLocksAndNeverPutsThePasswordInArgumentsOrEnvironment() throws {
    let repository = try repository(environment: ["PATH": "/bin"])
    let arguments = try repository.globalArguments()
    #expect(arguments.contains("--no-lock"))
    #expect(arguments.contains("rclone:My Cloud:backups/restic"))
    #expect(!arguments.contains { $0.contains("hunter2") })
    #expect(!ResticRepository.childEnvironment(repository.environment).values.contains { $0.contains("hunter2") })
    #expect(!"\(repository)".contains("hunter2"))
}

@Test func theUsersOwnResticSettingsAreNotPassedOn() {
    let environment = ResticRepository.childEnvironment([
        "RESTIC_PASSWORD": "other", "RESTIC_REPOSITORY": "/other", "RESTIC_CACHE_DIR": "/cache",
        "RCLONE_PASSWORD_COMMAND": "cmd",
    ])
    #expect(environment == ["RESTIC_CACHE_DIR": "/cache", "RCLONE_PASSWORD_COMMAND": "cmd", "RESTIC_PROGRESS_FPS": "4"])
}

@Test func quotesTheRclonePath() throws {
    #expect(try ResticRepository.quoted("/Application Support/rclone") == "'/Application Support/rclone'")
    #expect(try ResticRepository.quoted("/it's/rclone") == "\"/it's/rclone\"")
    #expect(throws: ResticError.unusableRclonePath("/'\"")) { try ResticRepository.quoted("/'\"") }
}

@Test func restoreKeepsExistingFilesAndEscapesPatterns() {
    let arguments = ResticRepository.restoreArguments(
        names: ["a[1]*.txt", #"w\x?"#], folder: "/src", snapshotID: "abc",
        target: URL(fileURLWithPath: "/tmp/out"), existingFiles: .keep)
    #expect(arguments == ["restore", "--target", "/tmp/out", "--overwrite", "never",
                          "--include", #"/a\[1\]\*.txt"#, "--include", #"/w\\x\?"#, "--", "abc:/src"])
}

@Test func rejectsPasswordsResticCannotRead() {
    #expect(throws: ResticError.invalidPassword) { try ResticPassword("") }
    #expect(throws: ResticError.invalidPassword) { try ResticPassword("two\nlines") }
    #expect(throws: ResticError.invalidPassword) { try ResticPassword(String(repeating: "x", count: 5000)) }
}

@Test func readsVersions() {
    #expect(ResticVersion(versionOutput: "restic 0.20.0 compiled with go1.27.4 on darwin/arm64")
        == ResticVersion(major: 0, minor: 20, patch: 0))
    #expect(ResticVersion(versionOutput: "restic 0.18.1-dev (compiled manually) compiled with go1.25")
        == ResticVersion(major: 0, minor: 18, patch: 1))
    #expect(ResticVersion(versionOutput: "rclone v1.76.1") == nil)
    #expect(ResticVersion(major: 0, minor: 16, patch: 5) < .minimum)
    #expect(ResticVersion(major: 1, minor: 0, patch: 0) > .minimum)
}

@Test func namesFailures() {
    #expect(ResticError.from(exitCode: 12, errorOutput: "") == .wrongPassword)
    #expect(ResticError.from(exitCode: 10, errorOutput: "") == .repositoryNotFound)
    #expect(ResticError.from(exitCode: 11, errorOutput: "") == .repositoryLocked)
    // restic 0.17.0
    #expect(ResticError.from(exitCode: 1, errorOutput: """
    reading repository password from stdin
    Fatal: wrong password or no key found
    """) == .wrongPassword)
    #expect(ResticError.from(exitCode: 1, errorOutput: """
    rclone: CRITICAL: didn't find section in config file ("zzz")
    {"message_type":"exit_error","code":1,"message":"Fatal: unable to open repository"}
    """) == .failed(exitCode: 1, message: "unable to open repository",
                    rcloneMessage: #"CRITICAL: didn't find section in config file ("zzz")"#))
    #expect(ResticError.from(exitCode: 1, errorOutput: """
    {"message_type":"error","error":{"message":"disk full"},"during":"restore","item":"/a.txt"}
    {"message_type":"exit_error","code":1,"message":"Fatal: There were 1 errors"}
    """) == .incompleteRestore(failedItems: ["/a.txt"], message: "There were 1 errors"))
}
