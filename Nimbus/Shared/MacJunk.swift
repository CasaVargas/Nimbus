import Foundation

/// Files Finder leaves in folders that only mean something on the Mac that
/// made them (#236). A Finder drive never uploads or lists them.
///
/// A fixed list on purpose: `.Spotlight-V100`, `.Trashes` and the like exist
/// only at the root of a volume, which a File Provider domain isn't.
/// Backups has its own editable patterns (`BackupJob.macJunkExcludes`).
///
/// Lives in `Shared/` so the extension and the tests share it.
enum MacJunk {
    /// True for `.DS_Store`, `.localized` and AppleDouble (`._name`) files.
    static func isJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name == ".localized" || (name.hasPrefix("._") && name.count > 2)
    }
}
