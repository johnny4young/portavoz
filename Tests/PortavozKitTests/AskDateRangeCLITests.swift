import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import XCTest

@testable import PortavozCLIKit
@testable import StorageKit

final class AskDateRangeCLITests: XCTestCase {
    private func utcCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        cal.firstWeekday = 2
        return cal
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        utcCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private struct FakeAnswering: AskMeetingAnswering {
        func answer(question: String, citations: [AskCitation]) async throws -> String? {
            citations.isEmpty ? nil : "Grounded answer [1]."
        }
    }

    private struct UnavailableRuntime: SemanticEmbeddingRuntimeClient {
        var hasAvailableAssets: Bool { get async { false } }
        func semanticEmbeddingProfile() async -> SemanticEmbeddingProfile? { nil }
        func prepare(allowAssetDownload: Bool) async throws {}
        func withPreparedEmbedding<Result: Sendable>(
            allowAssetDownload: Bool,
            operation: @Sendable (any SemanticTextEmbedding) async throws -> Result
        ) async throws -> Result {
            throw CancellationError()
        }
    }

    func testDateRangeLineFormatsSameDayAndMultiDay() {
        let cal = utcCalendar()
        let singleDay = AskDateRange(
            kind: .today,
            startInclusive: utcDate(2026, 12, 30, 0),
            endExclusive: utcDate(2026, 12, 31, 0))!
        XCTAssertEqual(AskCommand.dateRangeLine(singleDay, calendar: cal), "Date filter: 2026-12-30")

        let multiDay = AskDateRange(
            kind: .thisWeek,
            startInclusive: utcDate(2026, 12, 28, 0),
            endExclusive: utcDate(2027, 1, 4, 0))!
        XCTAssertEqual(AskCommand.dateRangeLine(multiDay, calendar: cal), "Date filter: 2026-12-28 to 2027-01-03")
    }

    func testMCPAskToolPreservesUndatedOutputAndDisclosesDateRange() async throws {
        let store = try MeetingStore.inMemory()
        let now = utcDate(2026, 12, 30)
        let cal = utcCalendar()
        let meeting = Meeting(
            title: "Budget Review",
            startedAt: utcDate(2026, 12, 30, 9),
            endedAt: utcDate(2026, 12, 30, 10),
            language: "en")
        try await store.save(meeting)
        try await store.save([
            TranscriptSegment(
                meetingID: meeting.id,
                channel: .microphone,
                text: "Approved pricing budget today.",
                startTime: 10,
                endTime: 20,
                isFinal: true)
        ])

        let ask = AskMeetings(
            retrieval: LocalAskMeetingRetrieval(store: store, runtime: UnavailableRuntime()),
            answering: FakeAnswering(),
            now: { now },
            calendar: cal)
        let library = QueryMeetingLibrary.local(store: store)
        let tools = MeetingToolbox.tools(library: library, ask: ask)
        let askTool = try XCTUnwrap(tools.first(where: { $0.name == "ask" }))

        func callAsk(_ question: String) async throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["question": question])
            return try await askTool.handler(data)
        }

        let undatedPopulated = try await callAsk("pricing budget")
        XCTAssertFalse(undatedPopulated.contains("Date filter:"))
        XCTAssertTrue(undatedPopulated.hasPrefix("Grounded answer [1].\n\nSources:\n"))

        let undatedEmpty = try await callAsk("nonexistent topic zzz")
        XCTAssertEqual(undatedEmpty, "Nothing related found in the meeting library.")

        let datedPopulated = try await callAsk("pricing today")
        XCTAssertTrue(datedPopulated.hasPrefix("Date filter: "), "Got: \(datedPopulated)")
        XCTAssertTrue(datedPopulated.contains("Grounded answer [1].\n\nSources:\n"))

        let datedEmpty = try await callAsk("nonexistent yesterday")
        XCTAssertTrue(datedEmpty.hasPrefix("Date filter: "), "Got: \(datedEmpty)")
        XCTAssertTrue(datedEmpty.hasSuffix("\nNothing related found in the meeting library."))
    }
}
