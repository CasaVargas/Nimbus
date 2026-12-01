import Testing
import Foundation
import RcloneKit
import SwiftUI
@testable import Nimbus

@Suite("HomeHeadline")
struct HomeHeadlineTests {
    private let gb: Int64 = 1_000_000_000

    private func row(_ name: String, _ health: CloudSummary.Health = .ready,
                     used: Int64?, total: Int64?) -> CloudSummary.Row {
        .init(id: name, providerType: "drive", providerName: "Google Drive", health: health, sentence: "Ready",
              quota: used.map { StorageQuota(used: $0, total: total) }, isInFinder: true,
              tint: 0, lastConnected: nil, errorDetail: nil)
    }

    private func summary(_ rows: [CloudSummary.Row], overall: CloudSummary.Overall = .allReady) -> CloudSummary {
        let totals = StorageTotals(quotas: rows.compactMap(\.quota))
        return CloudSummary(rows: rows, overall: overall, attention: nil, suggestions: [],
                            usedBytes: totals.usedBytes, freeBytes: totals.freeBytes,
                            capacityBytes: totals.capacityBytes)
    }

    @Test func leadsWithFreeSpaceWhenAnyCloudHasALimit() {
        let s = summary([row("Personal", used: 1_280 * gb, total: 2_000 * gb), row("Archive", used: 720 * gb, total: nil)])
        #expect(HomeHeadline.title(for: s) == "\(ByteText.format(720 * gb)) free")
        #expect(HomeHeadline.sentence(for: s)
                == "\(ByteText.format(2_000 * gb)) used across 2 clouds. Everything is ready.")
    }

    @Test func leadsWithUsageWhenNothingHasALimit() {
        // Pay-as-you-go storage has no "free", so the headline never invents one.
        let s = summary([row("Archive", used: 720 * gb, total: nil)])
        #expect(HomeHeadline.title(for: s) == "\(ByteText.format(720 * gb)) used")
        #expect(HomeHeadline.sentence(for: s) == "Across 1 cloud. Everything is ready.")
    }

    @Test func countsCloudsWhileStorageIsUnknown() {
        let s = summary([row("Personal", .checking, used: nil, total: nil), row("Work", .checking, used: nil, total: nil)])
        #expect(HomeHeadline.title(for: s) == "2 clouds")
        #expect(HomeHeadline.sentence(for: s) == "Everything is ready.")
    }

    @Test func saysWhatNeedsAttentionInTheMenuBarsWords() {
        let work = row("Work", .needsSignIn, used: 412 * gb, total: 1_000 * gb)
        let s = summary([work], overall: .needsAttention(work))
        #expect(HomeHeadline.sentence(for: s).hasSuffix("Work needs you to sign in."))
    }

    @Test func aSentenceThatAlreadyEndsInPunctuationIsNotDoubled() {
        let busy = CloudSummary.Busy(progress: 0.3, sentence: "Copying 3 items to Dropbox…", direction: .up,
                                     focusCloud: "Dropbox", eta: nil)
        let s = summary([row("Dropbox", .busy, used: nil, total: nil)], overall: .busy(busy))
        #expect(HomeHeadline.sentence(for: s) == "Copying 3 items to Dropbox…")
    }

    @Test func cardStatusKeepsNumbersWithTheirUnits() {
        let nbsp = "\u{00A0}"
        #expect(HomeCloudCard.keepingNumbersWithUnits("Uploading 3 items, 2 min left")
            == "Uploading 3\(nbsp)items, 2\(nbsp)min left")
        #expect(HomeCloudCard.keepingNumbersWithUnits("Ready") == "Ready")
        #expect(HomeCloudCard.keepingNumbersWithUnits("Last connected 2 days ago.") == "Last connected 2\(nbsp)days ago.")
    }
}

/// The words of Home and the menu bar, in English, with counts of 0, 1 and 2:
/// each sentence is one catalog string, and the plural forms live in the catalog.
@Suite("Home and menu bar text")
@MainActor
struct HomeTextTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let nbsp = "\u{00A0}"

    private func transfers(_ count: Int, eta: TimeInterval? = nil) -> [Transfer] {
        (0..<count).map { _ in
            Transfer(jobID: 1, operation: .copy, srcFs: "A:x", dstFs: "B:y", startedAt: now,
                     status: .active, origin: .manual, nimbusUUID: UUID(), progress: 0.5, eta: eta)
        }
    }

    private func cloudRow(_ health: CloudSummary.Health = .ready, sentence: String = "Ready",
                          quota: StorageQuota? = nil, note: CloudTopology.CloudsNote? = nil,
                          inFinder: Bool = true, last: Date? = nil, detail: String? = nil) -> CloudSummary.Row {
        .init(id: "Work", providerType: "onedrive", providerName: "OneDrive", health: health, sentence: sentence,
              quota: quota, isInFinder: inFinder, tint: 0, lastConnected: last, errorDetail: detail,
              storageNote: note)
    }

    // MARK: Busy sentences

    @Test func uploadingSentenceIsWholeForEveryCount() {
        #expect(CloudSummaryBuilder.uploadingSentence(transfers(0)) == "Uploading 0 items")
        #expect(CloudSummaryBuilder.uploadingSentence(transfers(1)) == "Uploading 1 item")
        #expect(CloudSummaryBuilder.uploadingSentence(transfers(2)) == "Uploading 2 items")
    }

    @Test func uploadingSentenceWithTimeLeft() {
        #expect(CloudSummaryBuilder.uploadingSentence(transfers(1, eta: 20)) == "Uploading 1 item, less than a minute left")
        #expect(CloudSummaryBuilder.uploadingSentence(transfers(2, eta: 120)) == "Uploading 2 items, 2 min left")
        #expect(CloudSummaryBuilder.uploadingSentence(transfers(3, eta: 3600)) == "Uploading 3 items, about 1 hour left")
    }

    @Test func downloadingSentenceIsWholeForEveryCount() {
        #expect(CloudSummaryBuilder.downloadingSentence(transfers(0)) == "Downloading 0 items")
        #expect(CloudSummaryBuilder.downloadingSentence(transfers(1)) == "Downloading 1 item")
        #expect(CloudSummaryBuilder.downloadingSentence(transfers(2)) == "Downloading 2 items")
        #expect(CloudSummaryBuilder.downloadingSentence(transfers(1, eta: 60)) == "Downloading 1 item, 1 min left")
        #expect(CloudSummaryBuilder.downloadingSentence(transfers(2, eta: 7200)) == "Downloading 2 items, about 2 hours left")
    }

    private func overall(_ transfers: [Transfer], remotes: [String] = ["A", "B"]) -> CloudSummary.Busy? {
        let summary = CloudSummaryBuilder.build(
            remotes: remotes.map { Remote(name: $0, type: "drive", config: [:]) },
            statuses: Dictionary(uniqueKeysWithValues: remotes.map { ($0, RemoteStatus.connected) }),
            quotas: [:], activeTransfers: transfers, isInFinder: { _ in true }, providerName: { $0 },
            lastConnected: [:], dismissedSuggestions: [], daemon: .connected, now: now)
        if case .busy(let busy) = summary.overall { return busy }
        return nil
    }

    private func transfer(_ src: String, _ dst: String) -> Transfer {
        Transfer(jobID: 1, operation: .copy, srcFs: src, dstFs: dst, startedAt: now,
                 status: .active, origin: .manual, nimbusUUID: UUID(), progress: 0.5)
    }

    @Test func overallBusySentencesForEveryShapeAndCount() {
        #expect(overall([transfer("A:x", "/Users/me/x")])?.sentence == "Downloading 1 item to this Mac")
        #expect(overall([transfer("A:x", "/Users/me/x"), transfer("A:y", "/Users/me/y")])?.sentence
                == "Downloading 2 items to this Mac")
        #expect(overall([transfer("A:x", "B:x")])?.sentence == "Copying 1 item to B")
        #expect(overall([transfer("A:x", "B:x"), transfer("B:y", "A:y")])?.sentence == "Copying 2 items")
        #expect(overall([transfer("A:x", "B:x"), transfer("A:y", "B:y")])?.sentence == "Copying 2 items to B")
    }

    // MARK: Durations

    @Test func timeLeftIsItsOwnClauseForEveryUnitAndCount() {
        #expect(CloudSummaryBuilder.timeLeftText(0) == "less than a minute left")
        #expect(CloudSummaryBuilder.timeLeftText(60) == "1 min left")
        #expect(CloudSummaryBuilder.timeLeftText(120) == "2 min left")
        #expect(CloudSummaryBuilder.timeLeftText(3600) == "about 1 hour left")
        #expect(CloudSummaryBuilder.timeLeftText(7200) == "about 2 hours left")
        #expect(CloudSummaryBuilder.roughTimeLeftText(0) == "less than a minute left")
        #expect(CloudSummaryBuilder.roughTimeLeftText(60) == "about 1 min left")
        #expect(CloudSummaryBuilder.roughTimeLeftText(120) == "about 2 min left")
        #expect(CloudSummaryBuilder.roughTimeLeftText(3600) == "about 1 hour left")
        #expect(CloudSummaryBuilder.roughTimeLeftText(7200) == "about 2 hours left")
    }

    @Test func backupNotesAreWholeSentencesForEveryTime() {
        let n = "Docs"
        #expect(BackupSuggestions.failedSentence(n, .lastNight) == "Docs failed last night")
        #expect(BackupSuggestions.failedSentence(n, .today) == "Docs failed today")
        #expect(BackupSuggestions.failedSentence(n, .yesterday) == "Docs failed yesterday")
        #expect(BackupSuggestions.failedSentence(n, .daysAgo(0)) == "Docs failed 0 days ago")
        #expect(BackupSuggestions.failedSentence(n, .daysAgo(1)) == "Docs failed 1 day ago")
        #expect(BackupSuggestions.failedSentence(n, .daysAgo(2)) == "Docs failed 2 days ago")
        #expect(BackupSuggestions.stoppedSentence(n, .lastNight) == "Docs stopped last night")
        #expect(BackupSuggestions.stoppedSentence(n, .today) == "Docs stopped today")
        #expect(BackupSuggestions.stoppedSentence(n, .yesterday) == "Docs stopped yesterday")
        #expect(BackupSuggestions.stoppedSentence(n, .daysAgo(2)) == "Docs stopped 2 days ago")
        #expect(BackupSuggestions.stoppedSentence(n, .daysAgo(1)) == "Docs stopped 1 day ago")
        #expect(BackupSuggestions.hasntRunSentence(n, .hours(0)) == "Docs hasn't run in 0 hours")
        #expect(BackupSuggestions.hasntRunSentence(n, .hours(1)) == "Docs hasn't run in 1 hour")
        #expect(BackupSuggestions.hasntRunSentence(n, .hours(2)) == "Docs hasn't run in 2 hours")
        #expect(BackupSuggestions.hasntRunSentence(n, .days(1)) == "Docs hasn't run in 1 day")
        #expect(BackupSuggestions.hasntRunSentence(n, .days(2)) == "Docs hasn't run in 2 days")
    }

    @Test func elapsedTimeCountsHoursThenDays() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        func later(_ seconds: TimeInterval) -> BackupSuggestions.Span {
            BackupSuggestions.elapsed(since: base, now: base.addingTimeInterval(seconds), calendar: cal)
        }
        #expect(later(600) == .hours(0))
        #expect(later(3_600) == .hours(1))
        #expect(later(7_200) == .hours(2))
        #expect(later(86_400) == .days(1))
        #expect(later(2 * 86_400) == .days(2))
    }

    @Test func relativeDaysReadAsDaysAgo() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = Date(timeIntervalSince1970: 1_800_000_000 + 12 * 3_600)
        #expect(BackupSuggestions.when(today.addingTimeInterval(-2 * 86_400), now: today, calendar: cal) == .daysAgo(2))
        #expect(BackupSuggestions.when(today, now: today, calendar: cal) == .today)
    }

    // MARK: Cloud counts

    @Test func cloudCountsForEveryCount() {
        func title(_ count: Int) -> String {
            let rows = (0..<count).map { cloudRow(.checking).with(id: "C\($0)") }
            let summary = CloudSummary(rows: rows, overall: .allReady, attention: nil, suggestions: [],
                                       usedBytes: 0, freeBytes: nil, capacityBytes: 0)
            return HomeHeadline.title(for: summary)
        }
        #expect(title(0) == "0 clouds")
        #expect(title(1) == "1 cloud")
        #expect(title(2) == "2 clouds")
    }

    @Test func menuBarReadyLineCountsClouds() {
        #expect(CompanionContent.readyLine(cloudCount: 0) == "0 clouds, nothing waiting on you.")
        #expect(CompanionContent.readyLine(cloudCount: 1) == "1 cloud, nothing waiting on you.")
        #expect(CompanionContent.readyLine(cloudCount: 2) == "2 clouds, nothing waiting on you.")
    }

    @Test func menuBarProgressLine() {
        #expect(CompanionContent.progressLine(progress: 0.34, eta: nil) == "34% done")
        #expect(CompanionContent.progressLine(progress: 0.5, eta: 20) == "50% done, less than a minute left")
        #expect(CompanionContent.progressLine(progress: 0.5, eta: 130) == "50% done, about 2 min left")
        #expect(CompanionContent.progressLine(progress: 0.5, eta: 7200) == "50% done, about 2 hours left")
    }

    // MARK: Activity

    @Test func activityLinesNameEachOperation() {
        func line(_ op: TransferOperation, _ status: TransferStatus) -> String? {
            let t = Transfer(jobID: 1, operation: op, srcFs: "Personal:Photos", dstFs: "Archive:", startedAt: now,
                             completedAt: now, status: status, origin: .manual, nimbusUUID: UUID(), progress: 1)
            return ActivityLine.lines(from: [t]).first?.text
        }
        #expect(line(.copy, .completed) == "Copied Photos to Archive")
        #expect(line(.move, .completed) == "Moved Photos to Archive")
        #expect(line(.sync, .completed) == "Synced Photos to Archive")
        #expect(line(.copy, .failed("x")) == "Couldn't copy Photos to Archive")
        #expect(line(.move, .failed("x")) == "Couldn't move Photos to Archive")
        #expect(line(.sync, .failed("x")) == "Couldn't sync Photos to Archive")
    }

    // MARK: Headlines

    @Test func headlinesForEveryOverallState() {
        #expect(CompanionHeadline.title(for: .starting) == "Starting…")
        #expect(CompanionHeadline.title(for: .engineDown("x")) == "Nimbus's connection engine stopped")
        #expect(CompanionHeadline.title(for: .noClouds) == "No clouds yet")
        #expect(CompanionHeadline.title(for: .allReady) == "Everything is ready")
        let failing = cloudRow(.failing)
        #expect(CompanionHeadline.title(for: .needsAttention(failing)) == "Nimbus can't connect to Work")
        #expect(CompanionHeadline.title(for: .needsAttention(cloudRow(.unreachable))) == "Work can't be reached")
        #expect(CompanionGlyph.accessibilityLabel(for: .noClouds) == "Nimbus: No clouds yet")
    }

    @Test func sidebarHeadlineLeadsWithFreeThenUsed() {
        let withLimit = SidebarStorageSummary(
            totals: StorageTotals(quotas: [StorageQuota(used: 100, total: 1_000)]), clouds: [])
        #expect(withLimit.headline == "\(ByteText.format(900)) free")
        let payAsYouGo = SidebarStorageSummary(
            totals: StorageTotals(quotas: [StorageQuota(used: 700, total: nil)]), clouds: [])
        #expect(payAsYouGo.headline == "\(ByteText.format(700)) used")
    }

    // MARK: Home

    @Test func attentionBannerWordsEachProblem() {
        let signIn = AttentionBanner(row: cloudRow(.needsSignIn), onFix: {})
        #expect(signIn.title == "Work needs you to sign in again")
        #expect(signIn.message == "OneDrive ended the session. Files already on this Mac are safe; new changes wait until you sign in.")
        #expect(signIn.buttonTitle == "Sign In to OneDrive")
        let failing = AttentionBanner(row: cloudRow(.failing), onFix: {})
        #expect(failing.title == "Nimbus can't connect to Work")
        #expect(failing.message == "Open it to see what went wrong.")
        #expect(failing.buttonTitle == "Show Details")
        let detailed = AttentionBanner(row: cloudRow(.failing, detail: "first\nsecond"), onFix: {})
        #expect(detailed.message == "first")
        let unreachable = AttentionBanner(row: cloudRow(.unreachable), onFix: {})
        #expect(unreachable.title == "Work can't be reached")
        #expect(unreachable.message == "If it's on your home network, it reconnects when you're back.")
        #expect(unreachable.buttonTitle == "Try Again")
    }

    @Test func suggestionsWordEachKind() {
        let full = SuggestionView(
            suggestion: .nearlyFull(cloudRow(quota: StorageQuota(used: 950, total: 1_000))), onAct: {}, onDismiss: {})
        #expect(full.title == "Work is almost full")
        #expect(full.message == "\(ByteText.format(50)) left of \(ByteText.format(1_000)).")
        #expect(full.buttonTitle == "Open Work")
        let noTotal = SuggestionView(suggestion: .nearlyFull(cloudRow()), onAct: {}, onDismiss: {})
        #expect(noTotal.message == "There's very little space left.")
        let finder = SuggestionView(suggestion: .notInFinder(cloudRow()), onAct: {}, onDismiss: {})
        #expect(finder.title == "Work isn't in Finder yet")
        #expect(finder.buttonTitle == "Show in Finder")
        let shared = SuggestionView(suggestion: .sharedGoogleID(cloudRow()), onAct: {}, onDismiss: {})
        #expect(shared.title == "Work uses a shared Google sign-in")
        #expect(shared.buttonTitle == "Set Up…")
        func backup(_ kind: CloudSummary.BackupNote.Kind) -> SuggestionView {
            SuggestionView(suggestion: .backup(.init(jobID: UUID(), kind: kind, sentence: "Docs failed today", dismissKey: "k")),
                           onAct: {}, onDismiss: {})
        }
        #expect(backup(.stopped).message == "It would have removed more files than its limit allows. Review it, then approve it to continue.")
        #expect(backup(.failed).message == "See what went wrong and run it again.")
        #expect(backup(.hasntRun).message == "Check its schedule or back up now.")
        #expect(backup(.failed).title == "Docs failed today")
        #expect(backup(.failed).buttonTitle == "Open Backups")
    }

    @Test func cloudCardUsageAndStatusLines() {
        let capped = HomeCloudCard(row: cloudRow(quota: StorageQuota(used: 400, total: 1_000)))
        #expect(capped.usageText == "\(ByteText.format(400)) of \(ByteText.format(1_000))")
        let payAsYouGo = HomeCloudCard(row: cloudRow(quota: StorageQuota(used: 400, total: nil)))
        #expect(payAsYouGo.usageText == "\(ByteText.format(400)), billed by use")
        let combined = HomeCloudCard(row: cloudRow(quota: StorageQuota(used: 400, total: nil),
                                                   note: .init(reporting: 3, members: 4, hasOtherStorage: false)))
        #expect(combined.usageText == "\(ByteText.format(400)) used")
        #expect(combined.usageFullText == "\(ByteText.format(400)) used across 3 of 4 clouds")
        let gone = HomeCloudCard(row: cloudRow(.unreachable, sentence: "Can't reach this server right now",
                                               last: Date().addingTimeInterval(-2 * 86_400)))
        #expect(gone.statusLine.hasPrefix("Can't\(nbsp)reach") || gone.statusLine.hasPrefix("Can't reach"))
        #expect(gone.statusLine.contains("Last\(nbsp)connected") || gone.statusLine.contains("Last connected"))
    }

    @Test func cloudCardVoiceOverReadsEverything() {
        let card = HomeCloudCard(row: cloudRow(quota: StorageQuota(used: 400, total: 1_000)))
        #expect(card.accessibilityText == "Work, OneDrive, Ready, in Finder, \(ByteText.format(400)) of \(ByteText.format(1_000))")
        let hidden = HomeCloudCard(row: cloudRow(inFinder: false))
        #expect(hidden.accessibilityText == "Work, OneDrive, Ready, ")
    }

    @Test func heroLegendDetailForEveryState() {
        #expect(HomeHero.legendDetail(cloudRow(.needsSignIn)) == "not reachable")
        #expect(HomeHero.legendDetail(cloudRow(.checking)) == "checking…")
        #expect(HomeHero.legendDetail(cloudRow(.ready)) == "size not reported")
    }

    @Test func noCloudsMessageCountsTheOtherServices() {
        #expect(HomeContent.noCloudsMessage(providerCount: 4)
                == "Google Drive, Dropbox, OneDrive, your own server. You sign in on each service's own page.")
        #expect(HomeContent.noCloudsMessage(providerCount: 72)
                == "Google Drive, Dropbox, OneDrive, your own server and 68 more services. You sign in on each service's own page.")
    }

    @Test func usedAcrossIsAWholeSentenceForEveryNote() {
        func said(_ reporting: Int, _ members: Int, other: Bool) -> String {
            CloudTopology.CloudsNote(reporting: reporting, members: members, hasOtherStorage: other).usedAcross("5 GB")
        }
        #expect(said(1, 1, other: false) == "5 GB used across 1 cloud")
        #expect(said(2, 2, other: false) == "5 GB used across 2 clouds")
        #expect(said(0, 0, other: false) == "5 GB used across 0 clouds")
        #expect(said(1, 1, other: true) == "5 GB used across 1 cloud + other storage")
        #expect(said(2, 2, other: true) == "5 GB used across 2 clouds + other storage")
        #expect(said(0, 1, other: false) == "5 GB used across 0 of 1 cloud")
        #expect(said(3, 4, other: false) == "5 GB used across 3 of 4 clouds")
        #expect(said(2, 3, other: true) == "5 GB used across 2 of 3 clouds + other storage")
        #expect(said(0, 1, other: true) == "5 GB used across 0 of 1 cloud + other storage")
    }

    @Test func companionRowsReadStatus() {
        let quota = StorageQuota(used: 400, total: 1_000)
        let ready = CompanionCloudRow(row: cloudRow(quota: quota), onOpen: {}, onSignIn: {})
        #expect(ready.detail == "\(ByteText.format(400)) of \(ByteText.format(1_000))")
        #expect(ready.accessibilityText == "Work, Ready, \(ByteText.format(400)) of \(ByteText.format(1_000))")
        let payAsYouGo = CompanionCloudRow(row: cloudRow(quota: StorageQuota(used: 400, total: nil)), onOpen: {}, onSignIn: {})
        #expect(payAsYouGo.detail == "\(ByteText.format(400)) stored")
        let busy = CompanionCloudRow(row: cloudRow(.busy, sentence: "Uploading 2 items"), onOpen: {}, onSignIn: {})
        #expect(busy.accessibilityText == "Work, Uploading 2 items")
    }

    // MARK: Components

    @Test func statusBadgeLabelsEveryState() {
        #expect(StatusBadge(state: .local).accessibilityLabelString == "Local")
        #expect(StatusBadge(state: .cloud).accessibilityLabelString == "Cloud only")
        #expect(StatusBadge(state: .evicted).accessibilityLabelString == "Evicted from local cache")
        #expect(StatusBadge(state: .downloading(progress: 0.5)).accessibilityLabelString == "Downloading 50 percent")
    }

    @Test func statusToggleHelpTextForEveryState() {
        #expect(StatusToggle(state: .off, onToggle: {}).helpText == "Click to mount")
        #expect(StatusToggle(state: .mounting, onToggle: {}).helpText == "Mounting, please wait")
        #expect(StatusToggle(state: .on, onToggle: {}).helpText == "Click to unmount")
        #expect(StatusToggle(state: .unmounting, onToggle: {}).helpText == "Unmounting, please wait")
        #expect(StatusToggle(state: .error(reason: "Boom"), onToggle: {}).helpText == "Mount error: Boom")
    }

    @Test func onboardingCardHintForEveryState() {
        func hint(_ state: OnboardingCardState) -> String {
            OnboardingCard(state: state, icon: "cloud", title: "t", message: "m",
                           primaryAction: nil, secondaryAction: nil).accessibilityHint
        }
        #expect(hint(.pending) == "Pending")
        #expect(hint(.inProgress) == "In progress")
        #expect(hint(.complete) == "Complete")
        #expect(hint(.actionRequired) == "Action required")
    }

    @Test func progressMeterSpeaksSpeedAndTimeLeft() {
        #expect(ProgressMeter(progress: 0.5, speed: nil, eta: nil).accessibilityValue == "")
        #expect(ProgressMeter(progress: 0.5, speed: nil, eta: 0).accessibilityValue == "0 seconds remaining")
        #expect(ProgressMeter(progress: 0.5, speed: nil, eta: 2).accessibilityValue == "2 seconds remaining")
        #expect(ProgressMeter(progress: 0.5, speed: 1_000_000, eta: 12).accessibilityValue
                == "\(ByteCountFormatter.string(fromByteCount: 1_000_000, countStyle: .file)) per second, 12 seconds remaining")
    }

    @Test func setupStepsSpeakTheCurrentStep() {
        #expect(SetupSteps.accessibilityText(titles: ["Choose a service", "Name it", "Sign in"], current: 1)
                == "Step 2 of 3, Name it")
    }

    @Test func unreadableClientIDSaveNamesTheCloud() {
        let text = OwnClientIDSheet.saveFailureText(cloud: "Work", error: SpanishError(text: "sin red"))
        #expect(text.hasPrefix("Couldn't save it for Work: "))
    }
}

private extension CloudSummary.Row {
    func with(id: String) -> CloudSummary.Row {
        .init(id: id, providerType: providerType, providerName: providerName, health: health, sentence: sentence,
              quota: quota, isInFinder: isInFinder, tint: tint, lastConnected: lastConnected, errorDetail: errorDetail)
    }
}
