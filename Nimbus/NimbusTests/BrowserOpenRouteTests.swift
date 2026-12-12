import Foundation
import Testing
@testable import Nimbus

struct BrowserOpenRouteTests {
    private let web = URL(string: "https://docs.google.com/document/d/1AbC/edit")!

    private func route(isServiceDocument: Bool = false, webURL: URL? = nil, isInFinder: Bool) -> BrowserOpenRoute {
        .route(isServiceDocument: isServiceDocument, webURL: webURL, isInFinder: isInFinder)
    }

    @Test(arguments: [true, false])
    func aGoogleDocumentOpensOnTheWeb(isInFinder: Bool) {
        #expect(route(isServiceDocument: true, webURL: web, isInFinder: isInFinder) == .web(web))
    }

    @Test(arguments: [true, false])
    func otherServiceDocumentsAreCopiedWhateverFinderShows(isInFinder: Bool) {
        #expect(route(isServiceDocument: true, isInFinder: isInFinder) == .copy)
    }

    @Test func aPlainFileOpensFromFinderOnlyWhenTheCloudIsThere() {
        #expect(route(isInFinder: true) == .finder)
        #expect(route(isInFinder: false) == .copy)
    }
}
