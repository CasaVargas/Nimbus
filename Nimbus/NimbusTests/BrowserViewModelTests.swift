import Foundation
import RcloneKit
import Testing
@testable import Nimbus

/// Dedicated mock transport for `BrowserViewModelTests` so concurrent suites
/// never share RC request state.
private final class BrowserMockURLProtocol: URLProtocol, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let endpoint: String
        let body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responder: (@Sendable (String, Data) -> (Int, String))?
    nonisolated(unsafe) private static var recorded: [RecordedRequest] = []
    nonisolated(unsafe) private static var holding: (@Sendable (String, Data) -> Bool)?
    nonisolated(unsafe) private static var held: [@Sendable () -> Void] = []

    static func configure(_ handler: @escaping @Sendable (String, Data) -> (Int, String)) {
        lock.withLock {
            responder = handler
            recorded = []
            holding = nil
            held = []
        }
    }

    /// The answer to the next request matching `predicate` waits until
    /// `releaseHeld()`, so a test can run two listings at once. Only one is
    /// held: a second request that shouldn't have been made is answered and
    /// fails the test instead of hanging it.
    static func hold(where predicate: @escaping @Sendable (String, Data) -> Bool) {
        lock.withLock { holding = predicate }
    }

    static func releaseHeld() {
        let waiting = lock.withLock {
            defer { held = [] }
            return held
        }
        waiting.forEach { $0() }
    }

    static var requests: [RecordedRequest] {
        lock.withLock { recorded }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "http://127.0.0.1")!
        let endpoint = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        let (status, payload): (Int, String) = Self.lock.withLock {
            Self.recorded.append(RecordedRequest(endpoint: endpoint, body: body))
            return Self.responder?(endpoint, body) ?? (200, "{}")
        }
        let answer: @Sendable () -> Void = { [self] in
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(payload.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        let waits = Self.lock.withLock {
            guard Self.holding?(endpoint, body) == true else { return false }
            Self.holding = nil
            Self.held.append(answer)
            return true
        }
        if !waits { answer() }
    }

    override func stopLoading() {}
}

@Suite("BrowserViewModel fixed top level", .serialized)
@MainActor
struct BrowserViewModelTests {
    private func makeViewModel(
        remote: String = "clouds",
        entries: [String: CloudCapabilities.Entry] = [:],
        settings: AppSettings = AppSettings(defaults: ScratchDefaults.make("BrowserViewModel")),
        responder: @escaping @Sendable (String, Data) -> (Int, String)
    ) -> BrowserViewModel {
        BrowserMockURLProtocol.configure(responder)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrowserMockURLProtocol.self]
        let client = RcloneClient(port: 5572, session: URLSession(configuration: config))
        let vm = BrowserViewModel(client: client, settings: settings, capabilityEntries: entries)
        vm.remote = remote
        return vm
    }

    private nonisolated static func listJSON(_ items: [(path: String, name: String, isDir: Bool)]) -> String {
        let entries = items.map { item in
            #"{"Path":"\#(item.path)","Name":"\#(item.name)","Size":0,"MimeType":"","ModTime":"2026-01-01T00:00:00Z","IsDir":\#(item.isDir ? "true" : "false")}"#
        }
        return #"{"list":[\#(entries.joined(separator: ","))]}"#
    }

    @Test func freshICloudListingSupersedesASlowFailedProbe() async throws {
        let vm = makeViewModel(remote: "Personal") { endpoint, body in
            guard endpoint == "operations/list" else { return (200, #"{"type":"iclouddrive"}"#) }
            if String(decoding: body, as: UTF8.self).contains("Documents") {
                return (200, Self.listJSON([]))
            }
            return (500, #"{"error":"connection refused"}"#)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrowserMockURLProtocol.self]
        let status = RemoteStatusService(client: RcloneClient(session: URLSession(configuration: config)),
                                         defaults: ScratchDefaults.make("iCloudReady"))
        status.updateTopology(remotes: [Remote(name: "Personal", type: "iclouddrive", config: [:])])
        vm.statusService = status
        BrowserMockURLProtocol.hold { endpoint, _ in endpoint == "operations/list" }
        let probe = Task { await status.probe("Personal") }
        try await waitForListings(1)
        await vm.navigateTo(path: "Documents")
        #expect(status.statuses["Personal"] == .connected)
        BrowserMockURLProtocol.releaseHeld()
        await probe.value
        #expect(status.statuses["Personal"] == .connected)
        #expect(status.quotas["Personal"] == nil)
    }

    @Test func protectsTopLevelOnlyAtRoot() async {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"combine"}"#)
            case "operations/list": (200, Self.listJSON([("gdrive", "gdrive", true)]))
            default: (200, "{}")
            }
        }
        await vm.loadFiles()
        #expect(vm.hasFixedTopLevel)
        #expect(vm.protectsTopLevel)

        await vm.navigateTo(path: "gdrive")
        #expect(vm.hasFixedTopLevel)
        #expect(!vm.protectsTopLevel)
    }

    @Test func loadFilesRechecksConfigChangesAndKeepsLastValueOnError() async {
        let lock = NSLock()
        nonisolated(unsafe) var configResponse: (Int, String) = (500, #"{"error":"starting"}"#)

        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": lock.withLock { configResponse }
            case "operations/list": (200, #"{"list":[]}"#)
            default: (200, "{}")
            }
        }

        // First load hits a transient config/get failure: does not lock in false.
        await vm.loadFiles()
        #expect(!vm.hasFixedTopLevel)

        // Retry after daemon recovers: picks up fixed top level.
        lock.withLock { configResponse = (200, #"{"type":"combine"}"#) }
        await vm.loadFiles()
        #expect(vm.hasFixedTopLevel)
        #expect(vm.protectsTopLevel)

        // Subsequent transient failure preserves the last known value.
        lock.withLock { configResponse = (500, #"{"error":"busy"}"#) }
        await vm.loadFiles()
        #expect(vm.hasFixedTopLevel)

        // Config edited to a regular remote: next refresh clears the flag.
        lock.withLock { configResponse = (200, #"{"type":"drive"}"#) }
        await vm.loadFiles()
        #expect(!vm.hasFixedTopLevel)
        #expect(!vm.protectsTopLevel)
    }

    @Test func deleteItemsRefusesTopLevelAndAllowsNested() async throws {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"combine"}"#)
            case "operations/list":
                (200, Self.listJSON([("gdrive", "gdrive", true), ("gdrive/note.txt", "note.txt", false)]))
            default: (200, "{}")
            }
        }
        await vm.loadFiles()

        await #expect(throws: BrowserActionError.fixedTopLevelDelete) {
            try await vm.deleteItems(paths: ["gdrive"])
        }
        #expect(!BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/purge" || $0.endpoint == "operations/deletefile" })

        try await vm.deleteItems(paths: ["gdrive/note.txt"])
        #expect(BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/deletefile" })
    }

    @Test func renameItemRefusesTopLevelAndAllowsNested() async throws {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"combine"}"#)
            case "operations/list": (200, #"{"list":[]}"#)
            case "operations/movefile": (200, #"{"jobid":1}"#)
            case "job/status":
                (200, #"{"id":1,"finished":true,"success":true,"error":"","duration":0,"startTime":"","endTime":"","group":"job/1"}"#)
            default: (200, "{}")
            }
        }

        await #expect(throws: BrowserActionError.fixedTopLevelRename) {
            try await vm.renameItem(oldPath: "gdrive", newName: "renamed")
        }
        #expect(!BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/movefile" })

        try await vm.renameItem(oldPath: "gdrive/old.txt", newName: "new.txt")
        #expect(BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/movefile" })
    }

    /// `operations/movefile` moves single files only.
    @Test func renamingAFolderMovesItAsAJob() async throws {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"drive"}"#)
            case "operations/list": (200, Self.listJSON([("docs/old", "old", true)]))
            case "operations/stat": (200, #"{"item":null}"#)
            case "sync/move": (200, #"{"jobid":1}"#)
            case "job/status":
                (200, #"{"id":1,"finished":true,"success":true,"error":"","duration":0,"startTime":"","endTime":"","group":"job/1"}"#)
            default: (200, "{}")
            }
        }
        await vm.loadFiles()

        try await vm.renameItem(oldPath: "docs/old", newName: "new")
        let moves = BrowserMockURLProtocol.requests.filter { $0.endpoint == "sync/move" }
        #expect(moves.count == 1)
        let body = try #require(moves.first.flatMap { try JSONSerialization.jsonObject(with: $0.body) as? [String: Any] })
        #expect((body["srcFs"] as? String)?.hasSuffix("docs/old") == true)
        #expect((body["dstFs"] as? String)?.hasSuffix("docs/new") == true)
        #expect(body["_async"] as? Bool == true)
        #expect(!BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/movefile" })
    }

    @Test func aFolderIsDeletedAsAJobAndTheListReloadsWhenItFails() async throws {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"drive"}"#)
            case "operations/list": (200, Self.listJSON([("docs", "docs", true)]))
            case "operations/purge": (200, #"{"jobid":1}"#)
            case "job/status":
                (200, #"{"id":1,"finished":true,"success":false,"error":"no permission","duration":0,"startTime":"","endTime":"","group":"job/1"}"#)
            default: (200, "{}")
            }
        }
        await vm.loadFiles()
        let lists = { BrowserMockURLProtocol.requests.count { $0.endpoint == "operations/list" } }
        let before = lists()

        await #expect(throws: (any Error).self) { try await vm.deleteItems(paths: ["docs"]) }
        let purge = try #require(BrowserMockURLProtocol.requests.first { $0.endpoint == "operations/purge" })
        #expect(String(decoding: purge.body, as: UTF8.self).contains("_async"))
        #expect(lists() == before + 1)
    }

    @Test func renameItemRefusesANameThatIsTaken() async throws {
        let vm = makeViewModel { endpoint, body in
            switch endpoint {
            case "config/get": (200, #"{"type":"drive"}"#)
            case "operations/stat":
                String(data: body, encoding: .utf8)!.contains("taken.txt")
                    ? (200, #"{"item":{"Path":"docs/taken.txt","Name":"taken.txt","Size":1,"MimeType":"","ModTime":"2026-01-01T00:00:00Z","IsDir":false}}"#)
                    : (200, #"{"item":null}"#)
            case "operations/list": (200, #"{"list":[]}"#)
            case "operations/movefile": (200, #"{"jobid":1}"#)
            case "job/status":
                (200, #"{"id":1,"finished":true,"success":true,"error":"","duration":0,"startTime":"","endTime":"","group":"job/1"}"#)
            default: (200, "{}")
            }
        }

        await #expect(throws: BrowserActionError.nameTaken("taken.txt")) {
            try await vm.renameItem(oldPath: "docs/old.txt", newName: "taken.txt")
        }
        #expect(!BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/movefile" })

        try await vm.renameItem(oldPath: "docs/old.txt", newName: "free.txt")
        #expect(BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/movefile" })
    }

    @Test func renameItemAllowsAChangeOfCaseOnly() async throws {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"drive"}"#)
            case "operations/stat": (200, #"{"item":{"Path":"docs/report.pdf","Name":"report.pdf","Size":1,"MimeType":"","ModTime":"2026-01-01T00:00:00Z","IsDir":false}}"#)
            case "operations/list": (200, #"{"list":[]}"#)
            case "operations/movefile": (200, #"{"jobid":1}"#)
            case "job/status":
                (200, #"{"id":1,"finished":true,"success":true,"error":"","duration":0,"startTime":"","endTime":"","group":"job/1"}"#)
            default: (200, "{}")
            }
        }
        // S3 holds no Google documents, so the rename needs no lookup either.
        await vm.updateCapabilityEntries(["clouds": .init(shareLinks: false, backendType: "s3", schemaVersion: 1)])

        try await vm.renameItem(oldPath: "docs/report.pdf", newName: "Report.pdf")
        #expect(!BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/stat" })
        // Through a name in between: moved directly, the file is lost where
        // the server takes both names for the same file.
        #expect(BrowserMockURLProtocol.requests.count { $0.endpoint == "operations/movefile" } == 2)
    }

    @Test func eachRenameStartsFromTheFilesNameInANewField() {
        let vm = makeViewModel { _, _ in (200, "{}") }
        let file = FileItem(path: "docs/a.txt", name: "a.txt", size: 1, mimeType: "", modTime: nil,
                            isDir: false, fileID: nil, qualifiedRemotePath: "clouds:docs/a.txt")
        vm.beginRename(file)
        let first = vm.renameAttempt
        #expect(vm.renameText == "a.txt")
        #expect(vm.renamingFile?.path == "docs/a.txt")

        // Canceled after typing; the same file again starts over.
        vm.renameText = "typed"
        vm.endRename()
        #expect(vm.renamingFile == nil)
        vm.beginRename(file)
        let second = vm.renameAttempt
        #expect(vm.renameText == "a.txt")
        #expect(vm.renamingFile?.path == "docs/a.txt")
        #expect(second > first)

        // Canceled without typing: the text is unchanged, so only a new
        // field shows it again.
        vm.endRename()
        vm.beginRename(file)
        #expect(vm.renameText == "a.txt")
        #expect(vm.renameAttempt > second)
    }

    @Test func deleteWaitsForConfirmation() async throws {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"drive"}"#)
            case "operations/list":
                (200, Self.listJSON([("docs", "docs", true), ("note.txt", "note.txt", false)]))
            default: (200, "{}")
            }
        }
        await vm.loadFiles()
        let note = try #require(vm.files.first { $0.path == "note.txt" })
        let deletes = { BrowserMockURLProtocol.requests.filter { $0.endpoint == "operations/purge" || $0.endpoint == "operations/deletefile" }.count }

        vm.requestDelete(note)
        #expect(vm.pendingDelete == DeleteConfirmation(file: note, displayName: "note.txt"))
        #expect(deletes() == 0)

        vm.cancelDelete()
        #expect(vm.pendingDelete == nil)
        #expect(deletes() == 0)

        // SwiftUI closes the alert, and with it the request, before the
        // button's task runs. The delete still happens.
        vm.requestDelete(note)
        let asked = try #require(vm.pendingDelete)
        vm.cancelDelete()
        try await vm.confirmDelete(asked)
        #expect(vm.pendingDelete == nil)
        #expect(BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/deletefile" })
    }

    @Test func createFolderRefusesAtRootAndAllowsInSubfolder() async throws {
        let vm = makeViewModel { endpoint, _ in
            switch endpoint {
            case "config/get": (200, #"{"type":"combine"}"#)
            case "operations/fsinfo": (200, #"{"Features":{"CanHaveEmptyDirectories":true}}"#)
            case "operations/list": (200, #"{"list":[]}"#)
            default: (200, "{}")
            }
        }

        await #expect(throws: BrowserActionError.fixedTopLevelCreate) {
            try await vm.createFolder(name: "newroot")
        }
        #expect(!BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/mkdir" })

        vm.path = "gdrive"
        try await vm.createFolder(name: "Sub")
        #expect(BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/mkdir" })
    }

    // MARK: - Show Destination

    @Test func navigateToSelectsTheRequestedItemOnceListed() async {
        let vm = makeViewModel(remote: "s3") { endpoint, _ in
            switch endpoint {
            case "operations/list":
                (200, Self.listJSON([("Backup/IMG.heic", "IMG.heic", false), ("Backup/other.txt", "other.txt", false)]))
            default: (200, "{}")
            }
        }
        await vm.navigateTo(path: "Backup", selecting: "IMG.heic")
        let selected = vm.files.filter { vm.selection.ids.contains($0.id) }.map(\.name)
        #expect(selected == ["IMG.heic"])
        #expect(vm.pendingSelection == nil)
    }

    @Test func navigateToWithoutAnItemSelectsNothing() async {
        let vm = makeViewModel(remote: "s3") { endpoint, _ in
            switch endpoint {
            case "operations/list": (200, Self.listJSON([("Backup/IMG.heic", "IMG.heic", false)]))
            default: (200, "{}")
            }
        }
        await vm.navigateTo(path: "Backup")
        #expect(vm.selection.ids.isEmpty)
    }

    // MARK: - Listing

    @Test func listedItemsInAFolderNameTheirPathFromTheRemoteRoot() async {
        let vm = makeViewModel(remote: "s3") { endpoint, _ in
            switch endpoint {
            case "operations/list": (200, Self.listJSON([("Backup/2026/IMG.heic", "IMG.heic", false)]))
            default: (200, "{}")
            }
        }
        await vm.navigateTo(path: "Backup/2026")
        #expect(vm.files.map(\.qualifiedRemotePath) == ["s3:Backup/2026/IMG.heic"])
        #expect(vm.files.map(\.id) == ["s3:Backup/2026/IMG.heic"])
    }
}

/// Online documents in the browser: the Open in (service) menu item and the
/// rename guard, on the view model's own capabilities. The same suite as
/// above: both use one mock transport, so they run one at a time.
extension BrowserViewModelTests {
    private nonisolated static let docxMime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    private func makeDocumentViewModel(
        remote: String,
        entries: [String: CloudCapabilities.Entry] = MemberLeafTests.entries,
        responder: @escaping @Sendable (String, Data) -> (Int, String) = { _, _ in (200, "{}") }
    ) -> BrowserViewModel {
        makeViewModel(remote: remote, entries: entries, responder: responder)
    }

    private static func file(
        _ path: String, size: Int64 = -1, mimeType: String = docxMime, fileID: String? = "1AbC", hashes: [String: String]? = nil
    ) -> FileItem {
        FileItem(path: path, name: (path as NSString).lastPathComponent, size: size, mimeType: mimeType, modTime: nil,
                 isDir: false, fileID: fileID, qualifiedRemotePath: "r:\(path)", hashes: hashes)
    }

    // MARK: Open in

    @Test(arguments: [("gdrive", "Doc.docx"), ("myalias", "Doc.docx"), ("comb", "g/Doc.docx"), ("combAlias", "Doc.docx"),
                      ("#clouds", "comb/g/Doc.docx")])
    func aDocumentOnDriveOffersItsKind(remote: String, path: String) {
        let vm = makeDocumentViewModel(remote: remote)
        #expect(vm.serviceDocuments.document(for: Self.file(path))?.target.kind == .googleDocs)
        #expect(vm.serviceDocuments.document(for: Self.file(path, mimeType: "text/plain"))?.target.kind == .googleDrive)
    }

    @Test func nothingIsOfferedWhereTheBackendIsNotDriveOrUnresolved() {
        #expect(makeDocumentViewModel(remote: "comb").serviceDocuments.document(for: Self.file("l/Doc.docx")) == nil)
        #expect(makeDocumentViewModel(remote: "comb").serviceDocuments.document(for: Self.file("s/Doc.docx")) == nil)
        // A combine created moments ago: no persisted members yet.
        #expect(makeDocumentViewModel(remote: "unrouted").serviceDocuments.document(for: Self.file("g/Doc.docx")) == nil)
        #expect(makeDocumentViewModel(remote: "s3").serviceDocuments.document(for: Self.file("Doc.docx")) == nil)
        #expect(makeDocumentViewModel(remote: "gdrive", entries: [:]).serviceDocuments.document(for: Self.file("Doc.docx")) == nil)
    }

    @Test func aPlainWeblocAFolderAndAMissingIDAreNotOffered() async {
        // A drive listing asks for MD5, which is what tells the two kinds of link apart.
        let vm = makeDocumentViewModel(remote: "gdrive") { endpoint, _ in
            endpoint == "operations/list" ? (200, #"{"list":[]}"#) : (200, "{}")
        }
        await vm.loadFiles()
        let webloc = Self.file("Link.webloc", size: 120, mimeType: "application/x-link-webloc", hashes: ["md5": "d41d8cd98f00b204"])
        #expect(vm.serviceDocuments.document(for: webloc) == nil)
        let googleLink = Self.file("Form.webloc", size: 120, mimeType: "application/x-link-webloc", hashes: nil)
        #expect(vm.serviceDocuments.document(for: googleLink)?.target.kind == .googleDrive)
        #expect(vm.serviceDocuments.document(for: Self.file("Doc.docx", fileID: nil)) == nil)
        #expect(vm.serviceDocuments.document(for: Self.file("Doc.docx", fileID: "bad id")) == nil)
        #expect(vm.serviceDocuments.document(for: Self.file("Photo.jpg", size: 100, mimeType: "image/jpeg")) == nil)
        let folder = FileItem(path: "Docs", name: "Docs", size: -1, mimeType: Self.docxMime, modTime: nil, isDir: true,
                              fileID: "1AbC", qualifiedRemotePath: "r:Docs", hashes: nil)
        #expect(vm.serviceDocuments.document(for: folder) == nil)
    }

    @Test func editedCapabilitiesTakeEffectAtOnce() async {
        let vm = makeDocumentViewModel(remote: "unrouted")
        let doc = Self.file("g/Doc.docx")
        #expect(vm.serviceDocuments.document(for: doc) == nil)
        #expect(vm.displayName(for: doc) == "Doc.docx")
        await vm.updateCapabilityEntries(vm.capabilityEntries.merging(["unrouted": .init(
            shareLinks: false, fixedTopLevel: true, memberTargets: ["g": "gdrive:"], backendType: "combine", schemaVersion: 1)]) { $1 })
        #expect(vm.serviceDocuments.document(for: doc)?.target.kind == .googleDocs)
        #expect(vm.displayName(for: doc) == "Doc")
    }

    // MARK: Display

    @Test func googleDocumentsShowTheirBareName() {
        let vm = makeDocumentViewModel(remote: "gdrive")
        #expect(vm.displayName(for: Self.file("Doc.docx")) == "Doc")
        let upload = Self.file("Plan.docx", size: 3492, fileID: "1Short", hashes: ["md5": "abc"])
        #expect(vm.displayName(for: upload) == "Plan.docx")
    }

    @Test func sortingByNameUsesTheBareName() async throws {
        let vm = makeDocumentViewModel(remote: "gdrive") { endpoint, _ in
            switch endpoint {
            case "operations/list":
                (200, #"{"list":[{"Path":"Report.xlsx","Name":"Report.xlsx","Size":-1,"MimeType":"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet","ModTime":"2026-01-01T00:00:00Z","IsDir":false,"ID":"1AbC"},{"Path":"Report 2.txt","Name":"Report 2.txt","Size":5,"MimeType":"text/plain","ModTime":"2026-01-01T00:00:00Z","IsDir":false}]}"#)
            default: (200, "{}")
            }
        }
        await vm.loadFiles()
        #expect(vm.sortedFiles.map(\.name) == ["Report.xlsx", "Report 2.txt"])
    }

    @Test func renameStartsFromTheBareNameAndPutsTheSuffixBack() {
        let vm = makeDocumentViewModel(remote: "gdrive")
        vm.beginRename(Self.file("Doc.docx"))
        #expect(vm.renameText == "Doc")
        vm.renameText = "New"
        #expect(vm.renamedFileName == "New.docx")
        vm.renameText = " "
        #expect(vm.renameTextIsBlank)
        #expect(vm.renamedFileName == nil)
        vm.beginRename(Self.file("a.txt", size: 5, mimeType: "text/plain", fileID: nil))
        #expect(vm.renameText == "a.txt")
        vm.renameText = "x"
        #expect(vm.renamedFileName == "x")
        vm.endRename()
        #expect(vm.renamedFileName == nil)
    }

    @Test func theSuffixIsTheOneOfferedWhenTheRenameBegan() async {
        let vm = makeDocumentViewModel(remote: "unrouted")
        let doc = Self.file("g/Doc.docx")
        // Shown as its export: the whole name is edited.
        vm.beginRename(doc)
        #expect(vm.renameText == "Doc.docx")
        await vm.updateCapabilityEntries(vm.capabilityEntries.merging(["unrouted": .init(
            shareLinks: false, fixedTopLevel: true, memberTargets: ["g": "gdrive:"], backendType: "combine", schemaVersion: 1)]) { $1 })
        #expect(vm.serviceDocuments.document(for: doc) != nil)
        #expect(vm.renamedFileName == "Doc.docx")
    }

    @Test func deleteAsksAboutTheBareName() throws {
        let vm = makeDocumentViewModel(remote: "gdrive")
        vm.requestDelete(Self.file("Dir/Doc.docx"))
        let pending = try #require(vm.pendingDelete)
        #expect(pending.title == "Delete “Doc”?")
        #expect(pending.path == "Dir/Doc.docx")
    }

    @Test func aLinkExportIsADocumentOnlyWhileTheListingAskedForMD5() async {
        let vm = makeDocumentViewModel(remote: "gdrive") { endpoint, body in
            let request = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            let isFolderX = request?["remote"] as? String == "x"
            return endpoint == "operations/list" ? (isFolderX ? 500 : 200, isFolderX ? #"{"error":"x"}"# : #"{"list":[]}"#) : (200, "{}")
        }
        let link = Self.file("Form.webloc", size: 120, mimeType: "application/x-link-webloc")
        await vm.loadFiles()
        #expect(vm.serviceDocuments.document(for: link)?.name == "Form")
        // A listing that fails keeps nothing: the next one is shown without MD5.
        await vm.navigateTo(path: "x")
        #expect(vm.serviceDocuments.document(for: link) == nil)
        #expect(vm.displayName(for: link) == "Form.webloc")
    }

    @Test func entriesBuiltFromRemotesFollowTheSavedTopLevel() {
        let remotes = [
            Remote(name: "gdrive", type: "drive", config: [:]),
            Remote(name: "comb", type: "combine", config: ["upstreams": "g=gdrive:"]),
        ]
        let entries = CloudCapabilities.entries(from: remotes, fixedTopLevel: ["comb": true])
        let vm = makeDocumentViewModel(remote: "comb", entries: entries)
        #expect(vm.serviceDocuments.document(for: Self.file("g/Doc.docx"))?.target.kind == .googleDocs)
        let unrouted = makeDocumentViewModel(remote: "comb", entries: CloudCapabilities.entries(from: remotes))
        #expect(unrouted.serviceDocuments.document(for: Self.file("g/Doc.docx")) == nil)
    }

    // MARK: Open plan

    /// The routes of an open plan; fails the test if the plan isn't one.
    private func routes(_ plan: BrowserOpenPlan, sourceLocation: SourceLocation = #_sourceLocation) -> [(file: FileItem, route: BrowserOpenRoute)] {
        guard case .open(let routes) = plan else {
            Issue.record("expected files to open, got \(plan)", sourceLocation: sourceLocation)
            return []
        }
        return routes
    }

    @Test func aGoogleDocumentOpensOnTheWebWhateverFinderShows() throws {
        let vm = makeDocumentViewModel(remote: "gdrive")
        let target = try #require(ServiceOpenTarget(kind: .googleDocs, fileID: "1AbC"))
        let doc = Self.file("Doc.docx")
        #expect(routes(vm.openPlan(for: [doc], isInFinder: true)).map(\.route) == [.web(target.url)])
        #expect(routes(vm.openPlan(for: [doc], isInFinder: false)).map(\.route) == [.web(target.url)])
    }

    @Test func aDocumentWithoutAUsableIDIsCopied() {
        let vm = makeDocumentViewModel(remote: "gdrive")
        let plan = vm.openPlan(for: [Self.file("Doc.docx", fileID: nil)], isInFinder: true)
        #expect(routes(plan).map(\.route) == [.copy])
    }

    @Test func anUnresolvedBackendIsCopiedNotOpenedFromFinder() {
        let vm = makeDocumentViewModel(remote: "unrouted")
        #expect(routes(vm.openPlan(for: [Self.file("g/Doc.docx")], isInFinder: true)).map(\.route) == [.copy])
    }

    @Test func aPlainFileInASubfolderOpensFromFinder() {
        let vm = makeDocumentViewModel(remote: "s3")
        let file = Self.file("a/b/c.txt", size: 10, mimeType: "text/plain", fileID: nil)
        let opened = routes(vm.openPlan(for: [file], isInFinder: true))
        #expect(opened.map(\.route) == [.finder])
        #expect(opened.map(\.file.path) == ["a/b/c.txt"])
    }

    @Test func aDropboxPaperDocumentIsCopiedEvenInFinder() {
        let entries = ["dropbox": CloudCapabilities.Entry(
            shareLinks: false, fixedTopLevel: false, backendType: "dropbox", schemaVersion: 1)]
        let vm = makeDocumentViewModel(remote: "dropbox", entries: entries)
        let paper = Self.file("Notes.paper", mimeType: "application/octet-stream")
        #expect(routes(vm.openPlan(for: [paper], isInFinder: true)).map(\.route) == [.copy])
    }

    @Test func aGoogleLinkExportOpensOnTheWebOnlyWithAFileID() async throws {
        // A drive listing asks for MD5, which tells a Google link export (no hash) from an uploaded link file.
        let vm = makeDocumentViewModel(remote: "gdrive") { endpoint, _ in
            endpoint == "operations/list" ? (200, #"{"list":[]}"#) : (200, "{}")
        }
        await vm.loadFiles()
        let link = Self.file("Form.webloc", size: 120, mimeType: "application/x-link-webloc", hashes: nil)
        let target = try #require(ServiceOpenTarget(kind: .googleDrive, fileID: "1AbC"))
        #expect(routes(vm.openPlan(for: [link], isInFinder: true)).map(\.route) == [.web(target.url)])
        let unresolvable = Self.file("Form.webloc", size: 120, mimeType: "application/x-link-webloc", fileID: nil, hashes: nil)
        #expect(routes(vm.openPlan(for: [unresolvable], isInFinder: true)).map(\.route) == [.copy])
        let uploaded = Self.file("Link.webloc", size: 120, mimeType: "application/x-link-webloc", hashes: ["md5": "d41d8cd98f00b204"])
        #expect(routes(vm.openPlan(for: [uploaded], isInFinder: true)).map(\.route) == [.finder])
    }

    @Test func aPlainFileOutsideFinderIsCopied() {
        let vm = makeDocumentViewModel(remote: "s3")
        let file = Self.file("c.txt", size: 10, mimeType: "text/plain", fileID: nil)
        #expect(routes(vm.openPlan(for: [file], isInFinder: false)).map(\.route) == [.copy])
    }

    @Test func anEmptySelectionDoesNothing() {
        let vm = makeDocumentViewModel(remote: "s3")
        #expect(routes(vm.openPlan(for: [], isInFinder: true)).isEmpty)
    }

    @Test func aLoneFolderIsNavigatedAndFoldersInASelectionAreSkipped() {
        let vm = makeDocumentViewModel(remote: "s3")
        let file = Self.file("c.txt", size: 10, mimeType: "text/plain", fileID: nil)
        let folder = makeTestFileItem("a/b", isDir: true)
        guard case .navigate(let path) = vm.openPlan(for: [folder], isInFinder: true) else {
            Issue.record("a lone folder should be navigated")
            return
        }
        #expect(path == "a/b")
        #expect(routes(vm.openPlan(for: [folder, file], isInFinder: true)).map(\.file.path) == ["c.txt"])
    }

    @Test func onlyFoldersInASelectionDoNothing() {
        let vm = makeDocumentViewModel(remote: "s3")
        let folders = ["a", "b"].map { makeTestFileItem($0, isDir: true) }
        #expect(routes(vm.openPlan(for: folders, isInFinder: true)).isEmpty)
    }

    // MARK: Listing

    @Test func listingAMemberOfACombineAsksForMD5ButTheRootDoesNot() async {
        let vm = makeDocumentViewModel(remote: "comb") { endpoint, _ in
            endpoint == "operations/list" ? (200, #"{"list":[]}"#) : (200, "{}")
        }
        func listBodies() -> [String] {
            BrowserMockURLProtocol.requests.filter { $0.endpoint == "operations/list" }.map { String(decoding: $0.body, as: UTF8.self) }
        }
        await vm.loadFiles()
        #expect(listBodies().last?.contains("md5") == false)
        await vm.navigateTo(path: "g")
        #expect(listBodies().last?.contains("md5") == true)
        await vm.navigateTo(path: "s")
        #expect(listBodies().last?.contains("md5") == false)
    }

    /// A browser on the unrouted combine, showing "g" with a Google link export (no hashes),
    /// before the capabilities say "g" is a drive. A listing that asks for MD5 fails.
    private func unroutedListing(failingMD5Listing: Bool) async -> BrowserViewModel {
        let vm = makeDocumentViewModel(remote: "unrouted", entries: [:]) { endpoint, body in
            guard endpoint == "operations/list" else { return (200, "{}") }
            if failingMD5Listing, String(decoding: body, as: UTF8.self).contains("md5") { return (500, #"{"error":"x"}"#) }
            return (200, Self.listing([("g/Form.webloc", 120, "application/x-link-webloc")]))
        }
        await vm.navigateTo(path: "g")
        return vm
    }

    private static let routedEntries: [String: CloudCapabilities.Entry] = [
        "unrouted": .init(shareLinks: false, fixedTopLevel: true, memberTargets: ["g": "gdrive:"], backendType: "combine", schemaVersion: 1),
        "gdrive": .init(shareLinks: false, backendType: "drive", schemaVersion: 1),
    ]

    private func listCount() -> Int {
        BrowserMockURLProtocol.requests.filter { $0.endpoint == "operations/list" }.count
    }

    @Test func routingTheCurrentFolderToADriveReloadsItOnceWithMD5() async {
        let vm = await unroutedListing(failingMD5Listing: false)
        #expect(listCount() == 1)
        await vm.updateCapabilityEntries(Self.routedEntries)
        #expect(listCount() == 2)
        let last = BrowserMockURLProtocol.requests.last { $0.endpoint == "operations/list" }
        #expect(last.map { String(decoding: $0.body, as: UTF8.self).contains("md5") } == true)
        // The listing now asked for MD5: the same capabilities again reload nothing.
        await vm.updateCapabilityEntries(Self.routedEntries)
        #expect(listCount() == 2)
        // A link export has no MD5 and is offered, now that the listing can tell.
        #expect(vm.serviceDocuments.document(for: Self.file("g/Form.webloc", size: 120, mimeType: "application/x-link-webloc"))?.target.kind == .googleDrive)
    }

    @Test func aListingWithoutMD5NeverOffersALinkExportEvenOnceTheEntriesWouldAskForIt() async {
        // The reload that would fetch the MD5 fails: the old listing stays, and
        // with it the fact that it asked for nothing, so a possible plain
        // .webloc (no hashes shown) is not taken for a Google document.
        let vm = await unroutedListing(failingMD5Listing: true)
        await vm.updateCapabilityEntries(Self.routedEntries)
        #expect(listCount() == 2)
        #expect(vm.serviceDocuments.document(for: Self.file("g/Form.webloc", size: 120, mimeType: "application/x-link-webloc")) == nil)
    }

    @Test func aRenameInAListingWithoutMD5StatsTheFileWithMD5First() async throws {
        // The listing could not tell a link export from a plain .webloc; the
        // guard asks rclone again, with MD5, before allowing the rename.
        let vm = makeDocumentViewModel(remote: "unrouted", entries: [:]) { endpoint, body in
            let asksMD5 = String(decoding: body, as: UTF8.self).contains("md5")
            switch endpoint {
            case "operations/list" where asksMD5: return (500, #"{"error":"x"}"#)
            case "operations/list": return (200, Self.listing([("g/Form.webloc", 120, "application/x-link-webloc")]))
            case "operations/stat" where asksMD5:
                return (200, #"{"item":{"Path":"g/Form.webloc","Name":"Form.webloc","Size":120,"MimeType":"application/x-link-webloc","ModTime":"2026-01-01T00:00:00Z","IsDir":false,"ID":"1AbC"}}"#)
            default: return (200, #"{"item":null}"#)
            }
        }
        await vm.navigateTo(path: "g")
        await vm.updateCapabilityEntries(Self.routedEntries)
        await #expect(throws: BrowserActionError.serviceDocumentRename("Form.webloc")) {
            try await vm.renameItem(oldPath: "g/Form.webloc", newName: "Form.txt")
        }
        #expect(statBodies().contains { $0.contains("Form.webloc") && $0.contains("md5") })
        #expect(!renamed())
    }

    /// Waits until the mock has received `count` listings.
    private func waitForListings(_ count: Int) async throws {
        for _ in 0..<400 where listCount() < count {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(listCount() == count)
    }

    private nonisolated static func asksMD5(_ body: Data) -> Bool {
        String(decoding: body, as: UTF8.self).contains("md5")
    }

    @Test func aListingOvertakenByOneWithMD5IsDropped() async throws {
        // The first listing (no MD5: "g" isn't routed yet) is still running when
        // the capabilities route "g" to a drive; the listing asked again with MD5
        // wins, whichever answers last.
        let vm = makeDocumentViewModel(remote: "unrouted", entries: [:]) { endpoint, body in
            guard endpoint == "operations/list" else { return (200, "{}") }
            return Self.asksMD5(body)
                ? (200, Self.listing([("g/Form.webloc", 120, "application/x-link-webloc")]))
                : (200, Self.listing([("g/Old.webloc", 120, "application/x-link-webloc")]))
        }
        BrowserMockURLProtocol.hold { endpoint, body in endpoint == "operations/list" && !Self.asksMD5(body) }
        let first = Task { await vm.navigateTo(path: "g") }
        try await waitForListings(1)

        await vm.updateCapabilityEntries(Self.routedEntries)
        #expect(listCount() == 2)
        BrowserMockURLProtocol.releaseHeld()
        await first.value

        #expect(vm.files.map(\.name) == ["Form.webloc"])
        #expect(!vm.isLoading)
        #expect(vm.serviceDocuments.document(for: Self.file("g/Form.webloc", size: 120, mimeType: "application/x-link-webloc"))?.target.kind == .googleDrive)
    }

    @Test func entriesArrivingDuringAListingThatAskedForMD5DoNotListAgain() async throws {
        let vm = makeDocumentViewModel(remote: "unrouted", entries: Self.routedEntries) { endpoint, _ in
            endpoint == "operations/list"
                ? (200, Self.listing([("g/Form.webloc", 120, "application/x-link-webloc")]))
                : (200, "{}")
        }
        BrowserMockURLProtocol.hold { endpoint, _ in endpoint == "operations/list" }
        let first = Task { await vm.navigateTo(path: "g") }
        try await waitForListings(1)
        #expect(BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/list" && Self.asksMD5($0.body) })

        await vm.updateCapabilityEntries(Self.routedEntries)
        BrowserMockURLProtocol.releaseHeld()
        await first.value
        #expect(listCount() == 1)
        #expect(vm.files.map(\.name) == ["Form.webloc"])
    }

    @Test func entriesThatChangeNothingForTheFolderDoNotReloadIt() async {
        let vm = await unroutedListing(failingMD5Listing: false)
        await vm.updateCapabilityEntries([:])
        #expect(listCount() == 1)
    }

    // MARK: Rename

    private nonisolated static func listing(_ documents: [(path: String, size: Int64, mime: String)]) -> String {
        let entries = documents.map { doc in
            #"{"Path":"\#(doc.path)","Name":"\#((doc.path as NSString).lastPathComponent)","Size":\#(doc.size),"MimeType":"\#(doc.mime)","ModTime":"2026-01-01T00:00:00Z","IsDir":false,"ID":"1AbC"}"#
        }
        return #"{"list":[\#(entries.joined(separator: ","))]}"#
    }

    private func statBodies() -> [String] {
        BrowserMockURLProtocol.requests.filter { $0.endpoint == "operations/stat" }.map { String(decoding: $0.body, as: UTF8.self) }
    }

    private func renamed() -> Bool {
        BrowserMockURLProtocol.requests.contains { $0.endpoint == "operations/movefile" }
    }

    /// A browser on `remote` that lists `documents` and answers a stat of any "taken." name with a file.
    private func listedViewModel(remote: String, _ documents: [(path: String, size: Int64, mime: String)]) async -> BrowserViewModel {
        let vm = makeDocumentViewModel(remote: remote) { endpoint, body in
            switch endpoint {
            case "operations/list": (200, Self.listing(documents))
            case "config/get": (200, remote == "comb" ? #"{"type":"combine"}"# : #"{"type":"drive"}"#)
            case "operations/stat":
                String(decoding: body, as: UTF8.self).contains("taken.")
                    ? (200, #"{"item":{"Path":"taken","Name":"taken","Size":5,"MimeType":"","ModTime":"2026-01-01T00:00:00Z","IsDir":false}}"#)
                    : (200, #"{"item":null}"#)
            case "operations/movefile": (200, #"{"jobid":1}"#)
            case "job/status":
                (200, #"{"id":1,"finished":true,"success":true,"error":"","duration":0,"startTime":"","endTime":"","group":"job/1"}"#)
            default: (200, "{}")
            }
        }
        await vm.loadFiles()
        return vm
    }

    @Test func renamingADocumentToAnotherExtensionIsRefusedWithoutAnyMove() async throws {
        let vm = await listedViewModel(remote: "gdrive", [("Doc.docx", -1, Self.docxMime)])
        await #expect(throws: BrowserActionError.serviceDocumentRename("Doc.docx")) {
            try await vm.renameItem(oldPath: "Doc.docx", newName: "Doc.pdf")
        }
        #expect(!renamed())

        try await vm.renameItem(oldPath: "Doc.docx", newName: "Report.docx")
        #expect(renamed())
        // The listing already held the document: the guard asked rclone nothing.
        #expect(!statBodies().contains { $0.contains("Doc.docx") })
    }

    @Test func aPlainWeblocWithAnMD5RenamesToAnyExtension() async throws {
        let vm = makeDocumentViewModel(remote: "gdrive") { endpoint, _ in
            switch endpoint {
            case "operations/list":
                (200, #"{"list":[{"Path":"Link.webloc","Name":"Link.webloc","Size":120,"MimeType":"application/x-link-webloc","ModTime":"2026-01-01T00:00:00Z","IsDir":false,"ID":"1AbC","Hashes":{"md5":"d41d8cd98f00b204"}}]}"#)
            case "operations/movefile": (200, #"{"jobid":1}"#)
            case "job/status":
                (200, #"{"id":1,"finished":true,"success":true,"error":"","duration":0,"startTime":"","endTime":"","group":"job/1"}"#)
            default: (200, #"{"item":null}"#)
            }
        }
        await vm.loadFiles()
        try await vm.renameItem(oldPath: "Link.webloc", newName: "Link.txt")
        #expect(renamed())
    }

    @Test func renameChecksRunInOrderFixedTopLevelThenGuardThenNameTaken() async throws {
        // 1. A document at a fixed top level: the top-level refusal comes first.
        let combine = await listedViewModel(remote: "comb", [("g.docx", -1, Self.docxMime)])
        await #expect(throws: BrowserActionError.fixedTopLevelRename) {
            try await combine.renameItem(oldPath: "g.docx", newName: "g.pdf")
        }

        // 2. A refused extension change onto a taken name: the guard comes
        // before the name check, which never asks rclone about the new name.
        let vm = await listedViewModel(remote: "gdrive", [("Doc.docx", -1, Self.docxMime)])
        await #expect(throws: BrowserActionError.serviceDocumentRename("Doc.docx")) {
            try await vm.renameItem(oldPath: "Doc.docx", newName: "taken.pdf")
        }
        #expect(!statBodies().contains { $0.contains("taken.pdf") })

        // 3. A kept extension onto a taken name is still the name-taken refusal.
        await #expect(throws: BrowserActionError.nameTaken("taken.docx")) {
            try await vm.renameItem(oldPath: "Doc.docx", newName: "taken.docx")
        }
        #expect(!renamed())
    }

    @Test func aDocumentOutsideTheListingIsStatedWithMD5() async {
        let vm = makeDocumentViewModel(remote: "comb") { endpoint, _ in
            endpoint == "operations/stat"
                ? (200, #"{"item":{"Path":"g/Doc.docx","Name":"Doc.docx","Size":-1,"MimeType":"\#(Self.docxMime)","ModTime":"2026-01-01T00:00:00Z","IsDir":false,"ID":"1AbC"}}"#)
                : (200, "{}")
        }
        await #expect(throws: BrowserActionError.serviceDocumentMove("Doc.docx")) {
            try await vm.checkServiceDocumentMove(sourcePath: "g/Doc.docx", destinationPath: "sw/Doc.docx")
        }
        let stat = BrowserMockURLProtocol.requests.first { $0.endpoint == "operations/stat" }
        #expect(stat.map { String(decoding: $0.body, as: UTF8.self).contains("md5") } == true)
    }
}

// MARK: View options

extension BrowserViewModelTests {
    @Test func viewOptionsCarryOverToTheNextCloud() {
        let settings = AppSettings(defaults: ScratchDefaults.make("BrowserViewModel"))
        let drive = makeViewModel(remote: "gdrive", settings: settings) { _, _ in (200, "{}") }
        drive.viewMode = .grid
        drive.sortField = .size
        drive.sortAscending = false

        let other = makeViewModel(remote: "s3", settings: settings) { _, _ in (200, "{}") }
        #expect(other.viewMode == .grid)
        #expect(other.sortField == .size)
        #expect(other.sortAscending == false)
    }

    @Test func openBrowsersShareTheViewOptions() {
        let settings = AppSettings(defaults: ScratchDefaults.make("BrowserViewModel"))
        let first = makeViewModel(remote: "gdrive", settings: settings) { _, _ in (200, "{}") }
        let second = makeViewModel(remote: "s3", settings: settings) { _, _ in (200, "{}") }
        second.viewMode = .gallery
        second.sortField = .modified
        #expect(first.viewMode == .gallery)
        #expect(first.sortField == .modified)
    }

    @Test func viewOptionsSetInTheBrowserAreSaved() {
        let defaults = ScratchDefaults.make("BrowserViewModel")
        let vm = makeViewModel(settings: AppSettings(defaults: defaults)) { _, _ in (200, "{}") }
        vm.viewMode = .grid
        vm.sortAscending = false

        let relaunched = AppSettings(defaults: defaults)
        #expect(relaunched.browserViewMode == .grid)
        #expect(relaunched.browserSortAscending == false)
    }

    @Test func sortedFilesFollowsTheSavedDirection() async {
        let settings = AppSettings(defaults: ScratchDefaults.make("BrowserViewModel"))
        settings.browserSortAscending = false
        let vm = makeViewModel(settings: settings) { endpoint, _ in
            endpoint == "operations/list"
                ? (200, Self.listJSON([("a.txt", "a.txt", false), ("b.txt", "b.txt", false)]))
                : (200, "{}")
        }
        await vm.loadFiles()
        #expect(vm.sortedFiles.map(\.name) == ["b.txt", "a.txt"])
    }
}
