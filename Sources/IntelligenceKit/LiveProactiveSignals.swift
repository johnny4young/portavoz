import Foundation
import PortavozCore

/// One calm, low-noise proactive whisper emitted during live recording.
/// Pure local heuristics — never invokes an LLM or network request.
public struct LiveProactiveSignal: Identifiable, Equatable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case commitment
        case decision
        case languageSwitch
        case talkBalanceHigh
        case talkBalanceLow
        case meetingEndingSoon
    }

    public let id: UUID
    public let kind: Kind
    /// Compact display snippet (or structured count/code for non-quote signals).
    public let text: String
    /// Complete untruncated text when accepting a commitment or decision into Notes.
    public let fullText: String
    public let detail: String?
    public let dueDate: Date?
    public let suggestedTargetLanguage: String?
    public let timestamp: TimeInterval
    public let segmentID: UUID?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: Kind,
        text: String,
        fullText: String? = nil,
        detail: String? = nil,
        dueDate: Date? = nil,
        suggestedTargetLanguage: String? = nil,
        timestamp: TimeInterval,
        segmentID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.fullText = fullText ?? text
        self.detail = detail
        self.dueDate = dueDate
        self.suggestedTargetLanguage = suggestedTargetLanguage
        self.timestamp = timestamp
        self.segmentID = segmentID
        self.createdAt = createdAt
    }
}

/// Snapshot of live recording state evaluated by `LiveProactiveSignalDetector`.
public struct LiveProactiveSignalContext: Sendable {
    public let closedRow: TranscriptSegment?
    public let captions: [TranscriptSegment]
    public let preferredLanguage: String
    public let translationTarget: String?
    public let pendingObjectiveCount: Int
    public let elapsed: TimeInterval
    public let eventEndDate: Date?
    public let now: Date

    public init(
        closedRow: TranscriptSegment?,
        captions: [TranscriptSegment],
        preferredLanguage: String,
        translationTarget: String?,
        pendingObjectiveCount: Int,
        elapsed: TimeInterval,
        eventEndDate: Date?,
        now: Date = Date()
    ) {
        self.closedRow = closedRow
        self.captions = captions
        self.preferredLanguage = preferredLanguage
        self.translationTarget = translationTarget
        self.pendingObjectiveCount = pendingObjectiveCount
        self.elapsed = elapsed
        self.eventEndDate = eventEndDate
        self.now = now
    }
}

/// Pure, deterministic detector for live proactive whispers. Keeps strict
/// cooldowns and an attention budget of one active signal at a time.
public struct LiveProactiveSignalDetector: Sendable {
    public static let expirationSeconds: TimeInterval = 35
    public static let commitmentCooldown: TimeInterval = 45
    public static let decisionCooldown: TimeInterval = 45
    public static let talkBalanceCooldown: TimeInterval = 600
    public static let lowTalkMinimumElapsed: TimeInterval = 600
    public static let lowTalkMaximumFraction = 0.10
    public static let endingSoonWindowSeconds: TimeInterval = 300

    private var lastEmissionByKind: [LiveProactiveSignal.Kind: TimeInterval] = [:]
    private var processedSegmentIDs: Set<UUID> = []
    private var emittedLanguageSwitch = false
    private var emittedEndingSoon = false

    public init() {}

    public mutating func reset() {
        lastEmissionByKind = [:]
        processedSegmentIDs = []
        emittedLanguageSwitch = false
        emittedEndingSoon = false
    }

    public mutating func evaluate(_ context: LiveProactiveSignalContext) -> LiveProactiveSignal? {
        // Process the closing turn first so time-based nudges never drop a spoken decision/commitment.
        if let row = context.closedRow, processedSegmentIDs.insert(row.id).inserted {
            if let decision = detectDecision(in: row, now: context.now) {
                return decision
            }
            if let commitment = detectCommitment(in: row, now: context.now) {
                return commitment
            }
        }

        if let ending = checkEndingSoon(
            pendingObjectiveCount: context.pendingObjectiveCount,
            elapsed: context.elapsed,
            eventEndDate: context.eventEndDate,
            now: context.now) {
            return ending
        }

        if let language = detectLanguageSwitch(
            captions: context.captions,
            preferredLanguage: context.preferredLanguage,
            translationTarget: context.translationTarget,
            elapsed: context.elapsed,
            now: context.now) {
            return language
        }

        return detectTalkBalance(
            captions: context.captions,
            pendingObjectiveCount: context.pendingObjectiveCount,
            elapsed: context.elapsed,
            now: context.now)
    }

    private mutating func checkEndingSoon(
        pendingObjectiveCount: Int,
        elapsed: TimeInterval,
        eventEndDate: Date?,
        now: Date
    ) -> LiveProactiveSignal? {
        guard !emittedEndingSoon,
              pendingObjectiveCount > 0,
              let endDate = eventEndDate
        else { return nil }
        let remaining = endDate.timeIntervalSince(now)
        guard remaining > 30, remaining <= Self.endingSoonWindowSeconds else { return nil }
        emittedEndingSoon = true
        let minutes = max(1, Int((remaining / 60).rounded(.up)))
        return LiveProactiveSignal(
            kind: .meetingEndingSoon,
            text: String(minutes),
            detail: String(pendingObjectiveCount),
            timestamp: elapsed,
            createdAt: now)
    }

    private mutating func detectDecision(
        in row: TranscriptSegment,
        now: Date
    ) -> LiveProactiveSignal? {
        guard cooldownElapsed(for: .decision, at: row.endTime, cooldown: Self.decisionCooldown)
        else { return nil }
        let full = Self.collapseWhitespace(row.text)
        guard full.count >= 16, !full.contains("?"), !full.contains("\u{00BF}") else { return nil }
        let folded = Self.fold(full)
        guard !Self.decisionNegations.contains(where: { Self.containsPhrase($0, in: folded) }),
              Self.decisionCues.contains(where: { Self.containsPhrase($0, in: folded) })
        else { return nil }
        lastEmissionByKind[.decision] = row.endTime
        return LiveProactiveSignal(
            kind: .decision,
            text: Self.snippet(from: full),
            fullText: full,
            timestamp: row.startTime,
            segmentID: row.id,
            createdAt: now)
    }

    private mutating func detectCommitment(
        in row: TranscriptSegment,
        now: Date
    ) -> LiveProactiveSignal? {
        guard cooldownElapsed(for: .commitment, at: row.endTime, cooldown: Self.commitmentCooldown)
        else { return nil }
        let full = Self.collapseWhitespace(row.text)
        guard full.count >= 16, !full.contains("?"), !full.contains("\u{00BF}") else { return nil }
        let folded = Self.fold(full)
        let hasCue = Self.commitmentCues.contains { Self.containsPhrase($0, in: folded) }
        guard hasCue else { return nil }
        let deadlinePhrase = Self.extractDeadlinePhrase(in: folded)
        let dueDate = deadlinePhrase.flatMap { RelativeDeadlineParser.parse($0, relativeTo: now) }
        // Without an explicit date cue, require a stronger action verb to keep noise low.
        guard dueDate != nil
                || Self.strongCommitmentCues.contains(where: { Self.containsPhrase($0, in: folded) })
        else { return nil }
        lastEmissionByKind[.commitment] = row.endTime
        return LiveProactiveSignal(
            kind: .commitment,
            text: Self.snippet(from: full),
            fullText: full,
            dueDate: dueDate,
            timestamp: row.startTime,
            segmentID: row.id,
            createdAt: now)
    }

    private mutating func detectLanguageSwitch(
        captions: [TranscriptSegment],
        preferredLanguage: String,
        translationTarget: String?,
        elapsed: TimeInterval,
        now: Date
    ) -> LiveProactiveSignal? {
        guard !emittedLanguageSwitch, translationTarget == nil else { return nil }
        let preferred = LanguageCode(preferredLanguage)?.identifier ?? "en"
        guard preferred == "en" || preferred == "es" else { return nil }
        let remoteClosed = captions.suffix(16).dropLast().filter { $0.channel == .system }.suffix(2)
        guard remoteClosed.count == 2 else { return nil }
        let langs = remoteClosed.compactMap { $0.language.flatMap { LanguageCode($0)?.identifier } }
        guard langs.count == 2,
              let first = langs.first,
              langs.allSatisfy({ $0 == first }),
              first == "en" || first == "es",
              first != preferred
        else { return nil }
        emittedLanguageSwitch = true
        return LiveProactiveSignal(
            kind: .languageSwitch,
            text: first,
            suggestedTargetLanguage: preferred,
            timestamp: elapsed,
            createdAt: now)
    }

    private mutating func detectTalkBalance(
        captions: [TranscriptSegment],
        pendingObjectiveCount: Int,
        elapsed: TimeInterval,
        now: Date
    ) -> LiveProactiveSignal? {
        guard let balance = LiveTalkTimePolicy.balance(captions),
              balance.speechSeconds >= LiveTalkTimePolicy.minimumSpeech
        else { return nil }
        let percent = Int((balance.meFraction * 100).rounded())
        if balance.isNotable,
           cooldownElapsed(for: .talkBalanceHigh, at: elapsed, cooldown: Self.talkBalanceCooldown) {
            lastEmissionByKind[.talkBalanceHigh] = elapsed
            return LiveProactiveSignal(
                kind: .talkBalanceHigh,
                text: String(percent),
                timestamp: elapsed,
                createdAt: now)
        }
        if elapsed >= Self.lowTalkMinimumElapsed,
           pendingObjectiveCount > 0,
           balance.meFraction <= Self.lowTalkMaximumFraction,
           cooldownElapsed(for: .talkBalanceLow, at: elapsed, cooldown: Self.talkBalanceCooldown) {
            lastEmissionByKind[.talkBalanceLow] = elapsed
            return LiveProactiveSignal(
                kind: .talkBalanceLow,
                text: String(percent),
                detail: String(pendingObjectiveCount),
                timestamp: elapsed,
                createdAt: now)
        }
        return nil
    }

    private func cooldownElapsed(
        for kind: LiveProactiveSignal.Kind,
        at offset: TimeInterval,
        cooldown: TimeInterval
    ) -> Bool {
        guard let last = lastEmissionByKind[kind] else { return true }
        return offset - last >= cooldown
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func snippet(from collapsed: String) -> String {
        guard collapsed.count > 120 else { return collapsed }
        return String(collapsed.prefix(117)).trimmingCharacters(in: .whitespaces) + "..."
    }

    private static func fold(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func containsPhrase(_ phrase: String, in foldedText: String) -> Bool {
        var searchStart = foldedText.startIndex
        while let range = foldedText.range(of: phrase, range: searchStart..<foldedText.endIndex) {
            let beforeOK = range.lowerBound == foldedText.startIndex
                || !foldedText[foldedText.index(before: range.lowerBound)].isLetter
            let afterOK = range.upperBound == foldedText.endIndex
                || !foldedText[range.upperBound].isLetter
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    // ASCII-folded EN + ES cues (English-source gate clean).
    private static let decisionNegations = [
        "not approved", "wasn't approved", "was not approved", "haven't decided",
        "no aprobado", "no esta aprobado", "no hemos decidido", "no acordamos"
    ]

    private static let decisionCues = [
        "we decided", "let's go with", "lets go with", "agreed on", "we agreed",
        "decision is", "approved", "final decision", "we'll go with",
        "quedamos en", "acordamos", "decidimos", "aprobado", "cerramos en",
        "vamos con eso", "la decision es"
    ]

    private static let commitmentCues = [
        "i'll", "i will", "we'll", "we will", "action item", "follow up",
        "send you", "open a pr", "take care of", "assign to",
        "te lo paso", "te envio", "me encargo", "lo subo", "lo reviso",
        "voy a enviar", "voy a revisar", "quedamos de", "compromiso"
    ]

    private static let strongCommitmentCues = [
        "i'll send", "i will send", "i'll share", "i'll open", "i'll follow up",
        "action item", "take care of",
        "te lo paso", "te envio", "me encargo de", "lo subo", "voy a enviar"
    ]

    private static let spanishMorningPhrases = [
        "esta manana", "por la manana", "en la manana", "de la manana"
    ]

    // Phrases accepted by `RelativeDeadlineParser.parse`.
    private static let deadlinePhrases = [
        "end of the week", "end of week", "next week", "la proxima semana", "proxima semana",
        "tomorrow", "manana", "today", "hoy", "eod",
        "next monday", "next tuesday", "next wednesday", "next thursday", "next friday",
        "el lunes", "el martes", "el miercoles", "el jueves", "el viernes",
        "monday", "tuesday", "wednesday", "thursday", "friday",
        "lunes", "martes", "miercoles", "jueves", "viernes"
    ]

    private static func extractDeadlinePhrase(in foldedText: String) -> String? {
        var sanitized = foldedText
        for morning in spanishMorningPhrases {
            sanitized = sanitized.replacingOccurrences(of: morning, with: " ")
        }
        return deadlinePhrases.first { containsPhrase($0, in: sanitized) }
    }
}
