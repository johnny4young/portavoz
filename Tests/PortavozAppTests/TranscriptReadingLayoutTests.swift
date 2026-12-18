import PortavozCore
import XCTest

@testable import portavoz_app

final class TranscriptReadingLayoutTests: XCTestCase {
    func testPreferredModeUsesInclusiveEagerItemLimit() {
        XCTAssertEqual(
            TranscriptReadingLayout.ContainerModeLock.preferredMode(forItemCount: 0),
            .eager)
        XCTAssertEqual(
            TranscriptReadingLayout.ContainerModeLock.preferredMode(
                forItemCount: TranscriptReadingLayout.eagerItemLimit),
            .eager)
        XCTAssertEqual(
            TranscriptReadingLayout.ContainerModeLock.preferredMode(
                forItemCount: TranscriptReadingLayout.eagerItemLimit + 1),
            .lazy)
    }

    func testCrossingThresholdUpwardWithinSameRevisionKeepsLockedEagerMode() {
        let meetingID = MeetingID()
        var lock = TranscriptReadingLayout.ContainerModeLock()

        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 195), .eager)
        XCTAssertEqual(lock.lockedMode, .eager)

        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 1, itemCount: 205), .eager)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 205), .eager)

        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 1, itemCount: 195), .eager)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 195), .eager)
    }

    func testCrossingThresholdDownwardWithinSameRevisionKeepsLockedLazyMode() {
        let meetingID = MeetingID()
        var lock = TranscriptReadingLayout.ContainerModeLock()

        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 205), .lazy)
        XCTAssertEqual(lock.lockedMode, .lazy)

        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 1, itemCount: 195), .lazy)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 195), .lazy)

        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 1, itemCount: 205), .lazy)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 205), .lazy)
    }

    func testEmptyInitialContentDoesNotPrematurelyLockEagerMode() {
        let meetingID = MeetingID()
        var lock = TranscriptReadingLayout.ContainerModeLock()

        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 0), .eager)
        XCTAssertNil(lock.lockedMode, "empty loading state must wait for real items before locking")

        // Synchronous read on the frame content arrives picks lazy immediately.
        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 1, itemCount: 230), .lazy)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 230), .lazy)
        XCTAssertEqual(lock.lockedMode, .lazy)

        // Dropping back under 200 items keeps the locked lazy container.
        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 1, itemCount: 190), .lazy)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 190), .lazy)
    }

    func testTranscriptRevisionChangeReevaluatesLockForRefinedTranscript() {
        let meetingID = MeetingID()
        var lock = TranscriptReadingLayout.ContainerModeLock()

        // Long transcript replaced by a tiny refined transcript switches back to eager,
        // preventing the D704 lazy-stack estimation loop on a handful of rows.
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 250), .lazy)
        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 2, itemCount: 4), .eager)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 2, itemCount: 4), .eager)

        // Short transcript replaced by a long refined transcript switches to lazy so
        // eager layout does not grow without bound.
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 2, itemCount: 150), .eager)
        XCTAssertEqual(lock.mode(forMeetingID: meetingID, transcriptRevision: 3, itemCount: 500), .lazy)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 3, itemCount: 500), .lazy)
    }

    func testSwitchingMeetingResetsLockAndRecomputesSynchronously() {
        let shortMeeting = MeetingID()
        let longMeeting = MeetingID()
        let loadingMeeting = MeetingID()
        var lock = TranscriptReadingLayout.ContainerModeLock()

        XCTAssertEqual(lock.update(meetingID: shortMeeting, transcriptRevision: 1, itemCount: 180), .eager)
        XCTAssertEqual(lock.update(meetingID: shortMeeting, transcriptRevision: 1, itemCount: 220), .eager)

        // Before update runs, synchronous mode(...) ignores the old meeting's lock.
        XCTAssertEqual(lock.mode(forMeetingID: longMeeting, transcriptRevision: 1, itemCount: 250), .lazy)
        XCTAssertEqual(lock.update(meetingID: longMeeting, transcriptRevision: 1, itemCount: 250), .lazy)
        XCTAssertEqual(lock.update(meetingID: longMeeting, transcriptRevision: 1, itemCount: 170), .lazy)

        // Switching to a meeting with 0 items clears the lock until its content arrives.
        XCTAssertEqual(lock.update(meetingID: loadingMeeting, transcriptRevision: 1, itemCount: 0), .eager)
        XCTAssertNil(lock.lockedMode)
        XCTAssertEqual(lock.update(meetingID: loadingMeeting, transcriptRevision: 1, itemCount: 150), .eager)
        XCTAssertEqual(lock.update(meetingID: loadingMeeting, transcriptRevision: 1, itemCount: 240), .eager)
    }

    func testTemporarilyHidingAllLinesDoesNotUnlockCurrentRevision() {
        let meetingID = MeetingID()
        var lock = TranscriptReadingLayout.ContainerModeLock()

        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 240), .lazy)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 0), .lazy)
        XCTAssertEqual(lock.update(meetingID: meetingID, transcriptRevision: 1, itemCount: 120), .lazy)
    }
}
