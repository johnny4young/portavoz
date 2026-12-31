import CloudKit
import Foundation
@testable import IntegrationsKit
import PortavozCore
import StorageKit
import XCTest

final class CloudMeetingSyncCoordinatorTests: XCTestCase {
    func testOutgoingGenerationStagesSendsAcknowledgesAndRestartsCleanly() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meetingStore = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Portable send",
            startedAt: Date(timeIntervalSince1970: 1_784_330_000))
        try await meetingStore.save(meeting)
        let transportStore = try await readyTransportStore(at: root)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID)

        let recordIDs = try await coordinator.stagePendingChanges(
            at: meeting.startedAt)
        let recordID = try XCTUnwrap(recordIDs.first)
        let encodedCandidate = try await coordinator.encodedRecord(
            for: recordID,
            at: meeting.startedAt)
        let encoded = try XCTUnwrap(encodedCandidate)
        let outgoingEnvelope = try await transportStore.envelope(from: encoded.record)
        XCTAssertEqual(outgoingEnvelope.meetingID, meeting.id)

        let pendingBeforeCallback = try await meetingStore.pendingMeetingSyncChanges()
        let exactChange = try XCTUnwrap(pendingBeforeCallback.first)
        try await meetingStore.acknowledgeMeetingSync(exactChange)
        let recoveredRecordIDs = try await coordinator.stagePendingChanges(
            at: meeting.startedAt)
        XCTAssertEqual(
            recoveredRecordIDs,
            [recordID],
            "protected attempts must rebuild engine state after split persistence")

        try await coordinator.handleSavedRecord(encoded.record)

        let pending = try await meetingStore.pendingMeetingSyncChanges()
        let sentSnapshot = await transportStore.currentSnapshot()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertTrue(sentSnapshot.attempts.isEmpty)
        let restarted = try CloudMeetingSyncStateStore(rootDirectory: root)
        let snapshot = await restarted.currentSnapshot()
        XCTAssertTrue(snapshot.attempts.isEmpty)
        XCTAssertEqual(snapshot.recordMetadata.map(\.meetingID), [meeting.id])
    }

    func testStagingMarksTheMeetingForGoodBeforeAnythingLeaves() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meetingStore = try MeetingStore.inMemory()
        let start = Date(timeIntervalSince1970: 1_784_330_000)
        let meetings = [0.0, 180].map {
            Meeting(
                title: "Sync", startedAt: start.addingTimeInterval($0), endedAt: start.addingTimeInterval($0 + 60),
                audioDirectory: "Audio/\(Int($0))")
        }
        for meeting in meetings { try await meetingStore.save(meeting) }
        let transportStore = try await readyTransportStore(at: root)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore, transportStore: transportStore, localDeviceID: localDeviceID)
        // Even a transport that cannot take the meeting leaves the mark.
        try await transportStore.revokeConsent()
        do {
            _ = try await coordinator.stagePendingChanges(at: start)
            XCTFail("staging needs consent")
        } catch {}
        try await transportStore.removeThisDeviceState()

        let exposure = await transportStore.currentSnapshot().exposure
        XCTAssertEqual(exposure, .meetings([]))
        do {
            _ = try await meetingStore.mergePreflightSummary(
                firstID: meetings[0].id, secondID: meetings[1].id, syncExposure: exposure)
            XCTFail("a meeting handed to sync cannot be merged")
        } catch StorageError.meetingMergeSynced {}
    }

    func testAPausedTransportExposesEverythingItStillKnowsAbout() {
        let ids = (0..<4).map { _ in MeetingID() }
        var snapshot = CloudMeetingSyncSnapshot()
        snapshot.attempts = [CloudSyncAttempt(
            meetingID: ids[0], sourceDeviceID: localDeviceID, generation: 1, changedAt: Date(), payloadFileName: "",
            payloadSHA256: "", payloadByteCount: 0, phase: .ready, attemptCount: 0)]
        snapshot.recordMetadata = [CloudSyncRecordMetadata(meetingID: ids[1], systemFields: Data())]
        snapshot.deferredReplays = [CloudSyncDeferredReplay(
            meetingID: ids[2], sourceDeviceID: localDeviceID, generation: 1, changedAt: Date(), payloadFileName: "",
            payloadSHA256: "", payloadByteCount: 0)]
        snapshot.replayCursors = [CloudSyncReplayCursor(
            meetingID: ids[3], sourceDeviceID: localDeviceID, generation: 1, payloadSHA256: "")]
        XCTAssertEqual(snapshot.exposure, .meetings(Set(ids)))
        snapshot.consentedAccountFingerprint = "account"
        XCTAssertEqual(snapshot.exposure, .everyMeeting)
    }

    func testLateSaveRequiresNewerGenerationReadmission() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meetingStore = try MeetingStore.inMemory()
        var meeting = Meeting(
            title: "Generation one",
            startedAt: Date(timeIntervalSince1970: 1_784_330_000))
        try await meetingStore.save(meeting)
        let transportStore = try await readyTransportStore(at: root)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID)

        let firstIDs = try await coordinator.stagePendingChanges(at: meeting.startedAt)
        let recordID = try XCTUnwrap(firstIDs.first)
        let firstEncoded = try await coordinator.encodedRecord(
            for: recordID,
            at: meeting.startedAt)
        let firstRecord = try XCTUnwrap(firstEncoded).record

        meeting.title = "Generation two"
        try await meetingStore.save(meeting)
        _ = try await coordinator.stagePendingChanges(
            at: meeting.startedAt.addingTimeInterval(1))

        let shouldReadmit = try await coordinator.handleSavedRecord(firstRecord)
        XCTAssertTrue(
            shouldReadmit,
            "CKSyncEngine must re-admit the record ID when N+1 survives N's callback")
        let latestEncoded = try await coordinator.encodedRecord(
            for: recordID,
            at: meeting.startedAt.addingTimeInterval(1))
        let latestRecord = try XCTUnwrap(latestEncoded).record
        let latestEnvelope = try await transportStore.envelope(from: latestRecord)
        XCTAssertGreaterThan(latestEnvelope.generation, 1)

        let remainsAfterLatest = try await coordinator.handleSavedRecord(latestRecord)
        XCTAssertFalse(remainsAfterLatest)
    }

    func testRemoteReplayDefersLiveConflictThenAcceptsPrivacyTombstone() async throws {
        let root = temporaryDirectory()
        let assetRoot = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: assetRoot)
        }
        let source = try MeetingStore.inMemory()
        var meeting = Meeting(
            title: "Remote version one",
            startedAt: Date(timeIntervalSince1970: 1_784_330_000))
        try await source.save(meeting)
        let firstEnvelope = try await newestEnvelope(
            in: source,
            sourceDeviceID: remoteDeviceID)
        let codec = CloudMeetingRecordCodec()
        let firstRecord = try codec.encode(
            firstEnvelope,
            assetDirectory: assetRoot).record

        let destination = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: root)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: destination,
            transportStore: transportStore,
            localDeviceID: localDeviceID)

        let firstResult = try await coordinator.handleFetchedRecord(firstRecord)
        let duplicateResult = try await coordinator.handleFetchedRecord(firstRecord)
        XCTAssertEqual(firstResult, .applied(.applied))
        XCTAssertEqual(duplicateResult, .ignoredDuplicate)

        let localDetail = try await destination.detail(meeting.id)
        var local = try XCTUnwrap(localDetail?.meeting)
        local.title = "Unsent local edit"
        try await destination.save(local)
        meeting.title = "Remote version two"
        try await source.save(meeting)
        let secondEnvelope = try await newestEnvelope(
            in: source,
            sourceDeviceID: remoteDeviceID)
        let secondRecord = try codec.encode(
            secondEnvelope,
            existingRecord: firstRecord,
            assetDirectory: assetRoot).record

        guard case .deferred(let localGeneration) = try await coordinator
            .handleFetchedRecord(secondRecord) else {
            return XCTFail("live remote work must defer behind an unsent local edit")
        }
        XCTAssertGreaterThan(localGeneration, 0)
        let deferredDetail = try await destination.detail(meeting.id)
        XCTAssertEqual(deferredDetail?.meeting.title, "Unsent local edit")
        let deferredSnapshot = await transportStore.currentSnapshot()
        XCTAssertEqual(
            deferredSnapshot.replayCursors.first?.generation,
            firstEnvelope.generation,
            "deferred work must not advance its replay cursor")
        XCTAssertEqual(deferredSnapshot.deferredReplays.map(\.generation), [
            secondEnvelope.generation,
        ])
        let restartedTransport = try CloudMeetingSyncStateStore(rootDirectory: root)
        let restoredDeferred = try await restartedTransport.deferredEnvelope(
            for: meeting.id)
        XCTAssertEqual(restoredDeferred?.generation, secondEnvelope.generation)
        try await coordinator.handleFetchedRecordDeletion(secondRecord.recordID)
        let afterPhysicalDeletion = await transportStore.currentSnapshot()
        XCTAssertTrue(afterPhysicalDeletion.recordMetadata.isEmpty)
        XCTAssertEqual(
            afterPhysicalDeletion.deferredReplays.map(\.generation),
            [secondEnvelope.generation],
            "an unauthenticated physical deletion must not erase fetched content")

        let tombstone = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: remoteDeviceID,
            generation: secondEnvelope.generation + 1,
            changedAt: secondEnvelope.changedAt.addingTimeInterval(1),
            mutation: .delete)
        let tombstoneRecord = try codec.encode(
            tombstone,
            existingRecord: secondRecord,
            assetDirectory: assetRoot).record

        let tombstoneResult = try await coordinator.handleFetchedRecord(tombstoneRecord)
        XCTAssertEqual(
            tombstoneResult,
            .applied(.deletionWon(discardedLocalGeneration: localGeneration)))
        let deletedDetail = try await destination.detail(meeting.id)
        let remaining = try await destination.pendingMeetingSyncChanges()
        let tombstoneSnapshot = await transportStore.currentSnapshot()
        XCTAssertNil(deletedDetail)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(
            tombstoneSnapshot.replayCursors.first?.generation,
            tombstone.generation)
        XCTAssertTrue(tombstoneSnapshot.deferredReplays.isEmpty)
    }

    func testCompetingCorrectionFetchBlocksOutgoingAcrossRestartAndLateSave() async throws {
        let root = temporaryDirectory()
        let assetRoot = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: assetRoot)
        }
        let fixture = try await correctionConflictFixture(
            transportRoot: root,
            assetRoot: assetRoot)
        let now = Date(timeIntervalSince1970: 1_784_330_300)

        let result = try await fixture.coordinator.handleFetchedRecord(
            fixture.remoteRecord,
            at: now)

        XCTAssertEqual(
            result,
            .blockedCorrectionConflict(
                localGeneration: fixture.localOutgoingEnvelope.generation))
        let duplicateResult = try await fixture.coordinator.handleFetchedRecord(
            fixture.remoteRecord,
            at: now.addingTimeInterval(1))
        XCTAssertEqual(duplicateResult, .ignoredDuplicate)
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(snapshot.deferredReplays.map(\.blocksOutgoing), [true])
        XCTAssertEqual(snapshot.deferredReplays.count, 1)
        XCTAssertEqual(snapshot.attempts.map(\.phase), [.blocked])
        XCTAssertEqual(snapshot.attempts.map(\.lastFailure), [.serverConflict])
        let conflictMetadata = snapshot.recordMetadata
        let restagedRecordIDs = try await fixture.coordinator.stagePendingChanges(at: now)
        XCTAssertTrue(restagedRecordIDs.isEmpty)
        let blockedRecord = try await fixture.coordinator.encodedRecord(
            for: fixture.localOutgoingRecord.recordID,
            at: now)
        XCTAssertNil(blockedRecord)
        let retryCount = try await fixture.transportStore.retryPendingAttempts(at: now)
        XCTAssertEqual(
            retryCount,
            0,
            "an explicit transport retry must not bypass a correction decision")

        let shouldRemainPending = try await fixture.coordinator.handleSavedRecord(
            fixture.localOutgoingRecord)
        XCTAssertTrue(shouldRemainPending)
        let pendingAfterLateSave = try await fixture.destination
            .pendingMeetingSyncChange(for: fixture.meeting.id)
        XCTAssertEqual(
            pendingAfterLateSave?.generation,
            fixture.localOutgoingEnvelope.generation,
            "a late callback must not acknowledge a blocked replica")
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(
            snapshot.recordMetadata,
            conflictMetadata,
            "a late local callback must not replace the remote conflict system fields")

        let restarted = try CloudMeetingSyncStateStore(rootDirectory: root)
        snapshot = await restarted.currentSnapshot()
        XCTAssertEqual(snapshot.deferredReplays.map(\.blocksOutgoing), [true])
        XCTAssertEqual(snapshot.attempts.map(\.phase), [.blocked])
        let restartedEnvelope = try await restarted.deferredEnvelope(
            for: fixture.meeting.id)
        XCTAssertNotNil(restartedEnvelope)
        let restartedCoordinator = CloudMeetingSyncCoordinator(
            meetingStore: fixture.destination,
            transportStore: restarted,
            localDeviceID: localDeviceID)
        let duplicateAfterRestart = try await restartedCoordinator.handleFetchedRecord(
            fixture.remoteRecord,
            at: now.addingTimeInterval(2))
        XCTAssertEqual(duplicateAfterRestart, .ignoredDuplicate)
        let snapshotAfterRestart = await restarted.currentSnapshot()
        XCTAssertEqual(snapshotAfterRestart.deferredReplays.count, 1)
        XCTAssertEqual(snapshotAfterRestart.attempts.count, 1)
    }

    func testRestoringLocalCorrectionMergesDeferredReplicaAndReleasesSend() async throws {
        let root = temporaryDirectory()
        let assetRoot = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: assetRoot)
        }
        let fixture = try await correctionConflictFixture(
            transportRoot: root,
            assetRoot: assetRoot)
        let now = Date(timeIntervalSince1970: 1_784_330_300)
        _ = try await fixture.coordinator.handleFetchedRecord(
            fixture.remoteRecord,
            at: now)

        _ = try await fixture.destination.tombstoneTranscriptCorrection(
            fixture.localCorrection.id,
            meetingID: fixture.meeting.id,
            at: now.addingTimeInterval(1))
        let recordIDs = try await fixture.coordinator.stagePendingChanges(
            at: now.addingTimeInterval(2))

        XCTAssertEqual(recordIDs, [fixture.localOutgoingRecord.recordID])
        let history = try await fixture.destination.transcriptCorrectionHistory(
            for: fixture.meeting.id)
        XCTAssertEqual(Set(history.map(\.id)), Set([
            fixture.localCorrection.id,
            fixture.remoteCorrection.id,
        ]))
        XCTAssertNotNil(history.first(where: {
            $0.id == fixture.localCorrection.id
        })?.deletedAt)
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(snapshot.deferredReplays.map(\.blocksOutgoing), [false])
        XCTAssertEqual(snapshot.attempts.map(\.phase), [.ready])

        let candidate = try await fixture.coordinator.encodedRecord(
            for: fixture.localOutgoingRecord.recordID,
            at: now.addingTimeInterval(2))
        let mergedRecord = try XCTUnwrap(candidate).record
        let mergedEnvelope = try await fixture.transportStore.envelope(
            from: mergedRecord)
        guard case .upsert(let aggregate) = mergedEnvelope.mutation else {
            return XCTFail("resolved correction conflict must publish an aggregate")
        }
        XCTAssertEqual(
            Set(aggregate.transcriptCorrections.map(\.id)),
            Set([fixture.localCorrection.id, fixture.remoteCorrection.id]))

        try await fixture.coordinator.handleSavedRecord(mergedRecord)
        let pendingAfterSave = try await fixture.destination.pendingMeetingSyncChange(
            for: fixture.meeting.id)
        XCTAssertNil(pendingAfterSave)
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(snapshot.attempts.isEmpty)
        XCTAssertTrue(snapshot.deferredReplays.isEmpty)
    }

    func testFailureClassifierSeparatesRetryConflictAndTerminalPaths() {
        let transient = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.networkFailure.rawValue,
            userInfo: [CKErrorRetryAfterKey: 17.0])
        let conflict = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.serverRecordChanged.rawValue)
        let terminal = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.permissionFailure.rawValue)

        XCTAssertEqual(
            CloudSyncFailureClassifier.classify(transient),
            CloudSyncClassifiedFailure(category: .transient, retryAfter: 17))
        XCTAssertEqual(
            CloudSyncFailureClassifier.classify(conflict).category,
            .serverConflict)
        XCTAssertEqual(
            CloudSyncFailureClassifier.classify(terminal).category,
            .terminal)
    }

    func testExplicitInitialSeedQueuesExistingMeetingAndCompletesAfterDrain() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let meetingStore = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Existing before opt-in",
            startedAt: Date(timeIntervalSince1970: 1_784_330_000))
        try await meetingStore.save(meeting)
        for change in try await meetingStore.pendingMeetingSyncChanges() {
            try await meetingStore.acknowledgeMeetingSync(change)
        }
        let pendingBeforeOptIn = try await meetingStore.pendingMeetingSyncChanges()
        XCTAssertTrue(pendingBeforeOptIn.isEmpty)

        let transportStore = try await readyTransportStore(at: root)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID)
        let delegate = CloudMeetingSyncEngineDelegate(
            coordinator: coordinator,
            transportStore: transportStore)
        let now = Date(timeIntervalSince1970: 1_784_330_100)

        let requested = try await delegate.requestInitialSeed(at: now)
        let requestedSnapshot = await transportStore.currentSnapshot()
        XCTAssertTrue(requested)
        XCTAssertEqual(requestedSnapshot.initialSeedState, .requested)
        XCTAssertNil(requestedSnapshot.initialSeedCursorMeetingID)
        XCTAssertNil(requestedSnapshot.initialSeedPreparedAt)
        let preparation = try await coordinator.prepareInitialSeed(at: now)
        XCTAssertEqual(preparation, .prepared(processedCount: 1))
        let preparedSnapshot = await transportStore.currentSnapshot()
        XCTAssertEqual(preparedSnapshot.initialSeedCursorMeetingID, meeting.id)
        XCTAssertNotNil(preparedSnapshot.initialSeedPreparedAt)
        let stagedRecordIDs = try await coordinator.stagePendingChanges(at: now)
        let recordID = try XCTUnwrap(stagedRecordIDs.first)
        let encoded = try await coordinator.encodedRecord(for: recordID, at: now)
        let record = try XCTUnwrap(encoded).record
        try await coordinator.handleSavedRecord(record)

        let pendingAfterSend = try await meetingStore.pendingMeetingSyncChanges()
        let completeSnapshot = await transportStore.currentSnapshot()
        XCTAssertTrue(pendingAfterSend.isEmpty)
        XCTAssertEqual(completeSnapshot.initialSeedState, .complete)
    }

    func testServerTombstoneConflictSettlesWithoutRetryingDiscardedLocalWork() async throws {
        let root = temporaryDirectory()
        let assetRoot = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: assetRoot)
        }
        let meetingStore = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Local work loses to deletion",
            startedAt: Date(timeIntervalSince1970: 1_784_330_000))
        try await meetingStore.save(meeting)
        let transportStore = try await readyTransportStore(at: root)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID)
        let now = meeting.startedAt
        let stagedRecordIDs = try await coordinator.stagePendingChanges(at: now)
        let recordID = try XCTUnwrap(stagedRecordIDs.first)
        let encoded = try await coordinator.encodedRecord(for: recordID, at: now)
        let outgoing = try XCTUnwrap(encoded).record
        let outgoingEnvelope = try await transportStore.envelope(from: outgoing)
        let tombstone = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: remoteDeviceID,
            generation: outgoingEnvelope.generation + 1,
            changedAt: now.addingTimeInterval(1),
            mutation: .delete)
        let serverRecord = try CloudMeetingRecordCodec().encode(
            tombstone,
            existingRecord: outgoing,
            assetDirectory: assetRoot).record
        let conflict = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.serverRecordChanged.rawValue,
            userInfo: [CKRecordChangedErrorServerRecordKey: serverRecord])

        let resolution = try await coordinator.handleFailedRecord(
            outgoing,
            error: conflict,
            at: now)

        XCTAssertEqual(
            resolution,
            CloudSyncFailureResolution(category: .serverConflict, shouldRetry: false))
        let deletedDetail = try await meetingStore.detail(meeting.id)
        let pendingAfterConflict = try await meetingStore.pendingMeetingSyncChanges()
        let settledSnapshot = await transportStore.currentSnapshot()
        XCTAssertNil(deletedDetail)
        XCTAssertTrue(pendingAfterConflict.isEmpty)
        XCTAssertTrue(settledSnapshot.attempts.isEmpty)
    }

    private let localDeviceID = UUID(
        uuidString: "40000000-0000-0000-0000-000000000001")!
    private let remoteDeviceID = UUID(
        uuidString: "40000000-0000-0000-0000-000000000002")!

    private struct CorrectionConflictFixture {
        let meeting: Meeting
        let destination: MeetingStore
        let transportStore: CloudMeetingSyncStateStore
        let coordinator: CloudMeetingSyncCoordinator
        let localCorrection: TranscriptCorrectionEvent
        let remoteCorrection: TranscriptCorrectionEvent
        let localOutgoingRecord: CKRecord
        let localOutgoingEnvelope: MeetingSyncEnvelope
        let remoteRecord: CKRecord
    }

    private func correctionConflictFixture(
        transportRoot: URL,
        assetRoot: URL
    ) async throws -> CorrectionConflictFixture {
        let source = try MeetingStore.inMemory()
        let meeting = Meeting(
            title: "Correction replicas",
            startedAt: Date(timeIntervalSince1970: 1_784_330_000))
        let speaker = Speaker(
            meetingID: meeting.id,
            label: "S1",
            displayName: "Speaker")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "Original",
            language: "en",
            startTime: 1,
            endTime: 3,
            isFinal: true)
        try await source.save(meeting)
        try await source.save([speaker])
        try await source.save([segment])

        let codec = CloudMeetingRecordCodec()
        let firstEnvelope = try await newestEnvelope(
            in: source,
            sourceDeviceID: remoteDeviceID)
        let firstRecord = try codec.encode(
            firstEnvelope,
            assetDirectory: assetRoot).record
        let destination = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: transportRoot)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: destination,
            transportStore: transportStore,
            localDeviceID: localDeviceID)
        let initialResult = try await coordinator.handleFetchedRecord(firstRecord)
        XCTAssertEqual(initialResult, .applied(.applied))

        let localCorrection = TranscriptCorrectionEvent(
            id: UUID(uuidString: "40000000-0000-0000-0000-000000000101")!,
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [segment.id],
            kind: .replaceText(text: "Local", language: "en"),
            sourceDeviceID: localDeviceID,
            createdAt: Date(timeIntervalSince1970: 1_784_330_100))
        _ = try await destination.appendTranscriptCorrection(localCorrection)
        let recordIDs = try await coordinator.stagePendingChanges(
            at: localCorrection.createdAt)
        let recordID: CKRecord.ID = try XCTUnwrap(recordIDs.first)
        let localCandidate = try await coordinator.encodedRecord(
            for: recordID,
            at: localCorrection.createdAt)
        let localOutgoingRecord: CKRecord = try XCTUnwrap(localCandidate).record
        let localOutgoingEnvelope = try await transportStore.envelope(
            from: localOutgoingRecord)

        let remoteCorrection = TranscriptCorrectionEvent(
            id: UUID(uuidString: "40000000-0000-0000-0000-000000000102")!,
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [segment.id],
            kind: .replaceText(text: "Remote", language: "en"),
            sourceDeviceID: remoteDeviceID,
            createdAt: Date(timeIntervalSince1970: 1_784_330_200))
        _ = try await source.appendTranscriptCorrection(remoteCorrection)
        let remoteEnvelope = try await newestEnvelope(
            in: source,
            sourceDeviceID: remoteDeviceID)
        let remoteRecord = try codec.encode(
            remoteEnvelope,
            existingRecord: firstRecord,
            assetDirectory: assetRoot).record

        return CorrectionConflictFixture(
            meeting: meeting,
            destination: destination,
            transportStore: transportStore,
            coordinator: coordinator,
            localCorrection: localCorrection,
            remoteCorrection: remoteCorrection,
            localOutgoingRecord: localOutgoingRecord,
            localOutgoingEnvelope: localOutgoingEnvelope,
            remoteRecord: remoteRecord)
    }

    private func readyTransportStore(
        at root: URL
    ) async throws -> CloudMeetingSyncStateStore {
        let store = try CloudMeetingSyncStateStore(rootDirectory: root)
        let fingerprint = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: "icloud-user-a")
        try await store.updateAccount(status: .available, fingerprint: fingerprint)
        try await store.grantConsent(
            forAccountFingerprint: fingerprint,
            at: Date(timeIntervalSince1970: 1_784_330_000))
        return store
    }

    private func newestEnvelope(
        in store: MeetingStore,
        sourceDeviceID: UUID
    ) async throws -> MeetingSyncEnvelope {
        let pending = try await store.pendingMeetingSyncChanges()
        return try await store.meetingSyncEnvelope(
            for: XCTUnwrap(pending.first),
            sourceDeviceID: sourceDeviceID)
    }

    func testHandleSavedRecordPropagatesInjectedDateAndCodecExposesPayloadSHA256() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: root)
        let deviceID = UUID(uuidString: "30000000-0000-0000-0000-000000000051")!
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: store,
            transportStore: transportStore,
            localDeviceID: deviceID)
        let seedDate = Date(timeIntervalSince1970: 1_784_500_000)
        let meeting = Meeting(title: "Injected Date", startedAt: seedDate)
        try await store.save(meeting)

        _ = try await coordinator.requestInitialSeed(at: seedDate)
        _ = try await coordinator.prepareInitialSeed(at: seedDate)
        let recordIDs = try await coordinator.stagePendingChanges(at: seedDate)
        let firstRecordID = try XCTUnwrap(recordIDs.first)
        let rawEncoded = try await coordinator.encodedRecord(
            for: firstRecordID,
            at: seedDate)
        let encoded = try XCTUnwrap(rawEncoded)

        XCTAssertNotNil(CloudMeetingRecordCodec.payloadSHA256(of: encoded.record))
        let saveDate = Date(timeIntervalSince1970: 1_784_500_500)
        _ = try await coordinator.handleSavedRecord(encoded.record, at: saveDate)

        let snapshot = await transportStore.currentSnapshot()
        XCTAssertEqual(snapshot.initialSeedState, .complete)
        XCTAssertEqual(snapshot.initialSeedCompletedAt, saveDate)
    }

    func testServerConflictMatchesByRecordSHA256DigestWithoutReencodingMismatch() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: root)
        let deviceID = UUID(uuidString: "30000000-0000-0000-0000-000000000052")!
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: store,
            transportStore: transportStore,
            localDeviceID: deviceID)
        let now = Date(timeIntervalSince1970: 1_784_501_000)
        try await store.save(Meeting(title: "Digest Match", startedAt: now))
        let recordIDs = try await coordinator.stagePendingChanges(at: now)
        let firstRecordID = try XCTUnwrap(recordIDs.first)
        let rawEncoded = try await coordinator.encodedRecord(
            for: firstRecordID,
            at: now)
        let encoded = try XCTUnwrap(rawEncoded)
        let conflictError = CKError(
            .serverRecordChanged,
            userInfo: [CKRecordChangedErrorServerRecordKey: encoded.record])

        let resolution = try await coordinator.handleFailedRecord(
            encoded.record,
            error: conflictError,
            at: now.addingTimeInterval(30))
        XCTAssertEqual(resolution.category, .serverConflict)
        XCTAssertFalse(resolution.shouldRetry)
        let pendingAfter = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(pendingAfter.isEmpty)
    }

    func testFailureClassifierAssignsZoneRecoveryActions() {
        let unknown = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.unknownItem.rawValue,
            userInfo: [CKErrorRetryAfterKey: 12.0])
        let zoneNotFound = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.zoneNotFound.rawValue)
        let userDeleted = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.userDeletedZone.rawValue)

        XCTAssertEqual(
            CloudSyncFailureClassifier.classify(unknown),
            CloudSyncClassifiedFailure(
                category: .transient, retryAfter: 12, recovery: .forgetRecordAndRetry))
        XCTAssertEqual(
            CloudSyncFailureClassifier.classify(zoneNotFound),
            CloudSyncClassifiedFailure(
                category: .transient, retryAfter: nil, recovery: .forgetRecordAndRetry))
        XCTAssertEqual(
            CloudSyncFailureClassifier.classify(userDeleted),
            CloudSyncClassifiedFailure(
                category: .terminal, retryAfter: nil, recovery: .pauseForUserDeletedZone))
    }

    func testUnknownItemAndZoneNotFoundForgetMetadataAndRetryWithoutChangeTag() async throws {
        for code in [CKError.Code.unknownItem, .zoneNotFound] {
            let root = temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try MeetingStore.inMemory()
            let transportStore = try await readyTransportStore(at: root)
            let deviceID = UUID()
            let coordinator = CloudMeetingSyncCoordinator(
                meetingStore: store,
                transportStore: transportStore,
                localDeviceID: deviceID)
            let now = Date(timeIntervalSince1970: 1_784_502_000)
            let meeting = Meeting(title: "Retry \(code.rawValue)", startedAt: now)
            try await store.save(meeting)
            let stagedIDs = try await coordinator.stagePendingChanges(at: now)
            let recordID = try XCTUnwrap(stagedIDs.first)
            let encodedValue = try await coordinator.encodedRecord(for: recordID, at: now)
            let encoded = try XCTUnwrap(encodedValue)
            try await transportStore.rememberRecord(encoded.record)
            let beforeFailSnapshot = await transportStore.currentSnapshot()
            XCTAssertFalse(beforeFailSnapshot.recordMetadata.isEmpty)

            let resolution = try await coordinator.handleFailedRecord(
                encoded.record,
                error: CKError(code),
                at: now)
            XCTAssertEqual(resolution.category, .transient)
            XCTAssertTrue(resolution.shouldRetry)
            XCTAssertFalse(resolution.didPurgeZone)
            let snapshot = await transportStore.currentSnapshot()
            XCTAssertTrue(snapshot.recordMetadata.isEmpty)
            XCTAssertEqual(snapshot.attempts.first?.phase, .retryWaiting)
            let nextRetryAt = try XCTUnwrap(snapshot.attempts.first?.nextRetryAt)
            let nextEncodedValue = try await coordinator.encodedRecord(
                for: recordID,
                at: nextRetryAt)
            let nextEncoded = try XCTUnwrap(nextEncodedValue)
            XCTAssertNil(nextEncoded.record.recordChangeTag)
        }
    }

    func testUserDeletedZoneSaveFailureWithMalformedRecordStillPurgesTransport() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: root)
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: store,
            transportStore: transportStore,
            localDeviceID: UUID())
        let now = Date(timeIntervalSince1970: 1_784_503_500)
        let malformed = CKRecord(
            recordType: CloudMeetingRecordCodec.recordType,
            recordID: CloudMeetingRecordCodec.recordID(for: MeetingID(rawValue: UUID())))

        let resolution = try await coordinator.handleFailedRecord(
            malformed,
            error: CKError(.userDeletedZone),
            at: now)
        XCTAssertEqual(resolution.category, .terminal)
        XCTAssertFalse(resolution.shouldRetry)
        XCTAssertTrue(resolution.didPurgeZone)
        let snapshot = await transportStore.currentSnapshot()
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertEqual(snapshot.zonePurgedAt, now)
    }

    func testUserDeletedZoneSaveFailurePurgesTransportAndBlocksSilentReupload() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: root)
        let deviceID = UUID()
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: store,
            transportStore: transportStore,
            localDeviceID: deviceID)
        let now = Date(timeIntervalSince1970: 1_784_503_000)
        try await store.save(Meeting(title: "Purged save", startedAt: now))
        let stagedIDs = try await coordinator.stagePendingChanges(at: now)
        let recordID = try XCTUnwrap(stagedIDs.first)
        let encodedValue = try await coordinator.encodedRecord(for: recordID, at: now)
        let encoded = try XCTUnwrap(encodedValue)

        let resolution = try await coordinator.handleFailedRecord(
            encoded.record,
            error: CKError(.userDeletedZone),
            at: now)
        XCTAssertEqual(resolution.category, .terminal)
        XCTAssertFalse(resolution.shouldRetry)
        XCTAssertTrue(resolution.didPurgeZone)
        let snapshot = await transportStore.currentSnapshot()
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertNil(snapshot.engineStateData)
        XCTAssertEqual(snapshot.zonePurgedAt, now)
        XCTAssertNil(snapshot.pendingZoneReset)
        XCTAssertTrue(snapshot.attempts.isEmpty)
        let pendingAfterPurge = try await store.pendingMeetingSyncChanges()
        XCTAssertTrue(pendingAfterPurge.isEmpty)
    }

    func testZoneDisappearedPreservesConsentAndEngineStateAndClearsRemoteMetadata() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: root)
        let deviceID = UUID()
        let remoteDeviceID = UUID()
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: store,
            transportStore: transportStore,
            localDeviceID: deviceID)
        let now = Date(timeIntervalSince1970: 1_784_504_000)
        let seededState = Data("opaque-engine-state".utf8)
        try await transportStore.persistEngineStateData(seededState)
        var meeting = Meeting(title: "Zone vanished", startedAt: now)
        try await store.save(meeting)
        let stagedIDs = try await coordinator.stagePendingChanges(at: now)
        let recordID = try XCTUnwrap(stagedIDs.first)
        let encodedValue = try await coordinator.encodedRecord(for: recordID, at: now)
        let encoded = try XCTUnwrap(encodedValue)
        _ = try await coordinator.handleSavedRecord(encoded.record, at: now)

        // Stage a local edit and a blocking deferred replay so the attempt is fenced.
        meeting.title = "Local edit before vanish"
        try await store.save(meeting)
        _ = try await coordinator.stagePendingChanges(at: now.addingTimeInterval(2))
        let blockingEnvelope = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: remoteDeviceID,
            generation: 2,
            changedAt: now.addingTimeInterval(3),
            mutation: .delete)
        let blockingRecord = try CloudMeetingRecordCodec().encode(
            blockingEnvelope,
            assetDirectory: root).record
        try await transportStore.stageDeferredReplay(
            blockingEnvelope,
            from: blockingRecord,
            blocksOutgoing: true)
        let fencedSnapshot = await transportStore.currentSnapshot()
        XCTAssertEqual(fencedSnapshot.deferredReplays.count, 1)
        XCTAssertEqual(fencedSnapshot.attempts.first?.phase, .blocked)

        try await coordinator.handleZoneDisappeared(at: now.addingTimeInterval(10))

        let snapshot = await transportStore.currentSnapshot()
        XCTAssertNotNil(snapshot.consentedAccountFingerprint)
        XCTAssertEqual(snapshot.engineStateData, seededState)
        XCTAssertTrue(snapshot.recordMetadata.isEmpty)
        XCTAssertTrue(snapshot.replayCursors.isEmpty)
        XCTAssertTrue(snapshot.deferredReplays.isEmpty)
        XCTAssertEqual(snapshot.attempts.first?.phase, .ready)
        XCTAssertNil(snapshot.attempts.first?.lastFailure)
        XCTAssertNil(snapshot.pendingZoneReset)
        XCTAssertNil(snapshot.zonePurgedAt)
        let pending = try await store.pendingMeetingSyncChanges()
        XCTAssertEqual(pending.map(\.meetingID), [meeting.id])
    }

    func testRequeuedRowAcceptingNewerRemoteCopyDiscardsStaleOutgoingAttempt() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try MeetingStore.inMemory()
        let transportStore = try await readyTransportStore(at: root)
        let localDeviceID = UUID()
        let remoteDeviceID = UUID()
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: store,
            transportStore: transportStore,
            localDeviceID: localDeviceID)
        let now = Date(timeIntervalSince1970: 1_784_505_000)
        let meeting = Meeting(title: "Original", startedAt: now)
        try await store.save(meeting)
        let stagedIDs = try await coordinator.stagePendingChanges(at: now)
        let recordID = try XCTUnwrap(stagedIDs.first)
        let encodedValue = try await coordinator.encodedRecord(for: recordID, at: now)
        let encoded = try XCTUnwrap(encodedValue)
        _ = try await coordinator.handleSavedRecord(encoded.record, at: now)

        try await coordinator.handleZoneDisappeared(at: now.addingTimeInterval(10))
        _ = try await coordinator.stagePendingChanges(at: now.addingTimeInterval(11))
        let stagedSnapshot = await transportStore.currentSnapshot()
        XCTAssertEqual(stagedSnapshot.attempts.count, 1)
        let localChangedAt = try XCTUnwrap(stagedSnapshot.attempts.first?.changedAt)
        let newerAt = localChangedAt.addingTimeInterval(10)

        let remoteMeeting = Meeting(id: meeting.id, title: "Remote winner", startedAt: now)
        let remoteEnvelope = MeetingSyncEnvelope(
            meetingID: meeting.id,
            sourceDeviceID: remoteDeviceID,
            generation: 2,
            changedAt: newerAt,
            mutation: .upsert(MeetingSyncAggregate(
                meeting: MeetingSyncTimed(
                    value: remoteMeeting, createdAt: now, updatedAt: newerAt),
                speakers: [], segments: [], summaries: [], contextItems: [], companionCards: [])))
        let codec = CloudMeetingRecordCodec()
        let remoteRecord = try codec.encode(remoteEnvelope, assetDirectory: root).record
        let result = try await coordinator.handleFetchedRecord(
            remoteRecord, at: newerAt.addingTimeInterval(1))
        XCTAssertEqual(result, .applied(.applied))
        let afterFetchSnapshot = await transportStore.currentSnapshot()
        XCTAssertTrue(afterFetchSnapshot.attempts.isEmpty)
        let reloaded = try await store.detail(meeting.id)?.meeting
        XCTAssertEqual(reloaded?.title, "Remote winner")
    }

    func testLegacySnapshotWithoutZoneFieldsDecodesCleanly() throws {
        let legacyJSON = """
        {
          "accountStatus": "unknown",
          "attempts": [],
          "deferredReplays": [],
          "formatVersion": 1,
          "recordMetadata": [],
          "replayCursors": []
        }
        """
        let decoded = try CloudMeetingSyncStateStore.decoder().decode(
            CloudMeetingSyncSnapshot.self,
            from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.zonePurgedAt)
        XCTAssertNil(decoded.pendingZoneReset)
        XCTAssertFalse(decoded.awaitingZoneRecreation)
    }

    func testFetchFirstDriverStopsBeforeSendOnPurgeAndAllowsSendOnNonBlockingFailure() async throws {
        final class Trace: @unchecked Sendable {
            private let lock = NSLock()
            var events: [String] = []
            var canSendValue = true
            func record(_ event: String) {
                lock.lock(); events.append(event); lock.unlock()
            }
            func setCanSend(_ value: Bool) {
                lock.lock(); canSendValue = value; lock.unlock()
            }
            func canSend() -> Bool {
                lock.lock(); defer { lock.unlock() }; return canSendValue
            }
            func snapshot() -> [String] {
                lock.lock(); defer { lock.unlock() }; return events
            }
        }

        let purgedTrace = Trace()
        let purgedDriver = CloudKitMeetingSyncDriver(steps: CloudKitMeetingSyncDriverSteps(
            fetchChanges: {
                purgedTrace.record("fetch")
                purgedTrace.setCanSend(false)
            },
            preparePendingChanges: { purgedTrace.record("prepare"); return 1 },
            sendChanges: { purgedTrace.record("send") },
            canSend: { purgedTrace.canSend() },
            cancel: { purgedTrace.record("cancel") }))
        try await purgedDriver.synchronize()
        XCTAssertEqual(purgedTrace.snapshot(), ["fetch"])

        let okTrace = Trace()
        let okDriver = CloudKitMeetingSyncDriver(steps: CloudKitMeetingSyncDriverSteps(
            fetchChanges: { okTrace.record("fetch") },
            preparePendingChanges: {
                okTrace.record("prepare")
                return okTrace.snapshot().filter { $0 == "prepare" }.count == 1 ? 1 : 0
            },
            sendChanges: { okTrace.record("send") },
            canSend: { true },
            cancel: { okTrace.record("cancel") }))
        try await okDriver.synchronize()
        XCTAssertEqual(okTrace.snapshot(), ["fetch", "prepare", "send", "prepare"])
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cloud-coordinator-tests")
            .appendingPathComponent(UUID().uuidString)
    }
}
