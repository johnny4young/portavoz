import Foundation
import PortavozCore
import StorageKit
import XCTest

final class RefineNeedsAttentionRecoveryTests: XCTestCase {
    private let started = Date(timeIntervalSince1970: 1_766_330_000)

    func testRefineClearsARecoveredMeetingWithoutJobs() async throws {
        let (store, meeting) = try await attention("transcription.empty")
        let refined = try await refine(meeting, in: store)
        XCTAssertEqual(refined.lifecycleState, .ready)
        XCTAssertNil(refined.lastProcessingError)
    }

    func testRefineClearsTheFailedJobsItsCastReplaces() async throws {
        for kind in [ProcessingJobKind.transcription, .diarization] {
            let (store, meeting) = try await attention("processing.failed")
            try await fail(kind, for: meeting, in: store)
            let refined = try await refine(meeting, in: store)
            XCTAssertEqual(refined.lifecycleState, .ready, kind.rawValue)
            XCTAssertNil(refined.lastProcessingError, kind.rawValue)
        }
    }

    func testRefineKeepsAFailedSummary() async throws {
        let (store, meeting) = try await attention("processing.failed")
        try await fail(.summary, for: meeting, in: store)
        let refined = try await refine(meeting, in: store)
        XCTAssertEqual(refined.lifecycleState, .needsAttention)
        XCTAssertEqual(refined.lastProcessingError, "processing.summary.failed")
    }

    func testRefineKeepsCaptureErrorsWithAndWithoutSettledJobs() async throws {
        for hasJob in [false, true] {
            let (store, meeting) = try await attention("capture.publication.failed")
            if hasJob {
                try await fail(.transcription, for: meeting, in: store)
                try await store.save(meeting)
            }
            let refined = try await refine(meeting, in: store)
            XCTAssertEqual(refined.lifecycleState, .needsAttention)
            XCTAssertEqual(refined.lastProcessingError, "capture.publication.failed")
        }
    }

    func testRefineKeepsACancelledImport() async throws {
        let (store, meeting) = try await attention("import.cancelled")
        let job = try await claim(.audioImport, for: meeting, in: store)
        _ = try await store.cancelPostCaptureJob(
            job.id, owner: "worker", reason: ProcessingJobFailure(code: "import.cancelled"),
            enqueue: [], at: started)
        let refined = try await refine(meeting, in: store)
        XCTAssertEqual(refined.lifecycleState, .needsAttention)
        XCTAssertEqual(refined.lastProcessingError, "import.cancelled")
    }

    func testASummaryGeneratedByHandReplacesOnlyTheFailedSummary() async throws {
        for (other, attention) in [
            (nil, nil), (.diarization, "processing.diarization.failed")
        ] as [(ProcessingJobKind?, String?)] {
            let (store, meeting) = try await self.attention("processing.failed")
            if let other { try await fail(other, for: meeting, in: store) }
            try await fail(.summary, for: meeting, in: store)
            let settled = try await regenerate(meeting, in: store)
            XCTAssertEqual(settled.lifecycleState, attention == nil ? .ready : .needsAttention)
            XCTAssertEqual(settled.lastProcessingError, attention)
        }
    }

    func testASummaryGeneratedByHandKeepsAttentionThatIsNotItsJobs() async throws {
        for code in ["transcription.empty", "capture.publication.failed"] {
            for hasJob in [false, true] {
                let (store, meeting) = try await attention(code)
                if hasJob {
                    try await fail(.summary, for: meeting, in: store)
                    try await store.save(meeting)
                }
                let settled = try await regenerate(meeting, in: store)
                XCTAssertEqual(settled.lifecycleState, .needsAttention)
                XCTAssertEqual(settled.lastProcessingError, code)
            }
        }
    }

    func testASavedSummarySettlesASummaryHeldBackByPressure() async throws {
        let (store, meeting) = try await attention("processing.failed")
        let job = try await claim(.summary, for: meeting, in: store, maxAttempts: 3)
        try await refuse(job, in: store)
        let settled = try await regenerate(meeting, in: store)
        XCTAssertEqual(settled.lifecycleState, .ready)
        try await assertStates([.cancelled], for: meeting, in: store)
    }

    func testARunningSummaryRefusedAfterOneWasSavedDoesNotComeBack() async throws {
        let (store, meeting) = try await attention("processing.failed")
        let job = try await claim(.summary, for: meeting, in: store, maxAttempts: 3)
        _ = try await regenerate(meeting, in: store)
        try await assertStates([.running], for: meeting, in: store)
        try await refuse(job, in: store)
        try await assertStates([.cancelled], for: meeting, in: store)
        let settled = try await store.detail(meeting.id)
        XCTAssertEqual(settled?.meeting.lifecycleState, .ready)
    }

    func testAnAutomaticSummarySettlesAnEarlierFailedOne() async throws {
        let (store, meeting) = try await attention("processing.failed")
        try await fail(.summary, for: meeting, in: store)
        let job = try await claim(.summary, for: meeting, in: store, input: "by-hand")
        _ = try await store.completeSummaryJob(
            job.id, owner: "worker",
            artifact: SummaryArtifact(
                inputFingerprint: "by-hand", sourceTranscriptRevision: 0,
                draft: draft(for: meeting), generationRun: run(for: meeting)),
            at: started)
        try await assertStates([.cancelled, .succeeded], for: meeting, in: store)
        let settled = try await store.detail(meeting.id)
        XCTAssertEqual(settled?.meeting.lifecycleState, .ready)
    }

    func testARunThatBeganBeforeAJobLeavesThatJob() async throws {
        let (store, meeting) = try await attention("processing.failed")
        let job = try await claim(.summary, for: meeting, in: store, maxAttempts: 3)
        _ = try await regenerate(meeting, in: store, startedAt: started.addingTimeInterval(-5))
        try await refuse(job, in: store)
        try await assertStates([.pending], for: meeting, in: store)
    }

    func testASpeakerChangedWhileARunWasWritingKeepsTheJob() async throws {
        let (store, meeting) = try await attention("processing.failed")
        let job = try await claim(.summary, for: meeting, in: store, maxAttempts: 3)
        try await refuse(job, in: store)
        try await store.save([Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana", isMe: false)])
        _ = try await regenerate(meeting, in: store)
        try await assertStates([.pending], for: meeting, in: store)
        _ = try await regenerate(meeting, in: store, startedAt: Date().addingTimeInterval(1))
        try await assertStates([.cancelled], for: meeting, in: store)
    }

    func testAJobThatOwesNamingSurvivesAManualSummary() async throws {
        let (store, meeting) = try await attention("transcription.empty")
        _ = try await refine(meeting, in: store)
        let job = try await claim(.summary, for: meeting, in: store, maxAttempts: 3)
        try await refuse(job, in: store)
        let later = Date().addingTimeInterval(1)
        _ = try await regenerate(meeting, in: store, startedAt: later, transcriptRevision: 1)
        try await assertStates([.pending], for: meeting, in: store)
        try await store.clearSpeakerNamingPending(for: meeting.id)
        _ = try await regenerate(meeting, in: store, startedAt: later, transcriptRevision: 1)
        try await assertStates([.cancelled], for: meeting, in: store)
    }

    func testAReplacedJobDoesNotUseUpTheOneRepair() async throws {
        let (store, meeting) = try await attention("processing.failed")
        let held = try await claim(.summary, for: meeting, in: store, maxAttempts: 3)
        try await refuse(held, in: store)
        _ = try await regenerate(meeting, in: store)
        let drifted = try await claim(.summary, for: meeting, in: store, input: "drifted")
        _ = try await store.cancelPostCaptureJob(
            drifted.id, owner: "worker", reason: ProcessingJobFailure(code: "processing.input.superseded"),
            enqueue: [ProcessingJobRequest(kind: .summary, inputFingerprint: "repair", priority: 30, maxAttempts: 3)],
            at: started)
        try await assertStates([.cancelled, .cancelled, .pending], for: meeting, in: store)
    }

    func testASavedSummaryLeavesWorkThatHasNotStarted() async throws {
        let (store, meeting) = try await attention("processing.failed")
        try await fail(.summary, for: meeting, in: store)
        _ = try await store.retryFailedProcessingJobs(for: meeting.id, at: started)
        _ = try await regenerate(meeting, in: store)
        try await assertStates([.pending], for: meeting, in: store)
    }

    func testThePostMeetingActionIsClaimedOncePerMeeting() async throws {
        let (store, meeting) = try await attention("processing.failed")
        var claims: [Bool] = []
        for id in [meeting.id, meeting.id, MeetingID()] {
            claims.append(try await store.claimPostMeetingAction(for: id, at: started))
        }
        XCTAssertEqual(claims, [true, false, true])
    }

    private func refuse(_ job: ProcessingJob, in store: MeetingStore) async throws {
        try await store.failPostCaptureJob(
            job.id, owner: "worker",
            failure: ProcessingJobFailure(code: "processing.host.pressure"),
            retryAt: started.addingTimeInterval(60), at: started)
    }

    private func assertStates(
        _ expected: [ProcessingJobState], for meeting: Meeting, in store: MeetingStore,
        line: UInt = #line
    ) async throws {
        let states = try await store.processingJobs(for: meeting.id).map(\.state)
        XCTAssertEqual(states, expected, line: line)
    }

    private func draft(for meeting: Meeting) -> SummaryDraft {
        SummaryDraft(
            meetingID: meeting.id, recipeID: "general", language: "en",
            markdown: "By hand", actionItems: [], fingerprint: "by-hand")
    }

    private func run(
        for meeting: Meeting, startedAt: Date? = nil, transcriptRevision: Int? = nil
    ) -> GenerationRun {
        GenerationRun(
            meetingID: meeting.id, kind: .summary, providerID: "test", modelID: "model",
            inputFingerprint: "by-hand",
            configJSON: transcriptRevision.map { "{\"sourceTranscriptRevision\":\($0)}" } ?? "{}", outputLanguage: "en",
            startedAt: startedAt ?? started, finishedAt: max(startedAt ?? started, started), outcome: .succeeded)
    }

    private func regenerate(
        _ meeting: Meeting, in store: MeetingStore, startedAt: Date? = nil, transcriptRevision: Int? = nil
    ) async throws -> Meeting {
        try await store.saveRegeneratedSummary(
            draft(for: meeting),
            generationRun: run(for: meeting, startedAt: startedAt, transcriptRevision: transcriptRevision))
        let settled = try await store.detail(meeting.id)
        return try XCTUnwrap(settled).meeting
    }

    private func attention(_ code: String) async throws -> (MeetingStore, Meeting) {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Standup", startedAt: started, endedAt: started.addingTimeInterval(300),
            lifecycleState: .needsAttention, lastProcessingError: code)
        try await store.save(meeting)
        return (store, meeting)
    }

    private func claim(
        _ kind: ProcessingJobKind, for meeting: Meeting, in store: MeetingStore,
        input: String = "input", maxAttempts: Int = 1
    ) async throws -> ProcessingJob {
        _ = try await store.enqueueProcessingJobs(
            for: meeting.id,
            requests: [ProcessingJobRequest(kind: kind, inputFingerprint: input, priority: 30, maxAttempts: maxAttempts)],
            at: started)
        let job = try await store.claimPostCaptureJob(
            kinds: [kind], owner: "worker", leaseDuration: 60, at: started)
        return try XCTUnwrap(job)
    }

    private func fail(_ kind: ProcessingJobKind, for meeting: Meeting, in store: MeetingStore) async throws {
        let job = try await claim(kind, for: meeting, in: store)
        try await store.failPostCaptureJob(
            job.id, owner: "worker",
            failure: ProcessingJobFailure(code: "processing.\(kind.rawValue).failed"),
            retryAt: nil, at: started)
    }

    private func refine(_ meeting: Meeting, in store: MeetingStore) async throws -> Meeting {
        let speaker = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let current = try await store.detail(meeting.id)
        try await store.applyRefinedCast(
            for: meeting.id,
            expectedTranscriptRevision: try XCTUnwrap(current).meeting.transcriptRevision,
            language: "en",
            speakers: [speaker],
            segments: [TranscriptSegment(
                meetingID: meeting.id, speakerID: speaker.id, channel: .microphone,
                text: "Refined transcript line.", startTime: 0, endTime: 4, confidence: 0.95, isFinal: true)])
        let refined = try await store.detail(meeting.id)
        return try XCTUnwrap(refined).meeting
    }
}
