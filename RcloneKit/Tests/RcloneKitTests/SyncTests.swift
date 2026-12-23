import Foundation
import Testing
@testable import RcloneKit

/// Captures the last request and its JSON body, answering `{"jobid": 7}`.
/// rclone's sync calls read `_config`, `_filter` and the report flags from
/// the JSON body, so tests pin the body itself, not just the endpoint.
private final class SyncCaptureURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var capturedURL: URL?
    nonisolated(unsafe) static var capturedBody: [String: Any]?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.capturedURL = request.url
        Self.capturedBody = Self.bodyData(of: request)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://127.0.0.1")!,
            statusCode: 200, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"jobid": 7}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func bodyData(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

@Suite(.serialized)
struct SyncTests {
    private func capturingClient() -> RcloneClient {
        SyncCaptureURLProtocol.capturedURL = nil
        SyncCaptureURLProtocol.capturedBody = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SyncCaptureURLProtocol.self]
        return RcloneClient(port: 5572, session: URLSession(configuration: config))
    }

    @Test func dryRunPreviewBody() async throws {
        let client = capturingClient()
        let request = SyncRequest(
            operation: .sync,
            srcFs: "/Users/j/Documents",
            dstFs: "b2:x",
            dryRun: true,
            backupDir: "b2:x/.nimbus-versions/2026-11-08 160000",
            maxDelete: 100,
            excludeRules: ["*.tmp", "/.nimbus-versions/**"],
            reports: [.missingOnDst, .missingOnSrc, .differ, .error]
        )
        let jobID = try await client.startSync(request)

        #expect(jobID == 7)
        let url = try #require(SyncCaptureURLProtocol.capturedURL)
        #expect(url.path.hasSuffix("sync/sync"))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        #expect(body["srcFs"] as? String == "/Users/j/Documents")
        #expect(body["dstFs"] as? String == "b2:x")
        #expect(body["_async"] as? Bool == true)
        let config = try #require(body["_config"] as? [String: Any])
        #expect(config["DryRun"] as? Bool == true)
        #expect(config["BackupDir"] as? String == "b2:x/.nimbus-versions/2026-11-08 160000")
        #expect(config["MaxDelete"] as? Int == 100)
        #expect(config.count == 3)
        let filter = try #require(body["_filter"] as? [String: Any])
        #expect(filter["ExcludeRule"] as? [String] == ["*.tmp", "/.nimbus-versions/**"])
        for key in ["missingOnDst", "missingOnSrc", "differ", "error"] {
            #expect(body[key] as? Bool == true, "report \(key)")
        }
        #expect(body["match"] == nil)
        #expect(body["combined"] == nil)
    }

    /// rclone keeps at most 1000 stats groups and drops the oldest. A
    /// synchronous call must not open a group of its own, or a running copy
    /// loses its stats after a few minutes of polling.
    @Test func synchronousCallSharesOneStatsGroup() async throws {
        let client = capturingClient()
        try await client.call("operations/mkdir", params: ["fs": "a:", "remote": "x"])
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        #expect(body["_group"] as? String == RcloneClient.synchronousCallsGroup)
        #expect(body["fs"] as? String == "a:")
    }

    @Test func plainCopyBodyHasNoConfigOrFilter() async throws {
        let client = capturingClient()
        _ = try await client.startSync(SyncRequest(operation: .copy, srcFs: "a:", dstFs: "b:"))

        let url = try #require(SyncCaptureURLProtocol.capturedURL)
        #expect(url.path.hasSuffix("sync/copy"))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        #expect(body["_config"] == nil)
        #expect(body["_filter"] == nil)
        for key in ["missingOnDst", "missingOnSrc", "differ", "error"] {
            #expect(body[key] == nil, "report \(key)")
        }
        #expect(Set(body.keys) == ["srcFs", "dstFs", "_async"])
    }

    @Test func keepBothCopyBodyCarriesSuffix() async throws {
        let client = capturingClient()
        _ = try await client.startSync(SyncRequest(
            operation: .copy, srcFs: "a:", dstFs: "b:", suffix: "_conflict-1a2b3c4d"
        ))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        let config = try #require(body["_config"] as? [String: Any])
        #expect(config["Suffix"] as? String == "_conflict-1a2b3c4d")
        #expect(config["SuffixKeepExtension"] as? Bool == true)
        #expect(config.count == 2)
        #expect(Set(body.keys) == ["srcFs", "dstFs", "_async", "_config"])
    }

    @Test func skipCopyBodyCarriesIgnoreExisting() async throws {
        let client = capturingClient()
        _ = try await client.startSync(SyncRequest(
            operation: .copy, srcFs: "a:", dstFs: "b:", ignoreExisting: true
        ))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        let config = try #require(body["_config"] as? [String: Any])
        #expect(config["IgnoreExisting"] as? Bool == true)
        #expect(config.count == 1)
    }

    @Test(arguments: [SyncRequest.Operation.copy, .sync])
    func createEmptySrcDirsIsATopLevelParameter(operation: SyncRequest.Operation) async throws {
        let client = capturingClient()
        _ = try await client.startSync(SyncRequest(
            operation: operation, srcFs: "a:", dstFs: "b:", ignoreExisting: true, createEmptySrcDirs: true
        ))
        let url = try #require(SyncCaptureURLProtocol.capturedURL)
        #expect(url.path.hasSuffix(operation.rawValue))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        #expect(body["createEmptySrcDirs"] as? Bool == true)
        let config = try #require(body["_config"] as? [String: Any])
        #expect(config["createEmptySrcDirs"] == nil)
        #expect(config["CreateEmptySrcDirs"] == nil)
        #expect(config.count == 1)
    }

    @Test func createEmptySrcDirsOffIsNotSent() {
        let request = SyncRequest(operation: .copy, srcFs: "a:", dstFs: "b:")
        #expect(request.createEmptySrcDirs == false)
        #expect(request.parameters["createEmptySrcDirs"] == nil)
        #expect(request.parameters["_config"] == nil)
    }

    @Test func dryRunWithEmptyFoldersOnlyAddsTheFlag() throws {
        var request = SyncRequest(operation: .sync, srcFs: "a:", dstFs: "b:", dryRun: true, maxDelete: 100)
        let before = request.parameters
        request.createEmptySrcDirs = true
        let after = request.parameters
        #expect(Set(after.keys) == Set(before.keys).union(["createEmptySrcDirs"]))
        #expect(after["createEmptySrcDirs"] as? Bool == true)
        let config = try #require(after["_config"] as? [String: any Sendable])
        #expect(config["DryRun"] as? Bool == true)
        #expect(config["MaxDelete"] as? Int == 100)
        #expect(config.count == 2)
    }

    @Test func ignoreExistingOffIsNotSent() {
        let request = SyncRequest(operation: .copy, srcFs: "a:", dstFs: "b:", ignoreExisting: false)
        #expect(request.parameters["_config"] == nil)
    }

    @Test func copyFileBodyCarriesSuffixInConfig() async throws {
        let client = capturingClient()
        let jobID = try await client.startCopyFile(CopyFileRequest(
            srcFs: "a:", srcRemote: "Docs/x.pdf", dstFs: "b:", dstRemote: "In/x.pdf",
            suffix: "_conflict-1a2b3c4d"
        ))

        #expect(jobID == 7)
        let url = try #require(SyncCaptureURLProtocol.capturedURL)
        #expect(url.path.hasSuffix("operations/copyfile"))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        #expect(body["srcFs"] as? String == "a:")
        #expect(body["srcRemote"] as? String == "Docs/x.pdf")
        #expect(body["dstFs"] as? String == "b:")
        #expect(body["dstRemote"] as? String == "In/x.pdf")
        #expect(body["_async"] as? Bool == true)
        let config = try #require(body["_config"] as? [String: Any])
        #expect(config["Suffix"] as? String == "_conflict-1a2b3c4d")
        #expect(config["SuffixKeepExtension"] as? Bool == true)
        #expect(config.count == 2)
        #expect(Set(body.keys) == ["srcFs", "srcRemote", "dstFs", "dstRemote", "_async", "_config"])
    }

    @Test func copyFileBodyCarriesIgnoreExistingInConfig() async throws {
        let client = capturingClient()
        _ = try await client.startCopyFile(CopyFileRequest(
            srcFs: "a:", srcRemote: "x", dstFs: "b:", dstRemote: "x", ignoreExisting: true
        ))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        let config = try #require(body["_config"] as? [String: Any])
        #expect(config["IgnoreExisting"] as? Bool == true)
        #expect(config.count == 1)
        #expect(body["ignore-existing"] == nil)
    }

    @Test func plainCopyFileBodyHasNoConfig() {
        let request = CopyFileRequest(srcFs: "a:", srcRemote: "x", dstFs: "b:", dstRemote: "y")
        #expect(Set(request.parameters.keys) == ["srcFs", "srcRemote", "dstFs", "dstRemote", "_async"])
    }

    @Test func ignoreTimesInConfig() {
        let request = CopyFileRequest(
            srcFs: "a:", srcRemote: "x", dstFs: "b:", dstRemote: "y", suffix: "-old", ignoreTimes: true)
        let config = request.parameters["_config"] as? [String: any Sendable]
        #expect(config?["IgnoreTimes"] as? Bool == true)
        #expect(config?["Suffix"] as? String == "-old")
        let plain = CopyFileRequest(srcFs: "a:", srcRemote: "x", dstFs: "b:", dstRemote: "y")
        #expect(plain.parameters["_config"] == nil)
    }

    @Test func syncWithVersionsFolderAndLimitBody() async throws {
        let client = capturingClient()
        _ = try await client.startSync(SyncRequest(
            operation: .sync, srcFs: "a:", dstFs: "b:x",
            backupDir: "b:x/.nimbus-versions/2026-11-08 160000", maxDelete: 50
        ))
        let body = try #require(SyncCaptureURLProtocol.capturedBody)
        let config = try #require(body["_config"] as? [String: Any])
        #expect(config["BackupDir"] as? String == "b:x/.nimbus-versions/2026-11-08 160000")
        #expect(config["MaxDelete"] as? Int == 50)
        #expect(config.count == 2)
    }

    @Test func legacySyncStillPostsToSyncSync() async throws {
        let client = capturingClient()
        _ = try await client.sync(srcFs: "a:", dstFs: "b:")
        #expect(SyncCaptureURLProtocol.capturedURL?.path.hasSuffix("sync/sync") == true)
        #expect(SyncCaptureURLProtocol.capturedBody?["_config"] == nil)
    }
}

struct SyncDecodingTests {
    @Test func jobStatusDecodesSyncReport() throws {
        let json = #"""
        {"duration": 0.009, "endTime": "2026-11-08T16:06:32.962317-05:00", "error": "",
         "executeId": "4b48", "finished": true, "group": "job/1", "id": 1,
         "output": {"missingOnDst": ["new.txt"], "differ": ["sub/changed.txt"],
                    "missingOnSrc": ["onlydst.txt"], "error": []},
         "startTime": "2026-11-08T16:06:32.953089-05:00", "success": true}
        """#
        let job = try JSONDecoder().decode(Job.self, from: Data(json.utf8))
        #expect(job.output?.differ == ["sub/changed.txt"])
        #expect(job.output?.missingOnDst == ["new.txt"])
        #expect(job.output?.missingOnSrc == ["onlydst.txt"])
        #expect(job.output?.error == [])
    }

    @Test(arguments: [#""output": {"url": "https://x"},"#, #""output": 5,"#])
    func jobStatusWithForeignOutputDecodes(outputField: String) throws {
        let json = """
        {"duration": 1, "endTime": "", "error": "", "finished": true, "group": "job/2", "id": 2,
         \(outputField) "startTime": "", "success": true}
        """
        let job = try JSONDecoder().decode(Job.self, from: Data(json.utf8))
        #expect(job.id == 2)
        #expect(job.output == nil)
    }

    @Test func jobStatusWithoutOutputDecodes() throws {
        let json = #"""
        {"duration": 1, "endTime": "", "error": "", "finished": false, "group": "job/3", "id": 3,
         "startTime": "", "success": false}
        """#
        let job = try JSONDecoder().decode(Job.self, from: Data(json.utf8))
        #expect(job.output == nil)
        #expect(job.finished == false)
    }

    @Test func statsDecodesRenamesAndListed() throws {
        let json = #"""
        {"bytes": 27, "checks": 5, "deletedDirs": 0, "deletes": 1, "elapsedTime": 1.55,
         "errors": 0, "eta": null, "fatalError": false, "listed": 8, "renames": 1,
         "retryError": false, "speed": 0, "totalBytes": 27, "totalChecks": 5,
         "totalTransfers": 2, "transferTime": 0.0013, "transfers": 2}
        """#
        let stats = try JSONDecoder().decode(StatsResponse.self, from: Data(json.utf8))
        #expect(stats.renames == 1)
        #expect(stats.listed == 8)
        #expect(stats.lastError == nil)
    }

    @Test func statsDecodesLastError() throws {
        let json = #"""
        {"bytes": 0, "checks": 0, "deletes": 1, "elapsedTime": 1, "errors": 2, "lastError": "--max-delete threshold reached",
         "speed": 0, "totalBytes": 0, "totalChecks": 0, "totalTransfers": 0, "transfers": 0}
        """#
        let stats = try JSONDecoder().decode(StatsResponse.self, from: Data(json.utf8))
        #expect(stats.lastError == "--max-delete threshold reached")
        #expect(stats.deletes == 1)
    }
}
