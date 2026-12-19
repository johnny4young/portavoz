import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app
@testable import PortavozTestSupport

final class RecordingLevelBufferTests: XCTestCase {
    func testBurstKeepsOnePendingSnapshotAndSchedulesOneDrain() throws {
        var buffer = RecordingLevelBuffer()
        let generation = try XCTUnwrap(buffer.submit(
            sample(channel: .microphone, peak: 0.1)))

        for index in 1..<100 {
            XCTAssertNil(buffer.submit(sample(
                channel: .microphone,
                peak: Float(index) / 100)))
        }

        XCTAssertEqual(buffer.pendingValueCount, 1)
        XCTAssertTrue(buffer.isDeliveryScheduled)
        let snapshot = try XCTUnwrap(buffer.drain(generation: generation))
        XCTAssertEqual(snapshot.microphoneLevel ?? 0, 0.99, accuracy: 0.0001)
        XCTAssertEqual(buffer.pendingValueCount, 0)
        XCTAssertFalse(buffer.isDeliveryScheduled)
    }

    func testDiagnosticsStillIngestEveryCoalescedRawSample() throws {
        var buffer = RecordingLevelBuffer()
        let generation = try XCTUnwrap(buffer.submit(
            sample(channel: .microphone, peak: 0.01)))
        for _ in 1...150 {
            _ = buffer.submit(sample(channel: .microphone, peak: 0.01))
        }
        for _ in 0...500 {
            _ = buffer.submit(sample(channel: .system, rms: 0))
        }

        let snapshot = try XCTUnwrap(buffer.drain(generation: generation))
        XCTAssertTrue(snapshot.microphoneIsLow)
        XCTAssertTrue(snapshot.hasSystemSamples)
        XCTAssertTrue(snapshot.systemAudioIsMissing)
    }

    func testGlobalCaptureIsSuggestedForAWrongTapButNotForAPause() throws {
        func snapshot(heardFirst: Bool, silence: TimeInterval) throws -> RecordingLevelSnapshot {
            var buffer = RecordingLevelBuffer()
            let generation = try XCTUnwrap(buffer.submit(sample(channel: .microphone, peak: 0.25)))
            if heardFirst {
                for _ in 0..<600 { _ = buffer.submit(sample(channel: .system, peak: 0.3, rms: 0.12)) }
            }
            for _ in 0..<600 { _ = buffer.submit(sample(channel: .system, rms: 0, duration: silence / 600)) }
            return try XCTUnwrap(buffer.drain(generation: generation))
        }
        XCTAssertTrue(try snapshot(heardFirst: false, silence: 6).suggestsGlobalCapture)
        let pause = try snapshot(heardFirst: true, silence: 6)
        XCTAssertTrue(pause.systemAudioIsMissing)
        XCTAssertFalse(pause.suggestsGlobalCapture)
        XCTAssertTrue(try snapshot(heardFirst: true, silence: 120).suggestsGlobalCapture)
    }

    func testHardwareMutedZeroBuffersNeverTriggerLowMicrophoneWarning() throws {
        var buffer = RecordingLevelBuffer()
        let generation = try XCTUnwrap(buffer.submit(
            sample(channel: .microphone, peak: 0.25)))
        for _ in 1...40 {
            _ = buffer.submit(sample(channel: .microphone, peak: 0.25))
        }
        // Sustained exact-zero buffers from a hardware mute or noise gate.
        for _ in 1...400 {
            _ = buffer.submit(sample(channel: .microphone, peak: 0))
            _ = buffer.submit(sample(channel: .system, peak: 0.3, rms: 0.12))
        }

        let snapshot = try XCTUnwrap(buffer.drain(generation: generation))
        XCTAssertFalse(snapshot.microphoneIsLow)
        XCTAssertFalse(snapshot.microphoneIsSpeaking)
        XCTAssertFalse(snapshot.systemAudioIsMissing)
    }

    func testOneCeilingPeakDoesNotReportClipping() throws {
        var buffer = RecordingLevelBuffer()
        let generation = try XCTUnwrap(buffer.submit(
            sample(channel: .system, peak: 1, rms: 0.4)))
        for _ in 1...300 {
            _ = buffer.submit(sample(channel: .system, peak: 0.8, rms: 0.4))
        }

        let snapshot = try XCTUnwrap(buffer.drain(generation: generation))
        XCTAssertFalse(snapshot.systemAudioIsClipping)
    }

    func testSustainedCeilingReportsClippingAndCleanAudioRecovers() throws {
        var buffer = RecordingLevelBuffer()
        let generation = try XCTUnwrap(buffer.submit(
            sample(channel: .system, peak: 1, rms: 0.4)))
        for _ in 1..<200 {
            _ = buffer.submit(sample(channel: .system, peak: 1, rms: 0.4))
        }

        var snapshot = try XCTUnwrap(buffer.drain(generation: generation))
        XCTAssertTrue(snapshot.systemAudioIsClipping)

        let recoveryGeneration = try XCTUnwrap(buffer.submit(
            sample(channel: .system, peak: 0.8, rms: 0.4)))
        for _ in 1...400 {
            _ = buffer.submit(sample(channel: .system, peak: 0.8, rms: 0.4))
        }
        snapshot = try XCTUnwrap(buffer.drain(generation: recoveryGeneration))
        XCTAssertFalse(snapshot.systemAudioIsClipping)
    }

    func testCeilingPolicyUsesCapturedTimeAcrossCallbackSizes() {
        for duration in [0.005, 0.02, 0.2] {
            var detector = SustainedCeilingDetector()
            let count = Int(ceil(
                SustainedCeilingDetector.minimumObservedDuration / duration))
            for _ in 0..<count {
                _ = detector.observe(peak: 1, duration: duration)
            }
            XCTAssertTrue(
                detector.isClipping,
                "callback duration \(duration) must not change the threshold")
        }
    }

    func testInvalidDurationDoesNotAdvanceCeilingPolicy() {
        var detector = SustainedCeilingDetector()
        let invalidDurations: [TimeInterval] = [
            0, -.infinity, .infinity, .nan,
        ]
        for duration in invalidDurations {
            XCTAssertFalse(detector.observe(peak: 1, duration: duration))
        }
        XCTAssertFalse(detector.isClipping)
    }

    func testCancelFencesScheduledAndFutureDelivery() throws {
        var buffer = RecordingLevelBuffer()
        let staleGeneration = try XCTUnwrap(buffer.submit(
            sample(channel: .microphone, peak: 0.4)))

        buffer.cancel()

        XCTAssertFalse(buffer.acceptsSubmissions)
        XCTAssertNil(buffer.drain(generation: staleGeneration))
        XCTAssertNil(buffer.submit(sample(channel: .microphone, peak: 0.8)))
        XCTAssertEqual(buffer.pendingValueCount, 0)
    }

    func testSnapshotCarriesTheCallEndedQuestionUntilKeepRecording() throws {
        var buffer = RecordingLevelBuffer()
        let generation = try XCTUnwrap(buffer.submit(
            sample(channel: .system, rms: 0.05, duration: 30)))
        _ = buffer.submit(sample(channel: .system, rms: 0, duration: 200))

        guard case .asking = try XCTUnwrap(buffer.drain(generation: generation)).callEnd else {
            return XCTFail("quiet after remote speech must ask")
        }

        buffer.keepRecording()
        let next = try XCTUnwrap(buffer.submit(sample(channel: .system, rms: 0, duration: 1)))
        XCTAssertEqual(buffer.drain(generation: next)?.callEnd, .listening)
    }

    private func sample(
        channel: AudioChannel,
        peak: Float = 0,
        rms: Float = 0,
        duration: TimeInterval = 0.01
    ) -> PersistedAudioLevel {
        PersistedAudioLevel(
            channel: channel,
            peak: peak,
            rms: rms,
            timestamp: 0,
            duration: duration)
    }
}

@MainActor
final class RecordingLevelRelayTests: XCTestCase {
    func testRelayPublishesOneLatestSnapshotPerCadenceWindow() async throws {
        let probe = RecordingLevelDeliveryProbe()
        let sleep = ControlledTestSleep()
        let relay = RecordingLevelRelay(
            cadence: .milliseconds(10),
            sleep: { try await sleep.wait(for: $0) },
            delivery: { probe.record($0) })

        for index in 0..<100 {
            relay.submit(PersistedAudioLevel(
                channel: .microphone,
                peak: Float(index) / 100,
                rms: 0,
                timestamp: TimeInterval(index),
                duration: 0.01))
        }
        let firstSleepStarted = await sleep.waitUntilCallCount(1)
        let firstDuration = await sleep.requestedDuration(at: 0)
        let firstSleepResumed = await sleep.resumeCall(at: 0)
        let firstSnapshotArrived = await probe.waitUntilSnapshotCount(1)
        XCTAssertTrue(firstSleepStarted)
        XCTAssertEqual(firstDuration, .milliseconds(10))
        XCTAssertTrue(firstSleepResumed)
        XCTAssertTrue(firstSnapshotArrived)

        XCTAssertEqual(probe.snapshots.count, 1)
        XCTAssertEqual(
            probe.snapshots.first?.microphoneLevel ?? 0,
            0.99,
            accuracy: 0.0001)

        relay.submit(PersistedAudioLevel(
            channel: .microphone,
            peak: 0.5,
            rms: 0,
            timestamp: 100,
            duration: 0.01))
        let secondSleepStarted = await sleep.waitUntilCallCount(2)
        let secondSleepResumed = await sleep.resumeCall(at: 1)
        let secondSnapshotArrived = await probe.waitUntilSnapshotCount(2)
        XCTAssertTrue(secondSleepStarted)
        XCTAssertTrue(secondSleepResumed)
        XCTAssertTrue(secondSnapshotArrived)
        XCTAssertEqual(probe.snapshots.count, 2)
    }
}

@MainActor
private final class RecordingLevelDeliveryProbe {
    private(set) var snapshots: [RecordingLevelSnapshot] = []
    private let events = MainActorTestEvents()

    func record(_ snapshot: RecordingLevelSnapshot) {
        snapshots.append(snapshot)
        events.signal()
    }

    func waitUntilSnapshotCount(_ expected: Int) async -> Bool {
        await events.waitUntil { snapshots.count >= expected }
    }
}

@MainActor
final class RecordingMicrophoneMuteTests: XCTestCase {
    private let lowAndSpeaking = RecordingLevelSnapshot(
        microphoneLevel: 0.01, microphoneIsLow: true, microphoneIsSpeaking: true)

    func testMutedMicrophoneNeverShowsTheLowWarningOrSpeaks() async {
        let controller = RecordingController()
        controller.setMicMuted(true)
        controller.applyRecordingLevels(lowAndSpeaking)

        XCTAssertFalse(controller.micLevelLow)
        XCTAssertFalse(controller.liveVoices.youSpeaking)

        controller.setMicMuted(false)
        controller.applyRecordingLevels(lowAndSpeaking)
        XCTAssertTrue(controller.micLevelLow)
        XCTAssertTrue(controller.liveVoices.youSpeaking)
    }

    func testMutingClearsALowWarningWithoutWaitingForTheNextSnapshot() async {
        let controller = RecordingController()
        controller.applyRecordingLevels(lowAndSpeaking)
        XCTAssertTrue(controller.micLevelLow)

        controller.setMicMuted(true)

        XCTAssertFalse(controller.micLevelLow)
        XCTAssertFalse(controller.liveVoices.youSpeaking)
    }

    func testInitialOffset248sPaddingBurstCoalescesIntoSingleDrainAndNeverStartedKeepsHealthClean() async throws {
        var buffer = RecordingLevelBuffer()
        let firstGeneration = try XCTUnwrap(buffer.submit(PersistedAudioLevel(
            channel: .system, peak: 0, rms: 0, timestamp: 0, duration: 4096.0 / 48_000.0)))
        for index in 1..<2_900 {
            XCTAssertNil(buffer.submit(PersistedAudioLevel(
                channel: .system,
                peak: 0,
                rms: 0,
                timestamp: Double(index) * (4096.0 / 48_000.0),
                duration: 4096.0 / 48_000.0)))
        }
        XCTAssertEqual(buffer.pendingValueCount, 1)
        XCTAssertTrue(buffer.isDeliveryScheduled)
        let snapshot = try XCTUnwrap(buffer.drain(generation: firstGeneration))
        XCTAssertTrue(snapshot.hasSystemSamples)
        XCTAssertEqual(buffer.pendingValueCount, 0)

        let controller = RecordingController()
        controller.receiveCaptureHealth(.neverStarted(channel: .system, secondsWaiting: 8))
        XCTAssertEqual(controller.systemCaptureHealth, .healthy)
    }
}
