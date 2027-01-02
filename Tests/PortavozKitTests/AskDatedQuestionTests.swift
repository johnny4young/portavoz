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

    func testReadsEnglishAndSpanishExpressions() {
        let expected: [(String, String)] = [
            ("What happened today?", "2026-12-30..2026-12-30"),
            ("¿Qué pasó hoy?", "2026-12-30..2026-12-30"),
            ("yesterday's decisions", "2026-12-29..2026-12-29"),
            ("¿Qué decidimos ayer?", "2026-12-29..2026-12-29"),
            ("What did I commit to this week?", "2026-12-28..2027-01-03"),
            ("¿A qué me comprometí esta semana?", "2026-12-28..2027-01-03"),
            ("Who spoke last week?", "2026-12-21..2026-12-27"),
            ("¿Qué vimos la semana pasada?", "2026-12-21..2026-12-27"),
            ("¿Qué vimos esta semana pasada?", "2026-12-21..2026-12-27"),
            ("pricing this month", "2026-12-01..2026-12-31"),
            ("precios del mes pasado", "2026-11-01..2026-11-30"),
            ("hiring last year", "2025-01-01..2025-12-31"),
            ("contrataciones del an\u{0303}o pasado", "2025-01-01..2025-12-31"),
            ("budget in the last 7 days", "2026-12-23..2026-12-30"),
            ("presupuesto de los últimos 15 días", "2026-12-15..2026-12-30"),
            ("budget over the past 2 weeks", "2026-12-16..2026-12-30"),
            ("presupuesto del último mes", "2026-11-30..2026-12-30"),
            ("launch in November", "2026-11-01..2026-11-30"),
            ("lanzamiento en noviembre de 2025", "2025-11-01..2025-11-30"),
            ("launch in may", "2026-05-01..2026-05-31"),
            ("launch on 2026-12-03", "2026-12-03..2026-12-03"),
            ("changes since November", "2026-11-01..2026-12-30"),
            ("cambios desde la semana pasada", "2026-12-21..2026-12-30"),
            ("changes since 2026-12-03", "2026-12-03..2026-12-30")
        ]
        for (question, range) in expected {
            XCTAssertEqual(days(question), range, question)
        }
    }

    /// Guessing here would hide the meeting with the answer, so the whole library is searched.
    func testUnclearDatesGiveNoFilter() {
        for question in [
            "What did April say about pricing?", "What may have changed?", "We march on, right?",
            "changes before March 2026", "changes before last week", "the day before yesterday",
            "cambios antes de ayer", "cambios antes del mes pasado", "cambios hasta hoy",
            "What is due today?", "¿Qué tengo pendiente para hoy?", "What is planned for this week?",
            "growth this year compared to last year", "between yesterday and Monday",
            "ayer o el miércoles", "from last month to now", "de marzo a junio", "el 5 de marzo",
            "week of 2026-02-31", "changes since 2027-05-01", "the last day of the project", "next week", "launch in March 1999"
        ] {
            let read = AskDatedQuestion(question, now: Date(timeIntervalSince1970: 1_798_650_000), calendar: calendar())
            XCTAssertNil(read.filter, question)
            XCTAssertEqual(read.text, question)
        }
    }

    /// `\d` also matches these, but `Int` cannot read them.
    func testDigitsFromOtherScriptsGiveNoFilter() {
        for question in [
            "launch on 20\u{FF12}\u{FF16}-12-03", "launch on 20\u{662}\u{666}-12-03", "launch on 2026-\u{661}\u{662}-03",
            "budget in the last \u{FF11}\u{FF15} days", "presupuesto de los últimos \u{661}\u{665} días",
            "launch in March 20\u{FF12}\u{FF15}", "launch in March \u{FF12}\u{FF10}\u{FF12}\u{FF15}"
        ] {
            XCTAssertNil(days(question), question)
        }
        XCTAssertNil(days("launch on 2026-02-31"), "an impossible date must not roll over to March")
    }

    func testWeekStartYearBoundaryAndTimeZone() {
        let sundayFirst = calendar(firstWeekday: 1)
        XCTAssertEqual(days("this week", today: (2027, 1, 3)), "2026-12-28..2027-01-03")
        XCTAssertEqual(days("this week", today: (2027, 1, 3), calendar: sundayFirst), "2027-01-03..2027-01-09")
        XCTAssertEqual(days("last week", today: (2027, 1, 4)), "2026-12-28..2027-01-03")
        XCTAssertEqual(days("last month", today: (2027, 1, 31)), "2026-12-01..2026-12-31")
        XCTAssertEqual(days("in December", today: (2027, 1, 2)), "2026-12-01..2026-12-31")
        XCTAssertEqual(days("in January", today: (2027, 1, 2)), "2027-01-01..2027-01-31")

        // 23:30 in Bogotá is already the next day in UTC.
        XCTAssertEqual(days("today", hour: 23), "2026-12-30..2026-12-30")
        // The spring clock change makes this day 23 hours long.
        let madrid = calendar(zone: "Europe/Madrid")
        let now = madrid.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 12))!
        let range = AskDatedQuestion("today", now: now, calendar: madrid).filter?.range
        XCTAssertEqual(range.map { $0.end.timeIntervalSince($0.start) }, 23 * 3_600)
    }

    func testSplitsTheDateFromTheSearchedWords() {
        func read(_ question: String, _ scope: AskDateScope = .automatic) -> AskDatedQuestion {
            AskDatedQuestion(question, scope: scope, calendar: calendar())
        }
        XCTAssertEqual(read("What did I commit to this week?").text, "What did I commit to?")
        XCTAssertEqual(read("this week's pricing decisions").text, "pricing decisions")
        XCTAssertEqual(read("¿Qué decidimos en la semana pasada sobre precios?").text, "¿Qué decidimos sobre precios?")
        XCTAssertEqual(read("¿Esta semana?").text, "")
        XCTAssertEqual(read("pricing this week", .allDates).text, "pricing")
        XCTAssertNil(read("pricing this week", .allDates).filter)
        XCTAssertEqual(read("this week", .allDates).text, "this week")

        XCTAssertEqual(read("What did I commit to this week?").filter?.subject, .commitments)
        XCTAssertEqual(read("¿Qué pendientes salieron ayer?").filter?.subject, .commitments)
        XCTAssertEqual(read("Which decisions were made this week?").filter?.subject, .decisions)
        XCTAssertEqual(read("¿Qué decisión tomamos ayer?").filter?.subject, .decisions)
        XCTAssertEqual(read("Who talked about pricing this week?").filter?.subject, .anything)
        XCTAssertEqual(AskDatedQuestion.topicWords(in: "What action items did I commit to about pricing?"), ["pricing"])
    }
}
