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
        case myCommitments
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
    /// Filter when the question clearly says when the meeting took place.
    case automatic
    /// Ignore the date expression and search every meeting.
    case allDates
}

/// A question split into the words to search for and the dates to search in.
///
/// A wrong range hides the meeting with the answer and a missed one costs
/// little, so a date filters only as a complete phrase that says when something
/// was said or decided: "What did we decide about pricing last week?".
public struct AskDatedQuestion: Equatable, Sendable {
    public let question: String
    /// The question without its date phrase.
    public let text: String
    public let filter: AskDateFilter?

    public init(
        _ question: String,
        scope: AskDateScope = .automatic,
        now: Date = Date(),
        calendar source: Calendar = .current
    ) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = source.timeZone
        calendar.firstWeekday = source.firstWeekday
        calendar.minimumDaysInFirstWeek = source.minimumDaysInFirstWeek
        self.question = question
        let reading = AskDateReading(question, dates: AskDatePhrase(now: now, calendar: calendar))
        text = reading?.text ?? question
        filter = scope == .automatic ? reading?.filter : nil
    }

    public init(undated question: String) {
        self.question = question
        text = question
        filter = nil
    }
}

/// Finds the one date phrase at either end of a question that says when it was talked about.
private struct AskDateReading {
    let text: String
    let filter: AskDateFilter

    init?(_ question: String, dates: AskDatePhrase) {
        let words = question.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).map(String.init)
        // Quoted words carry the speaker's dates, not the meeting's.
        guard !words.contains(where: { $0.contains(where: "\"“”«»‘".contains) || $0.hasPrefix("'") })
        else { return nil }
        let keys = words.map(AskQuestionWords.key)
        for length in stride(from: min(9, keys.count - 1), to: 0, by: -1) {
            if let phrase = dates.read(keys.suffix(length)) {
                self.init(words, Array(keys.dropLast(length)), phrase, atEnd: true)
                return
            }
            if let phrase = dates.read(keys.prefix(length)) {
                guard words[length - 1].hasSuffix(",") || Self.interrogatives.contains(keys[length]) else { return nil }
                self.init(words, Array(keys.dropFirst(length)), phrase, atEnd: false)
                return
            }
        }
        return nil
    }

    private init?(
        _ words: [String],
        _ rest: [String],
        _ phrase: AskDatePhrase.Reading,
        atEnd: Bool
    ) {
        guard Self.otherTimes.isDisjoint(with: rest),
              !rest.contains(where: { $0.wholeMatch(of: /(?:19|20)[0-9]{2}.*|q[1-4]/) != nil }),
              let said = rest.indices.last(where: { Self.saysWhen(rest, $0) })
        else { return nil }
        if atEnd {
            let between = rest[(said + 1)...]
            // "Notas de Julio" may be a person's, unlike "reuniones de julio".
            let isNoun = (phrase.namesCalendarDate ? Self.meetings : Self.nouns).contains(rest[said])
            guard phrase.needsNoun ? isNoun && between.isEmpty : Self.connects(rest[said], between, phrase)
            else { return nil }
        } else if phrase.needsNoun {
            return nil
        }
        text = (atEnd ? words.prefix(rest.count) : words.suffix(rest.count)).joined(separator: " ")
        filter = AskDateFilter(range: phrase.range, subject: Self.subject(rest, said))
    }

    /// What may stand between "decide" and the date: nothing, a left over "to",
    /// who spoke in "dijo Ana", and then "about" with a topic. "In March" after a
    /// topic may be the topic's own date.
    private static func connects(
        _ said: String, _ between: ArraySlice<String>, _ phrase: AskDatePhrase.Reading
    ) -> Bool {
        guard let first = between.first, let last = between.last else { return true }
        let isLeftOver = stranded[first]?.contains(said) == true
            || (namesSpeakerAfter.contains(said) && !linking.contains(first) && !clauses.contains(first))
        if between.count == 1 { return isLeftOver }
        let topic = isLeftOver && topicLeads.contains(between[between.startIndex + 1]) ? between.dropFirst() : between
        return !phrase.namesCalendarDate && topic.count > 1 && topic.first.map(topicLeads.contains) == true
            && !linking.contains(last) && clauses.isDisjoint(with: topic)
    }

    private static func saysWhen(_ keys: [String], _ index: Int) -> Bool {
        let key = keys[index]
        if happened.contains(key) { return index == 1 && ["what", "que"].contains(keys[0]) && keys.count == 2 }
        if made.contains(key) { return !decisionWords.isDisjoint(with: keys) }
        return past.contains(key) || nouns.contains(key) || (bare.contains(key) && keys[..<index].contains("did"))
    }

    private static func subject(_ keys: [String], _ said: Int) -> AskDateFilter.Subject {
        if ["comprometi", "prometi"].contains(keys[said])
            || (["commit", "promise"].contains(keys[said]) && keys[..<said].last == "i") { return .myCommitments }
        return decisionWords.isDisjoint(with: keys) ? .anything : .decisions
    }
}

// MARK: - Vocabulary

extension AskDateReading {
    private static let interrogatives: Set<String> = [
        "what", "which", "who", "how", "did", "que", "quien", "quienes", "cual", "cuales", "como", "de", "a", "sobre"
    ]
    private static let happened: Set<String> = ["happened", "paso", "hubo"]
    private static let made: Set<String> = ["made", "taken", "tomo", "tomamos", "tomaron"]
    private static let meetings: Set<String> = ["meeting", "meetings", "reunion", "reuniones"]
    private static let nouns = meetings.union([
        "decision", "decisions", "notes", "decisiones", "acuerdos", "notas"
    ])
    private static let past: Set<String> = [
        "said", "discussed", "talked", "spoke", "decided", "agreed", "mentioned", "committed", "promised", "met",
        "dijo", "dijeron", "dijimos", "hablo", "hablamos", "hablaron", "decidi", "decidio", "decidimos", "decidieron",
        "acordamos", "acordaron", "menciono", "vimos", "comprometi", "comprometio", "comprometimos",
        "prometi", "prometio"
    ]
    private static let namesSpeakerAfter: Set<String> = [
        "dijo", "hablo", "decidio", "menciono", "comprometio", "prometio"
    ]
    /// Present forms are about the past only after "did".
    private static let bare: Set<String> = [
        "say", "discuss", "talk", "speak", "decide", "agree", "mention", "commit", "promise", "meet"
    ]
    private static let decisionWords: Set<String> = [
        "decide", "decided", "decision", "decisions", "agreed", "decisiones", "decidi", "decidio", "decidimos",
        "decidieron", "acordamos", "acordaron", "acuerdos"
    ]
    /// Words that change how a question is asked, already covered by its stored records or dates.
    static let searchNoise = happened.union(made).union(nouns).union(past).union(bare).union(decisionWords)

    private static let stranded: [String: Set<String>] = [
        "to": ["commit", "committed", "agree", "agreed", "talk", "talked", "speak", "spoke"],
        "about": ["talk", "talked", "speak", "spoke"],
        "with": ["talk", "talked", "speak", "spoke", "meet", "met"],
        "on": ["decide", "decided", "agree", "agreed"]
    ]
    private static let topicLeads: Set<String> = [
        "about", "on", "regarding", "with", "sobre", "acerca", "con", "de", "del"
    ]
    private static let linking: Set<String> = [
        "to", "of", "by", "for", "from", "in", "on", "at", "as", "about", "with", "and", "or", "the", "not",
        "is", "are", "was", "were", "a", "al", "de", "del", "para", "por", "en", "con", "sobre", "y", "o", "no",
        "es", "son", "fue", "sera"
    ]
    private static let clauses: Set<String> = [
        "what", "when", "who", "whether", "if", "that", "which", "how", "que", "cuando", "quien", "si", "como"
    ]
    /// A second time, a limit or an obligation: the phrase may not be the meeting's date.
    private static let otherTimes = Set(RelativeDeadlineParser.weekdayNames)
        .union(RelativeDeadlineParser.monthNumbers.keys.filter { $0.count > 3 || $0 == "may" })
        .union([
            "today", "yesterday", "tomorrow", "tonight", "now", "day", "days", "week", "weeks", "month", "months",
            "quarter", "year", "years", "hoy", "ayer", "manana", "anteayer", "ahora", "dia", "dias", "semana",
            "semanas", "mes", "meses", "trimestre", "ano", "anos",
            "before", "after", "until", "till", "since", "between", "prior", "except", "excluding", "besides", "than",
            "compared", "versus", "vs", "next", "ago", "antes", "despues", "hasta", "desde", "entre", "excepto",
            "salvo", "menos", "anterior", "anteriores", "previo", "proximo", "proxima",
            "due", "deadline", "deadlines", "deliver", "will", "be", "should", "must", "need", "needs",
            "entregar", "entrega", "vence", "vencen", "plazo", "hay", "tengo", "tenemos", "debo", "debemos"
        ])
}

/// The closed list of phrases that name past dates.
private struct AskDatePhrase {
    struct Reading {
        let range: AskDateRange
        /// A month or a day can also date the topic; "last week" rarely does.
        var namesCalendarDate = false
        /// "From yesterday" dates a noun, as in "the decisions from yesterday".
        var needsNoun = false
    }

    let now: Date
    let calendar: Calendar

    func read(_ keys: ArraySlice<String>) -> Reading? {
        guard let first = keys.first else { return nil }
        if ["since", "desde"].contains(first) {
            guard let start = named(keys.dropFirst()), let end = tomorrow,
                  let range = AskDateRange(start: start.range.start, end: end)
            else { return nil }
            return Reading(range: range, namesCalendarDate: start.namesCalendarDate)
        }
        if ["from", "of", "de", "del"].contains(first) {
            let rest = first == "del" ? ["el"] + keys.dropFirst() : keys.dropFirst()
            return named(rest).map {
                Reading(range: $0.range, namesCalendarDate: $0.namesCalendarDate, needsNoun: true)
            }
        }
        let lead = ["in", "on", "during", "over", "en", "durante"].contains(first) ? first : nil
        guard let reading = named(lead == nil ? keys : keys.dropFirst()) else { return nil }
        // A month alone may be a name.
        return lead == nil && RelativeDeadlineParser.monthNumbers[first] != nil ? nil : reading
    }

    private func named(_ keys: ArraySlice<String>) -> Reading? {
        let phrase = keys.joined(separator: " ")
        let range: AskDateRange?
        switch phrase {
        case "today", "hoy": range = period(.day, 0)
        case "yesterday", "ayer": range = period(.day, -1)
        case "this week", "esta semana": range = period(.weekOfYear, 0)
        case "last week", "la semana pasada": range = period(.weekOfYear, -1)
        case "this month", "este mes": range = period(.month, 0)
        case "last month", "el mes pasado": range = period(.month, -1)
        default:
            if let match = phrase.wholeMatch(
                of: /(?:the |los |las )?(?:last|past|ultim[oa]s) ([0-9]{1,3}) (days?|weeks?|dias?|semanas?)/) {
                let isWeek = match.2.hasPrefix("week") || match.2.hasPrefix("semana")
                range = Int(match.1).flatMap { rolling($0, isWeek ? .weekOfYear : .day) }
            } else {
                return (month(phrase) ?? day(phrase)).flatMap {
                    $0.start <= now ? Reading(range: $0, namesCalendarDate: true) : nil
                }
            }
        }
        return range.map { Reading(range: $0) }
    }

    private func period(_ unit: Calendar.Component, _ offset: Int) -> AskDateRange? {
        calendar.date(byAdding: unit, value: offset, to: now).flatMap { interval(unit, $0) }
    }

    private func rolling(_ count: Int, _ unit: Calendar.Component) -> AskDateRange? {
        guard let start = calendar.date(byAdding: unit, value: -count, to: calendar.startOfDay(for: now)),
              let end = tomorrow
        else { return nil }
        return AskDateRange(start: start, end: end)
    }

    /// The latest such month that is not in the future, unless the year is given.
    private func month(_ phrase: String) -> AskDateRange? {
        guard let match = phrase.wholeMatch(of: /([a-z]+)(?: (?:de |del |of )?(20[0-9]{2}))?/),
              let number = RelativeDeadlineParser.monthNumbers[String(match.1)], match.1.count > 3 || match.1 == "may"
        else { return nil }
        let current = calendar.dateComponents([.year, .month], from: now)
        guard let currentYear = current.year, let currentMonth = current.month else { return nil }
        let year = match.2.flatMap { Int($0) } ?? (number > currentMonth ? currentYear - 1 : currentYear)
        return calendar.date(from: DateComponents(year: year, month: number)).flatMap { interval(.month, $0) }
    }

    private func day(_ phrase: String) -> AskDateRange? {
        guard let match = phrase.wholeMatch(of: /(?:el )?(20[0-9]{2})-([0-9]{2})-([0-9]{2})/) else { return nil }
        let components = DateComponents(
            calendar: calendar, year: Int(match.1), month: Int(match.2), day: Int(match.3))
        guard components.isValidDate else { return nil }
        return components.date.flatMap { interval(.day, $0) }
    }

    private func interval(_ unit: Calendar.Component, _ date: Date) -> AskDateRange? {
        calendar.dateInterval(of: unit, for: date).flatMap { AskDateRange(start: $0.start, end: $0.end) }
    }

    private var tomorrow: Date? {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
    }
}

/// Words that say how a question is asked, not what it is about.
public enum AskQuestionWords {
    private static let words: Set<String> = [
        "what", "which", "when", "where", "were", "this", "that", "these", "those", "with", "from", "about",
        "have", "does", "been", "como", "cual", "cuales", "quien", "quienes", "donde", "cuando", "sobre", "para",
        "esta", "este", "esto"
    ]

    /// Folded words that name the topic of a dated question: four letters or
    /// more, and shorter names written in capitals, such as "API".
    public static func topic(of question: String) -> [String] {
        let hasLowercase = question.contains(where: \.isLowercase)
        return question.split(whereSeparator: \.isWhitespace).compactMap { raw in
            let key = key(String(raw))
            let isName = hasLowercase && key.count > 1 && !raw.contains(where: \.isLowercase)
                && raw.contains(where: \.isLetter)
            return (key.count >= 4 || isName) && !words.contains(key) && !AskDateReading.searchNoise.contains(key)
                ? key : nil
        }
    }

    /// Whether a text holds any of the topic's words.
    public static func text(_ text: String, mentions topic: [String]) -> Bool {
        func parts(_ value: String) -> Set<String> {
            Set(key(value).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        }
        let words = parts(text)
        return topic.contains { parts($0).isSubset(of: words) }
    }

    static func key(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .punctuationCharacters)
    }
}
