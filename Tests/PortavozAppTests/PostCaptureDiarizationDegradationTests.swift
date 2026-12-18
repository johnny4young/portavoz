import Foundation
import XCTest

@testable import portavoz_app

@MainActor
final class PostCaptureDiarizationDegradationTests: XCTestCase {
    private struct ModelFailure: Error {}

    func testAModelFailureDegradesToTheFallback() async throws {
        let turns = try await AppPostCaptureProcessingCapabilities.degradingModelFailure(to: [Int]()) {
            throw ModelFailure()
        }
        XCTAssertEqual(turns, [])
    }

    /// A cancelled pass must not be committed as a meeting with no speakers.
    func testCancellationIsNeverDegradedToNoSpeakers() async {
        do {
            _ = try await AppPostCaptureProcessingCapabilities.degradingModelFailure(to: [Int]()) {
                throw CancellationError()
            }
            XCTFail("cancellation became an empty diarization")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testAFailureAfterCancellationIsReportedAsCancellation() async {
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AppPostCaptureProcessingCapabilities.degradingModelFailure(to: [Int]()) {
                throw ModelFailure()
            }
        }
        do {
            _ = try await task.value
            XCTFail("a cancelled pass became an empty diarization")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
