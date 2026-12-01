import Testing
import Foundation
@testable import Nimbus
@testable import RcloneKit

@Suite("NimbusError")
struct NimbusErrorTests {
    @Test(arguments: ["401 Unauthorized", "auth required", "Token expired", "Please sign in", "OAuth refresh failed"])
    func rcloneTextDecidesSignIn(payload: String) {
        let err = NimbusError.classify(RcloneError.requestFailed(status: 500, message: payload))
        #expect(err.kind == .authFailed)
        #expect(err.message == "Request failed (500): \(payload)")
    }

    @Test(arguments: ["Network connection lost", "Cannot reach server", "connection refused", "You appear to be offline"])
    func rcloneTextDecidesNetwork(payload: String) {
        #expect(NimbusError.classify(RcloneError.requestFailed(status: 500, message: payload)).kind == .network)
    }

    @Test func mountFailedTextDecides() {
        #expect(NimbusError.classify(MountError.mountFailed("Network is unreachable")).kind == .network)
        #expect(NimbusError.classify(MountError.mountFailed("token expired")).kind == .authFailed)
    }

    @Test func classifyOtherWhenNoKeywordsMatch() {
        let err = NimbusError.classify(RcloneError.requestFailed(status: 500, message: "Filesystem busy"))
        #expect(err.kind == .other)
    }

    @MainActor @Test func displayTextNeverDecides() {
        for text in ["Falta la autorización. Token caducado, 401", "connection, network, offline"] {
            #expect(NimbusError.classify(SpanishError(text: text)).kind == .other)
            if case .error = RemoteStatusService.classify(SpanishError(text: text)) {} else { Issue.record(Comment(rawValue: text)) }
        }
    }

    @Test(arguments: [401, 403])
    func statusDecidesSignIn(status: Int) {
        #expect(NimbusError.classify(RcloneError.requestFailed(status: status, message: "x")).kind == .authFailed)
    }

    /// A localized description, as macOS gives once the app has a second language.
    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .secureConnectionFailed])
    func urlErrorCodeDecidesNetwork(code: URLError.Code) {
        let error = URLError(code, userInfo: [NSLocalizedDescriptionKey: "Parece que no hay acceso a internet."])
        #expect(NimbusError.classify(error).kind == .network)
    }

    @Test func userAuthenticationRequiredIsSignIn() {
        let error = URLError(.userAuthenticationRequired, userInfo: [NSLocalizedDescriptionKey: "Se requiere autenticación."])
        #expect(NimbusError.classify(error).kind == .authFailed)
    }

    @Test func otherHostLevelURLCodesStayOther() {
        for code in [URLError.Code.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut] {
            #expect(NimbusError.classify(URLError(code)).kind == .other)
        }
    }

    @Test func connectionRefusedIsNetwork() {
        #expect(NimbusError.classify(POSIXError(.ECONNREFUSED)).kind == .network)
        #expect(NimbusError.classify(POSIXError(.ENETUNREACH)).kind == .network)
        // Bridged the way Foundation hands them over.
        #expect(NimbusError.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ECONNREFUSED.rawValue))).kind == .network)
    }

    @Test func otherPOSIXCodesStayOther() {
        #expect(NimbusError.classify(POSIXError(.EHOSTUNREACH)).kind == .other)
        #expect(NimbusError.classify(POSIXError(.EHOSTDOWN)).kind == .other)
    }

    /// Nimbus's own messages got `.other` from their English text before
    /// classification stopped reading it; they keep it by type.
    @Test func ownErrorsKeepTheirKind() {
        let errors: [Error] = [
            BrowserActionError.fixedTopLevelDelete, BrowserActionError.fixedTopLevelRename,
            BrowserActionError.fixedTopLevelCreate,
            MountError.invalidMountPoint("Must be an absolute path"),
            MountError.invalidMountPoint("Must not contain '..'"),
            MountError.invalidMountPoint("Must be under home directory"),
            MountError.noAvailablePort, MountError.serverStartTimeout,
            ConfigEncryptionError.keychain(""), ConfigEncryptionError.configNotFound,
            ConfigEncryptionError.rclone(""), ConfigEncryptionError.notApplied,
            ExternalStorage.Unavailable(volumeName: "Backup", reason: "the drive isn't connected."),
            ExternalStorage.Unavailable(volumeName: "Backup", reason: ExternalStorage.Problem.readOnly.explanation),
            StuckWalkError(),
            CacheStoreError.unavailable, CacheStoreError.notDirectory,
        ]
        for error in errors {
            #expect(NimbusError.classify(error).kind == .other, "\(error)")
        }
    }

    /// "Network drives can't hold Finder drives." said "network" in English.
    @Test func networkDriveRefusalIsNetwork() {
        let error = ExternalStorage.Unavailable(volumeName: "Backup", reason: ExternalStorage.Problem.network.explanation)
        #expect(NimbusError.classify(error).kind == .network)
    }

    @Test func equatableSameKindAndMessage() {
        let a = NimbusError(kind: .authFailed, message: "401")
        let b = NimbusError(kind: .authFailed, message: "401")
        #expect(a == b)
    }

    @Test func equatableDifferentKind() {
        let a = NimbusError(kind: .authFailed, message: "x")
        let b = NimbusError(kind: .network, message: "x")
        #expect(a != b)
    }
}

private struct SpanishError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}
