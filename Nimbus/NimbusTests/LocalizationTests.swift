import Foundation
import Testing

/// The String Catalogs (#210). Strings that live in an Info.plist reach
/// macOS through a catalog entry keyed by their English text, so a name
/// changed in project.yml without its catalog entry would stay untranslated.
@Suite("Localization")
struct LocalizationTests {
    private var app: Bundle { .main }

    private var fileProviderExtension: Bundle? {
        app.builtInPlugInsURL
            .map { $0.appendingPathComponent("FileProviderExtension.appex") }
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
}
