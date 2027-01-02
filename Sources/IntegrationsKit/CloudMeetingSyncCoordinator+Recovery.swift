import CloudKit
import Foundation
import PortavozCore
import StorageKit

extension CloudMeetingSyncCoordinator {
    func canContinueRecovery(for accountFingerprint: String) async -> Bool {
        let snapshot = await transportStore.currentSnapshot()
        return snapshot.isTransportReady
            && snapshot.currentAccountFingerprint == accountFingerprint
            && shouldProceed(at: .admission)
    }

    /// A new account, or this one after its state was removed, starts without
    /// the other scope's rewrites and proven formats. Local edits stay queued.
    /// Runs before the switch is stored, so an interrupted one is repeated.
    func updateAccount(status: CloudSyncAccountStatus, fingerprint: String?) async throws {
        let scope = await transportStore.currentSnapshot().accountScopeFingerprint
        if status == .available, scope != fingerprint {
            try await withdrawRewrites(meetingStore.pendingMeetingSyncRewrites())
            try await meetingStore.forgetMeetingSyncEncryption()
        }
        try await transportStore.updateAccount(status: status, fingerprint: fingerprint)
    }

    /// A deleted record must not come back, and one this version cannot read
    /// would refuse the upload every time.
    func legacyAssetRewriteCandidates() async throws -> [MeetingID] {
        let snapshot = await transportStore.currentSnapshot()
        let readable = Set(snapshot.recordMetadata.map(\.meetingID))
            .subtracting(snapshot.undecodableRecords.map(\.meetingID))
        return try await meetingStore.meetingsNeedingSyncRewrite().filter(readable.contains)
    }

    /// One batch at a time: uploads that iCloud refuses must not pile up.
    func queueLegacyAssetRewrites(limit: Int = 5) async throws -> Int {
        guard try await meetingStore.pendingMeetingSyncRewrites().isEmpty else { return 0 }
        let scope = await transportStore.currentSnapshot().accountScopeFingerprint
        let batch = Array(try await legacyAssetRewriteCandidates().prefix(limit))
        try await meetingStore.queueMeetingSyncRewrite(meetingIDs: batch)
        // The account may have changed since the candidates were read.
        guard await transportStore.currentSnapshot().accountScopeFingerprint == scope else {
            try await withdrawRewrites(batch)
            return 0
        }
        return batch.count
    }

    private func withdrawRewrites(_ meetingIDs: [MeetingID]) async throws {
        for meetingID in meetingIDs {
            try await transportStore.discardAttempt(for: meetingID)
        }
        try await meetingStore.withdrawMeetingSyncRewrites(meetingIDs: meetingIDs)
    }

    /// The stored digest may come from a version that encoded fewer fields.
    /// The edit's own time tells that apart from a reused generation number.
    /// Its format stays unproven: this Mac may lack those fields, so it must
    /// not replace the record with its own copy.
    func replayDecision(for envelope: MeetingSyncEnvelope) async throws -> CloudSyncReplayDecision {
        do {
            return try await transportStore.replayDecision(
                for: envelope,
                localDeviceID: localDeviceID)
        } catch CloudMeetingTransportError.generationCollision {
            guard try await meetingStore.holdsEdit(of: envelope) else {
                throw CloudMeetingTransportError.generationCollision
            }
            return .ignoreDuplicate
        }
    }

    /// Files a record that CloudKit named but did not deliver.
    func recordUndeliveredRecord(
        _ recordID: CKRecord.ID,
        at date: Date = Date()
    ) async throws {
        guard let meetingID = CloudMeetingRecordCodec.meetingID(from: recordID) else { return }
        try await transportStore.recordUndecodableRecord(
            meetingID: meetingID,
            reason: .other,
            observedAppVersion: currentAppVersion,
            at: date)
    }

    /// The engine's change token moves past this record even though it was not
    /// applied, so the ID must be kept or the meeting never arrives.
    func recordUndecodable(
        meetingID: MeetingID,
        error: Error,
        at date: Date
    ) async throws -> CloudMeetingFetchResult {
        let isUnsupported = error is MeetingSyncUnsupportedVersionError
            || (error as? CloudMeetingRecordCodecError) == .unsupportedFormat
        let reason: CloudSyncUndecodableReason = isUnsupported ? .unsupportedVersion : .other
        try await transportStore.recordUndecodableRecord(
            meetingID: meetingID,
            reason: reason,
            observedAppVersion: currentAppVersion,
            at: date)
        if try await meetingStore.pendingMeetingSyncRewrites().contains(meetingID) {
            try await withdrawRewrites([meetingID])
        }
        return .undecodable(reason)
    }
}
