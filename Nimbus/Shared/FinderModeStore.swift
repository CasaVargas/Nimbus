import Foundation

/// The saved Finder mode and the one location's members (#244), in the app
/// group's defaults so the app and the File Provider extension agree.
/// Written by the app only: by the switch (`FinderModeSwitch`) and after each
/// membership plan.
struct FinderModeStore {
    static let combineKey = "fpCombineLocations"
    static let membersKey = "fpOneLocationMembers"
    static let pendingStaleKey = "fpOneLocationPendingStale"

    let defaults: UserDefaults?

    /// The app group's, or nil when the group isn't available (unsigned test
    /// builds): then the mode is always one location per cloud.
    static var shared: FinderModeStore { FinderModeStore(defaults: AppGroup.defaults) }

    var combine: Bool {
        get { defaults?.bool(forKey: Self.combineKey) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Self.combineKey) }
    }

    /// The saved members, nil when they were never saved or can't be read:
    /// the extension must tell that from saved and empty (every cloud kept
    /// out of Finder).
    var savedMembers: [String]? {
        defaults?.stringArray(forKey: Self.membersKey)
    }

    var members: [String] {
        get { savedMembers ?? [] }
        nonmutating set { defaults?.set(newValue, forKey: Self.membersKey) }
    }

    var pendingStale: [String: Date] {
        get { defaults?.dictionary(forKey: Self.pendingStaleKey) as? [String: Date] ?? [:] }
        nonmutating set { defaults?.set(newValue, forKey: Self.pendingStaleKey) }
    }

    var mode: FinderLocation.Mode {
        combine ? .combined(members: Set(members)) : .separate
    }
}
