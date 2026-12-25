import Testing
import Foundation
@testable import Nimbus

@Suite("BackupsHeadline")
struct BackupsHeadlineTests {
    private func status(_ tint: BackupStatus.Tint, running: Bool = false) -> BackupStatus {
        BackupStatus(sentence: "", tint: tint, progress: running ? 0.4 : nil)
    }

    @Test func everyBackupFinishedReadsAsAllUpToDate() {
        let h = BackupsHeadline(statuses: [status(.ok), status(.ok), status(.ok)])
        #expect(h.title == "All 3 backups are up to date")
        #expect(h.sentence == nil)
        #expect(h.tone == .ok)
    }

    @Test func oneBackupIsNotCalledAll() {
        #expect(BackupsHeadline(statuses: [status(.ok)]).title == "Your backup is up to date")
    }

    @Test func aFailedOrBlockedBackupIsCountedAndCalledOut() {
        let h = BackupsHeadline(statuses: [status(.ok), status(.error), status(.warning)])
        #expect(h.title == "1 of 3 backups is up to date")
        #expect(h.sentence == "2 need a look.")
        #expect(h.tone == .warning)
    }

    @Test func aRunningBackupIsMentionedFirst() {
        let h = BackupsHeadline(statuses: [status(.ok), status(.info, running: true)])
        #expect(h.title == "1 of 2 backups is up to date")
        #expect(h.sentence == "1 is running now.")
        #expect(h.tone == .neutral)
    }

    @Test func runningAndAttentionAreBothSaid() {
        let h = BackupsHeadline(statuses: [status(.info, running: true), status(.error)])
        #expect(h.sentence == "1 is running now. 1 needs a look.")
        #expect(h.tone == .warning)
    }

    @Test func backupsThatHaveNeverRunAreNotUpToDate() {
        let h = BackupsHeadline(statuses: [status(.secondary), status(.secondary)])
        #expect(h.title == "0 of 2 backups are up to date")
        #expect(h.sentence == nil)
        #expect(h.tone == .neutral)
    }

    @Test func countsAtZeroOneAndTwo() {
        #expect(BackupsHeadline(statuses: []).title == "All 0 backups are up to date")
        #expect(BackupsHeadline(statuses: [status(.ok), status(.ok)]).title == "All 2 backups are up to date")
        #expect(BackupsHeadline(statuses: [status(.secondary)]).title == "0 of 1 backups are up to date")
        #expect(BackupsHeadline(statuses: [status(.ok), status(.ok), status(.secondary)]).title == "2 of 3 backups are up to date")
        let two = BackupsHeadline(statuses: [status(.info, running: true), status(.info, running: true),
                                             status(.error), status(.warning)])
        #expect(two.sentence == "2 are running now. 2 need a look.")
    }

    // MARK: Preview after the editor

    private func job(_ name: String) -> BackupJob {
        var job = BackupJob.new(source: .local(path: "/Users/j/\(name)"),
                                destination: .cloud(remote: "b2", path: name),
                                now: Date(timeIntervalSince1970: 1_794_085_200))
        job.name = name
        return job
    }

    @Test func previewAfterEditorHandsOverTheSavedJobOnce() {
        var handoff = PreviewAfterEditor()
        let docs = job("Docs")
        handoff.editorSaved(docs, needsPreview: true)
        #expect(handoff.take()?.id == docs.id)
        #expect(handoff.take() == nil)
    }

    /// Found live on 2026-11-10: a job left behind by one save was previewed
    /// after the next, so the sheet described a different backup.
    @Test func aLaterSaveNeverPreviewsAnEarlierJob() {
        var handoff = PreviewAfterEditor()
        let first = job("First"), second = job("Second")
        handoff.editorSaved(first, needsPreview: true)   // its editor closed without taking it
        handoff.editorSaved(second, needsPreview: true)
        #expect(handoff.take()?.id == second.id)

        handoff.editorSaved(first, needsPreview: true)
        handoff.editorSaved(second, needsPreview: false)
        #expect(handoff.take() == nil)
    }

    // MARK: Preview sheet and editor text

    private func preview(copy: Int, replace: Int, remove: Int) -> BackupPreview {
        BackupPreview(
            willCopy: (0..<copy).map { "c\($0)" }, willReplace: (0..<replace).map { "r\($0)" },
            willRemove: (0..<remove).map { "d\($0)" }, errors: [], approxBytes: 0, limitHit: false,
            removalLimit: nil, fingerprint: "f", finishedAt: Date(timeIntervalSince1970: 0))
    }

    private func content(mirror: Bool) -> BackupPreviewContent {
        BackupPreviewContent(
            state: .checking(listed: 0),
            context: .init(isBackup: true, isMirror: mirror, versionsDescription: nil, destinationDescription: "b2",
                           destinationIsLocal: false, removalLimit: nil, startLabel: nil),
            actions: .init())
    }

    @Test func previewHeadlineCountsAtZeroOneAndTwo() {
        let mirror = content(mirror: true)
        #expect(mirror.headline(preview(copy: 0, replace: 0, remove: 0)) == "Everything is already backed up.")
        #expect(mirror.headline(preview(copy: 1, replace: 0, remove: 1)) == "1 file will be copied, 0 replaced and 1 removed.")
        #expect(mirror.headline(preview(copy: 2, replace: 1, remove: 2)) == "2 files will be copied, 1 replaced and 2 removed.")
        #expect(mirror.headline(preview(copy: 0, replace: 2, remove: 0)) == "0 files will be copied, 2 replaced and 0 removed.")
        let addOnly = content(mirror: false)
        #expect(addOnly.headline(preview(copy: 1, replace: 0, remove: 0)) == "1 file will be copied and 0 replaced.")
        #expect(addOnly.headline(preview(copy: 2, replace: 2, remove: 0)) == "2 files will be copied and 2 replaced.")
    }

    @Test func previewConfirmationAndProgressCountsAtZeroOneAndTwo() {
        #expect(BackupPreviewContent.confirmationTitle(count: 1, destination: "b2", movesToVersions: true)
            == "This backup will move 1 files out of b2 into versions.")
        #expect(BackupPreviewContent.confirmationTitle(count: 2, destination: "b2", movesToVersions: false)
            == "This backup will permanently delete 2 files from b2.")
        #expect(BackupPreviewContent.confirmationTitle(count: 0, destination: "b2", movesToVersions: false)
            == "This backup will permanently delete 0 files from b2.")
        // English has always said "1 items checked"; only a translator's one form can differ.
        #expect(BackupPreviewContent.checkedText(0) == "0 items checked")
        #expect(BackupPreviewContent.checkedText(2) == "2 items checked")
    }

    @Test func destructiveQuestionAndCheckedCountAtOne() {
        // "1 files" is today's English; the catalog's one form can say "1 file".
        #expect(BackupPreviewContent.confirmationTitle(count: 1, destination: "b2", movesToVersions: false)
            == "This backup will permanently delete 1 files from b2.")
        #expect(BackupPreviewContent.checkedText(1) == "1 items checked")
    }

    @Test func untouchedSuggestedNameIsReplacedAndTypedNameIsNot() {
        let docs = TransferEndpoint.local(path: "/Users/j/Documents")
        let b2 = TransferEndpoint.cloud(remote: "b2", path: "mac")
        let b2Name = BackupJob.defaultName(source: docs, destination: b2)
        #expect(b2Name == "Documents to b2")
        let drive = TransferEndpoint.cloud(remote: "gdrive", path: "x")
        #expect(BackupEditorSheet.nextSuggestion(name: "", suggested: nil, source: docs, destination: drive) == "Documents to gdrive")
        #expect(BackupEditorSheet.nextSuggestion(name: b2Name, suggested: b2Name, source: docs, destination: drive) == "Documents to gdrive")
        #expect(BackupEditorSheet.nextSuggestion(name: "My backup", suggested: b2Name, source: docs, destination: drive) == nil)
        #expect(BackupJob.new(source: docs, destination: b2, now: Date()).name == b2Name)
    }

    @Test func limitWarningCountsAtZeroOneAndTwo() {
        #expect(BackupPreviewContent.limitWarning(0) == "This would remove more than 0 files, so the removal limit would stop it. Check the list, then edit the backup to raise or turn off the limit.")
        #expect(BackupPreviewContent.limitWarning(1).hasPrefix("This would remove more than 1 file, so"))
        #expect(BackupPreviewContent.limitWarning(2).hasPrefix("This would remove more than 2 files, so"))
        // A one-off sync is no backup, and there is nothing to edit.
        #expect(BackupPreviewContent.limitWarning(100, isBackup: false) == "This would remove more than 100 files, so the removal limit would stop it partway. Check the list. To go ahead, cancel and raise or turn off the limit.")
    }

    @Test func editorWarnsAboutDeletingForGood() {
        #expect(BackupEditorSheet.removalWarning(destination: "b2 › mac")
            == "Files removed from the source will be deleted from b2 › mac for good.")
        #expect(BackupEditorSheet.removalWarning(destination: nil)
            == "Files removed from the source will be deleted from the destination for good.")
    }

    @Test func openAtLoginTexts() {
        #expect(OpenAtLoginNote.text == "Scheduled backups run while Nimbus is open, including from the menu bar.")
        #expect(OpenAtLoginNote.runsWhenClosedLabel == "Run Backups When Nimbus Is Closed")
    }
}
