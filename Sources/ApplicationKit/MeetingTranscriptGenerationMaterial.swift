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
        MeetingTranscriptGenerationMaterial(
            rows: transcriptContent().rows, meeting: meeting, correctionRevision: correctionRevision)
    }
}

public extension MeetingLibraryDetail {
    /// The same corrected rows, for work that runs outside Meeting Detail.
    func transcriptGenerationMaterial() throws -> MeetingTranscriptGenerationMaterial {
        try .corrected(meeting: meeting, segments: segments, corrections: corrections)
    }

    /// The meeting as its summary read it, so a document pairing both agrees on who
    /// spoke. Undo appends events, so an earlier state is a prefix of the history;
    /// unchanged without a summary, or when no earlier state is the one it read.
    func asSummarized() -> MeetingLibraryDetail {
        guard summary != nil, !summaryCorrectionSource.matches(correctionRevision) else { return self }
        for count in corrections.indices.reversed() {
            let earlier = MeetingLibraryDetail(
                meeting: meeting, speakers: speakers, segments: segments,
                corrections: Array(corrections.prefix(count)), isRefinedTranscript: isRefinedTranscript,
                summary: summary, summaryVersion: summaryVersion,
                summaryCorrectionSource: summaryCorrectionSource, translations: translations)
            if summaryCorrectionSource.matches(earlier.correctionRevision) { return earlier }
        }
        return self
    }

    var activeSpeakers: [Speaker] {
        guard let corrected = try? transcriptGenerationMaterial().segments else { return speakers }
        return speakers.speaking(in: corrected.map(\.speakerID), accepted: segments)
    }
}

extension [Speaker] {
    /// The one definition of who speaks in a corrected transcript: the cast without
    /// the voices that corrections, such as a merge, left with no line. The user
    /// stays: they were in the meeting, and a task can be theirs without a line.
    func speaking(in corrected: [SpeakerID?], accepted: [TranscriptSegment]) -> [Speaker] {
        let silenced = Set(accepted.compactMap(\.speakerID)).subtracting(corrected.compactMap(\.self))
        return filter { $0.isMe || !silenced.contains($0.id) }
    }
}

extension MeetingTranscriptGenerationMaterial {
    /// Accepted rows pass through untouched, so an uncorrected meeting keeps the
    /// fingerprint its earlier stages predicted. Corrected rows that don't compose
    /// fall back to what Meeting Detail shows.
    static func corrected(
        meeting: Meeting,
        segments: [TranscriptSegment],
        corrections: [TranscriptCorrectionEvent]
    ) throws -> Self {
        let revision = try TranscriptCorrectionRevision.current(
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            history: corrections)
        let rows = revision.isAccepted
            ? segments.map(TranscriptRow.init(segment:))
            : try TranscriptRowComposition.readableRows(
                history: corrections,
                meetingID: meeting.id,
                baseTranscriptRevision: meeting.transcriptRevision,
                segments: segments)
        return Self(rows: rows, meeting: meeting, correctionRevision: revision)
    }

    fileprivate init(rows: [TranscriptRow], meeting: Meeting, correctionRevision: TranscriptCorrectionRevision) {
        self.init(
            segments: rows.map { $0.generationSegment(meetingID: meeting.id) },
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
        rows.map { $0.generationSegment(meetingID: meetingID) }
    }
}

private extension TranscriptRow {
    func generationSegment(meetingID: MeetingID) -> TranscriptSegment {
        TranscriptSegment(
            id: id,
            meetingID: meetingID,
            speakerID: speakerID,
            channel: channel,
            text: text,
            language: language,
            startTime: startTime,
            endTime: endTime,
            confidence: confidence,
            isFinal: isFinal)
    }
}
