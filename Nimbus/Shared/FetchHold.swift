import Foundation

/// Holding back downloads the system starts on its own, such as files inside
/// a folder kept downloaded, while Nimbus holds back background work on an
/// expensive or constrained network (#209). Files the user opens, and items
/// the user just asked to keep downloaded, still download.
///
/// The app publishes the hold through the app group with an end time it
/// renews while holding, so a hold left by an app that quit runs out on its
/// own. Lives in `Shared/` so the app, the extension and the tests share it.
enum FetchHold {
    static let holdKey = "fetchHoldUntil"
    static let requestsKey = "explicitDownloadRequests"
    /// How long a published hold lasts without renewal.
    static let holdLifetime: TimeInterval = 10 * 60
    /// How long a Keep Downloaded request is honoured during a hold: long
    /// enough for the system to fetch a kept folder's files.
    static let requestLifetime: TimeInterval = 30 * 60

    /// Whether `fetchContents` should wait: only for a system request that
    /// no file viewer made, while a hold is current, for an item the user
    /// didn't just ask to keep downloaded.
    static func shouldDefer(
        isSystemRequest: Bool, isFileViewerRequest: Bool, holdUntil: Date?,
        explicitlyRequested: Bool, now: Date
    ) -> Bool {
        guard isSystemRequest, !isFileViewerRequest, !explicitlyRequested,
              let holdUntil, holdUntil > now else { return false }
        return true
    }

    // MARK: The hold

    static func publish(holding: Bool, to defaults: UserDefaults?, now: Date = Date()) {
        if holding {
            defaults?.set(now.addingTimeInterval(holdLifetime), forKey: holdKey)
        } else {
            defaults?.removeObject(forKey: holdKey)
        }
    }

    static func holdUntil(in defaults: UserDefaults?) -> Date? {
        defaults?.object(forKey: holdKey) as? Date
    }

    // MARK: Keep Downloaded requests

    /// Records that the user asked to keep `identifiers` downloaded, so
    /// their fetches (and those of files inside a kept folder) aren't held.
    static func markRequested(_ identifiers: [String], in defaults: UserDefaults?, now: Date = Date()) {
        guard let defaults else { return }
        var requests = current(in: defaults, now: now)
        for identifier in identifiers { requests[identifier] = now }
        defaults.set(requests, forKey: requestsKey)
    }

    /// The root container's identifier: keeping the whole drive downloaded
    /// covers every item in it.
    static let rootIdentifier = "NSFileProviderRootContainerItemIdentifier"

    /// True for an item requested within `requestLifetime`, one inside a
    /// requested folder, or any item once the whole drive was requested.
    static func isRequested(_ identifier: String, in defaults: UserDefaults?, now: Date = Date()) -> Bool {
        current(in: defaults, now: now).keys.contains { requested in
            requested == rootIdentifier || identifier == requested
                || identifier.hasPrefix(requested.hasSuffix("/") ? requested : requested + "/")
        }
    }

    private static func current(in defaults: UserDefaults?, now: Date) -> [String: Date] {
        let stored = defaults?.dictionary(forKey: requestsKey) as? [String: Date] ?? [:]
        return stored.filter { now.timeIntervalSince($0.value) < requestLifetime }
    }
}
