import Foundation
import IntelligenceKit
import PortavozCore
import StorageKit

/// Optional local generation. Throwing or returning nil degrades to evidence;
/// retrieval success is never discarded because an answer model is absent.
public protocol AskMeetingAnswering: Sendable {
    func answer(question: String, citations: [AskCitation]) async throws -> String?
    func answer(
        question: String,
        citations: [AskCitation],
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> String?
}

public extension AskMeetingAnswering {
    func answer(
        question: String,
        citations: [AskCitation],
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> String? {
        let text = try await answer(question: question, citations: citations)
        if let text {
            await onAnswer(AskAnswerUpdate(text: text))
        }
        return text
    }
}

/// Opt-in answer generation over the independent transcript and graph lanes.
/// Keeping this port separate preserves the released transcript-only provider
/// and makes fact-aware adoption explicit at every composition root.
public protocol AskEvidenceBundleAnswering: Sendable {
    func answer(
        question: String,
        evidence: AskSynthesisInput
    ) async throws -> String?
}

public enum AskMeetingsRequest: Sendable {
    case search(query: String, source: AskSourceScope, limit: Int)
    case evidence(question: String, source: AskSourceScope, limit: Int)
    case answer(question: String, source: AskSourceScope, limit: Int)
}

public enum AskMeetingsResponse: Equatable, Sendable {
    case search([AskSearchResult])
    case evidence([AskCitation])
    case answer(AskMeetingAnswer)
}

/// The single application boundary for every Ask consumer: instant local FTS,
/// hybrid evidence retrieval, and optional on-device answer generation.
public struct AskMeetings: ApplicationUseCase {
    let retrieval: any AskMeetingRetrieving
    private let answering: any AskMeetingAnswering
    private let bundleAnswering: (any AskEvidenceBundleAnswering)?
    private let graphFacts: (any AskGraphFactRetrieving)?
    private let graphFilterResolver: (any AskGraphFactFilterResolving)?
    private let telemetry: AskPipelineTelemetry
    let answerTimeout: Duration
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    var answerClock: AskAnswerClock = .continuous

    public init(
        retrieval: any AskMeetingRetrieving,
        answering: any AskMeetingAnswering,
        bundleAnswering: (any AskEvidenceBundleAnswering)? = nil,
        graphFacts: (any AskGraphFactRetrieving)? = nil,
        graphFilterResolver: (any AskGraphFactFilterResolving)? = nil,
        telemetry: AskPipelineTelemetry = .disabled,
        answerTimeout: Duration = .seconds(8),
        now: @escaping @Sendable () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.retrieval = retrieval
        self.answering = answering
        self.bundleAnswering = bundleAnswering
        self.graphFacts = graphFacts
        self.graphFilterResolver = graphFilterResolver
        self.telemetry = telemetry
        self.answerTimeout = answerTimeout > .zero
            ? answerTimeout
            : .seconds(8)
        self.now = now
        self.calendar = calendar
    }

    public static func local(
        store: MeetingStore,
        semanticRuntime: any SemanticEmbeddingRuntimeClient,
        semanticReadiness: ResolveSemanticCorpusReadiness? = nil,
        pipelineTelemetry: AskPipelineTelemetry = .disabled,
        answering: any AskMeetingAnswering = OnDeviceAskMeetingIntelligence()
    ) -> Self {
        let intelligence = OnDeviceAskMeetingIntelligence()
        return Self(
            retrieval: LocalAskMeetingRetrieval(
                store: store,
                queryExpander: intelligence,
                runtime: semanticRuntime,
                semanticReadiness: semanticReadiness),
            answering: answering,
            bundleAnswering: intelligence,
            graphFacts: LocalAskGraphFactRetrieval(store: store),
            graphFilterResolver: LocalAskGraphFactFilterResolver(store: store),
            telemetry: pipelineTelemetry)
    }

    public func execute(
        _ request: AskMeetingsRequest
    ) async throws -> AskMeetingsResponse {
        switch request {
        case .search(let query, let source, let limit):
            return .search(try await search(query, source: source, limit: limit))
        case .evidence(let question, let source, let limit):
            return .evidence(try await evidence(
                question,
                source: source,
                limit: limit))
        case .answer(let question, let source, let limit):
            return .answer(try await answer(
                question,
                source: source,
                limit: limit))
        }
    }

    public func search(
        _ query: String,
        source: AskSourceScope,
        limit: Int = 6
    ) async throws -> [AskSearchResult] {
        try Self.validateLocalSource(source)
        guard let query = try Self.validatedRequest(query, limit: limit) else {
            return []
        }
        return try await telemetry.measure(.search) { trace in
            let results = try await retrieval.search(
                query: query,
                source: source,
                limit: limit,
                trace: trace)
            try Self.validate(results, for: source)
            if !results.isEmpty {
                trace.reach(.firstEvidence)
            }
            return results
        }
    }

    public func evidence(
        _ question: String,
        source: AskSourceScope,
        limit: Int = 6
    ) async throws -> [AskCitation] {
        try Self.validateLocalSource(source)
        guard let question = try Self.validatedRequest(question, limit: limit) else {
            return []
        }
        return try await telemetry.measure(.evidence) { trace in
            let citations = try await retrieval.retrieve(
                question: question,
                source: source,
                limit: limit,
                trace: trace,
                onEvidence: { _ in })
            try Self.validate(citations, for: source)
            if !citations.isEmpty {
                trace.reach(.firstEvidence)
            }
            return citations
        }
    }

    /// Retrieves transcript citations and one already-resolved graph query as
    /// independent lanes. Ordinary graph failure is disclosed without erasing
    /// transcript evidence; cancellation still cancels the complete request.
    public func evidenceBundle(
        _ question: String,
        source: AskSourceScope,
        limit: Int = 6,
        graphQuery: AskGraphFactQuery? = nil,
        graphFilter: AskGraphFactFilterRequest? = nil
    ) async throws -> AskEvidenceBundle {
        try Self.validateLocalSource(source)
        if graphQuery != nil || graphFilter != nil {
            try Self.validateGraphSource(source)
        }
        guard let question = try Self.validatedRequest(question, limit: limit) else {
            return AskEvidenceBundle(
                transcriptCitations: [],
                graphFacts: .notRequested)
        }

        return try await telemetry.measure(.evidence) { trace in
            try await retrieveEvidenceBundle(
                question: question,
                source: source,
                limit: limit,
                graphQuery: graphQuery,
                graphFilter: graphFilter,
                trace: trace)
        }
    }

    /// Generates from the explicit transcript + graph bundle while returning
    /// the exact source material unchanged. Existing released Ask paths keep
    /// using transcript-only `answer`; callers must opt into a graph job.
    public func answerBundle(
        _ question: String,
        source: AskSourceScope,
        limit: Int = 6,
        graphQuery: AskGraphFactQuery,
        graphFilter: AskGraphFactFilterRequest? = nil
    ) async throws -> AskEvidenceBundleAnswer {
        try Self.validateLocalSource(source)
        try Self.validateGraphSource(source)
        guard let question = try Self.validatedRequest(question, limit: limit) else {
            return AskEvidenceBundleAnswer(
                question: question,
                generatedText: nil,
                evidence: AskEvidenceBundle(
                    transcriptCitations: [],
                    graphFacts: .notRequested),
                generationOutcome: .notRequested)
        }
        return try await telemetry.measure(.answer) { trace in
            let bundle = try await retrieveEvidenceBundle(
                question: question,
                source: source,
                limit: limit,
                graphQuery: graphQuery,
                graphFilter: graphFilter,
                trace: trace)
            try Task.checkCancellation()
            let deadline = AskAnswerDeadline(after: answerTimeout, clock: answerClock)
            let input = bundle.synthesisInput.selecting()
            let generation = try await AskBundleGeneration.generate(
                question: question,
                answering: bundleAnswering,
                evidence: input,
                deadline: deadline)
            try Task.checkCancellation()
            if generation.outcome == .generated {
                trace.reach(.firstToken)
            }
            return AskEvidenceBundleAnswer(
                question: question,
                generatedText: generation.text,
                evidence: bundle,
                generationOutcome: generation.outcome)
        }
    }

    public func answer(
        _ question: String,
        source: AskSourceScope,
        limit: Int = 6
    ) async throws -> AskMeetingAnswer {
        try await answer(
            question,
            source: source,
            limit: limit,
            onEvidence: { _ in })
    }

    public func answer(
        _ question: String,
        source: AskSourceScope,
        limit: Int = 6,
        onEvidence: @escaping AskEvidenceReceiver
    ) async throws -> AskMeetingAnswer {
        try await answer(
            question,
            source: source,
            limit: limit,
            onEvidence: onEvidence,
            onAnswer: { _ in })
    }

    public func answer(
        _ question: String,
        source: AskSourceScope,
        limit: Int = 6,
        onEvidence: @escaping AskEvidenceReceiver,
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> AskMeetingAnswer {
        try await answer(
            question,
            source: source,
            limit: limit,
            dateScope: .auto,
            onEvidence: onEvidence,
            onAnswer: onAnswer)
    }

    public func answer(
        _ question: String,
        source: AskSourceScope,
        limit: Int = 6,
        dateScope: AskDateScope,
        onEvidence: @escaping AskEvidenceReceiver = { _ in },
        onAnswer: @escaping AskAnswerReceiver = { _ in }
    ) async throws -> AskMeetingAnswer {
        try Self.validateLocalSource(source)
        guard let question = try Self.validatedRequest(question, limit: limit) else {
            return AskMeetingAnswer(
                question: question.trimmingCharacters(in: .whitespacesAndNewlines),
                generatedText: nil,
                citations: [],
                generationOutcome: .notRequested,
                appliedDateRange: nil)
        }
        let resolution = AskQueryTimeParser.resolve(
            question,
            scope: dateScope,
            now: now(),
            calendar: calendar)
        return try await telemetry.measure(.answer) { trace in
            try await answerProgressively(
                resolution: resolution,
                source: source,
                limit: limit,
                trace: trace,
                onEvidence: onEvidence,
                onAnswer: onAnswer)
        }
    }

    // Internal access so `AskMeetings+Progressive` can share validation and generation.

    private func graphFactOutcome(
        for query: AskGraphFactQuery?,
        filter: AskGraphFactFilterRequest?
    ) async throws -> AskGraphFactLaneOutcome {
        guard let query else {
            return filter == nil
                ? .notRequested
                : .result(.abstained(.invalidQuery))
        }
        guard let graphFacts else { return .unavailable }
        do {
            if let filter {
                guard let graphFilterResolver else { return .unavailable }
                switch try await graphFilterResolver.resolve(filter) {
                case .resolved(let value):
                    switch value.applying(to: query) {
                    case .query(let filteredQuery):
                        return .result(try await graphFacts.retrieve(filteredQuery))
                    case .abstained(let reason):
                        return .result(.abstained(reason))
                    }
                case .abstained(let reason):
                    return .result(.abstained(reason))
                }
            }
            return .result(try await graphFacts.retrieve(query))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return .unavailable
        }
    }

    private func retrieveEvidenceBundle(
        question: String,
        source: AskSourceScope,
        limit: Int,
        graphQuery: AskGraphFactQuery?,
        graphFilter: AskGraphFactFilterRequest?,
        trace: AskPipelineTrace
    ) async throws -> AskEvidenceBundle {
        async let graphOutcome = graphFactOutcome(
            for: graphQuery,
            filter: graphFilter)
        let citations = try await retrieval.retrieve(
            question: question,
            source: source,
            limit: limit,
            trace: trace,
            onEvidence: { _ in })
        try Self.validate(citations, for: source)
        if !citations.isEmpty {
            trace.reach(.firstEvidence)
        }
        let graphFacts = try await graphOutcome
        try Task.checkCancellation()
        let bundle = AskEvidenceBundle(
            transcriptCitations: citations,
            graphFacts: graphFacts)
        return bundle
    }

    func generateTranscriptAnswer(
        question: String,
        citations: [AskCitation],
        deadline: AskAnswerDeadline,
        onAnswer: @escaping AskAnswerReceiver,
        onTimeout: @escaping @Sendable () async -> Void
    ) async throws -> AskGenerationResult {
        guard !citations.isEmpty else {
            return AskGenerationResult(text: nil, outcome: .notRequested)
        }
        do {
            let text = try await withAskTimeout(
                deadline,
                onTimeout: onTimeout
            ) { [answering] in
                try await answering.answer(
                    question: question,
                    citations: citations,
                    onAnswer: onAnswer)
            }
            return AskGenerationResult(
                text: text,
                outcome: text == nil ? .unavailable : .generated)
        } catch is CancellationError {
            throw CancellationError()
        } catch is AskTimeoutError {
            return AskGenerationResult(text: nil, outcome: .timedOut)
        } catch {
            return AskGenerationResult(text: nil, outcome: .failed)
        }
    }

    private static func validatedRequest(
        _ value: String,
        limit: Int
    ) throws -> String? {
        guard value.utf8.count <= AskRequestLimits.maximumQuestionUTF8Bytes,
              value.count <= AskRequestLimits.maximumQuestionCharacters
        else { throw AskRequestError.questionTooLong }
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, limit > 0 else { return nil }
        guard limit <= AskRequestLimits.maximumResultCount else {
            throw AskRequestError.resultLimitExceeded
        }
        try Task.checkCancellation()
        return value
    }

    private static func validateLocalSource(
        _ source: AskSourceScope
    ) throws {
        switch source {
        case .library, .meeting:
            return
        case .notes:
            throw AskSourcePolicyError.notesRequireTypedAdapter
        case .web:
            throw AskSourcePolicyError.webUnavailable
        }
    }

    private static func validateGraphSource(
        _ source: AskSourceScope
    ) throws {
        guard source == .library else {
            throw AskSourcePolicyError.graphFactsRequireLibrary
        }
    }
}

public protocol AskQueryExpanding: Sendable {
    func expand(_ question: String) async throws -> [String]
}

/// Concrete local intelligence adapter shared by retrieval expansion and final
/// answer generation. It is inert when Foundation Models is unavailable.
public struct OnDeviceAskMeetingIntelligence:
    AskMeetingAnswering,
    AskEvidenceBundleAnswering,
    AskQueryExpanding {
    public init() {}

    public func expand(_ question: String) async throws -> [String] {
        try Task.checkCancellation()
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, *),
              FoundationModelSummaryProvider.unavailabilityReason() == nil
        else { return [question] }
        return try await RAGAnswerer().expandQuery(question)
        #else
        return [question]
        #endif
    }

    public func answer(
        question: String,
        citations: [AskCitation]
    ) async throws -> String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, *),
              FoundationModelSummaryProvider.unavailabilityReason() == nil
        else { return nil }
        return try await RAGAnswerer().answer(
            question: question,
            passages: citations.map(Self.ragPassage))
        #else
        return nil
        #endif
    }

    public func answer(
        question: String,
        citations: [AskCitation],
        onAnswer: @escaping AskAnswerReceiver
    ) async throws -> String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, *),
              FoundationModelSummaryProvider.unavailabilityReason() == nil
        else { return nil }
        return try await RAGAnswerer().streamAnswer(
            question: question,
            passages: citations.map(Self.ragPassage),
            onSnapshot: { text in
                await onAnswer(AskAnswerUpdate(text: text))
            })
        #else
        return nil
        #endif
    }

    public func answer(
        question: String,
        evidence: AskSynthesisInput
    ) async throws -> String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, iOS 26.0, *),
              FoundationModelSummaryProvider.unavailabilityReason() == nil,
              evidence.isFactAwareGenerationReady,
              case .facts(let graphPage) = evidence.graphFacts,
              let selection = evidence.selection
        else { return nil }
        let facts = graphPage.facts.map { graphFact in
            RAGFact(
                kind: graphFact.fact.kind,
                subjectText: graphFact.fact.subjectText,
                objectText: graphFact.fact.objectText,
                status: graphFact.fact.status,
                occurredAt: graphFact.fact.occurredAt,
                primarySourceSegmentID:
                    graphFact.fact.primaryEvidenceSegmentID,
                sources: graphFact.sourceSegments.map(Self.ragPassage))
        }
        return try await RAGAnswerer().answer(
            question: question,
            context: RAGAnswerContext(
                transcriptPassages: evidence.transcriptCitations.map(
                    Self.ragPassage),
                factPage: RAGFactPage(
                    facts: facts,
                    hasMore: graphPage.hasMore,
                    projectionGeneration: graphPage.projectionGeneration,
                    omittedStaleCount: graphPage.omittedStaleCount,
                    omittedUnavailableCount:
                        graphPage.omittedUnavailableCount,
                    selectionOmittedCount:
                        graphPage.selectionOmittedCount),
                selection: RAGAnswerSelectionDisclosure(
                    transcriptCandidateCount:
                        selection.transcriptCandidateCount,
                    selectedTranscriptCount:
                        selection.selectedTranscriptCount,
                    graphFactCandidateCount:
                        selection.graphFactCandidateCount,
                    selectedGraphFactCount:
                        selection.selectedGraphFactCount,
                    additionalGraphSourceCount:
                        selection.additionalGraphSourceCount,
                    omittedGraphFactCount:
                        selection.omittedGraphFactCount)))
        #else
        return nil
        #endif
    }

    private static func ragPassage(_ citation: AskCitation) -> RAGPassage {
        RAGPassage(
            segmentID: citation.segmentID,
            sourceSegmentIDs: citation.sourceSegmentIDs,
            meetingID: citation.meetingID,
            meetingTitle: citation.meetingTitle,
            timestamp: citation.timestamp,
            transcriptRevision: citation.transcriptRevision,
            meetingDate: citation.meetingStartedAt,
            text: citation.text)
    }
}
