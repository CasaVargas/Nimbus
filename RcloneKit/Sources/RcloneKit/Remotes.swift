import Foundation

extension RcloneClient {
    public func listRemotes() async throws -> [String] {
        let response: RemoteListResponse = try await call("config/listremotes")
        return response.remotes
    }

    public func configDump() async throws -> [String: [String: String]] {
        // rclone may return null for some config values; decode permissively then compact
        let raw: [String: [String: String?]] = try await call("config/dump")
        return raw.mapValues { inner in
            inner.compactMapValues { $0 }
        }
    }

    public func getProviders() async throws -> [Provider] {
        let response: ProvidersResponse = try await call("config/providers")
        return response.providers
    }

    public func createRemote(
        name: String,
        type: String,
        parameters: [String: String] = [:],
        options: [String: Bool] = [:]
    ) async throws {
        var params: [String: any Sendable] = [
            "name": name,
            "type": type,
        ]
        params["parameters"] = parameters
        // `opt` steers config/create: `obscure` says passwords are plain text
        // for rclone to obscure (otherwise it guesses), `nonInteractive`
        // fails instead of asking a question.
        if !options.isEmpty { params["opt"] = options }
        try await call("config/create", params: params)
    }

    public func updateRemote(
        name: String,
        parameters: [String: String],
        options: [String: Bool] = [:]
    ) async throws {
        var params: [String: any Sendable] = [
            "name": name,
            "parameters": parameters,
        ]
        // Same `opt` as config/create: `noObscure`, `nonInteractive`.
        if !options.isEmpty { params["opt"] = options }
        try await call("config/update", params: params)
    }

    public func deleteRemote(name: String) async throws {
        try await call("config/delete", params: ["name": name])
        resumeAfterSignIn(name)
    }
}
