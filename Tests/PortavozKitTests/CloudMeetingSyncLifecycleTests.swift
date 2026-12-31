import CloudKit
import Foundation
import GRDB
@testable import IntegrationsKit
import PortavozCore
@testable import StorageKit
import XCTest

final class CloudMeetingSyncLifecycleTests: XCTestCase {
    func testLocalOnlyLaunchNeverTouchesPlatform() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }

        let status = await fixture.lifecycle.resumeIfConsented()
        let accountRequests = await fixture.platform.accountRequestCount()
        let driverRequests = await fixture.platform.driverRequestCount()

        XCTAssertEqual(status.phase, .localOnly)
        XCTAssertFalse(status.isEnabled)
        XCTAssertEqual(accountRequests, 0)
        XCTAssertEqual(driverRequests, 0)
    }

    func testExplicitEnableBindsConsentAndSynchronizesWithoutSeeding() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }

        let status = await fixture.lifecycle.enable()
        let snapshot = await fixture.transportStore.currentSnapshot()
        let accountRequests = await fixture.platform.accountRequestCount()
        let driverRequests = await fixture.platform.driverRequestCount()
        let synchronizations = await fixture.driver.synchronizeCount()

        XCTAssertEqual(status.phase, .synchronized)
        XCTAssertTrue(status.isEnabled)
        XCTAssertEqual(status.initialSeedState, .notRequested)
        XCTAssertEqual(snapshot.consentedAccountFingerprint, accountA)
        XCTAssertEqual(accountRequests, 1)
        XCTAssertEqual(driverRequests, 1)
        XCTAssertEqual(synchronizations, 1)
    }

    func testExistingLibrarySeedRemainsASeparateExplicitAction() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let meeting = Meeting(
            title: "Existing local meeting",
            startedAt: Date(timeIntervalSince1970: 1_784_340_000))
        try await fixture.meetingStore.save(meeting)
        for change in try await fixture.meetingStore.pendingMeetingSyncChanges() {
            try await fixture.meetingStore.acknowledgeMeetingSync(change)
        }

        let enabled = await fixture.lifecycle.enable()
        XCTAssertEqual(enabled.phase, .synchronized)
        XCTAssertEqual(enabled.initialSeedState, .notRequested)
        XCTAssertEqual(enabled.progress.pendingLocalChanges, 0)

        let seeded = await fixture.lifecycle.includeExistingLibrary(
            at: Date(timeIntervalSince1970: 1_784_340_100))
        XCTAssertEqual(seeded.phase, .pending)
        XCTAssertEqual(seeded.initialSeedState, .requested)
        XCTAssertEqual(seeded.progress.pendingLocalChanges, 1)
    }

    func testExistingLibrarySeedPausesBeforeStorageAndResumesFromCaptureSignal() async throws {
        let gate = TestDurableMaintenanceGate(
            admission: .pause,
            checkpoint: .pause)
        let fixture = try makeFixture(
            initialSeedBatchSize: 1,
            maintenanceGate: gate.gate)
        defer { fixture.cleanup() }
        let meeting = Meeting(
            title: "Existing local meeting",
            startedAt: Date(timeIntervalSince1970: 1_784_340_000))
        try await fixture.meetingStore.save(meeting)
        for change in try await fixture.meetingStore.pendingMeetingSyncChanges() {
            try await fixture.meetingStore.acknowledgeMeetingSync(change)
        }

        _ = await fixture.lifecycle.enable()
        let paused = await fixture.lifecycle.includeExistingLibrary(
            at: Date(timeIntervalSince1970: 1_784_340_100))
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(paused.phase, .pending)
        XCTAssertEqual(paused.initialSeedState, .requested)
        XCTAssertEqual(paused.progress.pendingLocalChanges, 0)
        XCTAssertNil(snapshot.initialSeedCursorMeetingID)
        XCTAssertNil(snapshot.initialSeedPreparedAt)
        let pausedSynchronizations = await fixture.driver.synchronizeCount()
        XCTAssertEqual(pausedSynchronizations, 1)

        gate.admission = .proceed
        gate.checkpoint = .proceed
        let resumed = await fixture.lifecycle.synchronizeNow()
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(resumed.phase, .pending)
        XCTAssertEqual(resumed.progress.pendingLocalChanges, 1)
        XCTAssertEqual(snapshot.initialSeedCursorMeetingID, meeting.id)
        XCTAssertNotNil(snapshot.initialSeedPreparedAt)
        let resumedSynchronizations = await fixture.driver.synchronizeCount()
        XCTAssertEqual(resumedSynchronizations, 2)
    }

    func testExistingLibrarySeedYieldsAfterOneCommittedBatch() async throws {
        let gate = TestDurableMaintenanceGate(
            admission: .proceed,
            checkpoint: .pause)
        let fixture = try makeFixture(
            initialSeedBatchSize: 1,
            maintenanceGate: gate.gate)
        defer { fixture.cleanup() }
        let meetings = [
            Meeting(title: "First existing meeting", startedAt: Date()),
            Meeting(title: "Second existing meeting", startedAt: Date()),
        ]
        for meeting in meetings {
            try await fixture.meetingStore.save(meeting)
        }
        for change in try await fixture.meetingStore.pendingMeetingSyncChanges() {
            try await fixture.meetingStore.acknowledgeMeetingSync(change)
        }

        _ = await fixture.lifecycle.enable()
        let paused = await fixture.lifecycle.includeExistingLibrary()
        var snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(paused.progress.pendingLocalChanges, 1)
        XCTAssertNotNil(snapshot.initialSeedCursorMeetingID)
        XCTAssertNil(snapshot.initialSeedPreparedAt)

        gate.checkpoint = .proceed
        let resumed = await fixture.lifecycle.synchronizeNow()
        snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(resumed.progress.pendingLocalChanges, 2)
        XCTAssertNotNil(snapshot.initialSeedPreparedAt)
    }

    func testSignedOutAccountPausesAndPreservesConsentForResume() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        _ = await fixture.lifecycle.enable()
        await fixture.platform.setIdentity(
            CloudMeetingSyncAccountIdentity(status: .signedOut, fingerprint: nil))

        let status = await fixture.lifecycle.accountDidChange()
        let snapshot = await fixture.transportStore.currentSnapshot()
        let cancellations = await fixture.driver.cancelCount()

        XCTAssertEqual(status.phase, .paused)
        XCTAssertTrue(status.isEnabled)
        XCTAssertEqual(snapshot.consentedAccountFingerprint, accountA)
        XCTAssertEqual(cancellations, 1)
    }

    func testAccountSwitchClearsConsentAndRequiresAnotherExplicitEnable() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        _ = await fixture.lifecycle.enable()
        await fixture.platform.setIdentity(
            CloudMeetingSyncAccountIdentity(status: .available, fingerprint: accountB))

        let status = await fixture.lifecycle.accountDidChange()
        let snapshot = await fixture.transportStore.currentSnapshot()
        let cancellations = await fixture.driver.cancelCount()

        XCTAssertEqual(status.phase, .localOnly)
        XCTAssertFalse(status.isEnabled)
        XCTAssertEqual(snapshot.accountScopeFingerprint, accountB)
        XCTAssertNil(snapshot.consentedAccountFingerprint)
        XCTAssertEqual(cancellations, 1)
    }

    func testPausePreservesQueueWhileRemoveThisDeviceClearsOnlyTransport() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let localMeeting = Meeting(
            title: "Must remain on this Mac",
            startedAt: Date(timeIntervalSince1970: 1_784_339_900))
        try await fixture.meetingStore.save(localMeeting)
        _ = await fixture.lifecycle.enable()
        let envelope = deletionEnvelope()
        _ = try await fixture.transportStore.stage(
            envelope,
            at: Date(timeIntervalSince1970: 1_784_340_000))
        let enabledExposure = await fixture.lifecycle.exposure()

        let paused = await fixture.lifecycle.pause()
        let pausedSnapshot = await fixture.transportStore.currentSnapshot()
        let pausedExposure = await fixture.lifecycle.exposure()
        XCTAssertEqual(enabledExposure, .everyMeeting)
        XCTAssertEqual(pausedExposure, .meetings([envelope.meetingID]))
        XCTAssertEqual(paused.phase, .localOnly)
        XCTAssertEqual(pausedSnapshot.attempts.map(\.meetingID), [envelope.meetingID])

        _ = await fixture.lifecycle.enable()
        let removed = await fixture.lifecycle.removeThisDevice()
        let removedSnapshot = await fixture.transportStore.currentSnapshot()
        let meetings = try await fixture.meetingStore.meetings()
        XCTAssertEqual(removed.phase, .localOnly)
        XCTAssertTrue(removedSnapshot.attempts.isEmpty)
        XCTAssertTrue(removedSnapshot.deferredReplays.isEmpty)
        XCTAssertNil(removedSnapshot.accountScopeFingerprint)
        XCTAssertEqual(meetings.map(\.id), [localMeeting.id])
    }

    func testExplicitRetryReadmitsBlockedExactAttempt() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        _ = await fixture.lifecycle.enable()
        let envelope = deletionEnvelope()
        let now = Date(timeIntervalSince1970: 1_784_340_000)
        _ = try await fixture.transportStore.stage(envelope, at: now)
        try await fixture.transportStore.markFailure(
            for: envelope,
            category: .terminal,
            serverRetryAfter: nil,
            at: now)

        let failed = await fixture.lifecycle.currentStatus()
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertEqual(failed.progress.failedTransfers, 1)

        let retried = await fixture.lifecycle.retryNow(at: now.addingTimeInterval(1))
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(retried.phase, .pending)
        XCTAssertEqual(snapshot.attempts.first?.phase, .ready)
        XCTAssertEqual(snapshot.attempts.first?.generation, envelope.generation)
    }

    func testCapabilityFailureIsTypedAndNeverConstructsTransport() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        await fixture.platform.setAccountError(.capabilityUnavailable)

        let status = await fixture.lifecycle.enable()
        let driverRequests = await fixture.platform.driverRequestCount()

        XCTAssertEqual(status.phase, .failed)
        XCTAssertEqual(status.failure, .capabilityUnavailable)
        XCTAssertEqual(driverRequests, 0)
    }

    func testAvailableAccountWithoutIdentityFailsClosed() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        await fixture.platform.setIdentity(
            CloudMeetingSyncAccountIdentity(status: .available, fingerprint: nil))

        let status = await fixture.lifecycle.enable()
        let driverRequests = await fixture.platform.driverRequestCount()

        XCTAssertEqual(status.phase, .failed)
        XCTAssertEqual(status.failure, .accountIdentityUnavailable)
        XCTAssertEqual(driverRequests, 0)
    }

    func testSyncJournalObservationTracksPendingAndAcknowledgedGenerations() async throws {
        let store = try MeetingStore.inMemory()
        var iterator = store.observeMeetingSyncJournalStatus().makeAsyncIterator()
        let initial = try await iterator.next()
        XCTAssertEqual(initial?.pendingCount, 0)

        let meeting = Meeting(
            title: "Observed journal",
            startedAt: Date(timeIntervalSince1970: 1_784_340_000))
        try await store.save(meeting)
        let pending = try await iterator.next()
        XCTAssertEqual(pending?.pendingCount, 1)

        let changes = try await store.pendingMeetingSyncChanges()
        let change = try XCTUnwrap(changes.first)
        try await store.acknowledgeMeetingSync(change)
        let acknowledged = try await iterator.next()
        XCTAssertEqual(acknowledged?.pendingCount, 0)
    }

    private var accountA: String {
        CloudMeetingSyncStateStore.accountFingerprint(forCloudRecordName: "icloud-user-a")
    }

    private var accountB: String {
        CloudMeetingSyncStateStore.accountFingerprint(forCloudRecordName: "icloud-user-b")
    }

    private func makeFixture(
        initialSeedBatchSize: Int = 100,
        maintenanceGate: DurableMaintenanceGate = .unrestricted
    ) throws -> LifecycleFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cloud-lifecycle-tests")
            .appendingPathComponent(UUID().uuidString)
        let meetingStore = try MeetingStore.inMemory()
        let transportStore = try CloudMeetingSyncStateStore(rootDirectory: root)
        let driver = TestCloudMeetingSyncDriver()
        let platform = TestCloudMeetingSyncPlatform(
            identity: CloudMeetingSyncAccountIdentity(
                status: .available,
                fingerprint: accountA),
            driver: driver)
        let lifecycle = CloudMeetingSyncLifecycle(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: UUID(
                uuidString: "50000000-0000-0000-0000-000000000001")!,
            platform: platform,
            initialSeedBatchSize: initialSeedBatchSize,
            maintenanceGate: maintenanceGate)
        return LifecycleFixture(
            root: root,
            meetingStore: meetingStore,
            transportStore: transportStore,
            driver: driver,
            platform: platform,
            lifecycle: lifecycle)
    }

    private func deletionEnvelope() -> MeetingSyncEnvelope {
        return MeetingSyncEnvelope(
            meetingID: MeetingID(rawValue: UUID(
                uuidString: "50000000-0000-0000-0000-000000000099")!),
            sourceDeviceID: UUID(
                uuidString: "50000000-0000-0000-0000-000000000001")!,
            generation: 3,
            changedAt: Date(timeIntervalSince1970: 1_784_340_000),
            mutation: .delete)
    }

    func testCurrentStatusSurfacesBlockingCorrectionConflictCountAndFailedPhase() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let now = Date(timeIntervalSince1970: 1_784_350_000)
        try await fixture.transportStore.updateAccount(status: .available, fingerprint: accountA)
        try await fixture.transportStore.grantConsent(forAccountFingerprint: accountA, at: now)

        let remoteEnvelope = MeetingSyncEnvelope(
            meetingID: MeetingID(rawValue: UUID(
                uuidString: "50000000-0000-0000-0000-000000000077")!),
            sourceDeviceID: UUID(
                uuidString: "50000000-0000-0000-0000-000000000002")!,
            generation: 2,
            changedAt: now,
            mutation: .delete)
        let codec = CloudMeetingRecordCodec()
        let record = try codec.encode(remoteEnvelope, assetDirectory: fixture.root).record
        try await fixture.transportStore.stageDeferredReplay(
            remoteEnvelope,
            from: record,
            blocksOutgoing: true)

        let status = await fixture.lifecycle.currentStatus()
        XCTAssertEqual(status.progress.conflictCount, 1)
        XCTAssertEqual(status.phase, .failed)
        XCTAssertFalse(status.canRetry, "retrying cannot clear a transcript-edit conflict")
    }

    func testRetryStaysAvailableWhenAConflictCoexistsWithARealFailure() {
        func status(
            _ phase: CloudMeetingSyncPhase,
            failed: Int = 0,
            failure: CloudMeetingSyncLifecycleFailure? = nil
        ) -> CloudMeetingSyncStatus {
            CloudMeetingSyncStatus(
                phase: phase, accountStatus: .available, isEnabled: true,
                initialSeedState: .complete,
                progress: CloudMeetingSyncProgress(
                    pendingLocalChanges: 0, queuedTransfers: 0, retryingTransfers: 0,
                    failedTransfers: failed, conflictCount: 1),
                nextRetryAt: nil, failure: failure)
        }
        XCTAssertFalse(status(.failed).canRetry)
        XCTAssertTrue(status(.failed, failed: 1).canRetry)
        XCTAssertTrue(status(.failed, failure: .synchronizationFailed).canRetry)
        XCTAssertTrue(status(.retrying).canRetry)
        XCTAssertFalse(status(.synchronized).canRetry)
    }

    func testPurgedZoneReportsPausedWithZoneWasPurgedAndClearsOnEnableOrAccountSwitch() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let userB = CloudMeetingSyncAccountIdentity(
            status: .available,
            fingerprint: CloudMeetingSyncStateStore.accountFingerprint(forCloudRecordName: "user-b"))

        _ = await fixture.lifecycle.enable()
        try await fixture.transportStore.handleZonePurged(at: Date(timeIntervalSince1970: 1_784_600_000))
        let purgedStatus = await fixture.lifecycle.currentStatus()
        XCTAssertEqual(purgedStatus.phase, .paused)
        XCTAssertFalse(purgedStatus.isEnabled)
        XCTAssertTrue(purgedStatus.zoneWasPurged)

        // Account switch clears zonePurgedAt while keeping un-replayed pendingZoneReset.
        try await fixture.transportStore.updateAccount(
            status: .available,
            fingerprint: userB.fingerprint)
        let afterSwitch = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(afterSwitch.zonePurgedAt)
        XCTAssertEqual(afterSwitch.pendingZoneReset, .purged)
        XCTAssertFalse(afterSwitch.awaitingZoneRecreation)

        // Purge again and verify enable replays pendingZoneReset, clears zonePurgedAt,
        // and sets awaitingZoneRecreation.
        await fixture.platform.setIdentity(userB)
        _ = await fixture.lifecycle.enable()
        try await fixture.transportStore.handleZonePurged(at: Date(timeIntervalSince1970: 1_784_600_100))
        let reenabled = await fixture.lifecycle.enable()
        XCTAssertTrue(reenabled.isEnabled)
        XCTAssertFalse(reenabled.zoneWasPurged)
        let reenabledSnapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertTrue(reenabledSnapshot.awaitingZoneRecreation)
        XCTAssertNil(reenabledSnapshot.pendingZoneReset)
    }

    func testPendingZoneResetReplaysBeforeResumeAndEnableAndFailsClosedOnJournalError() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }

        let meeting = Meeting(title: "Pending replay", startedAt: Date())
        try await fixture.meetingStore.save(meeting)
        _ = await fixture.lifecycle.enable()
        try await fixture.transportStore.handleZonePurged(at: Date(timeIntervalSince1970: 1_784_601_000))
        let afterPurgeSnapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(afterPurgeSnapshot.pendingZoneReset, .purged)

        // Simulate a StorageKit write failure during replay.
        try await fixture.meetingStore.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_sync_reset BEFORE UPDATE ON meetingSyncState
                BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                """)
        }
        let blockedEnable = await fixture.lifecycle.enable()
        XCTAssertEqual(blockedEnable.failure, .journalUnavailable)
        XCTAssertFalse(blockedEnable.isEnabled)
        let stillPendingSnapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertEqual(stillPendingSnapshot.pendingZoneReset, .purged)

        // Drop trigger and confirm resumeIfConsented replays even with nil consent.
        try await fixture.meetingStore.database.write { db in
            try db.execute(sql: "DROP TRIGGER fail_sync_reset")
        }
        let resumed = await fixture.lifecycle.resumeIfConsented()
        XCTAssertEqual(resumed.phase, .paused)
        XCTAssertTrue(resumed.zoneWasPurged)
        let afterResumeSnapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(afterResumeSnapshot.pendingZoneReset)
        let remainingPending = try await fixture.meetingStore.pendingMeetingSyncChanges()
        XCTAssertTrue(remainingPending.isEmpty)
    }

    func testPerformSyncDropsDriverWhenTransportBecomesNotReadyEvenIfSynchronizeThrows() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let transportStore = fixture.transportStore
        await fixture.driver.setOnSynchronize {
            try? await transportStore.handleZonePurged(at: Date())
            throw CloudMeetingSyncPlatformError.synchronizationFailed
        }

        let status = await fixture.lifecycle.enable()
        XCTAssertEqual(status.failure, .synchronizationFailed)
        let cancels = await fixture.driver.cancelCount()
        XCTAssertEqual(cancels, 1)
    }

    func testIncludeExistingLibraryReplaysPendingZoneResetAndFailsClosedOnJournalError() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_784_602_000)
        let meeting = Meeting(title: "Clean before delete", startedAt: now)
        try await fixture.meetingStore.save(meeting)
        if let change = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id) {
            try await fixture.meetingStore.acknowledgeMeetingSync(change)
        }
        _ = await fixture.lifecycle.enable()
        try await fixture.transportStore.handleZoneDisappeared(at: now.addingTimeInterval(5))
        try await fixture.meetingStore.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_sync_reset BEFORE UPDATE ON meetingSyncState
                BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                """)
        }

        let status = await fixture.lifecycle.includeExistingLibrary(at: now.addingTimeInterval(10))
        XCTAssertEqual(status.failure, .journalUnavailable)
        let snapshot = await fixture.transportStore.currentSnapshot()
        XCTAssertNil(snapshot.initialSeedRequestedAt)
        XCTAssertEqual(snapshot.pendingZoneReset, .deleted)
    }

    func testCurrentStatusDoesNotSetZoneWasPurgedAlongsideSynchronizationFailed() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_784_603_000)
        let meeting = Meeting(title: "Partial purge failure", startedAt: now)
        try await fixture.meetingStore.save(meeting)
        try await fixture.meetingStore.database.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_sync_reset BEFORE UPDATE ON meetingSyncState
                BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                """)
        }
        let platform = fixture.platform
        await fixture.driver.setOnSynchronize {
            guard let delegate = await platform.capturedDelegate() else { return }
            await delegate.handleFetchedDatabaseDeletions(
                [CloudSyncZoneDeletion(zoneID: CloudMeetingRecordCodec.zoneID, reason: .purged)],
                clearPendingChanges: {})
        }

        let status = await fixture.lifecycle.enable()
        XCTAssertEqual(status.phase, .failed)
        XCTAssertEqual(status.failure, .synchronizationFailed)
        XCTAssertFalse(status.zoneWasPurged)
    }

    func testRemoveThisDeviceReplaysPendingZoneResetWhenReachableAndStillSucceedsIfStoreFails() async throws {
        // Reachable StorageKit converges hasCloudCopy and acknowledgedGeneration before wiping transport state.
        do {
            let fixture = try makeFixture()
            defer { fixture.cleanup() }
            let now = Date(timeIntervalSince1970: 1_784_604_000)
            let meeting = Meeting(title: "Pending purge before remove", startedAt: now)
            try await fixture.meetingStore.save(meeting)
            if let change = try await fixture.meetingStore.pendingMeetingSyncChange(for: meeting.id) {
                try await fixture.meetingStore.acknowledgeMeetingSync(change)
            }
            _ = await fixture.lifecycle.enable()
            try await fixture.transportStore.handleZonePurged(at: now.addingTimeInterval(5))

            let status = await fixture.lifecycle.removeThisDevice()
            XCTAssertEqual(status.phase, .localOnly)
            XCTAssertFalse(status.isEnabled)
            let pending = try await fixture.meetingStore.pendingMeetingSyncChanges()
            XCTAssertTrue(pending.isEmpty)
            try await fixture.meetingStore.database.read { db in
                let row = try XCTUnwrap(Row.fetchOne(
                    db,
                    sql: "SELECT hasCloudCopy, localGeneration, acknowledgedGeneration FROM meetingSyncState WHERE meetingID = ?",
                    arguments: [meeting.id.rawValue.uuidString]))
                XCTAssertEqual(row["hasCloudCopy"] as Int, 0)
                XCTAssertEqual(row["acknowledgedGeneration"] as Int, row["localGeneration"] as Int)
            }
        }

        // Unwritable StorageKit still lets removeThisDevice wipe transport state as an escape hatch.
        do {
            let fixture = try makeFixture()
            defer { fixture.cleanup() }
            let now = Date(timeIntervalSince1970: 1_784_604_500)
            let meeting = Meeting(title: "Unwritable before remove", startedAt: now)
            try await fixture.meetingStore.save(meeting)
            _ = await fixture.lifecycle.enable()
            try await fixture.transportStore.handleZonePurged(at: now.addingTimeInterval(5))
            try await fixture.meetingStore.database.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER fail_sync_reset BEFORE UPDATE ON meetingSyncState
                    BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                    """)
            }

            let status = await fixture.lifecycle.removeThisDevice()
            XCTAssertEqual(status.phase, .localOnly)
            XCTAssertFalse(status.isEnabled)
            XCTAssertNil(status.failure)
            let snapshot = await fixture.transportStore.currentSnapshot()
            XCTAssertNil(snapshot.pendingZoneReset)
            XCTAssertNil(snapshot.consentedAccountFingerprint)
        }
    }
}

private final class TestDurableMaintenanceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var storedAdmission: DurableMaintenanceDisposition
    private var storedCheckpoint: DurableMaintenanceDisposition

    init(
        admission: DurableMaintenanceDisposition,
        checkpoint: DurableMaintenanceDisposition
    ) {
        storedAdmission = admission
        storedCheckpoint = checkpoint
    }

    var admission: DurableMaintenanceDisposition {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedAdmission
        }
        set {
            lock.lock()
            storedAdmission = newValue
            lock.unlock()
        }
    }

    var checkpoint: DurableMaintenanceDisposition {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedCheckpoint
        }
        set {
            lock.lock()
            storedCheckpoint = newValue
            lock.unlock()
        }
    }

    var gate: DurableMaintenanceGate {
        DurableMaintenanceGate { [weak self] _, phase in
            guard let self else { return .pause }
            return switch phase {
            case .admission: self.admission
            case .checkpoint: self.checkpoint
            }
        }
    }
}

private struct LifecycleFixture {
    let root: URL
    let meetingStore: MeetingStore
    let transportStore: CloudMeetingSyncStateStore
    let driver: TestCloudMeetingSyncDriver
    let platform: TestCloudMeetingSyncPlatform
    let lifecycle: CloudMeetingSyncLifecycle

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

private actor TestCloudMeetingSyncDriver: CloudMeetingSyncEngineDriving {
    private var synchronizations = 0
    private var cancellations = 0
    private var onSynchronize: (@Sendable () async throws -> Void)?

    func setOnSynchronize(_ handler: (@Sendable () async throws -> Void)?) {
        onSynchronize = handler
    }

    func synchronize() async throws {
        synchronizations += 1
        if let onSynchronize {
            try await onSynchronize()
        }
    }

    func cancel() async {
        cancellations += 1
    }

    func synchronizeCount() -> Int { synchronizations }
    func cancelCount() -> Int { cancellations }
}

private actor TestCloudMeetingSyncPlatform: CloudMeetingSyncPlatform {
    private var identity: CloudMeetingSyncAccountIdentity
    private let driver: TestCloudMeetingSyncDriver
    private var accountError: CloudMeetingSyncPlatformError?
    private var accountRequests = 0
    private var driverRequests = 0
    private var lastDelegate: CloudMeetingSyncEngineDelegate?

    init(
        identity: CloudMeetingSyncAccountIdentity,
        driver: TestCloudMeetingSyncDriver
    ) {
        self.identity = identity
        self.driver = driver
    }

    func accountIdentity() async throws -> CloudMeetingSyncAccountIdentity {
        accountRequests += 1
        if let accountError { throw accountError }
        return identity
    }

    func makeDriver(
        delegate: CloudMeetingSyncEngineDelegate
    ) async throws -> any CloudMeetingSyncEngineDriving {
        lastDelegate = delegate
        driverRequests += 1
        return driver
    }

    func capturedDelegate() -> CloudMeetingSyncEngineDelegate? {
        lastDelegate
    }

    func setIdentity(_ identity: CloudMeetingSyncAccountIdentity) {
        self.identity = identity
    }

    func setAccountError(_ error: CloudMeetingSyncPlatformError?) {
        accountError = error
    }

    func accountRequestCount() -> Int { accountRequests }
    func driverRequestCount() -> Int { driverRequests }
}
