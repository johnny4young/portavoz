import Foundation
import PortavozCore
import StorageKit

public struct CloudMeetingSyncAccountIdentity: Equatable, Sendable {
    public let status: CloudSyncAccountStatus
    public let fingerprint: String?

    public init(status: CloudSyncAccountStatus, fingerprint: String?) {
        self.status = status
        self.fingerprint = fingerprint
    }
}

public enum CloudMeetingSyncPlatformError: Error, Equatable, Sendable {
    case capabilityUnavailable
    case accountCheckFailed
    case accountIdentityUnavailable
    case transportCreationFailed
    case synchronizationFailed
}

/// A manually driven CloudKit session. The production implementation owns
/// CKSyncEngine; tests inject a deterministic driver without an account or
/// network dependency.
public protocol CloudMeetingSyncEngineDriving: Sendable {
    func synchronize() async throws
    func recoverAllRecords(
        expectedAccountFingerprint: String
    ) async throws -> CloudMeetingRecoveryFetchOutcome
    func recoverRecords(for meetingIDs: [MeetingID]) async throws
    func cancel() async
}

/// Platform seam for account discovery and transport construction. Merely
/// creating the lifecycle never calls either method, so a clean local-only
/// launch cannot instantiate CKContainer or touch the network.
public protocol CloudMeetingSyncPlatform: Sendable {
    func accountIdentity() async throws -> CloudMeetingSyncAccountIdentity
    func makeDriver(
        delegate: CloudMeetingSyncEngineDelegate
    ) async throws -> any CloudMeetingSyncEngineDriving
}

/// Owns the account-scoped opt-in and user-action semantics above the durable
/// D95 transport. StorageKit remains the meeting mutation/replay authority;
/// this actor only coordinates readiness, manual cycles, and truthful status.
public actor CloudMeetingSyncLifecycle {
    private let meetingStore: MeetingStore
    private let transportStore: CloudMeetingSyncStateStore
    private let coordinator: CloudMeetingSyncCoordinator
    private let delegate: CloudMeetingSyncEngineDelegate
    private let platform: any CloudMeetingSyncPlatform
    private let currentAppVersion: String
    private var driver: (any CloudMeetingSyncEngineDriving)?
    private var lifecycleFailure: CloudMeetingSyncLifecycleFailure?
    private var isSynchronizing = false
    private var canContinueRecovery = false

    public init(
        meetingStore: MeetingStore,
        transportStore: CloudMeetingSyncStateStore,
        localDeviceID: UUID,
        platform: any CloudMeetingSyncPlatform,
        initialSeedBatchSize: Int = 100,
        maintenanceGate: DurableMaintenanceGate = .unrestricted,
        currentAppVersion: String = "0"
    ) {
        self.meetingStore = meetingStore
        self.transportStore = transportStore
        self.platform = platform
        self.currentAppVersion = currentAppVersion
        let coordinator = CloudMeetingSyncCoordinator(
            meetingStore: meetingStore,
            transportStore: transportStore,
            localDeviceID: localDeviceID,
            initialSeedBatchSize: initialSeedBatchSize,
            maintenanceGate: maintenanceGate,
            currentAppVersion: currentAppVersion)
        self.coordinator = coordinator
        delegate = CloudMeetingSyncEngineDelegate(
            coordinator: coordinator,
            transportStore: transportStore)
    }

    /// A local-only launch stops here unless a previous account-scoped opt-in
    /// exists. This is the sole automatic process-launch entry point.
    @discardableResult
    public func resumeIfConsented() async -> CloudMeetingSyncStatus {
        let snapshot = await transportStore.currentSnapshot()
        guard snapshot.consentedAccountFingerprint != nil else {
            return await currentStatus()
        }
        return await refreshAccountAndSynchronize(grantConsent: false)
    }

    /// Explicit user opt-in. Existing meetings are deliberately not seeded;
    /// `includeExistingLibrary()` is a separate, equally explicit action.
    @discardableResult
    public func enable() async -> CloudMeetingSyncStatus {
        await refreshAccountAndSynchronize(grantConsent: true)
    }

    /// Re-checks an already-consented account after CKAccountChanged. A real
    /// account switch clears consent in D95 and cannot silently opt in again.
    @discardableResult
    public func accountDidChange() async -> CloudMeetingSyncStatus {
        let snapshot = await transportStore.currentSnapshot()
        guard snapshot.consentedAccountFingerprint != nil else {
            return await currentStatus()
        }
        return await refreshAccountAndSynchronize(grantConsent: false)
    }

    @discardableResult
    public func synchronizeNow() async -> CloudMeetingSyncStatus {
        guard (await transportStore.currentSnapshot()).isTransportReady else {
            return await currentStatus()
        }
        return await performSync()
    }

    /// Expedites deterministic backoff and explicitly re-admits blocked
    /// record attempts before one user-requested cycle.
    @discardableResult
    public func retryNow(at date: Date = Date()) async -> CloudMeetingSyncStatus {
        do {
            _ = try await transportStore.retryPendingAttempts(at: date)
            _ = try await transportStore.resetOtherUndecodableRetries()
        } catch {
            lifecycleFailure = .transportStateUnavailable
            return await currentStatus()
        }
        return await synchronizeNow()
    }

    @discardableResult
    public func includeExistingLibrary(at date: Date = Date()) async -> CloudMeetingSyncStatus {
        do {
            _ = try await coordinator.requestInitialSeed(at: date)
        } catch {
            lifecycleFailure = .transportStateUnavailable
            return await currentStatus()
        }
        return await performSync()
    }

    /// Stops this Mac without deleting local meetings, remote records, or the
    /// protected queue. Re-enabling the same account resumes exact attempts.
    @discardableResult
    public func pause() async -> CloudMeetingSyncStatus {
        await driver?.cancel()
        driver = nil
        canContinueRecovery = false
        do {
            try await transportStore.revokeConsent()
            lifecycleFailure = nil
        } catch {
            lifecycleFailure = .transportStateUnavailable
        }
        return await currentStatus()
    }

    /// Forgets only this device's transport metadata and protected queue.
    /// Meeting content on this Mac and encrypted records already in iCloud are
    /// intentionally untouched; a later full-library seed remains explicit.
    @discardableResult
    public func removeThisDevice() async -> CloudMeetingSyncStatus {
        await driver?.cancel()
        driver = nil
        canContinueRecovery = false
        do {
            try await transportStore.removeThisDeviceState()
            lifecycleFailure = nil
        } catch {
            lifecycleFailure = .transportStateUnavailable
        }
        return await currentStatus()
    }

    public func exposure() async -> MeetingSyncExposure {
        await transportStore.currentSnapshot().exposure
    }

    public func currentStatus() async -> CloudMeetingSyncStatus {
        let snapshot = await transportStore.currentSnapshot()
        let journal: MeetingSyncJournalStatus
        let journalFailure: CloudMeetingSyncLifecycleFailure?
        do {
            journal = try await meetingStore.meetingSyncJournalStatus()
            journalFailure = nil
        } catch {
            journal = MeetingSyncJournalStatus(pendingCount: 0, newestChangeAt: nil)
            journalFailure = .journalUnavailable
        }
        let delegateFailure = await delegate.lastFailure()
        let retrying = snapshot.attempts.filter { $0.phase == .retryWaiting }
        let blocked = snapshot.attempts.filter { $0.phase == .blocked }
        let conflicts = snapshot.deferredReplays.filter(\.blocksOutgoing).count
        let unsupportedFormats = snapshot.undecodableRecords.filter {
            $0.reason == .unsupportedVersion
        }.count
        let otherUndecodable = snapshot.undecodableRecords.filter { $0.reason == .other }
        let progress = CloudMeetingSyncProgress(
            pendingLocalChanges: journal.pendingCount,
            queuedTransfers: snapshot.attempts.count,
            retryingTransfers: retrying.count,
            failedTransfers: blocked.count,
            conflictCount: conflicts,
            unsupportedFormatCount: unsupportedFormats,
            failedRecoveryCount: otherUndecodable.count,
            pendingLegacyAssetRewrites: snapshot.pendingLegacyAssetRewriteIDs.count)
        let failure = journalFailure ?? lifecycleFailure
        let enabled = snapshot.consentedAccountFingerprint != nil
        let hasPendingRecovery = Self.hasPendingRecovery(snapshot)
        let phase = Self.phase(
            snapshot: snapshot,
            enabled: enabled,
            progress: progress,
            state: PhaseState(
                isSynchronizing: isSynchronizing,
                delegateFailed: delegateFailure != nil,
                lifecycleFailure: failure,
                hasPendingRecovery: hasPendingRecovery))
        let recoveryRetryAt = otherUndecodable
            .filter { $0.retryCount < CloudMeetingSyncStateStore.maxUndecodableRetries }
            .compactMap(\.nextRetryAt)
            .min()
        let nextRetryAt = [retrying.compactMap(\.nextRetryAt).min(), recoveryRetryAt]
            .compactMap { $0 }
            .min()
        return CloudMeetingSyncStatus(
            phase: phase,
            accountStatus: snapshot.accountStatus,
            isEnabled: enabled,
            initialSeedState: snapshot.initialSeedState,
            progress: progress,
            nextRetryAt: nextRetryAt,
            failure: failure ?? (delegateFailure == nil ? nil : .synchronizationFailed),
            hasPendingRecovery: hasPendingRecovery,
            canContinueRecovery: canContinueRecovery && hasPendingRecovery)
    }

    public func journalUpdates() -> AsyncThrowingStream<MeetingSyncJournalStatus, Error> {
        meetingStore.observeMeetingSyncJournalStatus()
    }
}

private extension CloudMeetingSyncLifecycle {
    func refreshAccountAndSynchronize(grantConsent: Bool) async -> CloudMeetingSyncStatus {
        let identity: CloudMeetingSyncAccountIdentity
        do {
            identity = try await platform.accountIdentity()
        } catch {
            lifecycleFailure = Self.failure(for: error, fallback: .accountCheckFailed)
            await driver?.cancel()
            driver = nil
            return await currentStatus()
        }

        if identity.status == .available, identity.fingerprint == nil {
            lifecycleFailure = .accountIdentityUnavailable
            await driver?.cancel()
            driver = nil
            return await currentStatus()
        }

        do {
            try await transportStore.updateAccount(
                status: identity.status,
                fingerprint: identity.fingerprint)
        } catch {
            lifecycleFailure = .transportStateUnavailable
            await driver?.cancel()
            driver = nil
            return await currentStatus()
        }

        guard identity.status == .available, let fingerprint = identity.fingerprint else {
            await driver?.cancel()
            driver = nil
            lifecycleFailure = nil
            return await currentStatus()
        }

        let snapshot = await transportStore.currentSnapshot()
        if grantConsent {
            do {
                try await transportStore.grantConsent(
                    forAccountFingerprint: fingerprint,
                    at: Date())
            } catch {
                lifecycleFailure = .transportStateUnavailable
                return await currentStatus()
            }
        } else if snapshot.consentedAccountFingerprint != fingerprint {
            await driver?.cancel()
            driver = nil
            lifecycleFailure = nil
            return await currentStatus()
        }
        return await performSync()
    }

    func performSync() async -> CloudMeetingSyncStatus {
        guard let (driver, expectedAccountFingerprint) = await prepareSyncDriver() else {
            return await currentStatus()
        }
        isSynchronizing = true
        lifecycleFailure = nil
        canContinueRecovery = false
        await delegate.clearLastFailure()
        await transportStore.beginSendCycle()
        await runRecoveryAndSync(
            driver: driver,
            expectedAccountFingerprint: expectedAccountFingerprint)
        isSynchronizing = false
        await transportStore.endSendCycle()
        return await currentStatus()
    }

    func prepareSyncDriver() async -> (any CloudMeetingSyncEngineDriving, String)? {
        let snapshot = await transportStore.currentSnapshot()
        guard snapshot.isTransportReady,
              let expectedAccountFingerprint = snapshot.consentedAccountFingerprint
        else {
            canContinueRecovery = false
            return nil
        }
        do {
            if case .paused = try await coordinator.prepareInitialSeed() {
                canContinueRecovery = false
                lifecycleFailure = nil
                return nil
            }
            if driver == nil {
                driver = try await platform.makeDriver(delegate: delegate)
            }
        } catch {
            canContinueRecovery = false
            lifecycleFailure = error is CloudMeetingSyncPlatformError
                ? Self.failure(for: error, fallback: .transportCreationFailed)
                : .journalUnavailable
            return nil
        }
        guard let driver else {
            canContinueRecovery = false
            lifecycleFailure = .transportCreationFailed
            return nil
        }
        return (driver, expectedAccountFingerprint)
    }

    func runRecoveryAndSync(
        driver: any CloudMeetingSyncEngineDriving,
        expectedAccountFingerprint: String
    ) async {
        do {
            let fullFetch = try await ensureFullFetch(
                driver: driver,
                expectedAccountFingerprint: expectedAccountFingerprint)
            var madeProgress = fullFetch.madeProgress
            var recoveryPaused = fullFetch.paused
            if !recoveryPaused {
                let drain = try await runSyncAndRewriteDrain(driver: driver)
                recoveryPaused = drain.paused
                madeProgress = madeProgress || drain.madeProgress
            }
            let delegateFailed = await delegate.lastFailure() != nil
            if !delegateFailed { lifecycleFailure = nil }
            let afterCycle = await transportStore.currentSnapshot()
            canContinueRecovery = madeProgress
                && !recoveryPaused
                && afterCycle.isTransportReady
                && lifecycleFailure == nil
                && !delegateFailed
                && Self.hasPendingRecovery(afterCycle)
        } catch {
            canContinueRecovery = false
            lifecycleFailure = Self.failure(for: error, fallback: .synchronizationFailed)
        }
    }

    func ensureFullFetch(
        driver: any CloudMeetingSyncEngineDriving,
        expectedAccountFingerprint: String
    ) async throws -> (madeProgress: Bool, paused: Bool) {
        let version = (await transportStore.currentSnapshot()).fullFetchCompletedVersion ?? 0
        guard version < CloudMeetingRecordCodec.currentRecoveryVersion else {
            return (false, false)
        }
        let outcome = try await driver.recoverAllRecords(
            expectedAccountFingerprint: expectedAccountFingerprint)
        guard outcome == .completed else { return (false, true) }
        guard await delegate.lastFailure() == nil else { return (false, false) }
        let afterFetch = await transportStore.currentSnapshot()
        guard afterFetch.isTransportReady,
              afterFetch.currentAccountFingerprint == expectedAccountFingerprint
        else { return (false, true) }
        try await transportStore.markFullFetchCompleted(
            version: CloudMeetingRecordCodec.currentRecoveryVersion)
        return (true, false)
    }

    func runSyncAndRewriteDrain(
        driver: any CloudMeetingSyncEngineDriving
    ) async throws -> (madeProgress: Bool, paused: Bool) {
        let eligibleIDs = await transportStore.eligibleUndecodableMeetingIDs(
            currentAppVersion: currentAppVersion,
            currentCodecVersion: CloudMeetingRecordCodec.maxSupportedFormatVersion,
            at: Date())
        if !eligibleIDs.isEmpty {
            try await driver.recoverRecords(for: eligibleIDs)
        }
        try await driver.synchronize()
        guard await delegate.lastFailure() == nil else { return (false, false) }
        switch try await coordinator.drainLegacyAssetRewrites(batchSize: 5) {
        case .paused:
            return (false, true)
        case .drained(let examined, let queued):
            if queued > 0 { try await driver.synchronize() }
            return (examined > 0, false)
        }
    }

    static func hasPendingRecovery(_ snapshot: CloudMeetingSyncSnapshot) -> Bool {
        (snapshot.fullFetchCompletedVersion ?? 0) < CloudMeetingRecordCodec.currentRecoveryVersion
            || !snapshot.pendingLegacyAssetRewriteIDs.isEmpty
    }

    struct PhaseState {
        let isSynchronizing: Bool
        let delegateFailed: Bool
        let lifecycleFailure: CloudMeetingSyncLifecycleFailure?
        let hasPendingRecovery: Bool
    }

    static func phase(
        snapshot: CloudMeetingSyncSnapshot,
        enabled: Bool,
        progress: CloudMeetingSyncProgress,
        state: PhaseState
    ) -> CloudMeetingSyncPhase {
        guard enabled else { return state.lifecycleFailure == nil ? .localOnly : .failed }
        guard snapshot.accountStatus == .available,
              snapshot.currentAccountFingerprint == snapshot.consentedAccountFingerprint
        else { return .paused }
        if state.lifecycleFailure != nil || state.delegateFailed
            || progress.failedTransfers > 0 || progress.conflictCount > 0
            || progress.unsupportedFormatCount > 0 || progress.failedRecoveryCount > 0 {
            return .failed
        }
        if progress.retryingTransfers > 0 { return .retrying }
        if state.isSynchronizing
            || progress.pendingLocalChanges > 0
            || progress.queuedTransfers > 0
            || snapshot.initialSeedState == .requested
            || state.hasPendingRecovery {
            return .pending
        }
        return .synchronized
    }

    static func failure(
        for error: Error,
        fallback: CloudMeetingSyncLifecycleFailure
    ) -> CloudMeetingSyncLifecycleFailure {
        guard let platformError = error as? CloudMeetingSyncPlatformError else {
            return fallback
        }
        return switch platformError {
        case .capabilityUnavailable: .capabilityUnavailable
        case .accountCheckFailed: .accountCheckFailed
        case .accountIdentityUnavailable: .accountIdentityUnavailable
        case .transportCreationFailed: .transportCreationFailed
        case .synchronizationFailed: .synchronizationFailed
        }
    }
}
