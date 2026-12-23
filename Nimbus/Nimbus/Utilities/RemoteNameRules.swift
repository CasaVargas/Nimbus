import Foundation

/// rclone's remote-name rules (`fspath.CheckConfigName`), shared by
/// New Encrypted Folder and Combine Clouds.
enum RemoteNameRules {
    /// Letters, digits, `_ . + @ -` and spaces; no leading `-` or space,
    /// no trailing space.
    static func isValidRemoteName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, let last = name.unicodeScalars.last,
              first != "-", first != " ", last != " " else { return false }
        return name.unicodeScalars.allSatisfy(isAllowed)
    }

    static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
            || "_.+@- ".unicodeScalars.contains(scalar)
    }

    /// The validation message for a candidate remote name, or nil when valid.
    static func problem(for raw: String, existingNames: Set<String>, allowEmpty: Bool = false) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return allowEmpty ? nil : String(localized: "Enter a name.", comment: "Problem under a Name field left empty when adding an encrypted folder or a combine.") }
        if let clash = existingName(matching: trimmed, in: existingNames) {
            return clash == trimmed
                ? String(localized: "You already have a cloud with that name.", comment: "Problem under a Name field: one of the person's clouds already has exactly this name.")
                : String(localized: "You already have a cloud called “\(clash)”. Names that differ only in capitals clash in Finder.", comment: "Problem under a Name field. The text is the name of one of the person's clouds, which differs from the new one only in capital letters.")
        }
        if !isValidRemoteName(trimmed) {
            return String(localized: "Use letters, numbers, spaces and _ . + @ - only.", comment: "Problem under a Name field: the only characters a cloud's name may hold. Keep the characters _ . + @ - as they are.")
        }
        return nil
    }

    /// The existing name that `name` would clash with, ignoring case: Finder
    /// locations live on a case-insensitive disk, so "Clouds" and "clouds"
    /// can't both be shown. An exact match wins over a case-only one.
    static func existingName(matching name: String, in existingNames: Set<String>) -> String? {
        if existingNames.contains(name) { return name }
        return existingNames.sorted().first { $0.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    static func isTaken(_ name: String, in existingNames: Set<String>) -> Bool {
        existingName(matching: name, in: existingNames) != nil
    }

    /// Why each chosen cloud can't be imported under its target name, by the
    /// name it has in the file: a cloud here already has that name, two chosen
    /// clouds would get the same one, or rclone doesn't allow it.
    /// `config/create` silently replaces a remote of the same name.
    static func importProblems(_ targets: [String: String], existingNames: Set<String>) -> [String: String] {
        var problems: [String: String] = [:]
        for (name, target) in targets {
            let others = targets.filter { $0.key != name }.values
            if let problem = problem(for: target, existingNames: existingNames) {
                problems[name] = problem
            } else if isTaken(target, in: Set(others)) {
                problems[name] = String(localized: "Another cloud you chose gets this name too.", comment: "Problem next to a cloud in the import list: two of the chosen clouds would be added under the same name.")
            }
        }
        return problems
    }

    /// `"<base>"`, or `"<base> 2"`, `"<base> 3"`, … past names already in
    /// `taken` (compared ignoring case).
    static func uniqueName(base: String, taken: Set<String>) -> String {
        guard isTaken(base, in: taken) else { return base }
        var number = 2
        while isTaken("\(base) \(number)", in: taken) { number += 1 }
        return "\(base) \(number)"
    }
}
