import Foundation
import RcloneKit
import SwiftUI
import Testing

@testable import Nimbus

@Suite("Shared Google client ID")
@MainActor
struct SharedGoogleClientIDTests {
    @Test func onlyDriveWithoutItsOwnCredentialsCounts() {
        #expect(SharedGoogleClientID.isUsed(type: "drive", config: [:]))
        #expect(SharedGoogleClientID.isUsed(type: "drive", config: ["client_id": "  "]))
        #expect(!SharedGoogleClientID.isUsed(type: "drive", config: ["client_id": "x.apps.googleusercontent.com"]))
        #expect(!SharedGoogleClientID.isUsed(type: "drive", config: ["service_account_file": "/k.json"]))
        #expect(!SharedGoogleClientID.isUsed(type: "drive", config: ["service_account_credentials": "{}"]))
        #expect(!SharedGoogleClientID.isUsed(type: "onedrive", config: [:]))
        #expect(!SharedGoogleClientID.isUsed(type: "s3", config: [:]))
    }

    @Test func validatesAndTrimsThePair() throws {
        let pair = try SharedGoogleClientID.validate(
            id: "  123-abc.apps.googleusercontent.com\n", secret: " shh "
        ).get()
        #expect(pair.id == "123-abc.apps.googleusercontent.com")
        #expect(pair.secret == "shh")
    }

    @Test func rejectsWhatIsNotAGoogleClientID() {
        func problem(_ id: String, _ secret: String) -> SharedGoogleClientID.InputProblem? {
            if case .failure(let issue) = SharedGoogleClientID.validate(id: id, secret: secret) { return issue }
            return nil
        }
        #expect(problem("", "s") == .missingID)
        #expect(problem("   ", "s") == .missingID)
        #expect(problem("my-client", "s") == .notAGoogleID)
        #expect(problem(".apps.googleusercontent.com", "s") == .notAGoogleID)
        #expect(problem("a b.apps.googleusercontent.com", "s") == .notAGoogleID)
        #expect(problem("x.apps.googleusercontent.com", " ") == .missingSecret)
    }

    @Test func savingWritesOnlyThePairOnEachCloud() async {
        let client = RecordingSaver()
        let outcome = await OwnClientIDSheet.save(
            "x.apps.googleusercontent.com", "shh", on: ["Personal", "Work"], with: client
        )
        #expect(outcome.saved == ["Personal", "Work"])
        #expect(outcome.failure == nil)
        #expect(client.calls.map(\.name) == ["Personal", "Work"])
        #expect(client.calls.allSatisfy {
            $0.parameters == ["client_id": "x.apps.googleusercontent.com", "client_secret": "shh"]
        })
    }

    @Test func aFailedSaveStopsAndReportsWhatWasAlreadySaved() async {
        let client = RecordingSaver(failOn: "Work")
        let outcome = await OwnClientIDSheet.save(
            "x.apps.googleusercontent.com", "shh", on: ["Personal", "Work", "Third"], with: client
        )
        #expect(outcome.saved == ["Personal"])
        #expect(outcome.failure?.cloud == "Work")
        #expect(client.calls.map(\.name) == ["Personal"])
    }

    // MARK: Google's downloaded file

    @Test func readsTheDesktopClientFileGoogleDownloads() throws {
        let json = #"""
        {"installed":{"client_id":"123-abc.apps.googleusercontent.com","project_id":"nimbus-1",
        "auth_uri":"https://accounts.google.com/o/oauth2/auth","token_uri":"https://oauth2.googleapis.com/token",
        "client_secret":"GOCSPX-test","redirect_uris":["http://localhost"]}}
        """#
        let pair = try SharedGoogleClientID.pair(fromDownloadedJSON: Data(json.utf8)).get()
        #expect(pair.id == "123-abc.apps.googleusercontent.com")
        #expect(pair.secret == "GOCSPX-test")
    }

    @Test func refusesFilesThatAreNotADesktopClient() {
        func problem(_ json: String) -> SharedGoogleClientID.FileProblem? {
            if case .failure(let issue) = SharedGoogleClientID.pair(fromDownloadedJSON: Data(json.utf8)) {
                return issue
            }
            return nil
        }
        #expect(problem(#"{"web":{"client_id":"1.apps.googleusercontent.com","client_secret":"s"}}"#) == .webClient)
        #expect(problem("not json") == .unreadable)
        #expect(problem("[1, 2]") == .unreadable)
        #expect(problem(#"{"type":"service_account","client_id":"123"}"#) == .unreadable)
        #expect(problem(#"{"installed":{"client_id":"1.apps.googleusercontent.com"}}"#) == .unreadable)
        #expect(problem(#"{"installed":{"client_id":"not-google","client_secret":"s"}}"#) == .unreadable)
    }

    // MARK: The fields

    @Test func aDraftIsBlankUntilSomethingIsEntered() {
        #expect(GoogleClientIDDraft().isBlank)
        #expect(GoogleClientIDDraft(id: "  ", secret: "\n").isBlank)
        #expect(!GoogleClientIDDraft(id: "x").isBlank)
        #expect(!GoogleClientIDDraft(secret: "s").isBlank)
    }

    @Test func aDraftSaysWhatToFixThenClearsIt() throws {
        var draft = GoogleClientIDDraft(id: "my-client", secret: "s")
        let rejected = draft.validate()
        #expect(rejected == nil)
        #expect(draft.problem == SharedGoogleClientID.InputProblem.notAGoogleID.message)

        draft.id = " x.apps.googleusercontent.com "
        let accepted = draft.validate()
        let pair = try #require(accepted)
        #expect(pair.id == "x.apps.googleusercontent.com")
        #expect(draft.problem == nil)
    }

    @Test func aDraftIsFilledFromTheDownloadedFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nimbus-client-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"installed":{"client_id":"1.apps.googleusercontent.com","client_secret":"s"}}"#.utf8).write(to: url)
        var draft = GoogleClientIDDraft()
        draft.load(url)
        #expect(draft == GoogleClientIDDraft(id: "1.apps.googleusercontent.com", secret: "s"))

        draft.load(url.appendingPathExtension("missing"))
        #expect(draft.problem == SharedGoogleClientID.FileProblem.unreadable.message)
        #expect(draft.id == "1.apps.googleusercontent.com")
    }

    // MARK: Sheet content

    @Test func everyConsoleStepLinksToItsOwnPage() {
        let steps = GoogleClientIDSteps.steps
        #expect(steps.count == 5)
        let urls = steps.compactMap(\.url)
        #expect(urls.count == 4)
        #expect(Set(urls).count == 4)
        #expect(urls.allSatisfy { $0.scheme == "https" && $0.host == "console.cloud.google.com" })
        #expect(steps.last?.url == nil)
        #expect(GoogleClientIDSteps.accessBlockedHint.contains("Access blocked"))
    }

    @Test func signInNoteCountsTheClouds() {
        #expect(OwnClientIDSheet.signInNote(count: 1) == "You'll sign in to Google again next.")
        #expect(OwnClientIDSheet.signInNote(count: 2).hasSuffix("once for each cloud."))
    }

    @Test func slowNoticeNamesTheCauseOnlyForTheSharedSignIn() {
        #expect(BrowserView.slowText(usesSharedGoogleID: false) == "Still loading…")
        #expect(BrowserView.slowText(usesSharedGoogleID: true).contains("Google is limiting"))
    }

    @Test func listingsWaitLongerThanTheClientDefault() {
        #expect(BrowserViewModel.listTimeout == 120)
        // Finder lists folders with the same patience as the browser (#285).
        #expect(DomainFS.listTimeout == BrowserViewModel.listTimeout)
        #expect(BrowserViewModel.slowAfter == .seconds(8))
    }

    @Test func daemonLogAppendsAndDropsTheOlderHalfWhenFull() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nimbus-daemon-log-\(UUID().uuidString)/rclone.log")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let log = DaemonLog(url: url, limit: 100)

        log.append(Data("first line\n".utf8))
        log.append(Data("second line\n".utf8))
        log.flush()
        #expect(try String(contentsOf: url, encoding: .utf8) == "first line\nsecond line\n")

        for index in 0..<20 { log.append(Data("line number \(index)\n".utf8)) }
        log.flush()
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.utf8.count <= 100)
        #expect(text.hasSuffix("line number 19\n"))
        #expect(!text.contains("first line"))
        // It starts on a whole line, not mid-way through one.
        #expect(text.hasPrefix("line number "))
    }

    /// Appends land before `append` returns, so the pipe applies back-pressure
    /// to a chatty process instead of queueing its output in memory.
    @Test func daemonLogWritesBeforeAppendReturns() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nimbus-daemon-log-\(UUID().uuidString)/rclone.log")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let log = DaemonLog(url: url, limit: 10_000)

        let chunk = Data(String(repeating: "NOTICE: failed to read metadata\n", count: 500).utf8)
        for _ in 0..<200 {
            log.append(chunk)
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            #expect(size > 0)
            #expect(size <= 10_000)
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix("NOTICE: "))
        #expect(text.hasSuffix("NOTICE: failed to read metadata\n"))
    }

    @Test func daemonLogCollectsWhatAProcessWritesToStderr() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nimbus-daemon-log-\(UUID().uuidString)/rclone.log")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let log = DaemonLog(url: url)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "echo 'NOTICE: hello from stderr' 1>&2"]
        process.standardError = log.makePipe()
        try process.run()
        process.waitUntilExit()

        var text = ""
        for _ in 0..<50 where !text.contains("hello") {
            Thread.sleep(forTimeInterval: 0.02)
            log.flush()
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        #expect(text == "NOTICE: hello from stderr\n")
    }

    @Test func rendersTheSetupSheet() throws {
        let view = OwnClientIDSheet(
            cloudName: "Google Drive", otherClouds: ["Work Drive"], client: RecordingSaver(), onSaved: { _ in }
        )
        .background(DesignSystem.Color.semantic.surface)
        try SnapshotHelpers.assertHostedSnapshot(
            view, size: CGSize(width: 560, height: 700), named: "OwnClientID-sheet"
        )
    }
}

private final class RecordingSaver: ClientIDSaving, @unchecked Sendable {
    private let lock = NSLock()
    private let failOn: String?
    private var _calls: [(name: String, parameters: [String: String])] = []

    init(failOn: String? = nil) {
        self.failOn = failOn
    }

    var calls: [(name: String, parameters: [String: String])] { lock.withLock { _calls } }

    func setRemoteParameters(name: String, parameters: [String: String]) async throws {
        if name == failOn { throw CocoaError(.fileWriteUnknown) }
        lock.withLock { _calls.append((name, parameters)) }
    }
}
