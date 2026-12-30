import Foundation
import RcloneKit
import Testing
@testable import Nimbus

@MainActor
private final class FakeSwitchHost: GoogleDocumentSwitchHost {
    var usable: Set<String> = ["gdrive"]
    var waiting: FinderModeSwitch.Waiting = .none
    var downloaded: [String]? = []
    var reloaded: [String] = []
    var onDownloaded: () -> Void = {}

    func usableDomains() async throws -> Set<String> { usable }
    func waitingEdits(in key: String) async -> FinderModeSwitch.Waiting { waiting }
    func downloadedItems(in key: String) async -> [String]? {
        onDownloaded()
        return downloaded
    }
    func reload(_ key: String) async { reloaded.append(key) }
}

/// A Drive whose folders hold documents (named by the fs's export formats)
/// and plain files.
private struct FakeDrive: DomainRclone {
    struct Entry { var id: String?; var name: String; var format: String? }

    var folders: [String: [Entry]]
    var failure: any Error = URLError(.notConnectedToInternet)
    var onList: @MainActor @Sendable () -> Void = {}

    func listFiles(fs: String, remote: String, recurse: Bool, filesOnly: Bool, hashTypes: [String],
                   timeout: TimeInterval?) async throws -> [FileItem] {
        await onList()
        guard let entries = folders[remote] else { throw failure }
        let links = fs.contains("export_formats='webloc'")
        return entries.map { entry in
            let name = entry.format.map { "\(entry.name).\(links ? "webloc" : $0)" } ?? entry.name
            let path = remote.isEmpty ? name : "\(remote)/\(name)"
            return FileItem(path: path, name: name, size: 1, mimeType: "", modTime: nil, isDir: false,
                            fileID: entry.id, qualifiedRemotePath: path)
        }
    }

    func item(fs: String, remote: String, hashTypes: [String]) async throws -> FileItem? { nil }
    func search(fs: String, query: String, hashTypes: [String]) async throws -> [FileItem] { [] }
    func combineUpstreams(fs: String) async throws -> [CombineUpstream]? { nil }
    func publicLinkLocation(fs: String, remote: String) async throws -> (fs: String, remote: String) { (fs, remote) }
}

@MainActor
@Suite("Google document switch")
final class GoogleDocumentSwitchTests {
    private static let entries: [String: CloudCapabilities.Entry] = [
        "gdrive": .init(shareLinks: true, backendType: "drive", schemaVersion: 1),
        "s3": .init(shareLinks: true, backendType: "s3", schemaVersion: 1),
        "comb": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["g": "gdrive:Team", "s": "s3:"],
                      backendType: "combine", schemaVersion: 1),
        "#clouds": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["gdrive": "gdrive:", "s3": "s3:"],
                         backendType: "combine", schemaVersion: 1),
    ]

    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("GoogleDocumentSwitchTests-\(UUID().uuidString)", isDirectory: true)
    private let host = FakeSwitchHost()
    private let modes: GoogleDocumentModeStore
    private let pins: PinStore
    private let rechecks: RecheckStore
    private var isShown = true
    private var finderMode = FinderLocation.Mode.separate
    private var drive = FakeDrive(folders: [
        "": [.init(id: "1", name: "Plan", format: "docx"), .init(id: "2", name: "Survey", format: "webloc"),
             .init(id: "3", name: "plain.docx", format: nil)],
        "Team": [.init(id: "4", name: "Budget", format: "xlsx")],
    ])

    init() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let modeFile = base.appendingPathComponent("google-documents.json")
        try Data(#"{"gdrive":"copies","other":"copies"}"#.utf8).write(to: modeFile)
        modes = GoogleDocumentModeStore(url: modeFile)
        pins = PinStore(directory: base.appendingPathComponent("Pins", isDirectory: true))
        rechecks = RecheckStore(directory: base.appendingPathComponent("Rechecks", isDirectory: true))
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    private func run(_ cloud: String = "gdrive", to target: GoogleDocumentMode = .links,
                     entries: [String: CloudCapabilities.Entry] = entries) async -> GoogleDocumentSwitch.Outcome {
        await GoogleDocumentSwitch(
            cloud: cloud, target: target, host: host, client: drive, entries: entries, modes: modes, pins: pins,
            rechecks: rechecks, isShown: { self.isShown }, finderMode: { self.finderMode }
        ).run()
    }

    private func pin(_ identifiers: String..., domain: String = "gdrive") throws {
        try pins.setPinned(true, identifiers: identifiers, domain: domain)
    }

    private func expectNothingChanged(pins expected: Set<String> = [], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(modes.modes().mode(for: "gdrive") == .copies, sourceLocation: sourceLocation)
        #expect(rechecks.items(domain: "gdrive").isEmpty, sourceLocation: sourceLocation)
        #expect(pins.pins(domain: "gdrive") == expected, sourceLocation: sourceLocation)
        #expect(host.reloaded.isEmpty, sourceLocation: sourceLocation)
    }

    // MARK: Switching

    @Test func toLinksAndBack() async throws {
        try pin(PinPolicy.rootKey, "gdrive:Team", "gdrive:Team/Budget.xlsx", "gdrive:Survey.webloc", "gdrive:plain.docx")
        host.downloaded = ["gdrive:Plan.docx", "gdrive:plain.docx", "gdrive:notes.txt", "gdrive:Team", "system-id",
                           PinPolicy.rootKey]
        #expect(await run() == .switched)
        #expect(modes.modes().recorded == ["gdrive": .links, "other": .copies])
        #expect(pins.pins(domain: "gdrive") == [PinPolicy.rootKey, "gdrive:Team", "gdrive:Team/Budget.webloc",
                                                "gdrive:Survey.webloc", "gdrive:plain.docx"])
        #expect(rechecks.items(domain: "gdrive") == ["gdrive:Plan.docx", "gdrive:plain.docx", "gdrive:Team/Budget.xlsx"])
        #expect(host.reloaded == ["gdrive"])

        try rechecks.remove(rechecks.items(domain: "gdrive"), domain: "gdrive")
        host.downloaded = ["gdrive:Plan.webloc", "gdrive:plain.docx"]
        #expect(await run(to: .copies) == .switched)
        #expect(pins.isPinned("gdrive:Team/Budget.xlsx", domain: "gdrive"))
        #expect(rechecks.items(domain: "gdrive") == ["gdrive:Plan.webloc", "gdrive:Team/Budget.webloc"])
    }

    @Test func theUsersOwnFormatsCanBeOldCopiesToo() async {
        var entries = Self.entries
        entries["gdrive"]?.exportFormats = " .odt, pdf"
        host.downloaded = ["gdrive:A.odt", "gdrive:B.PDF", "gdrive:C.docx", "gdrive:D.png"]
        #expect(await run(entries: entries) == .switched)
        #expect(rechecks.items(domain: "gdrive") == ["gdrive:A.odt", "gdrive:B.PDF", "gdrive:C.docx"])
    }

    @Test func aMemberOfTheOneLocationSwitchesAlone() async throws {
        finderMode = .combined(members: ["gdrive", "s3"])
        host.usable = ["#clouds"]
        host.waiting = .items(["#clouds:s3/new.txt"])
        try pin("#clouds:gdrive/Plan.docx", "#clouds:s3/Plan.docx", domain: "#clouds")
        host.downloaded = ["#clouds:gdrive/Team/Budget.xlsx", "#clouds:s3/Report.docx"]
        #expect(await run() == .switched)
        #expect(pins.pins(domain: "#clouds") == ["#clouds:gdrive/Plan.webloc", "#clouds:s3/Plan.docx"])
        #expect(rechecks.items(domain: "#clouds") == ["#clouds:gdrive/Plan.docx", "#clouds:gdrive/Team/Budget.xlsx"])
        #expect(host.reloaded == ["#clouds"])
    }

    @Test func aCombineSwitchesItsDriveFoldersOnly() async throws {
        host.usable = ["comb"]
        drive.folders = ["": [.init(id: "4", name: "Budget", format: "xlsx")]]
        try pin("comb:g", "comb:g/Budget.webloc", "comb:s/Report.webloc", domain: "comb")
        host.downloaded = ["comb:g", "comb:g/Old.webloc", "comb:s/Link.webloc"]
        // Not in the file yet, so it shows links.
        #expect(await run("comb", to: .copies) == .switched)
        #expect(modes.modes().mode(for: "comb") == .copies)
        #expect(pins.pins(domain: "comb") == ["comb:g", "comb:g/Budget.xlsx", "comb:s/Report.webloc"])
        #expect(rechecks.items(domain: "comb") == ["comb:g/Budget.webloc", "comb:g/Old.webloc"])
    }

    // MARK: Kept documents

    @Test func aNameTwoFilesShareKeepsItsPin() async throws {
        drive.folders[""]?.append(.init(id: "5", name: "Plan.docx", format: nil))
        try pin("gdrive:Plan.docx")
        #expect(await run() == .switched)
        #expect(pins.pins(domain: "gdrive") == ["gdrive:Plan.docx"])
    }

    @Test func aPinWhoseFolderOrFileIsGoneStays() async throws {
        drive.failure = RcloneError.requestFailed(status: 500, message: "error in ListJSON: directory not found")
        try pin("gdrive:Gone/x.docx", "gdrive:gone.docx")
        #expect(await run() == .switched)
        #expect(pins.pins(domain: "gdrive") == ["gdrive:Gone/x.docx", "gdrive:gone.docx"])
    }

    @Test func aDocumentUnkeptDuringTheListingsStaysUnkept() async throws {
        try pin("gdrive:Plan.docx")
        drive.onList = { [pins] in try? pins.setPinned(false, identifiers: ["gdrive:Plan.docx"], domain: "gdrive") }
        #expect(await run() == .switched)
        #expect(pins.pins(domain: "gdrive").isEmpty)
    }

    // MARK: Refusing

    @Test func refusesWhatCannotSwitch() async throws {
        #expect(await run("s3") == .unavailable)
        #expect(await run(to: .copies) == .unavailable)
        isShown = false
        #expect(await run() == .unavailable)
        isShown = true
        host.usable = []
        #expect(await run() == .unavailable)
        // Left behind by the one location, which was just turned off.
        host.usable = ["gdrive", "#clouds"]
        #expect(await run() == .unavailable)
        host.usable = ["gdrive"]
        host.downloaded = nil
        #expect(await run() == .unavailable)
        expectNothingChanged()
        let modeFile = base.appendingPathComponent("google-documents.json")
        try Data("damaged".utf8).write(to: modeFile)
        #expect(await run() == .unavailable)
        try FileManager.default.removeItem(at: modeFile)
        #expect(await run() == .unavailable)
    }

    @Test func refusesAMemberOfTheOneLocation() async {
        finderMode = .combined(members: ["gdrive"])
        // Its own domain is still there: the one location was just turned on.
        host.usable = ["gdrive", "#clouds"]
        #expect(await run() == .unavailable)
        host.usable = ["#clouds"]
        for waiting: FinderModeSwitch.Waiting in [.items(["#clouds:gdrive/new.txt"]), .items(["system-id"]), .unknown] {
            host.waiting = waiting
            #expect(await run() == .editsWaiting)
        }
        var entries = Self.entries
        entries["#clouds"] = nil
        #expect(await run(entries: entries) == .unavailable)
        expectNothingChanged()
    }

    @Test func aCloudOnADriveSwitchesBesideTheOneLocation() async {
        finderMode = .combined(members: ["s3"])
        host.usable = ["gdrive", "#clouds"]
        #expect(await run() == .switched)
    }

    @Test(arguments: [FinderModeSwitch.Waiting.items(["gdrive:new.txt"]), .unknown])
    func refusesWhileEditsWait(_ waiting: FinderModeSwitch.Waiting) async {
        host.waiting = waiting
        #expect(await run() == .editsWaiting)
        expectNothingChanged()
    }

    @Test func anOutageChangesNothing() async throws {
        try pin("gdrive:Missing/x.docx", "gdrive:Plan.docx")
        #expect(await run() == .listingFailed)
        expectNothingChanged(pins: ["gdrive:Missing/x.docx", "gdrive:Plan.docx"])
    }

    @Test func anEditWhileMacOSListsDownloadsRefuses() async {
        host.onDownloaded = { [host] in host.waiting = .items(["gdrive:new.txt"]) }
        #expect(await run() == .editsWaiting)
        expectNothingChanged()
    }

    @Test func whatChangesDuringTheListingsRefuses() async throws {
        try pin("gdrive:Plan.docx")
        drive.onList = { [host] in host.waiting = .items(["gdrive:new.txt"]) }
        #expect(await run() == .editsWaiting)
        host.waiting = .none
        drive.onList = { self.isShown = false }
        #expect(await run() == .unavailable)
        expectNothingChanged(pins: ["gdrive:Plan.docx"])
    }

    @Test func aFailedWritePutsTheModeBack() async throws {
        try pin("gdrive:Plan.docx")
        try Data().write(to: rechecks.directory)
        #expect(await run() == .saveFailed)
        expectNothingChanged(pins: ["gdrive:Plan.docx"])
    }
}
