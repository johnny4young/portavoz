import Foundation
import PortavozCore
import StorageKit
import XCTest

final class CrossProcessDatabaseRefreshTests: XCTestCase {
    func testExternalDarwinNotificationTriggersLibraryObservationRefresh() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-cross-proc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let dbURL = directory.appendingPathComponent("shared.sqlite")
        let notificationName = "app.portavoz.test.store.\(UUID().uuidString)"
        let readerStore = try MeetingStore(databaseURL: dbURL)
        let writerStore = try MeetingStore(databaseURL: dbURL)
        writerStore.enableExternalChangePosting(notificationName: notificationName)

        let monitor = ExternalDatabaseChangeMonitor(
            store: readerStore,
            notificationName: notificationName,
            coalesceInterval: 0.02)
        monitor.start()
        defer { monitor.stop() }

        let initialReady = expectation(description: "initial empty library snapshot emitted before external write")
        let seenExternalMeeting = expectation(description: "library observation sees external CLI meeting")
        let observerTask = Task {
            var sawInitial = false
            for try await snapshot in readerStore.observeLibraryMeetings() {
                if !sawInitial {
                    sawInitial = true
                    XCTAssertFalse(snapshot.rows.contains { $0.meeting.title == "Imported from CLI" })
                    initialReady.fulfill()
                    continue
                }
                if snapshot.rows.contains(where: { $0.meeting.title == "Imported from CLI" }) {
                    seenExternalMeeting.fulfill()
                    break
                }
            }
        }
        defer { observerTask.cancel() }

        await fulfillment(of: [initialReady], timeout: 5)

        let cliMeeting = Meeting(
            title: "Imported from CLI",
            startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        try await writerStore.save(cliMeeting)

        await fulfillment(of: [seenExternalMeeting], timeout: 5)
    }

    func testDataVersionFallbackRefreshesWithoutNotification() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-dataversion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let dbURL = directory.appendingPathComponent("fallback.sqlite")
        let readerStore = try MeetingStore(databaseURL: dbURL)
        let writerStore = try MeetingStore(databaseURL: dbURL)

        let meeting = Meeting(title: "Initial Title", startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        try await readerStore.save(meeting)

        let monitor = ExternalDatabaseChangeMonitor(
            store: readerStore,
            notificationName: "app.portavoz.test.unused.\(UUID().uuidString)",
            coalesceInterval: 0.02)
        // Baseline data_version on the reader connection.
        let initialChanged = await monitor.refreshIfExternalChangeDetected()
        XCTAssertFalse(initialChanged)

        let initialReady = expectation(description: "initial summary snapshot emitted before external write")
        let seenSummary = expectation(description: "detail observation sees external summary via data_version fallback")
        let observerTask = Task {
            var sawInitial = false
            for try await snapshot in readerStore.observeMeetingReviewSummary(meeting.id) {
                if !sawInitial {
                    sawInitial = true
                    XCTAssertNil(snapshot)
                    initialReady.fulfill()
                    continue
                }
                if snapshot?.draft.markdown.contains("CLI summary body") == true {
                    seenSummary.fulfill()
                    break
                }
            }
        }
        defer { observerTask.cancel() }

        await fulfillment(of: [initialReady], timeout: 5)

        // Write from the second pool without posting any Darwin notification.
        let draft = SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "CLI summary body",
            actionItems: [])
        try await writerStore.saveSummary(draft)

        let refreshed = await monitor.refreshIfExternalChangeDetected()
        XCTAssertTrue(refreshed)
        await fulfillment(of: [seenSummary], timeout: 5)

        // A second check with no further external writes returns false.
        let secondCheck = await monitor.refreshIfExternalChangeDetected()
        XCTAssertFalse(secondCheck)
    }
}
