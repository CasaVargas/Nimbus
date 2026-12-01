import Foundation
import RcloneKit

/// The words Nimbus shows for a question rclone asks after sign-in.
///
/// rclone identifies these by option names such as
/// `config_change_team_drive`, which must never reach the screen. Questions
/// people actually meet get written copy in `written`; anything else falls
/// back to rclone's own help text and example descriptions.
struct ConfigQuestionCopy: Equatable {
    struct Choice: Equatable, Identifiable {
        /// What is sent back to rclone.
        let value: String
        let title: String
        let detail: String?

        var id: String { value }
    }

    let title: String
    /// Empty for a question that needs typing rather than choosing.
    let choices: [Choice]
    /// The line above the title: where the user is in the sign-in.
    var status: String = String(localized: "Signed in", comment: "Status: the person has signed in to the cloud.")
    /// Whether "You can change this later" applies. Not to a one-time code.
    var isChangeableLater: Bool = true

    static func copy(for option: ProviderOption) -> ConfigQuestionCopy {
        if let written = writtenCopy(forOption: option.name) { return written }
        return ConfigQuestionCopy(title: fallbackTitle(option), choices: fallbackChoices(option))
    }

    /// The written copy for a question, or nil when rclone's own text is used.
    /// The cases are rclone option names and never change; the copy is text.
    private static func writtenCopy(forOption name: String) -> ConfigQuestionCopy? {
        switch name {
        // iCloud Drive / Photos, after the Apple ID and password are
        // accepted (rclone 1.76 state `2fa_do`).
        case "config_2fa":
            return ConfigQuestionCopy(
                title: String(localized: "Enter the verification code shown on your Apple device",
                              comment: "Title of a sign-in step for iCloud Drive: the person types the six-digit code Apple shows on one of their devices."),
                choices: [],
                status: passwordAccepted,
                isChangeableLater: false
            )
        // Same, when the code went by text message (state `2fa_sms_…`).
        case "config_2fa_sms":
            return ConfigQuestionCopy(
                title: String(localized: "Enter the verification code sent by text message",
                              comment: "Title of a sign-in step for iCloud Drive: the person types the code Apple sent them in a text message."),
                choices: [],
                status: passwordAccepted,
                isChangeableLater: false
            )
        case "config_change_team_drive":
            return ConfigQuestionCopy(
                title: String(localized: "Which drive is this?",
                              comment: "Question after signing in to Google Drive: whether this cloud is the person's own Drive or a shared (team) drive. The two answers follow."),
                choices: [
                    Choice(value: "false",
                           title: String(localized: "My Drive",
                                         comment: "Answer to which Google Drive this is: the person's own Drive. Google's own name for it."),
                           detail: String(localized: "The files in your own Google account.",
                                          comment: "Explains the answer \"My Drive\": the files in the person's own Google account.")),
                    Choice(value: "true",
                           title: String(localized: "A shared drive",
                                         comment: "Answer to which Google Drive this is: a shared (team) drive that an organization owns."),
                           detail: String(localized: "A team space your organization owns. You pick which one next.",
                                          comment: "Explains the answer \"A shared drive\". The person chooses which shared drive on the next step.")),
                ]
            )
        default:
            return nil
        }
    }

    private static var passwordAccepted: String {
        String(localized: "Password accepted",
               comment: "Status line above a sign-in question: the account password was accepted and one more step (a verification code) is needed.")
    }

    /// The first line of rclone's help, without the trailing colon some
    /// options carry. Never the option name.
    private static func fallbackTitle(_ option: ProviderOption) -> String {
        let firstLine = option.help
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let trimmed = firstLine.hasSuffix(":") ? String(firstLine.dropLast()) : firstLine
        return trimmed.isEmpty
            ? String(localized: "One more question",
                     comment: "Title of a sign-in question when the service gave no text for it. The question's answers or a field follow.")
            : trimmed
    }

    private static func fallbackChoices(_ option: ProviderOption) -> [Choice] {
        if let examples = option.examples, !examples.isEmpty {
            return examples.map { example in
                let description = example.help.trimmingCharacters(in: .whitespacesAndNewlines)
                return Choice(value: example.value, title: description.isEmpty ? example.value : description, detail: nil)
            }
        }
        if option.type == "bool" {
            return [
                Choice(value: "true", title: String(localized: "Yes answer", defaultValue: "Yes",
                                                    comment: "The \"yes\" answer to a yes/no question in setup."), detail: nil),
                Choice(value: "false", title: String(localized: "No answer", defaultValue: "No",
                                                     comment: "The \"no\" answer to a yes/no question in setup."), detail: nil),
            ]
        }
        return []
    }
}
