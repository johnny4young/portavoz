import CloudKit
import Foundation
import PortavozCore
import StorageKit

public enum CloudMeetingFetchResult: Equatable, Sendable {
    case applied(MeetingSyncRemoteApplyResult)
    case deferred(localGeneration: Int)
    case blockedCorrectionConflict(localGeneration: Int)
    case ignoredOwnDevice
    case ignoredDuplicate
}

enum CloudInitialSeedPreparationResult: Equatable, Sendable {
    case notRequested
    case paused(processedCount: Int)
    case prepared(processedCount: Int)
}

/// Coordinates the deterministic transport state with StorageKit's journal
/// and replay boundary. It does not create a CKContainer or start network work.
public actor CloudMeetingSyncCoordinator {
    private static let initialSeedWorkload = ResourceWorkloadDescriptor(
        workloadClass: .maintenance,
        kind: .librarySync,
        operation: .execute)

    private let meetingStore: MeetingStore
    private let transportStore: CloudMeetingSyncStateStore
    private let localDeviceID: UUID
    private let initialSeedBatchSize: Int
    private let maintenanceGate: DurableMaintenanceGate

    public init(
        meetingStore: MeetingStore,
        transportStore: CloudMeetingSyncStateStore,
        localDeviceID: UUID,
        initialSeedBatchSize: Int = 100,
        maintenanceGate: DurableMaintenanceGate = .unrestricted
    ) {
        precondition(initialSeedBatchSize > 0)
        self.meetingStore = meetingStore
        self.transportStore = transportStore
        self.localDeviceID = localDeviceID
        self.initialSeedBatchSize = initialSeedBatchSize
        self.maintenanceGate = maintenanceGate
    }

    @discardableResult
    public func stagePendingChanges(
        limit: Int = 100,
        at date: Date = Date()
    ) async throws -> [CKRecord.ID] {
        let changes = try await meetingStore.pendingMeetingSyncChanges(limit: limit)
        for change in changes {
            try await stagePendingChange(change, at: date)
        }
        return await transportStore.readyRecordIDs(at: date)
            .sorted { $0.recordName < $1.recordName }
    }

    public func encodedRecord(
        for recordID: CKRecord.ID,
        at date: Date = Date()
    ) async throws -> CloudMeetingEncodedRecord? {
        try await transportStore.encodedRecord(for: recordID, at: date)
    }

    /// Explicit opt-in writes only durable account-scoped intent. Preparation
    /// runs separately so capture policy can pause before the first storage
    /// read without losing the user's request.
    @discardableResult
    public func requestInitialSeed(at date: Date = Date()) async throws -> Bool {
        try await transportStore.requestInitialSeed(at: date)
    }

    /// Advances the existing-library seed through bounded committed batches.
    /// Storage publishes each batch before the opaque cursor, so replay after
    /// a crash is idempotent and never skips a meeting.
    func prepareInitialSeed(
        at date: Date = Date()
    ) async throws -> CloudInitialSeedPreparationResult {
        var snapshot = await transportStore.currentSnapshot()
        guard snapshot.initialSeedState == .requested else {
            return .notRequested
        }
        if snapshot.initialSeedPreparedAt != nil {
            return shouldProceed(at: .admission)
                ? .prepared(processedCount: 0)
                : .paused(processedCount: 0)
        }
        guard shouldProceed(at: .admission) else {
            return .paused(processedCount: 0)
        }

        var processedCount = 0
        while true {
            let batch = try await meetingStore.markMeetingsForInitialSync(
                after: snapshot.initialSeedCursorMeetingID,
                limit: initialSeedBatchSize)
            processedCount += batch.processedCount
            if let lastMeetingID = batch.lastMeetingID {
                try await transportStore.recordInitialSeedProgress(
                    through: lastMeetingID)
            }
            if batch.isComplete {
                try await transportStore.markInitialSeedPrepared(at: date)
                _ = try await completeInitialSeedIfDrained(at: date)
                return shouldProceed(at: .checkpoint)
                    ? .prepared(processedCount: processedCount)
                    : .paused(processedCount: processedCount)
            }
            guard shouldProceed(at: .checkpoint) else {
                return .paused(processedCount: processedCount)
            }
            snapshot = await transportStore.currentSnapshot()
        }
    }

    @discardableResult
    public func completeInitialSeedIfDrained(at date: Date = Date()) async throws -> Bool {
        let snapshot = await transportStore.currentSnapshot()
        if snapshot.initialSeedState == .complete { return true }
        guard snapshot.initialSeedState == .requested,
              snapshot.initialSeedPreparedAt != nil,
              snapshot.attempts.isEmpty,
              try await meetingStore.pendingMeetingSyncChanges(limit: 1).isEmpty
        else { return false }
        try await transportStore.markInitialSeedComplete(at: date)
        return true
    }

    /// Returns true when a newer exact generation for the same record still
    /// needs admission after CKSyncEngine settles this save callback.
    @discardableResult
    public func handleSavedRecord(
        _ record: CKRecord,
        at date: Date = Date()
    ) async throws -> Bool {
        try await settlingOutgoingAsset(of: record) {
            try await settleSavedRecord(record, at: date)
        }
    }

    private func settleSavedRecord(
        _ record: CKRecord,
        at date: Date
    ) async throws -> Bool {
        let envelope = try await transportStore.envelope(from: record)
        if await transportStore.deferredReplayBlocksOutgoing(
            for: envelope.meetingID) {
            return try await transportStore.completeSend(
                of: envelope,
                savedRecord: record)
        }
        let change = MeetingSyncChange(
            meetingID: envelope.meetingID,
            generation: envelope.generation,
            changedAt: envelope.changedAt,
            isDeleted: Self.isDeletion(envelope))
        try await meetingStore.acknowledgeMeetingSync(change)
        try await transportStore.completeSend(of: envelope, savedRecord: record)
        try await completeInitialSeedIfDrained(at: date)
        return await transportStore.hasOutgoingAttempt(for: envelope.meetingID)
    }

    public func handleFetchedRecord(
        _ record: CKRecord,
        at date: Date = Date()
    ) async throws -> CloudMeetingFetchResult {
        let envelope = try await transportStore.envelope(from: record)
        switch try await transportStore.replayDecision(
            for: envelope,
            localDeviceID: localDeviceID) {
        case .ignoreOwnDevice:
            try await transportStore.rememberRecord(record)
            return .ignoredOwnDevice
        case .ignoreDuplicate:
            try await transportStore.rememberRecord(record)
            return .ignoredDuplicate
        case .ignoreStale:
            return .ignoredDuplicate
        case .apply:
            break
        }

        let result = try await meetingStore.applyRemoteMeetingSyncEnvelope(envelope)
        switch result {
        case .localChangePending(let generation):
            try await transportStore.stageDeferredReplay(envelope, from: record)
            return .deferred(localGeneration: generation)
        case .correctionConflict:
            return try await handleCorrectionConflict(
                envelope: envelope,
                record: record,
                at: date)
        case .applied:
            try await transportStore.completeReplay(
                of: envelope,
                from: record,
                discardOutgoing: true)
            return .applied(result)
        case .deletionWon:
            try await transportStore.completeReplay(
                of: envelope,
                from: record,
                discardOutgoing: true)
            return .applied(result)
        }
    }

    @discardableResult
    public func handleFailedRecord(
        _ record: CKRecord,
        error: Error,
        at date: Date = Date()
    ) async throws -> CloudSyncFailureResolution {
        try await settlingOutgoingAsset(of: record) {
            try await resolveFailedRecord(record, error: error, at: date)
        }
    }

    /// CloudKit is done reading the sent file once it reports any outcome, but
    /// handling that outcome still decodes it.
    private func settlingOutgoingAsset<Outcome: Sendable>(
        of record: CKRecord,
        _ handleOutcome: () async throws -> Outcome
    ) async throws -> Outcome {
        do {
            let outcome = try await handleOutcome()
            await transportStore.settleOutgoingAsset(of: record)
            return outcome
        } catch {
            await transportStore.settleOutgoingAsset(of: record)
            throw error
        }
    }

    private func resolveFailedRecord(
        _ record: CKRecord,
        error: Error,
        at date: Date
    ) async throws -> CloudSyncFailureResolution {
        let failure = CloudSyncFailureClassifier.classify(error)
        if failure.recovery == .pauseForUserDeletedZone {
            try await handleZonePurged(at: date)
            return CloudSyncFailureResolution(
                category: .terminal,
                shouldRetry: false,
                didPurgeZone: true)
        }
        let envelope = try await transportStore.envelope(from: record)
        if failure.recovery == .forgetRecordAndRetry {
            try await transportStore.forgetRecord(record.recordID)
            try await transportStore.markFailure(
                for: envelope,
                category: .transient,
                serverRetryAfter: failure.retryAfter,
                at: date)
            return CloudSyncFailureResolution(
                category: .transient,
                shouldRetry: true)
        }
        if failure.category == .serverConflict,
           let resolution = try await resolveServerConflict(
               record: record, envelope: envelope, error: error, at: date) {
            return resolution
        }
        try await transportStore.markFailure(
            for: envelope,
            category: failure.category,
            serverRetryAfter: failure.retryAfter,
            at: date)
        return CloudSyncFailureResolution(
            category: failure.category,
            shouldRetry: failure.category != .terminal)
    }

    private func resolveServerConflict(
        record: CKRecord,
        envelope: MeetingSyncEnvelope,
        error: Error,
        at date: Date
    ) async throws -> CloudSyncFailureResolution? {
        // A conflict record can arrive without its asset or in a newer format.
        // Back off then, and let fetchChanges deliver the complete record.
        guard let serverRecord = CloudSyncFailureClassifier.serverRecord(from: error),
              let serverEnvelope = try? await transportStore.envelope(from: serverRecord)
        else { return nil }
        let serverMatchesOutgoing = try Self.samePayload(
            record: record,
            envelope: envelope,
            serverRecord: serverRecord,
            serverEnvelope: serverEnvelope)
        let fetchResult = try await handleFetchedRecord(serverRecord, at: date)
        switch fetchResult {
        case .applied(.deletionWon):
            return CloudSyncFailureResolution(category: .serverConflict, shouldRetry: false)
        case .applied(.applied):
            try await transportStore.discardAttempt(for: envelope.meetingID)
            return CloudSyncFailureResolution(category: .serverConflict, shouldRetry: false)
        case .ignoredOwnDevice where serverMatchesOutgoing,
             .ignoredDuplicate where serverMatchesOutgoing:
            _ = try await settleSavedRecord(serverRecord, at: date)
            return CloudSyncFailureResolution(category: .serverConflict, shouldRetry: false)
        case .blockedCorrectionConflict:
            return CloudSyncFailureResolution(category: .serverConflict, shouldRetry: false)
        case .applied(.localChangePending),
             .applied(.correctionConflict),
             .deferred,
             .ignoredOwnDevice,
             .ignoredDuplicate:
            return nil
        }
    }

    public func handleFetchedRecordDeletion(_ recordID: CKRecord.ID) async throws {
        // Portavoz deletion is an authenticated encrypted tombstone save. A
        // physical CloudKit deletion has no payload and cannot delete local
        // content; it only invalidates the saved change tag.
        try await transportStore.forgetRecord(recordID)
    }

    private static func isDeletion(_ envelope: MeetingSyncEnvelope) -> Bool {
        if case .delete = envelope.mutation { return true }
        return false
    }

    /// Re-evaluates protected remote work before admitting a local generation.
    /// Compatible correction histories are merged into the newest local
    /// generation. A competing correction lane keeps both exact payloads but
    /// blocks the local save until the user restores one lane.
    private func stagePendingChange(
        _ candidate: MeetingSyncChange,
        at date: Date
    ) async throws {
        if let deferred = try await transportStore.deferredEnvelope(
            for: candidate.meetingID) {
            switch try await meetingStore.applyRemoteMeetingSyncEnvelope(deferred) {
            case .correctionConflict:
                _ = try await blockCurrentLocalGeneration(
                    for: candidate.meetingID,
                    at: date)
                return
            case .deletionWon:
                try await transportStore.markReplayApplied(deferred)
                try await transportStore.discardDeferredReplay(
                    for: candidate.meetingID)
                try await transportStore.discardAttempt(for: candidate.meetingID)
                return
            case .applied:
                try await transportStore.markReplayApplied(deferred)
                try await transportStore.discardDeferredReplay(
                    for: candidate.meetingID)
                try await transportStore.discardAttempt(for: candidate.meetingID)
            case .localChangePending:
                try await transportStore.releaseDeferredReplayBlock(
                    for: candidate.meetingID)
            }
        }

        guard let current = try await meetingStore.pendingMeetingSyncChange(
            for: candidate.meetingID)
        else {
            try await transportStore.discardAttempt(for: candidate.meetingID)
            return
        }
        try await stage(current, at: date)
    }

    /// Marks the meeting before reading it, so a merge either sees the mark and
    /// refuses, or changes the generation and this upload starts over.
    private func stage(_ change: MeetingSyncChange, at date: Date) async throws {
        try await meetingStore.markMeetingSyncStaged(change.meetingID, at: date)
        let envelope = try await meetingStore.meetingSyncEnvelope(
            for: change,
            sourceDeviceID: localDeviceID)
        _ = try await transportStore.stage(envelope, at: date)
    }

    private func handleCorrectionConflict(
        envelope: MeetingSyncEnvelope,
        record: CKRecord,
        at date: Date
    ) async throws -> CloudMeetingFetchResult {
        try await transportStore.stageDeferredReplay(
            envelope,
            from: record,
            blocksOutgoing: true)
        if let generation = try await blockCurrentLocalGeneration(
            for: envelope.meetingID,
            at: date) {
            return .blockedCorrectionConflict(localGeneration: generation)
        }
        // The pending local change cleared between apply and stage; retry once
        // now that the stale blocking replay has been removed.
        let retry = try await meetingStore.applyRemoteMeetingSyncEnvelope(envelope)
        switch retry {
        case .applied:
            try await transportStore.completeReplay(
                of: envelope, from: record, discardOutgoing: true)
            return .applied(retry)
        case .deletionWon:
            try await transportStore.completeReplay(
                of: envelope, from: record, discardOutgoing: true)
            return .applied(retry)
        case .localChangePending(let generation):
            try await transportStore.stageDeferredReplay(envelope, from: record)
            return .deferred(localGeneration: generation)
        case .correctionConflict:
            throw CloudMeetingTransportError.invalidState(
                "correction conflict has no pending local generation")
        }
    }

    private func blockCurrentLocalGeneration(
        for meetingID: MeetingID,
        at date: Date
    ) async throws -> Int? {
        guard let current = try await meetingStore.pendingMeetingSyncChange(
            for: meetingID)
        else {
            // If the pending local change disappeared mid-race, release the
            // orphaned blocking replay instead of stranding this meeting.
            try await transportStore.discardDeferredReplay(for: meetingID)
            try await transportStore.discardAttempt(for: meetingID)
            return nil
        }
        try await stage(current, at: date)
        return current.generation
    }

    private func shouldProceed(
        at phase: ResourceGovernorEvaluationPhase
    ) -> Bool {
        maintenanceGate.disposition(
            for: Self.initialSeedWorkload,
            phase: phase) == .proceed
    }

    private static func samePayload(
        record: CKRecord,
        envelope: MeetingSyncEnvelope,
        serverRecord: CKRecord,
        serverEnvelope: MeetingSyncEnvelope
    ) throws -> Bool {
        if let localDigest = CloudMeetingRecordCodec.payloadSHA256(of: record),
           let serverDigest = CloudMeetingRecordCodec.payloadSHA256(of: serverRecord) {
            return localDigest == serverDigest
        }
        let firstDigest = MeetingSyncEnvelopeCodec.sha256(
            try MeetingSyncEnvelopeCodec.encode(envelope))
        let secondDigest = MeetingSyncEnvelopeCodec.sha256(
            try MeetingSyncEnvelopeCodec.encode(serverEnvelope))
        return firstDigest == secondDigest
    }
}

extension CloudMeetingSyncCoordinator {
    public func handleZoneDisappeared(at date: Date = Date()) async throws {
        try await transportStore.handleZoneDisappeared(at: date)
        try await meetingStore.resetMeetingSyncForDeletedZone(at: date)
        try await transportStore.clearPendingZoneReset()
    }

    public func handleZonePurged(at date: Date = Date()) async throws {
        try await transportStore.handleZonePurged(at: date)
        try await meetingStore.resetMeetingSyncForPurgedZone(at: date)
        try await transportStore.clearPendingZoneReset()
    }

    public func replayPendingZoneResetIfNeeded(at date: Date = Date()) async throws {
        guard let pending = await transportStore.currentSnapshot().pendingZoneReset else {
            return
        }
        switch pending {
        case .deleted:
            try await meetingStore.resetMeetingSyncForDeletedZone(at: date)
        case .purged:
            try await meetingStore.resetMeetingSyncForPurgedZone(at: date)
        }
        try await transportStore.clearPendingZoneReset()
    }

    public func markZoneRecreated() async throws {
        try await transportStore.markZoneRecreated()
    }
}
