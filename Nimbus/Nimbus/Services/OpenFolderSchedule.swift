import Foundation

/// A Nimbus folder shown in a Finder window: the cloud (domain store key)
/// and the folder's item identifier.
struct OpenFolder: Hashable, Sendable {
    let remote: String
    let container: String
}

/// When to ask the extension to list the open folders again: at once when a
/// folder newly appears, then every `repeatInterval` while it stays open.
struct OpenFolderSchedule {
    static let repeatInterval: TimeInterval = 20

    struct Request: Equatable, Sendable {
        let remote: String
        let containers: [String]
        /// At least one of them wasn't open before.
        let isNew: Bool
    }

    private var requested: [OpenFolder: Date] = [:]

    /// The requests due now, one per cloud, each naming all of that cloud's
    /// open folders: a request replaces an unread one.
    mutating func requests(for open: Set<OpenFolder>, now: Date) -> [Request] {
        requested = requested.filter { open.contains($0.key) }
        var requests: [Request] = []
        for (remote, folders) in Dictionary(grouping: open, by: \.remote).sorted(by: { $0.key < $1.key }) {
            let isNew = folders.contains { requested[$0] == nil }
            let isDue = folders.contains { folder in
                requested[folder].map { now.timeIntervalSince($0) >= Self.repeatInterval } ?? true
            }
            guard isDue else { continue }
            for folder in folders { requested[folder] = now }
            requests.append(Request(remote: remote, containers: folders.map(\.container).sorted(), isNew: isNew))
        }
        return requests
    }
}
