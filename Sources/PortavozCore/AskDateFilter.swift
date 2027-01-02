import Foundation

/// Half-open interval `[start, end)` of meeting start times.
public struct AskDateRange: Equatable, Hashable, Sendable {
    public let start: Date
    public let end: Date

    public init?(start: Date, end: Date) {
        guard start < end else { return nil }
        self.start = start
        self.end = end
    }
}

extension Date {
    /// `2026-12-30` on the calendar's clock, for prompts and command output.
    public func isoDay(in calendar: Calendar) -> String {
        var style = Date.ISO8601FormatStyle.iso8601.year().month().day()
        style.timeZone = calendar.timeZone
        return formatted(style)
    }
}

/// The date limit Ask read in a question, and which stored records answer it first.
public struct AskDateFilter: Equatable, Sendable {
    public enum Subject: Equatable, Sendable {
        case anything
        case commitments
        case decisions
    }

    public let range: AskDateRange
    public let subject: Subject

    public init(range: AskDateRange, subject: Subject = .anything) {
        self.range = range
        self.subject = subject
    }
}

public enum AskDateScope: Equatable, Sendable {
    /// Filter by the date expression in the question, when there is exactly one.
    case automatic
    /// Ignore the date expression and search every meeting.
    case allDates
}

/// A question split into the words to search for and the dates to search in.
///
/// English and Spanish expressions are read without a model. Anything that
/// could mean other dates ("before March", "last week or Monday", "due today")
/// gives no filter: a wrong range would hide the meeting with the answer.
public struct AskDatedQuestion: Equatable, Sendable {
    public let question: String
    /// The question without its date expression; empty when nothing else is left.
    public let text: String
    public let filter: AskDateFilter?

    public init(
        _ question: String,
        scope: AskDateScope = .automatic,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.question = question
        guard let reading = Self.reading(question, now: now, calendar: calendar) else {
            text = question
            filter = nil
            return
        }
        switch scope {
        case .automatic:
            text = reading.text
            filter = AskDateFilter(range: reading.range, subject: Self.subject(of: question))
        case .allDates:
            text = reading.text.isEmpty ? question : reading.text
            filter = nil
        }
    }

    public init(undated question: String) {
        self.question = question
        text = question
        filter = nil
    }

    /// What the question is about, without question words or "commit" and "decide".
    public static func topicWords(in text: String) -> [String] {
        AskQuestionWords.contentWords(in: [commitmentPattern, decisionPattern].reduce(text) {
            $0.replacingOccurrences(of: $1, with: " ", options: options)
        })
    }

    private static func reading(
        _ question: String,
        now: Date,
        calendar source: Calendar
    ) -> (text: String, range: AskDateRange)? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = source.timeZone
        calendar.firstWeekday = source.firstWeekday
        calendar.minimumDaysInFirstWeek = source.minimumDaysInFirstWeek

        let words = question.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Digits of other scripts would leave a number half read.
        guard words.allSatisfy({ !$0.isNumber || $0.isASCII }) else { return nil }
        for expression in expressions {
            guard let match = find(expression.pattern, in: words) else { continue }
            let before = String(words[..<match.lowerBound])
            let after = String(words[match.upperBound...])
            guard find(otherTimePattern, in: before + "|" + after) == nil,
                  !expressions.contains(where: { find($0.pattern, in: before + "|" + after) != nil }),
                  find(unsupportedLeadPattern, in: before) == nil,
                  let named = expression.range(String(words[match]), now, calendar)
            else { return nil }
            var range: AskDateRange? = named
            if find(#"\b(?:since|desde)(?: the| el| la)? $"#, in: before) != nil {
                range = tomorrow(after: now, calendar).flatMap { AskDateRange(start: named.start, end: $0) }
            }
            return range.map { (remainder(before: before, after: after), $0) }
        }
        return nil
    }

    private static func remainder(before: String, after: String) -> String {
        let text = (before.replacingOccurrences(of: danglingLeadPattern, with: "", options: options)
            + after.replacingOccurrences(of: #"^['’]s\b"#, with: "", options: options))
            .replacingOccurrences(of: #" +(?=[ ?!.,;:])"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return text.contains(where: \.isLetter) ? text : ""
    }

    private static func subject(of question: String) -> AskDateFilter.Subject {
        if find(commitmentPattern, in: question) != nil { return .commitments }
        return find(decisionPattern, in: question) != nil ? .decisions : .anything
    }
}

// MARK: - Vocabulary

extension AskDatedQuestion {
    private struct Expression: Sendable {
        let pattern: String
        let range: @Sendable (_ matched: String, _ now: Date, Calendar) -> AskDateRange?
    }

    private static let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
    private static let months = RelativeDeadlineParser.monthNumbers.filter {
        $0.key.count > 4 || ["may", "mayo", "june", "july"].contains($0.key)
    }
    private static let monthPattern = months.keys.sorted { $0.count > $1.count }.joined(separator: "|")

    private static let expressions: [Expression] = [
        period(#"\b(?:today|hoy)\b"#, .day, 0),
        period(#"\b(?:yesterday|ayer)\b"#, .day, -1),
        period(#"\b(?:last week|(?:esta )?semana (?:pasada|anterior))\b"#, .weekOfYear, -1),
        period(#"\b(?:this week|esta semana)\b"#, .weekOfYear, 0),
        period(#"\b(?:last month|mes (?:pasado|anterior))\b"#, .month, -1),
        period(#"\b(?:this month|este mes)\b"#, .month, 0),
        period(#"\b(?:last year|a\u00f1o (?:pasado|anterior))\b"#, .year, -1),
        period(#"\b(?:this year|este a\u00f1o)\b"#, .year, 0),
        Expression(
            pattern: #"\b(?:(?:last|past|[u\u00fa]ltim[oa]s) [0-9]{1,3} (?:days?|weeks?|months?|d[i\u00ed]as?"#
                + #"|semanas?|mes(?:es)?)"#
                + #"|past (?:week|month)|[u\u00fa]ltim(?:a semana|o mes))\b"#,
            range: rolling),
        // A bare month name can be a person or a verb: "what did April say", "we may ship".
        Expression(
            pattern: #"(?<=\b(?:in|during|of|since|en|durante|de|desde) )"#
                + #"(?:\#(monthPattern))\b(?: (?:de |del |of )?20[0-9]{2}\b)?"#,
            range: month),
        Expression(pattern: #"\b20[0-9]{2}-[0-9]{2}-[0-9]{2}\b"#, range: day)
    ]

    /// Another moment next to the one that was read makes the range a guess.
    private static let otherTimePattern =
        #"\b(?:now|ahora|tomorrow|(?<!la )ma\u00f1ana|next|to may|pr[o\u00f3]xim[oa]|siguiente"#
        + #"|(?:19|20)[0-9]{2}|q[1-4]|"#
        + (RelativeDeadlineParser.weekdayNames + ["mi\u{e9}rcoles", "s\u{e1}bado"]
            + months.keys.filter { !["may", "march"].contains($0) }).joined(separator: "|") + #")\b"#
    /// "Due today" and "before March" name other dates than the meeting's.
    private static let unsupportedLeadPattern = #"(?:\b(?:before|after|until|till|by|through|than|except|not|for|due"#
        + #"|antes del?|despu[e\u00e9]s del?|hasta|para|excepto|no)(?: the| el| la)?|\b[0-9]{1,2} de) $"#
    private static let danglingLeadPattern =
        #"(?:\b(?:since|in|during|of|on|from|the|desde|en|durante|del?|el|la|los|las) )+$"#

    private static let commitmentPattern = #"\b(?:commit(?:s|ted|ments?)?|promised?|action items?|to-?dos?|i agreed?"#
        + #"|compromisos?|compromet[i\u00ed]|promet[i\u00ed]|pendientes?|acord\u00e9)\b"#
    private static let decisionPattern =
        #"\b(?:decisions?|decided?|agreed?|decisi[o\u00f3]n(?:es)?|decid(?:[i\u00ed]|i[o\u00f3]|imos)"#
        + #"|acuerdos?|acord(?:amos|ado))\b"#

    private static func period(_ pattern: String, _ unit: Calendar.Component, _ offset: Int) -> Expression {
        Expression(pattern: pattern) { _, now, calendar in
            calendar.date(byAdding: unit, value: offset, to: now)
                .flatMap { calendar.dateInterval(of: unit, for: $0) }
                .flatMap { AskDateRange(start: $0.start, end: $0.end) }
        }
    }

    @Sendable
    private static func rolling(_ matched: String, now: Date, calendar: Calendar) -> AskDateRange? {
        let count = find(#"[0-9]+"#, in: matched).flatMap { Int(matched[$0]) } ?? 1
        let unit: Calendar.Component = find("week|semana", in: matched) != nil
            ? .weekOfYear
            : find("month|mes", in: matched) != nil ? .month : .day
        guard let start = calendar.date(byAdding: unit, value: -count, to: calendar.startOfDay(for: now)),
              let end = tomorrow(after: now, calendar)
        else { return nil }
        return AskDateRange(start: start, end: end)
    }

    /// The latest such month that is not in the future, unless the year is given.
    @Sendable
    private static func month(_ matched: String, now: Date, calendar: Calendar) -> AskDateRange? {
        guard let number = matched.split(separator: " ").first.flatMap({ months[$0.lowercased()] }) else { return nil }
        let current = calendar.dateComponents([.year, .month], from: now)
        guard let currentYear = current.year, let currentMonth = current.month else { return nil }
        let year = Int(matched.suffix(4)) ?? (number > currentMonth ? currentYear - 1 : currentYear)
        return calendar.date(from: DateComponents(year: year, month: number))
            .flatMap { calendar.dateInterval(of: .month, for: $0) }
            .flatMap { AskDateRange(start: $0.start, end: $0.end) }
    }

    @Sendable
    private static func day(_ matched: String, now: Date, calendar: Calendar) -> AskDateRange? {
        let parts = matched.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let components = DateComponents(calendar: calendar, year: parts[0], month: parts[1], day: parts[2])
        guard components.isValidDate, let date = components.date else { return nil }
        return calendar.dateInterval(of: .day, for: date).flatMap { AskDateRange(start: $0.start, end: $0.end) }
    }

    private static func tomorrow(after now: Date, _ calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
    }

    private static func find(_ pattern: String, in text: String) -> Range<String.Index>? {
        text.range(of: pattern, options: options)
    }
}

/// Words that say how a question is asked, not what it is about.
public enum AskQuestionWords {
    private static let words: Set<String> = [
        "what", "which", "when", "where", "were", "this", "that", "these", "those", "with", "from", "about",
        "have", "does", "made", "there", "been", "happened", "discussed", "talked",
        "como", "cual", "cuales", "quien", "quienes", "donde", "cuando", "sobre", "para", "esta", "este", "esto",
        "hice", "hizo", "hicimos", "hubo", "paso", "hablamos", "vimos"
    ]

    /// Folded words of four letters or more that can be searched for.
    public static func contentWords(in question: String) -> [String] {
        question
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { $0.count >= 4 && !words.contains($0) }
    }
}
