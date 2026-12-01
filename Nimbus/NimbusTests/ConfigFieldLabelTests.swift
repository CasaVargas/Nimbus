import Testing
import Foundation
import SwiftUI
@testable import Nimbus

@Suite("ConfigFieldLabel")
struct ConfigFieldLabelTests {
    @Test(arguments: [
        ("access_key_id", "Access key ID"),
        ("secret_access_key", "Secret access key"),
        ("host", "Server address"),
        ("user", "User name"),
        ("pass", "Password"),
        ("key_file", "Private key file"),
        ("client_id", "Client ID"),
        ("client_secret", "Client secret"),
        ("url", "Server URL"),
    ])
    func commonOptionsHaveWrittenLabels(name: String, expected: String) {
        #expect(ConfigFieldLabel.label(forOption: name) == expected)
    }

    @Test(arguments: [
        ("upload_cutoff", "Upload cutoff"),
        ("sse_kms_key_id", "SSE KMS key ID"),
        ("disable_http2", "Disable HTTP2"),
        ("md5sum_command", "MD5sum command"),
        ("use_mmap", "Use mmap"),
    ])
    func anythingElseIsReadableNotSnakeCase(name: String, expected: String) {
        #expect(ConfigFieldLabel.label(forOption: name) == expected)
    }

    @Test func noLabelEverContainsAnUnderscore() {
        for name in ["a_b_c", "_leading", "trailing_", "x__y", "config_fs_advanced"] {
            #expect(!ConfigFieldLabel.label(forOption: name).contains("_"), "\(name)")
        }
    }

    @Test func anEmptyNameStillGivesSomethingToShow() {
        #expect(ConfigFieldLabel.label(forOption: "") == "Setting")
    }

    @Test func aChoiceShowsItsDescriptionWhenThereIsOne() {
        #expect(ConfigFieldLabel.choiceLabel(value: "AWS", help: "Amazon Web Services (AWS) S3") == "Amazon Web Services (AWS) S3")
        #expect(ConfigFieldLabel.choiceLabel(value: "eu-west-1", help: "") == "eu-west-1")
        // Only the first line: rclone's descriptions can run to a paragraph.
        #expect(ConfigFieldLabel.choiceLabel(value: "x", help: "Short name\nA long explanation.") == "Short name")
        // An empty value is rclone's "leave blank"; its description says what that means.
        #expect(ConfigFieldLabel.choiceLabel(value: "", help: "") == "Default")
    }

    /// Every written label, as the English a person sees. The option names
    /// are rclone's own and never change; only the label is text.
    @Test(arguments: [
        ("client_id", "Client ID"), ("client_secret", "Client secret"), ("scope", "Access level"),
        ("root_folder_id", "Root folder ID"), ("service_account_file", "Service account file"),
        ("team_drive", "Shared drive ID"), ("auth_url", "Sign-in URL"), ("token_url", "Token URL"),
        ("provider", "Provider"), ("env_auth", "Use credentials from this Mac"),
        ("access_key_id", "Access key ID"), ("secret_access_key", "Secret access key"),
        ("region", "Region"), ("endpoint", "Endpoint"), ("location_constraint", "Location constraint"),
        ("acl", "Access control"), ("server_side_encryption", "Server-side encryption"),
        ("storage_class", "Storage class"), ("bucket_acl", "Bucket access control"),
        ("host", "Server address"), ("user", "User name"), ("port", "Port"), ("pass", "Password"),
        ("key_file", "Private key file"), ("key_file_pass", "Private key passphrase"),
        ("key_pem", "Private key"), ("key_use_agent", "Use the SSH agent"),
        ("known_hosts_file", "Known hosts file"), ("url", "Server URL"), ("vendor", "Server type"),
        ("bearer_token", "Bearer token"), ("tls", "Use TLS"), ("explicit_tls", "Use explicit TLS"),
        ("account", "Account ID"), ("key", "Application key"), ("hard_delete", "Delete files permanently"),
        ("remote", "Cloud and folder"), ("filename_encryption", "File name encryption"),
        ("directory_name_encryption", "Encrypt folder names"), ("password", "Password"),
        ("password2", "Salt password"),
    ])
    func everyWrittenLabelReadsAsBefore(name: String, expected: String) {
        #expect(ConfigFieldLabel.label(forOption: name) == expected)
    }

    /// Mechanical labels that spell an existing catalog key ("Private key",
    /// "Name", "Mode") must stay as rclone's words on the Add and Edit forms:
    /// both build rows with `labelText:`, which is never looked up again.
    @Test(arguments: ["private_key", "name", "mode", "location", "read_only"])
    func aMechanicalLabelIsShownAsIsNotLookedUpAgain(option: String) {
        let label = ConfigFieldLabel.label(forOption: option)
        let row = FormRow(labelText: label, help: nil) { EmptyView() }
        #expect(String(describing: row.label).contains("verbatim"), "\(option)")
        let keyed = FormRow(label: "Name", help: nil) { EmptyView() }
        #expect(!String(describing: keyed.label).contains("verbatim"))
    }

    @Test func bothPasswordOptionsShareOneLabel() {
        #expect(ConfigFieldLabel.label(forOption: "pass") == "Password")
        #expect(ConfigFieldLabel.label(forOption: "password") == "Password")
    }
}
