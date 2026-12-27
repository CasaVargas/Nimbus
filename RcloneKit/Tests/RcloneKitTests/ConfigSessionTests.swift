import Foundation
import Testing
@testable import RcloneKit

private func optionJSON(
    name: String, advanced: Bool = false, exclusive: Bool = false
) -> String {
    #"""
    {"Name": "\#(name)", "Help": "help for \#(name)", "Type": "string",
     "Required": false, "IsPassword": false, "Advanced": \#(advanced),
     "Sensitive": false, "Hide": 0, "Exclusive": \#(exclusive),
     "Default": "", "DefaultStr": "", "Value": null}
    """#
}

private func machineJSON(state: String, option: String?) -> String {
    #"""
    {"Error": "", "Result": "", "State": "\#(state)",
     "Option": \#(option ?? "null")}
    """#
}

// This suite owns the shared config/create mock endpoint. Any test that
// POSTs to config/create — including createRemote(), moved in here from
// RemotesTests.swift — must live in this suite, or it can race a bare @Test
// free function elsewhere and dequeue a response meant for a different
// test.
//
// Every reset here is scoped to "config/create" via MockURLProtocol.reset(
// endpoint:), never the old global resetQueues(). `.serialized` only orders
// tests within THIS suite; a sibling `.serialized` suite (e.g. MockHarness
// in RcloneClientTests.swift) still runs concurrently with this one, so a
// global clear would let either suite wipe the other's queued response
// mid-test.
@Suite("ConfigSession", .serialized)
struct ConfigSessionTests {

    @Test func plainOptionBecomesQuestion() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.enqueue(
            endpoint: "config/create",
            json: machineJSON(state: "*all-set,0,false", option: optionJSON(name: "host"))
        )
        let step = try await makeTestClient().startConfig(name: "r", type: "sftp", askAll: true)
        guard case .question(let q) = step else {
            Issue.record("expected .question, got \(step)"); return
        }
        #expect(q.option.name == "host")
        #expect(q.state == "*all-set,0,false")
    }

    @Test func oauthStatePrefixBecomesOAuthStep() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.enqueue(
            endpoint: "config/create",
            json: machineJSON(state: "*oauth-islocal,,,", option: optionJSON(name: "config_is_local"))
        )
        let step = try await makeTestClient().startConfig(name: "r", type: "drive", askAll: false)
        guard case .oauth = step else {
            Issue.record("expected .oauth, got \(step)"); return
        }
    }

    @Test func startSendsParametersBesideOpt() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.enqueue(
            endpoint: "config/create",
            json: machineJSON(state: "*oauth-islocal,,,", option: optionJSON(name: "config_is_local"))
        )
        _ = try await makeTestClient().startConfig(
            name: "r", type: "drive", askAll: false, parameters: ["client_id": "x", "client_secret": "s"]
        )
        let body = try #require(MockURLProtocol.lastRequestBodies["config/create"])
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["parameters"] as? [String: String] == ["client_id": "x", "client_secret": "s"])
        let opt = try #require(json["opt"] as? [String: Any])
        #expect(opt["all"] as? Bool == false)
        #expect(opt["continue"] == nil)
    }

    @Test func configFsAdvancedBecomesAdvancedGate() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.enqueue(
            endpoint: "config/create",
            json: machineJSON(state: "*all-set,12,false", option: optionJSON(name: "config_fs_advanced"))
        )
        let step = try await makeTestClient().startConfig(name: "r", type: "s3", askAll: true)
        guard case .advancedGate = step else {
            Issue.record("expected .advancedGate, got \(step)"); return
        }
    }

    @Test func emptyStateBecomesDone() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.enqueue(
            endpoint: "config/create",
            json: machineJSON(state: "", option: nil)
        )
        let step = try await makeTestClient().startConfig(name: "r", type: "s3", askAll: false)
        #expect(step == .done)
    }

    @Test func errorInsideTwoHundredThrows() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.enqueue(
            endpoint: "config/create",
            json: #"{"Error": "couldn't fetch token: bad credentials", "Result": "", "State": "", "Option": null}"#
        )
        await #expect(throws: RcloneError.self) {
            _ = try await makeTestClient().startConfig(name: "r", type: "drive", askAll: false)
        }
    }

    @Test func continueSendsStateAndResultInsideOpt() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.enqueue(
            endpoint: "config/create",
            json: machineJSON(state: "", option: nil)
        )
        _ = try await makeTestClient().continueConfig(
            name: "r", type: "sftp", state: "*all-set,0,false",
            result: "example.com", askAll: true
        )
        let body = try #require(MockURLProtocol.lastRequestBodies["config/create"])
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let opt = try #require(json["opt"] as? [String: Any])
        #expect(opt["continue"] as? Bool == true)
        #expect(opt["state"] as? String == "*all-set,0,false")
        #expect(opt["result"] as? String == "example.com")
        #expect(opt["all"] as? Bool == true)
        #expect(opt["nonInteractive"] as? Bool == true)
        #expect(json["name"] as? String == "r")
        #expect(json["type"] as? String == "sftp")
    }

    // Moved from RemotesTests.swift (Ruling A) and strengthened to assert on
    // the captured request body (Ruling B) — race-safe here because this
    // suite is .serialized and owns config/create.
    @Test func createRemote() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        let client = makeTestClient()
        try await client.createRemote(name: "myremote", type: "s3", parameters: ["region": "us-east-1"])

        let body = try #require(MockURLProtocol.lastRequestBodies["config/create"])
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["name"] as? String == "myremote")
        #expect(json["type"] as? String == "s3")
        #expect((json["parameters"] as? [String: Any])?["region"] as? String == "us-east-1")
    }
    // config/update walks (re-sign-in). Same suite so the serialized
    // ordering covers this endpoint too; nothing else enqueues on it.
    @Test func expiredTrustPausesOnlyThatCloudAcrossClients() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let app = RcloneClient(session: URLSession(configuration: config), authDefaults: defaults)
        let finder = RcloneClient(session: URLSession(configuration: config), authDefaults: UserDefaults(suiteName: suite))
        let endpoint = "test/expiry"
        MockURLProtocol.enqueue(endpoint: endpoint, json: #"{"error":"503 Service Temporarily Unavailable"}"#, status: 503)
        MockURLProtocol.enqueue(endpoint: endpoint, json: #"{"error":"trust token expired, please reauth"}"#, status: 500)
        MockURLProtocol.register(endpoint: endpoint, json: "{}")
        await #expect(throws: RcloneError.self) { try await app.call(endpoint, params: ["fs": "Cloud:"]) }
        #expect(!app.needsSignIn("Cloud"))
        await #expect(throws: RcloneError.self) { try await app.call(endpoint, params: ["fs": "Cloud:"]) }
        #expect(finder.needsSignIn("Cloud"))
        await #expect(throws: RcloneError.self) { try await finder.call(endpoint, params: ["fs": "Cloud:folder"]) }
        await #expect(throws: RcloneError.self) { try await app.call(endpoint, params: ["dstFs": "Cloud:"]) }
        try await app.call(endpoint, params: ["fs": "Other:"])
        try await app.call(endpoint, params: ["name": "Cloud"])
        MockURLProtocol.reset(endpoint: "config/update")
        MockURLProtocol.enqueue(endpoint: "config/update", json: machineJSON(
            state: "2fa_do", option: optionJSON(name: "config_2fa")))
        MockURLProtocol.enqueue(endpoint: "config/update", json: #"{"Error":"Incorrect code"}"#)
        MockURLProtocol.enqueue(endpoint: "config/update", json: machineJSON(state: "", option: nil))
        _ = try await app.startUpdate(name: "Cloud")
        #expect(finder.needsSignIn("Cloud"))
        await #expect(throws: RcloneError.self) {
            _ = try await app.continueUpdate(name: "Cloud", state: "2fa_do", result: "000000")
        }
        #expect(finder.needsSignIn("Cloud"))
        _ = try await app.continueUpdate(name: "Cloud", state: "2fa_do", result: "123456")
        #expect(!finder.needsSignIn("Cloud"))
        try await finder.call(endpoint, params: ["fs": "Cloud:"])
    }

    @Test func startUpdateUsesConfigUpdateWithoutType() async throws {
        MockURLProtocol.reset(endpoint: "config/update")
        MockURLProtocol.enqueue(
            endpoint: "config/update",
            json: machineJSON(state: "*oauth-confirm,teamdrive,oauth,", option: optionJSON(name: "config_refresh_token"))
        )
        let step = try await makeTestClient().startUpdate(name: "gd")
        guard case .oauth(let q) = step else {
            Issue.record("expected .oauth, got \(step)"); return
        }
        #expect(q.option.name == "config_refresh_token")
        let body = try #require(MockURLProtocol.lastRequestBodies["config/update"])
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["name"] as? String == "gd")
        #expect(json["type"] == nil)
        let opt = try #require(json["opt"] as? [String: Any])
        #expect(opt["all"] as? Bool == false)
        #expect(opt["continue"] == nil)
    }

    @Test func continueUpdateCarriesCursor() async throws {
        MockURLProtocol.reset(endpoint: "config/update")
        MockURLProtocol.enqueue(endpoint: "config/update", json: machineJSON(state: "", option: nil))
        let step = try await makeTestClient().continueUpdate(
            name: "gd", state: "*oauth-islocal,teamdrive,oauth,", result: "true"
        )
        #expect(step == .done)
        let body = try #require(MockURLProtocol.lastRequestBodies["config/update"])
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let opt = try #require(json["opt"] as? [String: Any])
        #expect(opt["continue"] as? Bool == true)
        #expect(opt["state"] as? String == "*oauth-islocal,teamdrive,oauth,")
        #expect(opt["result"] as? String == "true")
    }

    // #198: answering config_is_local blocks the request until the browser
    // callback, and rclone closes its 127.0.0.1:53682 listener the moment
    // the client drops the connection. The session's 30s idle timeout must
    // not apply to config walk calls, or any sign-in slower than 30s fails
    // with ERR_CONNECTION_REFUSED in the browser.
    @Test func oauthSignInCallsOutliveTheIdleTimeout() async throws {
        MockURLProtocol.reset(endpoint: "config/create")
        MockURLProtocol.reset(endpoint: "config/update")
        MockURLProtocol.enqueue(endpoint: "config/create", json: machineJSON(state: "", option: nil))
        MockURLProtocol.enqueue(endpoint: "config/update", json: machineJSON(state: "", option: nil))
        let client = makeTestClient()

        _ = try await client.continueConfig(
            name: "gd", type: "drive", state: "*oauth-islocal,teamdrive,oauth,",
            result: "true", askAll: false
        )
        _ = try await client.continueUpdate(
            name: "gd", state: "*oauth-islocal,teamdrive,oauth,", result: "true"
        )

        let create = try #require(MockURLProtocol.lastRequestTimeouts["config/create"])
        let update = try #require(MockURLProtocol.lastRequestTimeouts["config/update"])
        #expect(create >= 900)
        #expect(update >= 900)
    }
}
