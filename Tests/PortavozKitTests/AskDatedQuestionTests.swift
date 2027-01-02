import Foundation
import PortavozCore
import XCTest

final class AskDatedQuestionTests: XCTestCase {
    private func calendar(firstWeekday: Int = 2, zone: String = "America/Bogota") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    /// Reads a question and describes its range as "first day..last day".
    private func days(
        _ question: String,
        today: (Int, Int, Int) = (2026, 12, 30),
        hour: Int = 12,
        calendar: Calendar? = nil
    ) -> String? {
        let calendar = calendar ?? self.calendar()
        let now = calendar.date(from: DateComponents(year: today.0, month: today.1, day: today.2, hour: hour))!
        return AskDatedQuestion(question, now: now, calendar: calendar).filter.map {
            "\($0.range.start.isoDay(in: calendar))..\($0.range.end.addingTimeInterval(-1).isoDay(in: calendar))"
        }
    }

    func testReadsWhenTheMeetingTookPlace() {
        let expected: [(String, String)] = [
            ("What happened today?", "2026-12-30..2026-12-30"),
            ("¿Qué pasó hoy?", "2026-12-30..2026-12-30"),
            ("What did I agree to yesterday?", "2026-12-29..2026-12-29"),
            ("¿Qué decidimos ayer?", "2026-12-29..2026-12-29"),
            ("What did I commit to this week?", "2026-12-28..2027-01-03"),
            ("Which decisions were made this week?", "2026-12-28..2027-01-03"),
            ("¿A qué me comprometí esta semana?", "2026-12-28..2027-01-03"),
            ("¿Qué decisiones se tomaron esta semana?", "2026-12-28..2027-01-03"),
            ("What did Ana say about pricing last week?", "2026-12-21..2026-12-27"),
            ("Last week, what did we decide about pricing?", "2026-12-21..2026-12-27"),
            ("¿Qué dijo Ana sobre precios la semana pasada?", "2026-12-21..2026-12-27"),
            ("¿Qué dijo Ana ayer?", "2026-12-29..2026-12-29"),
            ("What did I commit to about pricing last week?", "2026-12-21..2026-12-27"),
            ("La semana pasada, ¿qué decidimos sobre precios?", "2026-12-21..2026-12-27"),
            ("decisions from this month", "2026-12-01..2026-12-31"),
            ("Resume las reuniones del mes pasado", "2026-11-01..2026-11-30"),
            ("What did we discuss in the last 7 days?", "2026-12-23..2026-12-30"),
            ("¿Qué hablamos en los u\u{301}ltimos 15 días?", "2026-12-15..2026-12-30"),
            ("What did we discuss over the past 2 weeks?", "2026-12-16..2026-12-30"),
            ("What did we decide in November?", "2026-11-01..2026-11-30"),
            ("¿Qué decidimos en noviembre de 2025?", "2025-11-01..2025-11-30"),
            ("meetings in may", "2026-05-01..2026-05-31"),
            ("reuniones de noviembre", "2026-11-01..2026-11-30"),
            ("What was decided on 2026-12-03?", "2026-12-03..2026-12-03"),
            ("What have we decided since November?", "2026-11-01..2026-12-30"),
            ("¿Qué decidimos desde la semana pasada?", "2026-12-21..2026-12-30"),
            ("What was decided since 2026-12-03?", "2026-12-03..2026-12-30")
        ]
        for (question, range) in expected {
            XCTAssertEqual(days(question), range, question)
        }
    }

    /// A wrong range would hide the meeting with the answer, so the whole library is searched.
    func testAnyOtherUseOfADateGivesNoFilter() {
        let questions = [
            // Bounds and exclusions.
            "What did we decide prior to this week?", "decisiones anteriores a este mes",
            "What did we decide before the end of last month?", "¿Qué decidimos antes de finales del mes pasado?",
            "What did we decide since the start of November?", "¿Qué decidimos desde principios de noviembre?",
            "What did we decide before last week?", "¿Qué decidimos hasta hoy?", "What was said, excluding this week?",
            // Two dates.
            "What did we decide in April and May?", "What did we decide in February and March?",
            "¿Qué decidimos en abril y mayo?", "What did we decide on Monday and last week?",
            "How did pricing talk last month differ from this month?", "¿Qué se dijo ayer o el miércoles?",
            // Deadlines.
            "What is due in January?", "What did Ana say is due on 2026-12-31?", "What is due by the end of this week?",
            "What did we say is due this week?", "What did we discuss that is due this week?",
            "¿Qué tengo que entregar esta semana?", "¿Qué dijimos que hay que entregar esta semana?",
            "What did Ana promise to deliver this week?", "What do we need to discuss today?",
            "What are my commitments this week?",
            // Idioms.
            "What was decided as of today?", "What have we decided up to today?", "¿Qué decidimos hoy en día?",
            "¿Qué decidimos a día de hoy?", "What did we decide a week ago today?", "Who owns billing today?",
            "the day before yesterday", "¿Qué decidimos antes de ayer?",
            // Names, topics and events.
            "¿Qué dijo Ana sobre la propuesta de Julio?", "informe de Julio", "notas de Julio", "decisions from April",
            "presupuesto de marzo",
            "What did we decide about the launch in March?", "What did April say about pricing?",
            "What did we say may change?", "¿Qué decidimos del presupuesto de marzo de 2026?",
            "Who said 'ship it this week'?", "Who said the contract ends this week?",
            "What did we decide about today?",
            // Comparisons and events.
            "What did we decide compared to last month?", "¿Qué decidimos la semana anterior al lanzamiento?",
            "What did we decide in the last week of the sprint?", "Last week of the sprint, what did we decide?",
            "In March 2026 launch, what did we decide?",
            // Not readable, or not past.
            "What was decided on 2026-02-31?", "What was decided since 2027-05-01?", "What was decided on 2027-05-01?",
            "What did we decide next week?", "What did we decide in March 1999?",
            "What was decided on 20\u{FF12}\u{FF16}-12-03?", "What was decided on 2026-\u{661}\u{662}-03?",
            "What did we discuss in the last \u{FF11}\u{FF15} days?", "¿Qué hablamos en los últimos \u{661}\u{665} días?",
            "What did we decide in March 20\u{FF12}\u{FF15}?", "", "?"
        ]
        let now = Date(timeIntervalSince1970: 1_798_650_000)
        for question in questions {
            let read = AskDatedQuestion(question, now: now, calendar: calendar())
            XCTAssertNil(read.filter, question)
            XCTAssertEqual(read.text, question)
        }
    }

    func testWeekStartYearBoundaryAndTimeZone() {
        let sundayFirst = calendar(firstWeekday: 1)
        let week = "What happened this week?"
        XCTAssertEqual(days(week, today: (2027, 1, 3)), "2026-12-28..2027-01-03")
        XCTAssertEqual(days(week, today: (2027, 1, 3), calendar: sundayFirst), "2027-01-03..2027-01-09")
        XCTAssertEqual(days("What happened last week?", today: (2027, 1, 4)), "2026-12-28..2027-01-03")
        XCTAssertEqual(days("What happened last month?", today: (2027, 1, 31)), "2026-12-01..2026-12-31")
        XCTAssertEqual(days("What happened in December?", today: (2027, 1, 2)), "2026-12-01..2026-12-31")
        XCTAssertEqual(days("What happened in January?", today: (2027, 1, 2)), "2027-01-01..2027-01-31")

        // 23:30 in Bogotá is already the next day in UTC.
        XCTAssertEqual(days("What happened today?", hour: 23), "2026-12-30..2026-12-30")
        // The spring clock change makes this day 23 hours long.
        let madrid = calendar(zone: "Europe/Madrid")
        let now = madrid.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 12))!
        let range = AskDatedQuestion("What happened today?", now: now, calendar: madrid).filter?.range
        XCTAssertEqual(range.map { $0.end.timeIntervalSince($0.start) }, 23 * 3_600)
    }

    func testSplitsTheDateFromTheSearchedWords() {
        func read(_ question: String, _ scope: AskDateScope = .automatic) -> AskDatedQuestion {
            AskDatedQuestion(question, scope: scope, calendar: calendar())
        }
        XCTAssertEqual(read("What did I commit to this week?").text, "What did I commit to")
        XCTAssertEqual(read("La semana pasada, ¿qué decidimos sobre precios?").text, "¿qué decidimos sobre precios?")
        XCTAssertEqual(read("What did we say about pricing this week?", .allDates).text, "What did we say about pricing")
        XCTAssertNil(read("What did we say about pricing this week?", .allDates).filter)

        XCTAssertEqual(read("What did I commit to this week?").filter?.subject, .myCommitments)
        XCTAssertEqual(read("¿A qué me comprometí ayer?").filter?.subject, .myCommitments)
        XCTAssertEqual(read("What did Ana commit to this week?").filter?.subject, .anything)
        XCTAssertEqual(read("Which decisions were made this week?").filter?.subject, .decisions)
        XCTAssertEqual(read("¿Qué decisión tomamos ayer?").filter?.subject, .decisions)
        XCTAssertEqual(read("¿De qué todos hablamos ayer?").filter?.subject, .anything)
    }

    func testTopicKeepsShortNamesAndDropsQuestionWords() {
        XCTAssertEqual(AskQuestionWords.topic(of: "What did we decide about the SSO API and QA?"), ["sso", "api", "qa"])
        XCTAssertEqual(AskQuestionWords.topic(of: "What did I commit to about pricing?"), ["pricing"])
        XCTAssertEqual(AskQuestionWords.topic(of: "¿Qué decidimos?"), [])
        XCTAssertEqual(AskQuestionWords.topic(of: "WHAT DID WE DECIDE ABOUT PRICING?"), ["pricing"])
    }
}
