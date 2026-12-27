import Foundation
import Observation
import ResticKit

/// The restic calls the browser makes. `ResticRepository` provides them;
/// tests use a fake.
protocol ResticReading: Sendable {
    func snapshots() async throws -> [ResticSnapshot]
    func contents(of folder: String, in snapshotID: String) async throws -> [ResticEntry]
    func restore(names: [String], from folder: String, in snapshotID: String, to target: URL,
                 existingFiles: ResticRepository.ExistingFiles,
                 progress: @escaping @Sendable (ResticRestoreProgress) -> Void) async throws -> ResticRestoreSummary
}

extension ResticRepository: ResticReading {}

enum ResticGrouping: String, CaseIterable {
    case date, host, folder
}

/// Snapshots under one heading, newest first.
struct ResticSnapshotGroup: Equatable, Identifiable {
    let title: String
    let snapshots: [ResticSnapshot]
    var id: String { title }

    /// Groups in the order their newest snapshot appears. `snapshots` is
    /// already newest first.
    static func groups(_ snapshots: [ResticSnapshot], by grouping: ResticGrouping) -> [ResticSnapshotGroup] {
        var order: [String] = []
        var members: [String: [ResticSnapshot]] = [:]
        for snapshot in snapshots {
            let title = switch grouping {
            case .date: snapshot.time.formatted(date: .long, time: .omitted)
            case .host: snapshot.hostname
            case .folder: snapshot.paths.joined(separator: ", ")
            }
            if members[title] == nil { order.append(title) }
            members[title, default: []].append(snapshot)
        }
        return order.map { ResticSnapshotGroup(title: $0, snapshots: members[$0] ?? []) }
    }
}

/// Opens a restic repository on one of the user's clouds, browses its
/// snapshots and restores from them (#360). Read-only: see `ResticRepository`.
@Observable
@MainActor
final class ResticBrowserModel {
    enum Phase: Equatable {
        /// Asking for the folder and password.
        case form
        case opening
        case open
    }

    enum Listing: Equatable {
        case loading
        case loaded([ResticEntry])
        case failed(String)
    }

    /// What the model reaches outside itself for.
    struct Services: Sendable {
        /// The installed restic's path, or nil when there is none.
        var locate: @Sendable () -> String?
        /// Checks that restic and returns the repository, not yet opened.
        var reader: @Sendable (_ restic: String, _ location: ResticLocation, _ password: String) async throws -> any ResticReading
        var passwords: any ResticPasswordStoring

        static func live(rclonePath: String) -> Services {
            Services(
                locate: { AppSettings.locateRestic() },
                reader: { restic, location, password in
                    let password = try ResticPassword(password)
                    _ = try await ResticRepository.checkVersion(resticPath: restic)
                    return ResticRepository(
                        resticPath: restic, rclonePath: rclonePath, remote: location.remote, path: location.path,
                        password: password, environment: RcloneEnvironment.childEnvironment())
                },
                passwords: ResticKeychain()
            )
        }
    }

    private(set) var phase: Phase = .form
    var endpoint: TransferEndpoint?
    var password = ""
    var remembersPassword = true
    private(set) var isResticMissing = false
    /// Why opening failed.
    private(set) var problem: String?

    private(set) var location: ResticLocation?
    private(set) var snapshots: [ResticSnapshot] = []
    var grouping: ResticGrouping = .date
    private(set) var snapshot: ResticSnapshot?
    /// The listed folder, from the snapshot's root.
    private(set) var folder = "/"
    private(set) var listing: Listing = .loading
    /// Paths of the selected entries.
    var selection: Set<String> = []
    /// Set once a restore has started from this window.
    private(set) var startedRestore = false

    private let services: Services
    private let settings: AppSettings
    private var reader: (any ResticReading)?
    private var openTask: Task<Void, Never>?
    private var listTask: Task<Void, Never>?

    init(cloud: String, settings: AppSettings, services: Services) {
        self.settings = settings
        self.services = services
        endpoint = .cloud(remote: cloud, path: settings.resticRepositoryPaths[cloud] ?? "")
        isResticMissing = services.locate() == nil
    }

    var groups: [ResticSnapshotGroup] { ResticSnapshotGroup.groups(snapshots, by: grouping) }

    var canOpen: Bool { endpoint?.cloudName != nil && !password.isEmpty && phase == .form && !isResticMissing }

    func lookForRestic() {
        isResticMissing = services.locate() == nil
    }

    // MARK: - Opening

    /// Opens the repository last used on this cloud when its password is saved.
    func openSaved() async {
        guard phase == .form, !isResticMissing, case .cloud(let remote, let path) = endpoint,
              settings.resticRepositoryPaths[remote] != nil else { return }
        let location = ResticLocation(remote: remote, path: path)
        let passwords = services.passwords
        guard let saved = await Task.detached(operation: { passwords.password(for: location) }).value,
              phase == .form, password.isEmpty else { return }
        password = saved
        open()
        await openTask?.value
    }

    func open() {
        guard canOpen, case .cloud(let remote, let path) = endpoint else { return }
        guard let restic = services.locate() else {
            isResticMissing = true
            return
        }
        let location = ResticLocation(remote: remote, path: path)
        let password = password
        phase = .opening
        problem = nil
        openTask = Task {
            do {
                let reader = try await services.reader(restic, location, password)
                let snapshots = try await reader.snapshots()
                try Task.checkCancellation()
                await opened(reader, snapshots, at: location, password: password)
            } catch {
                phase = .form
                if !(error is CancellationError) { problem = UserFacingError.text(error) }
            }
        }
    }

    private func opened(_ reader: any ResticReading, _ snapshots: [ResticSnapshot],
                        at location: ResticLocation, password: String) async {
        self.reader = reader
        self.snapshots = snapshots
        self.location = location
        self.password = ""
        settings.resticRepositoryPaths[location.remote] = location.path
        phase = .open
        if let newest = snapshots.first { select(newest) }
        let passwords = services.passwords, remembers = remembersPassword
        await Task.detached {
            if remembers { passwords.save(password, for: location) } else { passwords.delete(for: location) }
        }.value
    }

    /// Stops whatever is loading. Restores go on: they are in Transfers.
    func close() {
        openTask?.cancel()
        listTask?.cancel()
    }

    /// Back to the form, and the saved password is gone from the Keychain.
    func forgetPassword() async {
        guard let location else { return }
        listTask?.cancel()
        let passwords = services.passwords
        await Task.detached { passwords.delete(for: location) }.value
        settings.resticRepositoryPaths[location.remote] = nil
        reader = nil
        snapshots = []
        snapshot = nil
        selection = []
        self.location = nil
        phase = .form
    }

    // MARK: - Browsing

    func select(id: String?) {
        guard let match = snapshots.first(where: { $0.id == id }), match != snapshot else { return }
        select(match)
    }

    private func select(_ snapshot: ResticSnapshot) {
        self.snapshot = snapshot
        // Straight to what was backed up, instead of a chain of folders with
        // one folder in each.
        let start = snapshot.paths.count == 1 ? (snapshot.paths[0] as NSString).deletingLastPathComponent : "/"
        list(start.hasPrefix("/") ? start : "/", fallBackToRoot: true)
    }

    func show(folder: String) { list(folder, fallBackToRoot: false) }

    func reload() { list(folder, fallBackToRoot: false) }

    /// Opens a folder; anything else does nothing.
    func open(path: String) {
        guard case .loaded(let entries) = listing,
              let entry = entries.first(where: { $0.path == path }), entry.kind == .folder else { return }
        show(folder: path)
    }

    private func list(_ folder: String, fallBackToRoot: Bool) {
        guard let reader, let snapshot else { return }
        listTask?.cancel()
        self.folder = folder
        selection = []
        listing = .loading
        listTask = Task {
            do {
                let entries = try await reader.contents(of: folder, in: snapshot.id)
                guard !Task.isCancelled else { return }
                listing = .loaded(Self.sorted(entries))
            } catch {
                guard !Task.isCancelled else { return }
                // A backup of a relative path is stored from the root, while
                // the snapshot names the full path it came from.
                if fallBackToRoot, folder != "/", case ResticError.pathNotFound = error {
                    list("/", fallBackToRoot: false)
                } else {
                    listing = .failed(UserFacingError.text(error))
                }
            }
        }
    }

    /// Folders first, then by name as Finder orders names.
    static func sorted(_ entries: [ResticEntry]) -> [ResticEntry] {
        entries.sorted { a, b in
            if (a.kind == .folder) != (b.kind == .folder) { return a.kind == .folder }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The listed folder and the ones above it, root first: name and path.
    var trail: [(name: String, path: String)] {
        var path = ""
        return folder.split(separator: "/").map { part in
            path += "/\(part)"
            return (String(part), path)
        }
    }

    /// Waits for the running listing. Tests only.
    func waitForListing() async {
        while let task = listTask {
            await task.value
            if task == listTask { return }
        }
    }

    /// Waits for the running open. Tests only.
    func waitForOpen() async { await openTask?.value }

    // MARK: - Restoring

    /// The selected entries' names, in listed order.
    var selectedNames: [String] {
        guard case .loaded(let entries) = listing else { return [] }
        return entries.filter { selection.contains($0.path) }.map(\.name)
    }

    /// Restores the selection into `target` as a transfer. It outlives this
    /// model: closing the window doesn't stop it.
    @discardableResult
    func restore(to target: URL, transfers: TransferStore) -> Task<Void, Never>? {
        let names = selectedNames
        guard let reader, let snapshot, let location, !names.isEmpty else { return nil }
        let destination = Self.destination(for: names, in: target, snapshotTime: snapshot.time)
        let folder = folder, id = UUID()
        let source = names.count == 1 ? (folder as NSString).appendingPathComponent(names[0]) : folder
        let shown = names.count == 1 ? destination.appending(path: names[0]) : destination
        let task = Task {
            let status: TransferStatus
            do {
                _ = try await reader.restore(
                    names: names, from: folder, in: snapshot.id, to: destination, existingFiles: .keep,
                    progress: { progress in
                        Task { @MainActor in transfers.setRestoreProgress(progress.fraction, id: id) }
                    })
                status = .completed
            } catch is CancellationError {
                status = .cancelled
            } catch {
                status = .failed(UserFacingError.text(error))
            }
            await transfers.finishRestore(id: id, status: status)
        }
        transfers.addRestore(id: id, srcFs: location.fs + source, dstFs: MacDownloader.folderPath(shown),
                             cancel: { task.cancel() })
        startedRestore = true
        return task
    }

    /// `target`, or a new folder in it named after the snapshot when it
    /// already has something with one of these names. A restore then never
    /// touches, or silently skips, a file that is there.
    static func destination(for names: [String], in target: URL, snapshotTime: Date,
                            timeZone: TimeZone = .current, fileManager: FileManager = .default) -> URL {
        func exists(_ url: URL) -> Bool { fileManager.fileExists(atPath: url.path(percentEncoded: false)) }
        guard names.contains(where: { exists(target.appending(path: $0)) }) else { return target }
        let base = VersionSupport.downloadName(
            for: String(localized: "Restored", comment: "Name of a folder for restored files, followed by the backup's date and time."),
            savedAt: snapshotTime, timeZone: timeZone)
        var folder = target.appending(path: base)
        var number = 2
        while exists(folder) {
            folder = target.appending(path: "\(base) \(number)")
            number += 1
        }
        return folder
    }
}
