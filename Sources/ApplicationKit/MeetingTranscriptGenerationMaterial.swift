import Foundation
import PortavozCore

/// Corrected transcript material admitted to an explicit generation request.
/// Generated rows remain ephemeral; their evidence is projected back to
/// immutable accepted segment identities before persistence.
public struct MeetingTranscriptGenerationMaterial: Sendable {
    public let segments: [TranscriptSegment]
    public let sourceSegmentIDsByGeneratedID: [UUID: [UUID]]
    public let baseTranscriptRevision: Int
    public let correctionRevision: TranscriptCorrectionRevision

    public init(
        segments: [TranscriptSegment],
        sourceSegmentIDsByGeneratedID: [UUID: [UUID]],
        baseTranscriptRevision: Int,
        correctionRevision: TranscriptCorrectionRevision
    ) {
        self.segments = segments
        self.sourceSegmentIDsByGeneratedID = sourceSegmentIDsByGeneratedID
        self.baseTranscriptRevision = baseTranscriptRevision
        self.correctionRevision = correctionRevision
    }

    public func projectingEvidence(in draft: SummaryDraft) -> SummaryDraft {
        SummaryDraft(
            meetingID: draft.meetingID,
            recipeID: draft.recipeID,
            language: draft.language,
            markdown: draft.markdown,
            actionItems: draft.actionItems,
            fingerprint: draft.fingerprint,
            claims: draft.claims.map { claim in
                SummaryClaim(
                    id: claim.id,
                    kind: claim.kind,
                    sourceTranscriptRevision: baseTranscriptRevision,
                    evidenceSegmentIDs: acceptedIDs(for: claim.evidenceSegmentIDs),
                    unavailableEvidenceCount: claim.unavailableEvidenceCount,
                    feedback: claim.feedback)
            },
            decisionEvidence: draft.decisionEvidence.map { evidence in
                SummaryDecisionEvidence(
                    id: evidence.id,
                    sectionOrdinal: evidence.sectionOrdinal,
                    bulletOrdinal: evidence.bulletOrdinal,
                    sourceTranscriptRevision: baseTranscriptRevision,
                    evidenceSegmentIDs: acceptedIDs(for: evidence.evidenceSegmentIDs),
                    unavailableEvidenceCount: evidence.unavailableEvidenceCount)
            },
            sectionEvidence: draft.sectionEvidence.map { evidence in
                SummarySectionEvidence(
                    id: evidence.id,
                    sectionOrdinal: evidence.sectionOrdinal,
                    bulletOrdinal: evidence.bulletOrdinal,
                    sourceTranscriptRevision: baseTranscriptRevision,
                    evidenceSegmentIDs: acceptedIDs(for: evidence.evidenceSegmentIDs),
                    unavailableEvidenceCount: evidence.unavailableEvidenceCount)
            },
            actionItemEvidence: draft.actionItemEvidence.map { evidence in
                SummaryActionItemEvidence(
                    id: evidence.id,
                    actionItemID: evidence.actionItemID,
                    sourceTranscriptRevision: baseTranscriptRevision,
                    evidenceSegmentIDs: acceptedIDs(for: evidence.evidenceSegmentIDs),
                    unavailableEvidenceCount: evidence.unavailableEvidenceCount)
            })
    }

    private func acceptedIDs(for generatedIDs: [UUID]) -> [UUID] {
        var seen: Set<UUID> = []
        return generatedIDs
            .flatMap { sourceSegmentIDsByGeneratedID[$0] ?? [$0] }
            .filter { seen.insert($0).inserted }
    }
}

public extension MeetingReviewReadModel {
    func transcriptGenerationMaterial() -> MeetingTranscriptGenerationMaterial {
        transcriptContent().generationMaterial(for: meeting, correctionRevision: correctionRevision)
    }
}

public extension MeetingLibraryDetail {
    /// The same corrected rows, for work that runs outside Meeting Detail.
    func transcriptGenerationMaterial() throws -> MeetingTranscriptGenerationMaterial {
        try ComposeTranscript().execute(
            baseTranscriptRevision: meeting.transcriptRevision,
            baseMaterial: isRefinedTranscript ? .refined : .raw,
            segments: segments,
            corrections: corrections.filter { $0.baseTranscriptRevision == meeting.transcriptRevision }
        ).composed.generationMaterial(for: meeting, correctionRevision: correctionRevision)
    }
}

private extension MeetingTranscriptContent {
    func generationMaterial(
        for meeting: Meeting,
        correctionRevision: TranscriptCorrectionRevision
    ) -> MeetingTranscriptGenerationMaterial {
        MeetingTranscriptGenerationMaterial(
            segments: generationSegments(meetingID: meeting.id),
            sourceSegmentIDsByGeneratedID: Dictionary(
                uniqueKeysWithValues: rows.map { ($0.id, $0.sourceSegmentIDs) }),
            baseTranscriptRevision: meeting.transcriptRevision,
            correctionRevision: correctionRevision)
    }
}

public extension MeetingTranscriptContent {
    /// Ephemeral generation rows in this reading's canonical order. Callers
    /// retain the reading's correction/fallback policy and immutable evidence;
    /// this mapping neither composes corrections nor changes accepted rows.
    func generationSegments(meetingID: MeetingID) -> [TranscriptSegment] {
        rows.map { row in
            TranscriptSegment(
                id: row.id,
                meetingID: meetingID,
                speakerID: row.speakerID,
                channel: row.channel,
                text: row.text,
                language: row.language,
                startTime: row.startTime,
                endTime: row.endTime,
                confidence: row.confidence,
                isFinal: row.isFinal)
        }
    }
}
