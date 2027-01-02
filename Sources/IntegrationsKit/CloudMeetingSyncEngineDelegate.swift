import CloudKit
import Foundation

public enum CloudMeetingDelegateFailure: String, Equatable, Sendable {
    case statePersistence
    case accountTransition
    case databaseChange
    case recordPreparation
    case fetchedRecord
    case sentRecord
    case deletedRecord
}

typealias CloudZoneDeletion = (zoneID: CKRecordZone.ID, reason: CKDatabase.DatabaseChange.Deletion.Reason)

/// Thin CKSyncEngine adapter. It persists Apple's opaque state immediately and
/// forwards content to the deterministic coordinator; no conflict rule lives
/// in the callback switch.
public actor CloudMeetingSyncEngineDelegate: CKSyncEngineDelegate {
    private let coordinator: CloudMeetingSyncCoordinator
    private let transportStore: CloudMeetingSyncStateStore
    private var latestFailure: CloudMeetingDelegateFailure?
    /// The stored state no longer matches what the engine reported, so nothing
    /// more may be sent, applied or checkpointed in this cycle.
    private var blockingFailure: CloudMeetingDelegateFailure?

    public init(
        coordinator: CloudMeetingSyncCoordinator,
        transportStore: CloudMeetingSyncStateStore
    ) {
        self.coordinator = coordinator
        self.transportStore = transportStore
    }

    public func lastFailure() -> CloudMeetingDelegateFailure? {
        blockingFailure ?? latestFailure
    }

    /// False once a zone was purged or a reported change could not be recorded.
    func canSend() async -> Bool {
        let snapshot = await transportStore.currentSnapshot()
        return blockingFailure == nil
            && snapshot.isTransportReady
            && snapshot.zoneReset?.isPending != true
    }

    public func clearLastFailure() {
        latestFailure = nil
        blockingFailure = nil
    }

    public func canContinueRecovery(for accountFingerprint: String) async -> Bool {
        await coordinator.canContinueRecovery(for: accountFingerprint)
    }

    /// Returns false, without storing anything, once recovery must stop: sync
    /// was paused, the account changed or a recording started.
    public func handleRecovered(
        _ result: Result<CKRecord, Error>,
        for recordID: CKRecord.ID,
        account: String
    ) async -> Bool {
        guard await coordinator.canContinueRecovery(for: account) else { return false }
        do {
            switch result {
            case .success(let record):
                // Another kind of record is not a skipped meeting, so it must
                // not keep the recovery pass from finishing.
                guard record.recordType == CloudMeetingRecordCodec.recordType,
                      CloudMeetingRecordCodec.meetingID(from: recordID) != nil
                else { return true }
                _ = try await coordinator.handleFetchedRecord(record)
            case .failure(let error as CKError) where error.code == .unknownItem:
                try await coordinator.handleFetchedRecordDeletion(recordID)
            case .failure:
                try await coordinator.recordUndeliveredRecord(recordID)
            }
        } catch {
            latestFailure = .fetchedRecord
        }
        return true
    }

    public func restoredEngineState() async throws -> CKSyncEngine.State.Serialization? {
        try await transportStore.restoredEngineState()
    }

    public func grantConsent(
        for currentUser: CKRecord.ID,
        at date: Date = Date()
    ) async throws {
        let fingerprint = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: currentUser.recordName)
        try await transportStore.grantConsent(
            forAccountFingerprint: fingerprint,
            at: date)
    }

    @discardableResult
    public func requestInitialSeed(at date: Date = Date()) async throws -> Bool {
        try await coordinator.requestInitialSeed(at: date)
    }

    /// Explicitly stages StorageKit's current pending generations and admits
    /// only those exact record IDs into CKSyncEngine's state.
    @discardableResult
    public func preparePendingChanges(
        in syncEngine: CKSyncEngine,
        limit: Int = 100,
        at date: Date = Date()
    ) async throws -> Int {
        let recordIDs = try await coordinator.stagePendingChanges(limit: limit, at: date)
        let zone = CKRecordZone(zoneID: CloudMeetingRecordCodec.zoneID)
        let zoneChange = CKSyncEngine.PendingDatabaseChange.saveZone(zone)
        if !syncEngine.state.pendingDatabaseChanges.contains(zoneChange) {
            syncEngine.state.add(pendingDatabaseChanges: [zoneChange])
        }
        let pending = Set(syncEngine.state.pendingRecordZoneChanges)
        let changes = recordIDs
            .map(CKSyncEngine.PendingRecordZoneChange.saveRecord)
            .filter { !pending.contains($0) }
        syncEngine.state.add(pendingRecordZoneChanges: changes)
        return recordIDs.count
    }

    public func updateAccountStatus(
        _ status: CKAccountStatus,
        currentUser: CKRecord.ID?
    ) async throws {
        switch status {
        case .available:
            guard let currentUser else {
                throw CloudMeetingTransportError.invalidState(
                    "available CloudKit account requires a current user")
            }
            try await setAvailableAccount(currentUser)
        case .noAccount:
            try await coordinator.updateAccount(status: .signedOut, fingerprint: nil)
        case .restricted:
            try await coordinator.updateAccount(status: .restricted, fingerprint: nil)
        case .couldNotDetermine, .temporarilyUnavailable:
            try await coordinator.updateAccount(
                status: .temporarilyUnavailable,
                fingerprint: nil)
        @unknown default:
            try await coordinator.updateAccount(status: .unknown, fingerprint: nil)
        }
    }

    public func handleEvent(
        _ event: CKSyncEngine.Event,
        syncEngine: CKSyncEngine
    ) async {
        switch event {
        case .stateUpdate(let update):
            await handleStateUpdate {
                try await self.transportStore.persistEngineState(update.stateSerialization)
            }
        case .accountChange(let change):
            await handleAccountChange(change)
        case .fetchedDatabaseChanges(let changes):
            await handleZoneDeletions(
                changes.deletions.map { ($0.zoneID, $0.reason) },
                clearPendingChanges: { clearPendingEngineChanges(in: syncEngine) })
        case .sentDatabaseChanges(let changes):
            await handleZoneSaves(
                saved: changes.savedZones.map(\.zoneID),
                failed: changes.failedZoneSaves.map { ($0.zone.zoneID, $0.error) },
                clearPendingChanges: { clearPendingEngineChanges(in: syncEngine) })
        case .fetchedRecordZoneChanges(let changes):
            await handleFetchedRecords(
                modifications: changes.modifications.map(\.record),
                deletions: changes.deletions.map(\.recordID))
        case .sentRecordZoneChanges(let changes):
            let add = { syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord($0)]) }
            await handleSavedRecords(changes.savedRecords, addPendingSave: add)
            await handleFailedRecords(
                changes.failedRecordSaves.map { ($0.record, $0.error) },
                clearPendingChanges: { clearPendingEngineChanges(in: syncEngine) },
                addPendingSave: add,
                removePendingSave: { syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord($0)]) })
        case .willFetchChanges,
             .willFetchRecordZoneChanges,
             .didFetchRecordZoneChanges,
             .didFetchChanges,
             .willSendChanges,
             .didSendChanges:
            break
        @unknown default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard blockingFailure == nil else { return nil }
        let ready = Set(await transportStore.readyRecordIDs(at: Date()))
        let pendingIDs: [CKRecord.ID] = syncEngine.state.pendingRecordZoneChanges.compactMap { change -> CKRecord.ID? in
            guard context.options.scope.contains(change),
                  case .saveRecord(let recordID) = change,
                  ready.contains(recordID)
            else { return nil }
            return recordID
        }
        var records: [CKRecord] = []
        records.reserveCapacity(pendingIDs.count)
        for recordID in pendingIDs {
            do {
                if let encoded = try await coordinator.encodedRecord(for: recordID) {
                    records.append(encoded.record)
                }
            } catch {
                latestFailure = .recordPreparation
            }
        }
        guard !records.isEmpty else { return nil }
        return CKSyncEngine.RecordZoneChangeBatch(
            recordsToSave: records,
            atomicByZone: false)
    }
}

extension CloudMeetingSyncEngineDelegate {
    /// A checkpoint the engine saves past an event that was not recorded would
    /// hide that event forever, so it is skipped and the event arrives again.
    func handleStateUpdate(persist: () async throws -> Void) async {
        guard await canSend() else { return }
        do {
            try await persist()
        } catch {
            blockingFailure = .statePersistence
        }
    }

    func handleZoneDeletions(
        _ deletions: [CloudZoneDeletion],
        clearPendingChanges: () -> Void
    ) async {
        let reasons = deletions
            .filter { $0.zoneID == CloudMeetingRecordCodec.zoneID }
            .map(\.reason)
        let snapshot = await transportStore.currentSnapshot()
        guard !reasons.isEmpty, snapshot.isTransportReady, snapshot.zoneReset != .recreating else { return }
        if reasons.allSatisfy(Self.allowsReupload) {
            do {
                try await coordinator.handleZoneDeleted()
            } catch {
                blockingFailure = .databaseChange
            }
        } else {
            await purgeZone(clearPendingChanges: clearPendingChanges)
        }
    }

    /// An unknown reason is treated as a purge: asking again is safe, uploading
    /// data the user removed is not.
    static func allowsReupload(after reason: CKDatabase.DatabaseChange.Deletion.Reason) -> Bool {
        switch reason {
        case .deleted, .encryptedDataReset: true
        case .purged: false
        @unknown default: false
        }
    }

    private func purgeZone(clearPendingChanges: () -> Void) async {
        clearPendingChanges()
        // A late reply after Pause or an account change is not about this zone.
        guard await transportStore.currentSnapshot().isTransportReady else { return }
        do {
            try await coordinator.handleZonePurged()
        } catch {
            blockingFailure = .databaseChange
        }
    }

    func handleZoneSaves(
        saved: [CKRecordZone.ID],
        failed: [(zoneID: CKRecordZone.ID, error: Error)],
        clearPendingChanges: () -> Void
    ) async {
        if saved.contains(CloudMeetingRecordCodec.zoneID) {
            do {
                try await transportStore.markZoneRecreated()
            } catch {
                blockingFailure = .databaseChange
            }
        }
        let isPurged = failed.contains {
            $0.zoneID == CloudMeetingRecordCodec.zoneID
                && CloudSyncFailureClassifier.isPurgedZone($0.error)
        }
        if isPurged { await purgeZone(clearPendingChanges: clearPendingChanges) }
    }

    func handleFetchedRecords(modifications: [CKRecord], deletions: [CKRecord.ID]) async {
        guard await canSend() else { return }
        for record in modifications {
            do {
                _ = try await coordinator.handleFetchedRecord(record)
            } catch {
                latestFailure = .fetchedRecord
            }
        }
        for recordID in deletions {
            do {
                try await coordinator.handleFetchedRecordDeletion(recordID)
            } catch {
                latestFailure = .deletedRecord
            }
        }
    }

    func handleSavedRecords(_ records: [CKRecord], addPendingSave: (CKRecord.ID) -> Void) async {
        for record in records {
            do {
                if try await coordinator.handleSavedRecord(record) {
                    addPendingSave(record.recordID)
                }
            } catch {
                latestFailure = .sentRecord
                addPendingSave(record.recordID)
            }
        }
    }

    func handleFailedRecords(
        _ failures: [(record: CKRecord, error: Error)],
        clearPendingChanges: () -> Void,
        addPendingSave: (CKRecord.ID) -> Void,
        removePendingSave: (CKRecord.ID) -> Void
    ) async {
        if failures.contains(where: { CloudSyncFailureClassifier.isPurgedZone($0.error) }) {
            // The other failures no longer matter, and resolving a conflict now
            // would apply a record of the purged zone.
            await purgeZone(clearPendingChanges: clearPendingChanges)
            for failure in failures {
                await transportStore.settleOutgoingAsset(of: failure.record)
            }
            return
        }
        for failure in failures {
            let recordID = failure.record.recordID
            do {
                let resolution = try await coordinator.handleFailedRecord(
                    failure.record,
                    error: failure.error)
                if resolution.shouldRetry {
                    addPendingSave(recordID)
                } else {
                    removePendingSave(recordID)
                }
            } catch {
                latestFailure = .sentRecord
                addPendingSave(recordID)
            }
        }
    }
}

private extension CloudMeetingSyncEngineDelegate {
    func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange) async {
        do {
            switch change.changeType {
            case .signIn(let currentUser):
                try await setAvailableAccount(currentUser)
            case .signOut:
                try await coordinator.updateAccount(
                    status: .signedOut,
                    fingerprint: nil)
            case .switchAccounts(_, let currentUser):
                try await setAvailableAccount(currentUser)
            @unknown default:
                try await coordinator.updateAccount(
                    status: .unknown,
                    fingerprint: nil)
            }
        } catch {
            blockingFailure = .accountTransition
        }
    }

    func clearPendingEngineChanges(in syncEngine: CKSyncEngine) {
        let dbChanges = syncEngine.state.pendingDatabaseChanges
        if !dbChanges.isEmpty {
            syncEngine.state.remove(pendingDatabaseChanges: dbChanges)
        }
        let recordChanges = syncEngine.state.pendingRecordZoneChanges
        if !recordChanges.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: recordChanges)
        }
    }

    func setAvailableAccount(_ currentUser: CKRecord.ID) async throws {
        let fingerprint = CloudMeetingSyncStateStore.accountFingerprint(
            forCloudRecordName: currentUser.recordName)
        try await coordinator.updateAccount(
            status: .available,
            fingerprint: fingerprint)
    }
}
