import Foundation

/// Orchestrates the post-write reload and Finder updates (adding/showing/hiding
/// the combine itself, showing clouds turned on, hiding clouds turned off) with
/// injected side effects so tests can verify ordering, skipping, and retries
/// without touching File Provider or Finder.
@MainActor
struct CombineCloudsFinderSteps {
    enum CombineAction: Equatable {
        /// Edit mode: combine's own Finder switch did not change.
        case unchanged(inFinder: Bool)
        /// Create mode: integrate the newly created combine according to its switch.
        case integrateNew(addToFinder: Bool)
        /// Edit mode: combine's Finder switch turned ON.
        case show
        /// Edit mode: combine's Finder switch turned OFF.
        case hide
    }

    struct Outcome: Equatable {
        var addFailures: [RemoteIntegrationFailure] = []
        /// Failed edit-mode `showCloud` for the combine itself (blocks pending hides
        /// and retries via `showCloud` rather than `retryAddCombine`).
        var combineShowFailures: [RemoteIntegrationFailure] = []
        var showFailures: [RemoteIntegrationFailure] = []
        var hideFailures: [RemoteIntegrationFailure] = []
        /// Clouds waiting to be hidden once a failed combine add or show succeeds on retry.
        var pendingHides: [String] = []

        var allFailures: [RemoteIntegrationFailure] {
            addFailures + combineShowFailures + showFailures + hideFailures
        }

        var hasFailures: Bool {
            !allFailures.isEmpty
        }
    }

    /// Records whether `prepare(combineName:combineAction:)` newly inserted
    /// the combine's name into the disabled domains set, so a failed write can
    /// undo only an insertion it performed.
    struct PreparedHidden: Equatable {
        let insertedName: String?
    }

    let markHidden: @MainActor (_ name: String) -> Bool
    let unmarkHidden: @MainActor (_ name: String) -> Void
    let reloadAfterWrite: @MainActor () async -> Void
    let integrateNewCombine: @MainActor (_ name: String, _ addToFinder: Bool) async -> [RemoteIntegrationFailure]
    let retryAddCombine: @MainActor (_ name: String) async -> [RemoteIntegrationFailure]
    let showCloud: @MainActor (_ name: String) async throws -> Void
    let hideCloud: @MainActor (_ name: String) async throws -> Void

    /// Runs before the remote is written so a `CloudMonitor` refresh landing
    /// between the write and post-write integration cannot register a combine
    /// the user chose to keep out of Finder (create mode only).
    func prepare(combineName: String, combineAction: CombineAction) -> PreparedHidden {
        guard combineAction == .integrateNew(addToFinder: false) else {
            return PreparedHidden(insertedName: nil)
        }
        let inserted = markHidden(combineName)
        return PreparedHidden(insertedName: inserted ? combineName : nil)
    }

    /// Undoes `prepare` when the write does not finish, leaving any pre-existing
    /// disabled entry untouched.
    func rollback(_ prepared: PreparedHidden) {
        if let name = prepared.insertedName {
            unmarkHidden(name)
        }
    }

    /// The clouds `run` takes out of Finder if nothing fails, known before
    /// anything is written.
    static func hides(combineName: String, combineAction: CombineAction, cloudsToHide: [String]) -> [String] {
        switch combineAction {
        case .hide: [combineName]
        case .show: cloudsToHide
        case .integrateNew(let addToFinder): addToFinder ? cloudsToHide : []
        case .unchanged(let inFinder): inFinder ? cloudsToHide : []
        }
    }

    func run(
        combineName: String,
        wroteConfig: Bool,
        combineAction: CombineAction,
        cloudsToShow: [String],
        cloudsToHide: [String]
    ) async -> Outcome {
        if wroteConfig {
            await reloadAfterWrite()
        }

        var outcome = Outcome()
        let combineInFinder: Bool
        var combineAddOrShowFailed = false

        switch combineAction {
        case .unchanged(let inFinder):
            combineInFinder = inFinder
        case .integrateNew(let addToFinder):
            outcome.addFailures = await integrateNewCombine(combineName, addToFinder)
            if !outcome.addFailures.isEmpty {
                combineInFinder = false
                combineAddOrShowFailed = true
            } else {
                combineInFinder = addToFinder
            }
        case .show:
            outcome.combineShowFailures = await applyEach([combineName], using: showCloud)
            if !outcome.combineShowFailures.isEmpty {
                combineInFinder = false
                combineAddOrShowFailed = true
            } else {
                combineInFinder = true
            }
        case .hide:
            combineInFinder = false
        }

        outcome.showFailures = await applyEach(cloudsToShow, using: showCloud)

        if combineAction == .hide {
            outcome.hideFailures = await applyEach([combineName], using: hideCloud)
        } else if combineInFinder {
            outcome.hideFailures = await applyEach(cloudsToHide, using: hideCloud)
        } else if combineAddOrShowFailed {
            // Don't hide member clouds until the combine's own Finder location exists.
            outcome.pendingHides = cloudsToHide
        }

        return outcome
    }

    func retry(after previous: Outcome) async -> Outcome {
        var outcome = previous

        if !outcome.addFailures.isEmpty {
            var remainingAdds: [RemoteIntegrationFailure] = []
            for failure in outcome.addFailures {
                let failed = await retryAddCombine(failure.remoteName)
                remainingAdds.append(contentsOf: failed)
            }
            outcome.addFailures = remainingAdds
        }

        if !outcome.combineShowFailures.isEmpty {
            outcome.combineShowFailures = await applyEach(
                outcome.combineShowFailures.map(\.remoteName),
                using: showCloud
            )
        }

        if !outcome.showFailures.isEmpty {
            outcome.showFailures = await applyEach(outcome.showFailures.map(\.remoteName), using: showCloud)
        }

        if outcome.addFailures.isEmpty && outcome.combineShowFailures.isEmpty {
            let toHide = orderedUnique(outcome.hideFailures.map(\.remoteName) + outcome.pendingHides)
            outcome.pendingHides = []
            outcome.hideFailures = await applyEach(toHide, using: hideCloud)
        }

        return outcome
    }

    private func applyEach(
        _ names: [String],
        using action: @MainActor (String) async throws -> Void
    ) async -> [RemoteIntegrationFailure] {
        var failures: [RemoteIntegrationFailure] = []
        for name in names {
            do {
                try await action(name)
            } catch {
                failures.append(RemoteIntegrationFailure(remoteName: name, message: UserFacingError.text(error)))
            }
        }
        return failures
    }

    private func orderedUnique(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }
}
