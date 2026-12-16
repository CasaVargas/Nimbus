import Foundation
import Testing
@testable import RcloneKit

@Suite("Connection strings")
struct RcloneConnectionStringTests {
    private typealias CS = RcloneConnectionString
    private typealias ParseError = RcloneConnectionString.ParseError

    /// rclone's `fs/fspath/path_test.go` `TestParse` vectors (non-Windows
    /// results), as (input, name, config string, path, params). A nil name is a local path.
    private static let parsed: [(String, String?, String, String, [String: String])] = [
        ("/:", nil, "", "/:", [:]),
        ("\\backslash:", nil, "", "\\backslash:", [:]),
        ("/slash:", nil, "", "/slash:", [:]),
        ("with\\backslash:", nil, "", "with\\backslash:", [:]),
        ("with/slash:", nil, "", "with/slash:", [:]),
        ("/path/to/file", nil, "", "/path/to/file", [:]),
        ("/path:/to/file", nil, "", "/path:/to/file", [:]),
        ("./path:/to/file", nil, "", "./path:/to/file", [:]),
        ("./:colon.txt", nil, "", "./:colon.txt", [:]),
        ("path/to/file", nil, "", "path/to/file", [:]),
        (".:", ".", ".", "", [:]),
        ("..:", "..", "..", "", [:]),
        (".:colon.txt", ".", ".", "colon.txt", [:]),
        ("remote:path/to/file", "remote", "remote", "path/to/file", [:]),
        ("remote:/path/to/file", "remote", "remote", "/path/to/file", [:]),
        ("rem.ote:/path/to/file", "rem.ote", "rem.ote", "/path/to/file", [:]),
        ("rem ote:/path/to/file", "rem ote", "rem ote", "/path/to/file", [:]),
        (":backend:/path/to/file", ":backend", ":backend", "/path/to/file", [:]),
        (":back.end:/path/to/file", ":back.end", ":back.end", "/path/to/file", [:]),
        ("\\path\\to\\file", nil, "", "\\path\\to\\file", [:]),
        (".", nil, "", ".", [:]),
        ("..", nil, "", "..", [:]),
        ("remote:\\path\\to\\file", "remote", "remote", "\\path\\to\\file", [:]),
        // Drive letters are a Windows-only rule: on macOS these are one-letter remotes.
        ("C:\\path\\to\\file", "C", "C", "\\path\\to\\file", [:]),
        ("D:/path/to/file", "D", "D", "/path/to/file", [:]),
        ("s:/home", "s", "s", "/home", [:]),
        ("blåbær:x", "blåbær", "blåbær", "x", [:]),
        (":backend,param1:/path/to/file", ":backend", ":backend,param1", "/path/to/file", ["param1": "true"]),
        (":backend,param1=value:/path/to/file", ":backend", ":backend,param1=value", "/path/to/file", ["param1": "value"]),
        (":backend,param1=value1,param2,param3=value3:/path/to/file", ":backend",
         ":backend,param1=value1,param2,param3=value3", "/path/to/file",
         ["param1": "value1", "param2": "true", "param3": "value3"]),
        (#":backend,param1=value1,param2="value2",param3='value3':/path/to/file"#, ":backend",
         #":backend,param1=value1,param2="value2",param3='value3'"#, "/path/to/file",
         ["param1": "value1", "param2": "value2", "param3": "value3"]),
        (":backend,param=:path", ":backend", ":backend,param=", "path", ["param": ""]),
        (#":backend,param="with""quote":path"#, ":backend", #":backend,param="with""quote""#, "path", ["param": #"with"quote"#]),
        (":backend,param='''''':", ":backend", ":backend,param=''''''", "", ["param": "''"]),
        // Beyond rclone's table: unquoted empty values, quotes inside a value, boolean shorthand.
        ("gdrive,a=,b=x:", "gdrive", "gdrive,a=,b=x", "", ["a": "", "b": "x"]),
        ("gdrive,a=x'y\"z:", "gdrive", "gdrive,a=x'y\"z", "", ["a": "x'y\"z"]),
        ("gdrive,shared_with_me:Work", "gdrive", "gdrive,shared_with_me", "Work", ["shared_with_me": "true"]),
    ]

    @Test func parsesRcloneVectors() throws {
        for (input, name, configString, path, params) in Self.parsed {
            let cs = try CS(parsing: input)
            #expect(cs.name == name, "\(input)")
            #expect(cs.configString == configString, "\(input)")
            #expect(cs.path == path, "\(input)")
            #expect(cs.params == params, "\(input)")
        }
    }

    @Test func rejectsRcloneErrorVectors() {
        let errors: [(String, ParseError)] = [
            ("", .cantBeEmpty),
            (":", .configName),
            ("::", .configNameEmpty),
            (":/:", .invalidCharacters),
            ("rem*ote:path/to/file", .invalidCharacters),
            ("remote :/path/to/file", .invalidCharacters),
            (" remote:/path/to/file", .invalidCharacters),
            (" remote :/path/to/file", .invalidCharacters),
            ("rem#ote:/path/to/file", .invalidCharacters),
            (":bac*kend:/path/to/file", .invalidCharacters),
            (":backend,param-1=value:/path/to/file", .badConfigParam),
            (#":backend,param1="value"x:/path/to/file"#, .afterQuote),
            (":backend,", .param),
            (":backend,param=value", .value),
            (#":backend,param="value'"#, .quotedValue),
            (#":backend,param1="value""#, .afterQuote),
            (":backend,=value:", .emptyConfigParam),
            (":backend,:", .emptyConfigParam),
            (":backend,,:", .emptyConfigParam),
            (":backend,param=''bad'':", .afterQuote),
            ("-remote:x", .invalidCharacters),
            ("a-:x", .invalidCharacters),
        ]
        for (input, expected) in errors {
            #expect(throws: expected, "\(input)") { try CS(parsing: input) }
        }
    }

    @Test func oneLetterRemotesStayRemotes() throws {
        #expect(try CS(parsing: "a:").remoteName == "a")
        #expect(try CS(parsing: "a:sub").path == "sub")
        #expect(try CS(parsing: "s:/home").remoteName == "s")
        #expect(try CS(parsing: "C:\\x").remoteName == "C")
    }

    @Test func hyphensAndSpacesInNamesMatchRclone() throws {
        for valid in ["a--:", "a -:", "r-emote-:", "my cloud:", "a b-c:"] {
            #expect(throws: Never.self, "\(valid)") { try CS(parsing: valid) }
        }
        for invalid in ["a-:", "a :", "a- :"] {
            #expect(throws: ParseError.invalidCharacters, "\(invalid)") { try CS(parsing: invalid) }
        }
    }

    /// The name pattern must not backtrack exponentially on a long run of `-`.
    @Test func longHyphenRunIsRejectedQuickly() {
        let input = "a" + String(repeating: "-", count: 40) + "!:x"
        let start = ContinuousClock.now
        #expect(throws: ParseError.invalidCharacters) { try CS(parsing: input) }
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    @Test func kinds() throws {
        #expect(try CS(parsing: ":drive,scope=drive:").onTheFlyBackend == "drive")
        #expect(try CS(parsing: ":s3,provider=AWS:bucket").onTheFlyBackend == "s3")
        #expect(try CS(parsing: ":s3:b").remoteName == nil)
        #expect(try CS(parsing: "gdrive:x").onTheFlyBackend == nil)
        #expect(try CS(parsing: "/Volumes/x").remoteName == nil)
        #expect(try CS(parsing: "gdrive:/a/b/").subpath == "a/b")
    }

    @Test func formatQuotesEveryValueAndRoundTrips() throws {
        let fs = "gdrive,export_formats='docx,xlsx,pptx,svg,webloc',formats='',import_formats='':"
        let cs = try CS(parsing: fs)
        #expect(cs.params == ["export_formats": "docx,xlsx,pptx,svg,webloc", "formats": "", "import_formats": ""])
        #expect(cs.formatted == fs)
        #expect(try CS(parsing: cs.formatted) == cs)

        let quoted = CS(name: "gdrive", params: ["a": "it's"], path: "x")
        #expect(quoted.formatted == "gdrive,a='it''s':x")
        #expect(try CS(parsing: quoted.formatted).params == ["a": "it's"])
    }

    @Test func formattedIsAlwaysNormalized() throws {
        let cs = try CS(parsing: "gdrive,b=2,a,c='x':x")
        #expect(cs.configString == "gdrive,b=2,a,c='x'")
        #expect(cs.formatted == "gdrive,a='true',b='2',c='x':x")
        #expect(cs == CS(name: "gdrive", params: ["a": "true", "b": "2", "c": "x"], path: "x"))
        #expect(try cs == CS(parsing: cs.formatted))
        #expect(try CS(parsing: "gdrive,a=1:x") != CS(parsing: "gdrive,a=1:y"))
    }

    @Test func mergeKeepsParamsAndSubpath() throws {
        let merged = try CS(parsing: "gdrive,shared_with_me=true:Work").merging(["use_trash": "true"])
        #expect(merged.formatted == "gdrive,shared_with_me='true',use_trash='true':Work")
        #expect(try CS(parsing: "gdrive,a=1:").merging(["a": "2"]).params == ["a": "2"])
    }

    @Test func removingStripsOnlyTheNamedKeys() throws {
        let cs = try CS(parsing: "gdrive,export_formats=docx,shared_with_me:Work")
        #expect(cs.removing(keys: ["export_formats"]).formatted == "gdrive,shared_with_me='true':Work")
        #expect(cs.removing(keys: ["nothing"]) == cs)
        #expect(cs.removing(keys: ["nothing"]).configString == "gdrive,export_formats='docx',shared_with_me='true'")
        #expect(cs.removing(keys: ["export_formats", "shared_with_me"]).formatted == "gdrive:Work")
    }

    @Test func canonicalIdentityIgnoresPathButNotParams() throws {
        #expect(try CS(parsing: "gdrive:Work").canonicalConfigIdentity
                == CS(parsing: "gdrive:Personal").canonicalConfigIdentity)
        #expect(try CS(parsing: "gdrive,shared_with_me=true:").canonicalConfigIdentity
                != CS(parsing: "gdrive:").canonicalConfigIdentity)
        // Same params, written differently.
        #expect(try CS(parsing: "gdrive,shared_with_me:").canonicalConfigIdentity
                == CS(parsing: "gdrive,shared_with_me='true':x").canonicalConfigIdentity)
        #expect(try CS(parsing: "/a").canonicalConfigIdentity == CS(parsing: "/b").canonicalConfigIdentity)
    }

    // MARK: Call sites, unchanged in behavior

    @Test func splitFsMatchesItsOldResults() {
        #expect(RcloneClient.splitFs("gdrive:") == ("gdrive", ""))
        #expect(RcloneClient.splitFs("gdrive:/a/b/") == ("gdrive", "a/b"))
        #expect(RcloneClient.splitFs("/Volumes/x").name == nil)
        #expect(RcloneClient.splitFs(":s3:bucket").name == nil)
        // A hop with parameters stops a config walk, as `config/get` on
        // `comb,x=y` (no such remote) did.
        #expect(RcloneClient.splitFs("comb,x=y:").name == nil)
        // One-letter remotes, as rclone on macOS reads them.
        #expect(RcloneClient.splitFs("s:/vault") == ("s", "vault"))
    }

    @Test func remoteNameOfTargetStripsParams() {
        #expect(CombineUpstreams.remoteName(ofTarget: "gdrive,shared_with_me=true:") == "gdrive")
        #expect(CombineUpstreams.remoteName(ofTarget: "gdrive,shared_with_me:Work") == "gdrive")
        // Its old drive-letter rule stays, for its callers only.
        #expect(CombineUpstreams.remoteName(ofTarget: "s:/vault") == nil)
        #expect(CombineUpstreams.remoteName(ofTarget: "s:vault") == "s")
    }

    @Test func versionsFsKeepsParamsAsWritten() {
        #expect(RcloneClient.versionsFs("r,region='eu':b") == "r,region='eu',versions:b")
        #expect(RcloneClient.versionsFs(":s3,provider=AWS:b") == ":s3,provider=AWS,versions:b")
        #expect(RcloneClient.versionsFs("s:/b") == "s,versions:/b")
    }

    @Test func decodesMetadata() throws {
        let json = #"{"Path":"a","Name":"a","Size":1,"MimeType":"","IsDir":false,"Metadata":{"content-type":"application/vnd.google-apps.document"}}"#
        let item = try JSONDecoder().decode(FileItem.self, from: Data(json.utf8))
        #expect(item.metadata?["content-type"] == "application/vnd.google-apps.document")
        let again = try JSONDecoder().decode(FileItem.self, from: JSONEncoder().encode(item))
        #expect(again.metadata == item.metadata)
        #expect(item.relocated(path: "x/a", qualifiedRemotePath: "r:x/a").metadata == item.metadata)
        let plain = try JSONDecoder().decode(
            FileItem.self, from: Data(#"{"Path":"a","Name":"a","Size":1,"MimeType":"","IsDir":false}"#.utf8))
        #expect(plain.metadata == nil)
    }

    @Test func hashesEncodeAndDecode() throws {
        let json = #"{"Path":"a.txt","Name":"a.txt","Size":3,"MimeType":"text/plain","IsDir":false,"Hashes":{"md5":"abc"}}"#
        let item = try JSONDecoder().decode(FileItem.self, from: Data(json.utf8))
        #expect(item.hashes == ["md5": "abc"])
        let again = try JSONDecoder().decode(FileItem.self, from: JSONEncoder().encode(item))
        #expect(again.hashes == ["md5": "abc"])
        let plain = try JSONDecoder().decode(
            FileItem.self, from: Data(#"{"Path":"a","Name":"a","Size":1,"MimeType":"","IsDir":false}"#.utf8))
        #expect(plain.hashes == nil)
        #expect(item.relocated(path: "x/a.txt", qualifiedRemotePath: "r:x/a.txt").hashes == ["md5": "abc"])
    }

    @Test func qualifiedSearchHitKeepsHashes() {
        let file = FileItem(path: "a", name: "a", size: 1, mimeType: "", modTime: nil, isDir: false,
                            fileID: nil, qualifiedRemotePath: "a", hashes: ["md5": "f"])
        #expect(CombineUpstreams.qualified(file, folder: "g", remoteName: "c").hashes == ["md5": "f"])
    }

    @Test func listAndSearchParametersCarryHashTypesOnlyWhenAsked() {
        let plain = RemoteSearch.parameters(fs: "g:", query: "q", maxDepth: 1)
        #expect((plain["opt"] as? [String: any Sendable])?["hashTypes"] == nil)
        let md5 = RemoteSearch.parameters(fs: "g:", query: "q", maxDepth: 1, hashTypes: ["md5"])
        #expect((md5["opt"] as? [String: any Sendable])?["hashTypes"] as? [String] == ["md5"])
    }
}
