import Foundation
import PortavozCore

/// Downstream consumers must opt into corrected rows explicitly.
public enum TranscriptReadingPolicy: Sendable, Equatable {
    case accepted
    case composed
}

/// Both immutable readings produced by one composition pass.
public struct TranscriptComposition: Sendable, Equatable {
    public let accepted: MeetingTranscriptContent
    public let composed: MeetingTranscriptContent

    public init(
        accepted: MeetingTranscriptContent,
        composed: MeetingTranscriptContent
    ) {
        self.accepted = accepted
        self.composed = composed
    }

    public func content(for policy: TranscriptReadingPolicy) -> MeetingTranscriptContent {
        switch policy {
        case .accepted: accepted
        case .composed: composed
        }
    }
}

/// Pure correction composer over immutable accepted transcript segments.
public struct ComposeTranscript: Sendable {
    public init() {}

    public func execute(
        baseTranscriptRevision: Int,
        baseMaterial: MeetingTranscriptBaseMaterial,
        segments: [TranscriptSegment],
        chapterTitles: [TimeInterval: String] = [:],
        corrections: [TranscriptCorrectionEvent]
    ) throws -> TranscriptComposition {
        guard baseTranscriptRevision >= 0 else {
            throw ComposeTranscriptError.invalidBaseRevision(baseTranscriptRevision)
        }
        guard baseMaterial != .unspecified else {
            throw ComposeTranscriptError.unspecifiedBaseMaterial
        }

        let composition = try TranscriptRowComposition.compose(
            baseTranscriptRevision: baseTranscriptRevision,
            segments: segments,
            corrections: corrections)
        let accepted = MeetingTranscriptContent.accepted(
            baseTranscriptRevision: baseTranscriptRevision,
            segments: composition.accepted,
            chapterTitles: chapterTitles,
            baseMaterial: baseMaterial,
            keepingSegmentIDs: Set(corrections.flatMap(\.targetSegmentIDs)))
        let composed = composedContent(
            composition,
            baseTranscriptRevision: baseTranscriptRevision,
            baseMaterial: baseMaterial,
            chapterTitles: chapterTitles)
        return TranscriptComposition(accepted: accepted, composed: composed)
    }

    /// The composed reading of rows already composed, with chapters.
    func composedContent(
        _ composition: ComposedTranscriptRows,
        baseTranscriptRevision: Int,
        baseMaterial: MeetingTranscriptBaseMaterial,
        chapterTitles: [TimeInterval: String]
    ) -> MeetingTranscriptContent {
        MeetingTranscriptContent(
            baseTranscriptRevision: baseTranscriptRevision,
            rows: composition.rows,
            chapters: composedChapters(
                rows: composition.rows,
                meetingID: composition.accepted.first?.meetingID,
                chapterTitles: chapterTitles),
            lineage: MeetingTranscriptLineage(
                baseMaterial: baseMaterial,
                projection: .composed,
                activeCorrectionIDs: composition.activeCorrectionIDs))
    }
}

private extension ComposeTranscript {
    func composedChapters(
        rows: [TranscriptRow],
        meetingID: MeetingID?,
        chapterTitles: [TimeInterval: String]
    ) -> [MeetingTranscriptContent.Chapter] {
        guard let meetingID else { return [] }
        let segments = rows.map { row in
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
        return ChapterExtractor.chapters(from: segments).map { chapter in
            MeetingTranscriptContent.Chapter(
                startTime: chapter.startTime,
                title: chapterTitles[chapter.startTime] ?? chapter.title)
        }
    }
}
