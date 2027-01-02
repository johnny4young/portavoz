import CloudKit
import Foundation
import PortavozCore
import XCTest

@testable import IntegrationsKit
@testable import StorageKit

final class CloudMeetingSyncRecoveryTests: XCTestCase {
    private var fixture: RecoveryFixture!

    override func setUp() async throws {
        fixture = try await RecoveryFixture.make()
    }

    override func tearDown() async throws {
        fixture.cleanup()
        fixture = nil
    }

    func testUnknownFormatsStayPendingWithoutOfferingARetry() async throws {
        let recordVersion = fixture.record(for: MeetingID(), formatVersion: 3, payload: Data())
        let envelopeVersion = fixture.record(
            for: MeetingID(),
            payload: Data(#"{"formatVersion":2,"futureField":true}"#.utf8))
        let meeting = Meeting(title: "Future aggregate", startedAt: fixture.now)
        let current = String(
            decoding: try MeetingSyncEnvelopeCodec.encode(fixture.envelope(meeting)),
            as: UTF8.self)
        let future = current.replacingOccurrences(of: #""formatVersion":2"#, with: #""formatVersion":3"#)
        XCTAssertNotEqual(current, future)
        let aggregateVersion = fixture.record(for: meeting.id, payload: Data(future.utf8))

        for record in [recordVersion, envelopeVersion, aggregateVersion] {
            let result = try await fixture.coordinator.handleFetchedRecord(record, at: fixture.now)
            XCTAssertEqual(result, .undecodable(.unsupportedVersion))
        }

        let status = await fixture.lifecycle().currentStatus()
        XCTAssertEqual(status.progress.unsupportedFormatCount, 3)
        XCTAssertEqual(status.phase, .failed)
        XCTAssertFalse(status.canRetry)
        let sameVersion = await fixture.eligible(appVersion: "2.6.0")
        XCTAssertTrue(sameVersion.isEmpty)
        let afterUpdate = await fixture.eligible(appVersion: "2.7.0")
        XCTAssertEqual(afterUpdate.count, 3)
    }

    func testAPendingRecordIsAppliedOnceTheAppCanReadIt() async throws {
        let meeting = Meeting(title: "Skipped by the old version", startedAt: fixture.now)
        let unreadable = fixture.record(for: meeting.id, formatVersion: 3, payload: Data())
        _ = try await fixture.coordinator.handleFetchedRecord(unreadable, at: fixture.now)

        let readable = try fixture.encryptedRecord(meeting)
        await fixture.driver.setServerRecords([readable])
        _ = await fixture.lifecycle(appVersion: "2.7.0").synchronizeNow()

        let arrived = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(arrived?.title, meeting.title)
        let pending = await fixture.transportStore.currentSnapshot().undecodableRecords
        XCTAssertTrue(pending.isEmpty)
    }

    func testOtherFailuresStopRetryingUntilTheUserOrAnUpdateAsks() async throws {
        let corrupt = fixture.record(for: MeetingID(), payload: Data("not-json".utf8))
        for _ in 0..<CloudMeetingSyncStateStore.maxUndecodableRetries + 2 {
            let result = try await fixture.coordinator.handleFetchedRecord(corrupt, at: fixture.now)
            XCTAssertEqual(result, .undecodable(.other))
        }

        let status = await fixture.lifecycle().currentStatus()
        XCTAssertEqual(status.progress.failedRecoveryCount, 1)
        XCTAssertTrue(status.canRetry)
        XCTAssertNil(status.nextRetryAt)
        let exhausted = await fixture.eligible(appVersion: "2.6.0")
        XCTAssertTrue(exhausted.isEmpty)
        let afterUpdate = await fixture.eligible(appVersion: "2.7.0")
        XCTAssertEqual(afterUpdate.count, 1)

        try await fixture.transportStore.resetOtherUndecodableRetries()
        let afterRetryNow = await fixture.eligible(appVersion: "2.6.0")
        XCTAssertEqual(afterRetryNow.count, 1)
    }

    /// The change token moves past these records too, so they must be filed.
    func testARejectedRecordIsFiledAndLeavesTheLocalMeetingAlone() async throws {
        var meeting = Meeting(title: "Kept", startedAt: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(meeting),
            at: fixture.now)

        meeting.title = "Same generation, other content"
        let collision = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(meeting),
            at: fixture.now)
        XCTAssertEqual(collision, .undecodable(.other))

        meeting.audioDirectory = "not-portable"
        let refusedByStorage = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(meeting, generation: 2),
            at: fixture.now)
        XCTAssertEqual(refusedByStorage, .undecodable(.other))

        let kept = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(kept?.title, "Kept")
    }

    func testUnencryptedAssetsAreFoundOnEveryDeliveryPathAndRewrittenOnce() async throws {
        let applied = Meeting(title: "From the other Mac", startedAt: fixture.now)
        let appliedRecord = try fixture.unencryptedAssetRecord(applied)
        _ = try await fixture.coordinator.handleFetchedRecord(appliedRecord, at: fixture.now)

        let own = Meeting(title: "Uploaded before formats were tracked", startedAt: fixture.now)
        let change = try await fixture.saveAndAcknowledge(own, encryption: .unknown)
        let ownResult = try await fixture.coordinator.handleFetchedRecord(
            fixture.unencryptedAssetRecord(
                own,
                from: fixture.localDeviceID,
                generation: change.generation),
            at: fixture.now)
        XCTAssertEqual(ownResult, .ignoredOwnDevice)

        for meeting in [applied, own] {
            let encryption = try await fixture.encryption(of: meeting)
            XCTAssertEqual(encryption, .unencryptedAsset)
        }
        let queued = try await fixture.coordinator.queueLegacyAssetRewrites()
        XCTAssertEqual(queued, 2)
        let repeated = try await fixture.coordinator.queueLegacyAssetRewrites()
        XCTAssertEqual(repeated, 0)

        // The upload that follows is what makes the receipt's claim true.
        _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        let sent = try await fixture.coordinator.encodedRecord(
            for: CloudMeetingRecordCodec.recordID(for: own.id),
            at: fixture.now)
        let beforeUpload = try await fixture.encryption(of: own)
        XCTAssertEqual(beforeUpload, .unencryptedAsset)
        _ = try await fixture.coordinator.handleSavedRecord(XCTUnwrap(sent).record, at: fixture.now)
        let afterUpload = try await fixture.encryption(of: own)
        XCTAssertEqual(afterUpload, .clientEncrypted)
    }

    func testADuplicateFillsInAnUnknownFormatButALateOneChangesNothing() async throws {
        let meeting = Meeting(title: "Two formats", startedAt: fixture.now)
        let legacy = try fixture.unencryptedAssetRecord(meeting)
        let legacyEnvelope = fixture.envelope(meeting)
        _ = try await fixture.meetingStore.applyRemoteMeetingSyncEnvelope(legacyEnvelope)
        try await fixture.transportStore.markReplayApplied(legacyEnvelope)
        _ = try await fixture.coordinator.handleFetchedRecord(legacy, at: fixture.now)
        let filledIn = try await fixture.encryption(of: meeting)
        XCTAssertEqual(filledIn, .unencryptedAsset)

        let encrypted = try fixture.encryptedRecord(meeting, from: UUID(), generation: 2)
        _ = try await fixture.coordinator.handleFetchedRecord(encrypted, at: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(legacy, at: fixture.now)
        let afterLateDelivery = try await fixture.encryption(of: meeting)
        XCTAssertEqual(afterLateDelivery, .clientEncrypted)
    }

    func testARemoteEditWinsOverARewriteOnFetchAndOnConflict() async throws {
        for arrivesAsConflict in [false, true] {
            var meeting = Meeting(title: "Original", startedAt: fixture.now)
            try await fixture.queueRewrite(of: meeting)
            _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            let sent = try await fixture.coordinator.encodedRecord(
                for: CloudMeetingRecordCodec.recordID(for: meeting.id),
                at: fixture.now)

            meeting.title = "Edited on the other Mac"
            let remote = try fixture.encryptedRecord(meeting)
            if arrivesAsConflict {
                let resolution = try await fixture.coordinator.handleFailedRecord(
                    XCTUnwrap(sent).record,
                    error: CKError(
                        .serverRecordChanged,
                        userInfo: [CKRecordChangedErrorServerRecordKey: remote]),
                    at: fixture.now)
                XCTAssertFalse(resolution.shouldRetry)
            } else {
                let result = try await fixture.coordinator.handleFetchedRecord(remote, at: fixture.now)
                XCTAssertEqual(result, .applied(.rewriteSuperseded))
            }

            let local = try await fixture.meetingStore.liveMeeting(meeting.id)
            XCTAssertEqual(local?.title, "Edited on the other Mac")
            let stillOutgoing = await fixture.transportStore.hasOutgoingAttempt(for: meeting.id)
            XCTAssertFalse(stillOutgoing)
        }
    }

    func testALocalEditMadeAfterARewriteWasQueuedIsNotReplaced() async throws {
        var meeting = Meeting(title: "Original", startedAt: fixture.now)
        try await fixture.queueRewrite(of: meeting)
        meeting.title = "Edited here"
        try await fixture.meetingStore.save(meeting)

        var remote = meeting
        remote.title = "Edited on the other Mac"
        let result = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(remote),
            at: fixture.now)

        guard case .deferred = result else { return XCTFail("the local edit must stay: \(result)") }
        let local = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(local?.title, "Edited here")
    }

    func testRewritesNeverUploadAMeetingToAnotherAccount() async throws {
        let meeting = Meeting(title: "First account", startedAt: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.unencryptedAssetRecord(meeting),
            at: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.record(for: MeetingID(), formatVersion: 3, payload: Data()),
            at: fixture.now)
        try await fixture.transportStore.markFullFetchCompleted(version: 1)
        let before = try await fixture.coordinator.legacyAssetRewriteCandidates()
        XCTAssertEqual(before, [meeting.id])

        let otherAccount = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: "other-account")
        try await fixture.transportStore.updateAccount(status: .available, fingerprint: otherAccount)
        try await fixture.transportStore.grantConsent(
            forAccountFingerprint: otherAccount,
            at: fixture.now)

        let queued = try await fixture.coordinator.queueLegacyAssetRewrites()
        XCTAssertEqual(queued, 0)
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.undecodableRecords.isEmpty)
        XCTAssertNil(snapshot.fullFetchCompletedVersion)
    }

    func testFullFetchRunsOnceAndRewritesContinueInBatches() async throws {
        let records = try (0..<7).map {
            try fixture.unencryptedAssetRecord(Meeting(title: "Legacy \($0)", startedAt: fixture.now))
        }
        // Neither may keep the pass from finishing: one is not a meeting, and
        // repeating the download cannot make the other readable.
        let foreign = CKRecord(
            recordType: "FutureKind",
            recordID: CKRecord.ID(recordName: "future", zoneID: CloudMeetingRecordCodec.zoneID))
        let corrupt = fixture.record(for: MeetingID(), payload: Data("not-json".utf8))
        await fixture.driver.setServerRecords(records + [foreign, corrupt])
        let lifecycle = fixture.lifecycle()

        let first = await lifecycle.synchronizeNow()
        XCTAssertEqual(first.progress.pendingLocalChanges, 5)
        XCTAssertTrue(first.canContinueRecovery)
        let second = await lifecycle.synchronizeNow()
        XCTAssertEqual(second.progress.pendingLocalChanges, 7)
        XCTAssertFalse(second.hasPendingRecovery)
        XCTAssertFalse(second.canContinueRecovery)
        let fullFetches = await fixture.driver.fullFetchCount
        XCTAssertEqual(fullFetches, 1)
    }

    func testAPausedRecoveryStaysPendingWithoutHoldingBackOrdinarySync() async throws {
        await fixture.driver.setPaused()

        let status = await fixture.lifecycle().synchronizeNow()

        XCTAssertTrue(status.hasPendingRecovery)
        XCTAssertFalse(status.canContinueRecovery)
        let ordinarySyncs = await fixture.driver.synchronizeCount
        XCTAssertEqual(ordinarySyncs, 1)
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.fullFetchCompletedVersion)
    }

    func testPausingDuringRecoverySendsNothingMore() async throws {
        let transportStore = fixture.transportStore
        await fixture.driver.setServerRecords([
            try fixture.unencryptedAssetRecord(Meeting(title: "Legacy", startedAt: fixture.now))
        ])
        await fixture.driver.setAfterFullFetch { try? await transportStore.revokeConsent() }

        _ = await fixture.lifecycle().synchronizeNow()

        let syncs = await fixture.driver.synchronizeCount
        XCTAssertEqual(syncs, 1)
        let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
        XCTAssertTrue(pending.isEmpty)
    }

    func testASnapshotFromAnEarlierVersionStillDecodes() throws {
        let earlier = """
        {"accountStatus":"unknown","attempts":[],"deferredReplays":[],"formatVersion":1,
         "recordMetadata":[],"replayCursors":[]}
        """
        let snapshot = try JSONDecoder().decode(
            CloudMeetingSyncSnapshot.self,
            from: Data(earlier.utf8))
        XCTAssertTrue(snapshot.undecodableRecords.isEmpty)
        XCTAssertNil(snapshot.fullFetchCompletedVersion)
    }

    func testADeferredReplayKeepsTheFormatOfItsRecord() async throws {
        var meeting = Meeting(title: "Edited here", startedAt: fixture.now)
        try await fixture.meetingStore.save(meeting)
        meeting.title = "Edited on the other Mac"
        let record = try fixture.encryptedRecord(meeting)
        let envelope = fixture.envelope(meeting)

        try await fixture.transportStore.stageDeferredReplay(envelope, from: record)
        try await fixture.transportStore.stageDeferredReplay(
            envelope,
            from: record,
            encryption: .clientEncrypted)

        let entry = try await fixture.transportStore.deferredReplayEntry(for: meeting.id)
        XCTAssertEqual(entry?.encryption, .clientEncrypted)
    }
}

private struct RecoveryFixture {
    let root: URL
    let now = Date(timeIntervalSince1970: 1_785_000_000)
    let localDeviceID = UUID(uuidString: "70000000-0000-0000-0000-000000000001")!
    let remoteDeviceID = UUID(uuidString: "70000000-0000-0000-0000-000000000002")!
    let meetingStore: MeetingStore
    let transportStore: CloudMeetingSyncStateStore
    let coordinator: CloudMeetingSyncCoordinator
    let driver = RecoveryTestDriver()
    private static let account = CloudMeetingSyncStateStore.accountFingerprint(
        forCloudRecordName: "recovery-account")

    static func make() async throws -> RecoveryFixture {
        let fixture = try RecoveryFixture()
        try await fixture.transportStore.updateAccount(status: .available, fingerprint: account)
        try await fixture.transportStore.grantConsent(
            forAccountFingerprint: account,
            at: fixture.now)
        return fixture
    }

    private init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-recovery-\(UUID().uuidString)", isDirectory: true)
        meetingStore = try MeetingStore.inMemory()
        transportStore = try CloudMeetingSyncStateStore(
            rootDirectory: root.appendingPathComponent("transport", isDirectory: true))
        coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID,
            currentAppVersion: "2.6.0")
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func lifecycle(appVersion: String = "2.6.0") -> CloudMeetingSyncLifecycle {
        CloudMeetingSyncLifecycle(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID,
            platform: RecoveryTestPlatform(
                identity: CloudMeetingSyncAccountIdentity(
                    status: .available,
                    fingerprint: Self.account),
                driver: driver),
            currentAppVersion: appVersion)
    }

    func eligible(appVersion: String) async -> [MeetingID] {
        await transportStore.eligibleUndecodableMeetingIDs(currentAppVersion: appVersion, at: now)
    }

    func encryption(of meeting: Meeting) async throws -> MeetingSyncRecordEncryption? {
        try await meetingStore.privacyReceipt(for: meeting.id)?.syncEncryption
    }

    @discardableResult
    func saveAndAcknowledge(
        _ meeting: Meeting,
        encryption: MeetingSyncRecordEncryption
    ) async throws -> MeetingSyncChange {
        try await meetingStore.save(meeting)
        let pending = try await meetingStore.pendingMeetingSyncChange(for: meeting.id)
        let change = try XCTUnwrap(pending)
        try await meetingStore.acknowledgeMeetingSync(change, encryption: encryption)
        return change
    }

    func queueRewrite(of meeting: Meeting) async throws {
        try await saveAndAcknowledge(meeting, encryption: .unencryptedAsset)
        try await meetingStore.queueMeetingSyncRewrite(meetingIDs: [meeting.id])
    }

    func envelope(
        _ meeting: Meeting,
        from sourceDeviceID: UUID? = nil,
        generation: Int = 1
    ) -> MeetingSyncEnvelope {
        MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: sourceDeviceID ?? remoteDeviceID,
            generation: generation,
            changedAt: now,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(value: meeting, createdAt: now, updatedAt: now),
                speakers: [],
                segments: [],
                summaries: [],
                contextItems: [],
                companionCards: [])))
    }

    func encryptedRecord(
        _ meeting: Meeting,
        from sourceDeviceID: UUID? = nil,
        generation: Int = 1
    ) throws -> CKRecord {
        try CloudMeetingRecordCodec(inlinePayloadLimit: 1).encode(
            envelope(meeting, from: sourceDeviceID, generation: generation),
            assetDirectory: root.appendingPathComponent("encrypted", isDirectory: true)).record
    }

    func unencryptedAssetRecord(
        _ meeting: Meeting,
        from sourceDeviceID: UUID? = nil,
        generation: Int = 1
    ) throws -> CKRecord {
        let payload = try MeetingSyncEnvelopeCodec.encode(
            envelope(meeting, from: sourceDeviceID, generation: generation))
        let directory = root.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString)
        try payload.write(to: url)
        let record = record(for: meeting.id, payload: payload)
        record["payloadStorage"] = "asset"
        record["payloadAsset"] = CKAsset(fileURL: url)
        record.encryptedValues["payload"] = nil as Data?
        return record
    }

    func record(for meetingID: MeetingID, formatVersion: Int = 1, payload: Data) -> CKRecord {
        let record = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: meetingID))
        record["formatVersion"] = formatVersion
        record["payloadStorage"] = "inline"
        record.encryptedValues["payload"] = payload
        record.encryptedValues["payloadSHA256"] = MeetingSyncEnvelopeCodec.sha256(payload)
        return record
    }
}

private actor RecoveryTestDriver: CloudMeetingSyncEngineDriving {
    private(set) var fullFetchCount = 0
    private(set) var synchronizeCount = 0
    private var serverRecords: [CKRecord] = []
    private var isPaused = false
    private var afterFullFetch: @Sendable () async -> Void = {}
    private var delegate: CloudMeetingSyncEngineDelegate?

    func attach(_ delegate: CloudMeetingSyncEngineDelegate) { self.delegate = delegate }
    func setServerRecords(_ records: [CKRecord]) { serverRecords = records }
    func setPaused() { isPaused = true }
    func setAfterFullFetch(_ action: @escaping @Sendable () async -> Void) { afterFullFetch = action }

    func synchronize() async throws { synchronizeCount += 1 }

    func recoverAllRecords(
        expectedAccountFingerprint: String
    ) async throws -> CloudMeetingRecoveryFetchOutcome {
        fullFetchCount += 1
        guard !isPaused else { return .paused }
        for record in serverRecords { await delegate?.handleRecoveredRecord(record) }
        await afterFullFetch()
        return .completed
    }

    func recoverRecords(for meetingIDs: [MeetingID]) async throws {
        let wanted = Set(meetingIDs.map(CloudMeetingRecordCodec.recordID(for:)))
        for record in serverRecords where wanted.contains(record.recordID) {
            await delegate?.handleRecoveredRecord(record)
        }
    }

    func cancel() async {}
}

private struct RecoveryTestPlatform: CloudMeetingSyncPlatform {
    let identity: CloudMeetingSyncAccountIdentity
    let driver: RecoveryTestDriver

    func accountIdentity() async throws -> CloudMeetingSyncAccountIdentity { identity }

    func makeDriver(
        delegate: CloudMeetingSyncEngineDelegate
    ) async throws -> any CloudMeetingSyncEngineDriving {
        await driver.attach(delegate)
        return driver
    }
}
