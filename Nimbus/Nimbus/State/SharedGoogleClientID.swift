import Foundation
import RcloneKit

/// rclone signs Google Drive in through its own shared client ID unless the
/// remote has one of its own. Google rate-limits that shared ID across every
/// rclone user (listings stall behind 403 `RATE_LIMIT_EXCEEDED` retries),
/// and rclone 1.76 warns it "will stop working during 2026".
enum SharedGoogleClientID {
    /// True for a Drive remote with no client ID and no service account.
    static func isUsed(type: String, config: [String: String]) -> Bool {
        func isSet(_ key: String) -> Bool {
            !(config[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return type == "drive"
            && !isSet("client_id")
            && !isSet("service_account_file")
            && !isSet("service_account_credentials")
    }

    static func isUsed(by remote: Remote) -> Bool {
        isUsed(type: remote.type, config: remote.config)
    }

    /// What every Google OAuth client ID ends in.
    static let clientIDSuffix = ".apps.googleusercontent.com"

    enum InputProblem: Equatable {
        case missingID, missingSecret, notAGoogleID

        var message: String {
            switch self {
            case .missingID: String(localized: "Paste the client ID.")
            case .missingSecret: String(localized: "Paste the client secret.")
            case .notAGoogleID:
                String(localized: "That doesn't look like a Google client ID. It ends in \(clientIDSuffix).",
                       comment: "Error under the client ID field. The text is the ending every Google client ID has, which is not translated.")
            }
        }
    }

    /// The trimmed pair, or what's wrong with it.
    static func validate(id: String, secret: String) -> Result<(id: String, secret: String), InputProblem> {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty { return .failure(.missingID) }
        if !id.hasSuffix(clientIDSuffix) || id.count == clientIDSuffix.count || id.contains(" ") {
            return .failure(.notAGoogleID)
        }
        if secret.isEmpty { return .failure(.missingSecret) }
        return .success((id, secret))
    }
}

extension SharedGoogleClientID.InputProblem: Error {}

extension SharedGoogleClientID {
    enum FileProblem: Error, Equatable {
        case unreadable, webClient

        var message: String {
            switch self {
            case .unreadable:
                String(localized: "That isn't the file Google's Download JSON button gives you for an OAuth client.", comment: "Error for a file that isn't Google's. Download JSON is the name of a button in the Google Cloud console.")
            case .webClient:
                String(localized: "That file is for a Web application client. Create one with application type Desktop app.", comment: "Error for a file from the Google Cloud console. Web application and Desktop app are names there.")
            }
        }
    }

    /// Reads the file Google's "Download JSON" gives for an OAuth client:
    /// `{"installed": {"client_id": "…", "client_secret": "…", …}}`. A
    /// "web" client is refused: its redirect addresses don't include the
    /// local one rclone signs in through.
    static func pair(fromDownloadedJSON data: Data) -> Result<(id: String, secret: String), FileProblem> {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.unreadable)
        }
        guard let client = root["installed"] as? [String: Any] else {
            return .failure(root["web"] != nil ? .webClient : .unreadable)
        }
        guard let id = client["client_id"] as? String, let secret = client["client_secret"] as? String,
              case .success(let pair) = validate(id: id, secret: secret) else {
            return .failure(.unreadable)
        }
        return .success(pair)
    }
}
