import CloudKit
import Foundation
import PortavozCore
import XCTest

@testable import IntegrationsKit
@testable import StorageKit

final class CloudMeetingSyncRecoveryTests: XCTestCase {
    private var fixture: SyncRecoveryFixture!

    override func setUp() async throws {
        fixture = try await SyncRecoveryFixture.make()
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

        meeting.title = "Same generation, other edit"
        let collision = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(meeting, changedAt: fixture.now.addingTimeInterval(60)),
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
                generation: change.generation,
                changedAt: change.changedAt),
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

    func testARewriteQueuedForOneAccountIsNotUploadedToAnother() async throws {
        for isAlreadyStaged in [false, true] {
            let fixture = try await SyncRecoveryFixture.make()
            defer { fixture.cleanup() }
            let meeting = Meeting(title: "First account", startedAt: fixture.now)
            _ = try await fixture.coordinator.handleFetchedRecord(
                fixture.unencryptedAssetRecord(meeting),
                at: fixture.now)
            let queued = try await fixture.coordinator.queueLegacyAssetRewrites()
            XCTAssertEqual(queued, 1)
            if isAlreadyStaged {
                let staged = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
                XCTAssertEqual(staged.count, 1)
            }

            let status = await fixture.lifecycle(account: SyncRecoveryFixture.otherAccount).enable()

            XCTAssertTrue(status.isEnabled)
            let uploads = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
            XCTAssertTrue(uploads.isEmpty)
            let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
            XCTAssertTrue(pending.isEmpty)
        }
    }

    /// The account can change between staging and encoding, or the app can quit
    /// right after the change is stored.
    func testAStagedRewriteIsNotEncodedForAnotherAccount() async throws {
        let meeting = Meeting(title: "First account", startedAt: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.unencryptedAssetRecord(meeting),
            at: fixture.now)
        _ = try await fixture.coordinator.queueLegacyAssetRewrites()
        let staged = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        let recordID = try XCTUnwrap(staged.first)

        let other = SyncRecoveryFixture.otherAccount
        try await fixture.transportStore.updateAccount(status: .available, fingerprint: other)
        try await fixture.transportStore.grantConsent(forAccountFingerprint: other, at: fixture.now)

        let encoded = try await fixture.coordinator.encodedRecord(for: recordID, at: fixture.now)
        XCTAssertNil(encoded)
    }

    func testAWithdrawnRewriteIsQueuedAgainAfterReturning() async throws {
        let meeting = Meeting(title: "Two accounts", startedAt: fixture.now)
        let change = try await fixture.saveAndAcknowledge(meeting, encryption: .unknown)
        let ownRecord = try fixture.unencryptedAssetRecord(
            meeting,
            from: fixture.localDeviceID,
            generation: change.generation,
            changedAt: change.changedAt)
        _ = try await fixture.coordinator.handleFetchedRecord(ownRecord, at: fixture.now)
        let queued = try await fixture.coordinator.queueLegacyAssetRewrites()
        XCTAssertEqual(queued, 1)
        _ = await fixture.lifecycle(account: SyncRecoveryFixture.otherAccount).enable()
        _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)

        _ = await fixture.lifecycle().enable()
        _ = try await fixture.coordinator.handleFetchedRecord(ownRecord, at: fixture.now)

        let candidates = try await fixture.coordinator.legacyAssetRewriteCandidates()
        XCTAssertEqual(candidates, [meeting.id])
    }

    func testAddingTheWholeLibraryStillUploadsAMeetingWithAQueuedRewrite() async throws {
        let meeting = Meeting(title: "Chosen for both accounts", startedAt: fixture.now)
        try await fixture.queueRewrite(of: meeting)
        let lifecycle = fixture.lifecycle(account: SyncRecoveryFixture.otherAccount)
        _ = await lifecycle.enable()
        _ = await lifecycle.includeExistingLibrary()

        let uploads = try await fixture.coordinator.stagePendingChanges()

        XCTAssertEqual(uploads, [CloudMeetingRecordCodec.recordID(for: meeting.id)])
    }

    func testAnEditMadeBeforeAnAccountChangeStaysQueued() async throws {
        var meeting = Meeting(title: "Original", startedAt: fixture.now)
        try await fixture.queueRewrite(of: meeting)
        meeting.title = "Edited here"
        try await fixture.meetingStore.save(meeting)

        _ = await fixture.lifecycle(account: SyncRecoveryFixture.otherAccount).enable()

        let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
        XCTAssertEqual(pending.map(\.meetingID), [meeting.id])
    }

    func testTheReceiptForgetsWhatAnotherAccountProved() async throws {
        let meeting = Meeting(title: "Two accounts", startedAt: fixture.now)
        let change = try await fixture.saveAndAcknowledge(meeting, encryption: .clientEncrypted)

        _ = await fixture.lifecycle(account: SyncRecoveryFixture.otherAccount).enable()
        let afterSwitch = try await fixture.encryption(of: meeting)
        XCTAssertEqual(afterSwitch, .unknown)

        _ = await fixture.lifecycle().enable()
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.unencryptedAssetRecord(
                meeting,
                from: fixture.localDeviceID,
                generation: change.generation,
                changedAt: change.changedAt),
            at: fixture.now)
        let afterReturn = try await fixture.encryption(of: meeting)
        XCTAssertEqual(afterReturn, .unencryptedAsset)
    }

    /// An earlier version stored the edit, and its digest, without a field it
    /// did not know.
    func testAnUpdateFillsInAFieldTheEarlierVersionDropped() async throws {
        var meeting = Meeting(title: "Already here", startedAt: fixture.now)
        let envelope = fixture.envelope(meeting)
        _ = try await fixture.meetingStore.applyRemoteMeetingSyncEnvelope(envelope)
        try await fixture.transportStore.markReplayApplied(envelope)

        meeting.lastSessionEndedAt = fixture.now.addingTimeInterval(600)
        let record = try fixture.unencryptedAssetRecord(meeting)
        let first = try await fixture.coordinator.handleFetchedRecord(record, at: fixture.now)
        XCTAssertEqual(first, .applied(.applied))

        let local = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(local?.lastSessionEndedAt, meeting.lastSessionEndedAt)
        let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
        XCTAssertTrue(pending.isEmpty)
        let rewrites = try await fixture.coordinator.legacyAssetRewriteCandidates()
        XCTAssertEqual(rewrites, [meeting.id])
        let repeated = try await fixture.coordinator.handleFetchedRecord(record, at: fixture.now)
        XCTAssertEqual(repeated, .ignoredDuplicate)
    }

    func testFillingInADroppedFieldKeepsAPendingEdit() async throws {
        var meeting = Meeting(title: "Original", startedAt: fixture.now)
        let envelope = fixture.envelope(meeting)
        _ = try await fixture.meetingStore.applyRemoteMeetingSyncEnvelope(envelope)
        try await fixture.transportStore.markReplayApplied(envelope)
        var edited = meeting
        edited.title = "Edited here"
        try await fixture.meetingStore.save(edited)

        meeting.lastSessionEndedAt = fixture.now.addingTimeInterval(600)
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.encryptedRecord(meeting),
            at: fixture.now)

        let local = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(local?.title, "Edited here")
        let uploads = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        XCTAssertEqual(uploads, [CloudMeetingRecordCodec.recordID(for: meeting.id)])
    }

    func testARecordThisVersionCannotReadIsNotRewritten() async throws {
        let meeting = Meeting(title: "Replaced by a newer version", startedAt: fixture.now)
        let legacy = try fixture.unencryptedAssetRecord(meeting)
        let unreadable = fixture.record(for: meeting.id, formatVersion: 3, payload: Data())

        _ = try await fixture.coordinator.handleFetchedRecord(legacy, at: fixture.now)
        let queued = try await fixture.coordinator.queueLegacyAssetRewrites()
        XCTAssertEqual(queued, 1)
        _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(unreadable, at: fixture.now)

        let uploads = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        XCTAssertTrue(uploads.isEmpty)
        let candidates = try await fixture.coordinator.legacyAssetRewriteCandidates()
        XCTAssertTrue(candidates.isEmpty)
    }

    func testFullFetchRunsOnceAndRewritesContinueInBatches() async throws {
        let meetings = (0..<7).map { Meeting(title: "Legacy \($0)", startedAt: fixture.now) }
        // Neither may keep the pass from finishing: one is not a meeting, and
        // repeating the download cannot make the other readable.
        let foreign = CKRecord(
            recordType: "FutureKind",
            recordID: CKRecord.ID(recordName: "future", zoneID: CloudMeetingRecordCodec.zoneID))
        let corrupt = fixture.record(for: MeetingID(), payload: Data("not-json".utf8))
        await fixture.driver.setServerRecords(
            try meetings.map { try fixture.unencryptedAssetRecord($0) } + [foreign, corrupt])
        let coordinator = fixture.coordinator
        await fixture.driver.setOnSynchronize {
            for recordID in try await coordinator.stagePendingChanges() {
                guard let sent = try await coordinator.encodedRecord(for: recordID) else { continue }
                _ = try await coordinator.handleSavedRecord(sent.record)
            }
        }
        let lifecycle = fixture.lifecycle()

        let first = await lifecycle.synchronizeNow()
        XCTAssertEqual(first.progress.pendingLocalChanges, 0)
        XCTAssertTrue(first.canContinueRecovery)
        let second = await lifecycle.synchronizeNow()
        XCTAssertFalse(second.canContinueRecovery)
        for meeting in meetings {
            let encryption = try await fixture.encryption(of: meeting)
            XCTAssertEqual(encryption, .clientEncrypted)
        }
        let fullFetches = await fixture.driver.fullFetchCount
        XCTAssertEqual(fullFetches, 1)
    }

    /// The driver sends nothing here, as when iCloud storage is full.
    func testRefusedRewritesDoNotPileUp() async throws {
        await fixture.driver.setServerRecords(try (0..<7).map {
            try fixture.unencryptedAssetRecord(Meeting(title: "Legacy \($0)", startedAt: fixture.now))
        })
        let lifecycle = fixture.lifecycle()

        for _ in 0..<2 {
            let status = await lifecycle.synchronizeNow()
            XCTAssertEqual(status.progress.pendingLocalChanges, 5)
            XCTAssertTrue(status.hasPendingRecovery)
            XCTAssertFalse(status.canContinueRecovery)
        }
    }

    func testARecordRefusedOnItsOwnIsLeftBehind() async throws {
        await fixture.driver.setServerRecords(try (0..<7).map {
            try fixture.unencryptedAssetRecord(Meeting(title: "Legacy \($0)", startedAt: fixture.now))
        })
        let coordinator = fixture.coordinator
        await fixture.driver.setOnSynchronize {
            let staged = try await coordinator.stagePendingChanges()
            for (index, recordID) in staged.enumerated() {
                guard let sent = try await coordinator.encodedRecord(for: recordID) else { continue }
                if staged.count == 5, index == 0 {
                    _ = try await coordinator.handleFailedRecord(
                        sent.record,
                        error: CKError(.invalidArguments))
                } else {
                    _ = try await coordinator.handleSavedRecord(sent.record)
                }
            }
        }
        let lifecycle = fixture.lifecycle()

        let first = await lifecycle.synchronizeNow()
        XCTAssertEqual(first.progress.pendingLocalChanges, 1)
        XCTAssertTrue(first.canContinueRecovery)
        let second = await lifecycle.synchronizeNow()
        XCTAssertEqual(second.progress.pendingLocalChanges, 1)
        XCTAssertFalse(second.canContinueRecovery)
        let remaining = try await coordinator.legacyAssetRewriteCandidates()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testAWholeBatchOfRefusedRecordsStopsTheQueue() async throws {
        await fixture.driver.setServerRecords(try (0..<7).map {
            try fixture.unencryptedAssetRecord(Meeting(title: "Legacy \($0)", startedAt: fixture.now))
        })
        let coordinator = fixture.coordinator
        await fixture.driver.setOnSynchronize {
            for recordID in try await coordinator.stagePendingChanges() {
                guard let sent = try await coordinator.encodedRecord(for: recordID) else { continue }
                _ = try await coordinator.handleFailedRecord(sent.record, error: CKError(.invalidArguments))
            }
        }
        let lifecycle = fixture.lifecycle()

        for _ in 0..<2 {
            let status = await lifecycle.synchronizeNow()
            XCTAssertEqual(status.progress.pendingLocalChanges, 5)
            XCTAssertFalse(status.canContinueRecovery)
        }
    }

    func testARewriteWaitsForARecordingToEndButAnEditDoesNot() async throws {
        let legacy = Meeting(title: "Legacy", startedAt: fixture.now)
        let edited = Meeting(title: "Edited here", startedAt: fixture.now)
        try await fixture.queueRewrite(of: legacy)
        try await fixture.meetingStore.save(edited)
        _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        let recording = CloudMeetingSyncCoordinator(
            meetingStore: fixture.meetingStore,
            transportStore: fixture.transportStore,
            localDeviceID: fixture.localDeviceID,
            maintenanceGate: DurableMaintenanceGate { _, _ in .pause },
            currentAppVersion: "2.6.0")

        let rewrite = try await recording.encodedRecord(
            for: CloudMeetingRecordCodec.recordID(for: legacy.id),
            at: fixture.now)
        XCTAssertNil(rewrite)
        let edit = try await recording.encodedRecord(
            for: CloudMeetingRecordCodec.recordID(for: edited.id),
            at: fixture.now)
        XCTAssertNotNil(edit)
        try await fixture.transportStore.markFullFetchCompleted(
            version: CloudMeetingRecordCodec.currentRecoveryVersion)
        let status = await fixture.lifecycle().currentStatus()
        XCTAssertTrue(status.hasPendingRecovery)
    }

    /// A wake for an upload that cannot go out would repeat with no delay.
    func testAFailedRewriteDoesNotWakeSyncDuringARecording() async throws {
        try await fixture.queueRewrite(of: Meeting(title: "Legacy", startedAt: fixture.now))
        try await fixture.failUploads(with: .networkFailure)

        let recording = fixture.lifecycle(maintenanceGate: DurableMaintenanceGate { _, _ in .pause })
        let during = await recording.synchronizeNow()
        XCTAssertEqual(during.progress.retryingTransfers, 1)
        XCTAssertNil(during.nextRetryAt)
        XCTAssertTrue(during.hasPendingRecovery)

        let after = await fixture.lifecycle().currentStatus()
        XCTAssertNotNil(after.nextRetryAt)
    }

    func testAFailedEditWakesSyncOnlyWhenItCanBeSent() async throws {
        try await fixture.meetingStore.save(Meeting(title: "Edited here", startedAt: fixture.now))
        try await fixture.failUploads(with: .networkFailure)
        let recording = fixture.lifecycle(maintenanceGate: DurableMaintenanceGate { _, _ in .pause })
        let duringRecording = await recording.currentStatus()
        XCTAssertNotNil(duringRecording.nextRetryAt)

        // A library waiting to be added holds back every upload.
        try await fixture.transportStore.requestInitialSeed(at: fixture.now)
        let beforeSeed = await recording.currentStatus()
        XCTAssertNil(beforeSeed.nextRetryAt)

        try await fixture.transportStore.updateAccount(status: .signedOut, fingerprint: nil)
        let signedOut = await fixture.lifecycle().currentStatus()
        XCTAssertNil(signedOut.nextRetryAt)
        try await fixture.transportStore.updateAccount(
            status: .available,
            fingerprint: SyncRecoveryFixture.otherAccount)
        let otherAccount = await fixture.lifecycle().currentStatus()
        XCTAssertNil(otherAccount.nextRetryAt)
    }

    func testARetryThatCannotRunYetWaitsWithoutWakingSync() async throws {
        let corrupt = fixture.record(for: MeetingID(), payload: Data("not-json".utf8))
        _ = try await fixture.coordinator.handleFetchedRecord(corrupt, at: Date())
        try await fixture.transportStore.markFullFetchCompleted(
            version: CloudMeetingRecordCodec.currentRecoveryVersion)

        let status = await fixture.lifecycle().currentStatus()

        XCTAssertNil(status.nextRetryAt)
        XCTAssertTrue(status.hasPendingRecovery)
        XCTAssertFalse(status.canContinueRecovery)
    }

    func testAnAccountChangeDuringRecoveryStoresNothingMore() async throws {
        let meetings = ["First", "Second"].map { Meeting(title: $0, startedAt: fixture.now) }
        await fixture.driver.setServerRecords(try meetings.map { try fixture.encryptedRecord($0) })
        let coordinator = fixture.coordinator
        let transportStore = fixture.transportStore
        await fixture.driver.setAfterDelivery {
            let other = SyncRecoveryFixture.otherAccount
            try? await coordinator.updateAccount(status: .available, fingerprint: other)
            try? await transportStore.grantConsent(forAccountFingerprint: other, at: Date())
        }

        _ = await fixture.lifecycle().synchronizeNow()

        let second = try await fixture.meetingStore.liveMeeting(meetings[1].id)
        XCTAssertNil(second)
        let snapshot = await transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.recordMetadata.isEmpty)
        XCTAssertTrue(snapshot.replayCursors.isEmpty)
        XCTAssertNil(snapshot.fullFetchCompletedVersion)
    }

    func testRetriesStopBetweenBatchesWhenSyncMayNotContinue() async throws {
        for _ in 0..<51 {
            try await fixture.coordinator.recordUndeliveredRecord(
                CloudMeetingRecordCodec.recordID(for: MeetingID()),
                at: fixture.now)
        }
        try await fixture.transportStore.markFullFetchCompleted(
            version: CloudMeetingRecordCodec.currentRecoveryVersion)
        let transportStore = fixture.transportStore
        await fixture.driver.setAfterBatch { try? await transportStore.revokeConsent() }

        _ = await fixture.lifecycle().synchronizeNow()

        let batches = await fixture.driver.retriedBatchSizes
        XCTAssertEqual(batches, [50])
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

struct SyncRecoveryFixture {
    let root: URL
    let now = Date(timeIntervalSince1970: 1_785_000_000)
    let localDeviceID = UUID(uuidString: "70000000-0000-0000-0000-000000000001")!
    let remoteDeviceID = UUID(uuidString: "70000000-0000-0000-0000-000000000002")!
    let meetingStore: MeetingStore
    let transportStore: CloudMeetingSyncStateStore
    let coordinator: CloudMeetingSyncCoordinator
    let driver = SyncRecoveryTestDriver()
    static let account = CloudMeetingSyncStateStore.accountFingerprint(
        forCloudRecordName: "recovery-account")
    static let otherAccount = CloudMeetingSyncStateStore.accountFingerprint(
        forCloudRecordName: "other-account")

    static func make() async throws -> SyncRecoveryFixture {
        let fixture = try SyncRecoveryFixture()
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

    func lifecycle(
        appVersion: String = "2.6.0",
        account: String = SyncRecoveryFixture.account,
        maintenanceGate: DurableMaintenanceGate = .unrestricted
    ) -> CloudMeetingSyncLifecycle {
        CloudMeetingSyncLifecycle(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID,
            platform: SyncRecoveryTestPlatform(
                identity: CloudMeetingSyncAccountIdentity(
                    status: .available,
                    fingerprint: account),
                driver: driver),
            maintenanceGate: maintenanceGate,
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

    func failUploads(with code: CKError.Code) async throws {
        for recordID in try await coordinator.stagePendingChanges(at: now) {
            let sent = try await coordinator.encodedRecord(for: recordID, at: now)
            _ = try await coordinator.handleFailedRecord(
                XCTUnwrap(sent).record,
                error: CKError(code),
                at: now)
        }
    }

    func queueRewrite(of meeting: Meeting) async throws {
        let change = try await saveAndAcknowledge(meeting, encryption: .unencryptedAsset)
        _ = try await coordinator.handleFetchedRecord(
            unencryptedAssetRecord(
                meeting,
                from: localDeviceID,
                generation: change.generation,
                changedAt: change.changedAt),
            at: now)
        try await meetingStore.queueMeetingSyncRewrite(meetingIDs: [meeting.id])
    }

    func envelope(
        _ meeting: Meeting,
        from sourceDeviceID: UUID? = nil,
        generation: Int = 1,
        changedAt: Date? = nil
    ) -> MeetingSyncEnvelope {
        MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: sourceDeviceID ?? remoteDeviceID,
            generation: generation,
            changedAt: changedAt ?? now,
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
        generation: Int = 1,
        changedAt: Date? = nil
    ) throws -> CKRecord {
        try CloudMeetingRecordCodec(inlinePayloadLimit: 1).encode(
            envelope(meeting, from: sourceDeviceID, generation: generation, changedAt: changedAt),
            assetDirectory: root.appendingPathComponent("encrypted", isDirectory: true)).record
    }

    func unencryptedAssetRecord(
        _ meeting: Meeting,
        from sourceDeviceID: UUID? = nil,
        generation: Int = 1,
        changedAt: Date? = nil
    ) throws -> CKRecord {
        let payload = try MeetingSyncEnvelopeCodec.encode(
            envelope(meeting, from: sourceDeviceID, generation: generation, changedAt: changedAt))
        let directory = root.appendingPathComponent("legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(UUID().uuidString)
        try payload.write(to: url)
        let legacy = record(for: meeting.id, payload: payload)
        legacy["payloadStorage"] = "asset"
        legacy["payloadAsset"] = CKAsset(fileURL: url)
        legacy.encryptedValues["payload"] = nil as Data?
        return legacy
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

actor SyncRecoveryTestDriver: CloudMeetingSyncEngineDriving {
    private(set) var fullFetchCount = 0
    private(set) var synchronizeCount = 0
    private(set) var retriedBatchSizes: [Int] = []
    private var serverRecords: [CKRecord] = []
    private var isPaused = false
    private var onSynchronize: @Sendable () async throws -> Void = {}
    private var afterFullFetch: @Sendable () async -> Void = {}
    private var afterDelivery: @Sendable () async -> Void = {}
    private var afterBatch: @Sendable () async -> Void = {}
    private(set) var delegate: CloudMeetingSyncEngineDelegate?
    private(set) var cancelCount = 0

    func attach(_ delegate: CloudMeetingSyncEngineDelegate) { self.delegate = delegate }
    func setServerRecords(_ records: [CKRecord]) { serverRecords = records }
    func setPaused() { isPaused = true }
    func setOnSynchronize(_ action: @escaping @Sendable () async throws -> Void) { onSynchronize = action }
    func setAfterFullFetch(_ action: @escaping @Sendable () async -> Void) { afterFullFetch = action }
    func setAfterDelivery(_ action: @escaping @Sendable () async -> Void) { afterDelivery = action }
    func setAfterBatch(_ action: @escaping @Sendable () async -> Void) { afterBatch = action }

    func synchronize() async throws {
        synchronizeCount += 1
        try await onSynchronize()
    }

    func recoverAllRecords(
        expectedAccountFingerprint: String
    ) async throws -> CloudMeetingRecoveryFetchOutcome {
        fullFetchCount += 1
        guard !isPaused, await deliver(serverRecords, account: expectedAccountFingerprint) else {
            return .paused
        }
        await afterFullFetch()
        return .completed
    }

    func recoverRecords(
        for meetingIDs: [MeetingID],
        expectedAccountFingerprint: String
    ) async throws {
        retriedBatchSizes.append(meetingIDs.count)
        let wanted = Set(meetingIDs.map(CloudMeetingRecordCodec.recordID(for:)))
        _ = await deliver(
            serverRecords.filter { wanted.contains($0.recordID) },
            account: expectedAccountFingerprint)
        await afterBatch()
    }

    private func deliver(_ records: [CKRecord], account: String) async -> Bool {
        for record in records {
            guard let delegate, await delegate.handleRecovered(
                .success(record),
                for: record.recordID,
                account: account)
            else { return false }
            await afterDelivery()
        }
        return true
    }

    func cancel() async { cancelCount += 1 }
}

struct SyncRecoveryTestPlatform: CloudMeetingSyncPlatform {
    let identity: CloudMeetingSyncAccountIdentity
    let driver: SyncRecoveryTestDriver

    func accountIdentity() async throws -> CloudMeetingSyncAccountIdentity { identity }

    func makeDriver(
        delegate: CloudMeetingSyncEngineDelegate
    ) async throws -> any CloudMeetingSyncEngineDriving {
        await driver.attach(delegate)
        return driver
    }
}
