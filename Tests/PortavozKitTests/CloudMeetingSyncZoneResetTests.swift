import CloudKit
import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import IntegrationsKit
@testable import StorageKit

final class CloudMeetingSyncZoneResetTests: XCTestCase {
    private var fixture: SyncRecoveryFixture!
    private var delegate: CloudMeetingSyncEngineDelegate!

    override func setUp() async throws {
        fixture = try await SyncRecoveryFixture.make()
        delegate = CloudMeetingSyncEngineDelegate(
            coordinator: fixture.coordinator,
            transportStore: fixture.transportStore)
    }

    override func tearDown() async throws {
        fixture.cleanup()
        fixture = nil
        delegate = nil
    }

    // MARK: - A record or the whole zone is missing

    func testARecordMissingFromTheZoneIsUploadedAgainAsNew() async throws {
        for code in [CKError.Code.unknownItem, .zoneNotFound] {
            var meeting = Meeting(title: "Missing record", startedAt: fixture.now)
            try await upload(meeting)
            meeting.title = "Edited after the record was lost"
            try await fixture.meetingStore.save(meeting)

            try await fixture.failUploads(with: code)

            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertEqual(snapshot.attempts.map(\.phase), [.retryWaiting])
            XCTAssertTrue(snapshot.recordMetadata.isEmpty)
            let receipt = try await fixture.meetingStore.privacyReceipt(for: meeting.id)
            XCTAssertEqual(receipt?.syncDisclosure, .noCloudCopyRecorded)
            try await fixture.transportStore.discardAttempt(for: meeting.id)
            try await acknowledgePending(meeting)
        }
    }

    /// A rewrite is withdrawn when the zone has no record to replace, which
    /// would leave a lost meeting out of iCloud.
    func testARewriteWhoseRecordIsMissingIsStillUploaded() async throws {
        let meeting = Meeting(title: "Legacy asset", startedAt: fixture.now)
        try await fixture.queueRewrite(of: meeting)
        try await fixture.failUploads(with: .unknownItem)

        let uploads = try await fixture.coordinator.stagePendingChanges(at: fixture.now.addingTimeInterval(60))

        XCTAssertEqual(uploads, [recordID(meeting)])
    }

    func testALostZoneIsUploadedAgainAndForgetsWhatItHeld() async throws {
        for reason in [CKDatabase.DatabaseChange.Deletion.Reason.deleted, .encryptedDataReset] {
            let fixture = try await restartFixture()
            let meeting = Meeting(title: "Lost", startedAt: fixture.now)
            try await upload(meeting)
            let localOnly = Meeting(title: "Never uploaded", startedAt: fixture.now)
            try await fixture.meetingStore.save(localOnly)
            try await acknowledgePending(localOnly)
            try await forgetCloudCopy(of: localOnly)
            _ = try await fixture.coordinator.handleFetchedRecord(
                fixture.record(for: MeetingID(), formatVersion: 9, payload: Data()),
                at: fixture.now)
            try await fixture.transportStore.markFullFetchCompleted(
                version: CloudMeetingRecordCodec.currentRecoveryVersion)

            await reportDeletion(reason)

            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertNotNil(snapshot.consentedAccountFingerprint)
            XCTAssertTrue(snapshot.recordMetadata.isEmpty)
            XCTAssertTrue(snapshot.undecodableRecords.isEmpty)
            XCTAssertNil(snapshot.fullFetchCompletedVersion)
            XCTAssertNil(snapshot.zoneReset)
            let lost = try await fixture.meetingStore.privacyReceipt(for: meeting.id)
            XCTAssertEqual(lost?.syncDisclosure, .noCloudCopyRecorded)
            XCTAssertEqual(lost?.syncEncryption, .unknown)

            let uploads = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            XCTAssertEqual(uploads, [recordID(meeting)])
            let encoded = try await fixture.coordinator.encodedRecord(for: recordID(meeting), at: fixture.now)
            let record = try XCTUnwrap(encoded).record
            _ = try await fixture.coordinator.handleSavedRecord(record, at: fixture.now)
            let restored = try await fixture.meetingStore.privacyReceipt(for: meeting.id)
            XCTAssertEqual(restored?.syncDisclosure, .acknowledgedByPrivateCloud)
            XCTAssertEqual(restored?.syncEncryption, .clientEncrypted)
            let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
            XCTAssertTrue(pending.isEmpty)
        }
    }

    func testAMeetingDeletedBeforeTheZoneWasLostStaysDeleted() async throws {
        let meeting = Meeting(title: "Deleted here", startedAt: fixture.now)
        try await upload(meeting)
        try await fixture.meetingStore.delete(meeting.id)
        try await acknowledgePending(meeting)

        await reportDeletion(.deleted)
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(meeting, generation: 9, changedAt: .distantFuture),
            at: fixture.now)

        let live = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertNil(live)
        let pending = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id)
        XCTAssertEqual(pending?.isDeleted, true)
    }

    func testOnlyANewerCopyFromAnotherMacReplacesAReupload() async throws {
        // Dates lose up to a millisecond in the database and in the record.
        for (offset, title) in [(-60.0, "Mine"), (-0.001, "Theirs"), (0, "Theirs"), (60, "Theirs")] {
            let fixture = try await restartFixture()
            let meeting = Meeting(title: "Mine", startedAt: fixture.now)
            let change = try await upload(meeting)
            await reportDeletion(.deleted)
            _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)

            var theirs = meeting
            theirs.title = "Theirs"
            _ = try await fixture.coordinator.handleFetchedRecord(
                fixture.encryptedRecord(
                    theirs,
                    changedAt: change.changedAt.addingTimeInterval(offset)),
                at: fixture.now)

            let local = try await fixture.meetingStore.liveMeeting(meeting.id)
            XCTAssertEqual(local?.title, title, "their copy is \(offset)s newer")
            let isStillQueued = await fixture.transportStore.hasOutgoingAttempt(for: meeting.id)
            XCTAssertEqual(isStillQueued, title == "Mine")
        }
    }

    func testAnEditMadeDuringTheReuploadIsNotReplaced() async throws {
        var meeting = Meeting(title: "Before", startedAt: fixture.now)
        try await upload(meeting)
        await reportDeletion(.deleted)
        meeting.title = "Edited during the reset"
        try await fixture.meetingStore.save(meeting)

        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(meeting, changedAt: .distantFuture),
            at: fixture.now)

        let local = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(local?.title, "Edited during the reset")
    }

    /// Each cycle stages a limited number of meetings; one is enough here.
    func testALargeReuploadContinuesAndWaitsForARecordingToEnd() async throws {
        for title in ["One", "Two"] {
            try await upload(Meeting(title: title, startedAt: fixture.now))
        }
        await reportDeletion(.deleted)
        let coordinator = fixture.coordinator
        let now = fixture.now

        _ = try await coordinator.stagePendingChanges(limit: 1, at: now)
        let paused = DurableMaintenanceGate { _, _ in .pause }
        let recording = await fixture.lifecycle(maintenanceGate: paused).synchronizeNow()
        XCTAssertTrue(recording.hasPendingRecovery)
        XCTAssertFalse(recording.canContinueRecovery)
        let held = CloudMeetingSyncCoordinator(
            meetingStore: fixture.meetingStore,
            transportStore: fixture.transportStore,
            localDeviceID: fixture.localDeviceID,
            maintenanceGate: paused)
        let staged = await fixture.transportStore.readyRecordIDs(at: now)
        let encoded = try await held.encodedRecord(for: XCTUnwrap(staged.first), at: now)
        XCTAssertNil(encoded)

        await fixture.driver.setOnSynchronize {
            for recordID in try await coordinator.stagePendingChanges(limit: 1, at: now) {
                guard let sent = try await coordinator.encodedRecord(for: recordID, at: now) else { continue }
                _ = try await coordinator.handleSavedRecord(sent.record, at: now)
            }
        }
        let first = await fixture.lifecycle().synchronizeNow()
        XCTAssertTrue(first.canContinueRecovery)
        let last = await fixture.lifecycle().synchronizeNow()
        XCTAssertFalse(last.canContinueRecovery)
        XCTAssertEqual(last.phase, .synchronized)
    }

    // MARK: - The user deleted the data

    func testAPurgeUploadsNothingUntilTheUserAsksAgain() async throws {
        for reasons in [[CKDatabase.DatabaseChange.Deletion.Reason.purged], [.deleted, .purged]] {
            let fixture = try await restartFixture()
            var synced = Meeting(title: "Synced", startedAt: fixture.now)
            try await upload(synced)
            let waiting = Meeting(title: "Waiting", startedAt: fixture.now)
            try await fixture.meetingStore.save(waiting)
            _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            let clears = Counter()

            await delegate.handleZoneDeletions(
                reasons.map { (CloudMeetingRecordCodec.zoneID, $0) },
                clearPendingChanges: { clears.increment() })

            XCTAssertEqual(clears.count, 1)
            let lifecycle = fixture.lifecycle()
            let purged = await lifecycle.currentStatus()
            XCTAssertEqual(purged.phase, .paused)
            XCTAssertTrue(purged.zoneWasPurged)
            XCTAssertFalse(purged.isEnabled)
            XCTAssertEqual(purged.progress.queuedTransfers, 0)
            let receipt = try await fixture.meetingStore.privacyReceipt(for: synced.id)
            XCTAssertEqual(receipt?.syncDisclosure, .noCloudCopyRecorded)

            let enabled = await lifecycle.enable()
            XCTAssertTrue(enabled.isEnabled)
            XCTAssertFalse(enabled.zoneWasPurged)
            let afterEnable = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            XCTAssertTrue(afterEnable.isEmpty)

            synced.title = "Edited after turning sync on"
            try await fixture.meetingStore.save(synced)
            let afterEdit = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            XCTAssertEqual(afterEdit, [recordID(synced)])

            _ = await lifecycle.includeExistingLibrary()
            let afterInclude = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            XCTAssertEqual(Set(afterInclude), [recordID(synced), recordID(waiting)])
        }
    }

    func testAPurgeKeepsASharedMeetingFromBeingMergedButNotALocalOne() async throws {
        let shared = Meeting(title: "Shared", startedAt: fixture.now)
        try await upload(shared)
        let local = Meeting(title: "Local", startedAt: fixture.now)
        try await fixture.meetingStore.save(local)

        await reportDeletion(.purged)

        try await fixture.meetingStore.database.read { db in
            XCTAssertTrue(try MeetingStore.wasHandedToSync(shared.id.rawValue.uuidString, in: db))
            XCTAssertFalse(try MeetingStore.wasHandedToSync(local.id.rawValue.uuidString, in: db))
        }
    }

    func testReportsAboutThePurgedZoneAreIgnoredUntilTheNewOneIsSaved() async throws {
        await reportDeletion(.purged)
        _ = await fixture.lifecycle().enable()

        await reportDeletion(.purged)
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNotNil(snapshot.consentedAccountFingerprint)

        await delegate.handleZoneSaves(
            saved: [CloudMeetingRecordCodec.zoneID],
            failed: [],
            clearPendingChanges: {})
        await reportDeletion(.purged)
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertEqual(snapshot.zoneReset, .purged)
    }

    func testOnlyAPurgeOfTheMeetingsZoneStopsSync() async throws {
        let other = CKRecordZone.ID(zoneName: "Other")
        await delegate.handleZoneDeletions([(other, .purged)], clearPendingChanges: {})
        await delegate.handleZoneSaves(
            saved: [],
            failed: [
                (other, CKError(.userDeletedZone)),
                (CloudMeetingRecordCodec.zoneID, CKError(.networkFailure))
            ],
            clearPendingChanges: {})
        let untouched = await fixture.transportStore.currentSnapshot()
        XCTAssertNotNil(untouched.consentedAccountFingerprint)

        await delegate.handleZoneSaves(
            saved: [],
            failed: [(CloudMeetingRecordCodec.zoneID, CKError(.userDeletedZone))],
            clearPendingChanges: {})
        let purged = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(purged.zoneReset, .purged)
    }

    func testAPurgeReportedByAnUploadAppliesNothingElseFromTheBatch() async throws {
        let first = Meeting(title: "First", startedAt: fixture.now)
        let second = Meeting(title: "Second", startedAt: fixture.now)
        try await fixture.meetingStore.save(first)
        try await fixture.meetingStore.save(second)
        _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        let firstSent = try await fixture.coordinator.encodedRecord(for: recordID(first), at: fixture.now)
        let secondSent = try await fixture.coordinator.encodedRecord(for: recordID(second), at: fixture.now)
        let conflict = CKError(.serverRecordChanged, userInfo: [
            CKRecordChangedErrorServerRecordKey: try fixture.record(
                for: second.id,
                payload: MeetingSyncEnvelopeCodec.encode(MeetingSyncEnvelope(
                    meetingID: second.id,
                    sourceDeviceID: fixture.remoteDeviceID,
                    generation: 5,
                    changedAt: .distantFuture,
                    mutation: .delete)))
        ])
        let clears = Counter()

        await delegate.handleFailedRecords(
            [(try XCTUnwrap(secondSent).record, conflict), (try XCTUnwrap(firstSent).record, CKError(.userDeletedZone))],
            clearPendingChanges: { clears.increment() },
            addPendingSave: { _ in XCTFail("nothing may be sent again") },
            removePendingSave: { _ in })

        XCTAssertEqual(clears.count, 1)
        let survivor = try await fixture.meetingStore.liveMeeting(second.id)
        XCTAssertNotNil(survivor)
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(snapshot.zoneReset, .purged)
        XCTAssertTrue(snapshot.attempts.isEmpty)
    }

    // MARK: - Accounts

    func testAResetNeverMovesAnotherAccountsMeetings() async throws {
        let meeting = Meeting(title: "First account", startedAt: fixture.now)
        try await upload(meeting)
        _ = await fixture.lifecycle(account: SyncRecoveryFixture.otherAccount).enable()

        await reportDeletion(.deleted)
        let afterDeletion = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        XCTAssertTrue(afterDeletion.isEmpty)

        await reportDeletion(.purged)
        let receipt = try await fixture.meetingStore.privacyReceipt(for: meeting.id)
        XCTAssertEqual(receipt?.syncDisclosure, .acknowledgedByPrivateCloud)
    }

    func testAReuploadQueuedForOneAccountIsNotSentToAnother() async throws {
        for isAlreadyStaged in [false, true] {
            let fixture = try await restartFixture()
            try await upload(Meeting(title: "First account", startedAt: fixture.now))
            await reportDeletion(.deleted)
            if isAlreadyStaged { _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now) }

            _ = await fixture.lifecycle(account: SyncRecoveryFixture.otherAccount).enable()

            let uploads = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            XCTAssertTrue(uploads.isEmpty)
        }
    }

    func testAReportReceivedWithoutConsentChangesNothing() async throws {
        let meeting = Meeting(title: "Paused", startedAt: fixture.now)
        try await upload(meeting)
        try await fixture.transportStore.revokeConsent()

        await reportDeletion(.purged)
        await delegate.handleZoneSaves(
            saved: [],
            failed: [(CloudMeetingRecordCodec.zoneID, CKError(.userDeletedZone))],
            clearPendingChanges: {})

        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.zoneReset)
        XCTAssertEqual(snapshot.recordMetadata.map(\.meetingID), [meeting.id])
    }

    // MARK: - Interruptions

    func testAnInterruptedReuploadFinishesOnceAtTheNextLaunch() async throws {
        for journalWasSettled in [false, true] {
            let fixture = try await restartFixture()
            let meeting = Meeting(title: "Interrupted", startedAt: fixture.now)
            let change = try await upload(meeting)
            try await fixture.transportStore.markZoneDeleted()
            if journalWasSettled {
                try await fixture.meetingStore.requeueMeetingsMissingFromCloud([meeting.id], at: fixture.now)
            }

            _ = await fixture.lifecycle().resumeIfConsented()

            let pending = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id)
            XCTAssertEqual(pending?.generation, change.generation + 1)
            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertNil(snapshot.zoneReset)
            XCTAssertTrue(snapshot.recordMetadata.isEmpty)
        }
    }

    func testAPurgeThatCannotBeRecordedKeepsSyncOffUntilItCan() async throws {
        let meeting = Meeting(title: "Interrupted purge", startedAt: fixture.now)
        try await upload(meeting)
        try await fixture.meetingStore.save(Meeting(title: "Waiting", startedAt: fixture.now))
        try await failJournalWrites(true)
        let lifecycle = fixture.lifecycle()
        let driver = fixture.driver
        await driver.setOnSynchronize {
            await driver.delegate?.handleZoneDeletions(
                [(CloudMeetingRecordCodec.zoneID, .purged)],
                clearPendingChanges: {})
        }

        let failed = await lifecycle.synchronizeNow()
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertFalse(failed.isEnabled)
        XCTAssertFalse(failed.zoneWasPurged)
        let blocked = await lifecycle.enable()
        XCTAssertEqual(blocked.failure, .journalUnavailable)
        XCTAssertFalse(blocked.isEnabled)

        try await failJournalWrites(false)
        let resumed = await fixture.lifecycle().resumeIfConsented()
        XCTAssertTrue(resumed.zoneWasPurged)
        let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
        XCTAssertTrue(pending.isEmpty)
    }

    func testAPurgeExplainsTheCycleItInterrupts() async throws {
        let driver = fixture.driver
        await driver.setOnSynchronize {
            await driver.delegate?.handleZoneDeletions(
                [(CloudMeetingRecordCodec.zoneID, .purged)],
                clearPendingChanges: {})
            throw CloudMeetingSyncPlatformError.synchronizationFailed
        }

        let status = await fixture.lifecycle().synchronizeNow()

        XCTAssertNil(status.failure)
        XCTAssertTrue(status.zoneWasPurged)
        let cancels = await driver.cancelCount
        XCTAssertEqual(cancels, 1)
    }

    /// The engine's checkpoint would otherwise move past the deletion, and it
    /// would never be reported again.
    func testNothingIsAppliedOrCheckpointedAfterAReportThatWasNotRecorded() async throws {
        let meeting = Meeting(title: "Mine", startedAt: fixture.now)
        try await upload(meeting)
        let checkpoints = Counter()
        await delegate.handleStateUpdate { checkpoints.increment() }
        XCTAssertEqual(checkpoints.count, 1)
        try await failJournalWrites(true)

        await reportDeletion(.deleted)
        try await failJournalWrites(false)
        await delegate.handleStateUpdate { checkpoints.increment() }
        var theirs = meeting
        theirs.title = "Theirs"
        await delegate.handleFetchedRecords(
            modifications: [try fixture.encryptedRecord(theirs, changedAt: .distantFuture)],
            deletions: [])

        XCTAssertEqual(checkpoints.count, 1)
        let canSend = await delegate.canSend()
        XCTAssertFalse(canSend)
        let local = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(local?.title, "Mine")
    }

    func testEachCycleFetchesBeforeItSends() async throws {
        for (canSend, prepared, expected) in [
            (false, [], "fetch"),
            (true, [1, 0], "fetch prepare send prepare"),
            (true, [1, 1], "fetch prepare send prepare send")
        ] {
            let trace = Trace(prepared: prepared)
            try await CloudKitMeetingSyncDriver.runCycle(CloudKitMeetingSyncDriver.Steps(
                fetch: { await trace.add("fetch") },
                prepare: { await trace.prepare() },
                send: { await trace.add("send") },
                canSend: { canSend }))
            let steps = await trace.steps
            XCTAssertEqual(steps.joined(separator: " "), expected)
        }
    }
}

private extension CloudMeetingSyncZoneResetTests {
    func restartFixture() async throws -> SyncRecoveryFixture {
        fixture.cleanup()
        try await setUp()
        return fixture
    }

    func recordID(_ meeting: Meeting) -> CKRecord.ID {
        CloudMeetingRecordCodec.recordID(for: meeting.id)
    }

    /// Leaves the meeting as it is after iCloud confirmed its upload.
    @discardableResult
    func upload(_ meeting: Meeting) async throws -> MeetingSyncChange {
        let change = try await fixture.saveAndAcknowledge(meeting, encryption: .clientEncrypted)
        try await fixture.transportStore.rememberRecord(fixture.encryptedRecord(
            meeting,
            from: fixture.localDeviceID,
            generation: change.generation))
        return change
    }

    func acknowledgePending(_ meeting: Meeting) async throws {
        let pending = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id)
        try await fixture.meetingStore.acknowledgeMeetingSync(XCTUnwrap(pending))
    }

    func forgetCloudCopy(of meeting: Meeting) async throws {
        try await fixture.meetingStore.database.write { db in
            try db.execute(
                sql: "UPDATE meetingSyncState SET hasCloudCopy = 0 WHERE meetingID = ?",
                arguments: [meeting.id.rawValue.uuidString])
        }
    }

    func reportDeletion(_ reason: CKDatabase.DatabaseChange.Deletion.Reason) async {
        await delegate.handleZoneDeletions(
            [(CloudMeetingRecordCodec.zoneID, reason)],
            clearPendingChanges: {})
    }

    func failJournalWrites(_ shouldFail: Bool) async throws {
        try await fixture.meetingStore.database.write { db in
            try db.execute(sql: shouldFail
                ? """
                    CREATE TRIGGER fail_journal BEFORE UPDATE ON meetingSyncState
                    BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                    """
                : "DROP TRIGGER fail_journal")
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

private actor Trace {
    private(set) var steps: [String] = []
    private var prepared: [Int]

    init(prepared: [Int]) { self.prepared = prepared }
    func add(_ step: String) { steps.append(step) }
    func prepare() -> Int {
        steps.append("prepare")
        return prepared.isEmpty ? 0 : prepared.removeFirst()
    }
}
