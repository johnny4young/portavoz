import Foundation
import PortavozCore

/// Storage- and model-independent material shown before an upcoming meeting.
public struct MeetingBrief: Codable, Equatable, Sendable {
    public typealias ExportedFollowUp = ExportedMeetingFollowUp

    public let event: UpcomingEvent
    public let related: [RelatedMeeting]
    public let openItems: [OpenItem]
    public let whatToKnow: [KnowPoint]
    public let exportedFollowUps: [ExportedFollowUp]

    public init(
        event: UpcomingEvent,
        related: [RelatedMeeting],
        openItems: [OpenItem],
        whatToKnow: [KnowPoint],
        exportedFollowUps: [ExportedFollowUp] = []
    ) {
        self.event = event
        self.related = related
        self.openItems = openItems
        self.whatToKnow = whatToKnow
        self.exportedFollowUps = exportedFollowUps
    }

    private enum CodingKeys: String, CodingKey {
        case event
        case related
        case openItems
        case whatToKnow
        case exportedFollowUps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            event: try container.decode(UpcomingEvent.self, forKey: .event),
            related: try container.decode([RelatedMeeting].self, forKey: .related),
            openItems: try container.decode([OpenItem].self, forKey: .openItems),
            whatToKnow: try container.decode([KnowPoint].self, forKey: .whatToKnow),
            exportedFollowUps: try container.decodeIfPresent(
                [ExportedFollowUp].self,
                forKey: .exportedFollowUps) ?? [])
    }

    public struct RelatedMeeting:
        Codable, Identifiable, Equatable, Sendable {
        public var id: MeetingID { meetingID }
        public let meetingID: MeetingID
        public let title: String
        public let overview: String
        public let matchedTerms: [String]
        public let snippet: String

        public init(
            meetingID: MeetingID,
            title: String,
            overview: String,
            matchedTerms: [String],
            snippet: String
        ) {
            self.meetingID = meetingID
            self.title = title
            self.overview = overview
            self.matchedTerms = matchedTerms
            self.snippet = snippet
        }
    }

    public struct OpenItem: Codable, Identifiable, Equatable, Sendable {
        public let id: UUID
        public let meetingID: MeetingID
        public let meetingTitle: String
        public let text: String

        public init(
            id: UUID,
            meetingID: MeetingID,
            meetingTitle: String,
            text: String
        ) {
            self.id = id
            self.meetingID = meetingID
            self.meetingTitle = meetingTitle
            self.text = text
        }
    }

    public struct SynthesisSource: Equatable, Sendable {
        public let meetingID: MeetingID
        public let meetingTitle: String
        public let overview: String

        public init(
            meetingID: MeetingID,
            meetingTitle: String,
            overview: String
        ) {
            self.meetingID = meetingID
            self.meetingTitle = meetingTitle
            self.overview = overview
        }
    }

    public struct SynthesisPoint: Equatable, Sendable {
        public let text: String
        public let sourceIndex: Int

        public init(text: String, sourceIndex: Int) {
            self.text = text
            self.sourceIndex = sourceIndex
        }
    }

    public struct KnowPoint: Codable, Identifiable, Equatable, Sendable {
        public let id: UUID
        public let text: String
        public let meetingID: MeetingID
        public let meetingTitle: String

        public init(
            id: UUID = UUID(),
            text: String,
            meetingID: MeetingID,
            meetingTitle: String
        ) {
            self.id = id
            self.text = text
            self.meetingID = meetingID
            self.meetingTitle = meetingTitle
        }
    }
}

public protocol MeetingBriefLibraryReading: Sendable {
    func meetingBriefSummaryMarkdowns(
        for meetingIDs: [MeetingID]
    ) async throws -> [MeetingID: String]
    func openMeetingBriefItems(limit: Int) async throws -> [MeetingBrief.OpenItem]
    func exportedFollowUpsForMeetingBrief(
        attendees: [String],
        relatedMeetingIDs: [MeetingID],
        before date: Date,
        limit: Int
    ) async throws -> [MeetingBrief.ExportedFollowUp]
}

public extension MeetingBriefLibraryReading {
    func exportedFollowUpsForMeetingBrief(
        attendees: [String],
        relatedMeetingIDs: [MeetingID],
        before date: Date,
        limit: Int
    ) async throws -> [MeetingBrief.ExportedFollowUp] {
        []
    }
}

/// Remembers which past meeting an upcoming event continues.
public protocol MeetingBriefSourceRecording: Sendable {
    /// The latest meeting recorded from the event, else the latest same-title one.
    func previousMeetingBriefOccurrence(
        eventID: String,
        title: String,
        before date: Date
    ) async throws -> MeetingID?
    /// A nil source clears what was recorded for the event.
    func recordMeetingBriefSource(
        eventID: String,
        eventStartAt: Date,
        sourceMeetingID: MeetingID?
    ) async throws
}

public protocol MeetingBriefSynthesizing: Sendable {
    func synthesizeMeetingBrief(
        eventTitle: String,
        sources: [MeetingBrief.SynthesisSource]
    ) async throws -> [MeetingBrief.SynthesisPoint]
}

/// Builds a degradable pre-meeting brief from shared Ask evidence, current
/// summaries, open commitments, and optional grounded synthesis.
public struct PrepareMeetingBrief: ApplicationUseCase {
    private let ask: AskMeetings
    private let library: any MeetingBriefLibraryReading
    private let synthesizer: any MeetingBriefSynthesizing
    private let sources: any MeetingBriefSourceRecording

    public init(
        ask: AskMeetings,
        library: any MeetingBriefLibraryReading,
        synthesizer: any MeetingBriefSynthesizing,
        sources: any MeetingBriefSourceRecording
    ) {
        self.ask = ask
        self.library = library
        self.synthesizer = synthesizer
        self.sources = sources
    }

    public func execute(_ event: UpcomingEvent) async throws -> MeetingBrief {
        let terms = BriefRelevance.terms(
            eventTitle: event.title,
            attendees: event.attendees)
        let query = ([event.title] + event.attendees).joined(separator: " ")
        // nil marks a degraded input, which must not replace a recorded source.
        async let previousOccurrence = degrade(to: MeetingID??.none) {
            .some(try await sources.previousMeetingBriefOccurrence(
                eventID: event.id,
                title: event.title,
                before: event.startDate))
        }
        let citations = try await degrade(to: [AskCitation]?.none) {
            try await ask.evidence(
                query,
                source: .library,
                limit: 12)
        }
        let ranked = BriefRelevance.rank(passages: citations ?? [], terms: terms)
        async let summaryMarkdowns = degrade(to: [MeetingID: String]?.none) {
            try await library.meetingBriefSummaryMarkdowns(
                for: ranked.map(\.meetingID))
        }
        async let pendingOpenItems = degrade(to: [MeetingBrief.OpenItem]()) {
            try await library.openMeetingBriefItems(limit: 50)
        }

        let loadedSummaries = try await summaryMarkdowns
        let related = Self.relatedMeetings(ranked: ranked, summaries: loadedSummaries ?? [:])

        // A previous occurrence wins over the best related meeting.
        let sourceMeetingID: MeetingID?? = switch try await previousOccurrence {
        case .some(.some(let occurrence)): occurrence
        case .some(.none) where citations != nil && loadedSummaries != nil: .some(related.first?.meetingID)
        default: .none
        }
        async let recordedSource: Void = degrade(to: ()) {
            guard case .some(let source) = sourceMeetingID else { return }
            try await sources.recordMeetingBriefSource(
                eventID: event.id,
                eventStartAt: event.startDate,
                sourceMeetingID: source)
        }

        let relatedIDs = Set(related.map(\.meetingID))
        let openItems = Array((try await pendingOpenItems)
            .filter { relatedIDs.contains($0.meetingID) }
            .prefix(8))
        async let exportedFollowUps = loadExportedFollowUps(for: event, relatedIDs: relatedIDs)
        let whatToKnow = try await knowPoints(for: event, related: related)

        try await recordedSource
        return MeetingBrief(
            event: event,
            related: related,
            openItems: openItems,
            whatToKnow: whatToKnow,
            exportedFollowUps: try await exportedFollowUps)
    }

    private static func relatedMeetings(
        ranked: [BriefRelevance.Related],
        summaries: [MeetingID: String]
    ) -> [MeetingBrief.RelatedMeeting] {
        ranked.compactMap { candidate in
            guard let markdown = summaries[candidate.meetingID] else { return nil }
            return MeetingBrief.RelatedMeeting(
                meetingID: candidate.meetingID,
                title: candidate.title,
                overview: overview(from: markdown),
                matchedTerms: candidate.matchedTerms,
                snippet: String(candidate.snippet.prefix(90)))
        }
    }

    private func loadExportedFollowUps(
        for event: UpcomingEvent,
        relatedIDs: Set<MeetingID>
    ) async throws -> [MeetingBrief.ExportedFollowUp] {
        try await degrade(to: []) {
            try await library.exportedFollowUpsForMeetingBrief(
                attendees: event.attendees,
                relatedMeetingIDs: Array(relatedIDs),
                before: event.startDate,
                limit: 8)
        }
    }

    private func knowPoints(
        for event: UpcomingEvent,
        related: [MeetingBrief.RelatedMeeting]
    ) async throws -> [MeetingBrief.KnowPoint] {
        let sources = related.map {
            MeetingBrief.SynthesisSource(
                meetingID: $0.meetingID,
                meetingTitle: $0.title,
                overview: $0.overview)
        }
        let synthesisPoints: [MeetingBrief.SynthesisPoint] = sources.isEmpty
            ? []
            : try await degrade(to: []) {
                try await synthesizer.synthesizeMeetingBrief(
                    eventTitle: event.title,
                    sources: sources)
            }
        return synthesisPoints.compactMap { point in
            guard sources.indices.contains(point.sourceIndex) else { return nil }
            let source = sources[point.sourceIndex]
            return MeetingBrief.KnowPoint(
                text: point.text,
                meetingID: source.meetingID,
                meetingTitle: source.meetingTitle)
        }
    }

    private static func overview(from markdown: String) -> String {
        markdown
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first { !$0.hasPrefix("#") }
            .map(String.init) ?? ""
    }

    private func degrade<Value: Sendable>(
        to fallback: Value,
        operation: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return fallback
        }
    }
}
