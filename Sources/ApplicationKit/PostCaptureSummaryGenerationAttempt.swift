import Foundation
import IntelligenceKit
import PortavozCore

/// Immutable metadata captured immediately before one durable summary attempt.
/// Its JSON payloads deliberately exclude meeting content.
public struct PostCaptureSummaryGenerationAttempt: Sendable {
    private let jobID: ProcessingJobID
    private let jobAttempt: Int
    private let meetingID: MeetingID
    private let providerID: String
    private let modelID: String
    private let modelRevision: String?
    private let inputFingerprint: String
    private let recipeID: String
    private let detail: SummaryDetail
    private let outputLanguage: String
    private let sourceTranscriptRevision: Int
    private let sourceCorrectionRevision: TranscriptCorrectionRevision
    private let startedAt: Date

    public init(
        job: ProcessingJob,
        request: SummaryRequest,
        selection: PostCaptureSummaryProviderSelection,
        sourceTranscriptRevision: Int,
        sourceCorrectionRevision: TranscriptCorrectionRevision,
        startedAt: Date = Date()
    ) {
        jobID = job.id
        jobAttempt = job.attempt
        meetingID = job.meetingID
        providerID = selection.providerID
        modelID = selection.modelID
        modelRevision = selection.modelRevision
        inputFingerprint = job.inputFingerprint
        recipeID = request.recipe.id
        detail = request.detail
        outputLanguage = request.targetLanguage
        self.sourceTranscriptRevision = sourceTranscriptRevision
        self.sourceCorrectionRevision = sourceCorrectionRevision
        self.startedAt = startedAt
    }

    public func finish(
        outcome: GenerationRunOutcome,
        draft: SummaryDraft?,
        failureCategory: SummaryGenerationFailureCategory? = nil,
        at finishedAt: Date = Date(),
        id: GenerationRunID = GenerationRunID()
    ) -> GenerationRun {
        GenerationRun(
            id: id,
            meetingID: meetingID,
            kind: .summary,
            providerID: providerID,
            modelID: modelID,
            modelRevision: modelRevision,
            inputFingerprint: inputFingerprint,
            configJSON: Self.json(Configuration(
                attempt: jobAttempt,
                detail: detail.rawValue,
                jobID: jobID.rawValue.uuidString,
                operation: "generate",
                recipeID: recipeID,
                sourceCorrectionRevision: sourceCorrectionRevision.rawValue,
                sourceTranscriptRevision: sourceTranscriptRevision,
                workflow: "post-capture")),
            outputLanguage: outputLanguage,
            startedAt: startedAt,
            finishedAt: finishedAt,
            outcome: outcome,
            metricsJSON: draft.map {
                Self.json(Metrics(
                    actionItemCount: $0.actionItems.count,
                    outputUTF8Bytes: $0.markdown.utf8.count))
            } ?? failureCategory.map {
                Self.json(FailureMetrics(failureCategory: $0.rawValue))
            })
    }

    /// The same content-free event manual regeneration reports.
    public func failureEvent(
        detail: SummaryDetail,
        category: SummaryGenerationFailureCategory,
        at finishedAt: Date
    ) -> SummaryGenerationFailureEvent {
        SummaryGenerationFailureEvent(
            providerID: providerID,
            modelID: modelID,
            detail: detail,
            startedAt: startedAt,
            finishedAt: finishedAt,
            category: category)
    }

    private static func json<Value: Encodable>(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let json = String(data: data, encoding: .utf8)
        else { return "{}" }
        return json
    }

    private struct Configuration: Encodable {
        let attempt: Int
        /// Always written, so a later rewrite of this summary keeps its level.
        let detail: String
        let jobID: String
        let operation: String
        let recipeID: String
        let sourceCorrectionRevision: String
        let sourceTranscriptRevision: Int
        let workflow: String
    }

    private struct Metrics: Encodable {
        let actionItemCount: Int
        let outputUTF8Bytes: Int
    }

    private struct FailureMetrics: Encodable {
        let failureCategory: String
    }
}
