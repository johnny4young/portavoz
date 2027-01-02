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

/// Accepts a date phrase at the end of a question whose main clause asks what
/// was said or decided, or asks for a list of meetings, decisions or notes.
private struct AskDateReading {
    let text: String
    let filter: AskDateFilter

    init?(_ question: String, dates: AskDatePhrase) {
        let words = question.precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).map(String.init)
        // Quotes stay, so a quoted sentence never matches a shape.
        let plain = words.map {
            $0.folding(options: .diacriticInsensitive, locale: nil)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{BF}?\u{A1}!.,;:"))
        }
        let keys = plain.map { $0.lowercased() }
        for length in stride(from: min(9, keys.count - 1), to: 0, by: -1) {
            guard let phrase = dates.read(keys.suffix(length)) else { continue }
            let clause = plain.dropLast(length).joined(separator: " ")
            guard let subject = Self.subject(of: clause, before: phrase) else { return nil }
            text = words.dropLast(length).joined(separator: " ")
            filter = AskDateFilter(range: phrase.range, subject: subject)
            return
        }
        return nil
    }

    /// Nil when the date may belong to something other than the conversation.
    private static func subject(of clause: String, before phrase: AskDatePhrase.Reading) -> AskDateFilter.Subject? {
        if let list = clause.range(of: lists, options: .regularExpression) {
            // "Notas de Julio" may be a person's, unlike "reuniones de julio".
            let mayBeName = phrase.needsNoun && phrase.namesCalendarDate
                && clause.range(of: "(?i)(?:meetings|reuniones)$", options: .regularExpression) == nil
            guard !mayBeName else { return nil }
            return matches(decisions, clause[list]) ? .decisions : .anything
        }
        guard !phrase.needsNoun, let asked = clause.range(of: questions, options: .regularExpression)
        else { return nil }
        let rest = clause[asked.upperBound...]
        guard rest.isEmpty || matches("(?i)(?:talk|talked|speak|spoken) about$", clause[...]) else {
            // "The launch in March" dates the launch.
            return !phrase.namesCalendarDate && matches(topic, rest) && !matches(notATopic, rest) ? .anything : nil
        }
        if matches(mine, clause[asked]) { return .myCommitments }
        return matches(decisions, clause[asked]) ? .decisions : .anything
    }

    private static func matches(_ pattern: String, _ text: Substring) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static let name = #"(?-i:\p{Lu}[\p{L}'-]*(?: \p{Lu}[\p{L}'-]*)?)"#
    private static let who = "(?:we|i|you|they|he|she|the team|\(name))"
    private static let questions = "(?i)^(?:" + [
        "what did \(who) (?:say|decide|discuss|mention|promise|commit(?: to)?|agree(?: to)?|talk|speak)",
        "what ha(?:ve|s) \(who) (?:said|decided|discussed|mentioned|promised|committed(?: to)?|agreed(?: to)?"
            + "|talked|spoken)",
        "what (?:was|has been) (?:said|decided|discussed|mentioned|agreed)",
        "(?:what|which) decisions (?:were (?:made|taken)|did \(who) (?:make|take))",
        "(?:de |a |sobre )?que (?:se )?(?:decidi|decidimos|dije|dijimos|discutimos|acordamos|hable|hablamos"
            + "|mencionamos|prometi|prometimos|me comprometi|nos comprometimos)",
        "(?:de |a |sobre )?que (?:se )?(?:decidio|decidieron|dijo|dijeron|acordo|acordaron|hablo|hablaron"
            + "|menciono|prometio|comprometio)(?: \(name))?",
        "(?:que|cuales) decisiones (?:se tomaron|tomamos|tomo \(name))"
    ].joined(separator: "|") + ")(?= |$)"
    private static let lists = "(?i)^(?:summari[sz]e|summary of|list|resume|resumen de|lista(?: de)?|dame)"
        + "(?: (?:all|the|our|my|todas|las|los|la|mis|nuestras))* "
        + "(?:meetings?|decisions|notes|reuni(?:on|ones)|decisiones|acuerdos|notas)$"
    private static let mine = #"(?i)\bi (?:commit|promis)|comprometi$|prometi$"#
    private static let decisions = "(?i)we (?:decide|agree)|decision|(?:was|been) (?:decided|agreed)"
        + "|decidimos|acordamos|se (?:decidi|acord)|acuerdos"
    private static let topic = #"(?i)^ (?:about|on|regarding|with|sobre|acerca de|con|de)(?: [\p{L}\p{N}&/+.-]+){1,5}$"#
    /// A second verb, a nested clause, a past meeting, or a word that leads to the date.
    private static let notATopic = #"(?i) (?:\p{L}{2,}(?:ed|[aei]d[oa]s?)|(?:sobre|de|con) \p{L}{2,}[aei]r"#
        + "|that|which|what|when|who|if|whether|how|we|i|you|they|he|she|it|is|are|was|were|be|will"
        + "|due|sent|to|before|after|until|since|except"
        + "|than|next|ago|que|lo|quien|cuando|si|como|es|son|fue|para|antes|despues|hasta|desde|excepto|salvo"
        + "|meetings?|calls?|standup|sync|reuni(?:on|ones)|llamadas?|juntas?)(?= |$)"
        + "|(?i) (?:of|by|for|from|in|on|at|as|about|with|and|or|the|not|a|al|del?|por|en|con|sobre|y|o|no)$"
        // "The plan Ana wrote", but not "the Kepler launch".
        + #"|(?-i) (?!(?:about|on|with|the|our|el|la|de|del|sobre|con) )\p{Ll}+ \p{Lu}\p{L}+ \p{Ll}"#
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

/// Words that carry no meaning on their own, so they are not search terms.
public enum AskQuestionWords {
    private static let words = Set("""
        a an the of to in on at by for from with about and or not is are was were be been do does did has have had
        i me my we you he she they what which who when where why how this that these those there
        el la los las un una de del al en con por para sobre y o no se mi nos lo su que quien quienes cual cuales
        como cuando donde es son fue esta este esto
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// The words of a question to look up inside a date range, short ones included.
    public static func searchTerms(in question: String) -> [String] {
        question.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter {
                $0.count > 1 && !words.contains($0.folding(
                    options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")))
            }
    }
}
