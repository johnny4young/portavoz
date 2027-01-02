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

    /// Only meetings with a record in the current account's zone: a library
    /// synced to another account must not upload here without an explicit seed.
    func legacyAssetRewriteCandidates() async throws -> [MeetingID] {
        let inCurrentZone = Set(
            await transportStore.currentSnapshot().recordMetadata.map(\.meetingID))
        return try await meetingStore.meetingsNeedingSyncRewrite()
            .filter(inCurrentZone.contains)
    }

    func queueLegacyAssetRewrites(limit: Int = 5) async throws -> Int {
        let batch = Array(try await legacyAssetRewriteCandidates().prefix(limit))
        try await meetingStore.queueMeetingSyncRewrite(meetingIDs: batch)
        return batch.count
    }

    /// Files a record that CloudKit named but did not deliver.
    func recordUndeliveredRecord(
        _ recordID: CKRecord.ID,
        at date: Date = Date()
    ) async throws {
        guard let meetingID = CloudMeetingRecordCodec.meetingID(from: recordID) else { return }
        let known = await transportStore.currentSnapshot().undecodableRecords
            .first { $0.meetingID == meetingID }
        guard known?.reason != .unsupportedVersion else { return }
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
