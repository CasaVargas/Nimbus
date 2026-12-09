import Testing
@testable import RcloneKit

@Suite("ExistingFiles")
struct ExistingFilesTests {
    @Test func keepBothKeepsTheExtension() {
        let config = ExistingFiles.config(suffix: "_conflict-1a2b3c4d", ignoreExisting: false)
        #expect(config["Suffix"] as? String == "_conflict-1a2b3c4d")
        #expect(config["SuffixKeepExtension"] as? Bool == true)
        #expect(config.count == 2)
    }

    @Test func skipSendsOnlyIgnoreExisting() {
        let config = ExistingFiles.config(suffix: nil, ignoreExisting: true)
        #expect(config["IgnoreExisting"] as? Bool == true)
        #expect(config.count == 1)
    }

    @Test func replaceSendsNothing() {
        #expect(ExistingFiles.config(suffix: nil, ignoreExisting: false).isEmpty)
    }
}
