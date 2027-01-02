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

    /// What one account's copies were stored as says nothing about another's.
    /// Cleared on both sides of the switch: before, so an interrupted one is
    /// repeated; after, for a format recorded in between.
    func updateAccount(status: CloudSyncAccountStatus, fingerprint: String?) async throws {
        let scope = await transportStore.currentSnapshot().accountScopeFingerprint
        let isNewScope = status == .available && scope != fingerprint
        if isNewScope { try await meetingStore.forgetMeetingSyncEncryption() }
        try await transportStore.updateAccount(status: status, fingerprint: fingerprint)
        if isNewScope { try await meetingStore.forgetMeetingSyncEncryption() }
    }

    /// Meetings a rewrite may replace: the current account's zone holds their
    /// record and this version can read it. Empty after an account change.
    func meetingsReadableInZone() async -> Set<MeetingID> {
        let snapshot = await transportStore.currentSnapshot()
        return Set(snapshot.recordMetadata.map(\.meetingID))
            .subtracting(snapshot.undecodableRecords.map(\.meetingID))
    }

    func legacyAssetRewriteCandidates() async throws -> [MeetingID] {
        let readable = await meetingsReadableInZone()
        return try await meetingStore.meetingsNeedingSyncRewrite().filter(readable.contains)
    }

    /// One batch at a time: uploads that iCloud refuses must not pile up.
    func queueLegacyAssetRewrites(limit: Int = 5) async throws -> Int {
        guard try await meetingStore.pendingMeetingSyncRewrites().isEmpty else { return 0 }
        let batch = Array(try await legacyAssetRewriteCandidates().prefix(limit))
        try await meetingStore.queueMeetingSyncRewrite(meetingIDs: batch)
        return batch.count
    }

    /// The protected queue survives an account change, so a rewrite is checked
    /// where it is uploaded rather than where it was queued.
    func withdrawUnsendableRewrites() async throws {
        let readable = await meetingsReadableInZone()
        let unsendable = try await meetingStore.pendingMeetingSyncRewrites()
            .filter { !readable.contains($0) }
        for meetingID in unsendable {
            try await transportStore.discardAttempt(for: meetingID)
        }
        try await meetingStore.withdrawMeetingSyncRewrites(meetingIDs: unsendable)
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
        return .undecodable(reason)
    }
}
