import AppKit
import Foundation
import SwiftUI
import Testing
import RcloneKit
@testable import Nimbus

/// Scripted stand-in for rclone used by `CombineCloudsSetupTests`.
final class FakeCombineCloudsClient: CombineCloudsClient, @unchecked Sendable {
    struct Created: Equatable {
        let name: String
        let type: String
        let parameters: [String: String]
        let options: [String: Bool]
    }

    struct Updated: Equatable {
        let name: String
        let parameters: [String: String]
    }

    private let lock = NSLock()
    var remotes: [String] = []
    var listRemotesError: Error?
    /// Optional hook run when `listFiles` is called (e.g. to simulate a remote
    /// appearing concurrently during target checks).
    var onListFiles: (@Sendable (String) -> Void)?
    /// fs -> outcome. Missing key returns "directory not found".
    var listOutcomes: [String: Result<[FileItem], Error>] = [:]
    var createError: Error?
    var updateError: Error?

    private(set) var listedTargets: [String] = []
    private(set) var madeTargets: [String] = []
    private(set) var created: [Created] = []
    private(set) var updated: [Updated] = []

    func listRemotes() async throws -> [String] {
        if let listRemotesError { throw listRemotesError }
        return lock.withLock { remotes }
    }

    func listFiles(fs: String, remote: String) async throws -> [FileItem] {
        let (outcome, hook): (Result<[FileItem], Error>?, (@Sendable (String) -> Void)?) = lock.withLock {
            listedTargets.append(fs)
            return (listOutcomes[fs], onListFiles)
        }
        hook?(fs)
        guard let outcome else {
            throw RcloneError.requestFailed(status: 404, message: "directory not found")
        }
        return try outcome.get()
    }

    func mkdir(fs: String, remote: String) async throws {
        lock.withLock {
            madeTargets.append(fs)
            listOutcomes[fs] = .success([])
        }
    }

    func createRemote(name: String, type: String, parameters: [String: String], options: [String: Bool]) async throws {
        if let createError { throw createError }
        lock.withLock {
            created.append(.init(name: name, type: type, parameters: parameters, options: options))
        }
    }

    func updateRemote(name: String, parameters: [String: String], options: [String: Bool]) async throws {
        if let updateError { throw updateError }
        lock.withLock {
            updated.append(.init(name: name, parameters: parameters))
        }
    }
}

@Suite("CombineCloudsSetup")
@MainActor
struct CombineCloudsSetupTests {
    private func remote(_ name: String, type: String = "drive", config: [String: String] = [:]) -> Remote {
        Remote(name: name, type: type, config: config)
    }

    private func tempDir(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CombineCloudsSetupTests-\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - Create

    @Test func createFormatsUpstreamsCreatesMissingSubfolderAndHonorsNameDefaults() async {
        let client = FakeCombineCloudsClient()
        client.remotes = ["My Drive", "s3", "Clouds"]
        client.listOutcomes["My Drive:"] = .success([])
        // s3:NewFolder is absent -> should trigger mkdir.

        let all = [remote("My Drive"), remote("s3", type: "s3"), remote("Clouds", type: "combine", config: ["upstreams": "a=s3:"])]
        let setup = CombineCloudsSetup(
            client: client,
            remotes: all,
            combineInitiallyInFinder: true,
            isInFinder: { _ in true },
            pinStore: nil,
            uploadFailureStore: nil,
            downloadedSizeStore: nil
        )

        #expect(setup.name == "Clouds 2")
        #expect(!setup.canSubmit) // 1 blank row

        setup.setEndpoint(.cloud(remote: "My Drive", path: ""), for: setup.rows[0].id)
        #expect(setup.rows[0].folderName == "My Drive")
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "s3", path: "NewFolder/"), for: setup.rows[1].id)
        #expect(setup.rows[1].folderName == "NewFolder")
        #expect(setup.canSubmit)

        await setup.submit()
        #expect(setup.phase == .done(name: "Clouds 2", wroteConfig: true))
        #expect(client.madeTargets == ["s3:NewFolder"])
        #expect(client.created == [.init(
            name: "Clouds 2",
            type: "combine",
            parameters: ["upstreams": #""My Drive=My Drive:" NewFolder=s3:NewFolder"#],
            options: ["nonInteractive": true]
        )])
    }

    @Test func folderNameFollowsPickAfterBlankWriteBackAndClearing() {
        let all = [remote("gdrive"), remote("s3", type: "s3"), remote("tax", type: "sftp")]
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            remotes: all,
            combineInitiallyInFinder: true,
            isInFinder: { _ in true },
            pinStore: nil,
            uploadFailureStore: nil,
            downloadedSizeStore: nil
        )

        let rowID = setup.rows[0].id
        // Focus/blur on an empty TextField writes back "" — must NOT lock auto-fill.
        setup.setFolderName("", for: rowID)
        setup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: rowID)
        #expect(setup.rows[0].folderName == "gdrive")

        // Typing a custom name stops auto-fill.
        setup.setFolderName("MyFiles", for: rowID)
        setup.setEndpoint(.cloud(remote: "s3", path: ""), for: rowID)
        #expect(setup.rows[0].folderName == "MyFiles")

        // Clearing the field restores auto-fill on subsequent picks.
        setup.setFolderName("", for: rowID)
        setup.setEndpoint(.cloud(remote: "tax", path: "Reports"), for: rowID)
        #expect(setup.rows[0].folderName == "Reports")
    }

    @Test func createRefusesGoneCloudTakenNameOrFileTargetAndKeepsForm() async {
        let all = [remote("gdrive"), remote("s3", type: "s3")]

        // 1. Picked cloud gone before write.
        let goneClient = FakeCombineCloudsClient()
        goneClient.remotes = ["s3"] // gdrive deleted externally
        let goneSetup = CombineCloudsSetup(
            client: goneClient, remotes: all, combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        goneSetup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: goneSetup.rows[0].id)
        await goneSetup.submit()
        guard case .failed(let goneMsg) = goneSetup.phase else {
            Issue.record("expected failure for gone cloud, got \(goneSetup.phase)"); return
        }
        #expect(goneMsg.contains("gdrive"))
        #expect(goneClient.created.isEmpty)
        goneSetup.editAgain()
        #expect(goneSetup.phase == .editing)
        #expect(goneSetup.rows.count == 1)

        // 2. Combine name taken externally between opening and Create: returns to
        //    editing with RemoteNameRules's problem and adds the name to existingNames.
        let takenClient = FakeCombineCloudsClient()
        takenClient.remotes = ["gdrive", "s3", "Clouds"]
        takenClient.listOutcomes["gdrive:"] = .success([])
        let takenSetup = CombineCloudsSetup(
            client: takenClient, remotes: all, combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        takenSetup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: takenSetup.rows[0].id)
        await takenSetup.submit()
        #expect(takenSetup.phase == .editing)
        #expect(takenSetup.name == "Clouds")
        #expect(takenSetup.nameProblem == "You already have a cloud with that name.")
        #expect(takenSetup.existingNames.contains("Clouds"))
        #expect(!takenSetup.canSubmit)
        #expect(takenClient.created.isEmpty)

        // Picking a free name clears the problem and lets Create succeed.
        takenSetup.name = "Clouds 2"
        #expect(takenSetup.nameProblem == nil)
        #expect(takenSetup.canSubmit)
        await takenSetup.submit()
        #expect(takenSetup.phase == .done(name: "Clouds 2", wroteConfig: true))
        #expect(takenClient.created.map(\.name) == ["Clouds 2"])

        // 2b. Combine name appears while checking member folders (right before createRemote).
        let raceClient = FakeCombineCloudsClient()
        raceClient.remotes = ["gdrive", "s3"]
        raceClient.listOutcomes["gdrive:"] = .success([])
        raceClient.onListFiles = { _ in
            raceClient.remotes.append("MyCombine")
        }
        let raceSetup = CombineCloudsSetup(
            client: raceClient, remotes: all, combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        raceSetup.name = "MyCombine"
        raceSetup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: raceSetup.rows[0].id)
        await raceSetup.submit()
        #expect(raceSetup.phase == .editing)
        #expect(raceSetup.name == "MyCombine")
        #expect(raceSetup.nameProblem == "You already have a cloud with that name.")
        #expect(raceSetup.existingNames.contains("MyCombine"))
        #expect(raceClient.created.isEmpty)

        // 2d. A name differing only in capitals clashes (Finder's disk is
        //     case-insensitive): default skips it, typing it is refused, and one
        //     appearing before Create is refused without a write.
        let lowerAll = [remote("gdrive"), remote("clouds", type: "combine", config: ["upstreams": "a=gdrive:"])]
        let caseClient = FakeCombineCloudsClient()
        caseClient.remotes = ["gdrive", "clouds"]
        caseClient.listOutcomes["gdrive:"] = .success([])
        let caseSetup = CombineCloudsSetup(
            client: caseClient, remotes: lowerAll, combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(caseSetup.name == "Clouds 2")
        caseSetup.name = "CLOUDS"
        #expect(caseSetup.nameProblem == "You already have a cloud called “clouds”. Names that differ only in capitals clash in Finder.")
        caseSetup.name = "clouds"
        #expect(caseSetup.nameProblem == "You already have a cloud with that name.")

        let caseRaceClient = FakeCombineCloudsClient()
        caseRaceClient.remotes = ["gdrive", "s3", "clouds"]
        caseRaceClient.listOutcomes["gdrive:"] = .success([])
        let caseRaceSetup = CombineCloudsSetup(
            client: caseRaceClient, remotes: all.filter { $0.name != "Clouds" },
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(caseRaceSetup.name == "Clouds")
        caseRaceSetup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: caseRaceSetup.rows[0].id)
        await caseRaceSetup.submit()
        #expect(caseRaceSetup.phase == .editing)
        #expect(caseRaceSetup.name == "Clouds")
        #expect(caseRaceSetup.existingNames.contains("clouds"))
        #expect(caseRaceSetup.nameProblem == "You already have a cloud called “clouds”. Names that differ only in capitals clash in Finder.")
        #expect(caseRaceClient.created.isEmpty)

        // 2c. listRemotes failure fails the submit the same way other client errors do.
        let listFailClient = FakeCombineCloudsClient()
        listFailClient.listRemotesError = RcloneError.requestFailed(status: 500, message: "rcd unreachable")
        let listFailSetup = CombineCloudsSetup(
            client: listFailClient, remotes: all, combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        listFailSetup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: listFailSetup.rows[0].id)
        await listFailSetup.submit()
        guard case .failed = listFailSetup.phase else {
            Issue.record("expected failure when listRemotes throws, got \(listFailSetup.phase)"); return
        }
        #expect(listFailClient.created.isEmpty)

        // 3. Target is a file, not a directory.
        let fileClient = FakeCombineCloudsClient()
        fileClient.remotes = ["gdrive", "s3"]
        fileClient.listOutcomes["gdrive:notes.txt"] = .failure(
            RcloneError.requestFailed(status: 500, message: "is a file not a directory")
        )
        let fileSetup = CombineCloudsSetup(
            client: fileClient, remotes: all, combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        fileSetup.setEndpoint(.cloud(remote: "gdrive", path: "notes.txt"), for: fileSetup.rows[0].id)
        await fileSetup.submit()
        guard case .failed(let fileMsg) = fileSetup.phase else {
            Issue.record("expected failure for file target, got \(fileSetup.phase)"); return
        }
        #expect(fileMsg.contains("file"))
        #expect(fileClient.madeTargets.isEmpty)
        #expect(fileClient.created.isEmpty)
    }

    /// The check of each target reads rclone's own text, not the words Nimbus
    /// or macOS shows, which follow the app's language.
    @Test(arguments: ["directory not found", "es un archivo: is a file not a directory"])
    func targetCheckIgnoresDisplayText(text: String) async {
        let client = FakeCombineCloudsClient()
        client.remotes = ["gdrive"]
        client.listOutcomes["gdrive:x"] = .failure(SpanishError(text: text))
        let setup = CombineCloudsSetup(
            client: client, remotes: [remote("gdrive")], combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        setup.setEndpoint(.cloud(remote: "gdrive", path: "x"), for: setup.rows[0].id)
        await setup.submit()
        #expect(setup.phase == .failed(text))
        #expect(client.madeTargets.isEmpty)
        #expect(client.created.isEmpty)
    }

    @Test func createRequiresAtLeastOneMemberAndValidName() async {
        let client = FakeCombineCloudsClient()
        let setup = CombineCloudsSetup(
            client: client, remotes: [remote("gdrive")], combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil, initialRows: []
        )
        #expect(!setup.canSubmit)
        await setup.submit()
        #expect(setup.phase == .editing)
        #expect(client.created.isEmpty)

        setup.addRow()
        setup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: setup.rows[0].id)
        setup.name = "-bad"
        #expect(setup.nameProblem != nil)
        #expect(!setup.canSubmit)
    }

    // MARK: - Edit, re-picking saved rows, dirty check, unchanged members written as read

    @Test func repickingSavedRowReplacesMemberAndFollowsNewPick() async throws {
        let pinDir = tempDir("repick-pins")
        let failDir = tempDir("repick-fails")
        let sizeDir = tempDir("repick-sizes")
        defer {
            try? FileManager.default.removeItem(at: pinDir)
            try? FileManager.default.removeItem(at: failDir)
            try? FileManager.default.removeItem(at: sizeDir)
        }
        let pins = PinStore(directory: pinDir)
        let failures = UploadFailureStore(directory: failDir)
        let downloadedSizes = DownloadedSizeStore(directory: sizeDir)
        let v = Data([1, 2])
        try pins.setPinned(true, identifiers: ["clouds:Work/doc.txt"], domain: "clouds")
        try failures.record("clouds:Work/unsent.txt", domain: "clouds")
        try downloadedSizes.recordSample("clouds:Work/doc.docx", contentVersion: v, size: 6_557, domain: "clouds")

        let gdrive = remote("gdrive")
        let b2 = remote("b2", type: "b2")
        let combine = remote("clouds", type: "combine", config: ["upstreams": "Work=gdrive:Work"])
        let all = [gdrive, b2, combine]
        let members = CombineClouds.editableMembers(of: combine, in: all)!

        let client = FakeCombineCloudsClient()
        client.remotes = ["gdrive", "b2"]
        client.listOutcomes["b2:Work"] = .success([])
        client.listOutcomes["b2:Reports"] = .success([])

        let setup = CombineCloudsSetup(
            client: client, editing: "clouds", members: members, remotes: all,
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: pins, uploadFailureStore: failures, downloadedSizeStore: downloadedSizes
        )
        let savedID = setup.rows[0].id

        // Picking the same target with a trailing slash is NOT a change.
        setup.setEndpoint(.cloud(remote: "gdrive", path: "Work/"), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(setup.rows[0].isSavedRow)
        #expect(!setup.hasMemberChanges)

        // Picking a different cloud whose default name collides with the old saved
        // folder name detaches the row into a new member (keeping `id` stable so
        // SwiftUI TextFields keep focus), avoids "Work" -> "Work 2", and counts
        // the old member as removed (triggers discard confirmation).
        setup.setEndpoint(.cloud(remote: "b2", path: "Work"), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(!setup.rows[0].isSavedRow)
        #expect(setup.rows[0].folderName == "Work 2")
        #expect(setup.canSubmit)
        #expect(setup.foldersNeedingDiscardConfirmation == [.init(folder: "Work", files: ["unsent.txt"])])

        // Typing the old folder name back trips the one-save rule with the cloud-name wording.
        setup.setFolderName("Work", for: savedID)
        let problem = setup.rowProblem(for: setup.rows[0])
        #expect(problem == #"The folder "Work" was used for gdrive/Work until now. Use a different name, or remove it and save first."#)
        #expect(!setup.canSubmit)

        // Clearing and picking another subfolder follows the new pick cleanly.
        setup.setFolderName("", for: savedID)
        setup.setEndpoint(.cloud(remote: "b2", path: "Reports"), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(setup.rows[0].folderName == "Reports")
        #expect(setup.canSubmit)

        // Confirmed save removes the replaced member's pins, failed-upload markers, and downloaded sizes.
        await setup.submit(confirmedDiscard: true)
        #expect(setup.phase == .done(name: "clouds", wroteConfig: true))
        #expect(pins.pins(domain: "clouds").isEmpty)
        #expect(failures.failures(domain: "clouds").isEmpty)
        #expect(downloadedSizes.size(of: "clouds:Work/doc.docx", contentVersion: v, domain: "clouds") == nil)
    }

    @Test func repickingSavedRowBackToOriginalTargetRestoresIdentityAndKeepsStableID() async throws {
        let pinDir = tempDir("repick-back-pins")
        let failDir = tempDir("repick-back-fails")
        let sizeDir = tempDir("repick-back-sizes")
        defer {
            try? FileManager.default.removeItem(at: pinDir)
            try? FileManager.default.removeItem(at: failDir)
            try? FileManager.default.removeItem(at: sizeDir)
        }
        let pins = PinStore(directory: pinDir)
        let failures = UploadFailureStore(directory: failDir)
        let downloadedSizes = DownloadedSizeStore(directory: sizeDir)
        let v = Data([1, 2])
        try pins.setPinned(true, identifiers: ["clouds:Work/doc.txt"], domain: "clouds")
        try failures.record("clouds:Work/unsent.txt", domain: "clouds")
        try downloadedSizes.recordSample("clouds:Work/doc.docx", contentVersion: v, size: 6_557, domain: "clouds")

        let gdrive = remote("gdrive")
        let b2 = remote("b2", type: "b2")
        let combine = remote("clouds", type: "combine", config: ["upstreams": "Work=gdrive:Work/"])
        let all = [gdrive, b2, combine]
        let members = CombineClouds.editableMembers(of: combine, in: all)!

        let client = FakeCombineCloudsClient()
        client.remotes = ["gdrive", "b2"]
        client.listOutcomes["b2:"] = .success([])

        let setup = CombineCloudsSetup(
            client: client, editing: "clouds", members: members, remotes: all,
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: pins, uploadFailureStore: failures, downloadedSizeStore: downloadedSizes
        )
        let savedID = setup.rows[0].id

        // 1. Typing a character into the subfolder and deleting it keeps `id`
        //    stable and restores saved identity with no changes or discard prompt.
        setup.setEndpoint(.cloud(remote: "gdrive", path: "Worka"), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(!setup.rows[0].isSavedRow)
        #expect(setup.hasMemberChanges)
        #expect(!setup.foldersNeedingDiscardConfirmation.isEmpty)

        setup.setEndpoint(.cloud(remote: "gdrive", path: "Work"), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(setup.rows[0].isSavedRow)
        #expect(setup.rows[0].folderName == "Work")
        #expect(!setup.hasMemberChanges)
        #expect(!setup.canSubmit)
        #expect(setup.foldersNeedingDiscardConfirmation.isEmpty)

        // 2. Picking another cloud, then picking the original cloud + subfolder
        //    back, restores saved identity and keeps pins intact when saving
        //    another change.
        setup.setEndpoint(.cloud(remote: "b2", path: ""), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(!setup.rows[0].isSavedRow)
        #expect(setup.rows[0].folderName == "b2")

        setup.setEndpoint(.cloud(remote: "gdrive", path: "Work"), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(setup.rows[0].isSavedRow)
        #expect(setup.rows[0].folderName == "Work")
        #expect(!setup.hasMemberChanges)
        #expect(setup.foldersNeedingDiscardConfirmation.isEmpty)

        // Add a second cloud and save: Work's original raw target and stores stay intact.
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "b2", path: ""), for: setup.rows[1].id)
        await setup.submit(confirmedDiscard: false)
        #expect(setup.phase == .done(name: "clouds", wroteConfig: true))
        #expect(client.listedTargets == ["b2:"])
        #expect(client.updated == [.init(name: "clouds", parameters: ["upstreams": "Work=gdrive:Work/ b2=b2:"])])
        #expect(pins.pins(domain: "clouds") == ["clouds:Work/doc.txt"])
        #expect(failures.failures(domain: "clouds") == ["clouds:Work/unsent.txt"])
        #expect(downloadedSizes.size(of: "clouds:Work/doc.docx", contentVersion: v, domain: "clouds") == 6_557)
    }

    @Test func repickingSavedRowBackKeepsUserRenamedFolderName() async throws {
        let pinDir = tempDir("repick-rename-pins")
        defer { try? FileManager.default.removeItem(at: pinDir) }
        let pins = PinStore(directory: pinDir)
        try pins.setPinned(true, identifiers: ["clouds:docs/note.txt"], domain: "clouds")

        let gdrive = remote("gdrive")
        let b2 = remote("b2", type: "b2")
        let combine = remote("clouds", type: "combine", config: ["upstreams": "docs=gdrive:docs"])
        let all = [gdrive, b2, combine]
        let members = CombineClouds.editableMembers(of: combine, in: all)!

        let client = FakeCombineCloudsClient()
        client.remotes = ["gdrive", "b2"]

        let setup = CombineCloudsSetup(
            client: client, editing: "clouds", members: members, remotes: all,
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: pins, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        let savedID = setup.rows[0].id

        // Saved row `docs` -> rename to `papers` -> pick another cloud -> pick original back.
        setup.setFolderName("papers", for: savedID)
        setup.setEndpoint(.cloud(remote: "b2", path: ""), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(!setup.rows[0].isSavedRow)
        #expect(setup.rows[0].folderName == "b2")

        setup.setEndpoint(.cloud(remote: "gdrive", path: "docs"), for: savedID)
        #expect(setup.rows[0].id == savedID)
        #expect(setup.rows[0].isSavedRow)
        #expect(!setup.rows[0].targetChangedFromSaved)
        #expect(setup.rows[0].folderName == "papers")
        #expect(setup.hasMemberChanges)
        #expect(setup.canSubmit)

        // Subfolder-edit detach and revert also keeps the renamed folder name.
        setup.setEndpoint(.cloud(remote: "gdrive", path: "docs2"), for: savedID)
        #expect(!setup.rows[0].isSavedRow)
        setup.setEndpoint(.cloud(remote: "gdrive", path: "docs/"), for: savedID)
        #expect(setup.rows[0].isSavedRow)
        #expect(setup.rows[0].folderName == "papers")

        // Save reflects only the rename: target isn't re-listed, upstreams keeps
        // original target under `papers`, and pins move rather than being removed.
        await setup.submit()
        #expect(setup.phase == .done(name: "clouds", wroteConfig: true))
        #expect(client.listedTargets.isEmpty)
        #expect(client.updated == [.init(name: "clouds", parameters: ["upstreams": "papers=gdrive:docs"])])
        #expect(pins.pins(domain: "clouds") == ["clouds:papers/note.txt"])
    }

    @Test func editWritesUnchangedMembersAsReadAndAllowsFinderSwitchOnlySave() async {
        let client = FakeCombineCloudsClient()
        client.remotes = ["gdrive", "s3"]
        client.listOutcomes["s3:"] = .success([])

        let gdrive = remote("gdrive")
        let s3 = remote("s3", type: "s3")
        let combine = remote("clouds", type: "combine", config: ["upstreams": "Work=gdrive:Work/"])
        let all = [gdrive, s3, combine]
        let members = CombineClouds.editableMembers(of: combine, in: all)!

        let setup = CombineCloudsSetup(
            client: client, editing: "clouds", members: members, remotes: all,
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(!setup.hasMemberChanges)
        #expect(!setup.canSubmit)

        // Trailing-slash-equivalent subfolder pick doesn't count as changed.
        setup.setEndpoint(.cloud(remote: "gdrive", path: "Work"), for: setup.rows[0].id)
        #expect(!setup.hasMemberChanges)

        // Add a second member -> `Work` must be written back with its original `gdrive:Work/` target
        // and not re-listed.
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "s3", path: ""), for: setup.rows[1].id)
        #expect(setup.hasMemberChanges)
        #expect(setup.canSubmit)

        await setup.submit()
        #expect(setup.phase == .done(name: "clouds", wroteConfig: true))
        #expect(client.listedTargets == ["s3:"])
        #expect(client.updated == [.init(
            name: "clouds",
            parameters: ["upstreams": "Work=gdrive:Work/ s3=s3:"]
        )])

        // Finder-switch-only edit writes nothing to rclone (including combine switch only).
        let rootCombine = remote("clouds2", type: "combine", config: ["upstreams": "gdrive=gdrive: s3=s3:"])
        let rootMembers = CombineClouds.editableMembers(of: rootCombine, in: [gdrive, s3, rootCombine])!
        let switchOnlyClient = FakeCombineCloudsClient()
        let switchSetup = CombineCloudsSetup(
            client: switchOnlyClient, editing: "clouds2", members: rootMembers, remotes: [gdrive, s3, rootCombine],
            combineInitiallyInFinder: true, isInFinder: { $0 == "gdrive" },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(!switchSetup.canSubmit)
        switchSetup.setFinderShown(false, for: "gdrive")
        switchSetup.setFinderShown(true, for: "s3")
        #expect(switchSetup.canSubmit)
        await switchSetup.submit()
        #expect(switchSetup.phase == .done(name: "clouds2", wroteConfig: false))
        #expect(switchOnlyClient.updated.isEmpty)
        #expect(switchSetup.cloudsToHideInFinder == ["gdrive"])
        #expect(switchSetup.cloudsToShowInFinder == ["s3"])

        // Toggling ONLY the combine's own Finder switch enables Save and writes nothing.
        let combineSwitchClient = FakeCombineCloudsClient()
        let combineSwitchSetup = CombineCloudsSetup(
            client: combineSwitchClient, editing: "clouds2", members: rootMembers, remotes: [gdrive, s3, rootCombine],
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(!combineSwitchSetup.canSubmit)
        #expect(!combineSwitchSetup.isCombineBeingHidden)
        combineSwitchSetup.setCombineInFinder(false)
        #expect(combineSwitchSetup.isCombineBeingHidden)
        #expect(combineSwitchSetup.combineFinderAction == .hide)
        #expect(combineSwitchSetup.canSubmit)
        await combineSwitchSetup.submit()
        #expect(combineSwitchSetup.phase == .done(name: "clouds2", wroteConfig: false))
        #expect(combineSwitchClient.updated.isEmpty)
    }

    @Test func missingCloudRowBlocksSaveUntilRemoved() {
        let gdrive = remote("gdrive")
        let combine = remote("clouds", type: "combine", config: ["upstreams": "gdrive=gdrive: old=gone:"])
        let all = [gdrive, combine]
        let members = CombineClouds.editableMembers(of: combine, in: all)!

        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(), editing: "clouds", members: members, remotes: all,
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(setup.rows[1].isMissing)
        #expect(setup.rowProblem(for: setup.rows[1]) != nil)
        #expect(!setup.canSubmit)

        setup.removeRow(id: setup.rows[1].id)
        #expect(setup.canSubmit)
    }

    // MARK: - Show in Finder switches

    @Test func finderSwitchesTrackCombineSwitchSubfolderFlagRefusalsAndOverridePruning() throws {
        let dir = tempDir("switches")
        defer { try? FileManager.default.removeItem(at: dir) }
        let failures = UploadFailureStore(directory: dir)
        try failures.record("s3:bad.txt", domain: "s3")

        let all = [remote("gdrive"), remote("s3", type: "s3"), remote("tax", type: "sftp"), remote("hidden")]
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            remotes: all,
            combineInitiallyInFinder: true,
            isInFinder: { $0 != "hidden" },
            pinStore: nil,
            uploadFailureStore: failures,
            downloadedSizeStore: nil,
            initialRows: []
        )

        #expect(setup.combineDisplayName == "Clouds")
        setup.name = "All Clouds"
        #expect(setup.combineDisplayName == "All Clouds")
        setup.name = "   "
        #expect(setup.combineDisplayName == "Clouds")
        setup.name = "Clouds"
        #expect(setup.combineFinderAction == .integrateNew(addToFinder: true))

        setup.addRow()
        setup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: setup.rows[0].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "s3", path: ""), for: setup.rows[1].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "tax", path: "2026"), for: setup.rows[2].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "hidden", path: ""), for: setup.rows[3].id)

        let switches = setup.finderSwitches
        #expect(switches.map(\.cloud) == ["gdrive", "s3", "tax", "hidden"])

        // gdrive: shown, root, can turn off.
        #expect(switches[0].initiallyShown)
        #expect(switches[0].isOn)
        #expect(!switches[0].isSubfolderOnly)
        #expect(switches[0].canTurnOff)
        #expect(switches[0].turnOffRefusalReason == nil)

        // s3: shown, has failed uploads -> cannot turn off, reason shown.
        #expect(switches[1].hasFailedUploads)
        #expect(!switches[1].canTurnOff)
        #expect(switches[1].turnOffRefusalReason != nil)
        setup.setFinderShown(false, for: "s3")
        #expect(setup.finderSwitches[1].isOn)

        // tax: shown, subfolder-only -> can turn off with subfolder flag set.
        #expect(switches[2].isSubfolderOnly)
        #expect(switches[2].canTurnOff)
        setup.setFinderShown(false, for: "tax")
        #expect(setup.finderSwitches[2].isBeingHidden)

        // hidden: initially off -> can turn on (and back off).
        #expect(!switches[3].initiallyShown)
        #expect(!switches[3].isOn)
        setup.setFinderShown(true, for: "hidden")
        #expect(setup.cloudsToShowInFinder == ["hidden"])
        #expect(setup.cloudsToHideInFinder == ["tax"])

        // Turning the combine's switch off turns back on any cloud switched off
        // in this sheet (tax), keeps clouds switched on (hidden), updates
        // combineFinderAction to addToFinder: false, and refuses turning clouds off.
        setup.setCombineInFinder(false)
        #expect(!setup.combineInFinder)
        #expect(!setup.isCombineBeingHidden) // create mode: no removal warning
        #expect(setup.combineFinderAction == .integrateNew(addToFinder: false))
        #expect(setup.finderSwitches[2].isOn)
        #expect(setup.cloudsToHideInFinder.isEmpty)
        #expect(setup.cloudsToShowInFinder == ["hidden"])
        #expect(!setup.finderSwitches[0].canTurnOff)
        #expect(setup.finderSwitches[0].turnOffRefusalReason == "Turn on Clouds first, or gdrive would leave Finder entirely.")
        setup.setFinderShown(false, for: "gdrive")
        #expect(setup.finderSwitches[0].isOn)

        // Turning the combine's switch back on re-allows turning clouds off,
        // without re-hiding tax.
        setup.setCombineInFinder(true)
        #expect(setup.combineFinderAction == .integrateNew(addToFinder: true))
        #expect(setup.finderSwitches[2].isOn)
        #expect(setup.finderSwitches[0].canTurnOff)

        // Removing a cloud's row drops its Finder override so re-adding it starts fresh.
        setup.setFinderShown(false, for: "gdrive")
        #expect(!setup.finderSwitches[0].isOn)
        setup.removeRow(id: setup.rows[0].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: setup.rows.last!.id)
        #expect(setup.finderSwitches.first { $0.cloud == "gdrive" }?.isOn == true)

        // Create mode starting with combine off can toggle combine on and pass addToFinder: true.
        let startedOff = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            remotes: all,
            combineInitiallyInFinder: false,
            isInFinder: { $0 != "hidden" },
            pinStore: nil,
            uploadFailureStore: failures,
            downloadedSizeStore: nil,
            initialRows: []
        )
        startedOff.addRow()
        startedOff.setEndpoint(.cloud(remote: "gdrive", path: ""), for: startedOff.rows[0].id)
        startedOff.addRow()
        startedOff.setEndpoint(.cloud(remote: "hidden", path: ""), for: startedOff.rows[1].id)

        #expect(startedOff.combineFinderAction == .integrateNew(addToFinder: false))
        #expect(!startedOff.finderSwitches[0].canTurnOff)
        #expect(startedOff.finderSwitches[0].turnOffRefusalReason == "Turn on Clouds first, or gdrive would leave Finder entirely.")
        startedOff.setFinderShown(false, for: "gdrive")
        #expect(startedOff.finderSwitches[0].isOn)

        // Turning an already-hidden cloud on (and back off) still works while combine is off.
        startedOff.setFinderShown(true, for: "hidden")
        #expect(startedOff.finderSwitches[1].isOn)
        #expect(startedOff.finderSwitches[1].canTurnOff)
        startedOff.setFinderShown(false, for: "hidden")
        #expect(!startedOff.finderSwitches[1].isOn)

        // Turning combine on in create mode switches addToFinder to true and allows hiding gdrive.
        startedOff.setCombineInFinder(true)
        #expect(startedOff.combineFinderAction == .integrateNew(addToFinder: true))
        #expect(startedOff.finderSwitches[0].canTurnOff)
        startedOff.setFinderShown(false, for: "gdrive")
        #expect(startedOff.cloudsToHideInFinder == ["gdrive"])
    }

    @Test func finderSwitchesCompareAgainstStateWhenTheSheetOpened() {
        var shown: Set<String> = ["gdrive"]
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(), remotes: [remote("gdrive")],
            combineInitiallyInFinder: true, isInFinder: { shown.contains($0) },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        setup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: setup.rows[0].id)
        setup.setFinderShown(false, for: "gdrive")
        #expect(setup.finderSwitches.first?.isBeingHidden == true)
        // The post-save Finder steps hide gdrive while the sheet is still up.
        shown.remove("gdrive")
        #expect(setup.finderSwitches.first?.initiallyShown == true)
        #expect(setup.finderSwitches.first?.isBeingHidden == true)
        #expect(setup.cloudsToHideInFinder == ["gdrive"])
    }

    @Test func iconTypesFollowAnAliasToItsTarget() {
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            remotes: [remote("gdrive"), remote("work", type: "alias", config: ["remote": "gdrive:Work"])],
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(setup.iconTypes["gdrive"] == "drive")
        #expect(setup.iconTypes["work"] == "drive")
    }

    // MARK: - Pins and upload-failure discard on save

    @Test func saveMovesPinsOnRenameRemovesOnDeleteAndDiscardsFailedUploadsOnlyAfterSuccess() async throws {
        let pinDir = tempDir("pins")
        let failDir = tempDir("failures")
        let sizeDir = tempDir("sizes")
        defer {
            try? FileManager.default.removeItem(at: pinDir)
            try? FileManager.default.removeItem(at: failDir)
            try? FileManager.default.removeItem(at: sizeDir)
        }
        let pins = PinStore(directory: pinDir)
        let failures = UploadFailureStore(directory: failDir)
        let downloadedSizes = DownloadedSizeStore(directory: sizeDir)
        let v = Data([1, 2])

        try pins.setPinned(true, identifiers: [
            "clouds:Work",
            "clouds:Work/budget.xlsx",
            "clouds:Tax/return.pdf",
            "clouds:Archive/old.zip",
        ], domain: "clouds")
        try failures.record("clouds:Work/unsent.txt", domain: "clouds")
        try failures.record("clouds:Tax/failed.pdf", domain: "clouds")
        try downloadedSizes.recordSample("clouds:Work/budget.xlsx", contentVersion: v, size: 5_087, domain: "clouds")
        try downloadedSizes.recordSample("clouds:Tax/return.docx", contentVersion: v, size: 2_048, domain: "clouds")
        try downloadedSizes.recordSample("clouds:Archive/old.docx", contentVersion: v, size: 4_096, domain: "clouds")

        let gdrive = remote("gdrive")
        let tax = remote("tax", type: "sftp")
        let s3 = remote("s3", type: "s3")
        let b2 = remote("b2", type: "b2")
        let combine = remote("clouds", type: "combine", config: [
            "upstreams": "Work=gdrive:Work Tax=tax: Archive=s3:Archive"
        ])
        let all = [gdrive, tax, s3, b2, combine]
        let members = CombineClouds.editableMembers(of: combine, in: all)!

        let client = FakeCombineCloudsClient()
        client.remotes = ["gdrive", "tax", "s3", "b2"]
        client.listOutcomes["b2:NewArchive"] = .success([])
        client.updateError = RcloneError.requestFailed(status: 500, message: "write failed")

        let setup = CombineCloudsSetup(
            client: client, editing: "clouds", members: members, remotes: all,
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: pins, uploadFailureStore: failures, downloadedSizeStore: downloadedSizes
        )

        // Rename Work -> Projects (same target); remove Tax; re-pick Archive -> b2:NewArchive
        // (replaces Archive and auto-fills NewArchive).
        setup.setFolderName("Projects", for: setup.rows[0].id)
        setup.removeRow(id: setup.rows[1].id) // Tax
        setup.setEndpoint(.cloud(remote: "b2", path: "NewArchive"), for: setup.rows[1].id)
        #expect(setup.rows[1].folderName == "NewArchive")

        // Both Work (renamed) and Tax (removed) have failed uploads and require confirmation.
        #expect(setup.foldersNeedingDiscardConfirmation == [
            .init(folder: "Work", files: ["unsent.txt"]),
            .init(folder: "Tax", files: ["failed.pdf"]),
        ])

        // Submitting without confirmation is a no-op.
        await setup.submit(confirmedDiscard: false)
        #expect(setup.phase == .editing)
        #expect(client.updated.isEmpty)

        // Confirmed submit fails at rclone -> pins, failure markers, and downloaded sizes MUST remain intact.
        await setup.submit(confirmedDiscard: true)
        guard case .failed = setup.phase else {
            Issue.record("expected failed write, got \(setup.phase)"); return
        }
        #expect(pins.pins(domain: "clouds").contains("clouds:Work/budget.xlsx"))
        #expect(pins.pins(domain: "clouds").contains("clouds:Tax/return.pdf"))
        #expect(failures.failures(domain: "clouds") == ["clouds:Work/unsent.txt", "clouds:Tax/failed.pdf"])
        #expect(downloadedSizes.size(of: "clouds:Work/budget.xlsx", contentVersion: v, domain: "clouds") == 5_087)
        #expect(downloadedSizes.size(of: "clouds:Tax/return.docx", contentVersion: v, domain: "clouds") == 2_048)
        #expect(downloadedSizes.size(of: "clouds:Archive/old.docx", contentVersion: v, domain: "clouds") == 4_096)

        // Retry with working client -> pins and downloaded sizes move for Projects, removed for Tax and Archive; failure markers cleared.
        setup.editAgain()
        client.updateError = nil
        await setup.submit(confirmedDiscard: true)
        #expect(setup.phase == .done(name: "clouds", wroteConfig: true))
        #expect(pins.pins(domain: "clouds") == ["clouds:Projects", "clouds:Projects/budget.xlsx"])
        #expect(failures.failures(domain: "clouds").isEmpty)
        #expect(downloadedSizes.size(of: "clouds:Work/budget.xlsx", contentVersion: v, domain: "clouds") == nil)
        #expect(downloadedSizes.size(of: "clouds:Projects/budget.xlsx", contentVersion: v, domain: "clouds") == 5_087)
        #expect(downloadedSizes.size(of: "clouds:Tax/return.docx", contentVersion: v, domain: "clouds") == nil)
        #expect(downloadedSizes.size(of: "clouds:Archive/old.docx", contentVersion: v, domain: "clouds") == nil)
    }
}

extension CombineCloudsSetupTests {
    @Test func removingAndReaddingASavedMemberKeepsItsPinsAndFailedUploads() async throws {
        let pinDir = tempDir("pins-readd")
        let failDir = tempDir("failures-readd")
        let sizeDir = tempDir("sizes-readd")
        defer {
            try? FileManager.default.removeItem(at: pinDir)
            try? FileManager.default.removeItem(at: failDir)
            try? FileManager.default.removeItem(at: sizeDir)
        }
        let pins = PinStore(directory: pinDir)
        let failures = UploadFailureStore(directory: failDir)
        let downloadedSizes = DownloadedSizeStore(directory: sizeDir)
        let v = Data([1, 2])
        try pins.setPinned(true, identifiers: ["clouds:Work/report.pdf"], domain: "clouds")
        try failures.record("clouds:Work/draft.txt", domain: "clouds")
        try downloadedSizes.recordSample("clouds:Work/doc.docx", contentVersion: v, size: 6_557, domain: "clouds")

        let all = [
            remote("gdrive"), remote("tax", type: "sftp"), remote("b2", type: "b2"),
            remote("clouds", type: "combine", config: ["upstreams": "Work=gdrive:Work Tax=tax:"]),
        ]
        let members = CombineClouds.editableMembers(of: all[3], in: all)!
        let client = FakeCombineCloudsClient()
        client.remotes = ["gdrive", "tax", "b2", "clouds"]
        client.listOutcomes["gdrive:Work"] = .success([])
        client.listOutcomes["b2:"] = .success([])
        let setup = CombineCloudsSetup(
            client: client, editing: "clouds", members: members, remotes: all,
            combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: pins, uploadFailureStore: failures, downloadedSizeStore: downloadedSizes
        )

        // Remove Work, then add it back with the same target: no change at all.
        setup.removeRow(id: setup.rows[0].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "gdrive", path: "Work"), for: setup.rows[1].id)
        #expect(setup.rows[1].folderName == "Work")
        #expect(!setup.hasMemberChanges)
        #expect(!setup.canSubmit)
        #expect(setup.foldersNeedingDiscardConfirmation.isEmpty)

        // With a real change alongside, Save keeps Work's pins, failure markers, and downloaded sizes.
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "b2", path: ""), for: setup.rows[2].id)
        #expect(setup.foldersNeedingDiscardConfirmation.isEmpty)
        await setup.submit()
        guard case .done = setup.phase else {
            Issue.record("expected done, got \(setup.phase)"); return
        }
        #expect(pins.pins(domain: "clouds").contains("clouds:Work/report.pdf"))
        #expect(failures.failures(domain: "clouds") == ["clouds:Work/draft.txt"])
        #expect(downloadedSizes.size(of: "clouds:Work/doc.docx", contentVersion: v, domain: "clouds") == 6_557)
    }

    @Test func nameClashPrefersAnExactMatchAndIsDeterministic() {
        #expect(RemoteNameRules.existingName(matching: "Clouds", in: ["clouds", "Clouds", "CLOUDS"]) == "Clouds")
        #expect(RemoteNameRules.existingName(matching: "cLoUdS", in: ["clouds", "CLOUDS"]) == "CLOUDS")
        #expect(RemoteNameRules.existingName(matching: "other", in: ["clouds"]) == nil)
        #expect(RemoteNameRules.uniqueName(base: "Clouds", taken: ["clouds", "CLOUDS 2"]) == "Clouds 3")
    }
}

@Suite("CombineClouds text")
@MainActor
struct CombineCloudsTextTests {
    @Test(arguments: [
        (1, "Work: f1"),
        (2, "Work: f1, f2"),
        (3, "Work: f1, f2, f3"),
        (5, "Work: f1, f2, f3, f4, f5"),
        (6, "Work: f1, f2, f3, f4, f5 (+1 more)"),
        (7, "Work: f1, f2, f3, f4, f5 (+2 more)"),
    ])
    func discardMessageListsFiveFilesThenACount(files: Int, line: String) {
        let work = CombineCloudsSetup.PendingDiscard(folder: "Work", files: (1...files).map { "f\($0)" })
        let home = CombineCloudsSetup.PendingDiscard(folder: "Home", files: ["a.txt"])
        #expect(CombineCloudsSheet.discardMessage(for: [work, home]) == """
            These folders have changes that haven't finished uploading and will be discarded when you save:

            \(line)
            Home: a.txt
            """)
    }

    /// The names offered when nothing better is known. They go into rclone's
    /// config and aren't catalog keys; this runs in English, so it checks the
    /// words only.
    @Test func fallbackNames() {
        #expect(CombineClouds.defaultFolderName(cloud: "::", subfolder: "", taken: []) == "Folder")
        #expect(CombineClouds.defaultFolderName(cloud: "::", subfolder: "", taken: ["folder"]) == "Folder 2")
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(), remotes: [], combineInitiallyInFinder: true, isInFinder: { _ in true },
            pinStore: nil, uploadFailureStore: nil, downloadedSizeStore: nil
        )
        #expect(setup.name == "Clouds")
    }
}

@Suite("CombineCloudsFinderSteps")
@MainActor
struct CombineCloudsFinderStepsTests {
    private struct StubError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    private final class StepState {
        var events: [String] = []
        var hiddenDomains: Set<String> = []
        var failAdd = false
        var failShow: Set<String> = []
        var failHide: Set<String> = []
    }

    @Test func prepareMarksHiddenBeforeWriteOnlyForCreateAddToFinderFalseAndRollsBackSafely() {
        let state = StepState()
        let steps = CombineCloudsFinderSteps(
            markHidden: { name in
                state.events.append("markHidden:\(name)")
                return state.hiddenDomains.insert(name).inserted
            },
            unmarkHidden: { name in
                state.events.append("unmarkHidden:\(name)")
                state.hiddenDomains.remove(name)
            },
            reloadAfterWrite: {},
            integrateNewCombine: { _, _ in [] },
            retryAddCombine: { _ in [] },
            showCloud: { _ in },
            hideCloud: { _ in }
        )

        // Create with addToFinder: false -> marks hidden before write; rollback undoes on failed write.
        let prepared = steps.prepare(combineName: "Clouds", combineAction: .integrateNew(addToFinder: false))
        #expect(state.events == ["markHidden:Clouds"])
        #expect(state.hiddenDomains == ["Clouds"])
        #expect(prepared.insertedName == "Clouds")

        steps.rollback(prepared)
        #expect(state.events == ["markHidden:Clouds", "unmarkHidden:Clouds"])
        #expect(state.hiddenDomains.isEmpty)

        // Create with addToFinder: true -> not marked hidden; rollback is a no-op.
        state.events = []
        let notHidden = steps.prepare(combineName: "Clouds", combineAction: .integrateNew(addToFinder: true))
        #expect(state.events.isEmpty)
        #expect(state.hiddenDomains.isEmpty)
        #expect(notHidden.insertedName == nil)
        steps.rollback(notHidden)
        #expect(state.events.isEmpty)

        // Edit mode actions -> never touch hidden state before write.
        for action in [
            CombineCloudsFinderSteps.CombineAction.unchanged(inFinder: false),
            .unchanged(inFinder: true),
            .show,
            .hide,
        ] {
            let editPrepared = steps.prepare(combineName: "Clouds", combineAction: action)
            #expect(editPrepared.insertedName == nil)
            steps.rollback(editPrepared)
        }
        #expect(state.events.isEmpty)

        // Name already in disabled set before prepare -> left in the set on failure rollback.
        state.hiddenDomains = ["Clouds"]
        let preexisting = steps.prepare(combineName: "Clouds", combineAction: .integrateNew(addToFinder: false))
        #expect(state.events == ["markHidden:Clouds"])
        #expect(preexisting.insertedName == nil)
        steps.rollback(preexisting)
        #expect(state.events == ["markHidden:Clouds"])
        #expect(state.hiddenDomains == ["Clouds"])
    }

    @Test func skipsHidesWhenCombineAddFailsAndRetriesAddFirstThenHides() async {
        let state = StepState()
        state.failAdd = true

        let steps = CombineCloudsFinderSteps(
            markHidden: { state.hiddenDomains.insert($0).inserted },
            unmarkHidden: { state.hiddenDomains.remove($0) },
            reloadAfterWrite: { state.events.append("reload") },
            integrateNewCombine: { name, addToFinder in
                state.events.append("integrate:\(name):\(addToFinder)")
                return state.failAdd ? [RemoteIntegrationFailure(remoteName: name, message: "add failed")] : []
            },
            retryAddCombine: { name in
                state.events.append("retryAdd:\(name)")
                return state.failAdd ? [RemoteIntegrationFailure(remoteName: name, message: "still failing")] : []
            },
            showCloud: { name in state.events.append("show:\(name)") },
            hideCloud: { name in state.events.append("hide:\(name)") }
        )

        let first = await steps.run(
            combineName: "Clouds",
            wroteConfig: true,
            combineAction: .integrateNew(addToFinder: true),
            cloudsToShow: ["s3"],
            cloudsToHide: ["gdrive", "b2"]
        )
        #expect(state.events == ["reload", "integrate:Clouds:true", "show:s3"])
        #expect(first.addFailures.map(\.remoteName) == ["Clouds"])
        #expect(first.showFailures.isEmpty)
        #expect(first.hideFailures.isEmpty)
        #expect(first.pendingHides == ["gdrive", "b2"])

        // Retry while combine add still fails -> hides remain skipped.
        state.events = []
        let second = await steps.retry(after: first)
        #expect(state.events == ["retryAdd:Clouds"])
        #expect(second.addFailures.map(\.remoteName) == ["Clouds"])
        #expect(second.pendingHides == ["gdrive", "b2"])

        // Retry once combine add succeeds -> adds combine first, then hides pending clouds.
        state.events = []
        state.failAdd = false
        let third = await steps.retry(after: second)
        #expect(state.events == ["retryAdd:Clouds", "hide:gdrive", "hide:b2"])
        #expect(!third.hasFailures)
        #expect(third.pendingHides.isEmpty)
    }

    @Test func failuresAreWordedByUserFacingError() async {
        let error = RcloneError.requestFailed(status: 500, message: "boom")
        let steps = CombineCloudsFinderSteps(
            markHidden: { _ in true },
            unmarkHidden: { _ in },
            reloadAfterWrite: {},
            integrateNewCombine: { _, _ in [] },
            retryAddCombine: { _ in [] },
            showCloud: { _ in throw error },
            hideCloud: { _ in throw error }
        )
        let outcome = await steps.run(
            combineName: "Clouds",
            wroteConfig: false,
            combineAction: .hide,
            cloudsToShow: ["s3"],
            cloudsToHide: []
        )
        #expect(outcome.allFailures.map(\.message) == [UserFacingError.text(error), UserFacingError.text(error)])
        #expect(UserFacingError.text(error) == "Request failed (500): boom")
    }

    @Test func createWithCombineSwitchOffPassesAddToFinderFalseAndSkipsHides() async {
        let state = StepState()
        let steps = CombineCloudsFinderSteps(
            markHidden: { state.hiddenDomains.insert($0).inserted },
            unmarkHidden: { state.hiddenDomains.remove($0) },
            reloadAfterWrite: { state.events.append("reload") },
            integrateNewCombine: { name, addToFinder in
                state.events.append("integrate:\(name):\(addToFinder)")
                return []
            },
            retryAddCombine: { _ in [] },
            showCloud: { name in state.events.append("show:\(name)") },
            hideCloud: { name in state.events.append("hide:\(name)") }
        )

        let outcome = await steps.run(
            combineName: "Clouds",
            wroteConfig: true,
            combineAction: .integrateNew(addToFinder: false),
            cloudsToShow: ["s3"],
            cloudsToHide: ["gdrive"]
        )
        #expect(state.events == ["reload", "integrate:Clouds:false", "show:s3"])
        #expect(!outcome.hasFailures)
        #expect(outcome.pendingHides.isEmpty)
    }

    @Test func editShowCombineGatesHidesAndRetriesCombineShowFirst() async {
        let state = StepState()
        state.failShow = ["Clouds"]

        let steps = CombineCloudsFinderSteps(
            markHidden: { state.hiddenDomains.insert($0).inserted },
            unmarkHidden: { state.hiddenDomains.remove($0) },
            reloadAfterWrite: { state.events.append("reload") },
            integrateNewCombine: { _, _ in [] },
            retryAddCombine: { _ in [] },
            showCloud: { name in
                state.events.append("show:\(name)")
                if state.failShow.contains(name) { throw StubError(message: "show boom") }
            },
            hideCloud: { name in state.events.append("hide:\(name)") }
        )

        let first = await steps.run(
            combineName: "Clouds",
            wroteConfig: false,
            combineAction: .show,
            cloudsToShow: ["s3"],
            cloudsToHide: ["gdrive"]
        )
        #expect(state.events == ["show:Clouds", "show:s3"])
        #expect(first.combineShowFailures.map(\.remoteName) == ["Clouds"])
        #expect(first.hideFailures.isEmpty)
        #expect(first.pendingHides == ["gdrive"])

        // Retry after combine show succeeds -> shows combine via showCloud, then hides gdrive.
        state.events = []
        state.failShow = []
        let second = await steps.retry(after: first)
        #expect(state.events == ["show:Clouds", "hide:gdrive"])
        #expect(!second.hasFailures)
        #expect(second.pendingHides.isEmpty)
    }

    @Test func editHideCombineHidesCombineAndRetriesOnFailure() async {
        let state = StepState()
        state.failHide = ["Clouds"]

        let steps = CombineCloudsFinderSteps(
            markHidden: { state.hiddenDomains.insert($0).inserted },
            unmarkHidden: { state.hiddenDomains.remove($0) },
            reloadAfterWrite: { state.events.append("reload") },
            integrateNewCombine: { _, _ in [] },
            retryAddCombine: { _ in [] },
            showCloud: { name in state.events.append("show:\(name)") },
            hideCloud: { name in
                state.events.append("hide:\(name)")
                if state.failHide.contains(name) { throw StubError(message: "hide boom") }
            }
        )

        let first = await steps.run(
            combineName: "Clouds",
            wroteConfig: false,
            combineAction: .hide,
            cloudsToShow: ["s3"],
            cloudsToHide: []
        )
        #expect(state.events == ["show:s3", "hide:Clouds"])
        #expect(first.hideFailures.map(\.remoteName) == ["Clouds"])

        state.events = []
        state.failHide = []
        let retried = await steps.retry(after: first)
        #expect(state.events == ["hide:Clouds"])
        #expect(!retried.hasFailures)
    }

    @Test func tracksAddShowAndHideFailuresSeparatelyAndRetriesOnlyFailedItems() async {
        let state = StepState()
        state.failShow = ["s3"]
        state.failHide = ["b2"]

        let steps = CombineCloudsFinderSteps(
            markHidden: { state.hiddenDomains.insert($0).inserted },
            unmarkHidden: { state.hiddenDomains.remove($0) },
            reloadAfterWrite: { state.events.append("reload") },
            integrateNewCombine: { _, _ in [] },
            retryAddCombine: { _ in [] },
            showCloud: { name in
                state.events.append("show:\(name)")
                if state.failShow.contains(name) { throw StubError(message: "show boom") }
            },
            hideCloud: { name in
                state.events.append("hide:\(name)")
                if state.failHide.contains(name) { throw StubError(message: "hide boom") }
            }
        )

        let first = await steps.run(
            combineName: "Clouds",
            wroteConfig: true,
            combineAction: .unchanged(inFinder: true),
            cloudsToShow: ["s3", "tax"],
            cloudsToHide: ["gdrive", "b2"]
        )
        #expect(state.events == ["reload", "show:s3", "show:tax", "hide:gdrive", "hide:b2"])
        #expect(first.addFailures.isEmpty)
        #expect(first.showFailures.map(\.remoteName) == ["s3"])
        #expect(first.hideFailures.map(\.remoteName) == ["b2"])
        #expect(first.allFailures.map(\.remoteName) == ["s3", "b2"])

        state.events = []
        state.failShow = []
        state.failHide = []
        let retried = await steps.retry(after: first)
        #expect(state.events == ["show:s3", "hide:b2"])
        #expect(!retried.hasFailures)
    }

    @Test func switchOnlyEditSkipsReloadAndAppliesShowAndHide() async {
        let state = StepState()
        let steps = CombineCloudsFinderSteps(
            markHidden: { state.hiddenDomains.insert($0).inserted },
            unmarkHidden: { state.hiddenDomains.remove($0) },
            reloadAfterWrite: { state.events.append("reload") },
            integrateNewCombine: { name, addToFinder in
                state.events.append("integrate:\(name):\(addToFinder)")
                return []
            },
            retryAddCombine: { _ in [] },
            showCloud: { name in state.events.append("show:\(name)") },
            hideCloud: { name in state.events.append("hide:\(name)") }
        )

        let outcome = await steps.run(
            combineName: "Clouds",
            wroteConfig: false,
            combineAction: .unchanged(inFinder: true),
            cloudsToShow: ["s3"],
            cloudsToHide: ["gdrive"]
        )
        #expect(state.events == ["show:s3", "hide:gdrive"])
        #expect(!outcome.hasFailures)
    }
}

@Suite("CombineCloudsSheetSnapshots", .serialized)
@MainActor
struct CombineCloudsSheetSnapshotTests {
    private func environmentSettings() -> AppSettings {
        let defaults = ScratchDefaults.make("CombineCloudsSheet")
        defaults.set(true, forKey: "addNewRemotesToFinder")
        return AppSettings(defaults: defaults)
    }

    private func environmentMonitor() -> CloudMonitor {
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CombineCloudsMonitor"))
        return CloudMonitor(loadRemotes: { [] }, status: status)
    }

    /// Hosts `view` briefly so `onGeometryChange` measures the body height,
    /// returning the sheet's fitted size at `CombineCloudsSheet.sheetWidth`.
    private func measureFittedSize(_ view: CombineCloudsSheet) -> CGSize {
        let wrapped = view
            .environment(environmentSettings())
            .environment(FileProviderBridge())
            .environment(MountConfigStore())
            .environment(environmentMonitor())
        let hostingView = NSHostingView(rootView: wrapped)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: CombineCloudsSheet.sheetWidth, height: CombineCloudsSheet.maxSheetHeight),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentView = hostingView
        window.orderFront(nil)
        window.display()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        hostingView.layoutSubtreeIfNeeded()
        return hostingView.fittingSize
    }

    private func render(_ view: CombineCloudsSheet, named name: String) throws {
        let fitted = measureFittedSize(view)
        let height = min(CombineCloudsSheet.maxSheetHeight, max(CombineCloudsSheet.minSheetHeight, ceil(fitted.height)))
        try SnapshotHelpers.assertHostedSnapshot(
            view
                .environment(environmentSettings())
                .environment(FileProviderBridge())
                .environment(MountConfigStore())
                .environment(environmentMonitor()),
            size: CGSize(width: CombineCloudsSheet.sheetWidth, height: height),
            named: name
        )
    }

    @Test func sheetHeightGrowsWithRowsAndCapsAtMaximum() {
        let remotes = (1...5).map { Remote(name: "cloud\($0)", type: "drive", config: [:]) }

        func makeSheet(rowCount: Int) -> CombineCloudsSheet {
            let setup = CombineCloudsSetup(
                client: FakeCombineCloudsClient(),
                remotes: remotes,
                combineInitiallyInFinder: true,
                isInFinder: { _ in true },
                pinStore: nil,
                uploadFailureStore: nil,
                downloadedSizeStore: nil,
                initialRows: []
            )
            for idx in 0..<rowCount {
                setup.addRow()
                setup.setEndpoint(.cloud(remote: "cloud\(idx + 1)", path: ""), for: setup.rows[idx].id)
            }
            return CombineCloudsSheet(client: RcloneClient(port: 5999), setup: setup)
        }

        let oneRow = measureFittedSize(makeSheet(rowCount: 1))
        let twoRows = measureFittedSize(makeSheet(rowCount: 2))
        let fiveRows = measureFittedSize(makeSheet(rowCount: 5))

        #expect(oneRow.width == CombineCloudsSheet.sheetWidth)
        #expect(oneRow.height < twoRows.height)
        #expect(oneRow.height < CombineCloudsSheet.maxSheetHeight)
        #expect(fiveRows.height == CombineCloudsSheet.maxSheetHeight)
    }

    @Test func rendersEmptyCombineSheet() throws {
        let remotes = [
            Remote(name: "gdrive", type: "drive", config: [:]),
            Remote(name: "s3", type: "s3", config: [:]),
        ]
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            remotes: remotes,
            combineInitiallyInFinder: true,
            isInFinder: { _ in true },
            pinStore: nil,
            uploadFailureStore: nil,
            downloadedSizeStore: nil
        )
        try render(
            CombineCloudsSheet(client: RcloneClient(port: 5999), setup: setup),
            named: "CombineClouds-empty"
        )
    }

    @Test func rendersTwoMembers() throws {
        let remotes = [
            Remote(name: "gdrive", type: "drive", config: [:]),
            Remote(name: "s3", type: "s3", config: [:]),
        ]
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            remotes: remotes,
            combineInitiallyInFinder: true,
            isInFinder: { _ in true },
            pinStore: nil,
            uploadFailureStore: nil,
            downloadedSizeStore: nil
        )
        setup.setEndpoint(.cloud(remote: "gdrive", path: ""), for: setup.rows[0].id)
        setup.addRow()
        setup.setEndpoint(.cloud(remote: "s3", path: "Photos"), for: setup.rows[1].id)
        try render(
            CombineCloudsSheet(client: RcloneClient(port: 5999), setup: setup),
            named: "CombineClouds-two-members"
        )
    }

    @Test func rendersMissingMemberInEditMode() throws {
        let gdrive = Remote(name: "gdrive", type: "drive", config: [:])
        let combine = Remote(name: "Clouds", type: "combine", config: [
            "upstreams": "gdrive=gdrive: Archive=gone:Old"
        ])
        let remotes = [gdrive, combine]
        let members = CombineClouds.editableMembers(of: combine, in: remotes)!
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            editing: "Clouds",
            members: members,
            remotes: remotes,
            combineInitiallyInFinder: true,
            isInFinder: { _ in true },
            pinStore: nil,
            uploadFailureStore: nil,
            downloadedSizeStore: nil
        )
        try render(
            CombineCloudsSheet(
                client: RcloneClient(port: 5999),
                setup: setup,
                onEditRaw: {}
            ),
            named: "CombineClouds-edit-missing"
        )
    }

    @Test func rendersFinderSwitchOffWarning() throws {
        let remotes = [
            Remote(name: "gdrive", type: "drive", config: [:]),
            Remote(name: "s3", type: "s3", config: [:]),
        ]
        let setup = CombineCloudsSetup(
            client: FakeCombineCloudsClient(),
            remotes: remotes,
            combineInitiallyInFinder: true,
            isInFinder: { _ in true },
            pinStore: nil,
            uploadFailureStore: nil,
            downloadedSizeStore: nil
        )
        setup.setEndpoint(.cloud(remote: "s3", path: "Photos"), for: setup.rows[0].id)
        setup.setFinderShown(false, for: "s3")
        try render(
            CombineCloudsSheet(client: RcloneClient(port: 5999), setup: setup),
            named: "CombineClouds-finder-warning"
        )
    }
}
