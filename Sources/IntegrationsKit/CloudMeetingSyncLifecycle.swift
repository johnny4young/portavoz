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
    func recoverRecords(
        for meetingIDs: [MeetingID],
        expectedAccountFingerprint: String
    ) async throws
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
        guard await finishPendingZoneReset() else { return await currentStatus() }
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
            try await transportStore.resetOtherUndecodableRetries()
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
        var hasPendingRecovery = false
        var nextRetryAt: Date?
        do {
            nextRetryAt = try await coordinator.nextUploadRetry(snapshot)
            hasPendingRecovery = try await self.hasPendingRecovery(snapshot)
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
        let progress = CloudMeetingSyncProgress(
            pendingLocalChanges: journal.pendingCount,
            queuedTransfers: snapshot.attempts.count,
            retryingTransfers: retrying.count,
            failedTransfers: blocked.count,
            conflictCount: conflicts,
            unsupportedFormatCount: unsupportedFormats,
            failedRecoveryCount: snapshot.undecodableRecords.count - unsupportedFormats)
        let failure = journalFailure ?? lifecycleFailure
        let enabled = snapshot.consentedAccountFingerprint != nil
        let phase = Self.phase(
            snapshot: snapshot,
            enabled: enabled,
            progress: progress,
            state: PhaseState(
                isSynchronizing: isSynchronizing,
                delegateFailed: delegateFailure != nil,
                lifecycleFailure: failure,
                hasPendingRecovery: hasPendingRecovery))
        return CloudMeetingSyncStatus(
            phase: phase,
            accountStatus: snapshot.accountStatus,
            isEnabled: enabled,
            initialSeedState: snapshot.initialSeedState,
            progress: progress,
            nextRetryAt: nextRetryAt,
            failure: failure ?? (delegateFailure == nil ? nil : .synchronizationFailed),
            hasPendingRecovery: hasPendingRecovery,
            canContinueRecovery: canContinueRecovery && hasPendingRecovery,
            zoneWasPurged: !enabled && snapshot.zoneReset == .purged)
    }

    public func journalUpdates() -> AsyncThrowingStream<MeetingSyncJournalStatus, Error> {
        meetingStore.observeMeetingSyncJournalStatus()
    }
}

private extension CloudMeetingSyncLifecycle {
    /// Consent is granted only after a purge is settled, or meetings from before
    /// it would be uploaded.
    func finishPendingZoneReset() async -> Bool {
        do {
            try await coordinator.finishPendingZoneReset()
            return true
        } catch {
            lifecycleFailure = .journalUnavailable
            return false
        }
    }

    func refreshAccountAndSynchronize(grantConsent: Bool) async -> CloudMeetingSyncStatus {
        guard await finishPendingZoneReset() else { return await currentStatus() }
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
            try await coordinator.updateAccount(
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
        await dropBlockedDriver()
        return await currentStatus()
    }

    /// The engine moved past events that were not recorded. A new one restores
    /// the last checkpoint and receives them again.
    func dropBlockedDriver() async {
        guard await !delegate.canSend() else { return }
        await driver?.cancel()
        driver = nil
        // The purge itself can make the cycle fail, and it already explains it.
        if await transportStore.currentSnapshot().zoneReset == .purged {
            lifecycleFailure = nil
        }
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
            try await coordinator.finishPendingZoneReset()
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

    /// Ordinary sync goes first so that a failed or paused recovery never holds
    /// back the user's own edits.
    func runRecoveryAndSync(
        driver: any CloudMeetingSyncEngineDriving,
        expectedAccountFingerprint: String
    ) async {
        do {
            try await driver.synchronize()
            guard await delegate.lastFailure() == nil else { return }
            guard let queuedRewrites = try await recover(
                driver: driver,
                expectedAccountFingerprint: expectedAccountFingerprint)
            else { return }
            if queuedRewrites > 0 { try await driver.synchronize() }
            let hasMoreRewrites = try await !coordinator.nextRewriteBatch().isEmpty
            let hasMoreReuploads = try await coordinator.hasUnstagedReuploads()
            canContinueRecovery = hasMoreRewrites || hasMoreReuploads
        } catch {
            lifecycleFailure = Self.failure(for: error, fallback: .synchronizationFailed)
        }
    }

    /// Returns how many rewrites are ready to send, or nil when recovery must
    /// wait: capture has priority, sync was paused, or a failure was reported.
    func recover(
        driver: any CloudMeetingSyncEngineDriving,
        expectedAccountFingerprint account: String
    ) async throws -> Int? {
        guard await coordinator.canContinueRecovery(for: account) else { return nil }
        let completed = await transportStore.currentSnapshot().fullFetchCompletedVersion ?? 0
        if completed < CloudMeetingRecordCodec.currentRecoveryVersion {
            guard try await driver.recoverAllRecords(expectedAccountFingerprint: account) == .completed,
                  await coordinator.canContinueRecovery(for: account),
                  await delegate.lastFailure() == nil
            else { return nil }
            try await transportStore.markFullFetchCompleted(
                version: CloudMeetingRecordCodec.currentRecoveryVersion)
        }
        let retryIDs = await transportStore.eligibleUndecodableMeetingIDs(
            currentAppVersion: currentAppVersion,
            at: Date())
        // CloudKit refuses requests for more than a few hundred records.
        for start in stride(from: 0, to: retryIDs.count, by: 50) {
            guard await coordinator.canContinueRecovery(for: account) else { return nil }
            try await driver.recoverRecords(
                for: Array(retryIDs[start...].prefix(50)),
                expectedAccountFingerprint: account)
        }
        guard await coordinator.canContinueRecovery(for: account) else { return nil }
        return try await coordinator.queueLegacyAssetRewrites()
    }

    func hasPendingRecovery(_ snapshot: CloudMeetingSyncSnapshot) async throws -> Bool {
        guard snapshot.isTransportReady else { return false }
        if (snapshot.fullFetchCompletedVersion ?? 0) < CloudMeetingRecordCodec.currentRecoveryVersion {
            return true
        }
        // Backoff is ignored: it can end while a recording holds recovery back.
        let hasRetries = snapshot.undecodableRecords.contains {
            CloudMeetingSyncStateStore.hasRetriesLeft($0, currentAppVersion: currentAppVersion)
        }
        if hasRetries { return true }
        if try await !coordinator.waitingRewrites().isEmpty { return true }
        if try await !meetingStore.pendingMeetingSyncReuploads().isEmpty { return true }
        return try await !coordinator.legacyAssetRewriteCandidates().isEmpty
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
        guard enabled else {
            if state.lifecycleFailure != nil || state.delegateFailed { return .failed }
            return snapshot.zoneReset == .purged ? .paused : .localOnly
        }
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
