import ApplicationKit
import IntegrationsKit
import PortavozCore
import XCTest

@testable import portavoz_app
import PortavozDesignKit

final class PVStatusTests: XCTestCase {
    func testFailuresShowTheErrorGlyphWhereverTheyAppear() {
        XCTAssertEqual(SkillExecutionState.failed.status, .error)
        XCTAssertEqual(SkillControlCenterReceiptEventKind.failed.status, .error)
        XCTAssertEqual(SemanticSearchPreparationModel.Phase.failed.status, .error)
        XCTAssertEqual(RecordingSystemCaptureHealth.failed.status, .error)
        XCTAssertEqual(RecordingNotice.Severity.error.status, .error)
    }

    func testCompletionIsTheOnlyGreenState() {
        XCTAssertEqual(SkillExecutionState.succeeded.status.tone, .done)
        XCTAssertEqual(PrivacyReceiptStatus.allContentStayedOnDevice.status.tone, .done)
        XCTAssertEqual(CloudMeetingSyncPhase.synchronized.status.tone, .done)
        XCTAssertEqual(CommitmentRadarActivity.completed.tone, .done)
        for phase in [CloudMeetingSyncPhase.localOnly, .pending, .paused, .retrying] {
            XCTAssertNotEqual(phase.status.tone, .done, "\(phase)")
        }
        XCTAssertEqual(CloudMeetingSyncPhase.failed.status.tone, .attention)

        var succeeded = BackgroundWorkSnapshot.idle(.recovery)
        succeeded.lastOutcome = .succeeded
        XCTAssertEqual(succeeded.status, .quiet(PVSymbol.success))
        XCTAssertEqual(BackgroundWorkSnapshot.idle(.recovery).status, .quiet("circle"))
    }

    func testWorkUnderWayIsActiveNotAttention() {
        XCTAssertEqual(SkillExecutionState.executing.status.tone, .attention, "an interrupted run needs review")
        XCTAssertEqual(SemanticSearchPreparationModel.Phase.preparing.status, .working)
        var running = BackgroundWorkSnapshot.idle(.processing)
        running.phase = .running
        XCTAssertEqual(running.status, .working)
    }

    func testAttentionKeepsAGlyphApartFromSuccess() {
        XCTAssertNotEqual(PVStatus.warning.symbol, PVStatus.success.symbol)
        XCTAssertNotEqual(PVStatus.error.symbol, PVStatus.warning.symbol)
        XCTAssertEqual(RecordingSystemCaptureHealth.recovered.status, .success)
        XCTAssertEqual(RecordingSystemCaptureHealth.recovering(attempt: 1, secondsWithoutFrames: 4).status, .warning)
    }
}
