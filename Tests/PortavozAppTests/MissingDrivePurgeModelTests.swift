import ApplicationKit
import Foundation
import PortavozCore
@testable import StorageKit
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
        let (startedStream, startedContinuation) = AsyncStream<Void>.makeStream()

        let coordinator = PendingAudioRemovalCoordinator(retryDelay: .milliseconds(40)) {
            runCount += 1
            if runCount == 1 {
                await withCheckedContinuation { continuation in
                    gate = continuation
                    startedContinuation.yield()
                    startedContinuation.finish()
                }
                return .init(wasBusy: false)
            }
            if runCount == 2 {
                return .init(wasBusy: true)
            }
            return .init(wasBusy: false)
        }
        defer { coordinator.stop() }

        coordinator.trigger()
        for await _ in startedStream { break }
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

    @Test
    func staleTrashDriveStatusDoesNotOverwriteNewerStatus() async {
        let client = MissingDriveLibraryClientStub()
        let firstStarted = AsyncStream<Void>.makeStream()
        let firstGate = AsyncStream<Void>.makeStream()
        var callIndex = 0
        client.statusHandler = {
            callIndex += 1
            if callIndex == 1 {
                firstStarted.continuation.yield()
                firstStarted.continuation.finish()
                for await _ in firstGate.stream { break }
                return TrashDriveStatus(waitingForDriveCount: 3, unavailableRootPath: "/Volumes/Old")
            }
            return TrashDriveStatus(waitingForDriveCount: 0, unavailableRootPath: nil)
        }
        let model = LibraryModel(client: client, searchDelay: .zero)

        let first = Task { _ = await model.send(.refreshTrashDriveStatus) }
        for await _ in firstStarted.stream { break }
        await model.send(.refreshTrashDriveStatus)
        #expect(model.state.trashWaitingForDriveCount == 0)

        firstGate.continuation.finish()
        await first.value
        #expect(model.state.trashWaitingForDriveCount == 0)
        #expect(model.state.trashUnavailableRootPath == nil)
    }

    @Test
    func expiredAudiolessAndFallbackMeetingsPurgeWhileCustomRootIsMissing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-561-app-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaultRoot = root.appendingPathComponent("default", isDirectory: true)
        let missingCustom = root.appendingPathComponent("disconnected-drive", isDirectory: true)
        try FileManager.default.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        let location = RecordingsLocation(defaultRoot: defaultRoot, markerURL: defaultRoot.appendingPathComponent("recordings-root.txt"))
        try missingCustom.path.write(to: location.markerURL, atomically: true, encoding: .utf8)

        let services = try AppServices(
            arguments: ["-use-temp-store"],
            environment: [
                "PORTAVOZ_UI_TEST_DATABASE_PATH": defaultRoot.appendingPathComponent("library.sqlite").path,
                "PORTAVOZ_AUDIO_ROOT": defaultRoot.path
            ])
        let store = services.store
        let old = Date().addingTimeInterval(-35 * 86_400)
        let audioless = Meeting(title: "No Audio", startedAt: old, audioDirectory: nil)
        let fallback = Meeting(title: "On Default", startedAt: old, audioDirectory: "Audio/fallback")
        let blocked = Meeting(title: "On Drive", startedAt: old, audioDirectory: "Audio/on-drive")
        let fallbackDir = defaultRoot.appendingPathComponent("Audio/fallback", isDirectory: true)
        try FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        try Data("caf".utf8).write(to: fallbackDir.appendingPathComponent("mic.caf"))
        for meeting in [audioless, fallback, blocked] {
            try await store.save(meeting)
            try await store.delete(meeting.id, at: old)
        }

        let outcome = await services.runPendingAudioRemovalAndExpiredPurgePass()
        let remaining = try await store.meetings(includeDeleted: true).map(\.id)
        #expect(remaining == [blocked.id])
        #expect(!FileManager.default.fileExists(atPath: fallbackDir.path))
        #expect(outcome.trashStatus?.waitingForDriveCount == 1)
    }

    @Test
    func coordinatorCapsRetriesWithBackoffAndRefCountsObservers() async throws {
        var runCount = 0
        let coordinator = PendingAudioRemovalCoordinator(
            retryDelay: .milliseconds(10),
            maxRetryDelay: .milliseconds(40),
            maxRetries: 3
        ) {
            runCount += 1
            return .init(wasBusy: true)
        }
        defer { coordinator.stop() }

        coordinator.trigger()
        try await Task.sleep(for: .milliseconds(250))
        await coordinator.waitForIdle()
        #expect(coordinator.lastRetryScheduledCount == 3)
        #expect(runCount == 4)

        let (started, startedCont) = AsyncStream<Void>.makeStream()
        let (finished, finishedCont) = AsyncStream<Void>.makeStream()
        var cancelled = false
        let observed = PendingAudioRemovalCoordinator {
            startedCont.yield()
            startedCont.finish()
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                cancelled = true
            }
            finishedCont.yield()
            finishedCont.finish()
            return .init(wasBusy: false)
        }
        observed.beginObserving()
        observed.beginObserving()
        observed.trigger()
        for await _ in started { break }
        observed.endObserving()
        #expect(!cancelled)
        observed.endObserving()
        for await _ in finished { break }
        #expect(cancelled)
    }

    @Test
    func pendingAudioRemovalCountExcludesReferencedPathsCaseInsensitively() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-561-count-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let services = try AppServices(
            arguments: ["-use-temp-store"],
            environment: [
                "PORTAVOZ_UI_TEST_DATABASE_PATH": root.appendingPathComponent("library.sqlite").path,
                "PORTAVOZ_AUDIO_ROOT": root.path
            ])
        let live = Meeting(title: "Live", startedAt: Date(), audioDirectory: "Audio/KEEP-ME")
        try await services.store.save(live)
        try await services.store.database.write { db in
            for path in ["Audio/keep-me", "Audio/truly-pending"] {
                try db.execute(
                    sql: "INSERT INTO pendingAudioRemoval (relativeDirectory, requestedAt) VALUES (?, ?)",
                    arguments: [path, Date()])
            }
        }
        #expect(await services.pendingAudioRemovalCount() == 1)
    }
}

@MainActor
private final class MissingDriveLibraryClientStub: LibraryModelClient {
    var status: TrashDriveStatus = .clear
    var statusHandler: (@MainActor () async -> TrashDriveStatus)?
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
    func trashDriveStatus() async -> TrashDriveStatus {
        if let statusHandler { return await statusHandler() }
        return status
    }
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
