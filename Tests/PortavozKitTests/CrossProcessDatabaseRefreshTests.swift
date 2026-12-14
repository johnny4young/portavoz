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
        let notificationName = "\(MeetingStore.externalChangeNotificationName).\(UUID().uuidString)"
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
        // Without a baseline the first check refreshes, then the version is known.
        let initialChanged = await monitor.refreshIfExternalChangeDetected()
        XCTAssertTrue(initialChanged)
        let baselineChanged = await monitor.refreshIfExternalChangeDetected()
        XCTAssertFalse(baselineChanged)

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

    func testNotificationRefreshesWhenTheBaselineAlreadyIncludesTheCommit() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("portavoz-baseline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let dbURL = directory.appendingPathComponent("shared.sqlite")
        let notificationName = "\(MeetingStore.externalChangeNotificationName).\(UUID().uuidString)"
        let readerStore = try MeetingStore(databaseURL: dbURL)
        let writerStore = try MeetingStore(databaseURL: dbURL)
        let changed = expectation(description: "external change reported")
        let monitor = ExternalDatabaseChangeMonitor(
            store: readerStore, notificationName: notificationName, coalesceInterval: 0.02,
            onExternalChange: { changed.fulfill() })
        defer { monitor.stop() }

        try await writerStore.save(Meeting(title: "Saved during launch", startedAt: .now))
        monitor.start()
        // The baseline read is the only other work on this writer.
        try await Task.sleep(for: .milliseconds(200))
        MeetingStore.postExternalChangeNotification(name: notificationName)

        await fulfillment(of: [changed], timeout: 5)
    }

    func testOnlyTheAppLibraryCountsAsTheDefaultDatabase() {
        let url = MeetingStore.defaultDatabaseURL
        XCTAssertTrue(MeetingStore.isDefaultDatabase(url))
        XCTAssertTrue(MeetingStore.isDefaultDatabase(
            url.deletingLastPathComponent().appendingPathComponent("../Portavoz/portavoz.sqlite")))
        XCTAssertFalse(MeetingStore.isDefaultDatabase(
            url.deletingLastPathComponent().appendingPathComponent("copy.sqlite")))
    }
}
