import Foundation
import RcloneKit

/// What Edit Cloud sends to `config/update`: only the fields the user
/// changed. Sending the whole config back made rclone treat the stored
/// token as a new one and start a sign-in that waits for a browser, and it
/// had to guess which passwords were already obscured.
enum RemoteEdit {
    /// `original` is the stored config (passwords obscured, as rclone keeps
    /// them); `edited` is the form. A changed password is plain text from the
    /// field, so it is obscured here and sent with `noObscure`.
    static func parameters(original: [String: String], edited: [String: String],
                           passwordKeys: Set<String>) -> [String: String] {
        var changed: [String: String] = [:]
        for (key, value) in edited where key != "type" && value != (original[key] ?? "") {
            changed[key] = passwordKeys.contains(key) && !value.isEmpty ? RcloneObscure.obscure(value) : value
        }
        if !changed.isEmpty && original["token"] != nil {
            changed["config_refresh_token"] = "false"
        }
        return changed
    }

    static let options = ParsedRemote.creationOptions
}
