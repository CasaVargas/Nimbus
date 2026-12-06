import Foundation
import RcloneKit

/// Removing a cloud that combines use: which combines change, what the
/// confirmation says, and the per-folder store cleanup shared with the
/// Combine Clouds sheet. Pure apart from `forgetFolder`.
extension CombineClouds {
    /// What removing `cloud` does to the combines that list it.
    struct RemovalPlan: Equatable, Sendable {
        enum Step: Equatable, Sendable {
            /// Write `upstreams` (already formatted) and drop these folders' Finder state.
            case update(combine: String, upstreams: String, droppedFolders: [String])
            /// No members left: remove the combine like any cloud.
            case remove(combine: String, droppedFolders: [String])

            var combine: String {
                switch self {
                case .update(let combine, _, _), .remove(let combine, _): combine
                }
            }

            var droppedFolders: [String] {
                switch self {
                case .update(_, _, let folders), .remove(_, let folders): folders
                }
            }
        }

        let cloud: String
        /// Sorted by combine name.
        let steps: [Step]
        /// Combines that use the cloud but can't be edited by Nimbus, sorted.
        let namedOnly: [String]

        var isEmpty: Bool { steps.isEmpty && namedOnly.isEmpty }
    }

    /// The combines affected by removing `cloud`. An editable combine drops
    /// every member on that cloud (remaining members are written back as
    /// rclone stored them) or goes away when none are left; a combine Nimbus
    /// can't edit is only named. Wrappers such as unions and aliases aren't
    /// considered.
    static func removalPlan(removing cloud: String, in remotes: [Remote]) -> RemovalPlan {
        var steps: [RemovalPlan.Step] = []
        var namedOnly: [String] = []

        for remote in remotes.sorted(by: { $0.name < $1.name })
        where remote.name != cloud && remote.type == "combine" {
            if let members = editableMembers(of: remote, in: remotes) {
                let dropped = members.filter { $0.cloud == cloud }
                guard !dropped.isEmpty else { continue }
                let folders = dropped.map(\.folder)
                let remaining = members.filter { $0.cloud != cloud }
                if remaining.isEmpty {
                    steps.append(.remove(combine: remote.name, droppedFolders: folders))
                } else {
                    let upstreams = CombineUpstreams.format(remaining.map {
                        CombineUpstream(folder: $0.folder, target: $0.rawTarget)
                    })
                    steps.append(.update(combine: remote.name, upstreams: upstreams, droppedFolders: folders))
                }
            } else {
                // Scan raw tokens without `parse`'s folder de-duplication so a
                // duplicate folder name doesn't hide a later reference to `cloud`.
                let mentionsCloud = CombineUpstreams.splitSpaceSepList(remote.config["upstreams"] ?? "").contains { token in
                    guard let eq = token.firstIndex(of: "=") else { return false }
                    let folder = token[..<eq]
                    let target = String(token[token.index(after: eq)...])
                    guard !folder.isEmpty, !target.isEmpty, !folder.contains("/") else { return false }
                    return CombineUpstreams.remoteName(ofTarget: target) == cloud
                }
                if mentionsCloud {
                    namedOnly.append(remote.name)
                }
            }
        }

        return RemovalPlan(cloud: cloud, steps: steps, namedOnly: namedOnly)
    }

    /// Number of recorded upload failures at or under `<combine>:<folder>` for
    /// any of the folders. Each failure counts once.
    static func failedUploadCount(combine: String, folders: [String], failures: Set<String>) -> Int {
        let roots = folders.map { "\(combine):\($0)" }
        return failures.filter { id in
            roots.contains { id == $0 || id.hasPrefix("\($0)/") }
        }.count
    }

    /// A member folder left a combine: its Keep Downloaded settings,
    /// failed-upload markers, and recorded downloaded sizes go, so nothing is
    /// inherited by a folder that later takes the name.
    static func forgetFolder(_ folder: String, combine: String,
                             pinStore: PinStore?, uploadFailureStore: UploadFailureStore?,
                             downloadedSizeStore: DownloadedSizeStore?) {
        let item = FinderLocation.resolve(remote: combine, path: folder)
        try? pinStore?.removed(item.identifier, domain: item.domain)
        try? uploadFailureStore?.removed(item.identifier, domain: item.domain)
        try? downloadedSizeStore?.removed(item.identifier, domain: item.domain)
    }
}

/// Pure presentation model for the "Remove cloud" confirmation (dialog when no
/// combine uses the cloud, sheet when combines do).
struct RemovalConfirmation: Equatable, Sendable {
    enum Kind: Int, Comparable, Sendable {
        case removed, updated, needsEditing

        static func < (lhs: Kind, rhs: Kind) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    struct Row: Equatable, Identifiable, Sendable {
        let combine: String
        let kind: Kind
        let droppedFolders: [String]
        let failedUploads: Int

        var id: String { combine }

        var badgeText: String {
            switch kind {
            case .removed:
                String(
                    localized: "Removed",
                    comment: "Badge on a combine row in the Remove Cloud sheet: the combine (a cloud made of other clouds) has no other clouds, so Nimbus will forget it too. No files in the clouds are deleted."
                )
            case .updated:
                String(
                    localized: "Updated",
                    comment: "Badge on a combine row in the Remove Cloud sheet: Nimbus will drop this cloud's folders from the combine (a cloud made of other clouds) and keep its other clouds."
                )
            case .needsEditing:
                String(
                    localized: "Needs editing",
                    comment: "Badge on a combine row in the Remove Cloud sheet: Nimbus can't update this combine (a cloud made of other clouds) automatically, so the person must edit it."
                )
            }
        }

        var summary: String {
            switch kind {
            case .removed:
                return String(
                    localized: "It has no other clouds, so it's removed too, with its Finder location.",
                    comment: "Summary under a combine in the Remove Cloud sheet. A combine is a cloud made of other clouds. It is the combine; removed means Nimbus forgets it (no files in the clouds are deleted)."
                )
            case .updated:
                if droppedFolders.count == 1, let folder = droppedFolders.first {
                    return String(
                        localized: "Its “\(folder)” folder, with any downloaded files, is removed. Its other clouds stay.",
                        comment: "Summary under a combine in the Remove Cloud sheet when one folder is dropped. The text is the folder's name. A combine is a cloud made of other clouds. Removed means dropped from the combine and from this Mac; no files in the clouds are deleted."
                    )
                }
                let list = ListFormatter.localizedString(byJoining: droppedFolders.map { "“\($0)”" })
                return String(
                    localized: "Its folders \(list), with any downloaded files, are removed. Its other clouds stay.",
                    comment: "Summary under a combine in the Remove Cloud sheet when several folders are dropped. The text is a formatted list of quoted folder names. A combine is a cloud made of other clouds. Removed means dropped from the combine and from this Mac; no files in the clouds are deleted."
                )
            case .needsEditing:
                return String(
                    localized: "Nimbus can't edit this combine, so it's left as is and stops working until you edit it.",
                    comment: "Summary under a combine in the Remove Cloud sheet when Nimbus can't update its configuration. A combine is a cloud made of other clouds."
                )
            }
        }

        var failedUploadsLine: String? {
            guard failedUploads > 0 else { return nil }
            return String(
                localized: "\(failedUploads) changes not yet uploaded here will be discarded.",
                comment: "Warning on a combine row in the Remove Cloud sheet. The number is how many edits made in Finder inside this combine never reached the cloud and will be thrown away."
            )
        }
    }

    let cloud: String
    /// Sorted by severity (`removed`, `updated`, `needsEditing`), then name.
    let rows: [Row]
    /// Recorded upload failures in the cloud's own Finder location.
    let ownFailedUploads: Int
    /// The cloud itself (first, if waiting) and any removed combines (in row order)
    /// that wait for an external drive.
    let waiting: [WaitingCloud]

    var totalFailedUploads: Int {
        ownFailedUploads + rows.reduce(0) { $0 + $1.failedUploads }
    }

    var removedCombineCount: Int {
        rows.filter { $0.kind == .removed }.count
    }

    var usesSheet: Bool { !rows.isEmpty }

    init(cloud: String, rows: [Row], ownFailedUploads: Int = 0, waiting: [WaitingCloud] = []) {
        let sortedRows = rows.sorted {
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            return $0.combine < $1.combine
        }
        let waitingByName = Dictionary(waiting.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var keptWaiting: [WaitingCloud] = []
        if let own = waitingByName[cloud] {
            keptWaiting.append(own)
        }
        for row in sortedRows where row.kind == .removed && row.combine != cloud {
            if let combineWaiting = waitingByName[row.combine] {
                keptWaiting.append(combineWaiting)
            }
        }
        self.cloud = cloud
        self.rows = sortedRows
        self.ownFailedUploads = ownFailedUploads
        self.waiting = keptWaiting
    }

    init(
        plan: CombineClouds.RemovalPlan,
        waiting: [WaitingCloud] = [],
        failures: (String) -> Set<String> = { _ in [] }
    ) {
        var built: [Row] = []
        for step in plan.steps {
            let count = CombineClouds.failedUploadCount(
                combine: step.combine,
                folders: step.droppedFolders,
                failures: failures(step.combine)
            )
            switch step {
            case .remove(let combine, let folders):
                built.append(Row(combine: combine, kind: .removed, droppedFolders: folders, failedUploads: count))
            case .update(let combine, _, let folders):
                built.append(Row(combine: combine, kind: .updated, droppedFolders: folders, failedUploads: count))
            }
        }
        for combine in plan.namedOnly {
            built.append(Row(combine: combine, kind: .needsEditing, droppedFolders: [], failedUploads: 0))
        }
        self.init(
            cloud: plan.cloud,
            rows: built,
            ownFailedUploads: failures(plan.cloud).count,
            waiting: waiting
        )
    }

    var title: String {
        if removedCombineCount > 0 {
            return String(
                localized: "Remove \(cloud) and \(removedCombineCount) combines?",
                comment: "Title of the Remove Cloud sheet when removing a cloud also removes combines that have no other clouds. First: the cloud's name. Second: how many combines Nimbus will also forget. Removed means Nimbus forgets them; no files in the clouds are deleted."
            )
        }
        return String(
            localized: "Remove \(cloud) from Nimbus?",
            comment: "Title of the question before Nimbus forgets a cloud. The text is the cloud's name. No files in the cloud are deleted."
        )
    }

    var reassurance: String {
        String(
            localized: "Nimbus forgets how to reach this cloud. Files stored in the cloud aren't affected.",
            comment: "Reassurance shown before Nimbus forgets a cloud, in the confirmation dialog, Remove Cloud sheet, and cloud settings. No files in the cloud are deleted."
        )
    }

    var failedUploadsSummary: String? {
        guard totalFailedUploads > 0 else { return nil }
        return String(
            localized: "\(totalFailedUploads) changes not yet uploaded will be discarded.",
            comment: "Warning in the Remove Cloud dialog or sheet. The number is the total count of edits in Finder (in the cloud and affected combines) that never reached the cloud and will be thrown away."
        )
    }

    /// Warning callouts shown at the top of the Remove Cloud sheet: failed
    /// uploads first (if any), then each waiting cloud's drive loss sentence.
    var calloutMessages: [String] {
        var messages: [String] = []
        if let warning = failedUploadsSummary {
            messages.append(warning)
        }
        messages.append(contentsOf: waiting.map(\.lossSentence))
        return messages
    }

    var dialogMessage: String {
        let cloudWaiting = waiting.first { $0.name == cloud }
        let message = WaitingCloud.removalMessage(cloudWaiting)
        if let warning = failedUploadsSummary {
            return "\(message)\n\n\(warning)"
        }
        return message
    }

    var destructiveButtonTitle: String {
        totalFailedUploads > 0
            ? String(
                localized: "Discard & Remove",
                comment: "Destructive button in the Remove Cloud dialog or sheet when there are edits in Finder that never reached the cloud: throws away those changes not yet uploaded and makes Nimbus forget the cloud. No files in the cloud are deleted."
            )
            : String(
                localized: "Remove",
                comment: "Button that makes Nimbus forget a cloud. No files in the cloud are deleted."
            )
    }

    var errorTitle: String {
        String(
            localized: "Couldn't Remove “\(cloud)”",
            comment: "Error title in an alert or in the Remove Cloud sheet when Nimbus couldn't forget a cloud. The text is the cloud's name."
        )
    }
}

/// A removal the user is being asked to confirm: the plan and confirmation are
/// computed once, when Remove is clicked, and the same plan is what
/// `CloudMonitor.remove` checks against a fresh list before writing.
struct PendingRemoval: Identifiable, Sendable {
    let id = UUID()
    let remote: Remote
    let plan: CombineClouds.RemovalPlan
    let confirmation: RemovalConfirmation

    init(
        remote: Remote,
        remotes: [Remote],
        waiting: [WaitingCloud] = [],
        uploadFailureStore: UploadFailureStore? = .shared
    ) {
        let plan = CombineClouds.removalPlan(removing: remote.name, in: remotes)
        self.init(remote: remote, plan: plan, waiting: waiting, uploadFailureStore: uploadFailureStore)
    }

    init(
        remote: Remote,
        plan: CombineClouds.RemovalPlan,
        waiting: [WaitingCloud] = [],
        uploadFailureStore: UploadFailureStore? = .shared
    ) {
        self.remote = remote
        self.plan = plan
        self.confirmation = RemovalConfirmation(plan: plan, waiting: waiting) { cloud in
            FinderLocation.ownEntries(of: cloud) { uploadFailureStore?.failures(domain: $0) ?? [] }
        }
    }

    /// Computes the removal plan and checks whether the cloud or any combine
    /// the plan removes is waiting for an external drive.
    @MainActor
    static func make(
        remote: Remote,
        remotes: [Remote],
        bridge: FileProviderBridge?,
        uploadFailureStore: UploadFailureStore? = .shared
    ) async -> PendingRemoval {
        await make(
            remote: remote,
            remotes: remotes,
            waitingCloud: { name in await bridge?.waitingCloud(name) },
            uploadFailureStore: uploadFailureStore
        )
    }

    static func make(
        remote: Remote,
        remotes: [Remote],
        waitingCloud: @Sendable (String) async -> WaitingCloud?,
        uploadFailureStore: UploadFailureStore? = .shared
    ) async -> PendingRemoval {
        let plan = CombineClouds.removalPlan(removing: remote.name, in: remotes)
        var names = [remote.name]
        for step in plan.steps {
            if case .remove(let combine, _) = step {
                names.append(combine)
            }
        }
        var waiting: [WaitingCloud] = []
        for name in names {
            if Task.isCancelled { break }
            if let found = await waitingCloud(name) {
                waiting.append(found)
            }
        }
        return PendingRemoval(
            remote: remote,
            plan: plan,
            waiting: waiting,
            uploadFailureStore: uploadFailureStore
        )
    }

    /// Builds a `PendingRemoval` against `currentRemotes`, re-checking after
    /// the async drive lookup in case the cloud list changed mid-await.
    /// Returns `nil` if the cloud is no longer listed or the task is cancelled.
    @MainActor
    static func resolve(
        remote: Remote,
        maxAttempts: Int = 3,
        currentRemotes: () -> [Remote],
        bridge: FileProviderBridge?,
        uploadFailureStore: UploadFailureStore? = .shared
    ) async -> PendingRemoval? {
        await resolve(
            remote: remote,
            maxAttempts: maxAttempts,
            currentRemotes: currentRemotes,
            waitingCloud: { name in await bridge?.waitingCloud(name) },
            uploadFailureStore: uploadFailureStore
        )
    }

    @MainActor
    static func resolve(
        remote: Remote,
        maxAttempts: Int = 3,
        currentRemotes: () -> [Remote],
        waitingCloud: @Sendable (String) async -> WaitingCloud?,
        uploadFailureStore: UploadFailureStore? = .shared
    ) async -> PendingRemoval? {
        let attempts = max(1, maxAttempts)
        for attempt in 1...attempts {
            guard !Task.isCancelled else { return nil }
            let remotes = currentRemotes()
            guard let current = remotes.first(where: { $0.name == remote.name }) else { return nil }
            let made = await make(
                remote: current,
                remotes: remotes,
                waitingCloud: waitingCloud,
                uploadFailureStore: uploadFailureStore
            )
            guard !Task.isCancelled else { return nil }
            let after = currentRemotes()
            guard after.contains(where: { $0.name == remote.name }) else { return nil }
            if CombineClouds.removalPlan(removing: remote.name, in: after) == made.plan
                || attempt == attempts {
                return made
            }
        }
        return nil
    }
}
