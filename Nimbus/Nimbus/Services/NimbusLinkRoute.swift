import Foundation

extension NimbusLink {
    /// The most `operations/stat` calls one link may cause: any web page can
    /// open a link, so a path with many segments must not walk the cloud.
    static let maxLookups = 32

    /// What the main window is asked to do for this link.
    var route: AppRouter.Route {
        switch action {
        case .show: .show(self)
        case .export: .export(self)
        }
    }

    /// Where the browser should go for this link, or nil when the remote isn't
    /// configured. Walks from the path toward the root until `isDirectory`
    /// finds something (true for a folder, false for a file, nil when there is
    /// none): a folder opens and a file is selected in its folder, so a
    /// missing item shows the nearest folder above it, or the cloud's root
    /// when none of the path exists. Without the daemon (the lookup throws)
    /// it guesses that the link's own parent folder holds the item.
    func resolve(
        knownRemotes: Set<String>,
        isDirectory: @Sendable (String) async throws -> Bool?
    ) async -> AppRouter.Route? {
        guard knownRemotes.contains(remote) else { return nil }
        var current = path
        for _ in 0..<Self.maxLookups {
            guard !current.isEmpty else { break }
            do {
                if let isFolder = try await isDirectory(current) {
                    return isFolder ? .browse(cloud: remote, path: current) : selecting(current)
                }
            } catch {
                return selecting(path)
            }
            current = Self.parent(of: current)
        }
        return .browse(cloud: remote, path: "")
    }

    /// The browser at `item`'s folder, with `item` selected.
    private func selecting(_ item: String) -> AppRouter.Route {
        .browse(cloud: remote, path: Self.parent(of: item), select: Self.name(of: item))
    }

    private static func parent(of path: String) -> String {
        path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    }

    private static func name(of path: String) -> String {
        path.lastIndex(of: "/").map { String(path[path.index(after: $0)...]) } ?? path
    }
}
