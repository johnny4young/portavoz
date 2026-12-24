import ApplicationKit
import DiarizationKit
import Foundation
import IntelligenceKit
import PortavozCore
import TranscriptionKit
import XCTest
@testable import PortavozTestSupport
@testable import StorageKit

/// An import hands its summary to the post-capture queue, so it waits, retries
/// and gives up as the summary of a recording does.
final class ImportSummaryRetryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 2_000_000_000)

    func testTheFirstSummaryUsesWhatWasSetWhenTheFileWasChosen() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit(language: .fixed(.english), summary: .fixed(.spanish))
        try await queue.importAll(at: start)

        let owed = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(owed.map(\.state), [.pending])
        let waiting = try await queue.meeting(input.meetingID)
        XCTAssertEqual(waiting?.lifecycleState, .processing)
        _ = await queue.drain(at: start)

        let requests = await queue.provider.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.targetLanguage, "es")
        XCTAssertEqual(requests.first?.glossary, ["C++", "café"])
        XCTAssertEqual(requests.first?.recipe.id, Recipe.general.id)
        XCTAssertEqual(requests.first?.detail, .standard)
        let done = try await queue.meeting(input.meetingID)
        XCTAssertEqual(requests.first?.meetingDate, done?.startedAt)
        XCTAssertEqual(done?.lifecycleState, .ready)
        let summary = try await queue.fixture.store.summary(input.meetingID)
        XCTAssertEqual(summary?.draft.language, "es")
        let jobs = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(jobs.map(\.id), owed.map(\.id), "the planned job is the one that ran")
        XCTAssertEqual(jobs.map(\.attempt), [1])
        let run = try await queue.fixture.store.generationRun(forSummary: input.meetingID)
        XCTAssertEqual(run?.transcriptRevisionSource, .revision(1))
    }

    func testSpeakersAndTiedTurnsStillMatchThePlannedSummary() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        try await queue.importAll(at: start, processor: TiedTurnsProcessor())
        let owed = try await queue.summaryJobs(input.meetingID)

        _ = await queue.drain(at: start)

        let jobs = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(jobs.map(\.id), owed.map(\.id))
        XCTAssertEqual(jobs.map(\.state), [.succeeded])
        let request = await queue.provider.requests().first
        XCTAssertEqual(request?.speakers.count, 2)
    }

    func testPressureBacksOffThenAsksForAttentionUntilARetry() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        queue.host.refuse(retryDelay: 60)
        try await queue.importAll(at: start)
        let imported = try await queue.fixture.store.detail(input.meetingID)
        XCTAssertEqual(imported?.segments.count, 1, "pressure never holds back the transcript")

        for (delay, next) in [(0, 60), (60, 660)] as [(TimeInterval, TimeInterval)] {
            _ = await queue.drain(at: start.addingTimeInterval(delay))
            let job = try await queue.summaryJobs(input.meetingID).first
            XCTAssertEqual(job?.state, .pending)
            XCTAssertEqual(job?.notBefore, start.addingTimeInterval(next))
        }
        _ = await queue.drain(at: start.addingTimeInterval(660))
        let held = try await queue.meeting(input.meetingID)
        XCTAssertEqual(held?.lifecycleState, .needsAttention)
        XCTAssertEqual(held?.lastProcessingError, "processing.host.pressure")
        let refused = await queue.provider.requests()
        XCTAssertTrue(refused.isEmpty)

        queue.host.allow()
        _ = await queue.drain(at: start.addingTimeInterval(10_000))
        let untouched = await queue.provider.requests()
        XCTAssertTrue(untouched.isEmpty, "the cap holds until the user asks again")
        let retried = try await queue.fixture.store.retryFailedProcessingJobs(
            for: input.meetingID, at: start.addingTimeInterval(10_000))
        XCTAssertEqual(retried.map(\.kind), [.summary], "the import itself does not run again")
        _ = await queue.drain(at: start.addingTimeInterval(10_000))
        let ready = try await queue.meeting(input.meetingID)
        XCTAssertEqual(ready?.lifecycleState, .ready)
        let actions = await queue.capabilities.actionMeetingIDs()
        XCTAssertTrue(actions.isEmpty, "importing a file never ran the post-meeting action")
    }

    func testClosingTheAppMidwayWritesTheSummaryAfterRelaunch() async throws {
        for suspends in [true, false] {
            let queue = try SummaryQueue()
            defer { queue.fixture.remove() }
            let input = try await queue.fixture.admit()
            try await queue.importAll(at: start)
            if suspends {
                let running = expectation(description: "summary is being written")
                queue.host.hold { running.fulfill() }
                let drain = Task { [start] in await queue.drain(at: start) }
                await fulfillment(of: [running], timeout: 5)
                drain.cancel()
                _ = await drain.value
            } else {
                // A killed process leaves its lease behind.
                let claimed = try await queue.fixture.store.claimNextProcessingJob(
                    kinds: [.summary], owner: "killed", leaseDuration: 120, at: start)
                XCTAssertNotNil(claimed)
            }
            let before = try await queue.fixture.store.summary(input.meetingID)
            XCTAssertNil(before)
            queue.host.allow()

            let relaunched = try MeetingStore(databaseURL: queue.fixture.databaseURL)
            _ = await queue.drain(at: start.addingTimeInterval(121), store: relaunched)

            let summary = try await relaunched.summary(input.meetingID)
            XCTAssertNotNil(summary)
            let jobs = try await relaunched.processingJobs(for: input.meetingID)
            XCTAssertEqual(jobs.map(\.state), [.succeeded, .succeeded])
            XCTAssertEqual(jobs.first { $0.kind == .audioImport }?.attempt, 1, "the file is not transcribed again")
        }
    }

    func testARecordingHoldsTheSummaryBackWithoutSpendingAnAttempt() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        try await queue.importAll(at: start)
        queue.host.refuse(retryDelay: nil)
        for minute in 0 ..< 5 {
            let result = await queue.drain(at: start.addingTimeInterval(Double(minute) * 60))
            XCTAssertNil(result.heldUntil, "the end of the recording wakes it")
        }
        let held = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(held.map(\.state), [.pending])
        XCTAssertEqual(held.map(\.attempt), [0])

        queue.host.allow()
        _ = await queue.drain(at: start.addingTimeInterval(600))
        let summary = try await queue.fixture.store.summary(input.meetingID)
        XCTAssertNotNil(summary)
    }

    func testAPlanningFailureKeepsTheTranscriptAndStillOwesItsSummary() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit(summary: .fixed(.spanish))
        try await queue.importAll(at: start, planner: FailingPlanner())

        let imported = try await queue.fixture.store.detail(input.meetingID)
        XCTAssertEqual(imported?.segments.count, 1)
        let planned = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(planned.map(\.state), [.pending])

        _ = await queue.drain(at: start)
        let summary = try await queue.fixture.store.summary(input.meetingID)
        XCTAssertEqual(summary?.draft.language, "es")
        let jobs = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(jobs.last?.state, .succeeded)
        XCTAssertEqual(jobs.last?.priority, jobs.first?.priority, "a replacement keeps its place in the queue")
        let ready = try await queue.meeting(input.meetingID)
        XCTAssertEqual(ready?.lifecycleState, .ready)
    }

    func testARecordedMeetingGoesBeforeABatchOfImports() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        _ = try await queue.fixture.admit()
        _ = try await queue.fixture.admit()
        try await queue.importAll(at: start)
        let store = queue.fixture.store
        let recorded = try await queue.saveRecordedMeeting(at: start)
        let later = start.addingTimeInterval(60)
        let queued = try await queue.workflow(at: later, store: store).requeueSummary(for: recorded.id)
        XCTAssertTrue(queued)

        _ = await queue.drain(at: later)

        let requests = await queue.provider.requests()
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests.first?.meetingID, recorded.id)
    }

    func testARenameWhileWritingKeepsTheReplacementBehindRecordedMeetings() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        try await queue.importAll(at: start, processor: TiedTurnsProcessor())
        let store = queue.fixture.store
        let host = queue.host
        host.whileWriting {
            host.allow()
            var renamed = try await store.detail(input.meetingID)?.speakers.filter { !$0.isMe } ?? []
            for index in renamed.indices { renamed[index].displayName = "Guest \(index)" }
            try await store.save(renamed)
        }
        _ = await queue.drain(at: start)

        let jobs = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(jobs.map(\.state), [.cancelled, .succeeded])
        XCTAssertEqual(jobs.map(\.priority), [5, 5])
    }

    func testASummaryWrittenByHandReplacesTheOneStillWaiting() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        try await queue.importAll(at: start)
        let store = queue.fixture.store
        try await queue.saveByHand(for: input.meetingID, at: start.addingTimeInterval(30))

        _ = await queue.drain(at: start.addingTimeInterval(60))

        let summary = try await store.summary(input.meetingID)
        XCTAssertEqual(summary?.draft.markdown, "By hand")
        let jobs = try await queue.summaryJobs(input.meetingID)
        XCTAssertEqual(jobs.map(\.state), [.cancelled])
        let ready = try await queue.meeting(input.meetingID)
        XCTAssertEqual(ready?.lifecycleState, .ready)
    }

    func testASummaryWrittenByHandWinsOverTheOneRunning() async throws {
        for imported in [true, false] {
            let queue = try SummaryQueue()
            defer { queue.fixture.remove() }
            let store = queue.fixture.store
            let id = try await queue.queueSummary(imported: imported, at: start)
            queue.host.whileWriting { [start] in
                try await queue.saveByHand(for: id, from: start.addingTimeInterval(-5), at: start.addingTimeInterval(30))
            }
            _ = await queue.drain(at: start.addingTimeInterval(20))

            let summary = try await store.summary(id)
            XCTAssertEqual(summary?.draft.markdown, "By hand")
            XCTAssertEqual(summary?.version, 1, "nothing else was saved")
            let jobs = try await queue.summaryJobs(id)
            XCTAssertEqual(jobs.map(\.state), [.cancelled])
            XCTAssertEqual(jobs.map(\.errorCode), ["processing.summary.replaced"])
            let ready = try await queue.meeting(id)
            XCTAssertEqual(ready?.lifecycleState, .ready)
            let outcomes = try await store.generationRuns(for: id).map(\.outcome)
            XCTAssertEqual(outcomes.filter { $0 == .cancelled }.count, 1, "the discarded attempt keeps its record")
            let actions = await queue.capabilities.actionMeetingIDs()
            XCTAssertEqual(actions, imported ? [] : [id])
        }
    }

    func testASummaryByHandThatEndsAfterTheAutomaticOneStaysOnTop() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let id = try await queue.queueSummary(imported: true, at: start)
        _ = await queue.drain(at: start.addingTimeInterval(20))
        try await queue.saveByHand(for: id, from: start.addingTimeInterval(10), at: start.addingTimeInterval(30))
        _ = await queue.drain(at: start.addingTimeInterval(60))

        let summary = try await queue.fixture.store.summary(id)
        XCTAssertEqual(summary?.draft.markdown, "By hand")
        XCTAssertEqual(summary?.version, 2)
    }

    func testARetryIsNotEndedByASummaryFromBeforeIt() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let store = queue.fixture.store
        let id = try await queue.queueSummary(imported: false, at: start)
        queue.host.refuse(retryDelay: 60)
        for seconds in [10.0, 100, 1_000] { _ = await queue.drain(at: start.addingTimeInterval(seconds)) }
        try await queue.saveByHand(for: id, from: start.addingTimeInterval(5), at: start.addingTimeInterval(1_100))
        let retried = try await store.retryFailedProcessingJobs(for: id, at: start.addingTimeInterval(1_200))
        XCTAssertEqual(retried.map(\.kind), [.summary])

        queue.host.allow()
        _ = await queue.drain(at: start.addingTimeInterval(1_300))
        let jobs = try await queue.summaryJobs(id)
        XCTAssertEqual(jobs.map(\.state), [.succeeded])
        let summary = try await store.summary(id)
        XCTAssertEqual(summary?.version, 2)
    }

    func testAskingAgainForAQueuedSummaryCountsFromNow() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let id = try await queue.queueSummary(imported: false, at: start)
        let later = start.addingTimeInterval(40)
        let queued = try await queue.workflow(at: later, store: queue.fixture.store).requeueSummary(for: id)
        XCTAssertTrue(queued)
        let jobs = try await queue.summaryJobs(id)
        XCTAssertEqual(jobs.map(\.createdAt), [later])
    }

    func testAMergedImportKeepsItsLanguageAndStillRunsNoAction() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit(summary: .fixed(.spanish))
        try await queue.importAll(at: start, planner: NoImportSummary())
        let store = queue.fixture.store
        // A merge drops the import job, and its input row with it.
        try await store.database.write { db in
            try db.execute(
                sql: "DELETE FROM processingJob WHERE meetingID = ? AND kind = 'audio-import'",
                arguments: [input.meetingID.rawValue.uuidString])
        }
        let queued = try await queue.workflow(at: start, store: store).requeueSummary(for: input.meetingID)
        XCTAssertTrue(queued)
        let priorities = try await queue.summaryJobs(input.meetingID).map(\.priority)
        XCTAssertEqual(priorities, [5])
        _ = await queue.drain(at: start)

        let request = await queue.provider.requests().first
        XCTAssertEqual(request?.targetLanguage, "es")
        XCTAssertEqual(request?.glossary, ["C++", "café"])
        let actions = await queue.capabilities.actionMeetingIDs()
        XCTAssertTrue(actions.isEmpty)

        try await store.delete(input.meetingID)
        try await store.purge(input.meetingID)
        let kept = try await store.audioImportPreferences(for: input.meetingID)
        XCTAssertNil(kept, "purging the meeting erases the vocabulary stored for it")
    }

    func testAnImportFromBeforeTheClaimRunsNoAction() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        try await queue.importAll(at: start)
        try await queue.fixture.store.database.write { db in try db.execute(sql: "DELETE FROM outboxEvent") }
        _ = await queue.drain(at: start)
        let summary = try await queue.fixture.store.summary(input.meetingID)
        XCTAssertNotNil(summary)
        let actions = await queue.capabilities.actionMeetingIDs()
        XCTAssertTrue(actions.isEmpty)
    }

    func testAFailedClaimRunsNoAction() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        try await queue.importAll(at: start)
        try await queue.fixture.store.database.write { db in
            try db.execute(sql: "ALTER TABLE outboxEvent RENAME TO unreadable")
        }
        _ = await queue.drain(at: start)
        let summary = try await queue.fixture.store.summary(input.meetingID)
        XCTAssertNotNil(summary)
        let actions = await queue.capabilities.actionMeetingIDs()
        XCTAssertTrue(actions.isEmpty)
    }

    func testCancellingTheImportOwesNoSummary() async throws {
        let queue = try SummaryQueue()
        defer { queue.fixture.remove() }
        let input = try await queue.fixture.admit()
        let started = expectation(description: "import reached the transcriber")
        let hold = AsyncStream<Void>.makeStream()
        let processor = ImportQueueProcessor(hold: hold.stream, onTranscribe: { started.fulfill() })
        let task = Task { [start] in try await queue.importAll(at: start, processor: processor) }
        defer { hold.continuation.finish(); task.cancel() }
        await fulfillment(of: [started], timeout: 5)
        _ = try await queue.fixture.store.cancelAudioImport(for: input.meetingID, at: start)
        try await task.value

        _ = await queue.drain(at: start)

        let jobs = try await queue.fixture.store.processingJobs(for: input.meetingID)
        XCTAssertEqual(jobs.map(\.kind), [.audioImport])
        let requests = await queue.provider.requests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testADeletedMeetingGetsNoSummaryUntilItIsRestored() async throws {
        for deletesWhileWriting in [false, true] {
            let queue = try SummaryQueue()
            defer { queue.fixture.remove() }
            let input = try await queue.fixture.admit()
            try await queue.importAll(at: start)
            let store = queue.fixture.store
            if deletesWhileWriting {
                queue.host.whileWriting { try await store.delete(input.meetingID) }
            } else {
                try await store.delete(input.meetingID)
            }
            _ = await queue.drain(at: start)
            let runs = try await store.generationRuns(for: input.meetingID)
            XCTAssertFalse(runs.contains { $0.outcome == .succeeded })
            let requested = await queue.provider.requests().count
            XCTAssertEqual(requested, deletesWhileWriting ? 1 : 0)

            queue.host.allow()
            try await store.restore(input.meetingID)
            _ = await queue.drain(at: start.addingTimeInterval(600))
            let summary = try await store.summary(input.meetingID)
            XCTAssertNotNil(summary)
        }
    }

    func testNoSummaryIsOwedWithoutAnEngineOrWithoutSpeech() async throws {
        for hasEngine in [false, true] {
            let queue = try SummaryQueue(hasEngine: hasEngine)
            defer { queue.fixture.remove() }
            let input = try await queue.fixture.admit()
            try await queue.importAll(
                at: start, processor: hasEngine ? SilentProcessor() : ImportQueueProcessor())
            let jobs = try await queue.summaryJobs(input.meetingID)
            XCTAssertTrue(jobs.isEmpty)
            let meeting = try await queue.meeting(input.meetingID)
            XCTAssertEqual(meeting?.lifecycleState, .ready)
        }
    }
}

/// The real import worker and post-capture worker over one database file.
struct SummaryQueue {
    let fixture: ImportQueueFixture
    let host = ScriptedHost()
    let provider = RecordingSummaryProvider(providerID: "import-test")
    let capabilities: WorkflowCapabilitiesFake

    init(hasEngine: Bool = true) throws {
        fixture = try ImportQueueFixture()
        capabilities = WorkflowCapabilitiesFake(
            provider: hasEngine
                ? PostCaptureSummaryProviderSelection(
                    provider: HostedSummaryProvider(host: host, provider: provider),
                    providerID: "import-test", modelID: "test-model", modelRevision: nil)
                : nil,
            preferences: PostCaptureSummaryPreferences(
                outputLanguage: "en", vocabulary: ["changed later"], detail: .detailed))
    }

    func importAll(
        at date: Date, processor: any ImportMeetingProcessor = ImportQueueProcessor(),
        planner: (any ImportSummaryPlanning)? = nil
    ) async throws {
        _ = try await ProcessAudioImports(
            store: fixture.store, files: fixture.files, makeProcessor: { processor },
            summaries: planner ?? workflow(at: date, store: fixture.store), heartbeatInterval: .milliseconds(10), now: { date }
        ).execute(.init())
    }

    func drain(at date: Date, store: MeetingStore? = nil) async -> ProcessPostCaptureJobsResult {
        await workflow(at: date, store: store ?? fixture.store).execute(.init(owner: "summary-\(UUID().uuidString)"))
    }

    func summaryJobs(_ id: MeetingID) async throws -> [ProcessingJob] {
        try await fixture.store.processingJobs(for: id).filter { $0.kind == .summary }
    }

    func meeting(_ id: MeetingID) async throws -> Meeting? {
        try await fixture.store.detail(id)?.meeting
    }

    /// A finished transcript that is owed its first summary.
    func queueSummary(imported: Bool, at date: Date) async throws -> MeetingID {
        if imported {
            let input = try await fixture.admit()
            try await importAll(at: date)
            return input.meetingID
        }
        let meeting = try await saveRecordedMeeting(at: date)
        let queued = try await workflow(at: date, store: fixture.store).requeueSummary(for: meeting.id)
        XCTAssertTrue(queued)
        return meeting.id
    }

    func saveByHand(for id: MeetingID, from startedAt: Date? = nil, at finishedAt: Date) async throws {
        let revision = try await meeting(id)?.transcriptRevision ?? 0
        try await fixture.store.saveRegeneratedSummary(
            SummaryDraft(
                meetingID: id, recipeID: "general", language: "en",
                markdown: "By hand", actionItems: [], fingerprint: "by-hand"),
            generationRun: GenerationRun(
                meetingID: id, kind: .summary, providerID: "test", modelID: "model",
                inputFingerprint: "by-hand",
                configJSON: "{\"detail\":\"detailed\",\"sourceTranscriptRevision\":\(revision)}",
                outputLanguage: "en", startedAt: startedAt ?? finishedAt, finishedAt: finishedAt, outcome: .succeeded))
    }

    func saveRecordedMeeting(at date: Date) async throws -> Meeting {
        let meeting = Meeting(title: "Recorded", startedAt: date, endedAt: date, language: "en")
        try await fixture.store.save(meeting)
        try await fixture.store.save([TranscriptSegment(
            meetingID: meeting.id, channel: .microphone, text: "We ship on Friday.", language: "en",
            startTime: 0, endTime: 4, isFinal: true)])
        return meeting
    }

    func workflow(at date: Date, store: MeetingStore) -> ProcessPostCaptureJobs {
        ProcessPostCaptureJobs(store: store, capabilities: capabilities, now: { date })
    }
}

/// What the Mac does to a summary about to be written.
final class ScriptedHost: @unchecked Sendable {
    typealias Step = @Sendable () async throws -> Void
    private let lock = NSLock()
    private var before: Step = {}
    private var during: Step = {}

    func allow() { lock.withLock { before = {}; during = {} } }
    func refuse(retryDelay: TimeInterval?) {
        lock.withLock { before = { throw HostRefusal(postCaptureRetryDelay: retryDelay) } }
    }
    func whileWriting(_ step: @escaping Step) { lock.withLock { during = step } }
    func hold(_ started: @escaping @Sendable () -> Void) {
        whileWriting {
            started()
            try await Task.sleep(for: .seconds(60))
        }
    }
    var steps: (before: Step, during: Step) { lock.withLock { (before, during) } }
}

private struct HostRefusal: PostCaptureDeferrableError {
    let postCaptureRetryDelay: TimeInterval?
}

private struct HostedSummaryProvider: SummaryProvider {
    let host: ScriptedHost
    let provider: RecordingSummaryProvider

    func summarize(_ request: SummaryRequest) async throws -> SummaryDraft {
        let steps = host.steps
        try await steps.before()
        let draft = try await provider.summarize(request)
        try await steps.during()
        return draft
    }
}

private struct FailingPlanner: ImportSummaryPlanning {
    func importedSummaryJobs(
        meeting: Meeting, speakers: [Speaker], segments: [TranscriptSegment], transcriptRevision: Int
    ) throws -> [ProcessingJobRequest] { throw StorageError.invalidProcessingJob("injected planning failure") }
}

/// Two voices whose first turns start together, in the order storage reverses.
private struct TiedTurnsProcessor: ImportMeetingProcessor {
    func prepareTranscriber(progress: @escaping ImportMeetingProgressHandler) {}
    func prepareDiarizer() {}
    func transcribe(audio: ImportedMeetingAudio, meetingID: MeetingID,
                    languageHint: String?, vocabulary: [String]) -> FileTranscription {
        func segment(_ id: String, _ text: String, _ start: TimeInterval, _ end: TimeInterval) -> TranscriptSegment {
            TranscriptSegment(
                id: UUID(uuidString: "\(id)0000000-0000-0000-0000-000000000001")!, meetingID: meetingID,
                channel: .system, text: text, language: "en", startTime: start, endTime: end, isFinal: true)
        }
        return FileTranscription(
            text: "", segments: [
                segment("C", "We ship on Friday.", 6, 9),
                segment("B", "Yes, that works.", 0, 4),
                segment("A", "Shall we start?", 0, 4)
            ], audioDuration: 9, processingTime: 0)
    }
    func diarize(audio: ImportedMeetingAudio) -> [SpeakerTurn] {
        [SpeakerTurn(voiceLabel: "S1", startTime: 0, endTime: 5), SpeakerTurn(voiceLabel: "S2", startTime: 5, endTime: 9)]
    }
    func scheduleIdleRelease() {}
}

/// Refuses its model while a recording and another model hold the Mac.
struct RefusedImportProcessor: ImportMeetingProcessor {
    func prepareTranscriber(progress: @escaping ImportMeetingProgressHandler) throws {
        throw HostRefusal(postCaptureRetryDelay: nil)
    }
    func prepareDiarizer() {}
    func transcribe(audio: ImportedMeetingAudio, meetingID: MeetingID,
                    languageHint: String?, vocabulary: [String]) -> FileTranscription {
        FileTranscription(text: "", segments: [], audioDuration: 0, processingTime: 0)
    }
    func diarize(audio: ImportedMeetingAudio) -> [SpeakerTurn] { [] }
    func scheduleIdleRelease() {}
}

private struct SilentProcessor: ImportMeetingProcessor {
    func prepareTranscriber(progress: @escaping ImportMeetingProgressHandler) {}
    func prepareDiarizer() {}
    func transcribe(audio: ImportedMeetingAudio, meetingID: MeetingID,
                    languageHint: String?, vocabulary: [String]) -> FileTranscription {
        FileTranscription(text: "", segments: [], audioDuration: 12, processingTime: 0)
    }
    func diarize(audio: ImportedMeetingAudio) -> [SpeakerTurn] { [] }
    func scheduleIdleRelease() {}
}
