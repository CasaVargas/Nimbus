import Foundation

struct ParsedRemote: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let type: String
    let parameters: [String: String]
}

enum RcloneConfParser {
    static func parse(_ content: String) -> [ParsedRemote] {
        var remotes: [ParsedRemote] = []
        var currentName: String?
        var currentParams: [String: String] = [:]

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }

            if line.hasPrefix("["), line.hasSuffix("]") {
                if let name = currentName {
                    let type = currentParams.removeValue(forKey: "type") ?? "unknown"
                    remotes.append(ParsedRemote(name: name, type: type, parameters: currentParams))
                }
                currentName = String(line.dropFirst().dropLast())
                currentParams = [:]
                continue
            }

            if currentName != nil, let eqIndex = line.firstIndex(of: "=") {
                let key = line[line.startIndex..<eqIndex].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
                currentParams[key] = value
            }
        }

        if let name = currentName {
            let type = currentParams.removeValue(forKey: "type") ?? "unknown"
            remotes.append(ParsedRemote(name: name, type: type, parameters: currentParams))
        }

        return remotes
    }
}

extension ParsedRemote {
    /// The parameters `config/create` gets when this remote is imported.
    /// A remote that brings its sign-in (`token`) keeps it: without
    /// `config_refresh_token=false`, rclone asks whether to refresh the token,
    /// says yes, and starts a new OAuth flow that waits for a browser.
    var creationParameters: [String: String] {
        var parameters = self.parameters
        if parameters["token"] != nil { parameters["config_refresh_token"] = "false" }
        return parameters
    }

    /// Values in an rclone.conf are stored as rclone wrote them, passwords
    /// already obscured, so they go in as they are (`noObscure`).
    /// `nonInteractive` returns a backend question instead of answering it
    /// with its default.
    static let creationOptions = ["noObscure": true, "nonInteractive": true]
}
