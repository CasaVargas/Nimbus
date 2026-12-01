import Foundation

/// File names listed on one line, joined as the language joins them.
enum NameList {
    /// Every name: "a.pdf, b.png, c.txt".
    static func complete(_ names: [String], locale: Locale = .autoupdatingCurrent) -> String {
        // en_CA and en_IN add an "and"; English is the same for everyone.
        let isEnglish = locale.language.languageCode == .english
        return names.formatted(
            .list(type: .and, width: .narrow).locale(isEnglish ? Locale(identifier: "en_US") : locale))
    }

    /// The first few of more names. No "and" before the last, because it
    /// isn't the last.
    static func cutShort(_ names: some Sequence<String>, joining: (String, String) -> String = join) -> String {
        var rest = Array(names)[...]
        guard let first = rest.popFirst() else { return "" }
        return rest.reduce(first, joining)
    }

    static func join(_ names: String, _ next: String) -> String {
        String(localized: "Joined file names", defaultValue: "\(names), \(next)",
               comment: "Joins file names in a list that goes on, such as a.pdf, b.png, c.txt and 4 more. First: the names so far. Second: the next name. Not the last one, so no word for and.")
    }
}
