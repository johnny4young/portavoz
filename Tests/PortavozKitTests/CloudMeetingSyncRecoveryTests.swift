import CloudKit
import Foundation
import PortavozCore
import XCTest

@testable import IntegrationsKit
@testable import StorageKit

final class CloudMeetingSyncRecoveryTests: XCTestCase {
    func testUnsupportedFormatRecordPersistsWithoutSettingLatestFailureOrRetry() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        let badID = MeetingID()
        let badRecord = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: badID))
        badRecord["formatVersion"] = 3
        badRecord["payloadStorage"] = "inline"

        let goodMeeting = Meeting(title: "Valid sibling", startedAt: fixture.now)
        let goodRecord = try fixture.makeRemoteRecord(
            meeting: goodMeeting,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)

        let badResult = try await fixture.coordinator.handleFetchedRecord(badRecord, at: fixture.now)
        XCTAssertEqual(badResult, .undecodable(.unsupportedVersion))

        let goodResult = try await fixture.coordinator.handleFetchedRecord(goodRecord, at: fixture.now)
        XCTAssertEqual(goodResult, .applied(.applied))

        let loadedGood = try await fixture.meetingStore.liveMeeting(goodMeeting.id)
        XCTAssertEqual(loadedGood?.title, "Valid sibling")

        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(snapshot.undecodableRecords.count, 1)
        XCTAssertEqual(snapshot.undecodableRecords[0].meetingID, badID)
        XCTAssertEqual(snapshot.undecodableRecords[0].reason, .unsupportedVersion)
        XCTAssertEqual(snapshot.undecodableRecords[0].remoteFormatVersion, 3)

        let status = await fixture.lifecycle.currentStatus()
        XCTAssertEqual(status.progress.unsupportedFormatCount, 1)
        XCTAssertEqual(status.progress.failedRecoveryCount, 0)
        XCTAssertEqual(status.phase, .failed)
        XCTAssertFalse(status.canRetry)
        XCTAssertNil(status.failure)
    }

    func testUnsupportedEnvelopeAndAggregateVersionsClassifyAsUnsupportedVersion() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        // Envelope formatVersion = 2 with unknown body
        let envID = MeetingID()
        let envPayload = Data(#"{"formatVersion":2,"futureField":true}"#.utf8)
        let envRecord = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: envID))
        envRecord["formatVersion"] = 1
        envRecord["payloadStorage"] = "inline"
        envRecord.encryptedValues["payload"] = envPayload
        envRecord.encryptedValues["payloadSHA256"] = MeetingSyncEnvelopeCodec.sha256(envPayload)

        let envResult = try await fixture.coordinator.handleFetchedRecord(envRecord, at: fixture.now)
        XCTAssertEqual(envResult, .undecodable(.unsupportedVersion))
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(
            snapshot.undecodableRecords.first { $0.meetingID == envID }?.remoteFormatVersion,
            2)

        // Format-2 inline record must also classify as unsupportedVersion, not .other.
        let inlineV2ID = MeetingID()
        let inlineV2Record = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: inlineV2ID))
        inlineV2Record["formatVersion"] = 2
        inlineV2Record["payloadStorage"] = "inline"
        let inlineV2Result = try await fixture.coordinator.handleFetchedRecord(
            inlineV2Record,
            at: fixture.now)
        XCTAssertEqual(inlineV2Result, .undecodable(.unsupportedVersion))
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(
            snapshot.undecodableRecords.first { $0.meetingID == inlineV2ID }?.remoteFormatVersion,
            2)

        // Aggregate formatVersion = 3 inside inline envelope formatVersion = 1
        let aggMeeting = Meeting(title: "Future aggregate", startedAt: fixture.now)
        let aggEnvelope = MeetingSyncEnvelope(
            meetingID: aggMeeting.id,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1,
            changedAt: fixture.now,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(value: aggMeeting, createdAt: fixture.now, updatedAt: fixture.now),
                speakers: [],
                segments: [],
                summaries: [],
                contextItems: [],
                companionCards: [])))
        let baseData = try MeetingSyncEnvelopeCodec.encode(aggEnvelope)
        var jsonObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var mutationObject = try XCTUnwrap(jsonObject["mutation"] as? [String: Any])
        var upsertObject = try XCTUnwrap(mutationObject["upsert"] as? [String: Any])
        var aggregateObject = try XCTUnwrap(upsertObject["_0"] as? [String: Any])
        aggregateObject["formatVersion"] = 3
        upsertObject["_0"] = aggregateObject
        mutationObject["upsert"] = upsertObject
        jsonObject["mutation"] = mutationObject
        let aggPayload = try JSONSerialization.data(withJSONObject: jsonObject)
        let aggRecord = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: aggMeeting.id))
        aggRecord["formatVersion"] = 1
        aggRecord["payloadStorage"] = "inline"
        aggRecord.encryptedValues["payload"] = aggPayload
        aggRecord.encryptedValues["payloadSHA256"] = MeetingSyncEnvelopeCodec.sha256(aggPayload)

        let aggResult = try await fixture.coordinator.handleFetchedRecord(aggRecord, at: fixture.now)
        XCTAssertEqual(aggResult, .undecodable(.unsupportedVersion))
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(
            snapshot.undecodableRecords.first { $0.meetingID == aggMeeting.id }?.remoteFormatVersion,
            3)
    }

    func testOtherUndecodableRecordBacksOffStaysRetryableAndResetsOnRetryNow() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        let corruptID = MeetingID()
        let corruptRecord = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: corruptID))
        corruptRecord["formatVersion"] = 1
        corruptRecord["payloadStorage"] = "inline"
        corruptRecord.encryptedValues["payload"] = Data("not-json".utf8)
        corruptRecord.encryptedValues["payloadSHA256"] = MeetingSyncEnvelopeCodec.sha256(
            Data("not-json".utf8))

        for _ in 0..<CloudMeetingSyncStateStore.maxUndecodableRetries {
            let result = try await fixture.coordinator.handleFetchedRecord(
                corruptRecord,
                at: fixture.now)
            XCTAssertEqual(result, .undecodable(.other))
        }

        var status = await fixture.lifecycle.currentStatus()
        XCTAssertEqual(status.progress.failedRecoveryCount, 1)
        XCTAssertEqual(status.progress.unsupportedFormatCount, 0)
        XCTAssertEqual(status.phase, .failed)
        XCTAssertTrue(status.canRetry)
        XCTAssertNil(status.nextRetryAt, "capped entry clears automatic wake while remaining retryable")

        // retryNow resets retryCount and nextRetryAt for .other entries.
        _ = await fixture.lifecycle.retryNow(at: fixture.now)
        let afterReset = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(afterReset.undecodableRecords.first?.retryCount, 0)
        XCTAssertNil(afterReset.undecodableRecords.first?.nextRetryAt)

        // Fresh failure exposes nextRetryAt merged into CloudMeetingSyncStatus.
        _ = try await fixture.coordinator.handleFetchedRecord(corruptRecord, at: fixture.now)
        status = await fixture.lifecycle.currentStatus()
        XCTAssertNotNil(status.nextRetryAt)
        XCTAssertTrue(status.canRetry)
    }

    func testEligibleUndecodableSkipsSameVersionAndRetriesAfterAppBump() async throws {
        let fixture = try await RecoveryFixture.make(appVersion: "2.6.0")
        defer { fixture.cleanup() }

        let badID = MeetingID()
        try await fixture.transportStore.recordUndecodableRecord(
            meetingID: badID,
            reason: .unsupportedVersion,
            remoteFormatVersion: 3,
            observedAppVersion: "2.6.0",
            observedCodecVersion: CloudMeetingRecordCodec.maxSupportedFormatVersion,
            at: fixture.now)

        let sameVersion = await fixture.transportStore.eligibleUndecodableMeetingIDs(
            currentAppVersion: "2.6.0",
            currentCodecVersion: CloudMeetingRecordCodec.maxSupportedFormatVersion,
            at: fixture.now)
        XCTAssertTrue(sameVersion.isEmpty)

        let bumpedVersion = await fixture.transportStore.eligibleUndecodableMeetingIDs(
            currentAppVersion: "2.7.0",
            currentCodecVersion: CloudMeetingRecordCodec.maxSupportedFormatVersion,
            at: fixture.now)
        XCTAssertEqual(bumpedVersion, [badID])
    }

    func testForgetRecordClearsBothUndecodableAndPendingRewrite() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        let id = MeetingID()
        try await fixture.transportStore.recordUndecodableRecord(
            meetingID: id,
            reason: .unsupportedVersion,
            remoteFormatVersion: 3,
            observedAppVersion: "2.6.0",
            observedCodecVersion: 2,
            at: fixture.now)
        try await fixture.transportStore.enqueueLegacyAssetRewrites([id])

        try await fixture.coordinator.handleFetchedRecordDeletion(
            CloudMeetingRecordCodec.recordID(for: id))
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.undecodableRecords.isEmpty)
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.isEmpty)
    }

    func testFormatOneAssetDetectionQueuesRewriteAcrossApplyOwnAndDuplicatePaths() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        // .apply path from remote Mac
        let remoteMeeting = Meeting(title: "Legacy remote", startedAt: fixture.now)
        let remoteAsset = try fixture.makeFormatOneAssetRecord(
            meeting: remoteMeeting,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 4)
        let applied = try await fixture.coordinator.handleFetchedRecord(remoteAsset, at: fixture.now)
        XCTAssertEqual(applied, .applied(.applied))
        var receipt = try await fixture.meetingStore.privacyReceipt(for: remoteMeeting.id)
        XCTAssertEqual(receipt?.syncEncryption, .unencryptedAsset)
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.contains(remoteMeeting.id))

        // .ignoreDuplicate path (remote sender generation != local generation 1)
        try await fixture.transportStore.removeLegacyAssetRewrites([remoteMeeting.id])
        let duplicate = try await fixture.coordinator.handleFetchedRecord(remoteAsset, at: fixture.now)
        XCTAssertEqual(duplicate, .ignoredDuplicate)
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.contains(remoteMeeting.id))

        // .ignoreOwnDevice path
        let ownMeeting = Meeting(title: "Own legacy", startedAt: fixture.now)
        try await fixture.meetingStore.save(ownMeeting)
        let ownPendingValue = try await fixture.meetingStore.pendingMeetingSyncChange(for: ownMeeting.id)
        let ownPending = try XCTUnwrap(ownPendingValue)
        try await fixture.meetingStore.acknowledgeMeetingSync(ownPending, encryption: .unknown)
        let ownAsset = try fixture.makeFormatOneAssetRecord(
            meeting: ownMeeting,
            sourceDeviceID: fixture.localDeviceID,
            generation: ownPending.generation)
        let ownResult = try await fixture.coordinator.handleFetchedRecord(ownAsset, at: fixture.now)
        XCTAssertEqual(ownResult, .ignoredOwnDevice)
        receipt = try await fixture.meetingStore.privacyReceipt(for: ownMeeting.id)
        XCTAssertEqual(receipt?.syncEncryption, .unencryptedAsset)
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.contains(ownMeeting.id))

        // Real format-2 encrypted asset record removes meeting from pending rewrite queue.
        let rewritten = try fixture.makeFormatTwoAssetRecord(
            meeting: ownMeeting,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        let rewriteResult = try await fixture.coordinator.handleFetchedRecord(rewritten, at: fixture.now)
        XCTAssertEqual(rewriteResult, .applied(.applied))
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertFalse(snapshot.pendingLegacyAssetRewriteIDs.contains(ownMeeting.id))
    }

    func testTwoMacRewriteRaceLetsRealRemoteEditWinOnFetchAndConflict() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        let meeting = Meeting(title: "Original", startedAt: fixture.now)
        try await fixture.meetingStore.save(meeting)
        let initialValue = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id)
        let initial = try XCTUnwrap(initialValue)
        try await fixture.meetingStore.acknowledgeMeetingSync(initial, encryption: .unencryptedAsset)

        let queued = try await fixture.meetingStore.queueMeetingSyncRewrite(meetingIDs: [meeting.id])
        XCTAssertEqual(queued, [meeting.id])
        _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)

        // Fetch path: real remote edit supersedes pure rewrite.
        var remoteEdit = meeting
        remoteEdit.title = "Mac A edited"
        let remoteRecord = try fixture.makeRemoteRecord(
            meeting: remoteEdit,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        let fetchResult = try await fixture.coordinator.handleFetchedRecord(remoteRecord, at: fixture.now)
        XCTAssertEqual(fetchResult, .applied(.rewriteSuperseded))
        let updated = try await fixture.meetingStore.liveMeeting(meeting.id)
        XCTAssertEqual(updated?.title, "Mac A edited")
        let hasOutgoing = await fixture.transportStore.hasOutgoingAttempt(for: meeting.id)
        XCTAssertFalse(hasOutgoing)

        // Server-conflict path: rewrite superseded returns shouldRetry == false.
        var secondMeeting = Meeting(title: "Conflict original", startedAt: fixture.now)
        try await fixture.meetingStore.save(secondMeeting)
        let secondInitialValue = try await fixture.meetingStore.pendingMeetingSyncChange(
            for: secondMeeting.id)
        let secondInitial = try XCTUnwrap(secondInitialValue)
        try await fixture.meetingStore.acknowledgeMeetingSync(
            secondInitial,
            encryption: .unencryptedAsset)
        _ = try await fixture.meetingStore.queueMeetingSyncRewrite(meetingIDs: [secondMeeting.id])
        _ = try await fixture.coordinator.stagePendingChanges(at: fixture.now)
        let localEncodedValue = try await fixture.coordinator.encodedRecord(
            for: CloudMeetingRecordCodec.recordID(for: secondMeeting.id),
            at: fixture.now)
        let localEncoded = try XCTUnwrap(localEncodedValue)
        secondMeeting.title = "Remote conflict winner"
        let serverRecord = try fixture.makeRemoteRecord(
            meeting: secondMeeting,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        let conflict = CKError(
            .serverRecordChanged,
            userInfo: [CKRecordChangedErrorServerRecordKey: serverRecord])
        let resolution = try await fixture.coordinator.handleFailedRecord(
            localEncoded.record,
            error: conflict,
            at: fixture.now)
        XCTAssertEqual(resolution.category, .serverConflict)
        XCTAssertFalse(resolution.shouldRetry)
        let resolvedMeeting = try await fixture.meetingStore.liveMeeting(secondMeeting.id)
        XCTAssertEqual(resolvedMeeting?.title, "Remote conflict winner")
    }

    func testDrainLegacyAssetRewritesRemovesMissingIDsAndIsIdempotent() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        let missingID = MeetingID()
        let meeting = Meeting(title: "Needs rewrite", startedAt: fixture.now)
        try await fixture.meetingStore.save(meeting)
        let changeValue = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id)
        let change = try XCTUnwrap(changeValue)
        try await fixture.meetingStore.acknowledgeMeetingSync(change, encryption: .unencryptedAsset)

        try await fixture.transportStore.enqueueLegacyAssetRewrites([missingID, meeting.id])
        let drain = try await fixture.coordinator.drainLegacyAssetRewrites(batchSize: 5)
        XCTAssertEqual(drain, .drained(examined: 2, queued: 1))
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.isEmpty)

        // Replaying queueMeetingSyncRewrite after DB commit is idempotent.
        let replay = try await fixture.meetingStore.queueMeetingSyncRewrite(meetingIDs: [meeting.id])
        XCTAssertTrue(replay.isEmpty)
    }

    func testLegacySnapshotDecodesAndAccountSwitchClearsRecoveryState() async throws {
        let legacyJSON = """
        {
          "attempts": [],
          "deferredReplays": [],
          "formatVersion": 1,
          "recordMetadata": [],
          "replayCursors": []
        }
        """
        let decoded = try JSONDecoder().decode(
            CloudMeetingSyncSnapshot.self,
            from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.undecodableRecords.isEmpty)
        XCTAssertNil(decoded.fullFetchCompletedVersion)
        XCTAssertTrue(decoded.pendingLegacyAssetRewriteIDs.isEmpty)

        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        let id = MeetingID()
        try await fixture.transportStore.markFullFetchCompleted(version: 1)
        try await fixture.transportStore.enqueueLegacyAssetRewrites([id])
        try await fixture.transportStore.recordUndecodableRecord(
            meetingID: id,
            reason: .unsupportedVersion,
            remoteFormatVersion: 3,
            observedAppVersion: "2.6.0",
            observedCodecVersion: 2,
            at: fixture.now)

        let otherFingerprint = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: "other-account")
        try await fixture.transportStore.updateAccount(
            status: .available,
            fingerprint: otherFingerprint)
        let afterSwitch = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(afterSwitch.undecodableRecords.isEmpty)
        XCTAssertNil(afterSwitch.fullFetchCompletedVersion)
        XCTAssertTrue(afterSwitch.pendingLegacyAssetRewriteIDs.isEmpty)
    }

    func testLifecycleRunsOneTimeFullFetchAndMultiBatchRewriteContinuation() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        var meetingIDs: [MeetingID] = []
        for index in 0..<7 {
            let meeting = Meeting(title: "Legacy \(index)", startedAt: fixture.now)
            try await fixture.meetingStore.save(meeting)
            let pendingValue = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id)
            let pending = try XCTUnwrap(pendingValue)
            try await fixture.meetingStore.acknowledgeMeetingSync(
                pending,
                encryption: .unencryptedAsset)
            meetingIDs.append(meeting.id)
        }
        try await fixture.transportStore.enqueueLegacyAssetRewrites(meetingIDs)

        let first = await fixture.lifecycle.synchronizeNow()
        XCTAssertEqual(first.progress.pendingLegacyAssetRewrites, 2)
        XCTAssertTrue(first.hasPendingRecovery)
        XCTAssertTrue(first.canContinueRecovery)
        XCTAssertEqual(first.phase, .pending)

        let afterFirst = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(
            afterFirst.fullFetchCompletedVersion,
            CloudMeetingRecordCodec.currentRecoveryVersion)
        let recoverCallsAfterFirst = await fixture.driver.recoverAllCount()
        XCTAssertEqual(recoverCallsAfterFirst, 1)

        let second = await fixture.lifecycle.synchronizeNow()
        XCTAssertEqual(second.progress.pendingLegacyAssetRewrites, 0)
        XCTAssertFalse(second.hasPendingRecovery)
        XCTAssertFalse(second.canContinueRecovery)
        let recoverCallsAfterSecond = await fixture.driver.recoverAllCount()
        XCTAssertEqual(recoverCallsAfterSecond, 1, "completed full fetch must not repeat")
    }

    func testLifecycleDoesNotAdvanceFullFetchVersionWhenPaused() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }
        await fixture.driver.setRecoverAllOutcome(.paused)

        let status = await fixture.lifecycle.synchronizeNow()
        XCTAssertTrue(status.hasPendingRecovery)
        XCTAssertFalse(status.canContinueRecovery)
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.fullFetchCompletedVersion)
    }

    func testStaleDuplicateAndOwnDeviceRecordsCannotOverwriteActiveEncryptionOrQueue() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }
        let thirdDeviceID = UUID(uuidString: "70000000-0000-0000-0000-000000000003")!

        // Scenario A: (A, g1, unencrypted) applied -> (B, g2, clientEncrypted) applied -> stale (A, g1) redelivered.
        let meetingA = Meeting(title: "Scenario A", startedAt: fixture.now)
        let assetA = try fixture.makeFormatOneAssetRecord(
            meeting: meetingA,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        _ = try await fixture.coordinator.handleFetchedRecord(assetA, at: fixture.now)
        let encryptedB = try fixture.makeFormatTwoAssetRecord(
            meeting: meetingA,
            sourceDeviceID: thirdDeviceID,
            generation: 2)
        _ = try await fixture.coordinator.handleFetchedRecord(encryptedB, at: fixture.now)
        try await fixture.transportStore.removeLegacyAssetRewrites([meetingA.id])
        _ = try await fixture.coordinator.handleFetchedRecord(assetA, at: fixture.now)
        var receipt = try await fixture.meetingStore.privacyReceipt(for: meetingA.id)
        XCTAssertEqual(receipt?.syncEncryption, .clientEncrypted)
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertFalse(snapshot.pendingLegacyAssetRewriteIDs.contains(meetingA.id))

        // Scenario B: (A, g1, clientEncrypted) applied -> (C, g1, unencrypted) applied -> stale (A, g1) redelivered.
        let meetingB = Meeting(title: "Scenario B", startedAt: fixture.now)
        let encryptedA = try fixture.makeFormatTwoAssetRecord(
            meeting: meetingB,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        _ = try await fixture.coordinator.handleFetchedRecord(encryptedA, at: fixture.now)
        let assetC = try fixture.makeFormatOneAssetRecord(
            meeting: meetingB,
            sourceDeviceID: thirdDeviceID,
            generation: 1)
        _ = try await fixture.coordinator.handleFetchedRecord(assetC, at: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(encryptedA, at: fixture.now)
        receipt = try await fixture.meetingStore.privacyReceipt(for: meetingB.id)
        XCTAssertEqual(receipt?.syncEncryption, .unencryptedAsset)
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.contains(meetingB.id))

        // Scenario C: own (local, g2, clientEncrypted) overwritten by remote unencrypted -> replay own g2.
        let meetingC = Meeting(title: "Scenario C", startedAt: fixture.now)
        try await fixture.meetingStore.save(meetingC)
        let firstVal = try await fixture.meetingStore.pendingMeetingSyncChange(for: meetingC.id)
        let first = try XCTUnwrap(firstVal)
        try await fixture.meetingStore.acknowledgeMeetingSync(first, encryption: .clientEncrypted)
        let ownRecord = try fixture.makeRemoteRecord(
            meeting: meetingC,
            sourceDeviceID: fixture.localDeviceID,
            generation: first.generation)
        try await fixture.transportStore.completeSend(
            of: try await fixture.transportStore.envelope(from: ownRecord),
            savedRecord: ownRecord)
        let remoteAssetC = try fixture.makeFormatOneAssetRecord(
            meeting: meetingC,
            sourceDeviceID: thirdDeviceID,
            generation: 1)
        _ = try await fixture.coordinator.handleFetchedRecord(remoteAssetC, at: fixture.now)
        _ = try await fixture.coordinator.handleFetchedRecord(ownRecord, at: fixture.now)
        receipt = try await fixture.meetingStore.privacyReceipt(for: meetingC.id)
        XCTAssertEqual(receipt?.syncEncryption, .unencryptedAsset)
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.contains(meetingC.id))

        // Scenario D: stale own-device gen 2 against acknowledged gen 3 must not mutate rewrite queue.
        var meetingD = Meeting(title: "Scenario D", startedAt: fixture.now)
        try await fixture.meetingStore.save(meetingD)
        let g1Val = try await fixture.meetingStore.pendingMeetingSyncChange(for: meetingD.id)
        let g1 = try XCTUnwrap(g1Val)
        try await fixture.meetingStore.acknowledgeMeetingSync(g1, encryption: .clientEncrypted)
        meetingD.title = "Scenario D v2"
        try await fixture.meetingStore.save(meetingD)
        let g2Val = try await fixture.meetingStore.pendingMeetingSyncChange(for: meetingD.id)
        let g2 = try XCTUnwrap(g2Val)
        try await fixture.meetingStore.acknowledgeMeetingSync(g2, encryption: .unencryptedAsset)
        try await fixture.transportStore.enqueueLegacyAssetRewrites([meetingD.id])
        let staleOwnEncrypted = try fixture.makeRemoteRecord(
            meeting: meetingD,
            sourceDeviceID: fixture.localDeviceID,
            generation: g1.generation)
        _ = try await fixture.coordinator.handleFetchedRecord(staleOwnEncrypted, at: fixture.now)
        receipt = try await fixture.meetingStore.privacyReceipt(for: meetingD.id)
        XCTAssertEqual(receipt?.syncEncryption, .unencryptedAsset)
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.pendingLegacyAssetRewriteIDs.contains(meetingD.id))
    }

    func testRefreshMatchingDeferredReplayUpdatesEncryptionFromUnknownToProven() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        let localMeeting = Meeting(title: "Local pending", startedAt: fixture.now)
        try await fixture.meetingStore.save(localMeeting)
        var remoteMeeting = localMeeting
        remoteMeeting.title = "Remote encrypted"
        let record = try fixture.makeFormatTwoAssetRecord(
            meeting: remoteMeeting,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        let envelope = try await fixture.transportStore.envelope(from: record)

        try await fixture.transportStore.stageDeferredReplay(
            envelope,
            from: record,
            encryption: .unknown)
        try await fixture.transportStore.stageDeferredReplay(
            envelope,
            from: record,
            encryption: .clientEncrypted)
        let entry = try await fixture.transportStore.deferredReplayEntry(for: localMeeting.id)
        XCTAssertEqual(entry?.encryption, .clientEncrypted)
    }

    func testGenerationCollisionPropagatesInsteadOfBeingFiledAsUndecodable() async throws {
        let fixture = try await RecoveryFixture.make()
        defer { fixture.cleanup() }

        var meeting = Meeting(title: "Original", startedAt: fixture.now)
        let first = try fixture.makeRemoteRecord(
            meeting: meeting,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        _ = try await fixture.coordinator.handleFetchedRecord(first, at: fixture.now)

        meeting.title = "Mutated same generation"
        let colliding = try fixture.makeRemoteRecord(
            meeting: meeting,
            sourceDeviceID: fixture.remoteDeviceID,
            generation: 1)
        do {
            _ = try await fixture.coordinator.handleFetchedRecord(colliding, at: fixture.now)
            XCTFail("expected generationCollision to propagate")
        } catch CloudMeetingTransportError.generationCollision {
            // Expected.
        }
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.undecodableRecords.isEmpty)
    }

    func testEnsureFullFetchWithholdsVersionOnDelegateFailureAndMidFetchAccountSwitch() async throws {
        let firstFixture = try await RecoveryFixture.make()
        defer { firstFixture.cleanup() }
        let badRecord = CKRecord(
            recordType: "WrongType",
            recordID: CloudMeetingRecordCodec.recordID(for: MeetingID()))
        await firstFixture.driver.setOnRecoverAll { delegate, _ in
            await delegate.handleRecoveredRecord(badRecord)
            return .completed
        }
        _ = await firstFixture.lifecycle.synchronizeNow()
        let firstSnapshot = await firstFixture.transportStore.currentSnapshot()
        XCTAssertNil(firstSnapshot.fullFetchCompletedVersion)

        let secondFixture = try await RecoveryFixture.make()
        defer { secondFixture.cleanup() }
        let otherFingerprint = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: "switched-account")
        let transportStore = secondFixture.transportStore
        await secondFixture.driver.setOnRecoverAll { _, _ in
            try? await transportStore.updateAccount(
                status: .available,
                fingerprint: otherFingerprint)
            return .completed
        }
        _ = await secondFixture.lifecycle.synchronizeNow()
        let secondSnapshot = await secondFixture.transportStore.currentSnapshot()
        XCTAssertNil(secondSnapshot.fullFetchCompletedVersion)
    }

    func testLifecycleCallsRecoverRecordsAfterVersionBump() async throws {
        let fixture = try await RecoveryFixture.make(appVersion: "2.7.0")
        defer { fixture.cleanup() }

        let badID = MeetingID()
        try await fixture.transportStore.markFullFetchCompleted(version: 1)
        try await fixture.transportStore.recordUndecodableRecord(
            meetingID: badID,
            reason: .unsupportedVersion,
            remoteFormatVersion: 3,
            observedAppVersion: "2.6.0",
            observedCodecVersion: CloudMeetingRecordCodec.maxSupportedFormatVersion,
            at: fixture.now)

        _ = await fixture.lifecycle.synchronizeNow()
        let recovered = await fixture.driver.recoveredMeetingIDs()
        XCTAssertEqual(recovered, [[badID]])
    }
}

private struct RecoveryFixture {
    let root: URL
    let now: Date
    let localDeviceID: UUID
    let remoteDeviceID: UUID
    let meetingStore: MeetingStore
    let transportStore: CloudMeetingSyncStateStore
    let coordinator: CloudMeetingSyncCoordinator
    let driver: RecoveryTestDriver
    let lifecycle: CloudMeetingSyncLifecycle

    static func make(appVersion: String = "2.6.0") async throws -> RecoveryFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-recovery-\(UUID().uuidString)", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_785_000_000)
        let localDeviceID = UUID(uuidString: "70000000-0000-0000-0000-000000000001")!
        let remoteDeviceID = UUID(uuidString: "70000000-0000-0000-0000-000000000002")!
        let fingerprint = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: "recovery-account")
        let transportStore = try CloudMeetingSyncStateStore(
            rootDirectory: root.appendingPathComponent("transport", isDirectory: true))
        try await transportStore.updateAccount(status: .available, fingerprint: fingerprint)
        try await transportStore.grantConsent(forAccountFingerprint: fingerprint, at: now)
        let meetingStore = try MeetingStore.inMemory()
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID,
            currentAppVersion: appVersion)
        let driver = RecoveryTestDriver()
        let platform = RecoveryTestPlatform(
            identity: CloudMeetingSyncAccountIdentity(status: .available, fingerprint: fingerprint),
            driver: driver)
        let lifecycle = CloudMeetingSyncLifecycle(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID,
            platform: platform,
            currentAppVersion: appVersion)
        return RecoveryFixture(
            root: root,
            now: now,
            localDeviceID: localDeviceID,
            remoteDeviceID: remoteDeviceID,
            meetingStore: meetingStore,
            transportStore: transportStore,
            coordinator: coordinator,
            driver: driver,
            lifecycle: lifecycle)
    }

    func makeRemoteRecord(
        meeting: Meeting,
        sourceDeviceID: UUID,
        generation: Int
    ) throws -> CKRecord {
        let envelope = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: sourceDeviceID,
            generation: generation,
            changedAt: now,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(value: meeting, createdAt: now, updatedAt: now),
                speakers: [],
                segments: [],
                summaries: [],
                contextItems: [],
                companionCards: [])))
        let codec = CloudMeetingRecordCodec()
        return try codec.encode(
            envelope,
            assetDirectory: root.appendingPathComponent("assets", isDirectory: true)).record
    }

    func makeFormatTwoAssetRecord(
        meeting: Meeting,
        sourceDeviceID: UUID,
        generation: Int
    ) throws -> CKRecord {
        let envelope = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: sourceDeviceID,
            generation: generation,
            changedAt: now,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(value: meeting, createdAt: now, updatedAt: now),
                speakers: [],
                segments: [],
                summaries: [],
                contextItems: [],
                companionCards: [])))
        let codec = CloudMeetingRecordCodec(inlinePayloadLimit: 1)
        return try codec.encode(
            envelope,
            assetDirectory: root.appendingPathComponent("format2-assets", isDirectory: true)).record
    }

    func makeFormatOneAssetRecord(
        meeting: Meeting,
        sourceDeviceID: UUID,
        generation: Int
    ) throws -> CKRecord {
        let envelope = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: sourceDeviceID,
            generation: generation,
            changedAt: now,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(value: meeting, createdAt: now, updatedAt: now),
                speakers: [],
                segments: [],
                summaries: [],
                contextItems: [],
                companionCards: [])))
        let payload = try MeetingSyncEnvelopeCodec.encode(envelope)
        let assetDir = root.appendingPathComponent("legacy-assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)
        let assetURL = assetDir.appendingPathComponent("\(UUID().uuidString).json")
        try payload.write(to: assetURL)
        let record = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: meeting.id))
        record["formatVersion"] = 1
        record["payloadStorage"] = "asset"
        record["payloadAsset"] = CKAsset(fileURL: assetURL)
        record.encryptedValues["payloadSHA256"] = MeetingSyncEnvelopeCodec.sha256(payload)
        return record
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

private actor RecoveryTestDriver: CloudMeetingSyncEngineDriving {
    private var recoverAllCalls = 0
    private var recoverAllOutcome: CloudMeetingRecoveryFetchOutcome = .completed
    private var onRecoverAll: (@Sendable (CloudMeetingSyncEngineDelegate, String) async -> CloudMeetingRecoveryFetchOutcome)?
    private weak var delegate: CloudMeetingSyncEngineDelegate?
    private var recoveredIDs: [[MeetingID]] = []
    private var synchronizeCalls = 0

    func setDelegate(_ delegate: CloudMeetingSyncEngineDelegate) {
        self.delegate = delegate
    }

    func setRecoverAllOutcome(_ outcome: CloudMeetingRecoveryFetchOutcome) {
        recoverAllOutcome = outcome
    }

    func setOnRecoverAll(
        _ handler: @escaping @Sendable (CloudMeetingSyncEngineDelegate, String) async -> CloudMeetingRecoveryFetchOutcome
    ) {
        onRecoverAll = handler
    }

    func recoverAllCount() -> Int { recoverAllCalls }
    func recoveredMeetingIDs() -> [[MeetingID]] { recoveredIDs }

    func synchronize() async throws {
        synchronizeCalls += 1
    }

    func recoverAllRecords(
        expectedAccountFingerprint: String
    ) async throws -> CloudMeetingRecoveryFetchOutcome {
        recoverAllCalls += 1
        if let onRecoverAll, let delegate {
            return await onRecoverAll(delegate, expectedAccountFingerprint)
        }
        return recoverAllOutcome
    }

    func recoverRecords(for meetingIDs: [MeetingID]) async throws {
        recoveredIDs.append(meetingIDs)
    }

    func cancel() async {}
}

private struct RecoveryTestPlatform: CloudMeetingSyncPlatform {
    let identity: CloudMeetingSyncAccountIdentity
    let driver: RecoveryTestDriver

    func accountIdentity() async throws -> CloudMeetingSyncAccountIdentity {
        identity
    }

    func makeDriver(
        delegate: CloudMeetingSyncEngineDelegate
    ) async throws -> any CloudMeetingSyncEngineDriving {
        await driver.setDelegate(delegate)
        return driver
    }
}
