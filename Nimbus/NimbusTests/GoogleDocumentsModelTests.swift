import Foundation
import Testing
@testable import Nimbus

@MainActor
@Suite("Google documents menu")
final class GoogleDocumentsModelTests {
    private var modes: [String: GoogleDocumentMode] = ["gdrive": .copies]
    private var outcomes: [GoogleDocumentSwitch.Outcome] = []
    private var changes: [GoogleDocumentsModel.Change] = []

    private func makeModel() -> GoogleDocumentsModel {
        GoogleDocumentsModel(mode: { self.modes[$0] }, perform: { change in
            self.changes.append(change)
            let outcome = self.outcomes.isEmpty ? .switched : self.outcomes.removeFirst()
            if outcome == .switched { self.modes[change.cloud] = change.target }
            return outcome
        })
    }

    @Test func onlyCloudsWithAModeHaveAMenu() {
        let model = makeModel()
        #expect(model.shown(for: "gdrive") == .copies)
        #expect(model.shown(for: "s3") == nil)
        #expect(model.run(.init(cloud: "s3", target: .links)) == nil)
    }

    /// From the click on, never the old value in between.
    @Test func showsTheNewValueFromTheStartOfTheSwitch() async throws {
        modes["work"] = .copies
        let model = makeModel()
        let switching = try #require(model.run(.init(cloud: "gdrive", target: .links)))
        #expect(changes.isEmpty)
        #expect(model.shown(for: "gdrive") == .links)
        #expect(model.shown(for: "work") == .copies)
        #expect(await switching.value == nil)
        #expect(changes == [.init(cloud: "gdrive", target: .links)])
        #expect(model.running == nil)
        #expect(model.shown(for: "gdrive") == .links)
    }

    @Test func aRefusalKeepsTheOldValueAndTheSwitchCanBeRepeated() async throws {
        outcomes = [.editsWaiting]
        let model = makeModel()
        let change = GoogleDocumentsModel.Change(cloud: "gdrive", target: .links)
        let report = try #require(await model.run(change)?.value)
        #expect(report.canRetry)
        #expect(report.message.contains("gdrive"))
        #expect(model.shown(for: "gdrive") == .copies)

        #expect(await model.run(change)?.value == nil)
        #expect(changes.count == 2)
        #expect(model.shown(for: "gdrive") == .links)
    }

    /// Both windows can ask about the same cloud.
    @Test func oneSwitchAtATimeAndNoneToTheValueInForce() async {
        let model = makeModel()
        let change = GoogleDocumentsModel.Change(cloud: "gdrive", target: .links)
        let switching = model.run(change)
        #expect(model.run(change) == nil)
        _ = await switching?.value
        #expect(model.run(change) == nil)
        #expect(changes.count == 1)
    }

    @Test func theTipIsAboutTheFirstCloudStillOnCopies() async throws {
        modes = ["new": .links, "gdrive": .copies, "work": .copies]
        let clouds = ["s3", "new", "gdrive", "work"]
        let model = makeModel()
        let first = try #require(model.tip(for: clouds))
        #expect(first.cloud == "gdrive")
        #expect(first.message.contains("gdrive"))

        // Gone from the start of the switch, on to the next with the same id.
        let switching = model.run(.init(cloud: "gdrive", target: .links))
        #expect(model.tip(for: clouds)?.cloud == "work")
        #expect(model.tip(for: clouds)?.id == first.id)
        _ = await switching?.value
        #expect(model.tip(for: ["s3", "new", "gdrive"]) == nil)
    }

    @Test func everyFailureHasItsOwnMessage() {
        let failures: [GoogleDocumentSwitch.Outcome] = [.editsWaiting, .unavailable, .listingFailed, .saveFailed]
        let messages = failures.compactMap { GoogleDocumentsModel.report(for: $0, cloud: "Work")?.message }
        #expect(Set(messages).count == failures.count)
        #expect(GoogleDocumentsModel.report(for: .switched, cloud: "Work") == nil)
    }
}
