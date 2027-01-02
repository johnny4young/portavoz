import Foundation
import PortavozCore
import StorageKit

extension CloudMeetingSyncCoordinator {
    /// The zone is gone but nobody asked to remove the data, so the meetings it
    /// held are uploaded again.
    func handleZoneDeleted(at date: Date = Date()) async throws {
        try await transportStore.markZoneDeleted()
        try await finishPendingZoneReset(at: date)
    }

    /// The user removed the data, so nothing is uploaded until they ask again.
    func handleZonePurged(at date: Date = Date()) async throws {
        try await transportStore.markZonePurged()
        try await finishPendingZoneReset(at: date)
    }

    /// Only meetings the current account's zone held are touched: another
    /// account's copies are still where they were, and must not move here.
    func finishPendingZoneReset(at date: Date = Date()) async throws {
        let snapshot = await transportStore.currentSnapshot()
        guard let reset = snapshot.zoneReset, reset.isPending else { return }
        let meetingIDs = snapshot.recordMetadata.map(\.meetingID)
        if reset == .purging {
            try await meetingStore.settleMeetingSyncAfterPurge(copiesOf: meetingIDs, at: date)
        } else {
            try await meetingStore.requeueMeetingsMissingFromCloud(meetingIDs, at: date)
        }
        try await transportStore.finishZoneReset(at: date)
    }

    func forgetLostCopy(of meetingID: MeetingID, at date: Date) async throws {
        try await meetingStore.requeueMeetingsMissingFromCloud([meetingID], at: date)
        try await transportStore.forgetRecord(CloudMeetingRecordCodec.recordID(for: meetingID))
    }

    /// Whether another cycle would queue more of a large re-upload. Counting
    /// only meetings without an attempt keeps refused uploads from looping.
    func hasUnstagedReuploads() async throws -> Bool {
        guard shouldProceed(at: .admission) else { return false }
        let staged = Set(await transportStore.currentSnapshot().attempts.map(\.meetingID))
        let reuploads = Set(try await meetingStore.pendingMeetingSyncReuploads())
        return try await meetingStore.pendingMeetingSyncChanges().contains {
            reuploads.contains($0.meetingID) && !staged.contains($0.meetingID)
        }
    }

    /// What one account's zone held says nothing about another's.
    func leaveAccountScope() async throws {
        try await finishPendingZoneReset()
        let reuploads = try await meetingStore.pendingMeetingSyncReuploads()
        for meetingID in reuploads {
            try await transportStore.discardAttempt(for: meetingID)
        }
        try await meetingStore.withdrawMeetingSyncRewrites(meetingIDs: reuploads)
        try await meetingStore.forgetMeetingSyncEncryption()
    }
}
