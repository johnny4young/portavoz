import CloudKit
import Foundation
import GRDB
@testable import IntegrationsKit
import PortavozCore
@testable import StorageKit
import XCTest

final class CloudMeetingSyncEngineDelegateTests: XCTestCase {
    private let localDeviceID = UUID(uuidString: "60000000-0000-0000-0000-000000000001")!
    private let remoteDeviceID = UUID(uuidString: "60000000-0000-0000-0000-000000000002")!
    private let accountFingerprint = CloudMeetingSyncStateStore.accountFingerprint(
        forCloudRecordName: "delegate-test-user")

    func testFetchedDatabaseDeletionsHandleEachReasonMixedBatchAndForeignZone() async throws {
        // Foreign zone deletion is ignored.
        do {
            let fixture = try await makeFixture()
            defer { fixture.cleanup() }
            let meeting = Meeting(title: "Foreign zone", startedAt: Date(timeIntervalSince1970: 1_785_000_000))
            try await fixture.meetingStore.save(meeting)
            let record = try await saveMeeting(meeting, through: fixture.coordinator)
            try await fixture.transportStore.rememberRecord(record)

            let tracker = PendingChangesTracker()
            await fixture.delegate.handleFetchedDatabaseDeletions(
                [CloudSyncZoneDeletion(zoneID: CKRecordZone.ID(zoneName: "OtherZone"), reason: .purged)],
                clearPendingChanges: { tracker.recordClear() })

            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertNotNil(snapshot.consentedAccountFingerprint)
            XCTAssertFalse(snapshot.recordMetadata.isEmpty)
            XCTAssertNil(snapshot.zonePurgedAt)
            XCTAssertEqual(tracker.clearCount, 0)
        }

        // .deleted and .encryptedDataReset preserve consent and engine state, clear metadata, and requeue.
        for reason in [CloudSyncZoneDeletionReason.deleted, .encryptedDataReset] {
            let fixture = try await makeFixture()
            defer { fixture.cleanup() }
            let stateBlob = Data("engine-state-\(reason)".utf8)
            try await fixture.transportStore.persistEngineStateData(stateBlob)
            let meeting = Meeting(title: "Vanished \(reason)", startedAt: Date(timeIntervalSince1970: 1_785_000_100))
            try await fixture.meetingStore.save(meeting)
            _ = try await saveMeeting(meeting, through: fixture.coordinator)

            let tracker = PendingChangesTracker()
            await fixture.delegate.handleFetchedDatabaseDeletions(
                [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: reason)],
                clearPendingChanges: { tracker.recordClear() })

            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertNotNil(snapshot.consentedAccountFingerprint)
            XCTAssertEqual(snapshot.engineStateData, stateBlob)
            XCTAssertTrue(snapshot.recordMetadata.isEmpty)
            XCTAssertTrue(snapshot.replayCursors.isEmpty)
            XCTAssertNil(snapshot.zonePurgedAt)
            XCTAssertNil(snapshot.pendingZoneReset)
            XCTAssertEqual(tracker.clearCount, 0)
            let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
            XCTAssertEqual(pending.map(\.meetingID), [meeting.id])
        }

        // .purged, .unknown, and mixed [.deleted, .purged] all fail closed as purge.
        let purgeCases: [[CloudSyncZoneDeletionReason]] = [
            [.purged],
            [.unknown],
            [.deleted, .purged],
            [.encryptedDataReset, .unknown],
        ]
        for reasons in purgeCases {
            let fixture = try await makeFixture()
            defer { fixture.cleanup() }
            try await fixture.transportStore.persistEngineStateData(Data("engine-state".utf8))
            let meeting = Meeting(title: "Purge \(reasons)", startedAt: Date(timeIntervalSince1970: 1_785_000_200))
            try await fixture.meetingStore.save(meeting)
            _ = try await saveMeeting(meeting, through: fixture.coordinator)

            let tracker = PendingChangesTracker()
            await fixture.delegate.handleFetchedDatabaseDeletions(
                reasons.map { CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: $0) },
                clearPendingChanges: { tracker.recordClear() })

            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertNil(snapshot.consentedAccountFingerprint)
            XCTAssertNil(snapshot.engineStateData)
            XCTAssertNotNil(snapshot.zonePurgedAt)
            XCTAssertNil(snapshot.pendingZoneReset)
            XCTAssertTrue(snapshot.attempts.isEmpty)
            XCTAssertEqual(tracker.clearCount, 1)
            let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
            XCTAssertTrue(pending.isEmpty)
        }
    }

    func testAwaitingZoneRecreationIgnoresHistoricalDeletionsUntilSavedZoneClearsFlag() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }
        await fixture.delegate.handleFetchedDatabaseDeletions(
            [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .purged)],
            clearPendingChanges: {})
        try await fixture.transportStore.grantConsent(
            forAccountFingerprint: accountFingerprint,
            at: Date(timeIntervalSince1970: 1_785_001_000))
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.awaitingZoneRecreation)

        // Historical purge ignored while awaitingZoneRecreation is set.
        let tracker = PendingChangesTracker()
        await fixture.delegate.handleFetchedDatabaseDeletions(
            [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .purged)],
            clearPendingChanges: { tracker.recordClear() })
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.awaitingZoneRecreation)
        XCTAssertNotNil(snapshot.consentedAccountFingerprint)
        XCTAssertEqual(tracker.clearCount, 0)

        // Saving a foreign zone does not clear awaitingZoneRecreation.
        await fixture.delegate.handleSentDatabaseChanges(
            savedZoneIDs: [CKRecordZone.ID(zoneName: "OtherZone")],
            failedZoneSaves: [],
            clearPendingChanges: { tracker.recordClear() })
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.awaitingZoneRecreation)

        // Saving the meetings zone clears awaitingZoneRecreation.
        await fixture.delegate.handleSentDatabaseChanges(
            savedZoneIDs: [CloudMeetingRecordCodec.zoneID],
            failedZoneSaves: [],
            clearPendingChanges: { tracker.recordClear() })
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertFalse(snapshot.awaitingZoneRecreation)

        // Subsequent purge is now honored.
        await fixture.delegate.handleFetchedDatabaseDeletions(
            [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .purged)],
            clearPendingChanges: { tracker.recordClear() })
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertNotNil(snapshot.zonePurgedAt)
        XCTAssertEqual(tracker.clearCount, 1)
    }

    func testSentDatabaseChangesFailedZoneSaveUserDeletedZonePurgesEvenWhileAwaitingRecreation() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanup() }
        await fixture.delegate.handleFetchedDatabaseDeletions(
            [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .purged)],
            clearPendingChanges: {})
        try await fixture.transportStore.grantConsent(
            forAccountFingerprint: accountFingerprint,
            at: Date(timeIntervalSince1970: 1_785_002_000))
        let tracker = PendingChangesTracker()

        // Foreign zone failure and non-purge meetings-zone error are ignored.
        await fixture.delegate.handleSentDatabaseChanges(
            savedZoneIDs: [],
            failedZoneSaves: [
                CloudSyncFailedZoneSave(
                    zoneID: CKRecordZone.ID(zoneName: "OtherZone"),
                    error: CKError(.userDeletedZone)),
                CloudSyncFailedZoneSave(
                    zoneID: CloudMeetingRecordCodec.zoneID,
                    error: CKError(.networkFailure)),
            ],
            clearPendingChanges: { tracker.recordClear() })
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNotNil(snapshot.consentedAccountFingerprint)
        XCTAssertTrue(snapshot.awaitingZoneRecreation)
        XCTAssertEqual(tracker.clearCount, 0)

        // .userDeletedZone on meetings zone purges even while awaitingZoneRecreation is true.
        await fixture.delegate.handleSentDatabaseChanges(
            savedZoneIDs: [],
            failedZoneSaves: [
                CloudSyncFailedZoneSave(
                    zoneID: CloudMeetingRecordCodec.zoneID,
                    error: CKError(.userDeletedZone)),
            ],
            clearPendingChanges: { tracker.recordClear() })
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertNotNil(snapshot.zonePurgedAt)
        XCTAssertFalse(snapshot.awaitingZoneRecreation)
        XCTAssertEqual(tracker.clearCount, 1)
    }

    func testPartialPurgeFailureInSentChangesStopsBatchAndBlocksServerConflictMutation() async throws {
        let fixture = try await makeFixture(inlinePayloadLimit: 1)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_785_003_000)
        let first = Meeting(title: "First outgoing", startedAt: now)
        let second = Meeting(title: "Second outgoing", startedAt: now.addingTimeInterval(1))
        try await fixture.meetingStore.save(first)
        try await fixture.meetingStore.save(second)
        let stagedIDs = try await fixture.coordinator.stagePendingChanges(at: now)
        XCTAssertEqual(stagedIDs.count, 2)

        let firstRecordID = CloudMeetingRecordCodec.recordID(for: first.id)
        let secondRecordID = CloudMeetingRecordCodec.recordID(for: second.id)
        let firstEncodedValue = try await fixture.coordinator.encodedRecord(for: firstRecordID, at: now)
        let secondEncodedValue = try await fixture.coordinator.encodedRecord(for: secondRecordID, at: now)
        let firstEncoded = try XCTUnwrap(firstEncodedValue)
        let secondEncoded = try XCTUnwrap(secondEncodedValue)
        let secondAssetURL = try XCTUnwrap(secondEncoded.assetURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondAssetURL.path))

        let remoteSecond = try makeRemoteRecord(
            meetingID: second.id,
            title: "Remote overwrite must not apply",
            startedAt: second.startedAt,
            changedAt: now.addingTimeInterval(30),
            generation: 5,
            assetDirectory: fixture.root)

        try await installFailSyncStateUpdateTrigger(in: fixture.meetingStore)

        let tracker = PendingChangesTracker()
        await fixture.delegate.handleSentRecordZoneChanges(
            savedRecords: [],
            failedRecordSaves: [
                CloudSyncFailedRecordSave(record: firstEncoded.record, error: CKError(.userDeletedZone)),
                CloudSyncFailedRecordSave(
                    record: secondEncoded.record,
                    error: CKError(
                        .serverRecordChanged,
                        userInfo: [CKRecordChangedErrorServerRecordKey: remoteSecond])),
            ],
            clearPendingChanges: { tracker.recordClear() },
            addPendingSave: { tracker.recordAdd($0) },
            removePendingSave: { tracker.recordRemove($0) })

        let isDBFailure = await fixture.delegate.isDatabaseChangeFailure()
        XCTAssertTrue(isDBFailure)
        XCTAssertEqual(tracker.clearCount, 1)
        XCTAssertTrue(tracker.added.isEmpty)
        XCTAssertTrue(tracker.removed.isEmpty)

        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertNotNil(snapshot.zonePurgedAt)
        XCTAssertEqual(snapshot.pendingZoneReset, .purged)
        XCTAssertTrue(snapshot.recordMetadata.isEmpty)
        XCTAssertTrue(snapshot.replayCursors.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondAssetURL.path))

        let reloadedSecond = try await fixture.meetingStore.detail(second.id)?.meeting
        XCTAssertEqual(reloadedSecond?.title, "Second outgoing")
        try await fixture.meetingStore.database.read { db in
            let hasCopy = try Int.fetchOne(
                db,
                sql: "SELECT hasCloudCopy FROM meetingSyncState WHERE meetingID = ?",
                arguments: [second.id.rawValue.uuidString])
            XCTAssertEqual(hasCopy, 0)
        }
    }

    func testNormalPurgeInSentChangesSettlesRemainingBatchAssetsWithoutRequeuing() async throws {
        let fixture = try await makeFixture(inlinePayloadLimit: 1)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_785_003_500)
        let first = Meeting(title: "First purge", startedAt: now)
        let second = Meeting(title: "Second trailing", startedAt: now.addingTimeInterval(1))
        try await fixture.meetingStore.save(first)
        try await fixture.meetingStore.save(second)
        _ = try await fixture.coordinator.stagePendingChanges(at: now)
        let firstEncodedValue = try await fixture.coordinator.encodedRecord(
            for: CloudMeetingRecordCodec.recordID(for: first.id), at: now)
        let secondEncodedValue = try await fixture.coordinator.encodedRecord(
            for: CloudMeetingRecordCodec.recordID(for: second.id), at: now)
        let firstEncoded = try XCTUnwrap(firstEncodedValue)
        let secondEncoded = try XCTUnwrap(secondEncodedValue)
        let secondAssetURL = try XCTUnwrap(secondEncoded.assetURL)

        let tracker = PendingChangesTracker()
        await fixture.delegate.handleSentRecordZoneChanges(
            savedRecords: [],
            failedRecordSaves: [
                CloudSyncFailedRecordSave(record: firstEncoded.record, error: CKError(.userDeletedZone)),
                CloudSyncFailedRecordSave(record: secondEncoded.record, error: CKError(.networkFailure)),
            ],
            clearPendingChanges: { tracker.recordClear() },
            addPendingSave: { tracker.recordAdd($0) },
            removePendingSave: { tracker.recordRemove($0) })

        XCTAssertEqual(tracker.clearCount, 1)
        XCTAssertTrue(tracker.added.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondAssetURL.path))
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertNotNil(snapshot.zonePurgedAt)
    }

    func testFetchedRecordZoneChangesIgnoredAfterPurgeOrDatabaseChangeFailure() async throws {
        // After purge.
        do {
            let fixture = try await makeFixture()
            defer { fixture.cleanup() }
            let now = Date(timeIntervalSince1970: 1_785_004_000)
            let meeting = Meeting(title: "Local before purge", startedAt: now)
            try await fixture.meetingStore.save(meeting)
            let remote = try makeRemoteRecord(
                meetingID: meeting.id,
                title: "Remote after purge",
                startedAt: now,
                changedAt: now.addingTimeInterval(60),
                generation: 2,
                assetDirectory: fixture.root)

            await fixture.delegate.handleFetchedDatabaseDeletions(
                [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .purged)],
                clearPendingChanges: {})
            await fixture.delegate.handleFetchedRecordZoneChanges(
                modifications: [remote],
                deletionIDs: [])

            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertTrue(snapshot.replayCursors.isEmpty)
            XCTAssertTrue(snapshot.recordMetadata.isEmpty)
            let reloaded = try await fixture.meetingStore.detail(meeting.id)?.meeting
            XCTAssertEqual(reloaded?.title, "Local before purge")
            try await fixture.meetingStore.database.read { db in
                let hasCopy = try Int.fetchOne(
                    db,
                    sql: "SELECT hasCloudCopy FROM meetingSyncState WHERE meetingID = ?",
                    arguments: [meeting.id.rawValue.uuidString])
                XCTAssertEqual(hasCopy, 0)
            }
        }

        // After partial .deleted failure (transport still ready, blockingFailure == .databaseChange).
        do {
            let fixture = try await makeFixture()
            defer { fixture.cleanup() }
            let now = Date(timeIntervalSince1970: 1_785_004_500)
            let meeting = Meeting(title: "Local before partial delete", startedAt: now)
            try await fixture.meetingStore.save(meeting)
            _ = try await saveMeeting(meeting, through: fixture.coordinator)
            let remote = try makeRemoteRecord(
                meetingID: meeting.id,
                title: "Remote after partial delete",
                startedAt: now,
                changedAt: now.addingTimeInterval(60),
                generation: 3,
                assetDirectory: fixture.root)

            try await installFailSyncStateUpdateTrigger(in: fixture.meetingStore)
            await fixture.delegate.handleFetchedDatabaseDeletions(
                [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .deleted)],
                clearPendingChanges: {})
            let isDBFailure = await fixture.delegate.isDatabaseChangeFailure()
            XCTAssertTrue(isDBFailure)

            await fixture.delegate.handleFetchedRecordZoneChanges(
                modifications: [remote],
                deletionIDs: [])

            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertTrue(snapshot.replayCursors.isEmpty)
            XCTAssertTrue(snapshot.recordMetadata.isEmpty)
            let reloaded = try await fixture.meetingStore.detail(meeting.id)?.meeting
            XCTAssertEqual(reloaded?.title, "Local before partial delete")
        }
    }

    func testStateUpdateIgnoredWhenNotReadyPurgedOrDatabaseChangeFailed() async throws {
        let fixture = try await makeFixture(grantConsent: false)
        defer { fixture.cleanup() }
        let counter = CallCounter()

        // Not ready (no consent).
        await fixture.delegate.handleStateUpdate { counter.increment() }
        XCTAssertEqual(counter.count, 0)

        // Ready and healthy.
        try await fixture.transportStore.grantConsent(
            forAccountFingerprint: accountFingerprint,
            at: Date(timeIntervalSince1970: 1_785_005_000))
        await fixture.delegate.handleStateUpdate { counter.increment() }
        XCTAssertEqual(counter.count, 1)

        // Partial .deleted failure sets blockingFailure == .databaseChange while still ready.
        let meeting = Meeting(title: "State guard", startedAt: Date(timeIntervalSince1970: 1_785_005_000))
        try await fixture.meetingStore.save(meeting)
        _ = try await saveMeeting(meeting, through: fixture.coordinator)
        try await installFailSyncStateUpdateTrigger(in: fixture.meetingStore)
        await fixture.delegate.handleFetchedDatabaseDeletions(
            [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .deleted)],
            clearPendingChanges: {})
        await fixture.delegate.handleStateUpdate { counter.increment() }
        XCTAssertEqual(counter.count, 1)

        // Purged.
        await fixture.delegate.clearLastFailure()
        await fixture.delegate.handleFetchedDatabaseDeletions(
            [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .purged)],
            clearPendingChanges: {})
        await fixture.delegate.handleStateUpdate { counter.increment() }
        XCTAssertEqual(counter.count, 1)
    }

    func testStagePendingChangesIfReadyReturnsNilWhenNotReady() async throws {
        let fixture = try await makeFixture(grantConsent: false)
        defer { fixture.cleanup() }
        let meeting = Meeting(title: "Not ready", startedAt: Date(timeIntervalSince1970: 1_785_006_000))
        try await fixture.meetingStore.save(meeting)

        let whenNotReady = try await fixture.delegate.stagePendingChangesIfReady()
        XCTAssertNil(whenNotReady)

        try await fixture.transportStore.grantConsent(
            forAccountFingerprint: accountFingerprint,
            at: Date(timeIntervalSince1970: 1_785_006_000))
        let whenReady = try await fixture.delegate.stagePendingChangesIfReady()
        XCTAssertEqual(whenReady, [CloudMeetingRecordCodec.recordID(for: meeting.id)])
    }
}

private extension CloudMeetingSyncEngineDelegateTests {
    struct DelegateFixture {
        let root: URL
        let meetingStore: MeetingStore
        let transportStore: CloudMeetingSyncStateStore
        let coordinator: CloudMeetingSyncCoordinator
        let delegate: CloudMeetingSyncEngineDelegate

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    final class PendingChangesTracker: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var clearCount = 0
        private(set) var added: [CKRecord.ID] = []
        private(set) var removed: [CKRecord.ID] = []

        func recordClear() {
            lock.lock(); clearCount += 1; lock.unlock()
        }

        func recordAdd(_ id: CKRecord.ID) {
            lock.lock(); added.append(id); lock.unlock()
        }

        func recordRemove(_ id: CKRecord.ID) {
            lock.lock(); removed.append(id); lock.unlock()
        }
    }

    final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var count = 0

        func increment() {
            lock.lock(); count += 1; lock.unlock()
        }
    }

    func makeFixture(
        grantConsent: Bool = true,
        inlinePayloadLimit: Int = CloudMeetingRecordCodec.defaultInlinePayloadLimit
    ) async throws -> DelegateFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cloud-delegate-tests")
            .appendingPathComponent(UUID().uuidString)
        let meetingStore = try MeetingStore.inMemory()
        let transportStore = try CloudMeetingSyncStateStore(
            rootDirectory: root,
            codec: CloudMeetingRecordCodec(inlinePayloadLimit: inlinePayloadLimit))
        try await transportStore.updateAccount(status: .available, fingerprint: accountFingerprint)
        if grantConsent {
            try await transportStore.grantConsent(
                forAccountFingerprint: accountFingerprint,
                at: Date(timeIntervalSince1970: 1_784_999_000))
        }
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID)
        let delegate = CloudMeetingSyncEngineDelegate(
            coordinator: coordinator,
            transportStore: transportStore)
        return DelegateFixture(
            root: root,
            meetingStore: meetingStore,
            transportStore: transportStore,
            coordinator: coordinator,
            delegate: delegate)
    }

    func saveMeeting(
        _ meeting: Meeting,
        through coordinator: CloudMeetingSyncCoordinator
    ) async throws -> CKRecord {
        let now = meeting.startedAt
        let staged = try await coordinator.stagePendingChanges(at: now)
        let recordID = try XCTUnwrap(staged.first { $0 == CloudMeetingRecordCodec.recordID(for: meeting.id) })
        let encodedValue = try await coordinator.encodedRecord(for: recordID, at: now)
        let encoded = try XCTUnwrap(encodedValue)
        _ = try await coordinator.handleSavedRecord(encoded.record, at: now)
        return encoded.record
    }

    func makeRemoteRecord(
        meetingID: MeetingID,
        title: String,
        startedAt: Date,
        changedAt: Date,
        generation: Int,
        assetDirectory: URL
    ) throws -> CKRecord {
        let envelope = MeetingSyncEnvelope(
            meetingID: meetingID,
            sourceDeviceID: remoteDeviceID,
            generation: generation,
            changedAt: changedAt,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(
                    value: Meeting(id: meetingID, title: title, startedAt: startedAt),
                    createdAt: startedAt,
                    updatedAt: changedAt),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: [])))
        return try CloudMeetingRecordCodec().encode(envelope, assetDirectory: assetDirectory).record
    }

    func installFailSyncStateUpdateTrigger(in store: MeetingStore) async throws {
        try await store.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_sync_reset BEFORE UPDATE ON meetingSyncState
                BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                """)
        }
    }
}
