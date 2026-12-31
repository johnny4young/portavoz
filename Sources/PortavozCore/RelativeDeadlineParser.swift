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
        guard let match = matchedSingleWeekday(in: normalized),
              match.hasEnglishNext || match.hasSpanishNext
        else { return false }

        let base = noon(of: referenceDate, calendar: gregorian)
        let currentWeekday = gregorian.component(.weekday, from: base)
        return mondayIndex(of: match.weekday) > mondayIndex(of: currentWeekday)
    }

    /// Extracts the longest supported deadline phrase from a spoken utterance,
    /// blanking word-bounded forbidden fragments so substrings never fabricate a date.
    public static func extractPhrase(from rawText: String) -> String? {
        var sanitized = normalize(rawText)
        guard !sanitized.isEmpty else { return nil }
        for fragment in forbiddenFragments {
            sanitized = blankingBoundedPhrase(fragment, in: sanitized)
        }
        return extractablePhrases.first { containsPhrase($0, in: sanitized) }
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

    private struct WeekdayMatch {
        let weekday: Int
        let hasEnglishNext: Bool
        let hasSpanishNext: Bool
    }

    private static let englishNextModifiers: Set<String> = ["next"]
    private static let spanishNextModifiers: Set<String> = ["proximo", "proxima", "siguiente"]

    private static let weekdayMap: [String: Int] = [
        "sunday": 1, "sun": 1, "domingo": 1,
        "monday": 2, "mon": 2, "lunes": 2,
        "tuesday": 3, "tue": 3, "tues": 3, "martes": 3,
        "wednesday": 4, "wed": 4, "miercoles": 4,
        "thursday": 5, "thu": 5, "thur": 5, "thurs": 5, "jueves": 5,
        "friday": 6, "fri": 6, "viernes": 6,
        "saturday": 7, "sat": 7, "sabado": 7
    ]

    // ASCII-folded so Spanish phrases stay clean under the English-source gate.
    private static let forbiddenFragments = [
        "esta manana", "por la manana", "en la manana", "de la manana",
        "pasado manana", "after tomorrow", "from today", "from tomorrow",
        "end of next week", "fin de semana"
    ]

    private static let extractablePhrases: [String] = {
        let englishWeekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
        let spanishWeekdays = ["lunes", "martes", "miercoles", "jueves", "viernes", "sabado", "domingo"]
        var phrases = [
            "para la proxima semana", "la proxima semana", "proxima semana",
            "siguiente semana", "semana que viene",
            "al cierre de semana", "cierre de semana",
            "by end of the week", "end of the week", "by end of week", "end of week", "by eow", "eow",
            "al final del dia", "final del dia",
            "by end of day", "end of day", "by eod", "eod",
            "by next week", "next week",
            "by tomorrow", "para manana", "tomorrow", "manana",
            "by today", "para hoy", "today", "hoy", "tonight"
        ]
        for day in englishWeekdays {
            phrases.append("next \(day)")
            phrases.append(day)
        }
        for day in spanishWeekdays {
            phrases.append("el proximo \(day)")
            phrases.append("proximo \(day)")
            phrases.append("el proxima \(day)")
            phrases.append("proxima \(day)")
            phrases.append("el siguiente \(day)")
            phrases.append("siguiente \(day)")
            phrases.append("el \(day)")
            phrases.append(day)
        }
        return phrases.sorted { $0.count > $1.count }
    }()

    private static func mondayIndex(of weekday: Int) -> Int {
        (weekday + 5) % 7
    }

    private static func matchedSingleWeekday(in text: String) -> WeekdayMatch? {
        let tokens = cleanedTokens(from: text)
        guard tokens.count <= 5 else { return nil }
        // Reject ambiguous ranges/alternatives ("Monday or Tuesday", "Mon - Fri", "Mon to Wed").
        if tokens.contains(where: { ["or", "o", "to", "-", "thru", "through", "between", "entre"].contains($0) })
            || text.contains("-") {
            return nil
        }
        let matchedWeekdays = tokens.compactMap { weekdayMap[$0] }
        guard matchedWeekdays.count == 1, let targetWeekday = matchedWeekdays.first else {
            return nil
        }
        return WeekdayMatch(
            weekday: targetWeekday,
            hasEnglishNext: tokens.contains(where: englishNextModifiers.contains),
            hasSpanishNext: tokens.contains(where: spanishNextModifiers.contains))
    }

    private static func parseWeekday(
        _ text: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        guard let match = matchedSingleWeekday(in: text) else { return nil }
        let base = noon(of: referenceDate, calendar: calendar)
        if match.hasEnglishNext {
            // English "next X" targets day X of the following Mon-Sun week.
            let currentMonday = mondayIndex(of: calendar.component(.weekday, from: base))
            let targetMonday = mondayIndex(of: match.weekday)
            let delta = 7 - currentMonday + targetMonday
            return calendar.date(byAdding: .day, value: delta, to: base)
        }
        // Plain weekdays and Spanish modified weekdays use the nearest future occurrence.
        return nextWeekday(match.weekday, after: base, includeSameDay: false, calendar: calendar)
    }

    private static func parseRelativeKeyword(
        _ text: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        let cleaned = cleanedTokens(from: text).joined(separator: " ")
        if forbiddenFragments.contains(where: { containsPhrase($0, in: cleaned) }) {
            return nil
        }

        let base = noon(of: referenceDate, calendar: calendar)
        let todayExact: Set<String> = [
            "today", "by today", "eod", "by eod", "end of day", "by end of day",
            "tonight", "hoy", "para hoy", "al final del dia", "final del dia"
        ]
        if todayExact.contains(cleaned) {
            return base
        }
        let tomorrowExact: Set<String> = [
            "tomorrow", "by tomorrow", "manana", "para manana"
        ]
        if tomorrowExact.contains(cleaned) {
            return calendar.date(byAdding: .day, value: 1, to: base)
        }
        let eowExact: Set<String> = [
            "eow", "by eow", "end of week", "by end of week", "end of the week",
            "by end of the week", "cierre de semana", "al cierre de semana"
        ]
        if eowExact.contains(cleaned) {
            return nextWeekday(6, after: base, includeSameDay: true, calendar: calendar)
        }
        let nextWeekExact: Set<String> = [
            "next week", "by next week", "proxima semana", "la proxima semana",
            "para la proxima semana", "siguiente semana", "semana que viene"
        ]
        if nextWeekExact.contains(cleaned) {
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

    private static func nextBoundedRange(
        of phrase: String,
        in text: String,
        from start: String.Index
    ) -> Range<String.Index>? {
        var searchStart = start
        while let range = text.range(of: phrase, range: searchStart..<text.endIndex) {
            let beforeOK = range.lowerBound == text.startIndex
                || !text[text.index(before: range.lowerBound)].isLetter
            let afterOK = range.upperBound == text.endIndex
                || !text[range.upperBound].isLetter
            if beforeOK && afterOK { return range }
            searchStart = text.index(after: range.lowerBound)
        }
        return nil
    }

    private static func containsPhrase(_ phrase: String, in text: String) -> Bool {
        nextBoundedRange(of: phrase, in: text, from: text.startIndex) != nil
    }

    private static func blankingBoundedPhrase(_ phrase: String, in text: String) -> String {
        var emitStart = text.startIndex
        var result = ""
        while let range = nextBoundedRange(of: phrase, in: text, from: emitStart) {
            result.append(contentsOf: text[emitStart..<range.lowerBound])
            result.append(" ")
            emitStart = range.upperBound
        }
        guard emitStart != text.startIndex else { return text }
        result.append(contentsOf: text[emitStart..<text.endIndex])
        return result
    }
}
