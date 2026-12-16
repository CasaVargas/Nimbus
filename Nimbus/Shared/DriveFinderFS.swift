import Foundation
import RcloneKit

/// The Google Drive fs string Finder uses: in `.copies`, Google Docs, Sheets
/// and Slides as files with fixed names and link-only types as `.webloc` links;
/// in `.links`, every Google document as a `.webloc` link; in both, nothing
/// converted on upload. Built at the single exit of `MemberRouter`'s
/// resolution, on the leaf Drive target (never an alias name: rclone's alias
/// backend ignores parameters given to it).
///
/// Item identifiers never carry these parameters.
enum DriveFinderFS {
    struct Options: Equatable, Sendable {
        /// How Finder presents Google documents on this location: `nil` leaves
        /// the fs untouched (the app's view), `.copies` keeps the user's list
        /// with rclone's defaults and `webloc` appended, and `.links` sets
        /// `export_formats=webloc`. When non-nil, `formats` and
        /// `import_formats` are cleared.
        var documents: GoogleDocumentMode?
        /// Set `use_trash`: deletes go to Drive's trash.
        var forcesTrash: Bool
        /// Set `export_formats` to this one format and `formats` to empty,
        /// instead of the list `documents` builds (`import_formats` still
        /// follows `documents`).
        var exportOnly: String?

        var isEmpty: Bool { documents == nil && !forcesTrash && exportOnly == nil }
    }

    /// The keys `documents` and `exportOnly` set. `use_trash` isn't one of
    /// them: it never reaches the HTTP path that strips these.
    static let injectedKeys: Set<String> = ["export_formats", "formats", "import_formats"]

    /// Export formats Drive offers as a link instead of a file.
    private static let linkFormats: Set<String> = ["webloc", "url", "desktop", "link.html"]
    /// rclone's own defaults (`defaultExportExtensions`), written out so a
    /// link format added after them is only used for types none of them fits.
    private static let defaultFormats = ["docx", "xlsx", "pptx", "svg"]

    /// `leaf` with `options` applied: its own parameters and path kept, the
    /// injected ones set over them.
    static func fs(
        for leaf: RcloneConnectionString,
        entry: CloudCapabilities.Entry?,
        options: Options
    ) -> String {
        applying(options, to: leaf, entry: entry).fs
    }

    /// `fs(for:entry:options:)`, and whether link exports listed here may not
    /// exist under that name on the user's own fs: when a link format was
    /// appended in `.copies`, and always in `.links` (see `DownloadFallback`).
    static func applying(
        _ options: Options,
        to leaf: RcloneConnectionString,
        entry: CloudCapabilities.Entry?
    ) -> (fs: String, appendedLinkFormat: Bool) {
        var added: [String: String] = [:]
        var appendedLinkFormat = false
        let exportFormats: String?
        if let exportOnly = options.exportOnly {
            exportFormats = exportOnly
        } else {
            switch options.documents {
            case nil:
                exportFormats = nil
            case .copies:
                let formats = resolvedExportFormats(for: leaf, entry: entry)
                exportFormats = formats.value
                appendedLinkFormat = formats.appendedLinkFormat
            case .links:
                exportFormats = "webloc"
                appendedLinkFormat = true
            }
        }
        if let exportFormats {
            added["export_formats"] = exportFormats
            // rclone refuses both `formats` and `export_formats`.
            added["formats"] = ""
        }
        if options.documents != nil {
            added["import_formats"] = ""
        }
        if options.forcesTrash {
            added["use_trash"] = "true"
        }
        return (leaf.merging(added).formatted, appendedLinkFormat)
    }

    /// The export formats the user configured, in order: the target's
    /// `export_formats` or `formats` parameter, else the remote's
    /// `export_formats`, else its `formats` (the first non-empty), trimmed,
    /// without leading dots or empty items.
    static func configuredExportFormats(
        for leaf: RcloneConnectionString, entry: CloudCapabilities.Entry?
    ) -> [String] {
        parsedFormats(configuredList(for: leaf, entry: entry))
    }

    /// The first non-empty list, as written.
    private static func configuredList(for leaf: RcloneConnectionString, entry: CloudCapabilities.Entry?) -> String {
        let candidates = [leaf.params["export_formats"], leaf.params["formats"], entry?.exportFormats, entry?.legacyFormats]
        return candidates.compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    private static func parsedFormats(_ configured: String) -> [String] {
        configured.split(separator: ",").compactMap { item -> String? in
            var format = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if format.hasPrefix(".") { format.removeFirst() }
            return format.isEmpty ? nil : format
        }
    }

    /// The user's export formats (the target's `export_formats` or `formats`
    /// parameter, else the remote's `export_formats`, else its `formats`),
    /// kept as they are when they already include a link format; otherwise
    /// followed by rclone's defaults and `webloc`, without duplicates.
    private static func resolvedExportFormats(
        for leaf: RcloneConnectionString, entry: CloudCapabilities.Entry?
    ) -> (value: String, appendedLinkFormat: Bool) {
        let configured = configuredList(for: leaf, entry: entry)
        let formats = parsedFormats(configured)
        guard !formats.contains(where: { linkFormats.contains($0.lowercased()) }) else {
            return (configured, false)
        }
        var seen: Set<String> = []
        let value = (formats + defaultFormats + ["webloc"])
            .filter { seen.insert($0.lowercased()).inserted }
            .joined(separator: ",")
        return (value, true)
    }

    /// `fs` without the injected keys; unchanged when it has none of them
    /// or isn't an fs rclone would parse.
    static func stripInjectedKeys(_ fs: String) -> String {
        guard let parsed = try? RcloneConnectionString(parsing: fs) else { return fs }
        let stripped = parsed.removing(keys: injectedKeys)
        return stripped == parsed ? fs : stripped.formatted
    }
}

/// Whether the HTTP download (`rc-serve`) can read an item, and from which fs.
/// `rc-serve` refuses connection-string remotes and any parameters, so only
/// the staged `copyFile` reads through Finder's override fs.
enum DownloadFallback {
    enum Decision: Equatable, Sendable {
        /// Download from this fs: Finder's with Nimbus's injected keys removed.
        case download(String)
        /// Neither the override fs nor the user's own can serve it.
        case refuse
    }

    /// - `isLinkExport`: the item is a service document whose MIME type is a
    ///   link export (`application/x-link-*`).
    /// - `appendedLinkFormat`: link exports listed here may not exist under
    ///   that name on the user's own fs (an appended link format in `.copies`;
    ///   always in `.links`). The user's fs, which is all the fallback has,
    ///   may then not list the item under that name, and a 404 would reach
    ///   Finder as `.noSuchItem`.
    ///
    /// Everything else Finder lists keeps its name and bytes on the stripped
    /// fs (`DriveFinderFS` orders the `.copies` override as the user's list,
    /// rclone's defaults, `webloc`; in `.links`, link exports always use the
    /// staged `copyFile` path and never fall back to HTTP).
    static func decision(fs: String, isLinkExport: Bool, appendedLinkFormat: Bool) -> Decision {
        let stripped = DriveFinderFS.stripInjectedKeys(fs)
        if let parsed = try? RcloneConnectionString(parsing: stripped) {
            let isOnTheFlyRemote = parsed.onTheFlyBackend.map { $0 != "local" } ?? false
            if !parsed.params.isEmpty || isOnTheFlyRemote { return .refuse }
        }
        if isLinkExport && appendedLinkFormat { return .refuse }
        return .download(stripped)
    }
}
