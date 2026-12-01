import Foundation
import Testing

/// The String Catalogs (#210). Strings that live in an Info.plist reach
/// macOS through a catalog entry keyed by their English text, so a name
/// changed in project.yml without its catalog entry would stay untranslated.
@Suite("Localization")
struct LocalizationTests {
    private var app: Bundle { .main }

    private var fileProviderExtension: Bundle? { plugIn("FileProviderExtension.appex") }

    private var shareExtension: Bundle? { plugIn("ShareExtension.appex") }

    private func plugIn(_ name: String) -> Bundle? {
        app.builtInPlugInsURL
            .map { $0.appendingPathComponent(name) }
            .flatMap(Bundle.init(url:))
    }

    /// The English table the catalog compiled into `bundle`.
    private func englishTable(_ name: String, in bundle: Bundle) -> [String: String] {
        guard let url = bundle.url(forResource: name, withExtension: "strings", subdirectory: nil,
                                   localization: "en"),
              let table = NSDictionary(contentsOf: url) as? [String: String]
        else { return [:] }
        return table
    }

    @Test func testsRunInEnglish() {
        #expect(Locale.preferredLanguages.first?.hasPrefix("en") == true)
        #expect(app.preferredLocalizations.first == "en")
    }

    @Test func appNameStaysNimbus() {
        #expect(app.localizedInfoDictionary?["CFBundleDisplayName"] as? String == "Nimbus")
        #expect(englishTable("InfoPlist", in: app)["CFBundleDisplayName"] == "Nimbus")
    }

    @Test func servicesMenuItemHasACatalogEntry() throws {
        let services = try #require(app.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]])
        let titles = services.compactMap { ($0["NSMenuItem"] as? [String: String])?["default"] }
        #expect(!titles.isEmpty)
        let table = englishTable("ServicesMenu", in: app)
        for title in titles {
            #expect(table[title] == title, "\(title) is missing from ServicesMenu.xcstrings")
        }
    }

    @Test func finderActionsAndBadgesHaveCatalogEntries() throws {
        let fileProvider = try #require(fileProviderExtension)
        let info = try #require(fileProvider.object(forInfoDictionaryKey: "NSExtension") as? [String: Any])
        let actions = (info["NSExtensionFileProviderActions"] as? [[String: Any]] ?? [])
            .compactMap { $0["NSExtensionFileProviderActionName"] as? String }
        let badges = (info["NSFileProviderDecorations"] as? [[String: Any]] ?? [])
            .compactMap { $0["Label"] as? String }
        #expect(!actions.isEmpty)
        #expect(!badges.isEmpty)
        let table = englishTable("Localizable", in: fileProvider)
        for name in actions + badges {
            #expect(table[name] == name, "\(name) is missing from FileProviderExtension/Localizable.xcstrings")
        }
    }

    // MARK: Spanish

    // The tests run in English, and `String(localized:locale:)` reads the
    // current language's table, so these read the es.lproj directly.

    /// A language's folder in `bundle` as a bundle, nil if it has none.
    private func language(_ code: String, in bundle: Bundle) -> Bundle? {
        bundle.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    private func table(_ name: String, in language: Bundle) -> [String: String] {
        guard let url = language.url(forResource: name, withExtension: "strings"),
              let table = NSDictionary(contentsOf: url) as? [String: String]
        else { return [:] }
        return table
    }

    @Test func spanishIsInTheAppAndBothExtensions() throws {
        let bundles = [("app", app),
                       ("File Provider", try #require(fileProviderExtension)),
                       ("share extension", try #require(shareExtension))]
        for (name, bundle) in bundles {
            let es = language("es", in: bundle)
            #expect(es != nil, "the \(name) has no es.lproj")
            if let es {
                #expect(!table("Localizable", in: es).isEmpty, "the \(name) has no Spanish Localizable table")
            }
        }
    }

    @Test func spanishFinderActionIsTranslated() throws {
        let fileProvider = try #require(fileProviderExtension)
        let es = try #require(language("es", in: fileProvider), "the File Provider has no es.lproj")
        let value = try #require(table("Localizable", in: es)["Keep Downloaded"],
                                 "Keep Downloaded has no Spanish")
        #expect(!value.isEmpty)
        #expect(value != "Keep Downloaded")
    }

    @Test func spanishAppNameStaysNimbus() throws {
        let es = try #require(language("es", in: app), "the app has no es.lproj")
        // Without an entry macOS falls back to the Info.plist's name.
        let name = table("InfoPlist", in: es)["CFBundleDisplayName"]
        #expect(name == nil || name == "Nimbus")
    }

    @Test func spanishPluralsFollowTheCount() throws {
        let es = try #require(language("es", in: app), "the app has no es.lproj")
        let en = try #require(language("en", in: app), "the app has no en.lproj")
        func copying(_ count: Int, _ bundle: Bundle, _ code: String) -> String {
            String(localized: "Copying \(count) items", bundle: bundle, locale: Locale(identifier: code))
        }
        let spanish = [0, 1, 2].map { copying($0, es, "es") }
        let english = [0, 1, 2].map { copying($0, en, "en") }
        #expect(english == ["Copying 0 items", "Copying 1 item", "Copying 2 items"])
        for (count, text) in zip([0, 1, 2], spanish) {
            #expect(text.contains("\(count)"), "\(text) doesn't say \(count)")
            #expect(!english.contains(text), "\(text) is English")
        }
        // Not only the number: the noun too.
        #expect(spanish[1].replacing("1", with: "2") != spanish[2])
    }
}
