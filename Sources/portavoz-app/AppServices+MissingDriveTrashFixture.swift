import Foundation
import PortavozCore

extension AppServices {
    func seedPostSummaryStateFixturesIfRequested(for meetingID: MeetingID) async {
        seedRunningRefineIfRequested(for: meetingID)
        seedJustRecordedIfRequested(for: meetingID)
        await seedMissingDriveTrashIfRequested()
    }

    /// Seeds one expired and one recent tombstone whose audio directories are
    /// absent from the active root so XCUITest exercises missing-drive Trash
    /// status and text-only purge confirmation without raw SQL.
    func seedMissingDriveTrashIfRequested() async {
        guard usesTemporaryMeetingStore,
              ProcessInfo.processInfo.arguments.contains("-seed-missing-drive-trash")
        else { return }
        let now = Date()
        let expired = Meeting(
            id: Self.seedMissingDriveExpiredMeetingID,
            title: "Expired missing drive",
            startedAt: now.addingTimeInterval(-45 * 86_400),
            endedAt: now.addingTimeInterval(-45 * 86_400 + 1_800),
            language: "en",
            audioDirectory: "Audio/\(Self.seedMissingDriveExpiredMeetingID.rawValue.uuidString)")
        let recent = Meeting(
            id: Self.seedMissingDriveRecentMeetingID,
            title: "Recent deleted meeting",
            startedAt: now.addingTimeInterval(-5 * 86_400),
            endedAt: now.addingTimeInterval(-5 * 86_400 + 1_200),
            language: "en",
            audioDirectory: "Audio/\(Self.seedMissingDriveRecentMeetingID.rawValue.uuidString)")
        try? await store.save(expired)
        try? await store.save(recent)
        try? await meetingLifecycle.delete(expired.id)
        try? await meetingLifecycle.delete(recent.id)
        try? await store.backdateDeletedMeeting(expired.id, to: now.addingTimeInterval(-35 * 86_400))
        try? await store.backdateDeletedMeeting(recent.id, to: now.addingTimeInterval(-2 * 86_400))
    }

    static let seedMissingDriveExpiredMeetingID = MeetingID(
        rawValue: UUID(uuidString: "56100000-0000-4000-8000-000000000001")!)
    static let seedMissingDriveRecentMeetingID = MeetingID(
        rawValue: UUID(uuidString: "56100000-0000-4000-8000-000000000002")!)
}
