import Foundation
import RcloneKit

/// The order of the clouds in the sidebar, Home and the menu bar.
///
/// rclone lists clouds in the order of its config file, which is the order
/// they were added in. Nimbus shows them A to Z instead, until the person
/// drags them into an order of their own; that order is kept here by name.
/// A cloud the saved order doesn't name (added later) follows, A to Z.
struct CloudOrder {
    static let defaultsKey = "cloudOrder"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Cloud names in the order the person dragged them into; empty until
    /// they first move one.
    var names: [String] {
        defaults.stringArray(forKey: Self.defaultsKey) ?? []
    }

    func save(_ names: [String]) {
        defaults.set(names, forKey: Self.defaultsKey)
    }

    /// `remotes` in the saved order, then the clouds it doesn't name, A to Z.
    /// Names of clouds that no longer exist are skipped.
    static func sorted(_ remotes: [Remote], by names: [String]) -> [Remote] {
        var position: [String: Int] = [:]
        for (index, name) in names.enumerated() where position[name] == nil {
            position[name] = index
        }
        return remotes.sorted { a, b in
            switch (position[a.name], position[b.name]) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}
