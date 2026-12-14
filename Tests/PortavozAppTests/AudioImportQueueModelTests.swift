import ApplicationKit
import Foundation
import GRDB
import os
import PortavozCore
import XCTest
@testable import portavoz_app
@testable import PortavozTestSupport
@testable import StorageKit

@MainActor
final class AudioImportQueueModelTests: XCTestCase {
    func testScriptedRecognitionCannotBeEnabledWithoutTemporaryStoreAndExplicitFixture() async {
        for arguments in [[], ["-audio-import-ui-fixture"], ["-use-temp-store"],
                          ["-audio-import-diarizer-unavailable"],
                          ["-use-temp-store", "-audio-import-diarizer-unavailable"],
                          ["-use-temp-store", "-audio-import-hold-first"],
                          ["-use-temp-store", "-audio-import-fail-mutations-once", "-audio-import-expired-owner"]] {
            XCTAssertNil(AudioImportUITestFixture.makeIfRequested(arguments: arguments))
        }
        XCTAssertNotNil(AudioImportUITestFixture.makeIfRequested(
            arguments: ["-use-temp-store", "-audio-import-ui-fixture"]))
    }

    func testOptionalDiarizerFaultRequiresTheDisposableFixture() async throws {
        let unavailable = try XCTUnwrap(AudioImportUITestFixture.makeIfRequested(arguments: [
            "-use-temp-store", "-audio-import-ui-fixture", "-audio-import-diarizer-unavailable"]))
        do { try await unavailable.prepareDiarizer(); XCTFail("Fault must reach the actual worker capability") }
        catch { XCTAssertFalse(error is CancellationError) }
        let ordinary = try XCTUnwrap(AudioImportUITestFixture.makeIfRequested(arguments: [
            "-use-temp-store", "-audio-import-ui-fixture"]))
        try await ordinary.prepareDiarizer()
    }

    func testMutationFixtureFailuresAreOneShotAndClockAdvancesOnlyWhenRequested() async throws {
        let ordinary = try XCTUnwrap(AudioImportUITestFixture.makeIfRequested(
            arguments: ["-use-temp-store", "-audio-import-ui-fixture"]))
        XCTAssertEqual(ordinary.clockOffset, 0)
        try await ordinary.beforeCancellation()
        try await ordinary.beforeLibraryDeletion()
        let faults = try XCTUnwrap(AudioImportUITestFixture.makeIfRequested(arguments: [
            "-use-temp-store", "-audio-import-ui-fixture", "-audio-import-fail-mutations-once",
            "-audio-import-expired-owner"]))
        XCTAssertEqual(faults.clockOffset, 121)
        do { try await faults.beforeCancellation(); XCTFail("fixture must reject first cancel") }
        catch { XCTAssertTrue(error is AudioImportQueueError) }
        try await faults.beforeCancellation()
        do { try await faults.beforeLibraryDeletion(); XCTFail("fixture must reject first deletion") }
        catch { XCTAssertTrue(error is AudioImportQueueError) }
        try await faults.beforeLibraryDeletion()
    }

    func testDismissalResubscribesAfterObservationFailureWithoutReplayingWork() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        _ = try await fixture.admit()
        let client = ImportQueueModelClient(fixture: fixture)
        client.observationFailures = 1
        let model = AudioImportQueueModel(client: client)
        model.showPage(0)
        try await waitForState { model.error != nil }
        model.dismissError()
        try await waitForState { model.page.total == 1 }
        XCTAssertNil(model.error)
        XCTAssertEqual(model.page.entries.first?.job.state, .pending)
        XCTAssertFalse(model.isDraining, "Dismissing a read error is not consent to retry processing")
        await model.suspend()
    }

    func testSpotlightExclusionReachesTheQueueAndAFailureStaysVisible() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        _ = try await fixture.admit()
        let client = ImportQueueModelClient(fixture: fixture)
        let model = AudioImportQueueModel(client: client)
        model.showPage(0)
        try await waitForState { model.page.total == 1 }
        let id = try XCTUnwrap(model.page.entries.first?.id)

        client.exclusionFails = true
        await model.setExcludedFromSpotlight(true, for: id)
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.page.entries.first?.excludeFromSystemIndex, false)

        client.exclusionFails = false
        await model.setExcludedFromSpotlight(true, for: id)
        try await waitForState { model.page.entries.first?.excludeFromSystemIndex == true }
        XCTAssertNil(model.error, "a successful second attempt retires the failure")
        await model.suspend()
    }

    func testARecoveredExclusionRestartsAFailedObservation() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let id = try await fixture.admit().meetingID
        let client = ImportQueueModelClient(fixture: fixture)
        client.observationFailures = 1
        let model = AudioImportQueueModel(client: client)
        model.showPage(0)
        try await waitForState { model.error != nil }

        client.exclusionFails = true
        await model.setExcludedFromSpotlight(true, for: id)
        client.exclusionFails = false
        await model.setExcludedFromSpotlight(true, for: id)
        XCTAssertNil(model.error)
        try await waitForState { model.page.entries.first?.excludeFromSystemIndex == true }
        await model.suspend()
    }

    func testARecoveredDrainRestartsAFailedObservation() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        _ = try await fixture.admit()
        let client = ImportQueueModelClient(fixture: fixture)
        client.observationFailures = 1
        let model = AudioImportQueueModel(client: client, failureBackoff: 1)
        model.showPage(0)
        try await waitForState { model.error != nil }
        try await fixture.store.database.write { try $0.execute(sql: """
            CREATE TRIGGER rejectClaims BEFORE UPDATE ON processingJob
            BEGIN SELECT RAISE(ABORT, 'busy'); END
            """) }
        model.start()
        try await waitForState { client.workerStarts == 1 && !model.isDraining }
        try await fixture.store.database.write { try $0.execute(sql: "DROP TRIGGER rejectClaims") }
        try await waitForState { client.workerStarts > 1 && !model.isDraining && model.error == nil }
        try await waitForState { model.page.total == 1 }
        await model.suspend()
    }

    func testARecoveredDrainKeepsAnExclusionFailureVisible() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        _ = try await fixture.admit()
        let client = ImportQueueModelClient(fixture: fixture)
        let model = AudioImportQueueModel(client: client, failureBackoff: 1)
        // The first drain claims against a store that rejects writes.
        try await fixture.store.database.write { try $0.execute(sql: """
            CREATE TRIGGER rejectClaims BEFORE UPDATE ON processingJob
            BEGIN SELECT RAISE(ABORT, 'busy'); END
            """) }
        model.start()
        try await waitForState { model.error != nil && !model.isDraining }
        client.exclusionFails = true
        let id = try XCTUnwrap(model.page.entries.first?.id)
        await model.setExcludedFromSpotlight(true, for: id)
        let failure = model.error
        try await fixture.store.database.write { try $0.execute(sql: "DROP TRIGGER rejectClaims") }
        try await waitForState { client.workerStarts > 1 && !model.isDraining }
        XCTAssertEqual(model.error, failure)
        await model.suspend()
    }

    func testActualAdmissionDrainsTwoLanguagesAndKeepsOriginalBytes() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let completed = expectation(description: "queue drained")
        let client = ImportQueueModelClient(fixture: fixture, onFinish: { completed.fulfill() })
        let model = AudioImportQueueModel(client: client)
        let original = try Data(contentsOf: fixture.source)
        try await model.admit([fixture.source, fixture.source])
        await fulfillment(of: [completed], timeout: 10)
        let page = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(page.entries.count, 2)
        XCTAssertTrue(page.entries.allSatisfy { $0.job.state == .succeeded })
        XCTAssertEqual(page.unfinished, 0)
        XCTAssertEqual(try Data(contentsOf: fixture.source), original)
        XCTAssertFalse(model.isDraining)
        XCTAssertNil(model.error)
        let state = await client.processor.state()
        XCTAssertEqual(state.maximumConcurrent, 1)
        XCTAssertEqual(state.releaseCount, 2)
        await model.suspend()
    }

    func testCancelDuringRealTranscriptionRejectsLateOutputAndContinuesOtherFile() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let completed = expectation(description: "replacement drain finished")
        let hold = AsyncStream<Void>.makeStream()
        let processor = ImportQueueProcessor(hold: hold.stream)
        completed.expectedFulfillmentCount = 2
        let client = ImportQueueModelClient(fixture: fixture, processor: processor, onFinish: { completed.fulfill() })
        let model = AudioImportQueueModel(client: client)
        // Admit first alone so cancellation cannot accidentally target the second.
        try await model.admit([fixture.source])
        let current = try await awaitCurrent(model)
        try await model.admit([fixture.source])
        await model.cancel(current)
        hold.continuation.finish()
        await fulfillment(of: [completed], timeout: 10)
        let page = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(page.entries.first { $0.id == current }?.job.state, .cancelled)
        XCTAssertEqual(page.entries.filter { $0.job.state == .succeeded }.count, 1)
        let detail = try await fixture.store.detail(current)
        XCTAssertTrue(detail?.segments.isEmpty == true)
        XCTAssertNil(model.error)
        client.onFinish = {}
        await model.suspend()
    }

    func testSuspendAndNewSupervisorResumePublishedCopyWithoutOriginal() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let entered = expectation(description: "copy published, transcription held")
        let hold = AsyncStream<Void>.makeStream()
        let client = ImportQueueModelClient(fixture: fixture,
            processor: ImportQueueProcessor(hold: hold.stream, onTranscribe: { entered.fulfill() }))
        let model = AudioImportQueueModel(client: client)
        try await model.admit([fixture.source])
        await fulfillment(of: [entered], timeout: 10)
        await model.suspend()
        let pending = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(pending.entries.first?.job.state, .pending)
        try FileManager.default.removeItem(at: fixture.source)
        let completed = expectation(description: "new supervisor finished")
        let nextClient = ImportQueueModelClient(fixture: fixture, onFinish: { completed.fulfill() })
        let next = AudioImportQueueModel(client: nextClient)
        next.start()
        await fulfillment(of: [completed], timeout: 10)
        let resumed = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(resumed.entries.first?.job.state, .succeeded)
        await next.suspend()
    }

    func testSuspendCancelsAndJoinsAnInFlightIdleWakeRead() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let entered = expectation(description: "idle query entered")
        let cancelled = expectation(description: "idle query cancelled with its owner")
        let client = ImportQueueModelClient(fixture: fixture)
        var query: CheckedContinuation<Date?, any Error>?
        client.nextWake = {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    query = continuation
                    entered.fulfill()
                }
            } onCancel: { cancelled.fulfill() }
        }
        let model = AudioImportQueueModel(client: client)
        model.start()
        await fulfillment(of: [entered], timeout: 10)
        let suspension = Task { await model.suspend() }
        await fulfillment(of: [cancelled], timeout: 2)
        // Even an uncooperative storage read must be joined. Returning a
        // non-cancellation error cannot publish feedback after suspension.
        try XCTUnwrap(query).resume(throwing: QueueModelTestError.timeout)
        await suspension.value
        XCTAssertFalse(model.isDraining)
        XCTAssertNil(model.error)
        XCTAssertEqual(client.workerStarts, 1)
    }

    func testAdmissionDuringIdleWakeReadQueuesOneReplacementOwner() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let entered = expectation(description: "first idle query entered")
        let finished = expectation(description: "admitted replacement finished")
        let client = ImportQueueModelClient(fixture: fixture)
        var query: CheckedContinuation<Date?, any Error>?
        client.nextWake = {
            try await withCheckedThrowingContinuation { continuation in
                query = continuation
                entered.fulfill()
            }
        }
        let model = AudioImportQueueModel(client: client)
        model.start()
        await fulfillment(of: [entered], timeout: 10)
        client.nextWake = { nil }
        client.onFinish = { finished.fulfill() }
        try await model.admit([fixture.source])
        XCTAssertEqual(client.workerStarts, 1, "Idle inspection still belongs to the current drain")
        try XCTUnwrap(query).resume(returning: nil)
        await fulfillment(of: [finished], timeout: 10)
        await model.suspend()
        let page = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(page.entries.map(\.job.state), [.succeeded])
        XCTAssertEqual(client.workerStarts, 2)
        XCTAssertNil(model.error)
    }

    func testFailedClaimBacksOffAnOverdueWakeInsteadOfRestartingImmediately() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        _ = try await fixture.admit()
        try await failNextClaim(fixture)
        let finished = expectation(description: "failed drain finished")
        finished.assertForOverFulfill = false
        let client = ImportQueueModelClient(fixture: fixture, onFinish: { finished.fulfill() })
        client.nextWake = { Date() }
        let model = AudioImportQueueModel(client: client)
        model.start()
        await fulfillment(of: [finished], timeout: 10)
        client.onFinish = {}
        try await Task.sleep(for: .seconds(1))

        XCTAssertNotNil(model.error)
        XCTAssertEqual(client.workerStarts, 1, "A busy claim must not re-kick an overdue wake at once")
        await model.suspend()
    }

    func testFailedClaimOnUnscheduledImportRetriesAfterBackoff() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        _ = try await fixture.admit()
        try await failNextClaim(fixture)
        let failed = expectation(description: "failed drain finished")
        let retried = expectation(description: "backoff retry finished")
        let client = ImportQueueModelClient(fixture: fixture)
        var wakeReads = 0
        client.nextWake = { wakeReads += 1; return nil }
        let model = AudioImportQueueModel(client: client, failureBackoff: 0.2)
        // Read at the failed finish itself: the retry may already run before the test resumes.
        var atFailure: (error: String?, wakeReads: Int, workerStarts: Int)?
        client.onFinish = { [unowned client, unowned model] in
            guard atFailure == nil else { retried.fulfill(); return }
            atFailure = (model.error, wakeReads, client.workerStarts)
            failed.fulfill()
        }
        model.start()
        await fulfillment(of: [failed, retried], timeout: 10, enforceOrder: true)

        XCTAssertNotNil(atFailure?.error)
        XCTAssertEqual(atFailure?.wakeReads, 0, "A failed drain retries without consulting the persisted deadline")
        XCTAssertEqual(atFailure?.workerStarts, 1)
        let page = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(page.entries.map(\.job.state), [.succeeded])
        XCTAssertNil(model.error)
        XCTAssertEqual(client.workerStarts, 2, "Admitted work without a retry date must not wait for another signal")
        client.onFinish = {}
        await model.suspend()
    }

    func testStorageMoveExcludesAdmissionAndDoesNotInventSuccess() async throws {
        let fixture = try ImportQueueFixture()
        defer { fixture.remove() }
        let client = ImportQueueModelClient(fixture: fixture)
        let model = AudioImportQueueModel(client: client)
        try model.beginStorageMove()
        do {
            try await model.admit([fixture.source])
            XCTFail("Admission cannot race a recordings-root move")
        } catch {}
        let page = try await fixture.store.audioImportQueuePage()
        XCTAssertEqual(page.total, 0)
        XCTAssertFalse(model.isAdmitting)
        model.endStorageMove()
        await model.suspend()
    }

    /// Fails exactly one claim on the store's own connection, so the fault ends
    /// deterministically rather than when another connection releases a lock.
    private func failNextClaim(_ fixture: ImportQueueFixture) async throws {
        let remaining = OSAllocatedUnfairLock(initialState: 1)
        // The count lives outside SQLite, so the claim's rollback cannot restore it.
        let fault = DatabaseFunction("failNextClaim", argumentCount: 0, pure: false) { _ in
            let fails: Bool = remaining.withLock { count in
                defer { count = max(0, count - 1) }
                return count > 0
            }
            return fails
        }
        try await fixture.store.database.writeWithoutTransaction { database in
            database.add(function: fault)
            try database.execute(sql: """
                CREATE TEMP TRIGGER failNextClaim BEFORE UPDATE OF state ON main.processingJob
                WHEN OLD.state = 'pending' AND NEW.state = 'running' AND failNextClaim()
                BEGIN SELECT RAISE(ABORT, 'claim failed by the test'); END
                """)
        }
    }

    private func waitForState(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw QueueModelTestError.timeout
    }

    private func awaitCurrent(_ model: AudioImportQueueModel) async throws -> MeetingID {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let id = model.currentID, model.phase == .transcribing { return id }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw QueueModelTestError.timeout
    }
}

private enum QueueModelTestError: Error { case timeout }

@MainActor
private final class ImportQueueModelClient: AudioImportQueueClient {
    let fixture: ImportQueueFixture
    let processor: ImportQueueProcessor
    var onFinish: () -> Void
    var observationFailures = 0
    var exclusionFails = false
    var workerStarts = 0
    var nextWake: (() async throws -> Date?)?

    init(fixture: ImportQueueFixture, processor: ImportQueueProcessor = ImportQueueProcessor(),
         onFinish: @escaping () -> Void = {}) {
        self.fixture = fixture
        self.processor = processor
        self.onFinish = onFinish
    }
    func observeAudioImports(offset: Int) -> AsyncThrowingStream<AudioImportQueuePage, Error> {
        if observationFailures > 0 {
            observationFailures -= 1
            return AsyncThrowingStream { $0.finish(throwing: QueueModelTestError.timeout) }
        }
        return fixture.store.observeAudioImportQueue(offset: offset)
    }
    func admitAudioImports(_ urls: [URL]) async throws {
        var inputs: [AudioImportRequest] = []
        for (index, url) in urls.enumerated() {
            inputs.append(try await fixture.files.prepareSelection(
                url, meetingID: MeetingID(), title: "Synthetic audio \(index)",
                preferences: .init(transcriptLanguage: index == 0 ? .fixed(.spanish) : .fixed(.english),
                                   summaryLanguage: .followSpokenLanguage,
                                   summaryFallbackLanguage: .english, vocabulary: ["Don’t", "café"])))
        }
        _ = try await fixture.store.enqueueAudioImports(inputs)
    }
    func makeAudioImportWorker() -> ProcessAudioImports {
        workerStarts += 1
        return fixture.worker(processor)
    }
    func nextAudioImportWake() async throws -> Date? {
        if let nextWake { return try await nextWake() }
        return try await fixture.store.nextScheduledProcessingDate(kinds: [.audioImport])
    }
    func cancelAudioImport(_ id: MeetingID) async throws { try await fixture.store.cancelAudioImport(for: id) }
    func retryAudioImport(_ id: MeetingID) async throws { try await fixture.store.retryAudioImport(for: id) }
    func setMeetingExcludedFromSpotlight(_ excluded: Bool, meetingID: MeetingID) async throws {
        if exclusionFails { throw QueueModelTestError.timeout }
        try await fixture.store.setExcludeFromSystemIndex(excluded, for: meetingID)
    }
    func audioImportWorkFinished() { onFinish() }
}
