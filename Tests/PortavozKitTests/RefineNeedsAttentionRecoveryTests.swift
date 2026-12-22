import Foundation
import PortavozCore
import StorageKit
import XCTest

final class RefineNeedsAttentionRecoveryTests: XCTestCase {
    func testRefineClearsNeedsAttentionForRecoveredMeetingWithZeroProcessingJobs() async throws {
        let store = try MeetingStore.inMemory()
        let started = Date(timeIntervalSince1970: 1_766_330_000)
        var meeting = Meeting(
            title: "Recovered standup",
            startedAt: started,
            endedAt: started.addingTimeInterval(300),
            lifecycleState: .needsAttention,
            lastProcessingError: "transcription.empty")
        try await store.save(meeting)

        let speaker = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .microphone,
            text: "Refined transcript line.",
            startTime: 0,
            endTime: 4,
            confidence: 0.95,
            isFinal: true)

        try await store.applyRefinedCast(
            for: meeting.id,
            expectedTranscriptRevision: 0,
            language: "en",
            speakers: [speaker],
            segments: [segment])

        let fetched = try await store.detail(meeting.id)
        let detail = try XCTUnwrap(fetched)
        meeting = detail.meeting
        XCTAssertEqual(meeting.lifecycleState, .ready)
        XCTAssertNil(meeting.lastProcessingError)
        XCTAssertEqual(meeting.transcriptRevision, 1)
    }

    func testRefinePreservesCapturePublicationFailure() async throws {
        let store = try MeetingStore.inMemory()
        let started = Date(timeIntervalSince1970: 1_766_330_000)
        let meeting = Meeting(
            title: "Incomplete capture",
            startedAt: started,
            endedAt: started.addingTimeInterval(120),
            lifecycleState: .needsAttention,
            lastProcessingError: "capture.publication.failed")
        try await store.save(meeting)

        let speaker = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .microphone,
            text: "Partial audio text.",
            startTime: 0,
            endTime: 3,
            confidence: 0.9,
            isFinal: true)

        try await store.applyRefinedCast(
            for: meeting.id,
            expectedTranscriptRevision: 0,
            language: "en",
            speakers: [speaker],
            segments: [segment])

        let fetched = try await store.detail(meeting.id)
        let detail = try XCTUnwrap(fetched)
        XCTAssertEqual(detail.meeting.lifecycleState, .needsAttention)
        XCTAssertEqual(detail.meeting.lastProcessingError, "capture.publication.failed")
    }

    func testRefineCancelsFailedTranscriptionJobAndReconcilesToReady() async throws {
        let store = try MeetingStore.inMemory()
        let started = Date(timeIntervalSince1970: 1_766_330_000)
        let meeting = Meeting(
            title: "Failed initial transcription",
            startedAt: started,
            endedAt: started.addingTimeInterval(180),
            lifecycleState: .needsAttention,
            lastProcessingError: "transcription.failed")
        try await store.save(meeting)

        _ = try await store.enqueueProcessingJobs(
            for: meeting.id,
            requests: [
                ProcessingJobRequest(
                    kind: .transcription,
                    inputFingerprint: "fp-transcribe-1",
                    priority: 30,
                    maxAttempts: 1)
            ],
            at: started)
        let claimedJob = try await store.claimPostCaptureJob(
            kinds: [.transcription],
            owner: "worker-1",
            leaseDuration: 60,
            at: started)
        let claimed = try XCTUnwrap(claimedJob)
        try await store.failPostCaptureJob(
            claimed.id,
            owner: "worker-1",
            failure: ProcessingJobFailure(code: "transcription.failed", message: "boom"),
            retryAt: nil,
            at: started.addingTimeInterval(5))

        let beforeFetched = try await store.detail(meeting.id)
        let before = try XCTUnwrap(beforeFetched)
        XCTAssertEqual(before.meeting.lifecycleState, .needsAttention)

        let speaker = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .microphone,
            text: "Recovered via Whisper refine.",
            startTime: 0,
            endTime: 4,
            confidence: 0.95,
            isFinal: true)

        try await store.applyRefinedCast(
            for: meeting.id,
            expectedTranscriptRevision: before.meeting.transcriptRevision,
            language: "en",
            speakers: [speaker],
            segments: [segment])

        let afterFetched = try await store.detail(meeting.id)
        let after = try XCTUnwrap(afterFetched)
        XCTAssertEqual(after.meeting.lifecycleState, .ready)
        XCTAssertNil(after.meeting.lastProcessingError)
    }

    func testRefinePreservesCancelledAudioImportNeedsAttention() async throws {
        let store = try MeetingStore.inMemory()
        let started = Date(timeIntervalSince1970: 1_766_330_000)
        let meeting = Meeting(
            title: "Cancelled import",
            startedAt: started,
            endedAt: started.addingTimeInterval(180),
            lifecycleState: .needsAttention,
            lastProcessingError: "import.cancelled")
        try await store.save(meeting)

        _ = try await store.enqueueProcessingJobs(
            for: meeting.id,
            requests: [
                ProcessingJobRequest(
                    kind: .audioImport,
                    inputFingerprint: "fp-import-1",
                    priority: 40,
                    maxAttempts: 1)
            ],
            at: started)
        let claimedJob = try await store.claimPostCaptureJob(
            kinds: [.audioImport],
            owner: "worker-1",
            leaseDuration: 60,
            at: started)
        let claimed = try XCTUnwrap(claimedJob)
        _ = try await store.cancelPostCaptureJob(
            claimed.id,
            owner: "worker-1",
            reason: ProcessingJobFailure(code: "import.cancelled", message: "user cancelled"),
            enqueue: [],
            at: started.addingTimeInterval(5))

        let speaker = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .microphone,
            text: "Some refined line.",
            startTime: 0,
            endTime: 4,
            confidence: 0.95,
            isFinal: true)

        try await store.applyRefinedCast(
            for: meeting.id,
            expectedTranscriptRevision: 0,
            language: "en",
            speakers: [speaker],
            segments: [segment])

        let afterFetched = try await store.detail(meeting.id)
        let after = try XCTUnwrap(afterFetched)
        XCTAssertEqual(after.meeting.lifecycleState, .needsAttention)
        XCTAssertEqual(after.meeting.lastProcessingError, "import.cancelled")
    }
}
