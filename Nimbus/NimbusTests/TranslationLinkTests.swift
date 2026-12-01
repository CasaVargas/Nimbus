import Foundation
import Testing

@testable import Nimbus

@Suite("Translation link")
struct TranslationLinkTests {
    private let form = URL(string: "https://github.com/CasaVargas/Nimbus/issues/new?template=translation.yml")!

    @Test func englishAndNothingGiveNoLink() {
        #expect(TranslationLink.url(preferredLocalizations: ["en"]) == nil)
        #expect(TranslationLink.url(preferredLocalizations: []) == nil)
    }

    @Test func regionalEnglishGivesNoLink() {
        #expect(TranslationLink.url(preferredLocalizations: ["en-GB"]) == nil)
        #expect(TranslationLink.url(preferredLocalizations: ["en_US"]) == nil)
        #expect(TranslationLink.url(preferredLocalizations: ["EN"]) == nil)
    }

    @Test func baseGivesNoLink() {
        #expect(TranslationLink.url(preferredLocalizations: ["Base"]) == nil)
    }

    @Test func otherLanguagesLinkToTheForm() {
        #expect(TranslationLink.url(preferredLocalizations: ["es"]) == form)
        #expect(TranslationLink.url(preferredLocalizations: ["de", "en"]) == form)
        #expect(TranslationLink.url(preferredLocalizations: ["pt-BR"]) == form)
    }

    @Test func theFirstLanguageDecides() {
        #expect(TranslationLink.url(preferredLocalizations: ["en", "de"]) == nil)
    }
}
