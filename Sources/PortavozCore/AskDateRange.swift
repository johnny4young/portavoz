import Foundation

/// Closed semantic label for a parsed or explicit Ask date interval.
public enum AskDateRangeKind: Equatable, Hashable, Sendable {
    case today
    case yesterday
    case thisWeek
    case lastWeek
    case pastWeek
    case thisMonth
    case lastMonth
    case pastMonth
    case thisYear
    case lastYear
    case lastDays(Int)
    case lastWeeks(Int)
    case lastMonths(Int)
    case month(year: Int, month: Int)
    case day(year: Int, month: Int, day: Int)
    case since(year: Int, month: Int, day: Int)
    case custom
}

/// Strictly finite half-open interval `[startInclusive, endExclusive)`.
public struct AskDateRange: Equatable, Hashable, Sendable {
    public let kind: AskDateRangeKind
    public let startInclusive: Date
    public let endExclusive: Date

    public init?(
        kind: AskDateRangeKind,
        startInclusive: Date,
        endExclusive: Date
    ) {
        guard startInclusive.timeIntervalSinceReferenceDate.isFinite,
              endExclusive.timeIntervalSinceReferenceDate.isFinite,
              startInclusive < endExclusive
        else { return nil }
        self.kind = kind
        self.startInclusive = startInclusive
        self.endExclusive = endExclusive
    }

    public func contains(_ date: Date) -> Bool {
        date >= startInclusive && date < endExclusive
    }
}

/// How an Ask request determines its temporal filter.
public enum AskDateScope: Equatable, Sendable {
    /// Parse a single unambiguous date expression from the question.
    case auto
    /// Search across all dates while still stripping any recognized date phrase.
    case allTime
    /// Restrict retrieval to an explicit date range.
    case range(AskDateRange)
}

/// Intent inferred from commitment/decision wording to prioritize stored evidence.
public enum AskQueryIntent: Equatable, Sendable {
    case general
    case commitments
    case decisions
}

/// Result of resolving an Ask question against a reference clock and calendar.
public struct AskQueryResolution: Equatable, Sendable {
    public let originalQuestion: String
    public let cleanedQuery: String
    public let dateRange: AskDateRange?
    public let intent: AskQueryIntent

    public init(
        originalQuestion: String,
        cleanedQuery: String,
        dateRange: AskDateRange?,
        intent: AskQueryIntent
    ) {
        self.originalQuestion = originalQuestion
        self.cleanedQuery = cleanedQuery
        self.dateRange = dateRange
        self.intent = intent
    }
}

/// Folded English and Spanish stopwords and generic conversational verbs (`>= 4` chars).
public enum AskQueryStopwords {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public static let words: Set<String> = [
        // English question, function, and temporal words
        "what", "which", "when", "where", "were", "this", "that", "these", "those",
        "with", "from", "about", "into", "have", "does", "made", "there", "their",
        "been", "they", "them", "your", "will", "would", "could", "should",
        "last", "past", "week", "weeks", "month", "months", "year", "years",
        "today", "yesterday", "since",
        // Spanish question, function, and temporal words
        "como", "cual", "cuales", "quien", "quienes", "donde", "cuando", "sobre",
        "para", "entre", "pero", "todo", "todos", "toda", "todas", "esta", "este",
        "esto", "esas", "esos", "hice", "hizo", "hicimos", "hubo", "tiene", "tienen",
        "puede", "pueden", "acerca", "semana", "semanas", "pasada", "pasado",
        "anterior", "ultima", "ultimo", "ultimos", "dias", "meses", "ayer", "desde",
        // Generic conversational verbs (never domain nouns like commit/decision/open/agreed/deadline)
        "happened", "discuss", "discussed", "talked", "covered",
        "paso", "hablamos", "tratamos", "vimos"
    ]

    /// Intent words stripped only when measuring whether topic terms remain.
    public static let intentTerms: Set<String> = [
        "commit", "committed", "commitment", "commitments",
        "promise", "promised", "promises", "action", "item", "items",
        "agree", "agreed",
        "decide", "decided", "decision", "decisions",
        "compromiso", "compromisos", "comprometi", "prometi",
        "pendiente", "pendientes", "acorde", "acordamos", "acordado",
        "decidi", "decidio", "decidimos"
    ]

    public static func fold(_ token: String) -> String {
        token.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: posixLocale)
    }

    public static func isStopword(_ token: String) -> Bool {
        words.contains(fold(token))
    }

    public static func isIntentTerm(_ token: String) -> Bool {
        let folded = fold(token)
        return intentTerms.contains(folded) || folded == "to-do"
    }

    /// Returns folded topic tokens (`>= 4` chars) excluding stopwords and intent terms.
    public static func topicTerms(from query: String) -> [String] {
        var seen = Set<String>()
        return query.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { $0.count >= 4 }
            .map(fold)
            .filter { !isStopword($0) && !isIntentTerm($0) }
            .filter { seen.insert($0).inserted }
    }
}

/// Deterministic EN + ES temporal-expression parser and intent detector.
public enum AskQueryTimeParser {
    private struct TemporalMatch {
        let range: Range<String.Index>
        let dateRange: AskDateRange?
        let isDisqualifying: Bool
    }

    private struct MatchContext {
        let question: String
        let folded: String
        let utf16Starts: [String.Index]?
        let utf16Ends: [String.Index]?
        let now: Date
        let calendar: Calendar

        func convert(_ nsRange: NSRange) -> Range<String.Index>? {
            guard nsRange.location != NSNotFound else { return nil }
            if let utf16Starts, let utf16Ends {
                guard nsRange.length > 0,
                      nsRange.location < utf16Starts.count,
                      nsRange.location + nsRange.length - 1 < utf16Ends.count
                else { return nil }
                return utf16Starts[nsRange.location]..<utf16Ends[nsRange.location + nsRange.length - 1]
            }
            let start = String.Index(utf16Offset: nsRange.location, in: question)
            let end = String.Index(utf16Offset: nsRange.location + nsRange.length, in: question)
            return start..<end
        }
    }

    private struct MonthEntry {
        let name: String
        let month: Int
        let requiresCueWhenLowercase: Bool
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let months: [MonthEntry] = [
        .init(name: "january", month: 1, requiresCueWhenLowercase: false),
        .init(name: "enero", month: 1, requiresCueWhenLowercase: false),
        .init(name: "february", month: 2, requiresCueWhenLowercase: false),
        .init(name: "febrero", month: 2, requiresCueWhenLowercase: false),
        .init(name: "march", month: 3, requiresCueWhenLowercase: false),
        .init(name: "marzo", month: 3, requiresCueWhenLowercase: false),
        .init(name: "april", month: 4, requiresCueWhenLowercase: false),
        .init(name: "abril", month: 4, requiresCueWhenLowercase: false),
        .init(name: "may", month: 5, requiresCueWhenLowercase: true),
        .init(name: "mayo", month: 5, requiresCueWhenLowercase: false),
        .init(name: "june", month: 6, requiresCueWhenLowercase: false),
        .init(name: "junio", month: 6, requiresCueWhenLowercase: false),
        .init(name: "july", month: 7, requiresCueWhenLowercase: false),
        .init(name: "julio", month: 7, requiresCueWhenLowercase: false),
        .init(name: "august", month: 8, requiresCueWhenLowercase: false),
        .init(name: "agosto", month: 8, requiresCueWhenLowercase: false),
        .init(name: "september", month: 9, requiresCueWhenLowercase: false),
        .init(name: "septiembre", month: 9, requiresCueWhenLowercase: false),
        .init(name: "setiembre", month: 9, requiresCueWhenLowercase: false),
        .init(name: "october", month: 10, requiresCueWhenLowercase: false),
        .init(name: "octubre", month: 10, requiresCueWhenLowercase: false),
        .init(name: "november", month: 11, requiresCueWhenLowercase: false),
        .init(name: "noviembre", month: 11, requiresCueWhenLowercase: false),
        .init(name: "december", month: 12, requiresCueWhenLowercase: false),
        .init(name: "diciembre", month: 12, requiresCueWhenLowercase: false)
    ]

    private static let leadingPrepositions: Set<String> = [
        "in", "on", "from", "since", "during", "for", "the", "this",
        "en", "el", "la", "de", "del", "desde", "durante", "por"
    ]

    public static func resolve(
        _ question: String,
        scope: AskDateScope = .auto,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> AskQueryResolution {
        let intent = detectIntent(in: question)
        let cal = gregorianCalendar(matching: calendar)
        let matches = findMatches(in: question, now: now, calendar: cal)
        let singleMatch: TemporalMatch? = {
            guard matches.count == 1, let match = matches.first, !match.isDisqualifying else {
                return nil
            }
            return match
        }()

        switch scope {
        case .auto:
            guard let match = singleMatch, let dateRange = match.dateRange else {
                return AskQueryResolution(
                    originalQuestion: question,
                    cleanedQuery: question,
                    dateRange: nil,
                    intent: intent)
            }
            return AskQueryResolution(
                originalQuestion: question,
                cleanedQuery: strip(range: match.range, from: question),
                dateRange: dateRange,
                intent: intent)

        case .allTime:
            guard let match = singleMatch else {
                return AskQueryResolution(
                    originalQuestion: question,
                    cleanedQuery: question,
                    dateRange: nil,
                    intent: intent)
            }
            let cleaned = strip(range: match.range, from: question)
            return AskQueryResolution(
                originalQuestion: question,
                cleanedQuery: cleaned.isEmpty ? question : cleaned,
                dateRange: nil,
                intent: intent)

        case .range(let explicit):
            let cleaned = singleMatch.map { strip(range: $0.range, from: question) } ?? question
            return AskQueryResolution(
                originalQuestion: question,
                cleanedQuery: cleaned,
                dateRange: explicit,
                intent: intent)
        }
    }

    private static let commitmentRegexes: [NSRegularExpression] = [
        #"\bcommit(?:ted|ment|ments|s)?\b"#,
        #"\bpromise(?:d|s)?\b"#,
        #"\baction\s+items?\b"#,
        #"\bto[-\s]do\b"#,
        #"\bcompromis(?:o|os)\b"#,
        #"\bcomprometi\b"#,
        #"\bprometi\b"#,
        #"\bpendientes?\b"#,
        #"\bacorde\b"#,
        #"\bdid\s+i\s+agree\b"#,
        #"\bi\s+agreed?\b"#
    ].map(compile)

    private static let decisionRegexes: [NSRegularExpression] = [
        #"\bdecid(?:e|ed|es|i|io|imos)\b"#,
        #"\bdecisions?\b"#,
        #"\bwe\s+agreed?\b"#,
        #"\bdid\s+we\s+agree\b"#,
        #"\bacordamos\b"#,
        #"\bacordado\b"#,
        #"\bagreed\b"#
    ].map(compile)

    public static func detectIntent(in question: String) -> AskQueryIntent {
        let folded = AskQueryStopwords.fold(question)
        if commitmentRegexes.contains(where: { matches($0, in: folded) }) {
            return .commitments
        }
        if decisionRegexes.contains(where: { matches($0, in: folded) }) {
            return .decisions
        }
        return .general
    }

    // MARK: - Calendar helpers

    private static func gregorianCalendar(matching source: Calendar) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = source.timeZone
        cal.firstWeekday = source.firstWeekday
        cal.minimumDaysInFirstWeek = source.minimumDaysInFirstWeek
        cal.locale = posixLocale
        return cal
    }

    private static func dayRange(
        offsetDays: Int,
        now: Date,
        calendar: Calendar,
        kind: AskDateRangeKind
    ) -> AskDateRange? {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: offsetDays, to: today),
              let end = calendar.date(byAdding: .day, value: 1, to: start)
        else { return nil }
        return AskDateRange(kind: kind, startInclusive: start, endExclusive: end)
    }

    private static func calendarIntervalRange(
        component: Calendar.Component,
        offset: Int,
        now: Date,
        calendar: Calendar,
        kind: AskDateRangeKind
    ) -> AskDateRange? {
        let anchor: Date? = offset == 0
            ? now
            : calendar.date(byAdding: component, value: offset, to: calendar.startOfDay(for: now))
        guard let anchor, let interval = calendar.dateInterval(of: component, for: anchor) else {
            return nil
        }
        return AskDateRange(kind: kind, startInclusive: interval.start, endExclusive: interval.end)
    }

    private static func rollingRange(
        days: Int? = nil,
        weeks: Int? = nil,
        months: Int? = nil,
        now: Date,
        calendar: Calendar,
        kind: AskDateRangeKind
    ) -> AskDateRange? {
        let today = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
        let start: Date?
        if let days {
            start = calendar.date(byAdding: .day, value: -(days - 1), to: today)
        } else if let weeks {
            start = calendar.date(byAdding: .day, value: -(weeks * 7 - 1), to: today)
        } else if let months {
            start = calendar.date(byAdding: .month, value: -months, to: today)
        } else {
            return nil
        }
        guard let start else { return nil }
        return AskDateRange(kind: kind, startInclusive: start, endExclusive: end)
    }

    private static func monthRange(
        year: Int?,
        month: Int,
        now: Date,
        calendar: Calendar
    ) -> AskDateRange? {
        let nowYear = calendar.component(.year, from: now)
        let nowMonth = calendar.component(.month, from: now)
        let resolvedYear = year ?? (month > nowMonth ? nowYear - 1 : nowYear)
        guard let start = calendar.date(from: DateComponents(year: resolvedYear, month: month, day: 1)),
              let end = calendar.date(byAdding: .month, value: 1, to: start)
        else { return nil }
        return AskDateRange(
            kind: .month(year: resolvedYear, month: month),
            startInclusive: start,
            endExclusive: end)
    }

    private static func exactDate(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return nil
        }
        return calendar.startOfDay(for: date)
    }

    // MARK: - Pattern scanning
}

extension AskQueryTimeParser {
    private static let monthAlternation = months.map(\.name).joined(separator: "|")

    private static let temporalEndpoint =
        #"(?:\d{4}-\d{2}-\d{2}|\d{4}"#
        + #"|(?:this|last|past|next)\s+(?:week|month|year)"#
        + #"|(?:esta|este|ultim[oa]|pasad[oa])\s+(?:semana|mes|ano)"#
        + #"|(?:el\s+|la\s+)?(?:semana|mes|ano)\s+(?:pasad[oa]|anterior)"#
        + #"|today|yesterday|tomorrow|now|hoy|ayer|manana|ahora"#
        + #"|(?:\d{1,2}\s+(?:de\s+)?)?(?:"# + monthAlternation + #")(?:\s+\d{1,2}(?:,?\s+\d{4})?|\s+(?:de\s+)?\d{4})?)"#

    private static let disqualifyingRegexes: [NSRegularExpression] = [
        #"\b(?:before|antes\s+de)\s+(?:\d{4}-\d{2}-\d{2}|[a-z]+\s+\d{4})\b"#,
        #"\bbetween\s+(?:the\s+)?"# + temporalEndpoint + #"\s+and\s+(?:the\s+)?"# + temporalEndpoint + #"\b"#,
        #"\bentre\s+(?:el\s+|la\s+)?"# + temporalEndpoint + #"\s+y\s+(?:el\s+|la\s+)?"# + temporalEndpoint + #"\b"#
    ].map(compile)

    private static let sinceISORegex = compile(#"\b(?:since|desde)\s+(\d{4})-(\d{2})-(\d{2})\b"#)
    private static let standaloneISORegex = compile(#"\b(\d{4})-(\d{2})-(\d{2})\b"#)
    private static let numericRollingRegex = compile(
        #"\b(?:(?:the\s+)?(?:last|past)|(?:los\s+)?ultim[oa]s)"#
        + #"\s+(\d{1,3})\s+(days?|weeks?|months?|dias?|semanas?|mes(?:es)?)\b"#)
    private static let namedMonthsRegex = compile(
        #"\b(?:(in|en)\s+)?("# + monthAlternation + #")(?:\s+(?:de\s+)?(\d{4}))?\b"#)

    private static let relativeRegexSpecs: [(NSRegularExpression, @Sendable (Date, Calendar) -> AskDateRange?)] = [
        (compile(#"\bthis\s+week\b"#), {
            calendarIntervalRange(component: .weekOfYear, offset: 0, now: $0, calendar: $1, kind: .thisWeek)
        }),
        (compile(#"\besta\s+semana\b"#), {
            calendarIntervalRange(component: .weekOfYear, offset: 0, now: $0, calendar: $1, kind: .thisWeek)
        }),
        (compile(#"\blast\s+week\b"#), {
            calendarIntervalRange(component: .weekOfYear, offset: -1, now: $0, calendar: $1, kind: .lastWeek)
        }),
        (compile(#"\b(?:la\s+)?semana\s+(?:pasada|anterior)\b"#), {
            calendarIntervalRange(component: .weekOfYear, offset: -1, now: $0, calendar: $1, kind: .lastWeek)
        }),
        (compile(#"\bpast\s+week\b"#), { rollingRange(days: 7, now: $0, calendar: $1, kind: .pastWeek) }),
        (compile(#"\b(?:la\s+)?ultima\s+semana\b"#), { rollingRange(days: 7, now: $0, calendar: $1, kind: .pastWeek) }),
        (compile(#"\bthis\s+month\b"#), {
            calendarIntervalRange(component: .month, offset: 0, now: $0, calendar: $1, kind: .thisMonth)
        }),
        (compile(#"\beste\s+mes\b"#), {
            calendarIntervalRange(component: .month, offset: 0, now: $0, calendar: $1, kind: .thisMonth)
        }),
        (compile(#"\blast\s+month\b"#), {
            calendarIntervalRange(component: .month, offset: -1, now: $0, calendar: $1, kind: .lastMonth)
        }),
        (compile(#"\b(?:el\s+)?mes\s+(?:pasado|anterior)\b"#), {
            calendarIntervalRange(component: .month, offset: -1, now: $0, calendar: $1, kind: .lastMonth)
        }),
        (compile(#"\bpast\s+month\b"#), { rollingRange(months: 1, now: $0, calendar: $1, kind: .pastMonth) }),
        (compile(#"\b(?:el\s+)?ultimo\s+mes\b"#), { rollingRange(months: 1, now: $0, calendar: $1, kind: .pastMonth) }),
        (compile(#"\bthis\s+year\b"#), {
            calendarIntervalRange(component: .year, offset: 0, now: $0, calendar: $1, kind: .thisYear)
        }),
        (compile(#"\beste\s+ano\b"#), {
            calendarIntervalRange(component: .year, offset: 0, now: $0, calendar: $1, kind: .thisYear)
        }),
        (compile(#"\blast\s+year\b"#), {
            calendarIntervalRange(component: .year, offset: -1, now: $0, calendar: $1, kind: .lastYear)
        }),
        (compile(#"\b(?:el\s+)?ano\s+(?:pasado|anterior)\b"#), {
            calendarIntervalRange(component: .year, offset: -1, now: $0, calendar: $1, kind: .lastYear)
        }),
        (compile(#"\byesterday\b"#), { dayRange(offsetDays: -1, now: $0, calendar: $1, kind: .yesterday) }),
        (compile(#"\bayer\b"#), { dayRange(offsetDays: -1, now: $0, calendar: $1, kind: .yesterday) }),
        (compile(#"\btoday\b"#), { dayRange(offsetDays: 0, now: $0, calendar: $1, kind: .today) }),
        (compile(#"\bhoy\b"#), { dayRange(offsetDays: 0, now: $0, calendar: $1, kind: .today) })
    ]

    private static func makeContext(question: String, now: Date, calendar: Calendar) -> MatchContext {
        if question.utf8.allSatisfy({ $0 < 128 }) {
            return MatchContext(
                question: question,
                folded: question.lowercased(),
                utf16Starts: nil,
                utf16Ends: nil,
                now: now,
                calendar: calendar)
        }
        var folded = String()
        folded.reserveCapacity(question.utf8.count)
        var starts: [String.Index] = []
        var ends: [String.Index] = []
        starts.reserveCapacity(question.utf16.count)
        ends.reserveCapacity(question.utf16.count)
        var index = question.startIndex
        while index < question.endIndex {
            let next = question.index(after: index)
            let piece = AskQueryStopwords.fold(String(question[index..<next]))
            folded.append(piece)
            let units = piece.utf16.count
            for _ in 0..<units {
                starts.append(index)
                ends.append(next)
            }
            index = next
        }
        return MatchContext(
            question: question,
            folded: folded,
            utf16Starts: starts,
            utf16Ends: ends,
            now: now,
            calendar: calendar)
    }

    private static func findMatches(
        in question: String,
        now: Date,
        calendar: Calendar
    ) -> [TemporalMatch] {
        let context = makeContext(question: question, now: now, calendar: calendar)

        if disqualifyingRegexes.contains(where: { matches($0, in: context.folded) }) {
            let full = question.startIndex..<question.endIndex
            return [TemporalMatch(range: full, dateRange: nil, isDisqualifying: true)]
        }

        // `resolve` rejects any query with `matches.count != 1`, so stop once two are found.
        var found: [TemporalMatch] = []
        matchSinceISO(context, into: &found)
        if found.count < 2 { matchStandaloneISO(context, into: &found) }
        if found.count < 2 { matchNumericRolling(context, into: &found) }
        if found.count < 2 { matchRelativePhrases(context, into: &found) }
        if found.count < 2 { matchNamedMonths(context, into: &found) }
        return found
    }

    private static func claim(
        _ range: Range<String.Index>,
        dateRange: AskDateRange?,
        disqualifying: Bool = false,
        into found: inout [TemporalMatch]
    ) {
        guard found.count < 2, !found.contains(where: { $0.range.overlaps(range) }) else { return }
        found.append(TemporalMatch(range: range, dateRange: dateRange, isDisqualifying: disqualifying))
    }

    private static func matchSinceISO(_ context: MatchContext, into found: inout [TemporalMatch]) {
        enumerateMatches(sinceISORegex, in: context.folded, maxMatches: 2 - found.count) { result in
            guard let year = intGroup(1, in: result, text: context.folded),
                  let month = intGroup(2, in: result, text: context.folded),
                  let day = intGroup(3, in: result, text: context.folded),
                  let start = exactDate(year: year, month: month, day: day, calendar: context.calendar),
                  let sourceRange = context.convert(result.range)
            else { return false }
            let today = context.calendar.startOfDay(for: context.now)
            if start <= today, let end = context.calendar.date(byAdding: .day, value: 1, to: today) {
                let range = AskDateRange(
                    kind: .since(year: year, month: month, day: day),
                    startInclusive: start,
                    endExclusive: end)
                claim(sourceRange, dateRange: range, into: &found)
            } else {
                claim(sourceRange, dateRange: nil, disqualifying: true, into: &found)
            }
            return found.count >= 2
        }
    }

    private static func matchStandaloneISO(_ context: MatchContext, into found: inout [TemporalMatch]) {
        enumerateMatches(standaloneISORegex, in: context.folded, maxMatches: 2 - found.count) { result in
            guard let year = intGroup(1, in: result, text: context.folded),
                  let month = intGroup(2, in: result, text: context.folded),
                  let day = intGroup(3, in: result, text: context.folded),
                  let start = exactDate(year: year, month: month, day: day, calendar: context.calendar),
                  let end = context.calendar.date(byAdding: .day, value: 1, to: start),
                  let sourceRange = context.convert(result.range)
            else { return false }
            let range = AskDateRange(
                kind: .day(year: year, month: month, day: day),
                startInclusive: start,
                endExclusive: end)
            claim(sourceRange, dateRange: range, into: &found)
            return found.count >= 2
        }
    }

    private static func matchNumericRolling(_ context: MatchContext, into found: inout [TemporalMatch]) {
        enumerateMatches(numericRollingRegex, in: context.folded, maxMatches: 2 - found.count) { result in
            guard let count = intGroup(1, in: result, text: context.folded),
                  count >= 1,
                  let unitRange = Range(result.range(at: 2), in: context.folded),
                  let sourceRange = context.convert(result.range)
            else { return false }
            let unit = context.folded[unitRange]
            if unit.hasPrefix("day") || unit.hasPrefix("dia"), count <= 366 {
                let range = rollingRange(
                    days: count, now: context.now, calendar: context.calendar, kind: .lastDays(count))
                claim(sourceRange, dateRange: range, into: &found)
            } else if unit.hasPrefix("week") || unit.hasPrefix("semana"), count <= 52 {
                let range = rollingRange(
                    weeks: count, now: context.now, calendar: context.calendar, kind: .lastWeeks(count))
                claim(sourceRange, dateRange: range, into: &found)
            } else if unit.hasPrefix("month") || unit.hasPrefix("mes"), count <= 24 {
                let range = rollingRange(
                    months: count, now: context.now, calendar: context.calendar, kind: .lastMonths(count))
                claim(sourceRange, dateRange: range, into: &found)
            }
            return found.count >= 2
        }
    }

    private static func matchRelativePhrases(_ context: MatchContext, into found: inout [TemporalMatch]) {
        for (regex, builder) in relativeRegexSpecs {
            guard found.count < 2 else { return }
            enumerateMatches(regex, in: context.folded, maxMatches: 2 - found.count) { result in
                guard let sourceRange = context.convert(result.range) else { return false }
                claim(sourceRange, dateRange: builder(context.now, context.calendar), into: &found)
                return found.count >= 2
            }
        }
    }

    private static func matchNamedMonths(_ context: MatchContext, into found: inout [TemporalMatch]) {
        enumerateMatches(namedMonthsRegex, in: context.folded, maxMatches: 2 - found.count) { result in
            let prepRange = result.range(at: 1)
            let hasPrep = prepRange.location != NSNotFound && prepRange.length > 0
            guard let nameRange = Range(result.range(at: 2), in: context.folded),
                  let sourceRange = context.convert(result.range)
            else { return false }
            let name = context.folded[nameRange]
            let year = intGroup(3, in: result, text: context.folded)
            guard let entry = months.first(where: { $0.name == name }) else { return false }
            if entry.requiresCueWhenLowercase && !hasPrep && year == nil {
                return false
            }
            let range = monthRange(year: year, month: entry.month, now: context.now, calendar: context.calendar)
            claim(sourceRange, dateRange: range, into: &found)
            return found.count >= 2
        }
    }

    // MARK: - String cleanup

    private static func strip(range: Range<String.Index>, from question: String) -> String {
        var before = String(question[..<range.lowerBound])
        let after = String(question[range.upperBound...])

        while true {
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            guard let lastSpace = trimmed.lastIndex(where: \.isWhitespace) else {
                if leadingPrepositions.contains(AskQueryStopwords.fold(trimmed)) {
                    before = ""
                }
                break
            }
            let word = String(trimmed[trimmed.index(after: lastSpace)...])
            if leadingPrepositions.contains(AskQueryStopwords.fold(word)) {
                before = String(trimmed[..<lastSpace])
            } else {
                break
            }
        }

        let combined = "\(before) \(after)"
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let orphans = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "\u{00BF}?\u{00A1}!,;:.-"))
        return combined.trimmingCharacters(in: orphans)
    }

    // MARK: - Regex helpers

    private static func compile(_ pattern: String) -> NSRegularExpression {
        // All patterns are static literals verified by unit tests.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: [])
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func enumerateMatches(
        _ regex: NSRegularExpression,
        in text: String,
        maxMatches: Int,
        body: (NSTextCheckingResult) -> Bool
    ) {
        guard maxMatches > 0 else { return }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        regex.enumerateMatches(in: text, options: [], range: nsRange) { result, _, stop in
            guard let result else { return }
            if body(result) {
                stop.pointee = true
            }
        }
    }

    private static func intGroup(_ group: Int, in result: NSTextCheckingResult, text: String) -> Int? {
        let r = result.range(at: group)
        guard r.location != NSNotFound, let range = Range(r, in: text) else { return nil }
        return Int(text[range])
    }
}
