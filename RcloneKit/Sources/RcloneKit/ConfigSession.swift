import Foundation

/// One question rclone's interactive config machine is asking, plus the
/// opaque cursor to echo back when answering it.
public struct ConfigQuestion: Sendable, Equatable {
    public let option: ProviderOption
    public let state: String

    public init(option: ProviderOption, state: String) {
        self.option = option
        self.state = state
    }
}

/// A typed view of one turn of rclone's `config/create` state machine, so
/// callers never parse a state string themselves.
public enum ConfigStep: Sendable, Equatable {
    /// A plain option to render as a form field.
    case question(ConfigQuestion)
    /// An `*oauth-*` state: browser sign-in, not a text field.
    case oauth(ConfigQuestion)
    /// rclone's own `config_fs_advanced` gate — "edit advanced config?"
    case advancedGate(ConfigQuestion)
    /// Machine finished; the remote now exists in rclone.conf.
    case done
}

/// Raw shape of a `config/create` reply. `Result` is deliberately not
/// decoded — nothing in Nimbus reads it.
private struct ConfigMachineResponse: Decodable, Sendable {
    let error: String
    let option: ProviderOption?
    let state: String

    enum CodingKeys: String, CodingKey {
        case error = "Error"
        case option = "Option"
        case state = "State"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = (try? c.decode(String.self, forKey: .error)) ?? ""
        option = try? c.decodeIfPresent(ProviderOption.self, forKey: .option)
        state = (try? c.decode(String.self, forKey: .state)) ?? ""
    }
}

extension RcloneClient {

    /// Begins an interactive config walk.
    ///
    /// `askAll: false` asks only rclone's post-config questions. That is
    /// correct for OAuth backends (drive, dropbox, onedrive, box, pcloud),
    /// which reach `*oauth-islocal` within a step or two. (Since rclone 1.76
    /// Drive asks `config_shared_client_id` first whenever no client_id is
    /// set; callers answer it before looking for `.oauth`.) It is WRONG for credential
    /// backends (s3, sftp, b2, webdav): they ask nothing at all and rclone
    /// writes a stub remote with no host and no credentials. Callers detect
    /// the difference by whether this returns `.oauth`.
    ///
    /// `parameters` are saved on the remote before rclone asks anything
    /// (verified on 1.76: a Drive walk given `client_id` and `client_secret`
    /// here skips `config_shared_client_id` and starts at `*oauth-islocal`).
    public func startConfig(
        name: String,
        type: String,
        askAll: Bool,
        parameters: [String: String] = [:]
    ) async throws -> ConfigStep {
        try await configCall(name: name, type: type, parameters: parameters, opt: [
            "nonInteractive": true,
            "all": askAll,
        ])
    }

    /// Answers the current question and returns the next step.
    ///
    /// Note there is no `config/continue` RC method — continuation is
    /// `config/create` again with the cursor carried inside `opt`.
    public func continueConfig(
        name: String,
        type: String,
        state: String,
        result: String,
        askAll: Bool
    ) async throws -> ConfigStep {
        try await configCall(name: name, type: type, opt: [
            "nonInteractive": true,
            "all": askAll,
            "continue": true,
            "state": state,
            "result": result,
        ])
    }

    /// Removes the partial remote `config/create` writes on its first call.
    /// Deliberately swallows errors: it runs on cancel and error paths where
    /// the remote may legitimately not exist yet.
    public func deletePartialRemote(name: String) async {
        try? await deleteRemote(name: name)
    }

    /// Begins a config walk over an EXISTING remote via `config/update`.
    /// Used to sign in again: for OAuth backends the walk reaches
    /// `*oauth-confirm` ("Token already configured - replace it?") and then
    /// `*oauth-islocal`, the same browser hand-off `startConfig` reaches for
    /// a new remote (verified against rclone 1.76). Each call persists what
    /// it has so far, so a caller may stop once the token is replaced.
    public func startUpdate(name: String) async throws -> ConfigStep {
        try await configCall(method: "config/update", name: name, type: nil, opt: [
            "nonInteractive": true,
            "all": false,
        ])
    }

    /// Answers the current `config/update` question and returns the next step.
    public func continueUpdate(
        name: String,
        state: String,
        result: String
    ) async throws -> ConfigStep {
        try await configCall(method: "config/update", name: name, type: nil, opt: [
            "nonInteractive": true,
            "all": false,
            "continue": true,
            "state": state,
            "result": result,
        ])
    }

    /// Saves `parameters` on an EXISTING remote without starting a sign-in.
    /// rclone writes them before it asks its first question (verified on
    /// 1.76 with a Drive remote: `client_id`/`client_secret` are in the
    /// config when the call returns at `*oauth-confirm`), and the question
    /// is left unanswered, so nothing else about the remote changes.
    public func setRemoteParameters(name: String, parameters: [String: String]) async throws {
        _ = try await configCall(method: "config/update", name: name, type: nil, parameters: parameters, signingIn: false, opt: [
            "nonInteractive": true,
            "all": false,
        ])
    }

    /// Per-request timeout for every walk call. Answering `config_is_local`
    /// with "true" blocks the request, sending no bytes, until the browser
    /// callback arrives, and rclone closes its 127.0.0.1:53682 listener as
    /// soon as the client drops the connection (#198, verified on 1.76). The
    /// session's 30s idle timeout would cut off any sign-in slower than that;
    /// this matches the session's 900s resource ceiling instead.
    static let configWalkTimeout: TimeInterval = 900

    private func configCall(
        method: String = "config/create",
        name: String,
        type: String?,
        parameters: [String: String] = [:],
        signingIn: Bool = true,
        opt: [String: any Sendable]
    ) async throws -> ConfigStep {
        var params: [String: any Sendable] = [
            "name": name,
            "parameters": parameters,
            "opt": opt,
        ]
        if let type { params["type"] = type }
        let response: ConfigMachineResponse = try await call(
            method, params: params, timeout: Self.configWalkTimeout
        )

        // rclone reports config failures in the body of a 200, not the
        // status code. Checking only the status reports success on failure.
        guard response.error.isEmpty else {
            throw RcloneError.requestFailed(status: 200, message: response.error)
        }

        guard let option = response.option, !response.state.isEmpty else {
            if signingIn { resumeAfterSignIn(name) }
            return .done
        }
        let question = ConfigQuestion(option: option, state: response.state)
        if response.state.hasPrefix("*oauth") { return .oauth(question) }
        if option.name == "config_fs_advanced" { return .advancedGate(question) }
        return .question(question)
    }
}
