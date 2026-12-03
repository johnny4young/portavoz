import PortavozCore
import XCTest
@testable import portavoz_app

final class SpeakerNamingWorkloadTests: XCTestCase {
    func testNamingAfterCaptureRunsInTheBackgroundAndWaitsOutACapture() {
        let workload = SpeakerNamingWorkload.postCapture

        XCTAssertEqual(workload.priority, .background)
        XCTAssertEqual(workload.workloadClass, .postCapture)
        for kind in [ResourceWorkloadKind.speakerDiarization, .languageInference] {
            for state in [ResourceCaptureState.starting, .active, .stopping] {
                XCTAssertFalse(workload.mayStart(kind, captureState: state), "\(kind) during \(state)")
            }
            XCTAssertTrue(workload.mayStart(kind, captureState: .inactive), "\(kind)")
        }
    }

    func testSuggestNamesKeepsInteractivePriority() {
        let workload = SpeakerNamingWorkload.interactive

        XCTAssertEqual(workload.priority, .interactive)
        XCTAssertEqual(workload.workloadClass, .userInitiated)
    }
}
