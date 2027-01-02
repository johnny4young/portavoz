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

    func queueLegacyAssetRewrites(limit: Int = 5) async throws -> Int {
        let batch = try await nextRewriteBatch(limit: limit)
        try await meetingStore.queueMeetingSyncRewrite(meetingIDs: batch)
        return batch.count
    }

    /// Empty while an earlier rewrite waits, so uploads refused for the whole
    /// account do not pile up. A few records refused on their own are left
    /// behind; a full batch of them points to a wider cause.
    func nextRewriteBatch(limit: Int = 5) async throws -> [MeetingID] {
        guard try await waitingRewrites().isEmpty,
              try await meetingStore.pendingMeetingSyncRewrites().count < limit
        else { return [] }
        return Array(try await legacyAssetRewriteCandidates().prefix(limit))
    }

    /// Only for uploads that sync could send now. A date for one that is held
    /// back never advances, so it would wake sync over and over.
    func nextUploadRetry(_ snapshot: CloudMeetingSyncSnapshot) async throws -> Date? {
        guard snapshot.isTransportReady else { return nil }
        var held: [MeetingID] = []
        if !shouldProceed(at: .admission) {
            guard snapshot.initialSeedState != .requested else { return nil }
            held = try await meetingStore.pendingMeetingSyncRewrites()
        }
        return snapshot.attempts
            .filter { $0.phase == .retryWaiting && !held.contains($0.meetingID) }
            .compactMap(\.nextRetryAt)
            .min()
    }

    func waitingRewrites() async throws -> [MeetingID] {
        let rejected = Set(await transportStore.currentSnapshot().attempts
            .filter { $0.phase == .blocked && $0.isRecordRejected == true }
            .map(\.meetingID))
        return try await meetingStore.pendingMeetingSyncRewrites()
            .filter { !rejected.contains($0) }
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

    /// A digest stored by an earlier version can differ because that version
    /// dropped fields it did not know. Applying the same edit again fills them
    /// in; storage keeps any pending local change.
    func replayDecision(for envelope: MeetingSyncEnvelope) async throws -> CloudSyncReplayDecision {
        do {
            return try await transportStore.replayDecision(
                for: envelope,
                localDeviceID: localDeviceID)
        } catch CloudMeetingTransportError.generationCollision {
            guard try await meetingStore.holdsEdit(of: envelope) else {
                throw CloudMeetingTransportError.generationCollision
            }
            return .apply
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
