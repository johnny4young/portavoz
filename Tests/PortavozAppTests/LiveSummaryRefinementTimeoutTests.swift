import IntelligenceKit
import PortavozCore
import XCTest
@testable import portavoz_app

final class LiveSummaryRefinementTimeoutTests: XCTestCase {
    func testReturnsProviderValueBeforeDeadline() async throws {
        let value = try await withLiveSummaryRefinementTimeout(.seconds(1)) {
            "refined"
        }

        XCTAssertEqual(value, "refined")
    }

    func testTimeoutCancelsCooperativeProviderWithoutWaitingForItsDelay() async {
        let clock = ContinuousClock()
        let started = clock.now

        do {
            _ = try await withLiveSummaryRefinementTimeout(.milliseconds(10)) {
                try await Task.sleep(for: .seconds(5))
                return "late"
            }
            XCTFail("the timeout must win")
        } catch is LiveSummaryRefinementTimeoutError {
            let elapsed = started.duration(to: clock.now)
            XCTAssertLessThan(elapsed, .milliseconds(500))
        } catch {
            XCTFail("unexpected timeout result: \(error)")
        }
    }

    func testParentCancellationRemainsCancellation() async {
        let task = Task {
            try await withLiveSummaryRefinementTimeout(.seconds(5)) {
                try await Task.sleep(for: .seconds(5))
                return "late"
            }
        }
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("cancelled refinement must not publish")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("parent cancellation changed type: \(error)")
        }
    }

    @MainActor
    func testExtractiveCheckpointPreservesRefinedSummaryUntilOutageLag() async {
        let controller = RecordingController()
        let meetingID = MeetingID()
        let first = makeCheckpoint(meetingID: meetingID, count: 1, markdown: "Initial raw checkpoint")
        controller.publishLiveSummaryCheckpoint(first, window: [])
        XCTAssertEqual(controller.liveSummary, "Initial raw checkpoint")
        XCTAssertTrue(controller.liveSummaryIsExtractive)

        let refined = "Refined live summary highlighting the agreed rollout decision, owners, and Friday delivery target."
        let applied = controller.applyLiveSummaryRefinement(
            refined,
            extractCount: 1,
            sourceRevision: controller.liveSummarySourceRevision)
        XCTAssertTrue(applied)
        XCTAssertFalse(controller.liveSummaryIsExtractive)

        // Only 2 extracts ahead: refined summary stays protected.
        let second = makeCheckpoint(meetingID: meetingID, count: 3, markdown: "Raw checkpoint with three extracts")
        controller.publishLiveSummaryCheckpoint(second, window: [])
        XCTAssertEqual(controller.liveSummary, refined)
        XCTAssertFalse(controller.liveSummaryIsExtractive)

        // 3+ extracts ahead (provider outage): extractive fallback takes over so live view stays fresh.
        let fourth = makeCheckpoint(
            meetingID: meetingID,
            count: 4,
            markdown: "Updated raw checkpoint covering four extracts after refinement stalled.")
        controller.publishLiveSummaryCheckpoint(fourth, window: [])
        XCTAssertEqual(
            controller.liveSummary,
            "Updated raw checkpoint covering four extracts after refinement stalled.")
        XCTAssertTrue(controller.liveSummaryIsExtractive)
    }

    @MainActor
    func testInvalidateLiveSummarySourceBumpsRevisionAndRejectsStaleRefinement() async {
        let controller = RecordingController()
        let meetingID = MeetingID()
        let initialRevision = controller.liveSummarySourceRevision
        controller.publishLiveSummaryCheckpoint(
            makeCheckpoint(meetingID: meetingID, count: 1, markdown: "Checkpoint"),
            window: [])
        XCTAssertNotNil(controller.liveSummaryCheckpoint)

        controller.invalidateLiveSummarySource()

        XCTAssertEqual(controller.liveSummarySourceRevision, initialRevision + 1)
        XCTAssertNil(controller.liveSummaryCheckpoint)
        XCTAssertTrue(controller.summarizedCaptionIDs.isEmpty)
        XCTAssertEqual(controller.liveSummaryRefinedExtractCount, 0)
        XCTAssertFalse(controller.applyLiveSummaryRefinement(
            "Stale refinement from before destructive invalidation must not publish.",
            extractCount: 1,
            sourceRevision: initialRevision))
    }

    private func makeCheckpoint(
        meetingID: MeetingID,
        count: Int,
        markdown: String
    ) -> DeterministicLiveSummaryCheckpoint {
        let extracts = (0..<count).map { index in
            DeterministicLiveSummaryCheckpoint.Extract(
                id: UUID(),
                meetingID: meetingID,
                speakerID: nil,
                speakerLabel: "You",
                channel: .microphone,
                text: "Extract \(index)",
                language: "en",
                startTime: TimeInterval(index * 10),
                endTime: TimeInterval(index * 10 + 5),
                relevance: 2)
        }
        return DeterministicLiveSummaryCheckpoint(
            extracts: extracts,
            markdown: markdown,
            targetLanguage: "en")
    }
}
