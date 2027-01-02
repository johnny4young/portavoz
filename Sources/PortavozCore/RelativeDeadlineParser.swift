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

    /// Extracts the deadline phrase `parse` resolves for a whole utterance, or
    /// `nil` when the utterance names several days that could each be the deadline.
    public static func extractPhrase(from rawText: String) -> String? {
        var sanitized = normalize(rawText)
        guard !sanitized.isEmpty else { return nil }
        for fragment in forbiddenFragments {
            sanitized = blankingBoundedPhrase(fragment, in: sanitized)
        }
        guard let phrase = extractablePhrases.first(where: { containsPhrase($0, in: sanitized) })
        else { return nil }
        guard !weekdays(namedIn: phrase).isEmpty || namesNextWeek(phrase) else { return phrase }
        if let dated = phraseWithExplicitDate(phrase, in: sanitized) { return dated }
        return hasConflictingWeekdayCues(sanitized) ? nil : phrase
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

    // ASCII-folded so Spanish phrases stay clean under the English-source gate.
    private static let forbiddenFragments = [
        "esta manana", "por la manana", "en la manana", "de la manana",
        "pasado manana", "after tomorrow", "from today", "from tomorrow",
        "end of next week", "fin de semana"
    ]

    private static let todayPhrases = [
        "today", "by today", "eod", "by eod", "end of day", "by end of day",
        "tonight", "hoy", "para hoy", "al final del dia", "final del dia"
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

    private static let weekdayOfNextWeekPhrases = weekdayNames.flatMap { day in
        ["\(day) of next week", "\(day) next week", "next week on \(day)", "next week \(day)"]
            + spanishNextWeeks.flatMap { ["\(day) de la \($0)", "\($0) el \(day)"] }
    }

    private static let extractablePhrases: [String] = {
        let weekdays = weekdayNames + weekdayNames.flatMap { day in
            ["next \(day)", "proximo \(day)", "siguiente \(day)", "\(day) siguiente"]
        }
        let phrases = todayPhrases + tomorrowPhrases + endOfWeekPhrases + nextWeekPhrases + weekdays
        return weekdayOfNextWeekPhrases + phrases.sorted { $0.count > $1.count }
    }()

    private static func mondayIndex(of weekday: Int) -> Int {
        (weekday + 5) % 7
    }

    private static func weekdays(namedIn text: String) -> Set<Int> {
        Set(weekdayNames.filter { containsPhrase($0, in: text) }.compactMap { weekdayMap[$0] })
    }

    private static func namesNextWeek(_ text: String) -> Bool {
        nextWeekPhrases.contains { containsPhrase($0, in: text) }
    }

    private static func namesWeekdayOfNextWeek(_ text: String) -> Bool {
        weekdayOfNextWeekPhrases.contains { containsPhrase($0, in: text) }
    }

    private static func hasConflictingWeekdayCues(_ text: String) -> Bool {
        let named = weekdays(namedIn: text)
        guard !named.isEmpty else { return false }
        return named.count > 1
            || containsPhrase("after next", in: text)
            || (namesNextWeek(text) && !namesWeekdayOfNextWeek(text))
    }

    /// Keeps the date in "Friday, October 15" so it outranks the weekday, as in `parse`.
    private static func phraseWithExplicitDate(_ phrase: String, in text: String) -> String? {
        guard let range = nextBoundedRange(of: phrase, in: text, from: text.startIndex) else { return nil }
        let tail = cleanedTokens(from: String(text[range.upperBound...]))
        let startsWithDay = tail.first.flatMap(parseDayNumber) != nil
        let date = tail.prefix(startsWithDay ? 3 : 2).joined(separator: " ")
        let calendar = Calendar(identifier: .gregorian)
        guard parseMonthDay(date, referenceDate: Date(), calendar: calendar) != nil else { return nil }
        return "\(phrase) \(date)"
    }

    private static func weekdayCue(in text: String) -> WeekdayCue? {
        guard !hasConflictingWeekdayCues(text) else { return nil }
        let isOfNextWeek = namesWeekdayOfNextWeek(text)
        let phrase = isOfNextWeek
            ? nextWeekPhrases.reduce(text) { blankingBoundedPhrase($1, in: $0) }
            : text
        let tokens = cleanedTokens(from: phrase)
        guard tokens.count <= 5 else { return nil }
        // Reject ambiguous ranges/alternatives ("Monday or Tuesday", "Mon - Fri", "Mon to Wed").
        if tokens.contains(where: { ["or", "o", "to", "-", "thru", "through", "between", "entre"].contains($0) })
            || text.contains("-") {
            return nil
        }
        let matches = tokens.indices.filter { weekdayMap[tokens[$0]] != nil }
        guard matches.count == 1, let index = matches.first, let weekday = weekdayMap[tokens[index]]
        else { return nil }
        // Only an adjacent modifier applies: "Friday before the next standup" is a plain Friday.
        let before = index > 0 ? tokens[index - 1] : ""
        let after = index + 1 < tokens.count ? tokens[index + 1] : ""
        let hasEnglishNext = before == "next"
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
        let base = noon(of: referenceDate, calendar: calendar)
        guard cue.isInFollowingWeek else {
            return nextWeekday(cue.weekday, after: base, includeSameDay: false, calendar: calendar)
        }
        let current = mondayIndex(of: calendar.component(.weekday, from: base))
        return calendar.date(
            byAdding: .day, value: 7 - current + mondayIndex(of: cue.weekday), to: base)
    }

    private static func parseRelativeKeyword(
        _ text: String,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        let cleaned = cleanedTokens(from: text).joined(separator: " ")
        // Time-of-day and compound phrases contain a supported keyword but name another moment.
        if forbiddenFragments.contains(where: { containsPhrase($0, in: cleaned) }) {
            return nil
        }

        let base = noon(of: referenceDate, calendar: calendar)
        if todayPhrases.contains(cleaned) {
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
