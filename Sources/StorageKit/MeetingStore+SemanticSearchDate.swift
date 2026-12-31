import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    static func datedSemanticScan(
        profileFingerprint: String,
        dateRange: AskDateRange,
        hasAnyCorrections: Bool,
        hasCorrectionVectors: Bool
    ) -> (sql: String, arguments: StatementArguments) {
        if !hasAnyCorrections {
            return (
                datedAcceptedUnfencedSemanticScanSQL,
                [profileFingerprint, dateRange.startInclusive, dateRange.endExclusive])
        }
        if hasCorrectionVectors {
            return (
                datedCorrectedSemanticScanSQL,
                [
                    profileFingerprint, dateRange.startInclusive, dateRange.endExclusive,
                    profileFingerprint, dateRange.startInclusive, dateRange.endExclusive,
                    profileFingerprint, dateRange.startInclusive, dateRange.endExclusive
                ])
        }
        return (
            datedAcceptedSemanticScanSQL,
            [profileFingerprint, dateRange.startInclusive, dateRange.endExclusive])
    }

    private static func datedAcceptedSemanticScanBranchSQL(fenced: Bool) -> String {
        """
        SELECT segment.embedding AS embedding,
               segment.rowid AS rowID,
               0 AS sourceKind,
               NULL AS correctionID
        FROM segment
        JOIN meeting ON meeting.id = segment.meetingID
        WHERE segment.embedding IS NOT NULL
          AND segment.embeddingFingerprint = ?
          AND segment.deletedAt IS NULL
          AND meeting.deletedAt IS NULL
          AND meeting.startedAt >= ?
          AND meeting.startedAt < ?
          \(fenced ? "AND \(acceptedSegmentHasNoActiveTextCorrectionSQL)" : "")
        """
    }

    private static let datedAcceptedUnfencedSemanticScanSQL = """
        \(datedAcceptedSemanticScanBranchSQL(fenced: false))
        ORDER BY segment.rowid ASC
        """

    private static let datedAcceptedSemanticScanSQL = """
        \(datedAcceptedSemanticScanBranchSQL(fenced: true))
        ORDER BY segment.rowid ASC
        """

    private static let datedCorrectedSemanticScanSQL = """
        \(datedAcceptedSemanticScanBranchSQL(fenced: true))
        UNION ALL
        SELECT corrected.embedding AS embedding,
               segment.rowid AS rowID,
               1 AS sourceKind,
               corrected.correctionID AS correctionID
        FROM segmentCorrectedText AS corrected
        JOIN segment ON segment.id = corrected.segmentID
        JOIN meeting ON meeting.id = corrected.meetingID
        JOIN transcriptCorrectionSearchState AS correctionState
          ON correctionState.meetingID = corrected.meetingID
        JOIN transcriptCorrection AS correction
          ON correction.id = corrected.correctionID
        WHERE corrected.embedding IS NOT NULL
          AND corrected.embeddingFingerprint = ?
          AND segment.deletedAt IS NULL
          AND meeting.deletedAt IS NULL
          AND meeting.startedAt >= ?
          AND meeting.startedAt < ?
          AND \(currentCorrectedTextSourceSQL)
        UNION ALL
        SELECT structural.embedding AS embedding,
               structural.rowid AS rowID,
               2 AS sourceKind,
               structural.correctionID AS correctionID
        FROM transcriptStructuralSearchRow AS structural
        JOIN meeting ON meeting.id = structural.meetingID
        JOIN transcriptCorrectionSearchState AS correctionState
          ON correctionState.meetingID = structural.meetingID
        JOIN transcriptCorrection AS correction
          ON correction.id = structural.correctionID
        WHERE structural.embedding IS NOT NULL
          AND structural.embeddingFingerprint = ?
          AND meeting.deletedAt IS NULL
          AND meeting.startedAt >= ?
          AND meeting.startedAt < ?
          AND \(currentStructuralTextSourceSQL)
        ORDER BY rowID ASC, sourceKind ASC
        """
}
