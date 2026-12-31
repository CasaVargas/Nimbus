import Foundation
import Testing
@testable import RcloneKit

/// Dedicated transport for `FixedTopLevelTests` so concurrent suites never share
/// `config/get` state.
private final class FixedTopLevelURLProtocol: URLProtocol, @unchecked Sendable {
    enum Mode {
        case configs([String: String])
        case status(Int, String)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var mode: Mode = .configs([:])

    static func setMode(_ newMode: Mode) {
        lock.withLock { mode = newMode }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "http://127.0.0.1")!
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        let name = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["name"] as? String
        let (status, json): (Int, String) = Self.lock.withLock {
            switch Self.mode {
            case .configs(let map):
                (200, name.flatMap { map[$0] } ?? "{}")
            case .status(let code, let payload):
                (code, payload)
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Fixed top-level remotes", .serialized)
struct FixedTopLevelTests {
    private func client(configs: [String: String]) -> RcloneClient {
        FixedTopLevelURLProtocol.setMode(.configs(configs))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixedTopLevelURLProtocol.self]
        return RcloneClient(port: 5572, session: URLSession(configuration: config))
    }

    private func failingClient(status: Int, body: String) -> RcloneClient {
        FixedTopLevelURLProtocol.setMode(.status(status, body))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixedTopLevelURLProtocol.self]
        return RcloneClient(port: 5572, session: URLSession(configuration: config))
    }

    /// `hasFixedTopLevel` for `fs`, checked to be the same asked of rclone
    /// and answered from the loaded configs.
    private func hasFixedTopLevel(
        _ fs: String, configs: [String: String], sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Bool {
        let asked = try await client(configs: configs).hasFixedTopLevel(fs: fs)
        let remotes = try configs.map { name, json in
            let config = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
            return Remote(name: name, type: config["type"] ?? "unknown", config: config)
        }
        let loaded = await RcloneClient.hasFixedTopLevel(fs: fs, remotes: remotes)
        #expect(loaded == asked, sourceLocation: sourceLocation)
        return asked
    }

    @Test func combineRemoteAtRootIsTrue() async throws {
        let configs = ["clouds": #"{"type": "combine"}"#]
        #expect(try await hasFixedTopLevel("clouds:", configs: configs))
    }

    @Test func combineRemoteSubpathIsFalse() async throws {
        let configs = ["clouds": #"{"type": "combine"}"#]
        #expect(try await !hasFixedTopLevel("clouds:gdrive", configs: configs))
    }

    @Test func aliasToCombineRootIsTrue() async throws {
        let configs = [
            "x": #"{"type": "alias", "remote": "clouds:"}"#,
            "clouds": #"{"type": "combine"}"#,
        ]
        #expect(try await hasFixedTopLevel("x:", configs: configs))
    }

    @Test func aliasToCombineSubpathIsFalse() async throws {
        let configs = [
            "y": #"{"type": "alias", "remote": "clouds:gdrive"}"#,
            "clouds": #"{"type": "combine"}"#,
        ]
        #expect(try await !hasFixedTopLevel("y:", configs: configs))
    }

    @Test func cryptOverCombineRootIsTrue() async throws {
        let configs = [
            "vault": #"{"type": "crypt", "remote": "clouds:"}"#,
            "clouds": #"{"type": "combine"}"#,
        ]
        #expect(try await hasFixedTopLevel("vault:", configs: configs))
    }

    @Test func nonCombineRemoteIsFalse() async throws {
        let configs = ["gdrive": #"{"type": "drive"}"#]
        #expect(try await !hasFixedTopLevel("gdrive:", configs: configs))
    }

    @Test func combineWithARootFolderIsFalse() async throws {
        let configs = ["clouds": #"{"type": "combine", "root_folder_id": "abc"}"#]
        #expect(try await !hasFixedTopLevel("clouds:", configs: configs))
    }

    @Test func unknownRemoteIsFalse() async throws {
        let configs: [String: String] = [:]
        #expect(try await !hasFixedTopLevel("missing:", configs: configs))
    }

    /// Listed, but with no saved config: a cloud set through the environment.
    @Test func remoteWithoutAConfigIsFalse() async throws {
        #expect(try await !hasFixedTopLevel("env:", configs: ["env": "{}"]))
    }

    @Test func aliasToAMissingRemoteIsFalse() async throws {
        let configs = ["x": #"{"type": "alias", "remote": "gone:"}"#]
        #expect(try await !hasFixedTopLevel("x:", configs: configs))
    }

    @Test func wrapperCycleTerminatesAndIsFalse() async throws {
        let configs = [
            "a": #"{"type": "alias", "remote": "b:"}"#,
            "b": #"{"type": "alias", "remote": "a:"}"#,
        ]
        #expect(try await !hasFixedTopLevel("a:", configs: configs))
    }

    @Test func configGetErrorPropagates() async {
        // Guards depend on errors throwing rather than collapsing to `false`.
        let client = failingClient(status: 500, body: #"{"error": "daemon busy"}"#)
        await #expect(throws: RcloneError.self) {
            _ = try await client.hasFixedTopLevel(fs: "clouds:")
        }
    }

    /// A hop whose target has connection-string params stops every config
    /// walk with nil, as on main (`config/get` of `comb,x=y` found nothing).
    @Test func aliasToCombineWithParamsStops() async throws {
        let configs = [
            "myalias": #"{"type": "alias", "remote": "comb,x=y:"}"#,
            "comb": #"{"type": "combine", "upstreams": "a=gdrive:"}"#,
        ]
        let client = client(configs: configs)
        #expect(try await !hasFixedTopLevel("myalias:", configs: configs))
        #expect(try await client.combineUpstreams(fs: "myalias:") == nil)
        #expect(try await client.dataLocation(ofFs: "myalias:") == nil)
    }
}
