import Testing
@testable import Nimbus

@MainActor
struct RemoteNameRulesImportTests {
    @Test func namesThatWouldReplaceACloudAreProblems() {
        let problems = { RemoteNameRules.importProblems($0, existingNames: ["gdrive"]) }
        #expect(problems(["gdrive": "gdrive"]).keys.sorted() == ["gdrive"])
        #expect(problems(["gdrive": "GDrive"]).count == 1)
        #expect(problems(["gdrive": "gdrive 2", "photos": "photos"]).isEmpty)
    }

    @Test func twoCloudsWithTheSameTargetAreProblems() {
        let problems = RemoteNameRules.importProblems(["a": "same", "b": "Same"], existingNames: [])
        #expect(problems.keys.sorted() == ["a", "b"])
    }

    @Test func namesRcloneRefusesAreProblems() {
        #expect(RemoteNameRules.importProblems(["a": "no:colon"], existingNames: []).count == 1)
    }
}
