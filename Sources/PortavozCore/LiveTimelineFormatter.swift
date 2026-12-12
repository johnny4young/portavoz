import Foundation

/// One confirmed spoken turn projected into a live chronological timeline.
public struct LiveTimelineTurn: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let startTime: TimeInterval
    public let speakerLabel: String
    public let text: String

    public init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        speakerLabel: String,
        text: String
    ) {
        self.id = id
        self.startTime = startTime
        self.speakerLabel = speakerLabel
        self.text = text
    }
}

/// Deterministic formatting and bounding controls for a live meeting timeline.
public struct LiveTimelineOptions: Sendable, Equatable {
    public static let defaultMaxEntries = 200
    public static let defaultMaxCharacters = 16_000
    public static let defaultWindowMinutes = 15
    public static let minimumWindowMinutes = 1
    public static let maximumWindowMinutes = 30

    public var markersOnly: Bool
    public var lastMinutes: Int?
    public var referenceElapsed: TimeInterval?
    public var maxEntries: Int
    public var maxCharacters: Int
    public var timeZone: TimeZone
    public var includeTitleHeader: Bool

    public init(
        markersOnly: Bool = false,
        lastMinutes: Int? = nil,
        referenceElapsed: TimeInterval? = nil,
        maxEntries: Int = Self.defaultMaxEntries,
        maxCharacters: Int = Self.defaultMaxCharacters,
        timeZone: TimeZone = .current,
        includeTitleHeader: Bool = false
    ) {
        self.markersOnly = markersOnly
        self.lastMinutes = lastMinutes
        self.referenceElapsed = referenceElapsed
        self.maxEntries = maxEntries
        self.maxCharacters = maxCharacters
        self.timeZone = timeZone
        self.includeTitleHeader = includeTitleHeader
    }

    /// Clamps an optional caller-supplied window to the allowed 1…30 minute
    /// range, defaulting to 15 minutes when omitted.
    public static func clampWindowMinutes(_ requested: Int?) -> Int {
        guard let requested else { return defaultWindowMinutes }
        return min(max(requested, minimumWindowMinutes), maximumWindowMinutes)
    }
}

/// Bounded chronological rendering of an active meeting's turns and markers.
public struct LiveTimelineSnapshot: Sendable, Equatable {
    public let text: String
    public let entryCount: Int
    public let totalMatchedCount: Int
    public let truncated: Bool
    public let markerCount: Int
    public let turnCount: Int

    public init(
        text: String,
        entryCount: Int,
        totalMatchedCount: Int,
        truncated: Bool,
        markerCount: Int,
        turnCount: Int
    ) {
        self.text = text
        self.entryCount = entryCount
        self.totalMatchedCount = totalMatchedCount
        self.truncated = truncated
        self.markerCount = markerCount
        self.turnCount = turnCount
    }
}

/// Pure, deterministic formatter that merges anchored notes/markers (`[Decision]`,
/// `[Action]`, `[Question]`, plain notes) with confirmed spoken turns in real
/// wall-clock order (`HH:mm` from `meetingStartedAt + offset`).
///
/// Produces clean Slack/Markdown-ready lines without inventing text for silent
/// channels or unboundedly growing clipboard/MCP payloads.
public enum LiveTimelineFormatter: Sendable {
    private enum EntryKind {
        case turn
        case marker
    }

    private struct Entry {
        let timestamp: TimeInterval
        let kindRank: Int
        let originalIndex: Int
        let kind: EntryKind
        let line: String
    }

    public static func format(
        meetingTitle: String? = nil,
        meetingStartedAt: Date,
        turns: [LiveTimelineTurn],
        contextItems: [ContextItem],
        options: LiveTimelineOptions = LiveTimelineOptions()
    ) -> LiveTimelineSnapshot {
        let entries = buildSortedEntries(
            meetingStartedAt: meetingStartedAt,
            turns: turns,
            contextItems: contextItems,
            options: options)

        guard !entries.isEmpty else {
            return LiveTimelineSnapshot(
                text: "",
                entryCount: 0,
                totalMatchedCount: 0,
                truncated: false,
                markerCount: 0,
                turnCount: 0)
        }

        let header = titleHeader(meetingTitle: meetingTitle, include: options.includeTitleHeader)
        let maxEntries = max(1, options.maxEntries)
        let maxCharacters = max(64, options.maxCharacters)

        let totalMatched = entries.count
        var kept = entries.count > maxEntries ? Array(entries.suffix(maxEntries)) : entries
        var truncated = kept.count < totalMatched

        let headerPrefix = header.map { $0 + "\n\n" } ?? ""
        let bodyBudget = max(32, maxCharacters - headerPrefix.count)

        while kept.count > 1 && joinedLength(of: kept) > bodyBudget {
            kept.removeFirst()
            truncated = true
        }

        var lines = kept.map(\.line)
        if lines.count == 1, lines[0].count > bodyBudget {
            lines[0] = truncateSingleLine(lines[0], limit: bodyBudget)
            truncated = true
        }

        let markerCount = kept.reduce(0) { $0 + ($1.kind == .marker ? 1 : 0) }
        let turnCount = kept.reduce(0) { $0 + ($1.kind == .turn ? 1 : 0) }
        let fullText = headerPrefix + lines.joined(separator: "\n")

        return LiveTimelineSnapshot(
            text: fullText,
            entryCount: kept.count,
            totalMatchedCount: totalMatched,
            truncated: truncated,
            markerCount: markerCount,
            turnCount: turnCount)
    }

    private static func buildSortedEntries(
        meetingStartedAt: Date,
        turns: [LiveTimelineTurn],
        contextItems: [ContextItem],
        options: LiveTimelineOptions
    ) -> [Entry] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = options.timeZone

        var rawEntries: [Entry] = []
        if !options.markersOnly {
            rawEntries.append(contentsOf: turnEntries(
                turns, startedAt: meetingStartedAt, calendar: calendar))
        }
        rawEntries.append(contentsOf: markerEntries(
            contextItems, startedAt: meetingStartedAt, calendar: calendar))
        guard !rawEntries.isEmpty else { return [] }

        let windowed = applyWindow(to: rawEntries, options: options)
        return windowed.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            if lhs.kindRank != rhs.kindRank { return lhs.kindRank < rhs.kindRank }
            return lhs.originalIndex < rhs.originalIndex
        }
    }

    private static func turnEntries(
        _ turns: [LiveTimelineTurn],
        startedAt: Date,
        calendar: Calendar
    ) -> [Entry] {
        turns.enumerated().compactMap { index, turn in
            guard TranscriptContentPolicy.hasLexicalContent(turn.text) else { return nil }
            let cleanedText = collapseWhitespace(turn.text)
            guard !cleanedText.isEmpty else { return nil }
            let timestamp = sanitizedOffset(turn.startTime)
            let clock = wallClock(startedAt: startedAt, offset: timestamp, calendar: calendar)
            let cleanedSpeaker = collapseWhitespace(turn.speakerLabel)
            let speaker = cleanedSpeaker.isEmpty ? "Speaker" : cleanedSpeaker
            return Entry(
                timestamp: timestamp,
                kindRank: 0,
                originalIndex: index,
                kind: .turn,
                line: "- \(clock) · \(speaker): \(cleanedText)")
        }
    }

    private static func markerEntries(
        _ contextItems: [ContextItem],
        startedAt: Date,
        calendar: Calendar
    ) -> [Entry] {
        contextItems.enumerated().compactMap { index, item in
            guard item.kind != .objective else { return nil }
            let trimmed = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let formatted = formatMarkerContent(trimmed) else { return nil }
            let timestamp = sanitizedOffset(item.timestamp)
            let clock = wallClock(startedAt: startedAt, offset: timestamp, calendar: calendar)
            return Entry(
                timestamp: timestamp,
                kindRank: 1,
                originalIndex: index,
                kind: .marker,
                line: "- \(clock) · \(formatted)")
        }
    }

    private static func formatMarkerContent(_ trimmed: String) -> String? {
        if let parsed = ContextItem.NoteMarker.parse(trimmed) {
            let body = collapseWhitespace(parsed.body)
            guard !body.isEmpty else { return nil }
            return "\(parsed.marker.prefix) \(body)"
        }
        let body = collapseWhitespace(trimmed)
        guard !body.isEmpty else { return nil }
        return "[Note] \(body)"
    }

    private static func applyWindow(
        to entries: [Entry],
        options: LiveTimelineOptions
    ) -> [Entry] {
        guard let minutes = options.lastMinutes else { return entries }
        let windowSeconds = TimeInterval(max(1, minutes) * 60)
        let maxTimestamp = entries.map(\.timestamp).max() ?? 0
        let reference = options.referenceElapsed.map(sanitizedOffset) ?? 0
        let anchor = max(reference, maxTimestamp)
        let cutoff = max(0, anchor - windowSeconds)
        return entries.filter { $0.timestamp >= cutoff }
    }

    private static func sanitizedOffset(_ offset: TimeInterval) -> TimeInterval {
        guard offset.isFinite else { return 0 }
        return max(0, offset)
    }

    private static func wallClock(
        startedAt: Date,
        offset: TimeInterval,
        calendar: Calendar
    ) -> String {
        let moment = startedAt.addingTimeInterval(offset)
        let components = calendar.dateComponents([.hour, .minute], from: moment)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let hh = hour < 10 ? "0\(hour)" : "\(hour)"
        let mm = minute < 10 ? "0\(minute)" : "\(minute)"
        return "\(hh):\(mm)"
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func titleHeader(meetingTitle: String?, include: Bool) -> String? {
        guard include, let meetingTitle else { return nil }
        let cleaned = collapseWhitespace(meetingTitle)
        guard !cleaned.isEmpty else { return nil }
        return "# \(cleaned)"
    }

    private static func joinedLength(of entries: [Entry]) -> Int {
        guard !entries.isEmpty else { return 0 }
        let contentLength = entries.reduce(0) { $0 + $1.line.count }
        return contentLength + max(0, entries.count - 1)
    }

    private static func truncateSingleLine(_ line: String, limit: Int) -> String {
        guard limit > 1 else { return "…" }
        return String(line.prefix(limit - 1)) + "…"
    }
}
