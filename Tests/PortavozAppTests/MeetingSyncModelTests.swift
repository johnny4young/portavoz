import Foundation
import IntegrationsKit
import PortavozCore
import StorageKit
@testable import portavoz_app
import XCTest
@testable import PortavozTestSupport

@MainActor
final class MeetingSyncModelTests: XCTestCase {
    func testLocalOnlyStartDoesNotArmObserversOrPush() async {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client)

        await model.start()

        XCTAssertEqual(model.status.phase, .localOnly)
        XCTAssertEqual(client.resumeCount, 1)
        XCTAssertEqual(client.journalObservationCount, 0)
        XCTAssertEqual(client.accountObservationCount, 0)
        XCTAssertTrue(client.remoteNotificationValues.isEmpty)
    }

    func testEnableArmsContentFreeWakeupsAfterConsent() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client)
        await model.start()

        await model.send(.enable)
        try await waitUntil { client.journalObservationCount == 1 }

        XCTAssertEqual(model.status.phase, .synchronized)
        XCTAssertEqual(client.enableCount, 1)
        XCTAssertEqual(client.accountObservationCount, 1)
        XCTAssertEqual(client.remoteNotificationValues, [true])
    }

    func testJournalBurstDebouncesToOneManualCycle() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(
            client: client,
            journalDebounce: .milliseconds(20))
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.journalContinuation != nil }

        client.yieldJournal() // Initial observation is deliberately ignored.
        client.yieldJournal()
        client.yieldJournal()
        try await waitUntil { client.synchronizeCount == 1 }

        XCTAssertEqual(client.synchronizeCount, 1)
    }

    func testAccountChangeUsesLifecycleAndDisarmsAfterConsentIsCleared() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.accountContinuation != nil }
        client.accountChangeResult = .localOnly

        client.yieldAccountChange()
        try await waitUntil { client.accountChangeCount == 1 }

        XCTAssertEqual(model.status.phase, .localOnly)
        XCTAssertEqual(client.remoteNotificationValues, [true, false])
    }

    func testSyncIsProWhenEnabledAndWhenLeftOnFromBefore() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client)
        let gate = RecordingProAccessGate()
        gate.allows = false
        model.proAccess = gate
        await model.start()

        await model.send(.enable)
        XCTAssertEqual(client.enableCount, 0)
        XCTAssertEqual(gate.requests, [.init(feature: .crossMacSync, meetingID: nil, spends: false)])

        gate.allows = true
        await model.send(.enable)
        try await waitUntil { model.status.isEnabled }
        gate.allows = false
        await model.enforcePro()
        XCTAssertEqual(client.pauseCount, 1)
        XCTAssertEqual(gate.requests.last?.spends, false, "a background check never spends taste")

        gate.allows = true
        await model.send(.enable)
        try await waitUntil { model.status.isEnabled }
        let settledByEnabling = gate.settledSurfaces.count
        gate.grantEndedSurfaces = [.iCloudSync]
        client.pauseFails = true
        await model.enforcePro()
        XCTAssertTrue(model.status.isEnabled)
        XCTAssertEqual(gate.settledSurfaces.count, settledByEnabling, "a pause that did not take is retried")
        client.pauseFails = false
        await model.enforcePro()
        XCTAssertFalse(model.status.isEnabled, "the early-user grant's end pauses it")
        XCTAssertEqual(gate.settledSurfaces.count, settledByEnabling + 1)
    }

    func testEnableDoesNotSpendTasteWhenCloudKitUnavailableAndRollsBackOnSlotRace() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client)
        let gate = RecordingProAccessGate()
        gate.allows = true
        model.proAccess = gate
        await model.start()

        // Unavailable iCloud account: client.enable() returns isEnabled == false; must not spend taste.
        client.enableResult = CloudMeetingSyncStatus(
            phase: .localOnly,
            accountStatus: .signedOut,
            isEnabled: false,
            initialSeedState: .notRequested,
            progress: CloudMeetingSyncProgress(
                pendingLocalChanges: 0,
                queuedTransfers: 0,
                retryingTransfers: 0,
                failedTransfers: 0),
            nextRetryAt: nil,
            failure: nil)
        await model.send(.enable)
        XCTAssertEqual(client.enableCount, 1)
        XCTAssertFalse(model.status.isEnabled)
        XCTAssertEqual(gate.requests, [.init(feature: .crossMacSync, meetingID: nil, spends: false)])

        // Concurrent race: pre-check allows, another surface exhausts the last slot while enable() awaits.
        client.enableResult = .readyForTests
        client.suspendEnable = true
        let enableTask = Task { await model.send(.enable) }
        try await waitUntil { client.enableContinuation != nil }
        gate.allows = false
        client.resumeEnable()
        await enableTask.value

        XCTAssertEqual(client.pauseCount, 1, "sync must roll back via pause() when post-enable access fails")
        XCTAssertFalse(model.status.isEnabled)
        XCTAssertTrue(gate.settledSurfaces.isEmpty)
    }

    func testAnActionSentBeforeStartRunsAfterResuming() async throws {
        let client = TestMeetingSyncModelClient()
        client.suspendEnable = true
        let model = MeetingSyncModel(client: client)

        let enable = Task { await model.send(.enable) }
        for _ in 0..<10 { await Task.yield() }
        let start = Task { await model.start() }
        try await waitUntil { client.enableContinuation != nil }
        client.resumeEnable()
        await enable.value
        await start.value

        XCTAssertEqual(client.resumeCount, 1)
        XCTAssertEqual(client.enableCount, 1)
        XCTAssertTrue(model.status.isEnabled)
    }

    func testPauseDisarmsObserversWithoutDeletingLocalPolicyState() async {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)

        await model.send(.pause)

        XCTAssertEqual(client.pauseCount, 1)
        XCTAssertEqual(model.status.phase, .localOnly)
        XCTAssertEqual(client.remoteNotificationValues, [true, false])
    }

    func testUnreadableTransportStateExposesEveryMeeting() async {
        let client = LifecycleMeetingSyncClient(
            transportRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ) { throw CocoaError(.fileReadCorruptFile) }
        let exposure = await client.exposure()
        XCTAssertEqual(exposure, .everyMeeting)
    }

    func testRemoteWakeRequestsTheSameManualCycle() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)

        model.remoteChangeReceived()
        try await waitUntil { client.synchronizeCount == 1 }

        XCTAssertEqual(client.synchronizeCount, 1)
    }

    func testCaptureCompletionResumesOnlyAnExplicitPendingSeed() async throws {
        let client = TestMeetingSyncModelClient()
        client.setStatus(.readyForTests(seed: .requested))
        let model = MeetingSyncModel(client: client)
        await model.start()

        model.maintenanceMayResume()
        try await waitUntil { client.synchronizeCount == 1 }

        XCTAssertEqual(client.synchronizeCount, 1)
    }

    func testTheReceiptClaimsEncryptionOnlyWhenItWasProven() async {
        let claim = MeetingDetailActivityLine.privacyReceiptSyncDescription(for: .clientEncrypted)
        XCTAssertEqual(claim, L10n.text(
            "This meeting's text was encrypted on your Mac before it was stored in your private iCloud database."))
        for unproven in [MeetingSyncRecordEncryption.unknown, .unencryptedAsset] {
            XCTAssertEqual(
                MeetingDetailActivityLine.privacyReceiptSyncDescription(for: unproven),
                L10n.text("Stored in your private iCloud database."))
        }
    }

    func testCaptureCompletionResumesPendingRecoveryAndContinuesWhileAuthorized() async throws {
        let client = TestMeetingSyncModelClient()
        client.setStatus(CloudMeetingSyncStatus(
            phase: .pending,
            accountStatus: .available,
            isEnabled: true,
            initialSeedState: .complete,
            progress: CloudMeetingSyncProgress(
                pendingLocalChanges: 0,
                queuedTransfers: 0,
                retryingTransfers: 0,
                failedTransfers: 0),
            nextRetryAt: nil,
            failure: nil,
            hasPendingRecovery: true,
            canContinueRecovery: false))
        let model = MeetingSyncModel(client: client)
        await model.start()

        model.maintenanceMayResume()
        try await waitUntil { client.synchronizeCount == 1 }
        XCTAssertEqual(client.synchronizeCount, 1)
    }

    func testModelSchedulesContinuationOnlyWhenCanContinueRecoveryIsTrue() async throws {
        let client = TestMeetingSyncModelClient()
        var call = 0
        client.onSynchronize = {
            call += 1
            return CloudMeetingSyncStatus(
                phase: call < 3 ? .pending : .synchronized,
                accountStatus: .available,
                isEnabled: true,
                initialSeedState: .complete,
                progress: CloudMeetingSyncProgress(
                    pendingLocalChanges: 0,
                    queuedTransfers: 0,
                    retryingTransfers: 0,
                    failedTransfers: 0),
                nextRetryAt: nil,
                failure: nil,
                hasPendingRecovery: call < 3,
                canContinueRecovery: call < 3)
        }
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)
        await model.send(.synchronize)
        try await waitUntil { client.synchronizeCount == 3 }
        XCTAssertEqual(client.synchronizeCount, 3)
    }

    func testModelSchedulesNoExtraCyclesWhenRecoveryCannotContinue() async throws {
        let client = TestMeetingSyncModelClient()
        client.onSynchronize = {
            CloudMeetingSyncStatus(
                phase: .pending,
                accountStatus: .available,
                isEnabled: true,
                initialSeedState: .complete,
                progress: CloudMeetingSyncProgress(
                    pendingLocalChanges: 0,
                    queuedTransfers: 0,
                    retryingTransfers: 0,
                    failedTransfers: 0),
                nextRetryAt: nil,
                failure: nil,
                hasPendingRecovery: true,
                canContinueRecovery: false)
        }
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)
        await model.send(.synchronize)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(client.synchronizeCount, 1)
    }

    /// Recovery writes to the journal while its own sync is still running.
    func testAJournalChangeDoesNotCancelTheSyncInProgress() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client, journalDebounce: .milliseconds(1))
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.journalContinuation != nil }
        client.suspendSynchronization = true
        client.yieldJournal() // Initial observation is deliberately ignored.
        client.yieldJournal()
        try await waitUntil { client.synchronizationContinuation != nil }

        client.yieldJournal()
        try await Task.sleep(for: .milliseconds(50))
        client.resumeSynchronization()
        try await waitUntil { client.synchronizeCount == 2 && !model.isBusy }

        XCTAssertEqual(client.cancelledSynchronizations, 0)
    }

    func testAPastRetryDateDoesNotRepeatSyncWithoutADelay() async throws {
        let client = TestMeetingSyncModelClient()
        client.onSynchronize = { .readyForTests(nextRetryAt: .distantPast) }
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)
        await model.send(.synchronize)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(client.synchronizeCount, 1)
    }

    func testWorkQueuedDuringARecoveryBatchIsNotCancelled() async throws {
        let client = TestMeetingSyncModelClient()
        client.onSynchronize = {
            client.suspendSynchronization = client.synchronizeCount == 1
            return .readyForTests(canContinueRecovery: client.synchronizeCount < 3)
        }
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)
        await model.send(.synchronize)
        try await waitUntil { client.synchronizationContinuation != nil }

        await model.send(.synchronize)
        client.resumeSynchronization()
        try await waitUntil { client.synchronizeCount == 3 && !model.isBusy }

        XCTAssertEqual(client.cancelledSynchronizations, 0)
    }

    func testDeletedICloudDataIsExplainedWhileSyncIsOff() async {
        let purged = CloudMeetingSyncStatus(
            phase: .paused,
            accountStatus: .available,
            isEnabled: false,
            initialSeedState: .blocked,
            progress: CloudMeetingSyncStatus.localOnly.progress,
            nextRetryAt: nil,
            failure: nil,
            zoneWasPurged: true)
        XCTAssertEqual(
            MeetingSyncSettingsSection.statusDetail(for: purged),
            L10n.text("iCloud data was deleted in Settings. Turn sync back on to upload new changes."))
    }

    func testRecoveryTextNeverHidesThatSyncIsOffOrSignedOut() async {
        let progress = CloudMeetingSyncProgress(
            pendingLocalChanges: 0,
            queuedTransfers: 0,
            retryingTransfers: 0,
            failedTransfers: 0,
            failedRecoveryCount: 1)
        func detail(isEnabled: Bool, account: CloudSyncAccountStatus) -> String {
            MeetingSyncSettingsSection.statusDetail(for: CloudMeetingSyncStatus(
                phase: .failed,
                accountStatus: account,
                isEnabled: isEnabled,
                initialSeedState: .notRequested,
                progress: progress,
                nextRetryAt: nil,
                failure: nil))
        }
        XCTAssertEqual(
            detail(isEnabled: false, account: .available),
            L10n.text("Off. Portavoz has not contacted iCloud for meeting sync."))
        XCTAssertEqual(
            detail(isEnabled: true, account: .signedOut),
            L10n.text("Sign in to iCloud on this Mac to continue."))
        XCTAssertEqual(
            detail(isEnabled: true, account: .available),
            L10n.text("1 synced meeting could not be downloaded or decoded. Try again later or tap Retry now."))
    }

    func testUserActionQueuedWhileBusyIsNotReplacedBySynchronization() async throws {
        let client = TestMeetingSyncModelClient()
        client.suspendEnable = true
        let model = MeetingSyncModel(client: client)
        await model.start()

        let enable = Task { await model.send(.enable) }
        try await waitUntil { client.enableContinuation != nil }
        let pause = Task { await model.send(.pause) }
        await pause.value

        client.resumeEnable()
        await enable.value
        try await waitUntil { client.pauseCount == 1 }

        XCTAssertEqual(client.pauseCount, 1)
        XCTAssertEqual(client.synchronizeCount, 0)
        XCTAssertEqual(model.status.phase, .localOnly)
    }

    func testQueuedPauseDropsAnOlderAccountWake() async throws {
        let client = TestMeetingSyncModelClient()
        client.suspendSynchronization = true
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.accountContinuation != nil }

        let synchronization = Task { await model.send(.synchronize) }
        try await waitUntil { client.synchronizationContinuation != nil }
        client.yieldAccountChange()
        await Task.yield()
        let pause = Task { await model.send(.pause) }
        await pause.value

        client.resumeSynchronization()
        await synchronization.value
        try await waitUntil { client.pauseCount == 1 }
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(client.accountChangeCount, 0)
        XCTAssertEqual(model.status.phase, .localOnly)
    }

    func testInapplicableQueuedSyncDoesNotStrandLaterExplicitAction() async throws {
        let client = TestMeetingSyncModelClient()
        client.suspendSynchronization = true
        let model = MeetingSyncModel(client: client)
        await model.start()
        await model.send(.enable)

        let synchronization = Task { await model.send(.synchronize) }
        try await waitUntil { client.synchronizationContinuation != nil }
        await Task { await model.send(.pause) }.value
        await Task { await model.send(.synchronize) }.value
        await Task { await model.send(.enable) }.value

        client.resumeSynchronization()
        await synchronization.value
        try await waitUntil { client.enableCount == 2 }

        XCTAssertEqual(client.pauseCount, 1)
        XCTAssertEqual(client.synchronizeCount, 1)
        XCTAssertEqual(model.status.phase, .synchronized)
    }

    func testJournalStreamThatFinishesAtOnceDoesNotRestartInAHotLoop() async {
        let client = TestMeetingSyncModelClient()
        client.finishJournalImmediately = true
        let model = MeetingSyncModel(client: client)
        await model.start()

        await model.send(.enable)
        for _ in 0..<200 { await Task.yield() }

        XCTAssertGreaterThanOrEqual(client.journalObservationCount, 1)
        XCTAssertLessThanOrEqual(client.journalObservationCount, 2)
    }

    func testPauseThenEnableWhileAFailedObserverAwaitsStatusLeavesOneObservation() async throws {
        let client = TestMeetingSyncModelClient()
        let model = MeetingSyncModel(client: client, journalRestartSleep: { _ in })
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.liveJournalObservations == 1 }

        client.suspendCurrentStatus = true
        client.failJournal()
        try await waitUntil { client.currentStatusContinuation != nil }
        await model.send(.pause)
        await model.send(.enable)
        try await waitUntil { client.journalObservationCount == 2 }
        client.resumeCurrentStatus()
        for _ in 0..<200 { await Task.yield() }

        XCTAssertEqual(client.liveJournalObservations, 1)
        await model.send(.pause)
        try await waitUntil { client.liveJournalObservations == 0 }
    }

    func testEndedJournalReopensOnlyAfterTheBackoffDelay() async throws {
        let client = TestMeetingSyncModelClient()
        let gate = RestartSleepGate()
        let model = MeetingSyncModel(
            client: client,
            journalRestartDelay: .seconds(3),
            journalRestartSleep: gate.sleep)
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.liveJournalObservations == 1 }

        client.finishJournal()
        try await waitUntil { gate.requestedDelays == [.seconds(3)] }
        XCTAssertEqual(client.journalObservationCount, 1)

        gate.release()
        try await waitUntil { client.journalObservationCount == 2 }
        XCTAssertEqual(client.liveJournalObservations, 1)
    }

    func testPauseDuringTheBackoffKeepsTheJournalClosed() async throws {
        let client = TestMeetingSyncModelClient()
        let gate = RestartSleepGate()
        let model = MeetingSyncModel(client: client, journalRestartSleep: gate.sleep)
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.liveJournalObservations == 1 }

        client.finishJournal()
        try await waitUntil { gate.requestedDelays.count == 1 }
        await model.send(.pause)
        gate.release()
        for _ in 0..<200 { await Task.yield() }

        XCTAssertEqual(client.journalObservationCount, 1)
        XCTAssertEqual(client.liveJournalObservations, 0)
    }

    func testFailedJournalWithDisabledStatusDisarmsObserversImmediatelyAndAllowsReEnable() async throws {
        let client = TestMeetingSyncModelClient()
        let gate = RestartSleepGate()
        let model = MeetingSyncModel(client: client, journalRestartSleep: gate.sleep)
        await model.start()
        await model.send(.enable)
        try await waitUntil { client.liveJournalObservations == 1 }

        client.setStatus(.localOnly)
        client.failJournal()
        try await waitUntil { model.status.phase == .localOnly }
        for _ in 0..<50 { await Task.yield() }

        XCTAssertTrue(gate.requestedDelays.isEmpty)
        XCTAssertEqual(client.remoteNotificationValues, [true, false])

        await model.send(.enable)
        try await waitUntil { client.journalObservationCount == 2 }
        XCTAssertEqual(client.liveJournalObservations, 1)
    }

    func testTelemetryDistinguishesAutomaticResumeFromExplicitSync() async {
        let client = TestMeetingSyncModelClient()
        let recorder = ResourceWorkloadEventRecorder()
        let model = MeetingSyncModel(
            client: client,
            telemetry: ResourceWorkloadTelemetry(receiver: recorder.receive))

        await model.start()
        await model.send(.enable)

        let descriptors = recorder.events.compactMap { event -> ResourceWorkloadDescriptor? in
            guard case .started(let span) = event else { return nil }
            return span.descriptor
        }
        XCTAssertEqual(
            descriptors,
            [
                ResourceWorkloadDescriptor(
                    workloadClass: .maintenance,
                    kind: .librarySync,
                    operation: .execute),
                ResourceWorkloadDescriptor(
                    workloadClass: .userInitiated,
                    kind: .librarySync,
                    operation: .execute),
            ])
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ predicate: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !predicate() {
            if clock.now >= deadline {
                XCTFail("condition did not become true before timeout")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private enum TestJournalError: Error {
    case streamFailed
}

/// Holds each backoff wait until the test releases it, so no test sleeps.
@MainActor
private final class RestartSleepGate {
    private(set) var requestedDelays: [Duration] = []
    private var continuations: [CheckedContinuation<Void, Never>] = []

    var sleep: @MainActor @Sendable (Duration) async -> Void {
        { [self] delay in
            requestedDelays.append(delay)
            await withCheckedContinuation { continuations.append($0) }
        }
    }

    func release() {
        let pending = continuations
        continuations = []
        pending.forEach { $0.resume() }
    }
}

@MainActor
private final class TestMeetingSyncModelClient: MeetingSyncModelClient {
    var resumeCount = 0
    var enableCount = 0
    var synchronizeCount = 0
    var cancelledSynchronizations = 0
    var accountChangeCount = 0
    var pauseCount = 0
    var journalObservationCount = 0
    var liveJournalObservations = 0
    var accountObservationCount = 0
    var remoteNotificationValues: [Bool] = []
    var suspendEnable = false
    var suspendSynchronization = false
    var finishJournalImmediately = false
    var suspendCurrentStatus = false
    var currentStatusContinuation: CheckedContinuation<Void, Never>?
    var enableContinuation: CheckedContinuation<Void, Never>?
    var synchronizationContinuation: CheckedContinuation<Void, Never>?
    var accountChangeResult = CloudMeetingSyncStatus.readyForTests
    var enableResult = CloudMeetingSyncStatus.readyForTests
    var onSynchronize: (() -> CloudMeetingSyncStatus)?
    var journalContinuation: AsyncThrowingStream<MeetingSyncJournalStatus, Error>.Continuation?
    var accountContinuation: AsyncStream<Void>.Continuation?
    private var status = CloudMeetingSyncStatus.localOnly

    func resumeIfConsented() async -> CloudMeetingSyncStatus {
        resumeCount += 1
        return status
    }

    func enable() async -> CloudMeetingSyncStatus {
        enableCount += 1
        if suspendEnable {
            await withCheckedContinuation { continuation in
                enableContinuation = continuation
            }
        }
        status = enableResult
        return status
    }

    func accountDidChange() async -> CloudMeetingSyncStatus {
        accountChangeCount += 1
        status = accountChangeResult
        return status
    }

    func synchronizeNow() async -> CloudMeetingSyncStatus {
        synchronizeCount += 1
        if suspendSynchronization {
            await withCheckedContinuation { continuation in
                synchronizationContinuation = continuation
            }
        }
        if Task.isCancelled { cancelledSynchronizations += 1 }
        if let onSynchronize {
            status = onSynchronize()
        }
        return status
    }

    func retryNow() async -> CloudMeetingSyncStatus { status }
    func includeExistingLibrary() async -> CloudMeetingSyncStatus { status }

    var pauseFails = false

    func pause() async -> CloudMeetingSyncStatus {
        pauseCount += 1
        if pauseFails { return status }
        status = .localOnly
        return status
    }

    func removeThisDevice() async -> CloudMeetingSyncStatus {
        status = .localOnly
        return status
    }

    func exposure() async -> MeetingSyncExposure { .everyMeeting }

    func currentStatus() async -> CloudMeetingSyncStatus {
        if suspendCurrentStatus {
            await withCheckedContinuation { continuation in
                currentStatusContinuation = continuation
            }
        }
        return status
    }

    func observeJournal() async -> AsyncThrowingStream<MeetingSyncJournalStatus, Error> {
        journalObservationCount += 1
        if finishJournalImmediately {
            return AsyncThrowingStream { $0.finish() }
        }
        return AsyncThrowingStream { continuation in
            journalContinuation = continuation
            liveJournalObservations += 1
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.liveJournalObservations -= 1 }
            }
        }
    }

    func observeAccountChanges() -> AsyncStream<Void> {
        accountObservationCount += 1
        return AsyncStream { accountContinuation = $0 }
    }

    func setRemoteNotificationsEnabled(_ enabled: Bool) {
        remoteNotificationValues.append(enabled)
    }

    func yieldJournal() {
        journalContinuation?.yield(
            MeetingSyncJournalStatus(pendingCount: 1, newestChangeAt: Date()))
    }

    func finishJournal() {
        journalContinuation?.finish()
    }

    func failJournal() {
        journalContinuation?.finish(throwing: TestJournalError.streamFailed)
    }

    func resumeCurrentStatus() {
        suspendCurrentStatus = false
        let continuation = currentStatusContinuation
        currentStatusContinuation = nil
        continuation?.resume()
    }

    func yieldAccountChange() {
        accountContinuation?.yield()
    }

    func resumeEnable() {
        suspendEnable = false
        let continuation = enableContinuation
        enableContinuation = nil
        continuation?.resume()
    }

    func resumeSynchronization() {
        suspendSynchronization = false
        let continuation = synchronizationContinuation
        synchronizationContinuation = nil
        continuation?.resume()
    }

    func setStatus(_ status: CloudMeetingSyncStatus) {
        self.status = status
    }
}

private extension CloudMeetingSyncStatus {
    static var readyForTests: CloudMeetingSyncStatus {
        readyForTests(seed: .notRequested)
    }

    static func readyForTests(
        seed: CloudSyncInitialSeedState = .notRequested,
        canContinueRecovery: Bool = false,
        nextRetryAt: Date? = nil
    ) -> CloudMeetingSyncStatus {
        CloudMeetingSyncStatus(
            phase: seed == .requested ? .pending : .synchronized,
            accountStatus: .available,
            isEnabled: true,
            initialSeedState: seed,
            progress: CloudMeetingSyncProgress(
                pendingLocalChanges: 0,
                queuedTransfers: 0,
                retryingTransfers: 0,
                failedTransfers: 0),
            nextRetryAt: nextRetryAt,
            failure: nil,
            hasPendingRecovery: canContinueRecovery,
            canContinueRecovery: canContinueRecovery)
    }
}
