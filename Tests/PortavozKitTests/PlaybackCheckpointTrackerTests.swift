@testable import ApplicationKit
import XCTest

final class PlaybackCheckpointTrackerTests: XCTestCase {
    func testNothingIsSavedBeforePlaybackStarts() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didSeek(at: 0, from: 0, to: 1)
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 5))
        XCTAssertFalse(tracker.hasPlayed)
    }

    func testPauseSavesAtOnce() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didPlay(at: 0, from: 0)
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: true, reachedEnd: false, at: 0))
        XCTAssertTrue(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 1))
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 2))
    }

    func testPlaybackSavesPeriodically() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didPlay(at: 100, from: 0)
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: true, reachedEnd: false, at: 109.8))
        XCTAssertTrue(tracker.shouldCheckpoint(isPlaying: true, reachedEnd: false, at: 110))
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: true, reachedEnd: false, at: 115))
        XCTAssertTrue(tracker.shouldCheckpoint(isPlaying: true, reachedEnd: false, at: 120))
    }

    func testASeekSavesOnceItSettles() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didPlay(at: 0, from: 0)
        _ = tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 0)
        tracker.didSeek(at: 1, from: 0, to: 1)
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 1.4))
        tracker.didSeek(at: 1.6, from: 0, to: 1)  // still dragging
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 2.4))
        XCTAssertTrue(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 2.6))
        XCTAssertFalse(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: false, at: 4))
    }

    func testReachingTheEndSaves() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didPlay(at: 0, from: 0)
        _ = tracker.shouldCheckpoint(isPlaying: true, reachedEnd: false, at: 0)
        XCTAssertTrue(tracker.shouldCheckpoint(isPlaying: false, reachedEnd: true, at: 3))
    }

    func testListeningThroughToTheEndIsHeard() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didPlay(at: 0, from: 0)
        tracker.didSeek(at: 1, from: 500, to: 485)  // jumping back keeps the run
        XCTAssertTrue(tracker.finishRun(duration: 600))
    }

    func testJumpingNearTheEndIsNotHeard() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didPlay(at: 0, from: 0)
        tracker.didSeek(at: 1, from: 30, to: 590)
        XCTAssertFalse(tracker.finishRun(duration: 600))
        tracker.didPlay(at: 2, from: 0)
        XCTAssertTrue(tracker.finishRun(duration: 600), "the next run starts where playback restarts")
    }

    func testShortMeetingsNeedHalfTheirLength() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didSeek(at: 0, from: 0, to: 25)
        tracker.didPlay(at: 0, from: 25)
        XCTAssertFalse(tracker.finishRun(duration: 40))
        tracker.didSeek(at: 1, from: 0, to: 20)
        XCTAssertTrue(tracker.finishRun(duration: 40))
    }

    func testAFocusedVoiceIsNotHeard() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didPlay(at: 0, from: 0)
        tracker.didChangeFocus(true, at: 10)
        XCTAssertFalse(tracker.finishRun(duration: 600))

        tracker.didPlay(at: 1, from: 0)
        tracker.didChangeFocus(false, at: 580)
        XCTAssertFalse(tracker.finishRun(duration: 600), "listening to everyone restarts where focus ended")
    }

    func testResumingASavedPositionContinuesListening() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didResume()
        tracker.didPlay(at: 0, from: 590)
        XCTAssertTrue(tracker.finishRun(duration: 600))
    }

    func testPlayingFromTheEndRestartsTheRunAtTheTop() {
        var tracker = PlaybackCheckpointTracker()
        tracker.didSeek(at: 0, from: 0, to: 600)
        tracker.didPlay(at: 1, from: 0)
        XCTAssertTrue(tracker.finishRun(duration: 600))
    }

    func testAnAudioReloadKeepsTheRun() {
        var browsed = PlaybackCheckpointTracker()
        browsed.didSeek(at: 0, from: 0, to: 590)
        var reloaded = PlaybackCheckpointTracker()
        reloaded.continueRun(from: browsed)
        reloaded.didPlay(at: 1, from: 590)
        XCTAssertFalse(reloaded.finishRun(duration: 600))
    }
}
