import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import ApplicationKit
@testable import portavoz_app

@MainActor
final class AskDateFilterModelTests: XCTestCase {
    private final class CountingProGate: ProAccessGate {
        var checkAccessCalls = 0
        func checkAccess(to feature: ProFeature, meetingID: MeetingID?) -> Bool {
            checkAccessCalls += 1
            return true
        }
        func checkChoice(of feature: ProFeature) -> Bool { true }
        func allowsFeatureLeftOn(_ feature: ProFeature) -> Bool { true }
        func admitsFeatureLeftOn(_ feature: ProFeature, meetingID: MeetingID) -> Bool { true }
        func earlyUserGrantEndIsPending(for surface: ProLeftOnSurface) -> Bool { false }
        func settleEarlyUserGrantEnd(for surface: ProLeftOnSurface) {}
    }

    private final class StubClient: AskModelClient {
        var meetingScopes: [AskDateScope] = []
        var noteScopes: [AskDateScope] = []
        var shouldFailAllTime = false
        let staleCommitment = CommitmentID()
        let freshCommitment = CommitmentID()
        var evidenceDelay: Duration = .zero
        var allTimeDelay: Duration = .zero
        var evidenceCallCount = 0

        let range = AskDateRange(
            kind: .thisWeek,
            startInclusive: Date(timeIntervalSince1970: 1_766_880_000),
            endExclusive: Date(timeIntervalSince1970: 1_767_484_800))!

        func searchAskMeetings(_ query: String, source: AskSourceScope, limit: Int) async throws -> [AskSearchResult] { [] }

        func answerAskMeetings(_ question: String, source: AskSourceScope, limit: Int) async throws -> AskMeetingAnswer {
            try await answerAskMeetings(question, source: source, limit: limit, dateScope: .auto, onEvidence: { _ in }, onAnswer: { _ in })
        }

        func answerAskMeetings(
            _ question: String,
            source: AskSourceScope,
            limit: Int,
            dateScope: AskDateScope,
            onEvidence: @escaping AskEvidenceReceiver,
            onAnswer: @escaping AskAnswerReceiver
        ) async throws -> AskMeetingAnswer {
            meetingScopes.append(dateScope)
            if dateScope == .allTime && allTimeDelay > .zero {
                try? await Task.sleep(for: allTimeDelay)
            }
            if dateScope == .allTime && shouldFailAllTime {
                throw NSError(domain: "test", code: 1)
            }
            let citation = AskCitation(
                segmentID: UUID(),
                meetingID: MeetingID(),
                meetingTitle: dateScope == .allTime ? "Old Archive" : "This Week",
                timestamp: 12,
                text: dateScope == .allTime ? "All dates hit." : "This week hit.")
            return AskMeetingAnswer(
                question: question,
                generatedText: dateScope == .allTime ? "All dates answer [1]." : "This week answer [1].",
                citations: [citation],
                generationOutcome: .generated,
                appliedDateRange: dateScope == .allTime ? nil : range)
        }

        func answerAskNotes(
            _ question: String,
            limit: Int,
            dateScope: AskDateScope,
            onEvidence: @escaping AskNoteEvidenceReceiver
        ) async throws -> AskNoteAnswer {
            noteScopes.append(dateScope)
            let citation = AskNoteCitation(
                noteID: UUID(),
                meetingID: MeetingID(),
                meetingTitle: dateScope == .allTime ? "All Notes" : "Week Note",
                author: .localUser,
                authoredAt: Date(timeIntervalSince1970: 1_767_000_000),
                timestamp: 4,
                text: "Note body.",
                provenance: .userContextItem)
            return AskNoteAnswer(
                question: question,
                generatedText: dateScope == .allTime ? "All notes [1]." : "Week note [1].",
                citations: [citation],
                generationOutcome: .generated,
                appliedDateRange: dateScope == .allTime ? nil : range)
        }

        func loadAskEvidence(_ citations: [AskCitation], answer: String?) async throws -> AskEvidence {
            evidenceCallCount += 1
            let call = evidenceCallCount
            if call == 1 && evidenceDelay > .zero {
                try? await Task.sleep(for: evidenceDelay)
            }
            return AskEvidence(
                rows: [],
                strips: [],
                openCommitments: [call == 1 ? staleCommitment : freshCommitment])
        }
    }

    func testAskModelRemoveDateFilterPreservesDraftSourceAndProSlot() async throws {
        let client = StubClient()
        let pro = CountingProGate()
        let model = AskModel(client: client)
        model.proAccess = pro

        model.updateDraft("What did I commit to this week?")
        model.submit()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(pro.checkAccessCalls, 1)
        XCTAssertEqual(model.state.exchanges.count, 1)
        XCTAssertNotNil(model.state.exchanges[0].appliedDateRange)

        // Switch source and type a draft before removing filter.
        model.selectSourceMode(.notes)
        model.updateDraft("unrelated draft")
        let id = model.state.exchanges[0].id
        model.removeDateFilter(for: id)
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertEqual(pro.checkAccessCalls, 1, "Dismissing chip must not spend another Pro slot")
        XCTAssertEqual(model.state.draft, "unrelated draft")
        XCTAssertEqual(model.state.exchanges[0].source, .library)
        XCTAssertNil(model.state.exchanges[0].appliedDateRange)
        XCTAssertEqual(model.state.exchanges[0].answer, "All dates answer [1].")
        XCTAssertEqual(client.meetingScopes, [.auto, .allTime])

        // Notes exchange also removes filter via notes client.
        model.updateDraft("Notes this week?")
        model.submit()
        try await Task.sleep(for: .milliseconds(80))
        let noteID = model.state.exchanges[1].id
        model.removeDateFilter(for: noteID)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(model.state.exchanges[1].appliedDateRange)
        XCTAssertEqual(model.state.exchanges[1].source, .notes)
        XCTAssertEqual(client.noteScopes, [.auto, .allTime])
    }

    func testStaleEvidenceCannotOverwriteReplacedExchangeAndFailureKeepsOld() async throws {
        let client = StubClient()
        client.evidenceDelay = .milliseconds(200)
        let model = AskModel(client: client)
        model.updateDraft("What did I commit to this week?")
        model.submit()
        try await Task.sleep(for: .milliseconds(40))
        let id = model.state.exchanges[0].id

        // Replace before first evidence call completes.
        model.removeDateFilter(for: id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.state.exchanges[0].evidence?.openCommitments, [client.freshCommitment])

        // Failed rerun keeps old exchange intact and surfaces error.
        let failClient = StubClient()
        failClient.shouldFailAllTime = true
        let failModel = AskModel(client: failClient)
        failModel.updateDraft("This week?")
        failModel.submit()
        try await Task.sleep(for: .milliseconds(60))
        let original = failModel.state.exchanges[0]
        failModel.removeDateFilter(for: original.id)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(failModel.state.exchanges[0].answer, original.answer)
        XCTAssertEqual(failModel.state.exchanges[0].appliedDateRange, original.appliedDateRange)
        XCTAssertFalse(failModel.state.rerunningExchangeIDs.contains(original.id))
        XCTAssertNotNil(failModel.state.dateFilterErrorByExchangeID[original.id])

        // Busy state is exposed while rerun is in flight and cleared on completion.
        let slowClient = StubClient()
        slowClient.allTimeDelay = .milliseconds(120)
        let slowModel = AskModel(client: slowClient)
        slowModel.updateDraft("This week?")
        slowModel.submit()
        try await Task.sleep(for: .milliseconds(40))
        let slowID = slowModel.state.exchanges[0].id
        slowModel.removeDateFilter(for: slowID)
        XCTAssertTrue(slowModel.state.rerunningExchangeIDs.contains(slowID))
        // Duplicate call while running is ignored.
        slowModel.removeDateFilter(for: slowID)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(slowModel.state.rerunningExchangeIDs.contains(slowID))
        XCTAssertNil(slowModel.state.dateFilterErrorByExchangeID[slowID])
        XCTAssertEqual(slowClient.meetingScopes, [.auto, .allTime])
    }

    func testCommandPaletteRemoveDateFilterDoesNotRechargePro() async throws {
        let client = StubClient()
        let pro = CountingProGate()
        let palette = CommandPaletteModel(client: client, proAccess: pro)
        palette.updateQuery("What did I commit to this week?")
        palette.submit()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(pro.checkAccessCalls, 1)
        XCTAssertNotNil(palette.state.answer?.appliedDateRange)

        palette.removeDateFilter()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(pro.checkAccessCalls, 1)
        XCTAssertNil(palette.state.answer?.appliedDateRange)
        XCTAssertEqual(palette.state.answer?.text, "All dates answer [1].")
        XCTAssertNil(palette.state.dateFilterError)
        XCTAssertEqual(client.meetingScopes, [.auto, .allTime])

        // Failed palette .allTime rerun preserves filtered answer and surfaces error.
        let failClient = StubClient()
        failClient.shouldFailAllTime = true
        let failPalette = CommandPaletteModel(client: failClient, proAccess: pro)
        failPalette.updateQuery("This week?")
        failPalette.submit()
        try await Task.sleep(for: .milliseconds(60))
        let originalPalette = failPalette.state.answer
        failPalette.removeDateFilter()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(failPalette.state.answer, originalPalette)
        XCTAssertFalse(failPalette.state.isAnswering)
        XCTAssertNotNil(failPalette.state.dateFilterError)
    }

    func testLegacyAskModelClientDefaultsFailClosedForExplicitRange() async throws {
        final class LegacyStub: AskModelClient {
            func searchAskMeetings(_ query: String, source: AskSourceScope, limit: Int) async throws -> [AskSearchResult] { [] }
            func answerAskMeetings(_ question: String, source: AskSourceScope, limit: Int) async throws -> AskMeetingAnswer {
                AskMeetingAnswer(question: question, generatedText: "unscoped", citations: [], generationOutcome: .generated)
            }
        }

        let legacy = LegacyStub()
        let range = AskDateRange(
            kind: .today,
            startInclusive: Date(timeIntervalSince1970: 1_766_966_400),
            endExclusive: Date(timeIntervalSince1970: 1_767_052_800))!
        do {
            _ = try await legacy.answerAskMeetings("q", source: .library, limit: 4, dateScope: .range(range), onEvidence: { _ in }, onAnswer: { _ in })
            XCTFail("Expected AskDateFilterPolicyError.dateRangeUnavailable for meetings")
        } catch let error as AskDateFilterPolicyError {
            XCTAssertEqual(error, .dateRangeUnavailable)
        }
        do {
            _ = try await legacy.answerAskNotes("q", limit: 4, dateScope: .range(range), onEvidence: { _ in })
            XCTFail("Expected AskDateFilterPolicyError.dateRangeUnavailable for notes")
        } catch let error as AskDateFilterPolicyError {
            XCTAssertEqual(error, .dateRangeUnavailable)
        }
    }
}
