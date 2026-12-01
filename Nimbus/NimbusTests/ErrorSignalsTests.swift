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
}
