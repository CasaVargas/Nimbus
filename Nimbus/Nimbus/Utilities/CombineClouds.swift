import Foundation
import RcloneKit

/// Pure rules for the Combine Clouds sheet: which clouds can be members, when
/// an existing combine is editable in the sheet, folder-name and subfolder
/// validation, default folder names, target normalisation, and the one-save
/// rule preventing a folder name from changing targets in place.
enum CombineClouds {
    static let maxFolderNameUTF8Bytes = 255

    /// A member parsed from an existing editable combine. `rawTarget` keeps the
    /// original `upstreams` target verbatim so an unchanged member is written
    /// back exactly as read.
    struct Member: Equatable, Sendable {
        let folder: String
        let cloud: String
        let subfolder: String
        let rawTarget: String
        let isMissing: Bool
    }

    /// Baseline entry for the one-save rule: the saved folder name and the
    /// target it pointed to before this edit.
    struct SavedEntry: Equatable, Sendable {
        let folder: String
        let target: String
    }

    // MARK: - Eligibility

    /// Configured remotes that can be picked as combine members: everything
    /// that isn't a combine, union, or wrapper leading to one, minus the
    /// combine being edited.
    static func allowedMembers(in remotes: [Remote], excluding: String? = nil) -> [Remote] {
        remotes.filter { remote in
            remote.name != excluding && !CloudTopology.reachesMultiUpstream(remote, in: remotes)
        }
    }

    /// Members of `remote` when it can be edited in the Combine Clouds sheet,
    /// or nil when it should open `EditRemoteSheet` instead:
    /// - `type == "combine"`, non-empty `upstreams`, and `parse` kept every token;
    /// - every target is a plain `<cloud>:` or `<cloud>:<subfolder>` (no inline
    ///   options, not on-the-fly, not a local path) whose cloud is allowed or no
    ///   longer configured (shown as a missing cloud);
    /// - every folder name passes the sheet's rules (including case-insensitive
    ///   uniqueness) and no subfolder contains a line break.
    static func editableMembers(of remote: Remote, in remotes: [Remote]) -> [Member]? {
        guard remote.type == "combine",
              let raw = remote.config["upstreams"], !raw.isEmpty else {
            return nil
        }
        let tokens = CombineUpstreams.splitSpaceSepList(raw)
        let upstreams = CombineUpstreams.parse(raw)
        guard !upstreams.isEmpty, tokens.count == upstreams.count else {
            return nil
        }

        let configured = Set(remotes.map(\.name))
        let allowed = Set(allowedMembers(in: remotes, excluding: remote.name).map(\.name))
        var seenLowercased: Set<String> = []
        var members: [Member] = []

        for upstream in upstreams {
            // Untrimmed or otherwise invalid folder names can't round-trip unchanged.
            guard upstream.folder == trimmedFolderName(upstream.folder),
                  folderNameProblem(upstream.folder, otherNames: seenLowercased) == nil else {
                return nil
            }
            seenLowercased.insert(upstream.folder.lowercased())

            guard let cloud = CloudTopology.plainRemoteName(ofTarget: upstream.target),
                  let colon = upstream.target.firstIndex(of: ":") else {
                return nil
            }
            let subfolder = String(upstream.target[upstream.target.index(after: colon)...])
            guard subfolderProblem(subfolder) == nil else { return nil }

            let isMissing: Bool
            if configured.contains(cloud) {
                guard allowed.contains(cloud) else { return nil }
                isMissing = false
            } else {
                isMissing = true
            }

            members.append(Member(
                folder: upstream.folder,
                cloud: cloud,
                subfolder: subfolder,
                rawTarget: upstream.target,
                isMissing: isMissing
            ))
        }

        return members
    }

    // MARK: - Targets and subfolders

    /// Removes trailing `/` from `subfolder`, keeping a bare `"/"` intact and
    /// preserving any leading `/` (for SFTP, FTP, and local remotes, `/`,
    /// `/srv/data`, and `srv/data` are distinct).
    static func normalizedSubfolder(_ subfolder: String) -> String {
        var value = subfolder
        while value.count > 1, value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    /// Builds an rclone target string (`"<cloud>:<subfolder>"`) with trailing
    /// `/` removed (except a bare `/`) and any leading `/` preserved.
    static func target(cloud: String, subfolder: String) -> String {
        "\(cloud):\(normalizedSubfolder(subfolder))"
    }

    /// Normalises a target for equality comparison (strips any trailing `/`
    /// after `:`, except a bare `/`).
    static func normalizedTarget(_ target: String) -> String {
        guard let colon = target.firstIndex(of: ":") else { return target }
        let prefix = target[...colon]
        let path = String(target[target.index(after: colon)...])
        return "\(prefix)\(normalizedSubfolder(path))"
    }

    /// Validation problem for a typed subfolder path, or nil when valid.
    static func subfolderProblem(_ subfolder: String) -> String? {
        if containsLineBreak(subfolder) {
            return String(localized: "Subfolder can't contain a line break.", comment: "Problem under a path field: the folder inside a cloud that a combine shows.")
        }
        return nil
    }

    // MARK: - Folder names

    static func trimmedFolderName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespaces)
    }

    /// Validation problem for a member folder name, or nil when valid.
    /// `otherNames` is the set of other rows' trimmed folder names (checked
    /// ignoring case).
    static func folderNameProblem(_ raw: String, otherNames: Set<String> = []) -> String? {
        if containsLineBreak(raw) {
            return String(localized: "Folder name can't contain a line break.", comment: "Problem under the folder name of a cloud in a combine.")
        }
        let trimmed = trimmedFolderName(raw)
        if trimmed.isEmpty {
            return String(localized: "Enter a folder name.", comment: "Problem under the folder name of a cloud in a combine, when it is empty.")
        }
        if trimmed.utf8.count > maxFolderNameUTF8Bytes {
            return String(localized: "Folder name is too long.", comment: "Problem under the folder name of a cloud in a combine.")
        }
        if trimmed.hasPrefix(".") {
            return String(localized: "Folder name can't start with a period.", comment: "Problem under the folder name of a cloud in a combine. A period is the character . at the start of the name.")
        }
        if trimmed.unicodeScalars.contains(where: isDisallowedFolderScalar) {
            return String(localized: #"Folder name can't contain /, =, :, " or `."#, comment: "Problem under the folder name of a cloud in a combine. Keep the characters / = : \" ` as they are; the last one is a backtick, followed by the full stop of the sentence.")
        }
        let lower = trimmed.lowercased()
        if otherNames.contains(where: { $0.lowercased() == lower }) {
            return String(localized: "Another cloud already uses that folder name.", comment: "Problem under the folder name of a cloud in a combine: two clouds in it can't show as folders of the same name.")
        }
        return nil
    }

    /// Default folder name for a cloud pick: the cloud's name at its root and
    /// the subfolder's last component otherwise, with disallowed characters
    /// replaced by spaces, falling back to the cloud's name, and ` 2`, ` 3`…
    /// added when already taken (ignoring case).
    static func defaultFolderName(cloud: String, subfolder: String, taken: Set<String>) -> String {
        let trimmedPath = subfolder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let candidate: String
        if !trimmedPath.isEmpty {
            let last = (trimmedPath as NSString).lastPathComponent
            let cleanedLast = sanitizeFolderBase(last)
            candidate = cleanedLast.isEmpty ? sanitizeFolderBase(cloud) : cleanedLast
        } else {
            candidate = sanitizeFolderBase(cloud)
        }
        // Stays English: the name is written to rclone's config.
        let base = candidate.isEmpty ? "Folder" : candidate
        return uniqueFolderName(base: base, taken: taken)
    }

    // MARK: - One-save rule

    /// Human-readable label for a saved target (`"gdrive:"` -> `"gdrive"`,
    /// `"gdrive:Work/"` -> `"gdrive/Work"`, `"sftp:/srv/data"` -> `"sftp/srv/data"`).
    static func displayTarget(_ target: String) -> String {
        guard let colon = target.firstIndex(of: ":") else { return target }
        let cloud = String(target[..<colon])
        let subfolder = normalizedSubfolder(String(target[target.index(after: colon)...]))
        if subfolder.isEmpty { return cloud }
        if subfolder.hasPrefix("/") { return "\(cloud)\(subfolder)" }
        return "\(cloud)/\(subfolder)"
    }

    /// Enforces the one-save rule: an existing folder name (compared ignoring
    /// case) either keeps its target or goes away; it can't point at a
    /// different target in the same save (blocks re-pointing in place, swaps,
    /// chains, and case-variant names with a new target; allows renames to a
    /// new name, case-only renames of the same target, and removals).
    static func oneSaveProblem(
        folder rawFolder: String,
        target: String,
        savedByLowercasedFolder: [String: SavedEntry]
    ) -> String? {
        let trimmed = trimmedFolderName(rawFolder)
        guard !trimmed.isEmpty,
              let previous = savedByLowercasedFolder[trimmed.lowercased()] else {
            return nil
        }
        guard normalizedTarget(previous.target) != normalizedTarget(target) else {
            return nil
        }
        let oldPlace = displayTarget(previous.target)
        return String(localized: "The folder \"\(previous.folder)\" was used for \(oldPlace) until now. Use a different name, or remove it and save first.", comment: "Problem under the folder name of a cloud in a combine. First: the folder name. Second: the cloud or folder of a cloud it showed before, such as gdrive/Work. It is the cloud's row in the list of the combine; nothing in the cloud is deleted.")
    }

    // MARK: - Helpers

    private static func containsLineBreak(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar == "\r" || scalar == "\n" || CharacterSet.newlines.contains(scalar)
        }
    }

    private static func isDisallowedFolderScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || scalar == "=" || scalar == ":" || scalar == "\"" || scalar == "`"
            || scalar == "\r" || scalar == "\n" || CharacterSet.newlines.contains(scalar)
    }

    private static func sanitizeFolderBase(_ raw: String) -> String {
        let replaced = String(String.UnicodeScalarView(
            raw.unicodeScalars.map { isDisallowedFolderScalar($0) ? " " : $0 }
        ))
        var collapsed = replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while collapsed.hasPrefix(".") {
            collapsed.removeFirst()
            collapsed = collapsed.trimmingCharacters(in: .whitespaces)
        }
        return truncateUTF8(collapsed, maxBytes: maxFolderNameUTF8Bytes)
    }

    private static func uniqueFolderName(base: String, taken: Set<String>) -> String {
        // Stays English: the name is written to rclone's config.
        let safeBase = base.isEmpty ? "Folder" : base
        let takenLower = Set(taken.map { $0.lowercased() })
        if !takenLower.contains(safeBase.lowercased()) { return safeBase }
        var number = 2
        while true {
            let suffix = " \(number)"
            let clipped = truncateUTF8(safeBase, maxBytes: maxFolderNameUTF8Bytes - suffix.utf8.count)
            let candidate = "\(clipped)\(suffix)"
            if !takenLower.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes, maxBytes > 0 else { return text }
        var used = 0
        var end = text.startIndex
        while end < text.endIndex {
            let next = text.index(after: end)
            let bytes = text[end..<next].utf8.count
            if used + bytes > maxBytes { break }
            used += bytes
            end = next
        }
        return String(text[..<end]).trimmingCharacters(in: .whitespaces)
    }
}
