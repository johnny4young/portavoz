import Foundation
import PortavozCore
import XCTest

final class RelativeDeadlineParserTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 15, in calendar: Calendar? = nil) -> Date {
        let cal = calendar ?? utc
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func ymd(_ value: Date?, in calendar: Calendar? = nil) -> String? {
        guard let value else { return nil }
        let cal = calendar ?? utc
        let parts = cal.dateComponents([.year, .month, .day], from: value)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func addDays(_ count: Int, to base: Date, in calendar: Calendar? = nil) -> Date {
        let cal = calendar ?? utc
        return cal.date(byAdding: .day, value: count, to: base)!
    }

    func testFullSevenBySevenWeekdayMatrixForPlainAndModifiedWeekdays() {
        // Reference week: Mon 2026-10-12 (index 0) through Sun 2026-10-18 (index 6).
        let targets: [(index: Int, en: String, es: String)] = [
            (0, "Monday", "lunes"),
            (1, "Tuesday", "martes"),
            (2, "Wednesday", "miercoles"),
            (3, "Thursday", "jueves"),
            (4, "Friday", "viernes"),
            (5, "Saturday", "sabado"),
            (6, "Sunday", "domingo")
        ]

        for refIndex in 0..<7 {
            let reference = addDays(refIndex, to: date(2026, 10, 12))
            for target in targets {
                let nearestDelta: Int = {
                    let raw = (target.index - refIndex + 7) % 7
                    return raw == 0 ? 7 : raw
                }()
                let followingWeekDelta = 7 - refIndex + target.index
                let expectedNearest = ymd(addDays(nearestDelta, to: reference))
                let expectedFollowing = ymd(addDays(followingWeekDelta, to: reference))
                let expectedAmbiguous = target.index > refIndex

                // Plain EN and ES always use the nearest strictly-future occurrence.
                XCTAssertEqual(
                    ymd(RelativeDeadlineParser.parse(target.en, relativeTo: reference, calendar: utc)),
                    expectedNearest,
                    "Plain EN \(target.en) on refIndex=\(refIndex)")
                XCTAssertEqual(
                    ymd(RelativeDeadlineParser.parse("el \(target.es)", relativeTo: reference, calendar: utc)),
                    expectedNearest,
                    "Plain ES \(target.es) on refIndex=\(refIndex)")
                XCTAssertFalse(
                    RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                        target.en, relativeTo: reference, calendar: utc))

                // English "next X" targets day X of the following Mon-Sun week.
                let enNext = "next \(target.en)"
                XCTAssertEqual(
                    ymd(RelativeDeadlineParser.parse(enNext, relativeTo: reference, calendar: utc)),
                    expectedFollowing,
                    "EN '\(enNext)' on refIndex=\(refIndex)")
                XCTAssertEqual(
                    RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                        enNext, relativeTo: reference, calendar: utc),
                    expectedAmbiguous,
                    "Ambiguity EN '\(enNext)' on refIndex=\(refIndex)")

                // Spanish modified weekdays resolve to the nearest occurrence.
                for phrase in [
                    "el próximo \(target.es)",
                    "próximo \(target.es)",
                    "el próxima \(target.es)",
                    "el siguiente \(target.es)",
                    "siguiente \(target.es)"
                ] {
                    XCTAssertEqual(
                        ymd(RelativeDeadlineParser.parse(phrase, relativeTo: reference, calendar: utc)),
                        expectedNearest,
                        "ES '\(phrase)' on refIndex=\(refIndex)")
                    XCTAssertEqual(
                        RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                            phrase, relativeTo: reference, calendar: utc),
                        expectedAmbiguous,
                        "Ambiguity ES '\(phrase)' on refIndex=\(refIndex)")
                }
            }
        }
    }

    func testMatchesIssueConcreteExamples() {
        let monday = date(2026, 10, 12)
        let tuesday = date(2026, 10, 13)
        let wednesday = date(2026, 10, 14)
        let thursday = date(2026, 10, 15)

        XCTAssertEqual(ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: tuesday, calendar: utc)), "2026-10-19")
        XCTAssertEqual(ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: wednesday, calendar: utc)), "2026-10-19")
        XCTAssertEqual(ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: thursday, calendar: utc)), "2026-10-19")
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("el próximo viernes", relativeTo: monday, calendar: utc)),
            "2026-10-16")
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Friday", relativeTo: monday, calendar: utc)),
            "2026-10-23")
        XCTAssertTrue(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "el próximo viernes", relativeTo: monday, calendar: utc))
        XCTAssertTrue(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "next Friday", relativeTo: monday, calendar: utc))
        XCTAssertFalse(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "next Monday", relativeTo: wednesday, calendar: utc))
        XCTAssertFalse(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "next Friday", relativeTo: date(2026, 10, 16), calendar: utc))
    }

    func testExplicitDatesKeepPrecedenceAndAreNeverAmbiguous() {
        let monday = date(2026, 10, 12)
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Friday, Oct 30", relativeTo: monday, calendar: utc)),
            "2026-10-30")
        XCTAssertFalse(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "next Friday, Oct 30", relativeTo: monday, calendar: utc))
        XCTAssertFalse(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "2026-11-02", relativeTo: monday, calendar: utc))
        XCTAssertFalse(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "next week", relativeTo: monday, calendar: utc))
        XCTAssertFalse(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "Monday or Tuesday", relativeTo: monday, calendar: utc))
    }

    func testUsesMondayToSundayMathRegardlessOfCalendarFirstWeekday() {
        var usSundayFirst = Calendar(identifier: .gregorian)
        usSundayFirst.timeZone = TimeZone(secondsFromGMT: 0)!
        usSundayFirst.firstWeekday = 1

        var isoMondayFirst = Calendar(identifier: .gregorian)
        isoMondayFirst.timeZone = TimeZone(secondsFromGMT: 0)!
        isoMondayFirst.firstWeekday = 2

        let wednesday = date(2026, 10, 14)
        let sunday = date(2026, 10, 18)
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: wednesday, calendar: usSundayFirst)),
            "2026-10-19")
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: wednesday, calendar: isoMondayFirst)),
            "2026-10-19")
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Sunday", relativeTo: date(2026, 10, 12), calendar: usSundayFirst)),
            "2026-10-25")
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: sunday, calendar: usSundayFirst)),
            "2026-10-19")
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Friday", relativeTo: sunday, calendar: usSundayFirst)),
            "2026-10-23")
    }

    func testRespectsDSTTransitionsAndNegativeTimeZoneOffsets() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        // Spring forward (2026-03-08) and fall back (2026-11-01) weeks.
        let beforeSpringForward = date(2026, 3, 6, hour: 10, in: ny)
        let beforeFallBack = date(2026, 10, 30, hour: 10, in: ny)
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: beforeSpringForward, calendar: ny), in: ny),
            "2026-03-09")
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Monday", relativeTo: beforeFallBack, calendar: ny), in: ny),
            "2026-11-02")

        // Late evening in UTC-5 (22:00 local Mon = 03:00 UTC Tue) resolves against local Monday.
        var bogota = Calendar(identifier: .gregorian)
        bogota.timeZone = TimeZone(identifier: "America/Bogota")!
        let mondayLateEvening = date(2026, 10, 12, hour: 22, in: bogota)
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Friday", relativeTo: mondayLateEvening, calendar: bogota), in: bogota),
            "2026-10-23")
        XCTAssertTrue(
            RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                "next Friday", relativeTo: mondayLateEvening, calendar: bogota))
    }

    func testExtractPhrasePreservesModifiersAndRejectsForbiddenFragments() {
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "Te lo paso el próximo viernes."),
            "proximo viernes")
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "I'll send the deck next Monday."),
            "next monday")
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "Te envio el reporte el proximo sabado"),
            "proximo sabado")
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "I'll finish it by the end of the week."),
            "end of the week")
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "Te lo mando al final del día."),
            "al final del dia")
        XCTAssertNil(RelativeDeadlineParser.extractPhrase(from: "Te lo paso como hablamos esta mañana."))
        XCTAssertNil(RelativeDeadlineParser.extractPhrase(from: "Te lo paso pasado mañana."))
        XCTAssertNil(RelativeDeadlineParser.extractPhrase(from: "I'll send it the day after tomorrow."))
        XCTAssertNil(RelativeDeadlineParser.extractPhrase(from: "I'll send it by the end of next week."))
        XCTAssertNil(RelativeDeadlineParser.extractPhrase(from: "Te lo paso el próximo fin de semana."))
    }

    func testExtractPhraseRespectsWordBoundariesWhenStrippingForbiddenFragments() {
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "Te lo paso si me contesta mañana."),
            "manana")
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "Te lo envío si no molesta mañana."),
            "manana")
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "Te lo paso cuando quede la mañana libre."),
            "manana")
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "Te lo paso si me manifiesta mañana."),
            "manana")
    }

    func testWeekdayOfNextWeekTargetsFollowingWeekAndIsNotAmbiguous() {
        for refIndex in 0..<7 {
            let reference = addDays(refIndex, to: date(2026, 10, 12))
            for phrase in [
                "Friday of next week", "by Friday next week", "next week on Friday",
                "el viernes de la próxima semana", "para el viernes de la semana que viene",
                "la próxima semana el viernes"
            ] {
                XCTAssertEqual(
                    ymd(RelativeDeadlineParser.parse(phrase, relativeTo: reference, calendar: utc)),
                    "2026-10-23", "\(phrase) on refIndex=\(refIndex)")
                XCTAssertFalse(RelativeDeadlineParser.hasAmbiguousWeekdayModifier(
                    phrase, relativeTo: reference, calendar: utc), phrase)
            }
        }
    }

    func testOnlyAnAdjacentNextModifiesTheWeekday() {
        let monday = date(2026, 10, 12)
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("Friday before the next standup", relativeTo: monday, calendar: utc)),
            "2026-10-16")
        XCTAssertNil(RelativeDeadlineParser.parse("the Friday after next", relativeTo: monday, calendar: utc))
    }

    func testCrossesYearEndAndLeapDay() {
        let wednesday = date(2026, 12, 30)
        for (phrase, expected) in [
            ("este viernes", "2027-01-01"), ("el viernes que viene", "2027-01-01"),
            ("el próximo viernes", "2027-01-01"), ("next Friday", "2027-01-08")
        ] {
            XCTAssertEqual(
                ymd(RelativeDeadlineParser.parse(phrase, relativeTo: wednesday, calendar: utc)), expected, phrase)
        }
        XCTAssertEqual(
            ymd(RelativeDeadlineParser.parse("next Tuesday", relativeTo: date(2028, 2, 25), calendar: utc)),
            "2028-02-29")
    }

    func testWholeSentenceGivesTheSameDateAsItsPhrase() {
        let monday = date(2026, 10, 12)
        for phrase in [
            "this Friday", "next Friday", "Friday of next week", "Friday next week", "Friday, October 30",
            "este viernes", "el viernes que viene", "el próximo viernes", "el viernes siguiente",
            "el viernes de la próxima semana", "la semana que viene", "el viernes 30 de octubre",
            "Friday before the next standup"
        ] {
            let expected = RelativeDeadlineParser.parse(phrase, relativeTo: monday, calendar: utc)
            XCTAssertNotNil(expected, phrase)
            XCTAssertEqual(
                RelativeDeadlineParser.parse(
                    RelativeDeadlineParser.extractPhrase(from: "I'll send it \(phrase)."),
                    relativeTo: monday, calendar: utc),
                expected, phrase)
        }
    }

    func testSentenceNamingSeveralDaysHasNoDeadline() {
        for sentence in [
            "I'll send it Friday or Monday.", "Te lo paso el lunes o el martes.",
            "I'll send it the Friday after next.", "I'll send it Friday. Next week we review it."
        ] {
            XCTAssertNil(RelativeDeadlineParser.extractPhrase(from: sentence), sentence)
        }
        XCTAssertEqual(
            RelativeDeadlineParser.extractPhrase(from: "I'll send Monday's and Friday's notes tomorrow."), "tomorrow")
    }
}
