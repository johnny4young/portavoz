import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

@MainActor
final class AskDateFilterModelTests: XCTestCase {
    private static let week = AskDateRange(
        start: Date(timeIntervalSince1970: 1_798_416_000),
        end: Date(timeIntervalSince1970: 1_799_020_800))!

    private final class Client: AskModelClient {
        var scopes: [AskDateScope] = []
        var failsOnAllDates = false

        func searchAskMeetings(_: String, source _: AskSourceScope, limit _: Int) async throws -> [AskSearchResult] { [] }

        func answerAskMeetings(_ question: String, source _: AskSourceScope, limit _: Int) async throws -> AskMeetingAnswer {
            AskMeetingAnswer(question: question, generatedText: nil, citations: [])
        }

        func answerAskMeetings(
            _ question: String, source _: AskSourceScope, limit _: Int, dates: AskDateScope,
            onEvidence _: @escaping AskEvidenceReceiver, onAnswer _: @escaping AskAnswerReceiver
        ) async throws -> AskMeetingAnswer {
            scopes.append(dates)
            if dates == .allDates, failsOnAllDates { throw AskSourcePolicyError.sourceEvidenceMismatch }
            var answer = AskMeetingAnswer(question: question, generatedText: nil, citations: [])
            answer.dateRange = dates == .automatic ? AskDateFilterModelTests.week : nil
            return answer
        }

        func answerAskNotes(
            _ question: String, limit _: Int, dates: AskDateScope, onEvidence _: @escaping AskNoteEvidenceReceiver
        ) async throws -> AskNoteAnswer {
            scopes.append(dates)
            var answer = AskNoteAnswer(
                question: question, generatedText: nil, citations: [], generationOutcome: .insufficientEvidence)
            answer.dateRange = dates == .automatic ? AskDateFilterModelTests.week : nil
            return answer
        }
    }

    private func settle(_ isBusy: () -> Bool) async {
        for _ in 0..<1_000 where isBusy() { await Task.yield() }
        XCTAssertFalse(isBusy())
    }

    func testSearchingAllDatesReplacesTheAnswerAndKeepsTheDraft() async {
        for mode in [AskModel.SourceMode.library, .notes] {
            let client = Client()
            let model = AskModel(client: client)
            model.selectSourceMode(mode)
            model.updateDraft("Pricing this week?")
            model.submit()
            await settle { model.state.isAsking }
            XCTAssertEqual(model.state.exchanges.map(\.dateRange), [Self.week])

            model.updateDraft("next question")
            model.searchAllDates(for: model.state.exchanges[0])
            await settle { model.state.isAsking }
            XCTAssertEqual(client.scopes, [.automatic, .allDates])
            XCTAssertEqual(model.state.exchanges.map(\.dateRange), [nil])
            XCTAssertEqual(model.state.exchanges.map(\.question), ["Pricing this week?"])
            XCTAssertEqual(model.state.draft, "next question")
        }
    }

    func testSearchingAllDatesKeepsThePlaceInTheConversation() async {
        let model = AskModel(client: Client())
        for question in ["First?", "Second?"] {
            model.updateDraft(question)
            model.submit()
            await settle { model.state.isAsking }
        }
        model.searchAllDates(for: model.state.exchanges[0])
        await settle { model.state.isAsking }
        XCTAssertEqual(model.state.exchanges.map(\.question), ["First?", "Second?"])
        XCTAssertEqual(model.state.exchanges.map(\.dateRange), [nil, Self.week])
    }

    func testFailedSearchOfAllDatesKeepsTheDatedAnswer() async {
        let client = Client()
        client.failsOnAllDates = true
        let model = AskModel(client: client)
        model.updateDraft("Pricing this week?")
        model.submit()
        await settle { model.state.isAsking }
        model.searchAllDates(for: model.state.exchanges[0])
        await settle { model.state.isAsking }
        XCTAssertEqual(model.state.exchanges.map(\.dateRange), [Self.week, nil])
        XCTAssertEqual(model.state.exchanges.last?.generationOutcome, .failed)
    }

    func testPaletteSearchesAllDates() async {
        let client = Client()
        let palette = CommandPaletteModel(client: client)
        palette.updateQuery("Pricing this week?")
        palette.submit()
        await settle { palette.state.isAnswering }
        XCTAssertEqual(palette.state.answer?.dateRange, Self.week)
        palette.searchAllDates()
        await settle { palette.state.isAnswering }
        XCTAssertEqual(client.scopes, [.automatic, .allDates])
        XCTAssertNil(palette.state.answer?.dateRange)
    }

    func testPaletteKeepsTheDatedAnswerWhenAllDatesFail() async throws {
        let client = Client()
        client.failsOnAllDates = true
        let palette = CommandPaletteModel(client: client)
        palette.updateQuery("Pricing this week?")
        palette.submit()
        await settle { palette.state.isAnswering }
        let dated = try XCTUnwrap(palette.state.answer)
        palette.searchAllDates()
        await settle { palette.state.isAnswering }
        XCTAssertEqual(palette.state.answer?.text, dated.text)
        XCTAssertEqual(palette.state.answer?.dateRange, Self.week)
        XCTAssertNotNil(palette.state.answer?.wideSearchError)
    }

    func testCopiedMarkdownNamesTheDates() async throws {
        let dates = AskAnswerPresentation.dates(of: Self.week)
        XCTAssertTrue(
            AskEvidencePresentation.markdown(question: "Q", answer: "A", rows: [], dateRange: Self.week)
                .hasPrefix("> Q (\(dates))"))
        let palette = CommandPaletteModel(client: Client())
        palette.updateQuery("Pricing this week?")
        palette.submit()
        await settle { palette.state.isAnswering }
        XCTAssertTrue(try XCTUnwrap(palette.markdownAnswer()).contains(dates))
    }

    func testAnEmptyRangeNamesItsDates() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func dates(now: TimeInterval, _ locale: String) -> String {
            AskAnswerPresentation.dates(
                of: Self.week, now: Date(timeIntervalSince1970: now), calendar: calendar,
                locale: Locale(identifier: locale))
        }
        XCTAssertTrue(dates(now: 1_798_500_000, "en_US").contains("Dec 28, 2026"), dates(now: 1_798_500_000, "en_US"))
        XCTAssertTrue(dates(now: 1_798_500_000, "es_CO").contains("2027"))
        var empty = AskMeetingAnswer(question: "q", generatedText: nil, citations: [])
        empty.dateRange = Self.week
        XCTAssertTrue(AskAnswerPresentation.text(for: empty).contains(AskAnswerPresentation.dates(of: Self.week)))
    }
}
