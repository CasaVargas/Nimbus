import Testing
import Foundation
import RcloneKit
@testable import Nimbus

@Suite("ConfigQuestionCopy")
struct ConfigQuestionCopyTests {
    private func option(_ name: String, help: String = "", type: String = "string",
                        examples: [(String, String)] = []) -> ProviderOption {
        let list = examples.map { #"{"Value":"\#($0.0)","Help":"\#($0.1)"}"# }.joined(separator: ",")
        let examplesJSON = examples.isEmpty ? "" : #", "Examples": [\#(list)]"#
        let json = #"""
        {"Name": "\#(name)", "Help": "\#(help)", "Type": "\#(type)", "Required": false,
         "IsPassword": false, "Advanced": false, "Sensitive": false, "Hide": 0,
         "Exclusive": true, "Default": "", "DefaultStr": "", "Value": null\#(examplesJSON)}
        """#
        return try! JSONDecoder().decode(ProviderOption.self, from: Data(json.utf8))
    }

    @Test func driveSharedDriveQuestionIsWrittenInPlainWords() {
        let copy = ConfigQuestionCopy.copy(for: option(
            "config_change_team_drive", help: "Configure this as a Shared Drive (Team Drive)?\\n",
            type: "bool", examples: [("true", "Yes"), ("false", "No")]))
        #expect(copy.title == "Which drive is this?")
        // "My Drive" first: it is rclone's default and what most people want.
        #expect(copy.choices.map(\.value) == ["false", "true"])
        #expect(copy.choices.map(\.title) == ["My Drive", "A shared drive"])
        #expect(copy.choices.allSatisfy { $0.detail != nil })
    }

    @Test func unknownQuestionUsesRclonesHelpAsItsTitle() {
        let copy = ConfigQuestionCopy.copy(for: option(
            "config_type", help: "Type of connection\\nChoose one of the following.",
            examples: [("onedrive", "OneDrive Personal or Business"), ("sharepoint", "Root Sharepoint site")]))
        #expect(copy.title == "Type of connection")
        #expect(copy.choices.map(\.title) == ["OneDrive Personal or Business", "Root Sharepoint site"])
        #expect(copy.choices.map(\.value) == ["onedrive", "sharepoint"])
    }

    @Test func anOptionNameIsNeverShownEvenWithNoHelp() {
        let copy = ConfigQuestionCopy.copy(for: option("config_mystery_setting"))
        #expect(!copy.title.contains("config_"))
        #expect(!copy.title.isEmpty)
    }

    @Test func aChoiceWithoutADescriptionFallsBackToItsValue() {
        let copy = ConfigQuestionCopy.copy(for: option("config_region", help: "Region", examples: [("eu", ""), ("us", "")]))
        #expect(copy.choices.map(\.title) == ["eu", "us"])
    }

    @Test func aYesNoQuestionWithoutExamplesStillGetsTwoChoices() {
        let copy = ConfigQuestionCopy.copy(for: option("config_something", help: "Do the thing?", type: "bool"))
        #expect(copy.choices.map(\.value) == ["true", "false"])
        #expect(copy.choices.map(\.title) == ["Yes", "No"])
    }

    @Test func aFreeTextQuestionHasNoChoices() {
        let copy = ConfigQuestionCopy.copy(for: option("config_name", help: "Name of the thing"))
        #expect(copy.choices.isEmpty)
    }

    @Test func verificationCodeQuestionsAreWrittenAndNotChangeableLater() {
        let apple = ConfigQuestionCopy.copy(for: option("config_2fa", help: "2FA code"))
        #expect(apple.title == "Enter the verification code shown on your Apple device")
        #expect(apple.status == "Password accepted")
        #expect(apple.choices.isEmpty)
        #expect(!apple.isChangeableLater)
        let sms = ConfigQuestionCopy.copy(for: option("config_2fa_sms", help: "2FA code"))
        #expect(sms.title == "Enter the verification code sent by text message")
        #expect(sms.status == "Password accepted")
    }

    @Test func driveChoicesCarryTheirSentences() {
        let copy = ConfigQuestionCopy.copy(for: option("config_change_team_drive", type: "bool"))
        #expect(copy.status == "Signed in")
        #expect(copy.isChangeableLater)
        #expect(copy.choices.map(\.detail) == [
            "The files in your own Google account.",
            "A team space your organization owns. You pick which one next.",
        ])
    }

    @Test func aQuestionWithNoHelpIsStillTitled() {
        let copy = ConfigQuestionCopy.copy(for: option("config_name", help: ""))
        #expect(copy.title == "One more question")
        #expect(copy.status == "Signed in")
    }
}
