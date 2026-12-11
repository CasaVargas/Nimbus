import Testing
import Foundation
@testable import Nimbus
@testable import RcloneKit

@Suite("ErrorSignals")
struct ErrorSignalsTests {
    @Test func directoryNotFoundReadsRcloneTextOnly() {
        #expect(ErrorSignals.isDirectoryNotFound(RcloneError.requestFailed(status: 404, message: "Directory not found")))
        #expect(ErrorSignals.isDirectoryNotFound(MountError.mountFailed("directory not found")))
        #expect(!ErrorSignals.isDirectoryNotFound(SpanishError(text: "directory not found")))
    }

    @Test func fileReadsRcloneTextOnly() {
        #expect(ErrorSignals.isFile(RcloneError.requestFailed(status: 500, message: "Is a file not a directory")))
        #expect(!ErrorSignals.isFile(RcloneError.requestFailed(status: 404, message: "directory not found")))
        #expect(!ErrorSignals.isFile(SpanishError(text: "is a file not a directory")))
    }

    @Test func rcloneTextAndStatusOnlyFromRcloneErrors() {
        #expect(ErrorSignals.rcloneText(RcloneError.requestFailed(status: 1, message: "m")) == "m")
        #expect(ErrorSignals.rcloneText(MountError.mountFailed("m")) == "m")
        #expect(ErrorSignals.rcloneText(MountError.noAvailablePort) == nil)
        #expect(ErrorSignals.rcloneText(RcloneError.invalidResponse) == nil)
        #expect(ErrorSignals.rcloneText(SpanishError(text: "m")) == nil)
        #expect(ErrorSignals.httpStatus(RcloneError.requestFailed(status: 404, message: "")) == 404)
        #expect(ErrorSignals.httpStatus(RcloneError.invalidResponse) == nil)
    }

    @Test func signInAndNetworkAreSeparate() {
        #expect(ErrorSignals.isSignIn(RcloneError.requestFailed(status: 403, message: "x")))
        #expect(!ErrorSignals.isNetwork(RcloneError.requestFailed(status: 403, message: "x")))
        #expect(ErrorSignals.isNetwork(POSIXError(.ECONNREFUSED)))
        #expect(!ErrorSignals.isSignIn(POSIXError(.ECONNREFUSED)))
    }

    @Test func rcloneTextComesFromEveryConformer() {
        #expect(ErrorSignals.rcloneText(ConfigEncryptionError.rclone("bad password")) == "bad password")
        #expect(ErrorSignals.rcloneText(ConfigEncryptionError.keychainTimedOut) == nil)
        #expect(ErrorSignals.rcloneText(MountError.mountFailed("no route")) == "no route")
        #expect(ErrorSignals.rcloneText(MountError.mountFailedUnknown) == nil)
    }

    @Test(arguments: [
        "googleapi: Error 403: User Rate Limit Exceeded, userRateLimitExceeded",
        "googleapi: Error 403: Rate Limit Exceeded, rateLimitExceeded",
        "googleapi: Error 503: Service Unavailable, backendError",
        "googleapi: got HTTP response code 502 with body: <html>",
        "googleapi: Error 429: Too Many Requests",
        "too_many_requests/..",
        "too_many_write_operations/..",
        "Post \"https://www.googleapis.com/upload\": read tcp 10.0.0.2:5: i/o timeout",
        "net/http: TLS handshake timeout",
        "context deadline exceeded",
        "dial tcp: lookup www.googleapis.com: no such host",
        "read tcp: connection reset by peer",
        "dial tcp: network is unreachable",
    ])
    func transientTextIsTransient(text: String) {
        #expect(ErrorSignals.isTransient(RcloneError.requestFailed(status: 500, message: text)))
    }

    @Test(arguments: [
        "googleapi: Error 403: The user does not have sufficient permissions for this file., insufficientFilePermissions",
        "can't delete safely - has multiple parents",
        "oauth2: cannot fetch token: 400 Bad Request: invalid_grant",
        "googleapi: Error 404: File not found: 1AbC., notFound",
        "failed to remove",
    ])
    func permanentTextIsNotTransient(text: String) {
        #expect(!ErrorSignals.isTransient(RcloneError.requestFailed(status: 500, message: text)))
    }

    @Test func transientReadsRcloneTextOnly() {
        #expect(!ErrorSignals.isTransient(SpanishError(text: "tiempo de espera agotado: timeout")))
        #expect(ErrorSignals.isTransient(URLError(.networkConnectionLost)))
        #expect(!ErrorSignals.isTransient(RcloneError.invalidResponse))
    }

    @Test func driveNotFoundIsDrivesOwnText() {
        #expect(ErrorSignals.isRemoteNotFound(
            RcloneError.requestFailed(status: 500, message: "googleapi: Error 404: File not found: 1AbC., notFound")))
        #expect(!ErrorSignals.isRemoteNotFound(RcloneError.requestFailed(status: 404, message: "object not found")))
        #expect(!ErrorSignals.isRemoteNotFound(SpanishError(text: "googleapi: Error 404")))
    }
}
