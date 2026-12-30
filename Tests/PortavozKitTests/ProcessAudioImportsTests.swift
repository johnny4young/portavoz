import ApplicationKit
import DiarizationKit
import Foundation
import GRDB
import PlatformKit
import PortavozCore
@testable import StorageKit
import Synchronization
import TranscriptionKit
import XCTest
@testable import PortavozTestSupport

final class ProcessAudioImportsTests: XCTestCase {
    func testUnavailableDiarizerCannotDiscardEitherLanguageOrFailTheQueue() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.source)
        let spanish = try await fixture.admit(language: .fixed(.spanish))
        let english = try await fixture.admit(language: .fixed(.english))
        let processor = ImportQueueProcessor(failDiarizerPreparation: true)

        let count = try await fixture.worker(processor).execute(.init())

        XCTAssertEqual(count, 2)
        for (input, expected) in [(spanish, "No envíes 2. Don’t."), (english, "Don’t send 2. Café.")] {
            let detail = try await fixture.store.detail(input.meetingID)
            XCTAssertEqual(detail?.meeting.lifecycleState, .ready)
            XCTAssertEqual(detail?.segments.map(\.text), [expected])
            XCTAssertTrue(detail?.segments.allSatisfy { $0.speakerID == nil } == true)
            XCTAssertTrue(detail?.speakers.isEmpty == true)
            let jobs = try await fixture.store.processingJobs(for: input.meetingID)
            XCTAssertEqual(jobs.first?.state, .succeeded)
            let audio = fixture.root.appendingPathComponent(input.copyDirectory + "/system.wav")
            XCTAssertEqual(try Data(contentsOf: audio), original)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.source), original)
        let state = await processor.state()
        XCTAssertEqual(state.vocabularies.count, 2, "Both files must reach required recognition")
        XCTAssertEqual(state.diarizerPreparationCount, 2, "Only one optional acquisition per file")
        XCTAssertEqual(state.releaseCount, 2)
    }

    func testRealFileQueuePreservesIndependentLanguagesAndSerialRelease() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let spanish = try await fixture.admit(language: .fixed(.spanish))
        let english = try await fixture.admit(language: .fixed(.english))
        let processor = ImportQueueProcessor()
        let count = try await fixture.worker(processor).execute(.init())
        XCTAssertEqual(count, 2)
        let expected = [(spanish, "No envíes 2. Don’t."), (english, "Don’t send 2. Café.")]
        for (request, text) in expected {
            let detail = try await fixture.store.detail(request.meetingID)
            XCTAssertEqual(detail?.meeting.lifecycleState, .ready)
            XCTAssertEqual(detail?.segments.map(\.text), [text])
            XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.source.path))
        }
        let state = await processor.state()
        XCTAssertEqual(state.releaseCount, 2)
        XCTAssertEqual(state.maximumConcurrent, 1)
        XCTAssertEqual(state.diarizerPreparationCount, 2)
        XCTAssertEqual(state.vocabularies, [["C++", "café"], ["C++", "café"]])
    }

    func testRequiredFailureKeepsCopyAndNextFileRunsThenRetryNeedsNoOriginal() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let failedInput = try await fixture.admit()
        let other = try await fixture.admit()
        let processor = ImportQueueProcessor(failFirst: true)
        _ = try await fixture.worker(processor).execute(.init())
        let firstDetail = try await fixture.store.detail(failedInput.meetingID)
        let nextDetail = try await fixture.store.detail(other.meetingID)
        XCTAssertEqual(firstDetail?.meeting.lifecycleState, .needsAttention)
        XCTAssertEqual(firstDetail?.meeting.lastProcessingError, "import.processing.failed")
        XCTAssertTrue(firstDetail?.segments.isEmpty == true)
        XCTAssertNotNil(firstDetail?.meeting.audioDirectory)
        XCTAssertEqual(nextDetail?.meeting.lifecycleState, .ready)
        let originalJobs = try await fixture.store.processingJobs(for: failedInput.meetingID)
        try FileManager.default.removeItem(at: fixture.source)
        _ = try await fixture.store.retryAudioImport(for: failedInput.meetingID)
        _ = try await fixture.worker(processor).execute(.init())
        let completed = try await fixture.store.detail(failedInput.meetingID)
        let finalJobs = try await fixture.store.processingJobs(for: failedInput.meetingID)
        XCTAssertEqual(completed?.meeting.lifecycleState, .ready)
        XCTAssertEqual(completed?.meeting.audioDirectory, firstDetail?.meeting.audioDirectory)
        XCTAssertEqual(finalJobs.map(\.id), originalJobs.map(\.id))
    }

    func testUserCancellationStopsHeldWorkAndRejectsItsLateTranscript() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        let started = expectation(description: "real import reached transcriber")
        let hold = AsyncStream<Void>.makeStream()
        let processor = ImportQueueProcessor(hold: hold.stream, onTranscribe: { started.fulfill() })
        let worker = fixture.worker(processor)
        let task = Task { try await worker.execute(.init()) }
        defer { hold.continuation.finish(); task.cancel() }
        await fulfillment(of: [started], timeout: 5)
        _ = try await fixture.store.cancelAudioImport(for: input.meetingID)
        _ = try await task.value
        let detail = try await fixture.store.detail(input.meetingID)
        XCTAssertEqual(detail?.meeting.lastProcessingError, "import.cancelled")
        XCTAssertTrue(detail?.segments.isEmpty == true)
        XCTAssertNotNil(detail?.meeting.audioDirectory)
        let state = await processor.state()
        XCTAssertEqual(state.releaseCount, 1)
        XCTAssertEqual(state.lateResults, 1)
    }

    func testTrashedRunningImportYieldsItsAttemptAndResumesAfterRestore() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        let started = expectation(description: "real import reached transcriber")
        let hold = AsyncStream<Void>.makeStream()
        let processor = ImportQueueProcessor(hold: hold.stream, onTranscribe: { started.fulfill() })
        let worker = fixture.worker(processor)
        let task = Task { try await worker.execute(.init()) }
        defer { hold.continuation.finish(); task.cancel() }
        await fulfillment(of: [started], timeout: 5)
        try await fixture.store.delete(input.meetingID)
        // The heartbeat notices the tombstone and stops held model work.
        _ = try await task.value
        let state = await processor.state()
        XCTAssertEqual(state.lateResults, 1)
        XCTAssertEqual(state.releaseCount, 1)
        try await fixture.store.restore(input.meetingID)
        let yielded = try await fixture.store.processingJobs(for: input.meetingID)
        XCTAssertEqual(yielded.first?.state, .pending)
        XCTAssertEqual(yielded.first?.attempt, 0, "Trash is not a failed attempt")
        _ = try await fixture.worker(ImportQueueProcessor()).execute(.init())
        let resumed = try await fixture.store.processingJobs(for: input.meetingID)
        XCTAssertEqual(resumed.first?.state, .succeeded)
    }

    func testTransientHeartbeatFailureKeepsTheImportAttemptAlive() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        let started = expectation(description: "real import reached transcriber")
        let hold = AsyncStream<Void>.makeStream()
        let processor = ImportQueueProcessor(hold: hold.stream, onTranscribe: { started.fulfill() })
        // While transcription is held, only the heartbeat reads the clock.
        let clock = ClockReadCounter()
        let worker = ProcessAudioImports(
            store: fixture.store, files: fixture.files, makeProcessor: { processor },
            summaries: NoImportSummary(), heartbeatInterval: .milliseconds(10),
            now: { clock.read() })
        let task = Task { try await worker.execute(.init()) }
        defer { hold.continuation.finish(); task.cancel() }
        await fulfillment(of: [started], timeout: 5)
        // Stored progress ahead of the heartbeat's makes every beat throw a
        // non-lease store error until it is put back.
        try await setImportProgress(0.5, for: input.meetingID, in: fixture.store)
        let failingBeats = expectation(description: "heartbeat survived failing beats")
        clock.arm(reads: 3) { failingBeats.fulfill() }
        await fulfillment(of: [failingBeats], timeout: 5)
        try await setImportProgress(0, for: input.meetingID, in: fixture.store)
        hold.continuation.finish()
        _ = try await task.value
        let jobs = try await fixture.store.processingJobs(for: input.meetingID)
        XCTAssertEqual(jobs.map(\.state), [.succeeded])
        XCTAssertEqual(jobs.map(\.attempt), [1])
        let state = await processor.state()
        XCTAssertEqual(state.lateResults, 0)
    }

    func testTaskCancellationSuspendsAndRelaunchResumesSameCopyAndIdentity() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        let started = expectation(description: "processing can now be interrupted")
        let hold = AsyncStream<Void>.makeStream()
        let processor = ImportQueueProcessor(hold: hold.stream, onTranscribe: { started.fulfill() })
        let worker = fixture.worker(processor)
        let task = Task { try await worker.execute(.init()) }
        defer { hold.continuation.finish(); task.cancel() }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Process interruption must not report a completed import")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let suspended = try await fixture.store.processingJobs(for: input.meetingID)
        XCTAssertEqual(suspended.first?.state, .pending)
        try FileManager.default.removeItem(at: fixture.source)
        let reopened = try MeetingStore(databaseURL: fixture.databaseURL)
        let resumed = ProcessAudioImports(store: reopened, files: LocalAudioImportFiles(root: fixture.root),
                                          makeProcessor: { ImportQueueProcessor() }, summaries: NoImportSummary())
        _ = try await resumed.execute(.init())
        let detail = try await reopened.detail(input.meetingID)
        let completed = try await reopened.processingJobs(for: input.meetingID)
        XCTAssertEqual(detail?.meeting.lifecycleState, .ready)
        XCTAssertEqual(completed.map(\.id), suspended.map(\.id))
        XCTAssertEqual(completed.first?.state, .succeeded)
    }

    func testCancellationAfterNativeCopyReopensTheSameReservedStage() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        let copied = expectation(description: "native copy completed before SQLite publication")
        let hold = AsyncStream<Void>.makeStream()
        let files = HeldImportAcquisition(native: fixture.files, hold: hold.stream, didCopy: { copied.fulfill() })
        let worker = fixture.worker(ImportQueueProcessor(), files: files)
        let task = Task { try await worker.execute(.init()) }
        defer { hold.continuation.finish(); task.cancel() }
        await fulfillment(of: [copied], timeout: 5)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation at publication must leave pending work, not success")
        } catch { XCTAssertTrue(error is CancellationError) }
        let stage = fixture.root.appendingPathComponent(input.copyDirectory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stage.path), ["system.wav"])
        let detail = try await fixture.store.detail(input.meetingID)
        XCTAssertEqual(detail?.meeting.audioDirectory, input.copyDirectory)
        let reopened = try MeetingStore(databaseURL: fixture.databaseURL)
        let resumed = ProcessAudioImports(store: reopened, files: LocalAudioImportFiles(root: fixture.root),
                                          makeProcessor: { ImportQueueProcessor() }, summaries: NoImportSummary())
        _ = try await resumed.execute(.init())
        let completed = try await reopened.detail(input.meetingID)
        XCTAssertEqual(completed?.meeting.audioDirectory, input.copyDirectory)
        XCTAssertEqual(completed?.meeting.lifecycleState, .ready)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stage.deletingLastPathComponent().path),
                       [input.copyID.uuidString])
    }

    func testRejectedCopyPublicationRetainsKnownStageAndExplicitRetryReclaimsIt() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        try await fixture.store.database.write { database in
            try database.execute(sql: """
                CREATE TRIGGER reject_copy BEFORE UPDATE ON audioImportInput
                BEGIN SELECT RAISE(ABORT, 'synthetic copy publication rejection'); END
                """)
        }
        let processor = ImportQueueProcessor()
        _ = try await fixture.worker(processor).execute(.init())
        let failed = try await fixture.store.detail(input.meetingID)
        XCTAssertEqual(failed?.meeting.audioDirectory, input.copyDirectory)
        XCTAssertEqual(failed?.meeting.lifecycleState, .needsAttention)
        let state = await processor.state()
        XCTAssertEqual(state.maximumConcurrent, 0)
        let stage = fixture.root.appendingPathComponent(input.copyDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stage.path))
        try await fixture.store.database.write { try $0.execute(sql: "DROP TRIGGER reject_copy") }
        _ = try await fixture.store.retryAudioImport(for: input.meetingID)
        _ = try await fixture.worker(processor).execute(.init())
        let completed = try await fixture.store.detail(input.meetingID)
        XCTAssertEqual(completed?.meeting.audioDirectory, input.copyDirectory)
        XCTAssertEqual(completed?.meeting.lifecycleState, .ready)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stage.deletingLastPathComponent().path),
                       [input.copyID.uuidString])
    }

    func testExpiredOwnerCannotBeReclaimedWhileItsNativeAcquisitionStillRuns() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        let copied = expectation(description: "old native owner is still holding acquisition access")
        let hold = AsyncStream<Void>.makeStream()
        let files = HeldImportAcquisition(native: fixture.files, hold: hold.stream, didCopy: { copied.fulfill() })
        let worker = ProcessAudioImports(store: fixture.store, files: files,
                                         makeProcessor: { ImportQueueProcessor() }, summaries: NoImportSummary())
        let oldTask = Task { try await worker.execute(.init()) }
        defer { hold.continuation.finish(); oldTask.cancel() }
        await fulfillment(of: [copied], timeout: 5)
        try await fixture.store.database.write { database in
            try database.execute(sql: "UPDATE processingJob SET leaseExpiresAt = ? WHERE meetingID = ?",
                                 arguments: [Date().addingTimeInterval(-1), input.meetingID.rawValue.uuidString])
        }
        let contender = ImportQueueProcessor()
        let contended = Date()
        _ = try await fixture.worker(contender).execute(.init())
        // Contention is transient: the job is rescheduled with backoff, not failed.
        let busyJobs = try await fixture.store.processingJobs(for: input.meetingID)
        let busy = try XCTUnwrap(busyJobs.first)
        XCTAssertEqual(busy.state, .pending)
        XCTAssertEqual(busy.errorCode, "import.copy.busy")
        XCTAssertGreaterThan(try XCTUnwrap(busy.notBefore), contended)
        let state = await contender.state()
        XCTAssertEqual(state.maximumConcurrent, 0)
        hold.continuation.finish()
        _ = try await oldTask.value
        let retained = try await fixture.store.detail(input.meetingID)
        XCTAssertEqual(retained?.meeting.audioDirectory, input.copyDirectory)
        XCTAssertTrue(retained?.segments.isEmpty == true)
        // Before the backoff elapses nothing is claimable; afterwards the same
        // job resumes automatically, without an explicit user retry.
        _ = try await fixture.worker(contender).execute(.init())
        let waiting = try await fixture.store.processingJobs(for: input.meetingID)
        XCTAssertEqual(waiting.first?.state, .pending)
        let later = ProcessAudioImports(
            store: fixture.store, files: fixture.files, makeProcessor: { contender },
            summaries: NoImportSummary(), heartbeatInterval: .milliseconds(10),
            now: { Date().addingTimeInterval(120) })
        _ = try await later.execute(.init())
        let completed = try await fixture.store.detail(input.meetingID)
        XCTAssertEqual(completed?.meeting.lifecycleState, .ready)
        XCTAssertEqual(completed?.meeting.audioDirectory, input.copyDirectory)
    }

    func testARefusedModelLeavesEveryFileWaitingWithItsAttempts() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let inputs = [try await fixture.admit(), try await fixture.admit()]
        let settled = try await fixture.worker(RefusedImportProcessor()).execute(.init())
        XCTAssertEqual(settled, 0)
        for input in inputs {
            let jobs = try await fixture.store.processingJobs(for: input.meetingID)
            XCTAssertEqual(jobs.map(\.state), [.pending])
            XCTAssertEqual(jobs.map(\.attempt), [0])
        }
        let resumed = try await fixture.worker(ImportQueueProcessor()).execute(.init())
        XCTAssertEqual(resumed, 2)
        for input in inputs {
            let detail = try await fixture.store.detail(input.meetingID)
            XCTAssertEqual(detail?.meeting.lifecycleState, .ready)
        }
    }

    func testMissingSourcePreservesActionableFailureWithoutPreparingModels() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let input = try await fixture.admit()
        try FileManager.default.removeItem(at: fixture.source)
        let processor = ImportQueueProcessor()
        _ = try await fixture.worker(processor).execute(.init())
        let detail = try await fixture.store.detail(input.meetingID)
        XCTAssertEqual(detail?.meeting.lifecycleState, .needsAttention)
        XCTAssertEqual(detail?.meeting.lastProcessingError, "import.source.unavailable")
        let state = await processor.state()
        XCTAssertEqual(state.maximumConcurrent, 0)
        // A terminal pre-copy failure retires the external bookmark: the queue
        // offers no Retry and the store refuses to resume without reselection.
        let page = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(page.entries.first { $0.id == input.meetingID }?.canRetry, false)
        do {
            _ = try await fixture.store.retryAudioImport(for: input.meetingID)
            XCTFail("A retired source cannot be retried")
        } catch {}
        let payload = try await fixture.store.database.read { database in
            try Data.fetchOne(database, sql: "SELECT payload FROM audioImportInput WHERE meetingID = ?",
                              arguments: [input.meetingID.rawValue.uuidString])
        }
        let retired = try JSONDecoder().decode(AudioImportRequest.self, from: try XCTUnwrap(payload))
        XCTAssertNil(retired.sourceBookmark)
        XCTAssertFalse(retired.canResume)
    }
}

private func setImportProgress(
    _ progress: Double, for meetingID: MeetingID, in store: MeetingStore
) async throws {
    try await store.database.write { database in
        try database.execute(
            sql: "UPDATE processingJob SET progress = ? WHERE meetingID = ?",
            arguments: [progress, meetingID.rawValue.uuidString])
    }
}

/// A wall clock that reports once a given number of reads follow `arm`.
private final class ClockReadCounter: Sendable {
    private struct State {
        var remaining: Int?
        var onReached: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    func read() -> Date {
        let reached: (@Sendable () -> Void)? = state.withLock { state in
            guard let remaining = state.remaining else { return nil }
            state.remaining = remaining - 1
            guard remaining == 1 else { return nil }
            defer { state.onReached = nil }
            return state.onReached
        }
        reached?()
        return Date()
    }

    func arm(reads: Int, onReached: @escaping @Sendable () -> Void) {
        state.withLock { $0 = State(remaining: reads, onReached: onReached) }
    }
}
