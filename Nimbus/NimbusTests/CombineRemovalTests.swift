import AppKit
import Foundation
import SwiftUI
import Testing
import RcloneKit
@testable import Nimbus

private func remote(_ name: String, type: String = "drive", config: [String: String] = [:]) -> Remote {
    Remote(name: name, type: type, config: config)
}

private func combine(_ name: String, _ upstreams: String) -> Remote {
    remote(name, type: "combine", config: ["upstreams": upstreams])
}

@Suite("CombineRemovalPlan")
struct CombineRemovalPlanTests {
    private let alpha = remote("alpha")
    private let beta = remote("beta")

    @Test func cloudInNoCombineHasEmptyPlan() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [alpha, beta, combine("clouds", "B=beta:")])
        #expect(plan == .init(cloud: "alpha", steps: [], namedOnly: []))
        #expect(plan.isEmpty)
    }

    @Test func combineWithAnotherMemberIsUpdated() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [alpha, beta, combine("clouds", "A=alpha: B=beta:Docs")])
        #expect(plan.steps == [.update(combine: "clouds", upstreams: "B=beta:Docs", droppedFolders: ["A"])])
        #expect(plan.namedOnly.isEmpty)
        #expect(!plan.isEmpty)
    }

    @Test func onlyMemberRemovesTheCombine() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [alpha, beta, combine("solo", "A=alpha:Work")])
        #expect(plan.steps == [.remove(combine: "solo", droppedFolders: ["A"])])
    }

    @Test func onlyMemberUnderMultipleFoldersRemovesTheCombineWithAllFolders() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta, combine("solo", "Work=alpha:Work Home=alpha:Home"),
        ])
        #expect(plan.steps == [.remove(combine: "solo", droppedFolders: ["Work", "Home"])])
    }

    @Test func cloudNamesCompareCaseSensitively() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta, remote("Alpha"), combine("clouds", "A=Alpha: B=beta:"),
        ])
        #expect(plan.isEmpty)
    }

    @Test func everyFolderOfTheCloudIsDropped() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta, combine("clouds", "Work=alpha:Work B=beta: Home=alpha:Home"),
        ])
        #expect(plan.steps == [.update(combine: "clouds", upstreams: "B=beta:", droppedFolders: ["Work", "Home"])])
    }

    @Test func stepsAreSortedByCombineName() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta,
            combine("c-combo", "A=alpha:"),
            combine("a-combo", "A=alpha: B=beta:"),
            combine("b-combo", "X=alpha:x Y=beta:y"),
        ])
        #expect(plan.steps == [
            .update(combine: "a-combo", upstreams: "B=beta:", droppedFolders: ["A"]),
            .update(combine: "b-combo", upstreams: "Y=beta:y", droppedFolders: ["X"]),
            .remove(combine: "c-combo", droppedFolders: ["A"]),
        ])
    }

    @Test func nonEditableCombinesAreOnlyNamed() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta,
            combine("z-inline", "A=alpha,shared_with_me: B=beta:"),
            combine("m-local", "L=/tmp/x A=alpha:"),
        ])
        #expect(plan.steps.isEmpty)
        #expect(plan.namedOnly == ["m-local", "z-inline"])
    }

    @Test(arguments: ["Docs=beta: Docs=alpha:", "Docs=beta: docs=alpha:"])
    func nonEditableCombineWithDuplicateFolderNamesIsNamed(upstreams: String) {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta, combine("dup", upstreams),
        ])
        #expect(plan.steps.isEmpty)
        #expect(plan.namedOnly == ["dup"])
    }

    @Test func unparseableOrUnrelatedCombinesAreNotMentioned() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta,
            combine("broken", "garbage"),
            combine("other", "B=beta:"),
            combine("weird", "B=beta,opt=x: L=/tmp/alpha"),
            remote("empty", type: "combine"),
        ])
        #expect(plan.isEmpty)
    }

    @Test func combineWithAMissingMemberStaysEditableAndKeepsIt() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, combine("clouds", "A=alpha: G=gone:Old"),
        ])
        #expect(plan.steps == [.update(combine: "clouds", upstreams: "G=gone:Old", droppedFolders: ["A"])])
    }

    @Test func remainingMembersAreWrittenBackAsRead() {
        let sftp = remote("sftp", type: "sftp")
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta, sftp,
            combine("clouds", #"A=alpha: "S=sftp:/srv/My Data" D=beta:Docs/"#),
        ])
        #expect(plan.steps == [
            .update(combine: "clouds", upstreams: #""S=sftp:/srv/My Data" D=beta:Docs/"#, droppedFolders: ["A"]),
        ])
    }

    @Test func removingACombineItselfHasEmptyPlan() {
        let plan = CombineClouds.removalPlan(removing: "solo", in: [alpha, combine("solo", "A=alpha:")])
        #expect(plan.isEmpty)
    }

    @Test func aCombineNestingTheRemovedCombineIsOnlyNamed() {
        let plan = CombineClouds.removalPlan(removing: "solo", in: [
            alpha, beta, combine("solo", "A=alpha:"), combine("outer", "S=solo: B=beta:"),
        ])
        #expect(plan.steps.isEmpty)
        #expect(plan.namedOnly == ["outer"])
    }

    @Test func aUnionOverTheCloudIsNotMentioned() {
        let plan = CombineClouds.removalPlan(removing: "alpha", in: [
            alpha, beta, remote("both", type: "union", config: ["upstreams": "alpha: beta:"]),
        ])
        #expect(plan.isEmpty)
    }

    // MARK: - Failed uploads

    @Test func failedUploadCountMatchesFolderAndItemsUnderIt() {
        let failures: Set<String> = [
            "clouds:docs", "clouds:docs/a.txt", "clouds:docs/sub/b.txt",
            "clouds:docs2/c.txt", "clouds:other/d.txt", "elsewhere:docs/e.txt",
        ]
        #expect(CombineClouds.failedUploadCount(combine: "clouds", folders: ["docs"], failures: failures) == 3)
        #expect(CombineClouds.failedUploadCount(combine: "clouds", folders: ["docs", "docs"], failures: failures) == 3)
        #expect(CombineClouds.failedUploadCount(combine: "clouds", folders: ["docs", "docs2"], failures: failures) == 4)
        #expect(CombineClouds.failedUploadCount(combine: "clouds", folders: ["doc"], failures: failures) == 0)
        #expect(CombineClouds.failedUploadCount(combine: "clouds", folders: [], failures: failures) == 0)
    }

    // MARK: - Confirmation

    private let base = "Nimbus forgets how to reach this cloud. Files stored in the cloud aren't affected."

    @Test func emptyPlanWithoutFailuresUsesDialog() {
        let plan = CombineClouds.RemovalPlan(cloud: "alpha", steps: [], namedOnly: [])
        let confirmation = RemovalConfirmation(plan: plan)
        #expect(!confirmation.usesSheet)
        #expect(confirmation.rows.isEmpty)
        #expect(confirmation.ownFailedUploads == 0)
        #expect(confirmation.totalFailedUploads == 0)
        #expect(confirmation.removedCombineCount == 0)
        #expect(confirmation.title == "Remove alpha from Nimbus?")
        #expect(confirmation.dialogMessage == base)
        #expect(confirmation.failedUploadsSummary == nil)
        #expect(confirmation.calloutMessages.isEmpty)
        #expect(confirmation.destructiveButtonTitle == "Remove")
    }

    @Test func emptyPlanWithOwnFailuresUsesDialogWithWarningAndDiscardButton() {
        let plan = CombineClouds.RemovalPlan(cloud: "alpha", steps: [], namedOnly: [])

        let one = RemovalConfirmation(plan: plan) { domain in
            domain == "alpha" ? ["alpha:a.txt"] : []
        }
        #expect(!one.usesSheet)
        #expect(one.ownFailedUploads == 1)
        #expect(one.totalFailedUploads == 1)
        #expect(one.title == "Remove alpha from Nimbus?")
        #expect(one.dialogMessage == "\(base)\n\n1 change not yet uploaded will be discarded.")
        #expect(one.destructiveButtonTitle == "Discard & Remove")

        let two = RemovalConfirmation(plan: plan) { domain in
            domain == "alpha" ? ["alpha:a.txt", "alpha:b.txt"] : []
        }
        #expect(!two.usesSheet)
        #expect(two.ownFailedUploads == 2)
        #expect(two.totalFailedUploads == 2)
        #expect(two.dialogMessage == "\(base)\n\n2 changes not yet uploaded will be discarded.")
        #expect(two.destructiveButtonTitle == "Discard & Remove")
    }

    @Test func rowsAreSortedBySeverityThenName() {
        let plan = CombineClouds.RemovalPlan(cloud: "alpha", steps: [
            .update(combine: "m-upd", upstreams: "B=beta:", droppedFolders: ["A"]),
            .remove(combine: "z-rem", droppedFolders: ["A"]),
            .update(combine: "b-upd", upstreams: "B=beta:", droppedFolders: ["A"]),
            .remove(combine: "a-rem", droppedFolders: ["A"]),
        ], namedOnly: ["z-raw", "a-raw"])

        let confirmation = RemovalConfirmation(plan: plan)
        #expect(confirmation.usesSheet)
        #expect(confirmation.rows.map(\.combine) == ["a-rem", "z-rem", "b-upd", "m-upd", "a-raw", "z-raw"])
        #expect(confirmation.rows.map(\.kind) == [
            .removed, .removed, .updated, .updated, .needsEditing, .needsEditing,
        ])
    }

    @Test func titlesCountRemovedCombinesAndPreserveLiteralCloudNames() {
        let updatedOnly = RemovalConfirmation(
            cloud: "my _work_ drive",
            rows: [.init(combine: "both", kind: .updated, droppedFolders: ["Work"], failedUploads: 0)]
        )
        #expect(updatedOnly.removedCombineCount == 0)
        #expect(updatedOnly.title == "Remove my _work_ drive from Nimbus?")

        let oneRemoved = RemovalConfirmation(
            cloud: "my _work_ drive",
            rows: [
                .init(combine: "solo", kind: .removed, droppedFolders: ["A"], failedUploads: 0),
                .init(combine: "both", kind: .updated, droppedFolders: ["Work"], failedUploads: 0),
            ]
        )
        #expect(oneRemoved.removedCombineCount == 1)
        #expect(oneRemoved.title == "Remove my _work_ drive and 1 combine?")
        #expect(oneRemoved.errorTitle == "Couldn't Remove “my _work_ drive”")

        let twoRemoved = RemovalConfirmation(
            cloud: "alpha *2*",
            rows: [
                .init(combine: "solo-a", kind: .removed, droppedFolders: ["A"], failedUploads: 0),
                .init(combine: "solo-b", kind: .removed, droppedFolders: ["B"], failedUploads: 0),
            ]
        )
        #expect(twoRemoved.removedCombineCount == 2)
        #expect(twoRemoved.title == "Remove alpha *2* and 2 combines?")
        // No failed uploads: button stays "Remove" even when combines are removed.
        #expect(twoRemoved.destructiveButtonTitle == "Remove")
    }

    @Test func failureCountsSumOwnAndDroppedFoldersOnceEach() {
        let plan = CombineClouds.RemovalPlan(cloud: "alpha", steps: [
            .update(combine: "both", upstreams: "B=beta:", droppedFolders: ["Work", "Home"]),
            .remove(combine: "solo", droppedFolders: ["A"]),
        ], namedOnly: ["raw"])

        let store: [String: Set<String>] = [
            "alpha": ["alpha:notes.md", "alpha:draft.txt"],
            "solo": ["solo:A/one.txt"],
            "both": ["both:Work/a.txt", "both:Home/b.txt", "both:B/keep.txt"],
            "raw": ["raw:A/untouched.txt"],
        ]

        let confirmation = RemovalConfirmation(plan: plan) { store[$0] ?? [] }
        #expect(confirmation.ownFailedUploads == 2)
        #expect(confirmation.totalFailedUploads == 5)
        #expect(confirmation.failedUploadsSummary == "5 changes not yet uploaded will be discarded.")
        #expect(confirmation.destructiveButtonTitle == "Discard & Remove")

        let byName = Dictionary(uniqueKeysWithValues: confirmation.rows.map { ($0.combine, $0) })
        #expect(byName["solo"]?.failedUploads == 1)
        #expect(byName["solo"]?.failedUploadsLine == "1 change not yet uploaded here will be discarded.")
        #expect(byName["both"]?.failedUploads == 2)
        #expect(byName["both"]?.failedUploadsLine == "2 changes not yet uploaded here will be discarded.")
        #expect(byName["raw"]?.failedUploads == 0)
        #expect(byName["raw"]?.failedUploadsLine == nil)
    }

    @Test func rowSummariesAndBadgesMatchEveryKind() {
        let removed = RemovalConfirmation.Row(combine: "solo", kind: .removed, droppedFolders: ["A"], failedUploads: 0)
        #expect(removed.badgeText == "Removed")
        #expect(removed.summary == "It has no other clouds, so it's removed too, with its Finder location.")

        let updatedOne = RemovalConfirmation.Row(combine: "both", kind: .updated, droppedFolders: ["Work"], failedUploads: 0)
        #expect(updatedOne.badgeText == "Updated")
        #expect(updatedOne.summary == "Its “Work” folder, with any downloaded files, is removed. Its other clouds stay.")

        let updatedTwo = RemovalConfirmation.Row(combine: "both", kind: .updated, droppedFolders: ["Work", "Home"], failedUploads: 0)
        #expect(updatedTwo.badgeText == "Updated")
        #expect(updatedTwo.summary == "Its folders “Work” and “Home”, with any downloaded files, are removed. Its other clouds stay.")

        let needsEditing = RemovalConfirmation.Row(combine: "raw", kind: .needsEditing, droppedFolders: [], failedUploads: 0)
        #expect(needsEditing.badgeText == "Needs editing")
        #expect(needsEditing.summary == "Nimbus can't edit this combine, so it's left as is and stops working until you edit it.")
    }

    @Test func pendingRemovalReadsOwnAndCombineFailuresFromTheStore() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CombineRemovalTests-pending-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let failures = UploadFailureStore(directory: dir)
        try failures.record("alpha:local.txt", domain: "alpha")
        try failures.record("clouds:A/unsent.txt", domain: "clouds")
        try failures.record("clouds:B/kept.txt", domain: "clouds")

        let pending = PendingRemoval(remote: alpha, remotes: [alpha, beta, combine("clouds", "A=alpha: B=beta:")],
                                     uploadFailureStore: failures)
        #expect(pending.plan.steps == [.update(combine: "clouds", upstreams: "B=beta:", droppedFolders: ["A"])])
        #expect(pending.confirmation.usesSheet)
        #expect(pending.confirmation.ownFailedUploads == 1)
        #expect(pending.confirmation.rows.map(\.failedUploads) == [1])
        #expect(pending.confirmation.totalFailedUploads == 2)
        #expect(pending.confirmation.destructiveButtonTitle == "Discard & Remove")
    }

    // MARK: - Drive warnings

    @Test func waitingKeepsOnlyCloudAndRemovedCombinesInOrder() {
        let cloudWaiting = WaitingCloud(name: "alpha", driveName: "Archive")
        let zRemoved = WaitingCloud(name: "z-rem", driveName: nil)
        let aRemoved = WaitingCloud(name: "a-rem", driveName: "Backup")
        let updated = WaitingCloud(name: "both", driveName: "External")
        let needsEditing = WaitingCloud(name: "raw", driveName: "Other")
        let unrelated = WaitingCloud(name: "beta", driveName: "Elsewhere")

        let confirmation = RemovalConfirmation(
            cloud: "alpha",
            rows: [
                .init(combine: "both", kind: .updated, droppedFolders: ["A"], failedUploads: 0),
                .init(combine: "z-rem", kind: .removed, droppedFolders: ["Z"], failedUploads: 0),
                .init(combine: "raw", kind: .needsEditing, droppedFolders: [], failedUploads: 0),
                .init(combine: "a-rem", kind: .removed, droppedFolders: ["A"], failedUploads: 0),
            ],
            waiting: [unrelated, zRemoved, updated, needsEditing, cloudWaiting, aRemoved]
        )

        #expect(confirmation.waiting == [cloudWaiting, aRemoved, zRemoved])
        // Drive warnings alone don't change the destructive button to "Discard & Remove".
        #expect(confirmation.destructiveButtonTitle == "Remove")
    }

    @Test func dialogMessageIncludesDriveWarningAndFailedUploads() {
        let plan = CombineClouds.RemovalPlan(cloud: "alpha", steps: [], namedOnly: [])
        let named = WaitingCloud(name: "alpha", driveName: "Archive")
        let unknown = WaitingCloud(name: "alpha", driveName: nil)

        let waitingOnly = RemovalConfirmation(plan: plan, waiting: [named])
        #expect(!waitingOnly.usesSheet)
        #expect(waitingOnly.dialogMessage == WaitingCloud.removalMessage(named))
        #expect(waitingOnly.destructiveButtonTitle == "Remove")

        let waitingUnknown = RemovalConfirmation(plan: plan, waiting: [unknown])
        #expect(waitingUnknown.dialogMessage == WaitingCloud.removalMessage(unknown))

        let waitingAndFailed = RemovalConfirmation(plan: plan, waiting: [named]) { domain in
            domain == "alpha" ? ["alpha:a.txt", "alpha:b.txt"] : []
        }
        let expectedSummary = waitingAndFailed.failedUploadsSummary ?? ""
        #expect(expectedSummary == "2 changes not yet uploaded will be discarded.")
        #expect(waitingAndFailed.dialogMessage == "\(WaitingCloud.removalMessage(named))\n\n\(expectedSummary)")
        #expect(waitingAndFailed.destructiveButtonTitle == "Discard & Remove")
    }

    @Test func sheetCalloutMessagesPlaceFailedUploadsFirstThenWaitingInOrder() {
        let cloudWaiting = WaitingCloud(name: "alpha", driveName: "Archive")
        let zRemoved = WaitingCloud(name: "z-rem", driveName: nil)
        let aRemoved = WaitingCloud(name: "a-rem", driveName: "Backup")
        let updated = WaitingCloud(name: "both", driveName: "Ignored")

        let waitingOnly = RemovalConfirmation(
            cloud: "alpha",
            rows: [
                .init(combine: "z-rem", kind: .removed, droppedFolders: ["Z"], failedUploads: 0),
                .init(combine: "both", kind: .updated, droppedFolders: ["A"], failedUploads: 0),
                .init(combine: "a-rem", kind: .removed, droppedFolders: ["A"], failedUploads: 0),
            ],
            waiting: [zRemoved, updated, cloudWaiting, aRemoved]
        )
        #expect(waitingOnly.calloutMessages == [
            cloudWaiting.lossSentence,
            aRemoved.lossSentence,
            zRemoved.lossSentence,
        ])

        let withFailures = RemovalConfirmation(
            cloud: "alpha",
            rows: [
                .init(combine: "z-rem", kind: .removed, droppedFolders: ["Z"], failedUploads: 1),
                .init(combine: "a-rem", kind: .removed, droppedFolders: ["A"], failedUploads: 0),
            ],
            ownFailedUploads: 1,
            waiting: [zRemoved, cloudWaiting, aRemoved]
        )
        #expect(withFailures.calloutMessages == [
            "2 changes not yet uploaded will be discarded.",
            cloudWaiting.lossSentence,
            aRemoved.lossSentence,
            zRemoved.lossSentence,
        ])
    }

    @Test func pendingRemovalMakeLooksUpOnlyCloudAndRemovedCombines() async {
        actor Recorder {
            var names: [String] = []
            func append(_ name: String) { names.append(name) }
        }
        let remotes = [
            alpha, beta,
            combine("solo", "A=alpha:"),
            combine("both", "A=alpha: B=beta:"),
            combine("raw", "A=alpha,shared_with_me: B=beta:"),
        ]
        let recorder = Recorder()
        let responses: [String: WaitingCloud] = [
            "alpha": WaitingCloud(name: "alpha", driveName: "Archive"),
            "solo": WaitingCloud(name: "solo", driveName: nil),
            "both": WaitingCloud(name: "both", driveName: "ShouldNotBeAsked"),
        ]

        let pending = await PendingRemoval.make(
            remote: alpha,
            remotes: remotes,
            waitingCloud: { name in
                await recorder.append(name)
                return responses[name]
            },
            uploadFailureStore: nil
        )

        #expect(await recorder.names == ["alpha", "solo"])
        #expect(pending.confirmation.waiting == [
            WaitingCloud(name: "alpha", driveName: "Archive"),
            WaitingCloud(name: "solo", driveName: nil),
        ])
    }

    @Test @MainActor func resolveReturnsNilWhenCloudIsGoneBeforeOrDuringLookup() async {
        var lookedUp: [String] = []
        let alreadyGone = await PendingRemoval.resolve(
            remote: alpha,
            currentRemotes: { [beta] },
            waitingCloud: { name in
                await MainActor.run { lookedUp.append(name) }
                return nil
            },
            uploadFailureStore: nil
        )
        #expect(alreadyGone == nil)
        #expect(lookedUp.isEmpty)

        var remotes = [alpha, beta]
        let goneMidAwait = await PendingRemoval.resolve(
            remote: alpha,
            currentRemotes: { remotes },
            waitingCloud: { name in
                await MainActor.run {
                    lookedUp.append(name)
                    remotes = [beta]
                }
                return nil
            },
            uploadFailureStore: nil
        )
        #expect(goneMidAwait == nil)
        #expect(lookedUp == ["alpha"])
    }

    @Test @MainActor func resolveRetriesWhenPlanChangesDuringLookup() async {
        var remotes = [alpha, beta, combine("both", "A=alpha: B=beta:")]
        var lookedUp: [String] = []
        var changedOnce = false

        let resolved = await PendingRemoval.resolve(
            remote: alpha,
            currentRemotes: { remotes },
            waitingCloud: { name in
                await MainActor.run {
                    lookedUp.append(name)
                    if !changedOnce {
                        changedOnce = true
                        // beta left `both` mid-await, so `both` will now be removed too.
                        remotes = [alpha, beta, combine("both", "A=alpha:")]
                    }
                }
                return name == "both" ? WaitingCloud(name: "both", driveName: "External") : nil
            },
            uploadFailureStore: nil
        )

        #expect(lookedUp == ["alpha", "alpha", "both"])
        #expect(resolved?.plan.steps == [.remove(combine: "both", droppedFolders: ["A"])])
        #expect(resolved?.confirmation.waiting == [WaitingCloud(name: "both", driveName: "External")])
    }

    @Test @MainActor func resolveCapsRetriesAtThreeAndReturnsLatest() async {
        var step = 0
        var remotes = [alpha, beta, combine("c1", "A=alpha: B=beta:")]
        var attempts = 0

        let resolved = await PendingRemoval.resolve(
            remote: alpha,
            currentRemotes: { remotes },
            waitingCloud: { _ in
                await MainActor.run {
                    attempts += 1
                    step += 1
                    remotes = [alpha, beta, combine("c\(step + 1)", "A=alpha: B=beta:")]
                }
                return nil
            },
            uploadFailureStore: nil
        )

        #expect(attempts == 3)
        // Third attempt built its plan against c3 before the lookup mutated the list to c4.
        #expect(resolved?.plan.steps == [.update(combine: "c3", upstreams: "B=beta:", droppedFolders: ["A"])])
    }

    @Test @MainActor func resolveAndMakeStopEarlyWhenCancelled() async {
        let remotes = [alpha, combine("solo-a", "A=alpha:"), combine("solo-b", "B=alpha:")]
        let gate = Gate()
        var lookedUp: [String] = []

        let task = Task { @MainActor in
            await PendingRemoval.resolve(
                remote: alpha,
                currentRemotes: { remotes },
                waitingCloud: { name in
                    await MainActor.run { lookedUp.append(name) }
                    await gate.wait()
                    return WaitingCloud(name: name, driveName: "Archive")
                },
                uploadFailureStore: nil
            )
        }

        await gate.waitForArrival()
        task.cancel()
        await gate.open()

        let result = await task.value
        #expect(result == nil)
        #expect(lookedUp == ["alpha"])
    }
}

// MARK: - CloudMonitor.remove

/// Lets a test hold a fake rclone write until it says go.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0

    func wait() async {
        arrivals += 1
        for waiter in arrivalWaiters { waiter.resume() }
        arrivalWaiters = []
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func waitForArrival() async {
        guard arrivals == 0 else { return }
        await withCheckedContinuation { arrivalWaiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

/// An rclone config in memory: writes change the list `loadRemotes` returns.
private final class FakeCloudRemovalClient: CloudRemovalClient, @unchecked Sendable {
    enum Call: Equatable {
        case update(name: String, parameters: [String: String], options: [String: Bool])
        case delete(name: String)

        var name: String {
            switch self {
            case .update(let name, _, _), .delete(let name): name
            }
        }
    }

    private let lock = NSLock()
    private var remotes: [Remote]
    private var recorded: [Call] = []
    private var loadCount = 0
    private var _failingName: String?
    private var _listAvailable = true
    private var _gate: Gate?

    /// The first call to this remote fails (after being recorded).
    var failingName: String? {
        get { lock.withLock { _failingName } }
        set { lock.withLock { _failingName = newValue } }
    }
    /// The list can't be read while false.
    var listAvailable: Bool {
        get { lock.withLock { _listAvailable } }
        set { lock.withLock { _listAvailable = newValue } }
    }
    /// Holds the first write until opened.
    var gate: Gate? {
        get { lock.withLock { _gate } }
        set { lock.withLock { _gate = newValue } }
    }

    init(_ remotes: [Remote]) {
        self.remotes = remotes
    }

    var calls: [Call] { lock.withLock { recorded } }
    var loads: Int { lock.withLock { loadCount } }
    var current: [Remote] { lock.withLock { remotes } }

    func load() -> [Remote]? {
        lock.withLock {
            loadCount += 1
            return _listAvailable ? remotes : nil
        }
    }

    func setUpstreams(_ upstreams: String, of name: String) {
        lock.withLock {
            guard let index = remotes.firstIndex(where: { $0.name == name }) else { return }
            var config = remotes[index].config
            config["upstreams"] = upstreams
            remotes[index] = Remote(name: name, type: remotes[index].type, config: config)
        }
    }

    func updateRemote(name: String, parameters: [String: String], options: [String: Bool]) async throws {
        try await perform(.update(name: name, parameters: parameters, options: options))
        if let upstreams = parameters["upstreams"] { setUpstreams(upstreams, of: name) }
    }

    func deleteRemote(name: String) async throws {
        try await perform(.delete(name: name))
        lock.withLock { remotes.removeAll { $0.name == name } }
    }

    private func perform(_ call: Call) async throws {
        let (gate, fails): (Gate?, Bool) = lock.withLock {
            recorded.append(call)
            let gate = _gate
            _gate = nil
            let fails = _failingName == call.name
            if fails { _failingName = nil }
            return (gate, fails)
        }
        await gate?.wait()
        if fails {
            throw RcloneError.requestFailed(status: 500, message: "write failed")
        }
    }
}

@Suite("CloudMonitorRemove")
@MainActor
struct CloudMonitorRemoveTests {
    private let options = ["nonInteractive": true]

    @MainActor
    private final class RemovedLog {
        var names: [String] = []
    }

    private func makeMonitor(_ client: FakeCloudRemovalClient) -> (
        monitor: CloudMonitor, status: RemoteStatusService, afterRemove: RemovedLog
    ) {
        let status = RemoteStatusService(client: MockRcloneClient(), defaults: ScratchDefaults.make("CloudMonitorRemove"))
        let afterRemove = RemovedLog()
        let monitor = CloudMonitor(
            loadRemotes: { client.load() },
            status: status,
            afterRemove: { afterRemove.names.append($0) }
        )
        return (monitor, status, afterRemove)
    }

    private func tempDir(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudMonitorRemoveTests-\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    /// alpha is in three combines: one update, one removal, and one Nimbus can't edit.
    private func standardList() -> [Remote] {
        [
            remote("alpha"), remote("beta"),
            combine("both", "Work=alpha:Work B=beta: Home=alpha:Home"),
            combine("raw", "A=alpha,shared_with_me: B=beta:"),
            combine("solo", "A=alpha:"),
            combine("unrelated", "B=beta:"),
        ]
    }

    @Test func successWritesCombinesByNameThenDeletesTheCloudAndReloads() async throws {
        let client = FakeCloudRemovalClient(standardList())
        let (monitor, status, afterRemove) = makeMonitor(client)
        await monitor.refresh()
        #expect(status.statuses["alpha"] == .connected)
        #expect(status.statuses["solo"] == .connected)
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        #expect(plan.namedOnly == ["raw"])

        try await monitor.remove(confirmed: plan, client: client, pinStore: nil, uploadFailureStore: nil,
                                 downloadedSizeStore: nil, reportedStateBase: nil)

        #expect(client.calls == [
            .update(name: "both", parameters: ["upstreams": "B=beta:"], options: options),
            .delete(name: "solo"),
            .delete(name: "alpha"),
        ])
        #expect(afterRemove.names == ["solo", "alpha"])
        #expect(monitor.remotes.map(\.name) == ["beta", "both", "raw", "unrelated"])
        #expect(monitor.remotes.first { $0.name == "both" }?.config["upstreams"] == "B=beta:")
        #expect(status.statuses["alpha"] == nil)
        #expect(status.lastConnected["alpha"] == nil)
        #expect(status.statuses["solo"] == nil)
        #expect(status.lastConnected["solo"] == nil)
        #expect(status.statuses["both"] != nil)
        #expect(status.statuses["beta"] != nil)
    }

    @Test func failingCombineUpdateStopsBeforeTheCloudAndReloads() async throws {
        let client = FakeCloudRemovalClient(standardList())
        let (monitor, _, afterRemove) = makeMonitor(client)
        await monitor.refresh()
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        client.failingName = "both"
        let loadsBefore = client.loads

        await #expect(throws: RcloneError.self) {
            try await monitor.remove(confirmed: plan, client: client, pinStore: nil, uploadFailureStore: nil,
                                     downloadedSizeStore: nil, reportedStateBase: nil)
        }
        #expect(client.calls == [.update(name: "both", parameters: ["upstreams": "B=beta:"], options: options)])
        #expect(afterRemove.names.isEmpty)
        // The fresh read, then the reload.
        #expect(client.loads == loadsBefore + 2)
        #expect(monitor.remotes.map(\.name).contains("alpha"))
    }

    @Test func failingCombineRemovalStopsBeforeTheCloudAndKeepsEarlierWrites() async throws {
        let client = FakeCloudRemovalClient(standardList())
        let (monitor, _, afterRemove) = makeMonitor(client)
        await monitor.refresh()
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        client.failingName = "solo"
        let loadsBefore = client.loads

        await #expect(throws: RcloneError.self) {
            try await monitor.remove(confirmed: plan, client: client, pinStore: nil, uploadFailureStore: nil,
                                     downloadedSizeStore: nil, reportedStateBase: nil)
        }
        #expect(client.calls == [
            .update(name: "both", parameters: ["upstreams": "B=beta:"], options: options),
            .delete(name: "solo"),
        ])
        #expect(afterRemove.names.isEmpty)
        #expect(client.loads == loadsBefore + 2)
        // The update that succeeded isn't rolled back, and the reload shows it.
        #expect(monitor.remotes.first { $0.name == "both" }?.config["upstreams"] == "B=beta:")
        #expect(monitor.remotes.map(\.name).contains("alpha"))
        #expect(monitor.remotes.map(\.name).contains("solo"))
    }

    @Test func changedListWritesNothingAndReloads() async throws {
        let client = FakeCloudRemovalClient(standardList())
        let (monitor, _, afterRemove) = makeMonitor(client)
        await monitor.refresh()
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        // Another combine starts using alpha after the confirmation was shown.
        client.setUpstreams("B=beta: A=alpha:", of: "unrelated")
        let loadsBefore = client.loads

        await #expect(throws: CloudRemovalError.planChanged) {
            try await monitor.remove(confirmed: plan, client: client, pinStore: nil, uploadFailureStore: nil,
                                     downloadedSizeStore: nil, reportedStateBase: nil)
        }
        #expect(client.calls.isEmpty)
        #expect(afterRemove.names.isEmpty)
        #expect(client.loads == loadsBefore + 2)
        #expect(monitor.remotes.first { $0.name == "unrelated" }?.config["upstreams"] == "B=beta: A=alpha:")
    }

    @Test func unreadableListWritesNothingAndSkipsTheReload() async throws {
        let client = FakeCloudRemovalClient(standardList())
        let (monitor, _, afterRemove) = makeMonitor(client)
        await monitor.refresh()
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        client.listAvailable = false
        let loadsBefore = client.loads

        await #expect(throws: CloudRemovalError.listUnavailable) {
            try await monitor.remove(confirmed: plan, client: client, pinStore: nil, uploadFailureStore: nil,
                                     downloadedSizeStore: nil, reportedStateBase: nil)
        }
        #expect(client.calls.isEmpty)
        #expect(afterRemove.names.isEmpty)
        #expect(client.loads == loadsBefore + 1)
        #expect(monitor.remotes.map(\.name) == standardList().map(\.name))
    }

    @Test func overlappingRemovalsRunOneAtATime() async throws {
        let client = FakeCloudRemovalClient([
            remote("alpha"), remote("beta"), combine("both", "a=alpha: b=beta:"),
        ])
        let (monitor, _, _) = makeMonitor(client)
        await monitor.refresh()
        // Both confirmations were shown against the same list.
        let alphaPlan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        let betaPlan = CombineClouds.removalPlan(removing: "beta", in: monitor.remotes)
        let gate = Gate()
        client.gate = gate

        let first = Task { @MainActor in
            try await monitor.remove(confirmed: alphaPlan, client: client, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)
        }
        await gate.waitForArrival()
        let loadsAtGate = client.loads

        var secondStarted = false
        var onSecondStart: CheckedContinuation<Void, Never>?
        let second = Task { @MainActor in
            secondStarted = true
            onSecondStart?.resume()
            onSecondStart = nil
            try await monitor.remove(confirmed: betaPlan, client: client, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)
        }
        if !secondStarted {
            await withCheckedContinuation { onSecondStart = $0 }
        }
        // `remove` chains `removalTask` synchronously before its first await;
        // yield so the second removal's inner task runs up to waiting on the first.
        for _ in 0..<5 { await Task.yield() }
        #expect(client.loads == loadsAtGate)
        await gate.open()

        try await first.value
        await #expect(throws: CloudRemovalError.planChanged) { try await second.value }
        #expect(client.calls == [
            .update(name: "both", parameters: ["upstreams": "b=beta:"], options: options),
            .delete(name: "alpha"),
        ])
        #expect(client.current.first { $0.name == "both" }?.config["upstreams"] == "b=beta:")
    }

    @Test func failedFirstRemovalDoesNotStopQueuedSecondRemoval() async throws {
        let client = FakeCloudRemovalClient([
            remote("alpha"), remote("beta"), remote("gamma"),
            combine("both", "A=alpha: B=beta:"),
        ])
        let (monitor, _, _) = makeMonitor(client)
        await monitor.refresh()
        let alphaPlan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        let gammaPlan = CombineClouds.removalPlan(removing: "gamma", in: monitor.remotes)
        let gate = Gate()
        client.gate = gate
        client.failingName = "both"

        let first = Task { @MainActor in
            try await monitor.remove(confirmed: alphaPlan, client: client, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)
        }
        await gate.waitForArrival()
        let loadsAtGate = client.loads

        var secondStarted = false
        var onSecondStart: CheckedContinuation<Void, Never>?
        let second = Task { @MainActor in
            secondStarted = true
            onSecondStart?.resume()
            onSecondStart = nil
            try await monitor.remove(confirmed: gammaPlan, client: client, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)
        }
        if !secondStarted {
            await withCheckedContinuation { onSecondStart = $0 }
        }
        for _ in 0..<5 { await Task.yield() }
        #expect(client.loads == loadsAtGate)
        await gate.open()

        await #expect(throws: RcloneError.self) { try await first.value }
        try await second.value

        #expect(client.calls == [
            .update(name: "both", parameters: ["upstreams": "B=beta:"], options: options),
            .delete(name: "gamma"),
        ])
        #expect(monitor.remotes.map(\.name) == ["alpha", "beta", "both"])
    }

    // MARK: - Stores

    @Test func updateDropsTheRemovedFoldersStateAndKeepsTheRest() async throws {
        let pinDir = tempDir("pins")
        let failDir = tempDir("failures")
        let sizeDir = tempDir("sizes")
        let stateDir = tempDir("state")
        defer {
            for dir in [pinDir, failDir, sizeDir, stateDir] { try? FileManager.default.removeItem(at: dir) }
        }
        let pins = PinStore(directory: pinDir)
        let failures = UploadFailureStore(directory: failDir)
        let downloadedSizes = DownloadedSizeStore(directory: sizeDir)
        let v = Data([1, 2])
        try pins.setPinned(true, identifiers: [
            "both:Work", "both:Work/a.txt", "both:Home/b.txt", "both:B/c.txt", "both:Workshop/d.txt",
        ], domain: "both")
        try failures.record("both:Work/x.txt", domain: "both")
        try failures.record("both:Home", domain: "both")
        try failures.record("both:B/y.txt", domain: "both")
        try downloadedSizes.recordSample("both:Work/doc.docx", contentVersion: v, size: 100, domain: "both")
        try downloadedSizes.recordSample("both:Home/sheet.xlsx", contentVersion: v, size: 200, domain: "both")
        try downloadedSizes.recordSample("both:B/keep.docx", contentVersion: v, size: 300, domain: "both")
        try downloadedSizes.recordSample("both:Workshop/other.docx", contentVersion: v, size: 400, domain: "both")
        try pins.setPinned(true, identifiers: ["alpha:Docs"], domain: "alpha")
        try failures.record("alpha:Docs/z.txt", domain: "alpha")
        try downloadedSizes.recordSample("alpha:Docs/doc.docx", contentVersion: v, size: 500, domain: "alpha")
        try pins.setPinned(true, identifiers: ["solo:A/s.txt"], domain: "solo")
        try failures.record("solo:A/t.txt", domain: "solo")
        try downloadedSizes.recordSample("solo:A/doc.docx", contentVersion: v, size: 600, domain: "solo")
        try pins.setPinned(true, identifiers: ["beta:Keep"], domain: "beta")
        try failures.record("beta:Keep/u.txt", domain: "beta")
        try downloadedSizes.recordSample("beta:Keep/doc.docx", contentVersion: v, size: 700, domain: "beta")
        #expect(FixedTopLevelPolicy.writeReportedState(true, remoteName: "alpha", base: stateDir))
        #expect(FixedTopLevelPolicy.writeReportedState(true, remoteName: "solo", base: stateDir))
        #expect(FixedTopLevelPolicy.writeReportedState(true, remoteName: "both", base: stateDir))

        let client = FakeCloudRemovalClient(standardList())
        let (monitor, status, afterRemove) = makeMonitor(client)
        await monitor.refresh()
        #expect(status.statuses["alpha"] == .connected)
        #expect(status.statuses["solo"] == .connected)
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        try await monitor.remove(confirmed: plan, client: client, pinStore: pins, uploadFailureStore: failures,
                                 downloadedSizeStore: downloadedSizes, reportedStateBase: stateDir)

        #expect(afterRemove.names == ["solo", "alpha"])

        // Both folders on alpha go; other folders, including a shared prefix, stay.
        #expect(pins.pins(domain: "both") == ["both:B/c.txt", "both:Workshop/d.txt"])
        #expect(failures.failures(domain: "both") == ["both:B/y.txt"])
        #expect(downloadedSizes.size(of: "both:Work/doc.docx", contentVersion: v, domain: "both") == nil)
        #expect(downloadedSizes.size(of: "both:Home/sheet.xlsx", contentVersion: v, domain: "both") == nil)
        #expect(downloadedSizes.size(of: "both:B/keep.docx", contentVersion: v, domain: "both") == 300)
        #expect(downloadedSizes.size(of: "both:Workshop/other.docx", contentVersion: v, domain: "both") == 400)
        // The removed combine and the removed cloud lose their whole domain.
        #expect(pins.pins(domain: "solo").isEmpty)
        #expect(failures.failures(domain: "solo").isEmpty)
        #expect(downloadedSizes.size(of: "solo:A/doc.docx", contentVersion: v, domain: "solo") == nil)
        #expect(pins.pins(domain: "alpha").isEmpty)
        #expect(failures.failures(domain: "alpha").isEmpty)
        #expect(downloadedSizes.size(of: "alpha:Docs/doc.docx", contentVersion: v, domain: "alpha") == nil)
        #expect(FixedTopLevelPolicy.readReportedState(remoteName: "solo", base: stateDir) == nil)
        #expect(FixedTopLevelPolicy.readReportedState(remoteName: "alpha", base: stateDir) == nil)
        #expect(status.statuses["solo"] == nil)
        #expect(status.lastConnected["solo"] == nil)
        #expect(status.statuses["alpha"] == nil)
        #expect(status.lastConnected["alpha"] == nil)
        // An unrelated domain is kept, and an updated combine keeps its reported state.
        #expect(pins.pins(domain: "beta") == ["beta:Keep"])
        #expect(failures.failures(domain: "beta") == ["beta:Keep/u.txt"])
        #expect(downloadedSizes.size(of: "beta:Keep/doc.docx", contentVersion: v, domain: "beta") == 700)
        #expect(FixedTopLevelPolicy.readReportedState(remoteName: "both", base: stateDir) == true)
        #expect(status.statuses["both"] != nil)
        #expect(status.statuses["beta"] != nil)
    }

    @Test(arguments: ["both", "solo", "alpha"])
    func failedWriteLeavesItsStoresAlone(failing: String) async throws {
        let pinDir = tempDir("pins")
        let failDir = tempDir("failures")
        let sizeDir = tempDir("sizes")
        let stateDir = tempDir("state")
        defer {
            for dir in [pinDir, failDir, sizeDir, stateDir] { try? FileManager.default.removeItem(at: dir) }
        }
        let pins = PinStore(directory: pinDir)
        let failures = UploadFailureStore(directory: failDir)
        let downloadedSizes = DownloadedSizeStore(directory: sizeDir)
        let v = Data([1, 2])
        try pins.setPinned(true, identifiers: ["both:Work/a.txt"], domain: "both")
        try failures.record("both:Home/b.txt", domain: "both")
        try downloadedSizes.recordSample("both:Work/doc.docx", contentVersion: v, size: 100, domain: "both")
        try pins.setPinned(true, identifiers: ["solo:A/s.txt"], domain: "solo")
        try failures.record("solo:A/t.txt", domain: "solo")
        try downloadedSizes.recordSample("solo:A/doc.docx", contentVersion: v, size: 200, domain: "solo")
        try pins.setPinned(true, identifiers: ["alpha:Docs"], domain: "alpha")
        try failures.record("alpha:Docs/z.txt", domain: "alpha")
        try downloadedSizes.recordSample("alpha:Docs/doc.docx", contentVersion: v, size: 300, domain: "alpha")
        #expect(FixedTopLevelPolicy.writeReportedState(true, remoteName: "both", base: stateDir))
        #expect(FixedTopLevelPolicy.writeReportedState(true, remoteName: "solo", base: stateDir))
        #expect(FixedTopLevelPolicy.writeReportedState(true, remoteName: "alpha", base: stateDir))

        let client = FakeCloudRemovalClient(standardList())
        let (monitor, status, afterRemove) = makeMonitor(client)
        await monitor.refresh()
        #expect(status.statuses["both"] == .connected)
        #expect(status.statuses["solo"] == .connected)
        #expect(status.statuses["alpha"] == .connected)
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        client.failingName = failing

        await #expect(throws: RcloneError.self) {
            try await monitor.remove(confirmed: plan, client: client, pinStore: pins,
                                     uploadFailureStore: failures, downloadedSizeStore: downloadedSizes,
                                     reportedStateBase: stateDir)
        }

        #expect(afterRemove.names == (failing == "alpha" ? ["solo"] : []))

        if failing == "both" {
            #expect(pins.pins(domain: "both") == ["both:Work/a.txt"])
            #expect(failures.failures(domain: "both") == ["both:Home/b.txt"])
            #expect(downloadedSizes.size(of: "both:Work/doc.docx", contentVersion: v, domain: "both") == 100)
        } else {
            // The update before the failing removal went through.
            #expect(pins.pins(domain: "both").isEmpty)
            #expect(failures.failures(domain: "both").isEmpty)
            #expect(downloadedSizes.size(of: "both:Work/doc.docx", contentVersion: v, domain: "both") == nil)
        }
        #expect(FixedTopLevelPolicy.readReportedState(remoteName: "both", base: stateDir) == true)
        #expect(status.statuses["both"] != nil)
        #expect(status.lastConnected["both"] != nil)

        if failing == "alpha" {
            // The combine removal before the cloud's own delete went through.
            #expect(pins.pins(domain: "solo").isEmpty)
            #expect(failures.failures(domain: "solo").isEmpty)
            #expect(downloadedSizes.size(of: "solo:A/doc.docx", contentVersion: v, domain: "solo") == nil)
            #expect(FixedTopLevelPolicy.readReportedState(remoteName: "solo", base: stateDir) == nil)
            #expect(status.statuses["solo"] == nil)
            #expect(status.lastConnected["solo"] == nil)
        } else {
            #expect(pins.pins(domain: "solo") == ["solo:A/s.txt"])
            #expect(failures.failures(domain: "solo") == ["solo:A/t.txt"])
            #expect(downloadedSizes.size(of: "solo:A/doc.docx", contentVersion: v, domain: "solo") == 200)
            #expect(FixedTopLevelPolicy.readReportedState(remoteName: "solo", base: stateDir) == true)
            #expect(status.statuses["solo"] != nil)
            #expect(status.lastConnected["solo"] != nil)
        }

        #expect(pins.pins(domain: "alpha") == ["alpha:Docs"])
        #expect(failures.failures(domain: "alpha") == ["alpha:Docs/z.txt"])
        #expect(downloadedSizes.size(of: "alpha:Docs/doc.docx", contentVersion: v, domain: "alpha") == 300)
        #expect(FixedTopLevelPolicy.readReportedState(remoteName: "alpha", base: stateDir) == true)
        #expect(status.statuses["alpha"] != nil)
        #expect(status.lastConnected["alpha"] != nil)
    }

    // MARK: - isRemoving

    @Test func isRemovingTracksInFlightAndQueuedRemovals() async throws {
        let client = FakeCloudRemovalClient([
            remote("alpha"), remote("beta"), remote("gamma"),
            combine("both", "A=alpha: B=beta:"),
        ])
        let (monitor, _, _) = makeMonitor(client)
        await monitor.refresh()
        #expect(!monitor.isRemoving)

        let alphaPlan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        let gammaPlan = CombineClouds.removalPlan(removing: "gamma", in: monitor.remotes)
        let firstGate = Gate()
        let secondGate = Gate()
        client.gate = firstGate
        client.failingName = "both"

        let first = Task { @MainActor in
            try await monitor.remove(confirmed: alphaPlan, client: client, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)
        }
        await firstGate.waitForArrival()
        #expect(monitor.isRemoving)

        var secondStarted = false
        var onSecondStart: CheckedContinuation<Void, Never>?
        let second = Task { @MainActor in
            secondStarted = true
            onSecondStart?.resume()
            onSecondStart = nil
            try await monitor.remove(confirmed: gammaPlan, client: client, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)
        }
        if !secondStarted {
            await withCheckedContinuation { onSecondStart = $0 }
        }
        for _ in 0..<5 { await Task.yield() }
        // Still true while the queued second removal waits behind the first.
        #expect(monitor.isRemoving)

        client.gate = secondGate
        await firstGate.open()
        await #expect(throws: RcloneError.self) { try await first.value }

        await secondGate.waitForArrival()
        // First failed and finished, but second is still running.
        #expect(monitor.isRemoving)

        await secondGate.open()
        try await second.value
        #expect(!monitor.isRemoving)
    }

    @Test func isRemovingResetsAfterFailingRemoval() async throws {
        let client = FakeCloudRemovalClient(standardList())
        let (monitor, _, _) = makeMonitor(client)
        await monitor.refresh()
        let plan = CombineClouds.removalPlan(removing: "alpha", in: monitor.remotes)
        client.failingName = "both"

        await #expect(throws: RcloneError.self) {
            try await monitor.remove(confirmed: plan, client: client, pinStore: nil,
                                     uploadFailureStore: nil, downloadedSizeStore: nil, reportedStateBase: nil)
        }
        #expect(!monitor.isRemoving)
    }
}

@Suite("RemoveCloudSheetSnapshots", .serialized)
@MainActor
struct RemoveCloudSheetSnapshotTests {
    /// Hosts `view` briefly so `onGeometryChange` measures the body height,
    /// returning the sheet's fitted size at `RemoveCloudSheet.sheetWidth`.
    private func measureFittedSize(_ view: RemoveCloudSheet) -> CGSize {
        let hostingView = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: CGRect(
                x: 0, y: 0,
                width: RemoveCloudSheet.sheetWidth,
                height: RemoveCloudSheet.maxSheetHeight
            ),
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

    private func render(_ view: RemoveCloudSheet, named name: String) throws {
        let fitted = measureFittedSize(view)
        let height = min(
            RemoveCloudSheet.maxSheetHeight,
            max(RemoveCloudSheet.minSheetHeight, ceil(fitted.height))
        )
        try SnapshotHelpers.assertHostedSnapshot(
            view,
            size: CGSize(width: RemoveCloudSheet.sheetWidth, height: height),
            named: name
        )
    }

    @Test func rendersMixedCombinesWithoutFailures() throws {
        let confirmation = RemovalConfirmation(
            cloud: "nimbus-test-a",
            rows: [
                .init(combine: "nimbus-test-solo", kind: .removed, droppedFolders: ["A"], failedUploads: 0),
                .init(combine: "nimbus-test-both", kind: .updated, droppedFolders: ["Work"], failedUploads: 0),
                .init(combine: "nimbus-test-raw", kind: .needsEditing, droppedFolders: [], failedUploads: 0),
            ]
        )
        try render(RemoveCloudSheet(confirmation: confirmation), named: "RemoveCloud-mixed")
    }

    @Test func rendersMixedCombinesWithFailures() throws {
        let confirmation = RemovalConfirmation(
            cloud: "nimbus-test-a",
            rows: [
                .init(combine: "nimbus-test-solo", kind: .removed, droppedFolders: ["A"], failedUploads: 2),
                .init(combine: "nimbus-test-both", kind: .updated, droppedFolders: ["Work"], failedUploads: 1),
                .init(combine: "nimbus-test-raw", kind: .needsEditing, droppedFolders: [], failedUploads: 0),
            ],
            ownFailedUploads: 1
        )
        try render(RemoveCloudSheet(confirmation: confirmation), named: "RemoveCloud-mixed-failures")
    }

    @Test func rendersOneUpdatedCombine() throws {
        let confirmation = RemovalConfirmation(
            cloud: "nimbus-test-a",
            rows: [
                .init(combine: "nimbus-test-both", kind: .updated, droppedFolders: ["Work"], failedUploads: 0),
            ]
        )
        try render(RemoveCloudSheet(confirmation: confirmation), named: "RemoveCloud-updated")
    }

    @Test func rendersDriveWarnings() throws {
        let confirmation = RemovalConfirmation(
            cloud: "nimbus-test-a",
            rows: [
                .init(combine: "nimbus-test-solo", kind: .removed, droppedFolders: ["A"], failedUploads: 0),
                .init(combine: "nimbus-test-both", kind: .updated, droppedFolders: ["Work"], failedUploads: 0),
            ],
            waiting: [
                WaitingCloud(name: "nimbus-test-a", driveName: "Archive"),
                WaitingCloud(name: "nimbus-test-solo", driveName: nil),
            ]
        )
        try render(RemoveCloudSheet(confirmation: confirmation), named: "RemoveCloud-drive")
    }
}
