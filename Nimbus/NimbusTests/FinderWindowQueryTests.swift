import Testing
import Foundation
@testable import Nimbus

@Suite("FinderWindowQuery")
struct FinderWindowQueryTests {
    private func list(_ strings: [String]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for (index, string) in strings.enumerated() {
            list.insert(NSAppleEventDescriptor(string: string), at: index + 1)
        }
        return list
    }

    @Test func readsTheFolderOfEachWindow() {
        let reply = list(["file:///Users/me/a%20b/", "file:///Users/me/c/"])
        #expect(FinderWindowQuery.urls(in: reply).map(\.path) == ["/Users/me/a b", "/Users/me/c"])
    }

    @Test func readsASingleAnswer() {
        let reply = NSAppleEventDescriptor(string: "file:///Users/me/")
        #expect(FinderWindowQuery.urls(in: reply).map(\.path) == ["/Users/me"])
    }

    @Test func noWindowIsNoFolders() throws {
        #expect(try FinderWindowQuery.folders(afterErrorCode: -1728).isEmpty)
    }

    @Test func refusedAutomationIsReported() {
        #expect(throws: FinderQueryError.notPermitted) { try FinderWindowQuery.folders(afterErrorCode: -1743) }
        #expect(throws: FinderQueryError.failed(-1712)) { try FinderWindowQuery.folders(afterErrorCode: -1712) }
    }

    @Test func skipsWindowsWithoutAFolder() {
        #expect(FinderWindowQuery.urls(in: list(["", "x-finder:search"])).isEmpty)
    }
}
