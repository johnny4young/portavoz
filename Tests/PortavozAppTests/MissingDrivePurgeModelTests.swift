import ApplicationKit
import Foundation
import PortavozCore
import Testing
@testable import portavoz_app

@MainActor
@Suite(.serialized)
struct MissingDrivePurgeModelTests {
    @Test
    func rootDisplayLabelUsesVolumeNameAndKeepsRawPathOtherwise() {
        #expect(RecordingRootDisplay.label(for: "/Volumes/BackupDrive/Portavoz") == "BackupDrive")
        #expect(RecordingRootDisplay.label(for: "/Volumes/External") == "External")
        #expect(RecordingRootDisplay.label(for: "/Users/me/Recordings") == "/Users/me/Recordings")
    }

    @Test
    func purgePromptsTextOnlyAndDismissesBeforeSurfacingThrownBackupError() async {
        let meeting = Meeting(title: "Old Call", startedAt: Date())
        let entry = LibraryTrashItem(meeting: meeting, deletedAt: Date().addingTimeInterval(-35 * 86_400))
        let client = MissingDriveLibraryClientStub()
        client.status = TrashDriveStatus(waitingForDriveCount: 1, unavailableRootPath: "/Volumes/Backup/Portavoz")
        client.purgeResults = [
            .success(.audioRootUnavailable(path: "/Volumes/Backup/Portavoz")),
            .failure(AudioImportQueueError.preMigrationBackupsRemain)
        ]
        let model = LibraryModel(client: client, searchDelay: .zero)

        await model.send(.refreshTrashDriveStatus)
        #expect(model.state.trashWaitingForDriveCount == 1)
        #expect(model.state.trashUnavailableRootPath == "/Volumes/Backup/Portavoz")

        await model.send(.purge(entry))
        #expect(model.state.pendingTextOnlyPurge == .init(entry: entry, unavailableRootPath: "/Volumes/Backup/Portavoz"))
        #expect(model.state.lastActionError == nil)

        await model.send(.cancelTextOnlyPurge)
        #expect(model.state.pendingTextOnlyPurge == nil)
        #expect(client.purgeCalls.count == 1)

        client.purgeResults.insert(.success(.audioRootUnavailable(path: "/Volumes/Backup/Portavoz")), at: 0)
        await model.send(.purge(entry))
        #expect(model.state.pendingTextOnlyPurge != nil)

        await model.send(.confirmTextOnlyPurge)
        #expect(model.state.pendingTextOnlyPurge == nil)
        #expect(model.state.lastActionError == AudioImportQueueError.preMigrationBackupsRemain.localizedDescription)
        #expect(client.purgeCalls.last == true)
    }

    @Test
    func coordinatorCoalescesOverlappingTriggersAndRetriesWhenBusy() async throws {
        var runCount = 0
        var gate: CheckedContinuation<Void, Never>?
        let shouldReturnBusy = false

        let coordinator = PendingAudioRemovalCoordinator(retryDelay: .milliseconds(40)) {
            runCount += 1
            if runCount == 1 {
                await withCheckedContinuation { continuation in
                    gate = continuation
                }
                return .init(wasBusy: shouldReturnBusy)
            }
            if runCount == 2 {
                return .init(wasBusy: true)
            }
            return .init(wasBusy: false)
        }
        defer { coordinator.stop() }

        coordinator.trigger()
        await Task.yield()
        coordinator.trigger()
        coordinator.trigger()
        gate?.resume()
        gate = nil

        await coordinator.waitForIdle()
        // Run 1 coalesced triggers 2 & 3 into run 2; run 2 returned busy so retry schedules run 3.
        #expect(runCount == 2)
        #expect(coordinator.lastRetryScheduledCount == 1)

        try await Task.sleep(for: .milliseconds(120))
        await coordinator.waitForIdle()
        #expect(runCount == 3)
    }
}

@MainActor
private final class MissingDriveLibraryClientStub: LibraryModelClient {
    var status: TrashDriveStatus = .clear
    var purgeResults: [Result<PurgeMeetingOutcome, Error>] = []
    private(set) var purgeCalls: [Bool] = []

    func observeLibrary() -> AsyncStream<LibraryUpdate> { AsyncStream { $0.finish() } }
    func observeLibrarySearch(_ query: String) -> AsyncThrowingStream<[LibrarySearchHit], Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func renameLibraryMeeting(_ meeting: Meeting) async throws {}
    func setLibraryActionItem(_ id: UUID, done: Bool) async throws {}
    func deleteLibraryMeeting(_ id: MeetingID) async throws {}
    func restoreLibraryMeeting(_ id: MeetingID) async throws {}
    func purgeLibraryMeeting(
        _ entry: LibraryTrashItem,
        allowTextOnlyWhenRootUnavailable: Bool
    ) async throws -> PurgeMeetingOutcome {
        purgeCalls.append(allowTextOnlyWhenRootUnavailable)
        guard !purgeResults.isEmpty else { return .purged }
        return try purgeResults.removeFirst().get()
    }
    func trashDriveStatus() async -> TrashDriveStatus { status }
    func enqueueLibraryAudio(_ urls: [URL]) async throws {}
    func importLibraryFile(
        _ url: URL,
        progress: @escaping @MainActor (String) -> Void
    ) async throws -> MeetingID { MeetingID() }
    func libraryAgenda() -> LibraryModel.Agenda? { nil }
    func requestLibraryCalendarAccess() async {}
    func buildLibraryBrief(for event: UpcomingEvent) async -> MeetingBrief? { nil }
    func libraryBriefLines(for event: UpcomingEvent) async throws -> MeetingBriefLines? { nil }
    func observeLibraryBriefSource(
        for event: UpcomingEvent
    ) -> AsyncThrowingStream<MeetingBriefLines.SourceState?, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func libraryTodayVoices(
        at now: Date,
        events: [UpcomingEvent],
        later: [UpcomingEvent]
    ) async throws -> TodayVoices {
        .init(day: DateInterval(start: now, duration: 0), now: now, meetings: [], events: [], people: [:])
    }
    func libraryTodayWork(_ request: LoadTodayWork.Request) async throws -> TodayWork {
        TodayWork(positions: [:], sources: [:])
    }
    func pendingLibraryAutomations() async -> Int { 0 }
    func librarySuggestionsToReview() async -> Int? { 0 }
}
