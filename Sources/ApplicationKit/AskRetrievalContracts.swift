import Foundation
import PortavozCore

/// A storage-independent instant result for Ask surfaces.
public struct AskSearchResult: Equatable, Sendable {
    public let meetingID: MeetingID
    public let meetingTitle: String
    public let segmentID: UUID
    public let sourceSegmentIDs: [UUID]
    public let snippet: String
    public let timestamp: TimeInterval
    public let meetingStartedAt: Date?

    public init(
        meetingID: MeetingID,
        meetingTitle: String,
        segmentID: UUID,
        sourceSegmentIDs: [UUID]? = nil,
        snippet: String,
        timestamp: TimeInterval,
        meetingStartedAt: Date? = nil
    ) {
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.segmentID = segmentID
        self.sourceSegmentIDs = sourceSegmentIDs ?? [segmentID]
        self.snippet = snippet
        self.timestamp = timestamp
        self.meetingStartedAt = meetingStartedAt
    }
}

/// One exact piece of meeting evidence. Presentation can navigate with the
/// aggregate identity and timestamp without receiving a storage record or an
/// IntelligenceKit passage.
public struct AskCitation: Equatable, Sendable {
    /// Stable visible retrieval-unit identity. It may be a split part or merge
    /// correction rather than an accepted segment.
    public let segmentID: UUID?
    public let sourceSegmentIDs: [UUID]
    public let meetingID: MeetingID
    public let meetingTitle: String
    public let timestamp: TimeInterval
    public let transcriptRevision: Int
    public let meetingStartedAt: Date?
    public let text: String

    public init(
        segmentID: UUID? = nil,
        sourceSegmentIDs: [UUID]? = nil,
        meetingID: MeetingID,
        meetingTitle: String,
        timestamp: TimeInterval,
        transcriptRevision: Int = 0,
        meetingStartedAt: Date? = nil,
        text: String
    ) {
        self.segmentID = segmentID
        self.sourceSegmentIDs = sourceSegmentIDs ?? segmentID.map { [$0] } ?? []
        self.meetingID = meetingID
        self.meetingTitle = meetingTitle
        self.timestamp = timestamp
        self.transcriptRevision = transcriptRevision
        self.meetingStartedAt = meetingStartedAt
        self.text = text
    }
}

/// Answer text is optional by design: evidence remains useful when the local
/// generative model is unavailable or fails, and callers choose localized copy.
public struct AskMeetingAnswer: Equatable, Sendable {
    public let question: String
    public let generatedText: String?
    public let citations: [AskCitation]
    public let generationOutcome: AskGenerationOutcome
    public let appliedDateRange: AskDateRange?

    public init(
        question: String,
        generatedText: String?,
        citations: [AskCitation],
        generationOutcome: AskGenerationOutcome? = nil,
        appliedDateRange: AskDateRange? = nil
    ) {
        self.question = question
        self.generatedText = generatedText
        self.citations = citations
        self.generationOutcome = generationOutcome
            ?? (generatedText == nil ? .unavailable : .generated)
        self.appliedDateRange = appliedDateRange
    }
}

/// One explicit source authority for a manual Ask request. `meeting` is an
/// exact aggregate identity, `library` is the complete local transcript
/// corpus, `notes` is the separately typed raw user-note corpus, and `web`
/// remains a separate authority that local meeting retrieval must reject.
public enum AskSourceScope: Equatable, Sendable {
    case library
    case meeting(MeetingID)
    case notes
    case web
}

public enum AskSourcePolicyError: Error, Equatable, LocalizedError {
    case webUnavailable
    case notesRequireTypedAdapter
    case meetingScopeUnavailable
    case graphFactsRequireLibrary
    case sourceEvidenceMismatch

    public var errorDescription: String? {
        switch self {
        case .webUnavailable:
            "Web answers are not available. No other source was searched."
        case .notesRequireTypedAdapter:
            "Notes require the typed local-notes adapter. No transcript was searched."
        case .meetingScopeUnavailable:
            "This Ask adapter cannot search one meeting without widening scope."
        case .graphFactsRequireLibrary:
            "Graph facts require explicit Library scope."
        case .sourceEvidenceMismatch:
            "Ask returned evidence outside the selected source."
        }
    }
}

public struct AskQueryFilter: Equatable, Sendable {
    public let dateRange: AskDateRange?
    public let intent: AskQueryIntent

    public init(dateRange: AskDateRange? = nil, intent: AskQueryIntent = .general) {
        self.dateRange = dateRange
        self.intent = intent
    }
}

public enum AskDateFilterPolicyError: Error, Equatable, LocalizedError {
    case dateRangeUnavailable

    public var errorDescription: String? {
        switch self {
        case .dateRangeUnavailable:
            "This Ask adapter cannot filter by date range without widening scope."
        }
    }
}

/// Retrieval is an internal capability of the application workflow. Real
/// composition uses the hybrid local adapter; tests can inject deterministic
/// evidence without downloading model assets.
public protocol AskMeetingRetrieving: Sendable {
    func search(query: String, limit: Int) async throws -> [AskSearchResult]
    func retrieve(question: String, limit: Int) async throws -> [AskCitation]

    func search(
        query: String,
        limit: Int,
        trace: AskPipelineTrace
    ) async throws -> [AskSearchResult]
    func retrieve(
        question: String,
        limit: Int,
        trace: AskPipelineTrace
    ) async throws -> [AskCitation]
    func retrieve(
        question: String,
        limit: Int,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation]

    func search(
        query: String,
        source: AskSourceScope,
        limit: Int,
        trace: AskPipelineTrace
    ) async throws -> [AskSearchResult]
    func retrieve(
        question: String,
        source: AskSourceScope,
        limit: Int,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation]

    func search(
        query: String,
        source: AskSourceScope,
        limit: Int,
        dateRange: AskDateRange?,
        trace: AskPipelineTrace
    ) async throws -> [AskSearchResult]

    func retrieve(
        question: String,
        source: AskSourceScope,
        limit: Int,
        filter: AskQueryFilter,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation]
}

public extension AskMeetingRetrieving {
    func search(
        query: String,
        source: AskSourceScope,
        limit: Int,
        dateRange: AskDateRange?,
        trace: AskPipelineTrace
    ) async throws -> [AskSearchResult] {
        guard dateRange == nil else {
            throw AskDateFilterPolicyError.dateRangeUnavailable
        }
        return try await search(query: query, source: source, limit: limit, trace: trace)
    }

    func retrieve(
        question: String,
        source: AskSourceScope,
        limit: Int,
        filter: AskQueryFilter,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation] {
        guard filter.dateRange == nil else {
            throw AskDateFilterPolicyError.dateRangeUnavailable
        }
        return try await retrieve(
            question: question,
            source: source,
            limit: limit,
            trace: trace,
            onEvidence: onEvidence)
    }
    func search(
        query: String,
        source: AskSourceScope,
        limit: Int,
        trace: AskPipelineTrace
    ) async throws -> [AskSearchResult] {
        switch source {
        case .library:
            break
        case .notes:
            throw AskSourcePolicyError.notesRequireTypedAdapter
        case .web:
            throw AskSourcePolicyError.webUnavailable
        case .meeting:
            throw AskSourcePolicyError.meetingScopeUnavailable
        }
        return try await search(query: query, limit: limit, trace: trace)
    }

    func retrieve(
        question: String,
        source: AskSourceScope,
        limit: Int,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation] {
        switch source {
        case .library:
            break
        case .notes:
            throw AskSourcePolicyError.notesRequireTypedAdapter
        case .web:
            throw AskSourcePolicyError.webUnavailable
        case .meeting:
            throw AskSourcePolicyError.meetingScopeUnavailable
        }
        return try await retrieve(
            question: question,
            limit: limit,
            trace: trace,
            onEvidence: onEvidence)
    }

    func search(
        query: String,
        limit: Int,
        trace _: AskPipelineTrace
    ) async throws -> [AskSearchResult] {
        try await search(query: query, limit: limit)
    }

    func retrieve(
        question: String,
        limit: Int,
        trace _: AskPipelineTrace
    ) async throws -> [AskCitation] {
        try await retrieve(question: question, limit: limit)
    }

    func retrieve(
        question: String,
        limit: Int,
        trace: AskPipelineTrace,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> [AskCitation] {
        let citations = try await retrieve(
            question: question,
            limit: limit,
            trace: trace)
        await onEvidence(AskEvidenceUpdate(
            phase: .fused,
            citations: citations))
        return citations
    }
}
