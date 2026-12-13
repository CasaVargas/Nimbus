import Foundation
import Testing
@testable import Nimbus

@Suite("Quit guard")
struct QuitGuardTests {
    @Test func noWorkQuits() {
        #expect(QuitDecision.make(isBackupRunning: false, runningTransfers: 0, isPowerOff: false) == .quit)
    }

    @Test func runningWorkAsksFirst() {
        // Transfer only, backup only, both.
        #expect(QuitDecision.make(isBackupRunning: false, runningTransfers: 1, isPowerOff: false) == .askFirst)
        #expect(QuitDecision.make(isBackupRunning: false, runningTransfers: 3, isPowerOff: false) == .askFirst)
        #expect(QuitDecision.make(isBackupRunning: true, runningTransfers: 0, isPowerOff: false) == .askFirst)
        #expect(QuitDecision.make(isBackupRunning: true, runningTransfers: 2, isPowerOff: false) == .askFirst)
    }

    @Test func logoutAndRestartSkipTheAlert() {
        for backup in [false, true] {
            for transfers in [0, 1, 4] {
                #expect(QuitDecision.make(isBackupRunning: backup, runningTransfers: transfers, isPowerOff: true) == .quit)
            }
        }
    }

    static let specSentence = "A backup is running. If you quit, it stops and runs again the next time Nimbus opens."
    static let shortSentence = "A backup is running. If you quit, it stops."

    /// The alert for quitting while `jobs` are running or queued.
    private func message(_ jobs: [BackupJob]) -> String {
        QuitDecision.alertMessage(isBackupRunning: true, runsAgain: QuitDecision.runsAgain(interrupting: jobs),
                                  runningTransfers: 0)
    }

    private func job(_ schedule: BackupSchedule, paused: Bool = false) -> BackupJob {
        var job = BackupJobTests.job()
        job.schedule = schedule
        job.isPaused = paused
        return job
    }

    @Test func scheduledJobRunningKeepsTheSpecsSentence() {
        #expect(message([job(.daily(hour: 2, minute: 0))]) == Self.specSentence)
        #expect(message([job(.hourly)]) == Self.specSentence)
    }

    @Test func manualJobRunningSaysOnlyThatItStops() {
        #expect(message([job(.manual)]) == Self.shortSentence)
        // A paused job's schedule doesn't run it again either.
        #expect(message([job(.weekly(weekday: 2, hour: 9, minute: 0), paused: true)]) == Self.shortSentence)
    }

    @Test func manualRunningWithScheduledQueuedKeepsTheSpecsSentence() {
        #expect(message([job(.manual), job(.daily(hour: 2, minute: 0))]) == Self.specSentence)
    }

    @Test func transfersOnlySayHowManyStop() {
        // `runsAgain` is about a backup; with none running it changes nothing.
        for runsAgain in [false, true] {
            #expect(QuitDecision.alertMessage(isBackupRunning: false, runsAgain: runsAgain, runningTransfers: 1)
                == "1 transfer is running. If you quit, it stops.")
            #expect(QuitDecision.alertMessage(isBackupRunning: false, runsAgain: runsAgain, runningTransfers: 3)
                == "3 transfers are running. If you quit, they stop.")
        }
    }

    @Test func backupAndTransfersNameBoth() {
        #expect(QuitDecision.alertMessage(isBackupRunning: true, runsAgain: true, runningTransfers: 1)
            == "A backup and 1 transfer are running. If you quit, they stop. The backup runs again the next time Nimbus opens.")
        #expect(QuitDecision.alertMessage(isBackupRunning: true, runsAgain: true, runningTransfers: 2)
            == "A backup and 2 transfers are running. If you quit, they stop. The backup runs again the next time Nimbus opens.")
        #expect(QuitDecision.alertMessage(isBackupRunning: true, runsAgain: false, runningTransfers: 1)
            == "A backup and 1 transfer are running. If you quit, they stop.")
        #expect(QuitDecision.alertMessage(isBackupRunning: true, runsAgain: false, runningTransfers: 5)
            == "A backup and 5 transfers are running. If you quit, they stop.")
    }

    @Test func backupOnlyKeepsTodaysMessages() {
        #expect(QuitDecision.alertMessage(isBackupRunning: true, runsAgain: true, runningTransfers: 0) == Self.specSentence)
        #expect(QuitDecision.alertMessage(isBackupRunning: true, runsAgain: false, runningTransfers: 0) == Self.shortSentence)
    }
}

@Suite("Early event buffer")
struct EarlyEventBufferTests {
    @Test func clicksBeforeTheHandlerExistAreReplayedOnce() {
        var buffer = EarlyEventBuffer<UUID?>()
        let id = UUID()
        buffer.receive(id, handler: nil)
        buffer.receive(nil, handler: nil)
        var got: [UUID?] = []
        buffer.flush { got.append($0) }
        #expect(got == [id, nil])
        buffer.flush { got.append($0) }
        #expect(got.count == 2)
    }

    @Test func clicksWithAHandlerAreNotBuffered() {
        var buffer = EarlyEventBuffer<UUID?>()
        var got: [UUID?] = []
        let id = UUID()
        buffer.receive(id, handler: { got.append($0) })
        buffer.flush { got.append($0) }
        #expect(got == [id])
    }

    @Test func holdsEventsUntilAHandlerArrives() {
        var buffer = EarlyEventBuffer<NimbusLink>()
        let link = NimbusLink(remote: "Work", path: "Docs")
        buffer.receive(link, handler: nil)
        var got: [NimbusLink] = []
        buffer.flush { got.append($0) }
        #expect(got == [link])
    }
}
