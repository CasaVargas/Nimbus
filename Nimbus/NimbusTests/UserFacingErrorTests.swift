import Testing
import Foundation
@testable import Nimbus
@testable import RcloneKit

@Suite("UserFacingError")
struct UserFacingErrorTests {
    private struct Plain: LocalizedError {
        var errorDescription: String? { "Line one\nLine two" }
    }

    @Test func everyRcloneErrorReadsAsBefore() {
        let errors: [RcloneError] = [
            .serverNotRunning,
            .requestFailed(status: 500, message: "boom"),
            .requestFailed(status: 500, message: RcloneError.jobFailedMessage),
            .requestFailed(status: 500, message: RcloneError.searchFailedMessage),
            .invalidResponse,
            .decodingError("bad key"),
        ]
        for e in errors {
            #expect(UserFacingError.text(e) == e.localizedDescription)
        }
    }

    @Test func jobLostReadsAsBefore() {
        let e = RcloneJobLostError(jobID: 7)
        #expect(UserFacingError.text(e) == e.localizedDescription)
        #expect(UserFacingError.text(e) == "rclone job 7 no longer exists")
    }

    @Test func constantsKeepTheirWords() {
        #expect(RcloneError.jobFailedMessage == "Job failed")
        #expect(RcloneError.searchFailedMessage == "Search failed")
        #expect(UserFacingError.text(RcloneError.requestFailed(status: 500, message: RcloneError.jobFailedMessage))
                == "Request failed (500): Job failed")
    }

    @Test func payloadStaysVerbatim() {
        let e = RcloneError.requestFailed(status: 500, message: "100% of %@ failed")
        #expect(UserFacingError.text(e) == "Request failed (500): 100% of %@ failed")
    }

    @Test func firstLineTakesTheFirstLine() {
        #expect(UserFacingError.firstLine(Plain()) == "Line one")
        #expect(UserFacingError.firstLine(RcloneError.requestFailed(status: 1, message: "a\nb")) == "Request failed (1): a")
    }

    @Test func otherLocalizedErrorsPassThrough() {
        #expect(UserFacingError.text(Plain()) == "Line one\nLine two")
    }
}
