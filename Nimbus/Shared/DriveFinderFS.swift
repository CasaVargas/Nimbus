import Foundation
import RcloneKit

/// The Google Drive fs string Finder uses: Google Docs, Sheets and Slides as
/// files with fixed names, the types with no file export as `.webloc` links,
/// and nothing converted on upload. Built at the single exit of
/// `MemberRouter`'s resolution, on the leaf Drive target (never an alias
/// name: rclone's alias backend ignores parameters given to it).
///
/// Item identifiers never carry these parameters.
enum DriveFinderFS {
    struct Options: Equatable, Sendable {
        /// Set `export_formats` to the user's list with link formats added,
        /// and `formats` and `import_formats` to empty.
        var overrides: Bool
        /// Set `use_trash`: deletes go to Drive's trash.
        var forcesTrash: Bool
        /// Set `export_formats` to this one format and `formats` to empty,
        /// instead of the list `overrides` builds (`import_formats` still
        /// follows `overrides`).
        var exportOnly: String?

        var isEmpty: Bool { !overrides && !forcesTrash && exportOnly == nil }
    }

    /// The keys `overrides` and `exportOnly` set. `use_trash` isn't one of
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

    /// `fs(for:entry:options:)`, and whether the export formats it carries
    /// gained a link format the user's own fs lacks. Without it a link export
    /// exists only because of the override (see `DownloadFallback`).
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
        } else if options.overrides {
            let formats = resolvedExportFormats(for: leaf, entry: entry)
            exportFormats = formats.value
            appendedLinkFormat = formats.appendedLinkFormat
        } else {
            exportFormats = nil
        }
        if let exportFormats {
            added["export_formats"] = exportFormats
            // rclone refuses both `formats` and `export_formats`.
            added["formats"] = ""
        }
        if options.overrides {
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
    /// - `appendedLinkFormat`: `DriveFinderFS` added a link format to the
    ///   leaf's own list. The user's fs, which is all the fallback has, then
    ///   doesn't list the item, and a 404 would reach Finder as `.noSuchItem`.
    ///
    /// Everything else main lists keeps its name and bytes on the stripped fs
    /// (`DriveFinderFS` orders the override as the user's list, rclone's
    /// defaults, `webloc`).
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
