import Foundation
import RcloneKit
import ResticKit
import SwiftUI
import Testing
@testable import Nimbus

/// A repository with two snapshots, answering without running restic.
private final class FakeRepository: ResticReading, @unchecked Sendable {
    static let backedUp = Date(timeIntervalSince1970: 1_798_300_000)
    static let laptop = ResticSnapshot(
        id: "aaaa1111", shortID: "aaaa", time: backedUp, hostname: "MacBook", username: "sam",
        paths: ["/Users/sam/Documents"], tags: ["daily"])
    static let studio = ResticSnapshot(
        id: "bbbb2222", shortID: "bbbb", time: backedUp.addingTimeInterval(-86_400), hostname: "Studio", username: "sam",
        paths: ["/Users/sam/Pictures", "/Users/sam/Music"], tags: [])

    var folders: [String: [ResticEntry]] = [
        "/": [entry("/Users", .folder)],
        "/Users/sam": [entry("/Users/sam/Documents", .folder)],
        "/Users/sam/Documents": [
            entry("/Users/sam/Documents/Budget 10.xlsx", .file, size: 48_200),
            entry("/Users/sam/Documents/Budget 9.xlsx", .file, size: 47_100),
            entry("/Users/sam/Documents/Contracts", .folder),
            entry("/Users/sam/Documents/Notes.md", .file, size: 2_300),
        ],
    ]
    /// Folders whose listing waits until `release` is called.
    var slow: Set<String> = []
    var restoreError: (any Error)?
    var restoreHangs = false
    private(set) var restored: (names: [String], folder: String, target: URL)?

    static func entry(_ path: String, _ kind: ResticEntry.Kind, size: Int64? = nil) -> ResticEntry {
        ResticEntry(name: (path as NSString).lastPathComponent, path: path, kind: kind, size: size, modified: backedUp)
    }

    func snapshots() async throws -> [ResticSnapshot] { [Self.laptop, Self.studio] }

    func contents(of folder: String, in snapshotID: String) async throws -> [ResticEntry] {
        // Ends early when cancelled, and still answers, as a late reply would.
        if slow.contains(folder) { try? await Task.sleep(for: .seconds(30)) }
        guard let entries = folders[folder] else { throw ResticError.pathNotFound(folder) }
        return entries
    }

    func restore(names: [String], from folder: String, in snapshotID: String, to target: URL,
                 existingFiles: ResticRepository.ExistingFiles,
                 progress: @escaping @Sendable (ResticRestoreProgress) -> Void) async throws -> ResticRestoreSummary {
        restored = (names, folder, target)
        progress(.init(fraction: 0.5, bytesRestored: 1, totalBytes: 2))
        if restoreHangs { try await Task.sleep(for: .seconds(30)) }
        if let restoreError { throw restoreError }
        return .init(itemsRestored: names.count, filesSkipped: 0, bytesRestored: 2)
    }
}

private final class FakePasswords: ResticPasswordStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [ResticLocation: String]

    init(_ saved: [ResticLocation: String] = [:]) { self.saved = saved }

    func password(for location: ResticLocation) -> String? { lock.withLock { saved[location] } }
    func save(_ password: String, for location: ResticLocation) -> Bool {
        lock.withLock { saved[location] = password }
        return true
    }
    func delete(for location: ResticLocation) { lock.withLock { saved[location] = nil } }
}

@Suite("ResticBrowser", .serialized)
@MainActor
struct ResticBrowserTests {
    private let repository = FakeRepository()
    private let passwords = FakePasswords()
    private let location = ResticLocation(remote: "b2", path: "backups/mac")
    private let settings = AppSettings(defaults: ScratchDefaults.make("ResticBrowser"))

    private func model(restic: String? = "/opt/homebrew/bin/restic") -> ResticBrowserModel {
        let repository = repository
        return ResticBrowserModel(cloud: "b2", settings: settings, services: .init(
            locate: { restic },
            reader: { _, _, password in
                guard password == "correct" else { throw ResticError.wrongPassword }
                return repository
            },
            passwords: passwords))
    }

    private func opened() async -> ResticBrowserModel {
        let model = model()
        model.endpoint = .cloud(remote: "b2", path: "/backups/mac/")
        model.password = "correct"
        model.open()
        await model.waitForOpen()
        await model.waitForListing()
        return model
    }

    private func names(_ model: ResticBrowserModel) -> [String]? {
        guard case .loaded(let entries) = model.listing else { return nil }
        return entries.map(\.name)
    }

    private func scratchFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "NimbusTests.Restic.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Opening

    @Test func openingShowsTheNewestSnapshotWhereItsFolderIs() async {
        let model = await opened()

        #expect(model.phase == .open)
        #expect(model.snapshot == FakeRepository.laptop)
        #expect(model.folder == "/Users/sam")
        #expect(names(model) == ["Documents"])
        #expect(model.password.isEmpty)
        #expect(passwords.password(for: location) == "correct")
        #expect(settings.resticRepositoryPaths == ["b2": "backups/mac"])
    }

    @Test func wrongPasswordStaysOnTheFormAndIsNotSaved() async {
        let model = model()
        model.password = "wrong"
        model.open()
        await model.waitForOpen()

        #expect(model.phase == .form)
        #expect(model.problem == UserFacingError.text(ResticError.wrongPassword))
        #expect(settings.resticRepositoryPaths.isEmpty)
        #expect(passwords.password(for: ResticLocation(remote: "b2", path: "")) == nil)
    }

    @Test func passwordIsOnlyKeptWhenAsked() async {
        passwords.save("correct", for: location)
        let model = model()
        model.endpoint = .cloud(remote: "b2", path: "backups/mac")
        model.password = "correct"
        model.remembersPassword = false
        model.open()
        await model.waitForOpen()

        #expect(model.phase == .open)
        #expect(passwords.password(for: location) == nil)
    }

    @Test func savedPasswordOpensTheLastRepository() async {
        settings.resticRepositoryPaths = ["b2": "backups/mac"]
        passwords.save("correct", for: location)
        let model = model()
        await model.openSaved()

        #expect(model.phase == .open)
        #expect(model.location == location)
    }

    @Test func forgettingThePasswordReturnsToTheForm() async {
        let model = await opened()
        await model.forgetPassword()

        #expect(model.phase == .form)
        #expect(passwords.password(for: location) == nil)
        #expect(settings.resticRepositoryPaths.isEmpty)
    }

    @Test func withoutResticNothingOpens() {
        let model = model(restic: nil)
        model.password = "correct"

        #expect(model.isResticMissing)
        #expect(!model.canOpen)
    }

    // MARK: Browsing

    @Test func foldersComeFirstAndNumbersSortAsNumbers() async {
        let model = await opened()
        model.open(path: "/Users/sam/Documents")
        await model.waitForListing()

        #expect(names(model) == ["Contracts", "Budget 9.xlsx", "Budget 10.xlsx", "Notes.md"])
        #expect(model.trail.map(\.path) == ["/Users", "/Users/sam", "/Users/sam/Documents"])
    }

    @Test func snapshotStoredFromTheRootFallsBackToTheRoot() async {
        repository.folders["/Users/sam"] = nil
        let model = await opened()

        #expect(model.folder == "/")
        #expect(names(model) == ["Users"])
    }

    @Test func missingFolderSaysSo() async {
        let model = await opened()
        model.show(folder: "/gone")
        await model.waitForListing()

        #expect(model.listing == .failed(UserFacingError.text(ResticError.pathNotFound("/gone"))))
    }

    @Test func lateListingIsIgnored() async {
        let model = await opened()
        repository.slow = ["/Users/sam/Documents"]
        model.show(folder: "/Users/sam/Documents")
        await Task.yield()
        model.show(folder: "/")
        await model.waitForListing()
        try? await Task.sleep(for: .milliseconds(50))

        #expect(model.folder == "/")
        #expect(names(model) == ["Users"])
    }

    @Test func groupsByComputerAndFolder() {
        let laptop = FakeRepository.laptop, studio = FakeRepository.studio
        let older = ResticSnapshot(id: "cccc", shortID: "cccc", time: .distantPast, hostname: "MacBook",
                                   username: "sam", paths: ["/etc"], tags: [])
        let all = [laptop, studio, older]

        #expect(ResticSnapshotGroup.groups(all, by: .host) == [
            .init(title: "MacBook", snapshots: [laptop, older]), .init(title: "Studio", snapshots: [studio]),
        ])
        #expect(ResticSnapshotGroup.groups(all, by: .folder).map(\.title)
            == ["/Users/sam/Documents", "/Users/sam/Pictures, /Users/sam/Music", "/etc"])
        #expect(ResticSnapshotGroup.groups(all, by: .date).map(\.snapshots.count) == [1, 1, 1])
    }

    // MARK: Restoring

    @Test func restoringOneItemIsListedAsATransfer() async throws {
        let target = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: target) }
        let transfers = TransferStore()
        let model = await opened()
        model.selection = ["/Users/sam/Documents"]
        let task = try #require(model.restore(to: target, transfers: transfers))
        #expect(transfers.activeTransfers.count == 1)
        await task.value

        let transfer = try #require(transfers.transfers.first)
        #expect(transfer.origin == .restic)
        #expect(transfer.record?.outcome == .completed)
        #expect(transfer.srcFs == "b2:backups/mac/Users/sam/Documents")
        #expect(transfer.cloudFs == transfer.srcFs)
        #expect(transfer.dstFs == MacDownloader.folderPath(target) + "/Documents")
        #expect(repository.restored?.names == ["Documents"])
        #expect(repository.restored?.folder == "/Users/sam")
    }

    @Test func failedRestoreKeepsItsReason() async throws {
        let transfers = TransferStore()
        repository.restoreError = ResticError.wrongPassword
        let model = await opened()
        model.selection = ["/Users/sam/Documents"]
        await model.restore(to: URL(filePath: "/nonexistent"), transfers: transfers)?.value

        #expect(transfers.transfers.first?.record?.outcome == .failed(UserFacingError.text(ResticError.wrongPassword)))
    }

    @Test func cancellingTheTransferStopsTheRestore() async throws {
        let transfers = TransferStore()
        repository.restoreHangs = true
        let model = await opened()
        model.selection = ["/Users/sam/Documents"]
        let task = try #require(model.restore(to: URL(filePath: "/nonexistent"), transfers: transfers))
        await transfers.cancel(id: try #require(transfers.transfers.first?.id))
        await task.value

        #expect(task.isCancelled)
        #expect(transfers.transfers.map(\.record?.outcome) == [.cancelled])
    }

    @Test func restoreNextToSameNamesGetsItsOwnFolder() throws {
        let target = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: target) }
        func destination() throws -> String {
            ResticBrowserModel.destination(
                for: ["Notes.md"], in: target, snapshotTime: Date(timeIntervalSince1970: 0),
                timeZone: try #require(TimeZone(identifier: "UTC"))).lastPathComponent
        }
        #expect(try destination() == target.lastPathComponent)

        try Data().write(to: target.appending(path: "Notes.md"))
        #expect(try destination() == "Restored (1970-01-01 00.00)")

        try FileManager.default.createDirectory(at: target.appending(path: "Restored (1970-01-01 00.00)"),
                                                withIntermediateDirectories: false)
        #expect(try destination() == "Restored (1970-01-01 00.00) 2")
    }

    @Test func historyWithARestoreIsVersion4() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "history.json")
        let transfers = TransferStore(history: TransferHistoryFile(url: url))
        let id = UUID()
        transfers.addRestore(id: id, srcFs: "b2:backups/a", dstFs: "/tmp/a", cancel: {})
        await transfers.finishRestore(id: id, status: .completed)

        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["version"] as? Int == 4)
        #expect(try await TransferHistoryFile(url: url).load().map(\.origin) == [.restic])
    }

    // MARK: Snapshots

    private func sheet(_ model: ResticBrowserModel) -> some View {
        ResticSheet(remoteNames: ["b2"], client: RcloneClient(), model: model)
            .environment(TransferStore())
    }

    @Test func rendersTheForm() throws {
        let model = model()
        model.endpoint = .cloud(remote: "b2", path: "backups/mac")
        try SnapshotHelpers.assertHostedSnapshot(
            sheet(model), size: CGSize(width: 520, height: 470), named: "Restic-form")
    }

    @Test func rendersMissingRestic() throws {
        try SnapshotHelpers.assertHostedSnapshot(
            sheet(model(restic: nil)), size: CGSize(width: 520, height: 470), named: "Restic-not-installed")
    }

    @Test func rendersTheBrowser() async throws {
        let model = await opened()
        model.open(path: "/Users/sam/Documents")
        await model.waitForListing()
        model.selection = ["/Users/sam/Documents/Budget 9.xlsx"]
        try SnapshotHelpers.assertHostedSnapshot(
            sheet(model), size: CGSize(width: 900, height: 600), named: "Restic-browser")
    }
}
