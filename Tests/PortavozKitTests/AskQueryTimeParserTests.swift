import Foundation
import PortavozCore
import XCTest

final class AskQueryTimeParserTests: XCTestCase {
    private func calendar(firstWeekday: Int = 2, timeZone: String = "UTC") -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: timeZone)!
        cal.firstWeekday = firstWeekday
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, tz: String = "UTC") -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tz)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testEnglishAndSpanishRelativeRanges() {
        let now = date(2026, 12, 30) // Wednesday
        let cal = calendar(firstWeekday: 2)

        XCTAssertEqual(
            AskQueryTimeParser.resolve("What happened today?", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .today, startInclusive: date(2026, 12, 30, 0), endExclusive: date(2026, 12, 31, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("¿Qué pasó hoy?", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .today, startInclusive: date(2026, 12, 30, 0), endExclusive: date(2026, 12, 31, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("What did I agree to yesterday?", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .yesterday, startInclusive: date(2026, 12, 29, 0), endExclusive: date(2026, 12, 30, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("¿Qué acordamos ayer?", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .yesterday, startInclusive: date(2026, 12, 29, 0), endExclusive: date(2026, 12, 30, 0)))

        // This week (Mon Dec 28 .. Mon Jan 4)
        let thisWeek = AskDateRange(kind: .thisWeek, startInclusive: date(2026, 12, 28, 0), endExclusive: date(2027, 1, 4, 0))
        XCTAssertEqual(AskQueryTimeParser.resolve("What did I commit to this week?", now: now, calendar: cal).dateRange, thisWeek)
        XCTAssertEqual(AskQueryTimeParser.resolve("¿A qué me comprometí esta semana?", now: now, calendar: cal).dateRange, thisWeek)

        // Last week (calendar) vs past week (rolling 7 days)
        let lastWeek = AskDateRange(kind: .lastWeek, startInclusive: date(2026, 12, 21, 0), endExclusive: date(2026, 12, 28, 0))
        XCTAssertEqual(AskQueryTimeParser.resolve("Summary from last week", now: now, calendar: cal).dateRange, lastWeek)
        XCTAssertEqual(AskQueryTimeParser.resolve("Resumen de la semana pasada", now: now, calendar: cal).dateRange, lastWeek)
        let pastWeek = AskDateRange(kind: .pastWeek, startInclusive: date(2026, 12, 24, 0), endExclusive: date(2026, 12, 31, 0))
        XCTAssertEqual(AskQueryTimeParser.resolve("Notes from past week", now: now, calendar: cal).dateRange, pastWeek)
        XCTAssertEqual(AskQueryTimeParser.resolve("Notas de la última semana", now: now, calendar: cal).dateRange, pastWeek)

        // Month & year
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Decisions this month", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .thisMonth, startInclusive: date(2026, 12, 1, 0), endExclusive: date(2027, 1, 1, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Decisiones del mes pasado", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .lastMonth, startInclusive: date(2026, 11, 1, 0), endExclusive: date(2026, 12, 1, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Commits past month", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .pastMonth, startInclusive: date(2026, 11, 30, 0), endExclusive: date(2026, 12, 31, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Último mes", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .pastMonth, startInclusive: date(2026, 11, 30, 0), endExclusive: date(2026, 12, 31, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Goals this year", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .thisYear, startInclusive: date(2026, 1, 1, 0), endExclusive: date(2027, 1, 1, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Metas del año pasado", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .lastYear, startInclusive: date(2025, 1, 1, 0), endExclusive: date(2026, 1, 1, 0)))

        // Numeric rolling windows
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Budget in last 7 days", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .lastDays(7), startInclusive: date(2026, 12, 24, 0), endExclusive: date(2026, 12, 31, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("Presupuesto últimos 7 días", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .lastDays(7), startInclusive: date(2026, 12, 24, 0), endExclusive: date(2026, 12, 31, 0)))
    }

    func testYearWeekAndFirstWeekdayBoundaries() {
        let jan2 = date(2027, 1, 2) // Saturday
        let mon = calendar(firstWeekday: 2)
        let sun = calendar(firstWeekday: 1)

        XCTAssertEqual(
            AskQueryTimeParser.resolve("last week", now: jan2, calendar: mon).dateRange,
            AskDateRange(kind: .lastWeek, startInclusive: date(2026, 12, 21, 0), endExclusive: date(2026, 12, 28, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("last week", now: jan2, calendar: sun).dateRange,
            AskDateRange(kind: .lastWeek, startInclusive: date(2026, 12, 20, 0), endExclusive: date(2026, 12, 27, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("this week", now: jan2, calendar: mon).dateRange,
            AskDateRange(kind: .thisWeek, startInclusive: date(2026, 12, 28, 0), endExclusive: date(2027, 1, 4, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("this week", now: jan2, calendar: sun).dateRange,
            AskDateRange(kind: .thisWeek, startInclusive: date(2026, 12, 27, 0), endExclusive: date(2027, 1, 3, 0)))

        let jan5 = date(2027, 1, 5) // Tuesday
        XCTAssertEqual(
            AskQueryTimeParser.resolve("last week", now: jan5, calendar: mon).dateRange,
            AskDateRange(kind: .lastWeek, startInclusive: date(2026, 12, 28, 0), endExclusive: date(2027, 1, 4, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("last month", now: jan5, calendar: mon).dateRange,
            AskDateRange(kind: .lastMonth, startInclusive: date(2026, 12, 1, 0), endExclusive: date(2027, 1, 1, 0)))

        // Future month without year resolves to prior year
        let feb10 = date(2027, 2, 10)
        XCTAssertEqual(
            AskQueryTimeParser.resolve("pricing in November", now: feb10, calendar: mon).dateRange,
            AskDateRange(kind: .month(year: 2026, month: 11), startInclusive: date(2026, 11, 1, 0), endExclusive: date(2026, 12, 1, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("precios en noviembre de 2026", now: feb10, calendar: mon).dateRange,
            AskDateRange(kind: .month(year: 2026, month: 11), startInclusive: date(2026, 11, 1, 0), endExclusive: date(2026, 12, 1, 0)))
    }

    func testDSTTransitionUsesCalendarBoundaries() {
        let ny = calendar(firstWeekday: 1, timeZone: "America/New_York")
        // Spring forward in NY: 2026-03-08 (23-hour day)
        let march9 = date(2026, 3, 9, 12, tz: "America/New_York")
        let resolved = AskQueryTimeParser.resolve("yesterday", now: march9, calendar: ny)
        XCTAssertEqual(
            resolved.dateRange?.endExclusive.timeIntervalSince(resolved.dateRange!.startInclusive),
            23 * 3600)
    }

    func testAmbiguityCompoundAndUndatedPreservation() {
        let now = date(2026, 12, 30)
        let cal = calendar()

        // Lowercase modal "may" rejected; "in May" / "May 2026" / "en mayo" accepted
        XCTAssertNil(AskQueryTimeParser.resolve("we may ship the feature", now: now, calendar: cal).dateRange)
        XCTAssertNotNil(AskQueryTimeParser.resolve("what happened in May?", now: now, calendar: cal).dateRange)
        XCTAssertNotNil(AskQueryTimeParser.resolve("launch May 2026", now: now, calendar: cal).dateRange)
        XCTAssertNotNil(AskQueryTimeParser.resolve("lanzamiento en mayo", now: now, calendar: cal).dateRange)

        // ISO dates and open-ended "before"
        XCTAssertEqual(
            AskQueryTimeParser.resolve("notes on 2026-11-12", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .day(year: 2026, month: 11, day: 12), startInclusive: date(2026, 11, 12, 0), endExclusive: date(2026, 11, 13, 0)))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("changes since 2026-11-01", now: now, calendar: cal).dateRange,
            AskDateRange(kind: .since(year: 2026, month: 11, day: 1), startInclusive: date(2026, 11, 1, 0), endExclusive: date(2026, 12, 31, 0)))
        XCTAssertNil(AskQueryTimeParser.resolve("changes before 2026-11-01", now: now, calendar: cal).dateRange)

        // Compound / conflicting phrases stay undated and verbatim
        let compound = "between March and June"
        let compoundRes = AskQueryTimeParser.resolve(compound, now: now, calendar: cal)
        XCTAssertNil(compoundRes.dateRange)
        XCTAssertEqual(compoundRes.cleanedQuery, compound)

        let compoundES = "entre marzo y junio"
        let compoundESRes = AskQueryTimeParser.resolve(compoundES, now: now, calendar: cal)
        XCTAssertNil(compoundESRes.dateRange)
        XCTAssertEqual(compoundESRes.cleanedQuery, compoundES)

        let compoundISO = "between 2026-01-01 and 2026-02-01"
        XCTAssertNil(AskQueryTimeParser.resolve(compoundISO, now: now, calendar: cal).dateRange)

        // Non-temporal "between ... and ..." / "entre ... y ..." must not drop valid date phrases
        let thisWeek = AskDateRange(kind: .thisWeek, startInclusive: date(2026, 12, 28, 0), endExclusive: date(2027, 1, 4, 0))
        XCTAssertEqual(
            AskQueryTimeParser.resolve("What is the difference between revenue and cost this week?", now: now, calendar: cal).dateRange,
            thisWeek)
        XCTAssertEqual(
            AskQueryTimeParser.resolve("¿Qué acordamos entre Ana y Luis esta semana?", now: now, calendar: cal).dateRange,
            thisWeek)

        // Length-changing Unicode folding (ß -> ss, ﬁ -> fi) preserves date parsing and cleaned text
        let lastWeek = AskDateRange(kind: .lastWeek, startInclusive: date(2026, 12, 21, 0), endExclusive: date(2026, 12, 28, 0))
        let strasse = AskQueryTimeParser.resolve("What happened in Berlin Straße last week?", now: now, calendar: cal)
        XCTAssertEqual(strasse.dateRange, lastWeek)
        XCTAssertEqual(strasse.cleanedQuery, "What happened in Berlin Straße")

        let ligature = AskQueryTimeParser.resolve("fi ﬁlter last week", now: now, calendar: cal)
        XCTAssertEqual(ligature.dateRange, lastWeek)
        XCTAssertEqual(ligature.cleanedQuery, "fi ﬁlter")

        let conflicting = "yesterday or today"
        let conflictingRes = AskQueryTimeParser.resolve(conflicting, now: now, calendar: cal)
        XCTAssertNil(conflictingRes.dateRange)
        XCTAssertEqual(conflictingRes.cleanedQuery, conflicting)

        // Undated questions preserve exact text including punctuation
        let undated = "¿Qué acordamos sobre el presupuesto?"
        let undatedRes = AskQueryTimeParser.resolve(undated, now: now, calendar: cal)
        XCTAssertNil(undatedRes.dateRange)
        XCTAssertEqual(undatedRes.cleanedQuery, undated)
    }

    func testIntentDetectionAndCleanup() {
        let now = date(2026, 12, 30)
        let cal = calendar()

        XCTAssertEqual(AskQueryTimeParser.detectIntent(in: "What did I agree to yesterday?"), .commitments)
        XCTAssertEqual(AskQueryTimeParser.detectIntent(in: "What are my to-do items?"), .commitments)
        XCTAssertEqual(AskQueryStopwords.topicTerms(from: "What are my to-do items"), [])
        XCTAssertEqual(AskQueryTimeParser.detectIntent(in: "¿Todo bien ayer?"), .general)
        XCTAssertEqual(AskQueryTimeParser.detectIntent(in: "What did we agree on this week?"), .decisions)
        XCTAssertEqual(AskQueryTimeParser.detectIntent(in: "Which decisions were made this week?"), .decisions)
        XCTAssertEqual(AskQueryTimeParser.detectIntent(in: "¿Qué decidimos esta semana?"), .decisions)

        let cleaned = AskQueryTimeParser.resolve("What did I commit to about pricing this week?", now: now, calendar: cal)
        XCTAssertEqual(cleaned.intent, .commitments)
        XCTAssertEqual(cleaned.cleanedQuery, "What did I commit to about pricing")
        XCTAssertEqual(AskQueryStopwords.topicTerms(from: cleaned.cleanedQuery), ["pricing"])

        // .allTime strips temporal phrase, falling back to original when empty
        let allTimeStripped = AskQueryTimeParser.resolve("pricing this week", scope: .allTime, now: now, calendar: cal)
        XCTAssertNil(allTimeStripped.dateRange)
        XCTAssertEqual(allTimeStripped.cleanedQuery, "pricing")

        let allTimeOnlyDate = AskQueryTimeParser.resolve("this week", scope: .allTime, now: now, calendar: cal)
        XCTAssertNil(allTimeOnlyDate.dateRange)
        XCTAssertEqual(allTimeOnlyDate.cleanedQuery, "this week")
    }

    func testLargeRepeatedInputStaysLinearAndFast() {
        let now = date(2026, 12, 30)
        let cal = calendar()
        let huge = String(repeating: "today ", count: 10_666)
        let clock = ContinuousClock()
        let start = clock.now
        let resolved = AskQueryTimeParser.resolve(huge, now: now, calendar: cal)
        let elapsed = start.duration(to: clock.now)
        XCTAssertNil(resolved.dateRange)
        XCTAssertLessThan(elapsed, .milliseconds(50), "64 KB repeated input took \(elapsed)")
    }
}
