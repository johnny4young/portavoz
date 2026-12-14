import Foundation
import GRDB
import PortavozCore
import XCTest

@testable import StorageKit

final class SpotlightIndexingLevelTests: XCTestCase {
    func testDamagedMeetingRowThrowsInsteadOfCrashing() async throws {
        let store = try MeetingStore.inMemory()
        try await store.save(Meeting(title: "Damaged", startedAt: Date()))
        try await store.database.write { db in
            try db.execute(sql: "UPDATE meeting SET startedAt = 'garbage'")
        }
        do {
            _ = try await store.meetings()
            XCTFail("a damaged date must surface as an error")
        } catch {}
    }

    func testSpotlightIndexSnapshotRespectsIndexingLevelsAndPerMeetingExclusion() async throws {
        let store = try MeetingStore.inMemory()
        let included = Meeting(
            title: "Product Roadmap",
            startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let excluded = Meeting(
            title: "Confidential HR Review",
            startedAt: Date(timeIntervalSince1970: 1_780_003_600),
            excludeFromSystemIndex: true)
        try await store.save(included)
        try await store.save(excluded)

        let speakerIncluded = Speaker(meetingID: included.id, label: "Speaker 1")
        let speakerExcluded = Speaker(meetingID: excluded.id, label: "Speaker 1")
        try await store.save([speakerIncluded, speakerExcluded])

        try await store.save([
            TranscriptSegment(
                meetingID: included.id,
                speakerID: speakerIncluded.id,
                channel: .system,
                text: "Transcript secret phrase alpha",
                startTime: 0,
                endTime: 5,
                isFinal: true),
            TranscriptSegment(
                meetingID: excluded.id,
                speakerID: speakerExcluded.id,
                channel: .system,
                text: "Private HR transcript phrase",
                startTime: 0,
                endTime: 5,
                isFinal: true)
        ])
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: included.id,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "Summary overview beta",
            actionItems: []))
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: excluded.id,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "Private HR summary",
            actionItems: []))

        let titleOnly = try await store.spotlightIndexSnapshot(level: .titleAndDate)
        XCTAssertEqual(titleOnly.meetings.map(\.meetingID), [included.id])
        XCTAssertEqual(titleOnly.meetings[0].contentDescription, "")

        let summaryOnly = try await store.spotlightIndexSnapshot(level: .titleAndSummary)
        XCTAssertEqual(summaryOnly.meetings.map(\.meetingID), [included.id])
        XCTAssertTrue(summaryOnly.meetings[0].contentDescription.contains("Summary overview beta"))
        XCTAssertFalse(summaryOnly.meetings[0].contentDescription.contains("Transcript secret phrase alpha"))

        let full = try await store.spotlightIndexSnapshot(level: .summaryAndTranscript)
        XCTAssertEqual(full.meetings.map(\.meetingID), [included.id])
        XCTAssertTrue(full.meetings[0].contentDescription.contains("Summary overview beta"))
        XCTAssertTrue(full.meetings[0].contentDescription.contains("Transcript secret phrase alpha"))

        // Toggling exclusion removes the meeting from Spotlight immediately.
        try await store.setExcludeFromSystemIndex(true, for: included.id)
        let afterExclude = try await store.spotlightIndexSnapshot(level: .summaryAndTranscript)
        XCTAssertTrue(afterExclude.meetings.isEmpty)

        // Re-including restores it.
        try await store.setExcludeFromSystemIndex(false, for: included.id)
        let afterInclude = try await store.spotlightIndexSnapshot(level: .titleAndSummary)
        XCTAssertEqual(afterInclude.meetings.map(\.meetingID), [included.id])
    }
}
