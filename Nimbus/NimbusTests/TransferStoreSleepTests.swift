import Foundation
import Testing
import RcloneKit
@testable import Nimbus

/// TransferStore keeps the Mac from idle-sleeping while non-backup transfers run.
@Suite("TransferStoreSleep", .serialized)
@MainActor
struct TransferStoreSleepTests {
    /// Stands in for `ProcessInfo` begin/endActivity.
    @MainActor
    final class ActivityRecorder {
        private(set) var reasons: [String] = []
        private(set) var ended: [ObjectIdentifier] = []
        /// Retained so a freed token's address is never reused by a later one.
        private var tokens: [NSObject] = []
        var begun: Int { reasons.count }
        var isHeld: Bool { reasons.count > ended.count }

        func begin(_ reason: String) -> any NSObjectProtocol {
            reasons.append(reason)
            let token = NSObject()
            tokens.append(token)
            return token
        }

        func end(_ token: any NSObjectProtocol) { ended.append(ObjectIdentifier(token)) }

        /// Every end released a token this recorder handed out, once.
        var endsMatchBegins: Bool { Set(ended).count == ended.count && Set(ended).isSubset(of: tokens.map(ObjectIdentifier.init)) }
    }

    private func makeStore() -> (TransferStore, ActivityRecorder) {
        let activity = ActivityRecorder()
        let store = TransferStore(history: InMemoryTransferHistory(),
                                  beginActivity: activity.begin, endActivity: activity.end)
        return (store, activity)
    }

    private func addCopy(_ store: TransferStore, job: Int, origin: TransferOrigin = .copySyncJob) {
        store.addTransfer(jobId: job, operation: .copy, srcFs: "a:", dstFs: "b:", origin: origin)
    }

    private func addBackup(_ store: TransferStore, job: Int) {
        store.addTransfer(
            jobId: job, operation: .sync, srcFs: "/Users/j/Docs", dstFs: "b2:Docs", origin: .backup,
            backup: Transfer.BackupContext(backupID: UUID(), title: "Docs", trigger: .manual,
                                           isMirrorWithVersions: false, hadRemovalLimit: false)
        )
    }

    @Test func oneActivityForManyTransfersReleasedByTheLast() async {
        let (store, activity) = makeStore()
        #expect(activity.begun == 0)

        addCopy(store, job: 1)
        #expect(activity.begun == 1)
        #expect(activity.reasons == [TransferStore.sleepActivityReason])
        #expect(store.isPreventingIdleSleep)

        addCopy(store, job: 2, origin: .crossRemoteDrop)
        #expect(activity.begun == 1, "a second transfer must not begin a second activity")

        await store.completeTransfer(jobId: 1)
        #expect(activity.ended.isEmpty, "a transfer is still running")
        #expect(store.isPreventingIdleSleep)

        await store.completeTransfer(jobId: 2)
        #expect(activity.ended.count == 1)
        #expect(activity.endsMatchBegins)
        #expect(!store.isPreventingIdleSleep)
    }

    @Test func failedTransferCountsAsEnded() async {
        let (store, activity) = makeStore()
        addCopy(store, job: 1, origin: .manual)
        await store.failTransfer(jobId: 1, error: "boom")
        #expect(activity.begun == 1)
        #expect(activity.ended.count == 1)
        #expect(!activity.isHeld)
    }

    @Test func cancelledTransferCountsAsEnded() async {
        let (store, activity) = makeStore()
        addCopy(store, job: 1)
        await store.cancelTransfer(jobId: 1)
        #expect(activity.ended.count == 1)
        #expect(!activity.isHeld)
    }

    @Test func jobFinishedByPollReleasesActivity() async {
        let (store, activity) = makeStore()
        addCopy(store, job: 1)
        addCopy(store, job: 2)
        await store.handleFinished(jobID: 1, job: BackupFixtures.job(id: 1, success: false, error: "boom"), stats: nil)
        #expect(activity.ended.isEmpty)
        await store.handleFinished(jobID: 2, job: BackupFixtures.job(id: 2, success: true), stats: nil)
        #expect(activity.ended.count == 1)
        #expect(!activity.isHeld)
    }

    @Test func lostAndAbandonedTransfersReleaseActivity() async {
        let (store, activity) = makeStore()
        addCopy(store, job: 1)
        await store.handlePollFailure(jobID: 1, error: RcloneError.requestFailed(status: 500, message: "job not found"))
        #expect(activity.ended.count == 1)

        addCopy(store, job: 2)
        addCopy(store, job: 3)
        #expect(activity.begun == 2)
        await store.abandonActiveTransfers()
        #expect(activity.ended.count == 2)
        #expect(!activity.isHeld)
        #expect(activity.endsMatchBegins)
    }

    @Test func backupsAloneDoNotTakeTheStoreActivity() async {
        let (store, activity) = makeStore()
        addBackup(store, job: 1)
        #expect(activity.begun == 0, "BackupRunner holds its own activity for backups")
        await store.completeTransfer(jobId: 1)
        #expect(activity.begun == 0)
        #expect(activity.ended.isEmpty)
    }

    @Test func finishedBackupDoesNotReleaseRunningCopy() async {
        let (store, activity) = makeStore()
        addBackup(store, job: 1)
        addCopy(store, job: 2)
        #expect(activity.begun == 1)

        await store.handleFinished(jobID: 1, job: BackupFixtures.job(id: 1, success: true), stats: nil)
        #expect(activity.ended.isEmpty, "the copy still needs the Mac awake")
        #expect(store.isPreventingIdleSleep)

        await store.cancelTransfer(jobId: 2)
        #expect(activity.ended.count == 1)
    }

    @Test func defaultActivityPreventsIdleSleepOnly() {
        // The production default asks only for idle-sleep prevention; lid
        // close, the Sleep menu item and display sleep are not held off.
        let options = TransferStore.sleepActivityOptions
        #expect(options == [.idleSystemSleepDisabled])
        #expect(!options.contains(.idleDisplaySleepDisabled))
        let store = TransferStore(history: InMemoryTransferHistory())
        #expect(!store.isPreventingIdleSleep)
    }
}
