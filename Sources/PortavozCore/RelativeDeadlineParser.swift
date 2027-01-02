import Foundation

/// Deterministically resolves explicit spoken deadlines (English and Spanish)
/// relative to a meeting's start date using a Gregorian calendar in the
/// caller's time zone. Returns `nil` for vague, compound, or ambiguous
/// timeframes ("soon", "later", "Friday or Monday", "2 days ago",
/// Spanish time-of-day phrases) so Portavoz never fabricates a due date.
public enum RelativeDeadlineParser {
    public static func parse(
        _ rawText: String?,
        relativeTo referenceDate: Date?,
        calendar: Calendar = .current
    ) -> Date? {
        guard let rawText, let referenceDate else { return nil }
        let normalized = normalize(rawText)
        guard !normalized.isEmpty else { return nil }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone

        // Explicit dates take highest precedence so "Friday, Oct 15" resolves
        // to Oct 15 rather than whichever Friday comes first.
        if let iso = parseISODate(normalized, calendar: gregorian) {
            return iso
        }
        if let monthDay = parseMonthDay(
            normalized,
            referenceDate: referenceDate,
            calendar: gregorian) {
            return monthDay
        }
        if let weekday = parseWeekday(
            normalized,
            referenceDate: referenceDate,
            calendar: gregorian) {
            return weekday
        }
        if let relative = parseRelativeKeyword(
            normalized,
            referenceDate: referenceDate,
            calendar: gregorian) {
            return relative
        }
        return nil
    }

    /// Returns `true` when `rawText` parses as a modified weekday ("next X",
    /// "proximo/proxima/siguiente X") whose following Mon-Sun reading differs
    /// from its nearest upcoming occurrence relative to `referenceDate`.
    public static func hasAmbiguousWeekdayModifier(
        _ rawText: String?,
        relativeTo referenceDate: Date?,
        calendar: Calendar = .current
    ) -> Bool {
        guard let rawText, let referenceDate else { return false }
        let normalized = normalize(rawText)
        guard !normalized.isEmpty else { return false }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone

        // Explicit dates take precedence and are never ambiguous.
        if parseISODate(normalized, calendar: gregorian) != nil
            || parseMonthDay(normalized, referenceDate: referenceDate, calendar: gregorian) != nil {
            return false
        }
        guard let cue = weekdayCue(in: normalized), cue.hasNextModifier else { return false }

        let base = noon(of: referenceDate, calendar: gregorian)
        let currentWeekday = gregorian.component(.weekday, from: base)
        return mondayIndex(of: cue.weekday) > mondayIndex(of: currentWeekday)
    }

    private static func normalize(_ raw: String) -> String {
        let folded = raw
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func cleanedTokens(from text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { raw in
            String(raw).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()[]\"'"))
        }.filter { !$0.isEmpty }
    }

    private static func parseISODate(_ text: String, calendar: Calendar) -> Date? {
        guard let match = text.range(
            of: #"\b(20\d{2})-(\d{1,2})-(\d{1,2})\b"#,
            options: .regularExpression)
        else { return nil }
        let parts = text[match].split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return validatedDate(year: parts[0], month: parts[1], day: parts[2], calendar: calendar)
    }

    private static func parseMonthDay(
        _ text: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        let tokens = cleanedTokens(from: text)
        // Reject relative past phrases like "2 days ago" where "ago" is English, not agosto.
        let pastUnits: Set<String> = [
            "day", "days", "week", "weeks", "month", "months", "hour", "hours"
        ]
        if tokens.contains("ago"), tokens.contains(where: pastUnits.contains) {
            return nil
        }
        let months: [String: Int] = [
            "january": 1, "jan": 1, "enero": 1, "ene": 1,
            "february": 2, "feb": 2, "febrero": 2,
            "march": 3, "mar": 3, "marzo": 3,
            "april": 4, "apr": 4, "abril": 4, "abr": 4,
            "may": 5, "mayo": 5,
            "june": 6, "jun": 6, "junio": 6,
            "july": 7, "jul": 7, "julio": 7,
            "august": 8, "aug": 8, "agosto": 8,
            "september": 9, "sep": 9, "sept": 9, "septiembre": 9,
            "october": 10, "oct": 10, "octubre": 10,
            "november": 11, "nov": 11, "noviembre": 11,
            "december": 12, "dec": 12, "diciembre": 12, "dic": 12
        ]
        guard let monthIndex = tokens.firstIndex(where: { months[$0] != nil }),
              let month = months[tokens[monthIndex]]
        else { return nil }

        let dayCandidates: [String] = [
            monthIndex + 1 < tokens.count ? tokens[monthIndex + 1] : nil,
            monthIndex >= 1 ? tokens[monthIndex - 1] : nil,
            monthIndex >= 2 && tokens[monthIndex - 1] == "de" ? tokens[monthIndex - 2] : nil
        ].compactMap { $0 }

        guard let day = dayCandidates
            .compactMap(parseDayNumber)
            .first(where: { (1...31).contains($0) })
        else { return nil }

        let explicitYear = tokens
            .compactMap { Int($0) }
            .first(where: { (2000...2099).contains($0) })
        if let explicitYear {
            return validatedDate(year: explicitYear, month: month, day: day, calendar: calendar)
        }

        let year = calendar.component(.year, from: referenceDate)
        let refNoon = noon(of: referenceDate, calendar: calendar)
        for candidateYear in [year, year + 1] {
            guard let date = validatedDate(
                year: candidateYear, month: month, day: day, calendar: calendar)
            else { continue }
            if date >= refNoon || candidateYear == year + 1 {
                return date
            }
        }
        return nil
    }

    private struct WeekdayCue {
        let weekday: Int
        /// The phrase targets the next Mon-Sun week rather than the nearest occurrence.
        let isInFollowingWeek: Bool
        /// Speakers read "next X" and "proximo X" either way, unlike "X of next week".
        let hasNextModifier: Bool
    }

    private static let spanishNextModifiers: Set<String> = ["proximo", "proxima", "siguiente"]

    private static let weekdayNames = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "lunes", "martes", "miercoles", "jueves", "viernes", "sabado", "domingo"
    ]

    private static let weekdayMap: [String: Int] = [
        "sunday": 1, "sun": 1, "domingo": 1,
        "monday": 2, "mon": 2, "lunes": 2,
        "tuesday": 3, "tue": 3, "tues": 3, "martes": 3,
        "wednesday": 4, "wed": 4, "miercoles": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5, "jueves": 5,
        "friday": 6, "fri": 6, "viernes": 6,
        "saturday": 7, "sat": 7, "sabado": 7
    ]

    // Every phrase is ASCII-folded, like the normalized text it is matched against.
    private static let timeOfDayPattern =
        #"\b(?:(?:esta|por la|en la|de la) manana|fin de semana)\b"#
    private static let unsupportedMomentPattern =
        #"\b(?:pasado manana|after tomorrow|from today|from tomorrow|end of next week)\b"#

    private static let dayNames = "(?:" + weekdayNames.joined(separator: "|") + ")"
    private static let dayTokens = "(?:" + weekdayMap.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    private static let weekTokens = "(?:" + (["next week"] + spanishNextWeeks).joined(separator: "|") + ")"

    private static let pastWeekdayPattern =
        #"\b(?:last|pasado) \#(dayTokens)\b|\b\#(dayTokens) (?:pasado|(?:of )?last week|de la semana pasada)\b"#
    private static let nextWeekdayPattern = #"\bnext \#(dayTokens)\b|\b\#(dayTokens) next(?=$|[.,!?;])"#
    private static let dayThenWeek = #"[\s,()]+(?:(?:at|the|end|of|de|la|en)[\s,()]+)*\#(weekTokens)\b(?!['’])"#
    private static let weekdayOfNextWeekPattern =
        #"\b\#(dayTokens)\#(dayThenWeek)"#
            + #"|\b\#(weekTokens)(?:['’]s)?[\s,()]+(?:(?:on|by|the|para|el)[\s,()]+)*\#(dayTokens)\b"#
    /// Names whose day it is ("Friday's deck", "la reunion del viernes"), not when something is due.
    private static let possessiveDayPattern =
        #"\b(?:\#(dayNames)|today|tomorrow|next week(?!['’]s \#(dayNames)))['’]s\b"#
            + #"|(?<!antes |dia )\bdel \#(dayNames)\b(?!\#(dayThenWeek))"#
    private static let personNamedDomingoPattern =
        #"(?<!\b(?:el|del|este|proximo|siguiente|(?:viernes|sabado) [oy]) )\bdomingo\b"#
            + #"(?! (?:proximo|siguiente|que viene|de la)\b)"#

    private static let todayPhrases = [
        "today", "by today", "tonight", "hoy", "para hoy"
    ]
    private static let endOfDayPhrases = [
        "eod", "by eod", "end of day", "by end of day", "al final del dia", "final del dia"
    ]
    private static let tomorrowPhrases = ["tomorrow", "by tomorrow", "manana", "para manana"]
    private static let endOfWeekPhrases = [
        "eow", "by eow", "end of week", "by end of week", "end of the week",
        "by end of the week", "cierre de semana", "al cierre de semana"
    ]
    private static let spanishNextWeeks = [
        "proxima semana", "siguiente semana", "semana siguiente", "semana que viene"
    ]
    private static let nextWeekPhrases = ["next week", "by next week"]
        + spanishNextWeeks.flatMap { [$0, "la \($0)", "para la \($0)"] }

    private static func mondayIndex(of weekday: Int) -> Int {
        (weekday + 5) % 7
    }

    private static func weekdays(namedIn text: String) -> Set<Int> {
        Set(weekdayNames.filter { containsPhrase($0, in: text) }.compactMap { weekdayMap[$0] })
    }

    private static func namesNextWeek(_ text: String) -> Bool {
        nextWeekPhrases.contains { containsPhrase($0, in: text) }
    }

    private static func hasConflictingWeek(_ text: String) -> Bool {
        containsPhrase("after next", in: text)
            || (namesNextWeek(text) && !namesWeekdayOfNextWeek(text))
    }

    /// Finds "Friday next week" or "la proxima semana el viernes". Across a comma
    /// it must close its clause: "Friday, next week we review it" names two moments.
    private static func namesWeekdayOfNextWeek(_ text: String) -> Bool {
        guard let range = text.range(of: weekdayOfNextWeekPattern, options: .regularExpression) else { return false }
        let closesClause = text[range.upperBound...].first.map { ".,!?;)".contains($0) } ?? true
        return closesClause || !text[range].contains(where: { ",()".contains($0) })
    }

    private static func weekdayCue(in text: String) -> WeekdayCue? {
        // "Friday for next week's demo" names the demo's week, not Friday's.
        guard !matches(pastWeekdayPattern, in: text),
              !containsPhrase("after next", in: text),
              !matches(#"\b\#(weekTokens)['’]s\b(?! \#(dayTokens)\b)"#, in: text)
        else { return nil }
        let isOfNextWeek = namesNextWeek(text)
        var phrase = blanking(#"\b\#(weekTokens)(?:['’]s)?"#, in: text, with: " ")
        phrase = endOfDayPhrases.reduce(phrase) { blanking(#"\b\#($1)\b"#, in: $0, with: " ") }
        let tokens = cleanedTokens(from: phrase)
        guard tokens.count <= 5 else { return nil }
        // Reject ambiguous ranges/alternatives ("Monday or Tuesday", "Mon - Fri", "Mon to Wed").
        if tokens.contains(where: { ["or", "o", "to", "-", "thru", "through", "between", "entre"].contains($0) })
            || text.contains("-") {
            return nil
        }
        let named = tokens.indices.filter { weekdayMap[tokens[$0]] != nil }
        guard named.count == 1, let index = named.first, let weekday = weekdayMap[tokens[index]]
        else { return nil }
        // Only an adjacent modifier applies: "Friday before the next standup" is a plain Friday.
        let before = index > 0 ? tokens[index - 1] : ""
        let after = index + 1 < tokens.count ? tokens[index + 1] : ""
        let hasEnglishNext = matches(nextWeekdayPattern, in: phrase)
        let hasSpanishNext = spanishNextModifiers.contains(before) || spanishNextModifiers.contains(after)
        return WeekdayCue(
            weekday: weekday,
            isInFollowingWeek: isOfNextWeek || hasEnglishNext,
            hasNextModifier: !isOfNextWeek && (hasEnglishNext || hasSpanishNext))
    }

    private static func parseWeekday(
        _ text: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        guard let cue = weekdayCue(in: text) else { return nil }
        return weekdayDate(
            cue.weekday,
            inFollowingWeek: cue.isInFollowingWeek,
            referenceDate: referenceDate,
            calendar: calendar)
    }

    private static func weekdayDate(
        _ weekday: Int,
        inFollowingWeek: Bool,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        let base = noon(of: referenceDate, calendar: calendar)
        guard inFollowingWeek else {
            return nextWeekday(weekday, after: base, includeSameDay: false, calendar: calendar)
        }
        let current = mondayIndex(of: calendar.component(.weekday, from: base))
        return calendar.date(byAdding: .day, value: 7 - current + mondayIndex(of: weekday), to: base)
    }

    private static func parseRelativeKeyword(
        _ text: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        let cleaned = cleanedTokens(from: text).joined(separator: " ")
        // Time-of-day and compound phrases contain a supported keyword but name another moment.
        if matches(timeOfDayPattern, in: cleaned) || matches(unsupportedMomentPattern, in: cleaned) {
            return nil
        }

        let base = noon(of: referenceDate, calendar: calendar)
        if todayPhrases.contains(cleaned) || endOfDayPhrases.contains(cleaned) {
            return base
        }
        if tomorrowPhrases.contains(cleaned) {
            return calendar.date(byAdding: .day, value: 1, to: base)
        }
        if endOfWeekPhrases.contains(cleaned) {
            return nextWeekday(6, after: base, includeSameDay: true, calendar: calendar)
        }
        if nextWeekPhrases.contains(cleaned) {
            return nextWeekday(2, after: base, includeSameDay: false, calendar: calendar)
        }
        return nil
    }

    private static func validatedDate(
        year: Int,
        month: Int,
        day: Int,
        calendar: Calendar
    ) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        guard let date = calendar.date(from: components) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return nil
        }
        return date
    }

    private static func parseDayNumber(_ token: String) -> Int? {
        let stripped = token.replacingOccurrences(
            of: #"(st|nd|rd|th)$"#,
            with: "",
            options: .regularExpression)
        return Int(stripped)
    }

    private static func nextWeekday(
        _ targetWeekday: Int,
        after base: Date,
        includeSameDay: Bool,
        calendar: Calendar
    ) -> Date? {
        let current = calendar.component(.weekday, from: base)
        var delta = (targetWeekday - current + 7) % 7
        if delta == 0 && !includeSameDay {
            delta = 7
        }
        return calendar.date(byAdding: .day, value: delta, to: base)
    }

    private static func noon(of date: Date, calendar: Calendar) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: dayStart) ?? date
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func containsPhrase(_ phrase: String, in text: String) -> Bool {
        matches(#"\b\#(phrase)\b"#, in: text)
    }

    /// The separator keeps the words around a removed phrase from reading as neighbors.
    private static func blanking(_ pattern: String, in text: String, with separator: String = " | ") -> String {
        text.replacingOccurrences(of: pattern, with: separator, options: .regularExpression)
    }
}

extension RelativeDeadlineParser {
    /// A deadline named in a whole utterance. `date` is `nil` when the utterance
    /// names a deadline that no single day can be read from.
    public struct SentenceDeadline: Equatable, Sendable {
        public let date: Date?
    }

    /// Finds the deadline in a spoken utterance; `nil` when it names none.
    public static func sentenceDeadline(
        in rawText: String,
        relativeTo referenceDate: Date,
        calendar: Calendar = .current
    ) -> SentenceDeadline? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let normalized = blanking(timeOfDayPattern, in: normalize(rawText))
        let namesUnsupportedMoment = matches(unsupportedMomentPattern, in: normalized)
        let text = [unsupportedMomentPattern, pastWeekdayPattern, personNamedDomingoPattern]
            .reduce(normalized) { blanking($1, in: $0) }

        // "Friday's deck tomorrow" is due tomorrow, yet "by Friday's demo" alone is due Friday.
        for candidate in [blanking(possessiveDayPattern, in: text), text] {
            if let deadline = deadline(
                in: candidate,
                namesUnsupportedMoment: namesUnsupportedMoment,
                referenceDate: referenceDate,
                calendar: gregorian) {
                return deadline
            }
        }
        return namesUnsupportedMoment ? SentenceDeadline(date: nil) : nil
    }

    private static func deadline(
        in text: String,
        namesUnsupportedMoment: Bool,
        referenceDate: Date,
        calendar: Calendar
    ) -> SentenceDeadline? {
        func keyword(_ phrases: [String]) -> SentenceDeadline? {
            phrases.first { containsPhrase($0, in: text) }.map {
                SentenceDeadline(date: parseRelativeKeyword($0, referenceDate: referenceDate, calendar: calendar))
            }
        }
        let weekdays = weekdays(namedIn: text)
        if let found = keyword(endOfWeekPhrases)
            ?? (weekdays.isEmpty ? keyword(nextWeekPhrases) : nil)
            ?? keyword(tomorrowPhrases)
            ?? keyword(todayPhrases) {
            return found
        }
        guard let weekday = weekdays.first else { return keyword(endOfDayPhrases) }
        guard weekdays.count == 1, !namesUnsupportedMoment, !hasConflictingWeek(text) else {
            return SentenceDeadline(date: nil)
        }
        let date = explicitDate(onWeekday: weekday, in: text, referenceDate: referenceDate, calendar: calendar)
            ?? weekdayDate(
                weekday,
                inFollowingWeek: namesWeekdayOfNextWeek(text) || matches(nextWeekdayPattern, in: text),
                referenceDate: referenceDate,
                calendar: calendar)
        return SentenceDeadline(date: date)
    }

    /// The date in "Friday, October 30", when it does fall on that weekday.
    private static func explicitDate(
        onWeekday weekday: Int,
        in text: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        guard let day = text.range(of: #"\b\#(dayNames)\b"#, options: .regularExpression) else { return nil }
        let clause = text[day.upperBound...].prefix { !".!?;".contains($0) }
        let tokens = cleanedTokens(from: String(clause))
        let startsWithDay = tokens.first.flatMap(parseDayNumber) != nil
        guard let date = parseMonthDay(
            tokens.prefix(startsWithDay ? 3 : 2).joined(separator: " "),
            referenceDate: referenceDate,
            calendar: calendar),
            calendar.component(.weekday, from: date) == weekday
        else { return nil }
        return date
    }
}
