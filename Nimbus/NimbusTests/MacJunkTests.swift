import Testing

@testable import Nimbus

/// #236: Mac junk is never uploaded to or listed in a Finder drive.
@Suite("Mac junk")
struct MacJunkTests {
    @Test(arguments: [".DS_Store", ".localized", "._report.pdf", "._x"])
    func junk(_ name: String) {
        #expect(MacJunk.isJunk(name))
    }

    @Test(arguments: ["report.txt", "DS_Store", "DS_Store.md", ".DS_Store.bak", ".ds_store", "._", ".gitignore",
                      "a._b", ".localized.txt"])
    func notJunk(_ name: String) {
        #expect(!MacJunk.isJunk(name))
    }
}
