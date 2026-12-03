import Foundation
import Testing
@testable import Nimbus

@Suite("MaterializedLookup")
struct MaterializedLookupTests {
    typealias Entry = MaterializedLookup.Entry
    let combined = FinderLocation.Mode.combined(members: ["gdrive", "s3"])

    @Test func separateMatchesByFileNameAsBefore() {
        let entries = [Entry(identifier: "gdrive:a/notes.txt", filename: "notes.txt")]
        #expect(MaterializedLookup.isMaterialized(remote: "gdrive", path: "a/notes.txt", entries: entries, mode: .separate))
        // The old approximation stays: same name elsewhere in the cloud.
        #expect(MaterializedLookup.isMaterialized(remote: "gdrive", path: "b/notes.txt", entries: entries, mode: .separate))
        #expect(!MaterializedLookup.isMaterialized(remote: "gdrive", path: "a/other.txt", entries: entries, mode: .separate))
    }

    @Test func separateCountsEveryEntryOfTheDomain() {
        #expect(MaterializedLookup.belongs("anything", to: "gdrive", domain: "gdrive"))
    }

    @Test func membersWithTheSameFileNameDontCollide() {
        let entries = [Entry(identifier: "#clouds:gdrive/notes.txt", filename: "notes.txt")]
        #expect(MaterializedLookup.isMaterialized(remote: "gdrive", path: "notes.txt", entries: entries, mode: combined))
        #expect(!MaterializedLookup.isMaterialized(remote: "s3", path: "notes.txt", entries: entries, mode: combined))
    }

    @Test func belongsChecksTheMemberFolder() {
        #expect(MaterializedLookup.belongs("#clouds:gdrive/a", to: "gdrive", domain: "#clouds"))
        #expect(MaterializedLookup.belongs("#clouds:gdrive", to: "gdrive", domain: "#clouds"))
        #expect(!MaterializedLookup.belongs("#clouds:g/a", to: "gdrive", domain: "#clouds"))
        #expect(!MaterializedLookup.belongs(PinPolicy.rootKey, to: "gdrive", domain: "#clouds"))
    }
}
