import Foundation
import XCTest

@testable import ApplicationKit
@testable import PortavozCore

final class InsightsFindingsTests: XCTestCase {
    private func fact(
        _ label: String, day: Int, minutes: Double, hasDecision: Bool,
        hasSummary: Bool = true, transcript: String = ""
    ) -> InsightsFindings.MeetingFact {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let start = DateComponents(calendar: cal, year: 2026, month: 7, day: day, hour: 10).date!
        return InsightsFindings.MeetingFact(
            id: MeetingID(), startedAt: start, seconds: minutes * 60,
            hasSummary: hasSummary, hasDecision: hasDecision, transcript: transcript)
    }

    func testNoDecisionFlagsIdleMeetingsAndSumsTime() throws {
        let facts = [
            fact("decided", day: 14, minutes: 30, hasDecision: true),
            fact("idle-a", day: 15, minutes: 20, hasDecision: false),
            fact("idle-b", day: 16, minutes: 40, hasDecision: false),
        ]
        let finding = try XCTUnwrap(InsightsFindings.noDecision(facts))
        XCTAssertEqual(finding.count, 2)
        XCTAssertEqual(finding.totalSeconds, 60 * 60, accuracy: 0.5)  // 20 + 40 min
        // Most recent idle meeting drives the action (day 16).
        XCTAssertEqual(finding.mostRecent, facts[2].id)
    }

    func testNoDecisionIgnoresUnsummarizedMeetings() {
        // Two decision-less meetings, but neither is summarized yet — they're
        // unjudged, not failures, so nothing is flagged.
        let facts = [
            fact("a", day: 15, minutes: 20, hasDecision: false, hasSummary: false),
            fact("b", day: 16, minutes: 40, hasDecision: false, hasSummary: false),
        ]
        XCTAssertNil(InsightsFindings.noDecision(facts))
    }

    func testNoDecisionNeedsAtLeastTwoIdleMeetings() {
        let facts = [
            fact("decided", day: 14, minutes: 30, hasDecision: true),
            fact("idle", day: 15, minutes: 20, hasDecision: false),
        ]
        XCTAssertNil(InsightsFindings.noDecision(facts))
    }

    func testRecurringTopicsCountDistinctMeetingsAndRank() {
        let facts = [
            fact("m1", day: 12, minutes: 30, hasDecision: true, transcript: "el cluster Zephyr y QVTL"),
            fact("m2", day: 13, minutes: 30, hasDecision: true, transcript: "Zephyr otra vez, y Kepler"),
            fact("m3", day: 14, minutes: 30, hasDecision: true, transcript: "cerramos Zephyr con QVTL"),
        ]
        let topics = InsightsFindings.recurringTopics(facts, minMeetings: 2, limit: 3)
        // Zephyr in 3 meetings, QVTL in 2 — Kepler (1) is filtered out.
        XCTAssertEqual(topics.map(\.term), ["Zephyr", "QVTL"])
        XCTAssertEqual(topics.first?.count, 3)
        XCTAssertFalse(topics.contains { $0.term == "Kepler" })
    }

    func testRecurringTopicCountsATermOncePerMeeting() {
        let facts = [
            fact("m1", day: 12, minutes: 30, hasDecision: true, transcript: "QVTL QVTL QVTL"),
            fact("m2", day: 13, minutes: 30, hasDecision: true, transcript: "QVTL"),
        ]
        let topics = InsightsFindings.recurringTopics(facts, minMeetings: 2)
        XCTAssertEqual(topics.first?.count, 2)  // two meetings, not four occurrences
    }

    func testTopicTermShapes() {
        XCTAssertTrue(InsightsFindings.looksLikeTopic("QVTL"))  // acronym
        XCTAssertTrue(InsightsFindings.looksLikeTopic("WhisperKit"))  // CamelCase
        XCTAssertTrue(InsightsFindings.looksLikeTopic("Qord2M"))  // letter+digit
        XCTAssertTrue(InsightsFindings.looksLikeTopic("Zephyr"))  // proper-noun shape
        XCTAssertFalse(InsightsFindings.looksLikeTopic("the"))  // lowercase
        XCTAssertFalse(InsightsFindings.looksLikeTopic("OK"))  // stoplisted acronym
        XCTAssertFalse(InsightsFindings.looksLikeTopic("It's"))  // contraction, never a topic
    }

    func testRecurringTopicsIgnoreSentenceStarters() {
        // "Thank" is only ever a sentence-opener → not a topic. "Zephyr"
        // appears mid-sentence → a real proper-noun topic.
        let facts = [
            fact("m1", day: 12, minutes: 30, hasDecision: true,
                transcript: "We shipped Zephyr today. Thank you all."),
            fact("m2", day: 13, minutes: 30, hasDecision: true,
                transcript: "The Zephyr rollout is done. Thank you."),
        ]
        let topics = InsightsFindings.recurringTopics(facts, minMeetings: 2)
        XCTAssertEqual(topics.map(\.term), ["Zephyr"])
    }

    func testRecurringTopicsExcludeParticipantNames() {
        let facts = [
            fact("m1", day: 12, minutes: 30, hasDecision: true, transcript: "hoy Marta lidera Zephyr"),
            fact("m2", day: 13, minutes: 30, hasDecision: true, transcript: "otra vez Marta con Zephyr"),
        ]
        // "Marta" is a participant, not a topic — excluded; "Zephyr" stays.
        let topics = InsightsFindings.recurringTopics(facts, exclude: ["marta"], minMeetings: 2)
        XCTAssertEqual(topics.map(\.term), ["Zephyr"])
    }

    func testRecurringTopicMostRecentIsIndependentOfInputOrder() throws {
        let day12 = fact("m1", day: 12, minutes: 30, hasDecision: true, transcript: "el plan Zephyr")
        let day13 = fact("m2", day: 13, minutes: 30, hasDecision: true, transcript: "seguimos con Zephyr")
        let day14 = fact("m3", day: 14, minutes: 30, hasDecision: true, transcript: "cerramos Zephyr")
        let expectedOrder = [day14.id, day13.id, day12.id]

        for ordering in [
            [day14, day13, day12],
            [day12, day13, day14],
            [day13, day14, day12],
        ] {
            let topic = try XCTUnwrap(
                InsightsFindings.recurringTopics(ordering, minMeetings: 2).first)
            XCTAssertEqual(topic.term, "Zephyr")
            XCTAssertEqual(topic.mostRecent, day14.id)
            XCTAssertEqual(topic.meetingIDs, expectedOrder)
        }
    }

    func testRecurringTopicMostRecentTieBreaksDeterministically() throws {
        let a = fact("a", day: 14, minutes: 30, hasDecision: true, transcript: "el plan Zephyr")
        let b = fact("b", day: 14, minutes: 30, hasDecision: true, transcript: "el plan Zephyr")
        let expectedWinner = a.id.rawValue.uuidString > b.id.rawValue.uuidString ? a.id : b.id
        let expectedLoser = expectedWinner == a.id ? b.id : a.id

        let first = try XCTUnwrap(InsightsFindings.recurringTopics([a, b], minMeetings: 2).first)
        let second = try XCTUnwrap(InsightsFindings.recurringTopics([b, a], minMeetings: 2).first)
        XCTAssertEqual(first.mostRecent, expectedWinner)
        XCTAssertEqual(second.mostRecent, expectedWinner)
        XCTAssertEqual(first.meetingIDs, [expectedWinner, expectedLoser])
        XCTAssertEqual(second.meetingIDs, [expectedWinner, expectedLoser])
    }

    func testRecurringTopicCountsDuplicateMeetingIDOnce() throws {
        let original = fact("m1", day: 12, minutes: 30, hasDecision: true, transcript: "el plan Zephyr")
        let duplicateLater = InsightsFindings.MeetingFact(
            id: original.id,
            startedAt: original.startedAt.addingTimeInterval(3_600),
            seconds: original.seconds,
            hasSummary: true,
            hasDecision: true,
            transcript: "otra mención de Zephyr")

        XCTAssertTrue(InsightsFindings.recurringTopics([original, duplicateLater], minMeetings: 2).isEmpty)
        let topic = try XCTUnwrap(
            InsightsFindings.recurringTopics([original, duplicateLater], minMeetings: 1).first)
        XCTAssertEqual(topic.count, 1)
        XCTAssertEqual(topic.meetingIDs, [original.id])
    }

    func testRecurringTopicsExcludeWeekdaysMonthsAndLanguages() {
        let transcript = "on Monday and Friday in December using English and Spanish; Lunes, Miércoles, Diciembre, Inglés, Zephyr"
        let facts = [
            fact("m1", day: 14, minutes: 30, hasDecision: true, transcript: transcript),
            fact("m2", day: 13, minutes: 30, hasDecision: true, transcript: transcript),
            fact("m3", day: 12, minutes: 30, hasDecision: true, transcript: transcript),
        ]

        let topics = InsightsFindings.recurringTopics(facts, minMeetings: 2, limit: 3)
        XCTAssertEqual(topics.map(\.term), ["Zephyr"])
        XCTAssertEqual(topics.first?.mostRecent, facts[0].id)
    }

    func testRecurringTopicsExcludeFoldedNamesAndKeepDisplayAccents() throws {
        let facts = [
            fact("m1", day: 14, minutes: 30, hasDecision: true, transcript: "hoy José y marta revisan Bogotá"),
            fact("m2", day: 13, minutes: 30, hasDecision: true, transcript: "luego Jose y Marta viajan a Bogota"),
        ]

        let topics = InsightsFindings.recurringTopics(
            facts, exclude: ["Marta", "jose"], minMeetings: 2)
        let topic = try XCTUnwrap(topics.first)
        XCTAssertEqual(topics.count, 1)
        XCTAssertEqual(topic.term, "Bogotá")
        XCTAssertEqual(topic.count, 2)
    }
}
