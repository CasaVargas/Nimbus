import Foundation
import Testing
import RcloneKit
@testable import Nimbus

/// History that never touches disk.
private actor NullHistory: TransferHistoryPersisting {
    func load() async throws -> [TransferRecord] { [] }
    func save(_ records: [TransferRecord]) async throws {}
    func quarantineCorruptFile() async {}
}

@Suite("CopySyncViewModel request")
@MainActor
struct CopySyncViewModelTests {
    let source = TransferEndpoint.local(path: "/Users/j/Documents")
    let destination = TransferEndpoint.cloud(remote: "b2", path: "mac/Docs")
    let id = UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000")!
    let now = Date(timeIntervalSince1970: 1_794_000_000)

    private func viewModel(_ policy: ConflictPolicy = .rename) -> CopySyncViewModel {
        CopySyncViewModel(client: RcloneClient(port: 5572), conflictPolicy: policy)
    }

    private func request(_ vm: CopySyncViewModel, _ operation: TransferOperation, dryRun: Bool = false) -> SyncRequest {
        vm.request(operation: operation, source: source, destination: destination,
                   dryRun: dryRun, nimbusUUID: id, now: now)
    }

    // MARK: - Copy: existing files

    @Test func keepBothCopyWritesAConflictCopyAndNothingElse() {
        let r = request(viewModel(.rename), .copy)
        #expect(r.operation == .copy)
        #expect(r.suffix == "_conflict-1A2B3C4D")
        #expect(r.ignoreExisting == false)
        #expect(r.backupDir == nil)
        #expect(r.maxDelete == nil)
        let config = r.parameters["_config"] as? [String: any Sendable]
        #expect(config?["Suffix"] as? String == "_conflict-1A2B3C4D")
        #expect(config?["SuffixKeepExtension"] as? Bool == true)
        #expect(config?.count == 2)
    }

    @Test func keepBothUsesTheSameSuffixAsADrop() {
        #expect(ConflictPolicy.rename.suffix(nimbusUUID: id) == ConflictPolicy.conflictSuffix(for: id))
        #expect(request(viewModel(.rename), .copy).suffix == ConflictPolicy.conflictSuffix(for: id))
    }

    @Test func skipCopyIgnoresExisting() {
        let r = request(viewModel(.skip), .copy)
        #expect(r.ignoreExisting == true)
        #expect(r.suffix == nil)
    }

    @Test func replaceCopyHasNoConflictFlags() {
        let r = request(viewModel(.overwrite), .copy)
        #expect(r.ignoreExisting == false)
        #expect(r.suffix == nil)
        #expect(r.parameters["_config"] == nil)
    }

    @Test func startsFromTheAppDefault() {
        #expect(viewModel(.skip).options.conflictPolicy == .skip)
    }

    // MARK: - Sync: removal limit and versions

    @Test func syncHasTheRemovalLimitAndNoConflictFlags() {
        let r = request(viewModel(.skip), .sync)
        #expect(r.operation == .sync)
        #expect(r.maxDelete == CopySyncOptions.defaultRemovalLimit)
        #expect(r.suffix == nil)
        #expect(r.ignoreExisting == false)
        #expect(r.backupDir == nil)
        #expect(r.excludeRules.isEmpty)
    }

    @Test func syncWithoutALimit() {
        let vm = viewModel()
        vm.options.removalLimit = nil
        #expect(request(vm, .sync).maxDelete == nil)
    }

    @Test func syncVersionsInsideTheDestination() {
        let vm = viewModel()
        vm.options.versions = .insideDestination
        let r = request(vm, .sync)
        #expect(r.backupDir == "b2:mac/Docs/.nimbus-versions/\(BackupRequest.stamp(for: now))")
        #expect(r.excludeRules == [BackupRequest.versionsExcludeRule])
    }

    @Test func syncVersionsInAnotherFolder() {
        let vm = viewModel()
        vm.options.versions = .custom(.cloud(remote: "b2", path: "old-versions"))
        let r = request(vm, .sync)
        #expect(r.backupDir == "b2:old-versions/\(BackupRequest.stamp(for: now))")
        #expect(r.excludeRules.isEmpty)
        let config = r.parameters["_config"] as? [String: any Sendable]
        #expect(config?["BackupDir"] as? String == r.backupDir)
        #expect(config?["MaxDelete"] as? Int == 100)
    }

    @Test func copyIgnoresSyncOnlyChoices() {
        let vm = viewModel(.overwrite)
        vm.options.versions = .insideDestination
        let r = request(vm, .copy)
        #expect(r.backupDir == nil)
        #expect(r.maxDelete == nil)
        #expect(r.excludeRules.isEmpty)
    }

    // MARK: - Preview and Start share one builder

    @Test(arguments: [TransferOperation.copy, .sync])
    func previewIsTheRunWithDryRun(operation: TransferOperation) {
        let vm = viewModel(.rename)
        vm.options.versions = .insideDestination
        let run = request(vm, operation)
        var preview = request(vm, operation, dryRun: true)
        #expect(preview.dryRun == true)
        preview.dryRun = false
        #expect(preview == run)
    }

    // MARK: - Empty folders come along

    @Test(arguments: [TransferOperation.copy, .sync])
    func copyAndSyncCreateEmptyFolders(operation: TransferOperation) {
        let vm = viewModel(.rename)
        let run = request(vm, operation)
        #expect(run.createEmptySrcDirs == true)
        #expect(run.parameters["createEmptySrcDirs"] as? Bool == true)
        #expect((run.parameters["_config"] as? [String: any Sendable])?["createEmptySrcDirs"] == nil)
        let preview = request(vm, operation, dryRun: true)
        #expect(preview.createEmptySrcDirs == true)
    }

    @Test func versionsFolderMustBeInTheDestinationsCloud() {
        let vm = viewModel()
        vm.options.versions = .custom(.cloud(remote: "s3", path: "v"))
        #expect(vm.versionsProblem(destination: destination) != nil)
        vm.options.versions = .custom(.cloud(remote: "b2", path: "v"))
        #expect(vm.versionsProblem(destination: destination) == nil)
        vm.options.versions = .custom(.cloud(remote: "b2", path: "mac/Docs/v"))
        #expect(vm.versionsProblem(destination: destination) != nil)
    }
}

@Suite("Sync stopped at its removal limit")
@MainActor
struct SyncRemovalLimitTests {
    private func store() -> TransferStore {
        let store = TransferStore(history: NullHistory())
        store.addTransfer(jobId: 5, operation: .sync, srcFs: "/Users/j/Documents", dstFs: "b2:Docs", removalLimit: 100)
        return store
    }

    @Test func limitStopIsSaidPlainly() async {
        let s = store()
        await s.handleFinished(
            jobID: 5,
            job: BackupFixtures.job(id: 5, success: false, error: "failed to delete 4 files"),
            stats: BackupFixtures.stats(transfers: 0, deletes: 100, renames: 0, errors: 1,
                                        lastError: "--max-delete threshold reached")
        )
        #expect(s.transfers[0].stoppedAtRemovalLimit)
        guard case .failed(let message) = s.transfers[0].status else {
            Issue.record("expected a failed transfer")
            return
        }
        #expect(message == UserFacingError.removalLimitStop(limit: 100))
        #expect(TransferRow.pillText(for: s.transfers[0]) != "Error")
    }

    @Test func otherFailuresKeepRcloneText() async {
        let s = store()
        await s.handleFinished(
            jobID: 5,
            job: BackupFixtures.job(id: 5, success: false, error: "failed to delete 1 file"),
            stats: BackupFixtures.stats(transfers: 0, deletes: 0, renames: 0, errors: 1, lastError: "permission denied")
        )
        #expect(!s.transfers[0].stoppedAtRemovalLimit)
        guard case .failed(let message) = s.transfers[0].status else {
            Issue.record("expected a failed transfer")
            return
        }
        #expect(message == "failed to delete 1 file")
    }

    @Test func aSyncWithoutALimitNeverReadsAsLimitStop() async {
        let s = TransferStore(history: NullHistory())
        s.addTransfer(jobId: 6, operation: .sync, srcFs: "a:", dstFs: "b:")
        await s.handleFinished(
            jobID: 6,
            job: BackupFixtures.job(id: 6, success: false, error: "failed to delete 4 files"),
            stats: BackupFixtures.stats(transfers: 0, deletes: 0, renames: 0, lastError: "--max-delete threshold reached")
        )
        #expect(!s.transfers[0].stoppedAtRemovalLimit)
    }
}
