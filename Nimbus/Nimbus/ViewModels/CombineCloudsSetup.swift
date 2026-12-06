import Foundation
import Observation
import RcloneKit

/// The rclone calls Combine Clouds makes. `RcloneClient` provides them;
/// tests use a fake.
protocol CombineCloudsClient: Sendable {
    func listRemotes() async throws -> [String]
    func listFiles(fs: String, remote: String) async throws -> [FileItem]
    func mkdir(fs: String, remote: String) async throws
    func createRemote(name: String, type: String, parameters: [String: String], options: [String: Bool]) async throws
    func updateRemote(name: String, parameters: [String: String], options: [String: Bool]) async throws
}

extension RcloneClient: CombineCloudsClient {}

/// Drives the Combine Clouds sheet (#204): creating and editing an rclone
/// `combine` remote from existing clouds.
@Observable
@MainActor
final class CombineCloudsSetup {
    enum Mode: Equatable {
        case create
        case edit(name: String)

        var isEdit: Bool {
            if case .edit = self { return true }
            return false
        }
    }

    enum Phase: Equatable {
        case editing
        case checking
        case writing
        /// Post-write reload and Finder updates are running ("Updating Finder…").
        case finishing
        /// Write finished (or skipped when only Finder switches changed);
        /// the sheet runs `CombineCloudsFinderSteps` next.
        case done(name: String, wroteConfig: Bool)
        case failed(String)
    }

    private enum TargetCheckResult {
        case exists
        case missing
        case isFile
    }

    struct Row: Identifiable, Equatable {
        let id: UUID
        var endpoint: TransferEndpoint?
        var folderName: String
        /// False on new rows (and temporarily detached saved rows) until the
        /// user types a non-empty folder name, so the folder name follows the
        /// picked cloud/subfolder until edited.
        var hasEditedFolderName: Bool
        /// Original folder name and target for rows loaded from an existing
        /// combine. Kept even while detached so re-picking back to the original
        /// target restores saved identity without changing `id` (the view identity).
        let originalSavedFolder: String?
        let originalSavedRawTarget: String?
        /// True while a row loaded from an existing combine has been re-picked
        /// to a different target (replacing that saved member).
        var isDetachedFromSaved: Bool
        /// Folder name the saved row had right before detaching (may include a
        /// user rename), restored if the user picks the original target back.
        var folderNameBeforeDetach: String? = nil
        /// Non-nil when an existing combine references a cloud that is no longer
        /// configured; shown read-only with only a remove button and blocks Save.
        let missingCloud: String?

        var savedFolder: String? { isDetachedFromSaved ? nil : originalSavedFolder }
        var savedRawTarget: String? { isDetachedFromSaved ? nil : originalSavedRawTarget }
        var isSavedRow: Bool { savedFolder != nil }
        var isMissing: Bool { missingCloud != nil }

        var cloudName: String? {
            missingCloud ?? endpoint?.cloudName
        }

        var subfolder: String {
            if case .cloud(_, let path) = endpoint { return path }
            return ""
        }

        /// True when the row picks a configured cloud at its root (no subfolder,
        /// not even a bare `/`).
        var isAtRoot: Bool {
            !isMissing && endpoint?.cloudName != nil && subfolder.isEmpty
        }

        /// Normalised target for comparisons (trailing `/` removed except bare `/`).
        var currentNormalizedTarget: String? {
            if let missingCloud {
                return CombineClouds.normalizedTarget(savedRawTarget ?? "\(missingCloud):")
            }
            guard case .cloud(let remote, let path) = endpoint else { return nil }
            return CombineClouds.target(cloud: remote, subfolder: path)
        }

        /// Exact target to write to `upstreams`: keeps `savedRawTarget` verbatim
        /// when the user did not change this row's target.
        var effectiveWriteTarget: String? {
            guard let current = currentNormalizedTarget else { return nil }
            if let savedRawTarget, CombineClouds.normalizedTarget(savedRawTarget) == current {
                return savedRawTarget
            }
            return current
        }

        var targetChangedFromSaved: Bool {
            guard let savedRawTarget, let current = currentNormalizedTarget else { return true }
            return CombineClouds.normalizedTarget(savedRawTarget) != current
        }
    }

    /// Per-cloud Finder switch state shown in the sheet's Finder section.
    struct FinderSwitch: Identifiable, Equatable {
        let cloud: String
        let initiallyShown: Bool
        let isOn: Bool
        let isSubfolderOnly: Bool
        let hasFailedUploads: Bool
        let canTurnOff: Bool
        let turnOffRefusalReason: String?

        var id: String { cloud }
        /// True when the user toggled a currently-shown cloud off (triggers warning).
        var isBeingHidden: Bool { initiallyShown && !isOn }
    }

    /// A saved member folder being renamed or removed that still has failed
    /// uploads recorded in `UploadFailureStore`.
    struct PendingDiscard: Equatable, Identifiable {
        let folder: String
        let files: [String]
        var id: String { folder }
    }

    let mode: Mode
    private(set) var existingNames: Set<String>
    let allowedRemoteNames: [String]
    /// Logo type per cloud name, resolved as the sidebar does (an alias shows
    /// its target's logo).
    let iconTypes: [String: String]
    /// Initial state of the combine's own "Show in Finder" switch (create:
    /// "Show new clouds in Finder"; edit: `FinderIntegration.isShown`).
    let initialCombineInFinder: Bool

    var rows: [Row]
    /// Nil in create mode until the user types a name; until then defaults to
    /// "Clouds", "Clouds 2", …
    var nameDraft: String?
    /// Current state of the combine's own "Show in Finder" switch.
    private(set) var combineInFinder: Bool
    /// Per-cloud overrides for the Finder switches (only stores clouds toggled
    /// away from their initial `isInFinder` state).
    private(set) var finderSwitchOverrides: [String: Bool] = [:]
    private(set) var phase: Phase = .editing

    private let savedRows: [(id: UUID, folder: String, rawTarget: String)]
    private let savedByLowercasedFolder: [String: CombineClouds.SavedEntry]
    private let client: any CombineCloudsClient
    /// Which clouds had a Finder location when the sheet opened; the switches
    /// compare against this, not live settings, so nothing shifts while the
    /// post-save Finder steps change those settings.
    private let initiallyInFinder: Set<String>
    private let pinStore: PinStore?
    private let uploadFailureStore: UploadFailureStore?
    private let downloadedSizeStore: DownloadedSizeStore?

    private static func iconTypes(for remotes: [Remote]) -> [String: String] {
        Dictionary(
            remotes.map { ($0.name, CloudNaming.resolvedType(of: $0, in: remotes)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Creates a setup in create mode (starts with one empty member row unless
    /// `initialRows` is provided, e.g. for snapshots or tests).
    init(
        client: any CombineCloudsClient,
        remotes: [Remote],
        combineInitiallyInFinder: Bool,
        isInFinder: (String) -> Bool,
        pinStore: PinStore? = PinStore.shared,
        uploadFailureStore: UploadFailureStore? = UploadFailureStore.shared,
        downloadedSizeStore: DownloadedSizeStore? = DownloadedSizeStore.shared,
        initialRows: [Row]? = nil
    ) {
        self.mode = .create
        self.client = client
        self.existingNames = Set(remotes.map(\.name))
        self.allowedRemoteNames = CombineClouds.allowedMembers(in: remotes).map(\.name)
        self.iconTypes = Self.iconTypes(for: remotes)
        self.initialCombineInFinder = combineInitiallyInFinder
        self.combineInFinder = combineInitiallyInFinder
        self.initiallyInFinder = Set(remotes.map(\.name).filter(isInFinder))
        self.pinStore = pinStore
        self.uploadFailureStore = uploadFailureStore
        self.downloadedSizeStore = downloadedSizeStore
        self.savedRows = []
        self.savedByLowercasedFolder = [:]
        self.rows = initialRows ?? [Self.makeBlankRow()]
    }

    /// Creates a setup in edit mode for an existing editable combine.
    init(
        client: any CombineCloudsClient,
        editing remoteName: String,
        members: [CombineClouds.Member],
        remotes: [Remote],
        combineInitiallyInFinder: Bool,
        isInFinder: (String) -> Bool,
        pinStore: PinStore? = PinStore.shared,
        uploadFailureStore: UploadFailureStore? = UploadFailureStore.shared,
        downloadedSizeStore: DownloadedSizeStore? = DownloadedSizeStore.shared
    ) {
        self.mode = .edit(name: remoteName)
        self.client = client
        self.existingNames = Set(remotes.map(\.name))
        self.allowedRemoteNames = CombineClouds.allowedMembers(in: remotes, excluding: remoteName).map(\.name)
        self.iconTypes = Self.iconTypes(for: remotes)
        self.initialCombineInFinder = combineInitiallyInFinder
        self.combineInFinder = combineInitiallyInFinder
        self.initiallyInFinder = Set(remotes.map(\.name).filter(isInFinder))
        self.pinStore = pinStore
        self.uploadFailureStore = uploadFailureStore
        self.downloadedSizeStore = downloadedSizeStore

        var initialRows: [Row] = []
        var baseline: [(id: UUID, folder: String, rawTarget: String)] = []
        var byLower: [String: CombineClouds.SavedEntry] = [:]
        for member in members {
            let id = UUID()
            let row = Row(
                id: id,
                endpoint: member.isMissing ? nil : .cloud(remote: member.cloud, path: member.subfolder),
                folderName: member.folder,
                hasEditedFolderName: true,
                originalSavedFolder: member.folder,
                originalSavedRawTarget: member.rawTarget,
                isDetachedFromSaved: false,
                missingCloud: member.isMissing ? member.cloud : nil
            )
            initialRows.append(row)
            baseline.append((id: id, folder: member.folder, rawTarget: member.rawTarget))
            byLower[member.folder.lowercased()] = .init(folder: member.folder, target: member.rawTarget)
        }
        self.rows = initialRows
        self.savedRows = baseline
        self.savedByLowercasedFolder = byLower
    }

    static func makeBlankRow() -> Row {
        Row(
            id: UUID(),
            endpoint: nil,
            folderName: "",
            hasEditedFolderName: false,
            originalSavedFolder: nil,
            originalSavedRawTarget: nil,
            isDetachedFromSaved: false,
            missingCloud: nil
        )
    }

    // MARK: - Row editing

    func addRow() {
        rows.append(Self.makeBlankRow())
    }

    func removeRow(id: UUID) {
        rows.removeAll { $0.id == id }
        pruneFinderSwitchOverrides()
    }

    func setEndpoint(_ endpoint: TransferEndpoint?, for rowID: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        let existing = rows[index]

        if let originalFolder = existing.originalSavedFolder,
           let originalRawTarget = existing.originalSavedRawTarget {
            guard case .cloud(let remote, let path) = endpoint else { return }
            let newTarget = CombineClouds.target(cloud: remote, subfolder: path)
            // Picking the same target again (ignoring trailing `/`) is not a change;
            // if the row was detached after typing or picking another cloud, restore
            // its saved identity and the folder name it had before detaching while
            // keeping `id` stable.
            if CombineClouds.normalizedTarget(originalRawTarget) == newTarget {
                rows[index].endpoint = endpoint
                if existing.isDetachedFromSaved {
                    rows[index].isDetachedFromSaved = false
                    rows[index].folderName = existing.folderNameBeforeDetach ?? originalFolder
                    rows[index].folderNameBeforeDetach = nil
                    rows[index].hasEditedFolderName = true
                }
                pruneFinderSwitchOverrides()
                return
            }

            // Picking a different cloud or subfolder on a saved row detaches it
            // into a new member (keeping `id` stable so TextFields don't lose
            // focus) and its folder name follows the new pick.
            rows[index].endpoint = endpoint
            if !existing.isDetachedFromSaved {
                rows[index].folderNameBeforeDetach = existing.folderName
                rows[index].isDetachedFromSaved = true
                rows[index].hasEditedFolderName = false
            }
            if !rows[index].hasEditedFolderName {
                let taken = takenFolderNames(excludingIndex: index, forTarget: newTarget)
                rows[index].folderName = CombineClouds.defaultFolderName(cloud: remote, subfolder: path, taken: taken)
            }
            pruneFinderSwitchOverrides()
            return
        }

        rows[index].endpoint = endpoint
        // Only new, unedited rows auto-fill their folder name from the pick.
        if !rows[index].hasEditedFolderName {
            if case .cloud(let remote, let path) = endpoint {
                let newTarget = CombineClouds.target(cloud: remote, subfolder: path)
                let taken = takenFolderNames(excludingIndex: index, forTarget: newTarget)
                rows[index].folderName = CombineClouds.defaultFolderName(cloud: remote, subfolder: path, taken: taken)
            } else {
                rows[index].folderName = ""
            }
        }
        pruneFinderSwitchOverrides()
    }

    func setFolderName(_ folderName: String, for rowID: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        // Ignore no-op write-backs (e.g. an empty TextField on focus/blur) so
        // auto-filling still works until the user actually types a name.
        guard rows[index].folderName != folderName else { return }
        rows[index].folderName = folderName
        if !rows[index].isSavedRow {
            rows[index].hasEditedFolderName = !folderName.isEmpty
        }
    }

    /// Names that a default folder name for `newTarget` must avoid: other rows'
    /// current folder names plus any saved folder names that pointed to a
    /// different target (so the default never trips the one-save rule).
    private func takenFolderNames(excludingIndex index: Int, forTarget newTarget: String) -> Set<String> {
        var taken = Set(rows.enumerated().compactMap { offset, row -> String? in
            guard offset != index else { return nil }
            let trimmed = CombineClouds.trimmedFolderName(row.folderName)
            return trimmed.isEmpty ? nil : trimmed
        })
        for saved in savedRows where CombineClouds.normalizedTarget(saved.rawTarget) != newTarget {
            taken.insert(saved.folder)
        }
        return taken
    }

    // MARK: - Combine name

    /// Stays English: the name is written to rclone's config.
    private var defaultCombineName: String {
        RemoteNameRules.uniqueName(base: "Clouds", taken: existingNames)
    }

    var name: String {
        get {
            switch mode {
            case .create:
                return nameDraft ?? defaultCombineName
            case .edit(let existing):
                return existing
            }
        }
        set {
            guard case .create = mode else { return }
            nameDraft = newValue
        }
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespaces)
    }

    /// Name shown for the combine in the "Show in Finder" section and its
    /// captions: the typed name in create mode, falling back to the default
    /// ("Clouds" / "Clouds 2"…) when the field is cleared.
    var combineDisplayName: String {
        switch mode {
        case .create:
            let trimmed = trimmedName
            return trimmed.isEmpty ? defaultCombineName : trimmed
        case .edit(let existing):
            return existing
        }
    }

    var nameProblem: String? {
        guard case .create = mode else { return nil }
        return RemoteNameRules.problem(for: name, existingNames: existingNames)
    }

    // MARK: - Row validation

    func rowProblem(for row: Row) -> String? {
        if row.isMissing {
            return String(localized: "Remove this cloud before saving.", comment: "Problem under a cloud in a combine that no longer exists in Nimbus: take it out of the list. Nothing in the cloud is deleted.")
        }
        guard row.endpoint != nil else { return nil }
        if let subProblem = CombineClouds.subfolderProblem(row.subfolder) {
            return subProblem
        }
        let otherNames = Set(rows.compactMap { other -> String? in
            guard other.id != row.id else { return nil }
            let trimmed = CombineClouds.trimmedFolderName(other.folderName)
            return trimmed.isEmpty ? nil : trimmed
        })
        if let folderProblem = CombineClouds.folderNameProblem(row.folderName, otherNames: otherNames) {
            return folderProblem
        }
        if case .edit = mode, let target = row.currentNormalizedTarget,
           let oneSave = CombineClouds.oneSaveProblem(
            folder: row.folderName,
            target: target,
            savedByLowercasedFolder: savedByLowercasedFolder
           ) {
            return oneSave
        }
        return nil
    }

    func isRowValid(_ row: Row) -> Bool {
        !row.isMissing && row.endpoint != nil && rowProblem(for: row) == nil
    }

    // MARK: - Dirty check & submit gating

    var hasMemberChanges: Bool {
        guard case .edit = mode else { return true }
        guard rows.count == savedRows.count else { return true }
        // Each saved member maps to a distinct row (folder names are unique
        // ignoring case), so equal counts and no changed member mean no change.
        for saved in savedRows {
            guard let state = currentState(of: saved),
                  !state.targetChanged, state.folder == saved.folder else { return true }
        }
        return false
    }

    /// What became of a saved member: the folder name and whether the target
    /// changed, from its own row while that's still attached, or else from a
    /// row added back with the same target under the same folder name (ignoring
    /// case), so removing a member and adding it again keeps its pins. Nil when
    /// the member is gone.
    private func currentState(
        of saved: (id: UUID, folder: String, rawTarget: String)
    ) -> (folder: String, targetChanged: Bool)? {
        if let row = rows.first(where: { $0.id == saved.id && $0.isSavedRow }) {
            return (CombineClouds.trimmedFolderName(row.folderName), row.targetChangedFromSaved)
        }
        let savedTarget = CombineClouds.normalizedTarget(saved.rawTarget)
        let readded = rows.first { row in
            !row.isSavedRow && !row.isMissing
                && CombineClouds.trimmedFolderName(row.folderName).lowercased() == saved.folder.lowercased()
                && row.currentNormalizedTarget == savedTarget
        }
        guard let readded else { return nil }
        return (CombineClouds.trimmedFolderName(readded.folderName), false)
    }

    var isBusy: Bool {
        phase == .checking || phase == .writing || phase == .finishing
    }

    var canSubmit: Bool {
        guard phase == .editing else { return false }
        guard !rows.isEmpty, rows.allSatisfy(isRowValid) else { return false }
        switch mode {
        case .create:
            return nameProblem == nil && !trimmedName.isEmpty
        case .edit:
            return hasMemberChanges || hasFinderSwitchChanges
        }
    }

    // MARK: - Show in Finder switches

    /// True in edit mode when the user toggled the combine's own Finder switch
    /// off (warns that downloaded files and unsynced edits are removed).
    var isCombineBeingHidden: Bool {
        mode.isEdit && initialCombineInFinder && !combineInFinder
    }

    var hasCombineSwitchChanged: Bool {
        mode.isEdit && combineInFinder != initialCombineInFinder
    }

    var combineFinderAction: CombineCloudsFinderSteps.CombineAction {
        switch mode {
        case .create:
            return .integrateNew(addToFinder: combineInFinder)
        case .edit:
            guard hasCombineSwitchChanged else {
                return .unchanged(inFinder: combineInFinder)
            }
            return combineInFinder ? .show : .hide
        }
    }

    func setCombineInFinder(_ shown: Bool) {
        guard combineInFinder != shown else { return }
        combineInFinder = shown
        if !shown {
            // Turning the combine's switch off turns back on any cloud switched
            // off in this sheet so no cloud leaves Finder entirely.
            finderSwitchOverrides = finderSwitchOverrides.filter { $0.value != false }
        }
    }

    /// Unique configured clouds currently picked across rows, in first-seen order.
    private var uniquePickedClouds: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for row in rows where !row.isMissing {
            guard let cloud = row.endpoint?.cloudName,
                  seen.insert(cloud).inserted else { continue }
            result.append(cloud)
        }
        return result
    }

    private func pruneFinderSwitchOverrides() {
        let picked = Set(uniquePickedClouds)
        finderSwitchOverrides = finderSwitchOverrides.filter { picked.contains($0.key) }
    }

    var finderSwitches: [FinderSwitch] {
        let combineName = combineDisplayName
        return uniquePickedClouds.map { cloud in
            let initiallyShown = initiallyInFinder.contains(cloud)
            let failedUploads = hasFailedUploads(in: cloud)
            let canHide = combineInFinder && !failedUploads
            // Turning off a cloud that wasn't initially shown just undoes a
            // pending "show" and never hides anything; only hiding an already-
            // shown cloud is gated by `canHide`.
            let canTurnOff = !initiallyShown || canHide
            let requested = finderSwitchOverrides[cloud] ?? initiallyShown
            // Never allow an illegal OFF state if turning off is refused.
            let effectiveOn = requested || (initiallyShown && !canHide)

            let refusalReason: String?
            if initiallyShown && effectiveOn && !canHide {
                if !combineInFinder {
                    refusalReason = String(localized: "Turn on \(combineName) first, or \(cloud) would leave Finder entirely.", comment: "Why a switch that shows a cloud in Finder can't be turned off. First: the name of the combine, whose own switch is above. Second: the name of the cloud.")
                } else {
                    refusalReason = String(localized: "\(cloud) has uploads that haven't finished. Resolve them before turning this off.", comment: "Why a switch that shows a cloud in Finder can't be turned off. The text is the cloud's name. This is the switch; them is the uploads that failed and haven't gone through since.")
                }
            } else {
                refusalReason = nil
            }

            return FinderSwitch(
                cloud: cloud,
                initiallyShown: initiallyShown,
                isOn: effectiveOn,
                isSubfolderOnly: !isPickedAtRoot(cloud),
                hasFailedUploads: failedUploads,
                canTurnOff: canTurnOff,
                turnOffRefusalReason: refusalReason
            )
        }
    }

    func setFinderShown(_ shown: Bool, for cloud: String) {
        let initiallyShown = initiallyInFinder.contains(cloud)
        if !shown && initiallyShown {
            guard combineInFinder && !hasFailedUploads(in: cloud) else { return }
        }
        if shown == initiallyShown {
            finderSwitchOverrides.removeValue(forKey: cloud)
        } else {
            finderSwitchOverrides[cloud] = shown
        }
    }

    /// Clouds whose Finder switch was turned ON.
    var cloudsToShowInFinder: [String] {
        finderSwitches.filter { $0.isOn && !$0.initiallyShown }.map(\.cloud)
    }

    /// Clouds whose Finder switch was turned OFF.
    var cloudsToHideInFinder: [String] {
        finderSwitches.filter { !$0.isOn && $0.initiallyShown && $0.canTurnOff }.map(\.cloud)
    }

    var hasFinderSwitchChanges: Bool {
        hasCombineSwitchChanged || !cloudsToShowInFinder.isEmpty || !cloudsToHideInFinder.isEmpty
    }

    private func isPickedAtRoot(_ cloud: String) -> Bool {
        rows.contains { $0.cloudName == cloud && $0.isAtRoot }
    }

    private func hasFailedUploads(in cloud: String) -> Bool {
        guard let store = uploadFailureStore else { return false }
        return !FinderLocation.ownEntries(of: cloud) { store.failures(domain: $0) }.isEmpty
    }

    // MARK: - Failed uploads on renamed/removed folders

    /// Saved member folders being removed or renamed (or replaced via re-pick)
    /// that have failed uploads inside the combine domain.
    var foldersNeedingDiscardConfirmation: [PendingDiscard] {
        guard case .edit(let combineName) = mode,
              let store = uploadFailureStore else { return [] }
        let failures = FinderLocation.ownEntries(of: combineName) { store.failures(domain: $0) }
        guard !failures.isEmpty else { return [] }

        var pending: [PendingDiscard] = []
        for saved in savedRows {
            if let state = currentState(of: saved), !state.targetChanged, state.folder == saved.folder {
                continue
            }

            let folderID = "\(combineName):\(saved.folder)"
            let prefix = "\(folderID)/"
            let matching = failures.filter { $0 == folderID || $0.hasPrefix(prefix) }.sorted()
            guard !matching.isEmpty else { continue }
            let fileNames = matching.map { id -> String in
                if id.hasPrefix(prefix) { return String(id.dropFirst(prefix.count)) }
                return saved.folder
            }
            pending.append(PendingDiscard(folder: saved.folder, files: fileNames))
        }
        return pending
    }

    // MARK: - Create / Save

    /// Runs validation checks, creates missing subfolders, writes the combine,
    /// and (in edit mode) updates pins and upload-failure markers once the write
    /// succeeds. When `foldersNeedingDiscardConfirmation` is non-empty, callers
    /// must confirm with the user first and pass `confirmedDiscard: true`.
    func submit(confirmedDiscard: Bool = false) async {
        guard canSubmit else { return }
        if !confirmedDiscard && !foldersNeedingDiscardConfirmation.isEmpty {
            return
        }

        // Switch-only save in edit mode: nothing to write to rclone.
        if case .edit(let combineName) = mode, !hasMemberChanges {
            phase = .done(name: combineName, wroteConfig: false)
            return
        }

        let targetName = trimmedName
        phase = .checking

        do {
            // 1. Re-read live remotes so we never write a combine pointing at
            // a deleted cloud or silently overwrite a same-name remote on create.
            let liveRemotes = Set(try await client.listRemotes())
            for row in rows {
                guard let cloud = row.endpoint?.cloudName else { continue }
                if !liveRemotes.contains(cloud) {
                    phase = .failed(String(localized: "“\(cloud)” is no longer configured. Remove it or pick another cloud.", comment: "Why a combine couldn't be saved. The text is the name of a cloud that was removed from Nimbus. Remove it means take it out of the list of the combine."))
                    return
                }
            }
            if case .create = mode, let clash = RemoteNameRules.existingName(matching: targetName, in: liveRemotes) {
                recordTakenName(targetName, clash: clash)
                return
            }

            // 2. Check each new or changed member target: refuse files, create
            // missing subfolders with `mkdir`.
            let rowsToCheck: [Row] = switch mode {
            case .create: rows
            case .edit: rows.filter(\.targetChangedFromSaved)
            }
            for row in rowsToCheck {
                guard let target = row.effectiveWriteTarget else { continue }
                switch try await checkTarget(target) {
                case .exists:
                    break
                case .missing:
                    try await client.mkdir(fs: target, remote: "")
                case .isFile:
                    phase = .failed(String(localized: "“\(target)” is a file, not a folder. Choose a folder instead.", comment: "Why a combine couldn't be saved. The text is a path in a cloud, such as gdrive:notes.txt."))
                    return
                }
            }

            // 3. Re-check the combine name right before creating (listing/mkdir
            // can take a moment, and `config/create` silently replaces an existing
            // remote of the same name).
            if case .create = mode {
                let freshRemotes = Set(try await client.listRemotes())
                if let clash = RemoteNameRules.existingName(matching: targetName, in: freshRemotes) {
                    recordTakenName(targetName, clash: clash)
                    return
                }
            }

            // 4. Write the combine.
            phase = .writing
            let upstreams: [CombineUpstream] = rows.compactMap { row in
                guard let target = row.effectiveWriteTarget else { return nil }
                return CombineUpstream(folder: CombineClouds.trimmedFolderName(row.folderName), target: target)
            }
            let formatted = CombineUpstreams.format(upstreams)

            switch mode {
            case .create:
                try await client.createRemote(
                    name: targetName,
                    type: "combine",
                    parameters: ["upstreams": formatted],
                    options: ["nonInteractive": true]
                )
            case .edit(let combineName):
                try await client.updateRemote(
                    name: combineName,
                    parameters: ["upstreams": formatted],
                    options: ["nonInteractive": true]
                )
                applyPostSaveStoreUpdates(combineName: combineName)
            }

            phase = .done(name: targetName, wroteConfig: true)
        } catch {
            phase = .failed(NimbusError.classify(error).message)
        }
    }

    func beginFinishing() {
        phase = .finishing
    }

    func editAgain() {
        if case .failed = phase { phase = .editing }
    }

    private func recordTakenName(_ targetName: String, clash: String) {
        if nameDraft == nil {
            nameDraft = targetName
        }
        existingNames.insert(clash)
        phase = .editing
    }

    /// Lists `target` to distinguish an existing folder, a missing folder, or a file.
    private func checkTarget(_ target: String) async throws -> TargetCheckResult {
        do {
            _ = try await client.listFiles(fs: target, remote: "")
            return .exists
        } catch {
            if ErrorSignals.isDirectoryNotFound(error) { return .missing }
            if ErrorSignals.isFile(error) { return .isFile }
            throw error
        }
    }

    /// Updates `PinStore`, `UploadFailureStore`, and `DownloadedSizeStore`
    /// after a successful edit write (before the caller reloads the cloud
    /// list). Because the one-save rule forbids swaps and chains, removals and
    /// renames cannot collide.
    private func applyPostSaveStoreUpdates(combineName: String) {
        var toForget: [String] = []
        var toMove: [(from: String, to: String)] = []
        var markersToDrop: [String] = []

        for saved in savedRows {
            guard let state = currentState(of: saved), !state.targetChanged else {
                toForget.append(saved.folder)
                continue
            }
            let newFolder = state.folder
            if newFolder != saved.folder {
                let oldID = "\(combineName):\(saved.folder)"
                toMove.append((from: oldID, to: "\(combineName):\(newFolder)"))
                markersToDrop.append(oldID)
            }
        }

        for folder in toForget {
            CombineClouds.forgetFolder(folder, combine: combineName,
                                       pinStore: pinStore, uploadFailureStore: uploadFailureStore,
                                       downloadedSizeStore: downloadedSizeStore)
        }
        // Own identifiers ("<combine>:<folder>") to the store's spelling.
        func stored(_ own: String) -> FinderLocation.Item {
            FinderLocation.resolve(remote: combineName, path: String(own.dropFirst(combineName.count + 1)))
        }
        for move in toMove {
            let from = stored(move.from), to = stored(move.to)
            try? pinStore?.moved(from: from.identifier, to: to.identifier, domain: from.domain)
            try? downloadedSizeStore?.moved(from: from.identifier, to: to.identifier, domain: from.domain)
        }
        for id in markersToDrop {
            let item = stored(id)
            try? uploadFailureStore?.removed(item.identifier, domain: item.domain)
        }
    }
}
