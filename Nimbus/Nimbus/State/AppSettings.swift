import SwiftUI

enum Appearance: String, CaseIterable {
    case light, dark, system
}

/// App-wide preferences persisted to `UserDefaults.standard`.
///
/// Every persisted property is a *stored* `var` with a `didSet` that writes
/// through to `defaults`, initialized from `defaults` in `init`. This is
/// deliberate: the `@Observable` macro only instruments stored properties, so a
/// computed property backed by `@ObservationIgnored` `defaults` would read and
/// write correctly but emit **no** change notification — any SwiftUI view
/// observing it (or a `$settings.foo` binding) would silently fail to update.
/// (Property observers don't fire during `init`, so the initial reads below
/// don't redundantly write back.)
@Observable
final class AppSettings {
    @ObservationIgnored
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "system") ?? .system
        onboardingComplete = defaults.bool(forKey: "onboardingComplete")
        rclonePort = defaults.object(forKey: "rclonePort") as? Int ?? 5572
        rcloneBinaryPath = defaults.string(forKey: "rcloneBinaryPath") ?? Self.defaultRclonePath
        bandwidthLimit = defaults.string(forKey: "bandwidthLimit") ?? ""
        concurrentTransfers = defaults.object(forKey: "concurrentTransfers") as? Int ?? 4
        sidebarCollapsed = defaults.bool(forKey: "sidebarCollapsed")
        inspectorVisible = defaults.bool(forKey: "inspectorVisible")
        browserViewMode = ViewMode(rawValue: defaults.string(forKey: "browserViewMode") ?? "") ?? .list
        browserSortField = SortField(rawValue: defaults.string(forKey: "browserSortField") ?? "") ?? .name
        browserSortAscending = defaults.object(forKey: "browserSortAscending") as? Bool ?? true
        disabledFileProviderDomains = Set(defaults.stringArray(forKey: "disabledFileProviderDomains") ?? [])
        addNewRemotesToFinder = defaults.object(forKey: "addNewRemotesToFinder") as? Bool ?? true
        newMountAccess = MountAccessDefault(rawValue: defaults.string(forKey: "newMountAccess") ?? "") ?? .readWrite
        newMountAutoMount = defaults.bool(forKey: "newMountAutoMount")
        lastSendRemote = defaults.string(forKey: "lastSendRemote")
        lastSendPath = defaults.string(forKey: "lastSendPath")
        defaultConflictPolicy = ConflictPolicy(rawValue: defaults.string(forKey: "defaultConflictPolicy") ?? "") ?? .rename
        transferNotificationMode = TransferNotificationMode(rawValue: defaults.string(forKey: "transferNotificationMode") ?? "") ?? .failuresOnly
        transferHistoryRetention = TransferHistoryRetention(rawValue: defaults.string(forKey: "transferHistoryRetention") ?? "") ?? .sevenDays
        dismissedSuggestions = Set(defaults.stringArray(forKey: "dismissedSuggestions") ?? [])
        showsDockIcon = defaults.object(forKey: DockPolicy.settingKey) as? Bool ?? true
        idleDisconnect = IdleDisconnect(rawValue: defaults.integer(forKey: "idleDisconnectMinutes")) ?? .never
        opensAppFromFinder = defaults.object(forKey: "opensAppFromFinder") as? Bool ?? true
        refreshesOpenFinderFolders = defaults.bool(forKey: "refreshesOpenFinderFolders")
        holdsBackgroundWorkOnMeteredNetworks = defaults.object(forKey: "holdsBackgroundWorkOnMeteredNetworks") as? Bool ?? true
        externalStoragePath = defaults.string(forKey: ExternalStorage.settingKey) ?? ""
        resticRepositoryPaths = defaults.dictionary(forKey: "resticRepositoryPaths") as? [String: String] ?? [:]
        autoFreeRules = defaults.data(forKey: "autoFreeRules")
            .flatMap { try? JSONDecoder().decode([String: AutoFreeRule].self, from: $0) } ?? [:]
    }

    /// Rules for freeing downloaded files on their own, by remote name
    /// (#207). A remote without a rule, or with both parts off, frees nothing.
    var autoFreeRules: [String: AutoFreeRule] {
        didSet { defaults.set(try? JSONEncoder().encode(autoFreeRules), forKey: "autoFreeRules") }
    }

    /// The restic repository folder last opened on each cloud, by remote name.
    var resticRepositoryPaths: [String: String] {
        didSet { defaults.set(resticRepositoryPaths, forKey: "resticRepositoryPaths") }
    }

    /// Off: Nimbus lives in the menu bar only (`DockPolicy`).
    var showsDockIcon: Bool {
        didSet { defaults.set(showsDockIcon, forKey: DockPolicy.settingKey) }
    }

    /// How long the rclone engine may sit unused before it stops (`IdleDisconnectController`).
    var idleDisconnect: IdleDisconnect {
        didSet { defaults.set(idleDisconnect.rawValue, forKey: "idleDisconnectMinutes") }
    }

    /// Whether the File Provider extension opens Nimbus (hidden) when a
    /// drive is used in Finder while Nimbus isn't running (`NimbusWake`).
    var opensAppFromFinder: Bool {
        didSet { defaults.set(opensAppFromFinder, forKey: "opensAppFromFinder") }
    }

    /// Folders open in Finder are listed again while they're shown
    /// (`OpenFolderRefresher`). Off until chosen: macOS asks to let Nimbus
    /// control Finder.
    var refreshesOpenFinderFolders: Bool {
        didSet { defaults.set(refreshesOpenFinderFolders, forKey: "refreshesOpenFinderFolders") }
    }

    /// Scheduled backups wait on an iPhone hotspot or in Low Data Mode
    /// (`BackgroundWorkHold`).
    var holdsBackgroundWorkOnMeteredNetworks: Bool {
        didSet { defaults.set(holdsBackgroundWorkOnMeteredNetworks, forKey: "holdsBackgroundWorkOnMeteredNetworks") }
    }

    /// The drive that holds Finder drives added from now on (`ExternalStorage`).
    /// Empty: this Mac.
    var externalStoragePath: String {
        didSet { defaults.set(externalStoragePath, forKey: ExternalStorage.settingKey) }
    }

    /// Home suggestions the user closed (`CloudSummary.Suggestion.id`).
    var dismissedSuggestions: Set<String> {
        didSet { defaults.set(Array(dismissedSuggestions).sorted(), forKey: "dismissedSuggestions") }
    }

    var rclonePort: Int {
        didSet { defaults.set(rclonePort, forKey: "rclonePort") }
    }

    var rcloneBinaryPath: String {
        didSet { defaults.set(rcloneBinaryPath, forKey: "rcloneBinaryPath") }
    }

    /// Whether the Files tab shows its trailing inspector.
    var inspectorVisible: Bool {
        didSet { defaults.set(inspectorVisible, forKey: "inspectorVisible") }
    }

    // MARK: Browser view options
    // One choice for every cloud and window, like the Finder's default view options.

    /// List, grid or gallery.
    var browserViewMode: ViewMode {
        didSet { defaults.set(browserViewMode.rawValue, forKey: "browserViewMode") }
    }

    /// What the browser sorts by.
    var browserSortField: SortField {
        didSet { defaults.set(browserSortField.rawValue, forKey: "browserSortField") }
    }

    /// The sort direction.
    var browserSortAscending: Bool {
        didSet { defaults.set(browserSortAscending, forKey: "browserSortAscending") }
    }

    private static let defaultRclonePath: String = locateRclone() ?? "/usr/local/bin/rclone"

    /// The first executable rclone in the usual places: Homebrew, the
    /// system, then a copy Nimbus downloaded. Nil when there is none.
    static func locateRclone(isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> String? {
        let candidates = [
            "/opt/homebrew/bin/rclone",
            "/usr/local/bin/rclone",
            "/usr/bin/rclone",
            // Last: a copy Nimbus downloaded for someone without Homebrew.
            RcloneInstaller.managedBinaryPath,
        ]
        return candidates.first(where: isExecutable)
    }

    /// The restic to run: Homebrew's, one installed by hand, or MacPorts'.
    static func locateRestic(isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> String? {
        ["/opt/homebrew/bin/restic", "/usr/local/bin/restic", "/opt/local/bin/restic"].first(where: isExecutable)
    }

    var bandwidthLimit: String {
        didSet { defaults.set(bandwidthLimit, forKey: "bandwidthLimit") }
    }

    var concurrentTransfers: Int {
        didSet { defaults.set(concurrentTransfers, forKey: "concurrentTransfers") }
    }

    var onboardingComplete: Bool {
        didSet { defaults.set(onboardingComplete, forKey: "onboardingComplete") }
    }

    var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance") }
    }

    var sidebarCollapsed: Bool {
        didSet { defaults.set(sidebarCollapsed, forKey: "sidebarCollapsed") }
    }

    /// Remotes whose File Provider domain the user explicitly turned off.
    /// The launch-time domain sync registers a domain for every rclone
    /// remote EXCEPT these — without this set, toggling a domain off in
    /// Mounts would silently come back on next launch.
    var disabledFileProviderDomains: Set<String> {
        didSet {
            defaults.set(Array(disabledFileProviderDomains).sorted(), forKey: "disabledFileProviderDomains")
        }
    }

    var addNewRemotesToFinder: Bool {
        didSet { defaults.set(addNewRemotesToFinder, forKey: "addNewRemotesToFinder") }
    }

    var newMountAccess: MountAccessDefault {
        didSet { defaults.set(newMountAccess.rawValue, forKey: "newMountAccess") }
    }

    var newMountAutoMount: Bool {
        didSet { defaults.set(newMountAutoMount, forKey: "newMountAutoMount") }
    }

    /// Where Send to Nimbus last put files, offered again next time.
    var lastSendRemote: String? {
        didSet { defaults.set(lastSendRemote, forKey: "lastSendRemote") }
    }

    var lastSendPath: String? {
        didSet { defaults.set(lastSendPath, forKey: "lastSendPath") }
    }

    var defaultConflictPolicy: ConflictPolicy {
        didSet { defaults.set(defaultConflictPolicy.rawValue, forKey: "defaultConflictPolicy") }
    }

    var transferNotificationMode: TransferNotificationMode {
        didSet { defaults.set(transferNotificationMode.rawValue, forKey: "transferNotificationMode") }
    }

    var transferHistoryRetention: TransferHistoryRetention {
        didSet { defaults.set(transferHistoryRetention.rawValue, forKey: "transferHistoryRetention") }
    }

    var colorScheme: ColorScheme? {
        switch appearance {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}
