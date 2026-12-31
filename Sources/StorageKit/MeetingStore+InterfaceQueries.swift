import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// One SQLite snapshot for interfaces that render the current meeting and
    /// its latest General summary together.
    public struct MeetingLibrarySnapshot: Sendable {
        public let detail: MeetingDetail
        public let corrections: [TranscriptCorrectionEvent]
        public let correctionRevision: TranscriptCorrectionRevision
        public let isRefinedTranscript: Bool
        public let summary: (
            draft: SummaryDraft,
            version: Int,
            correctionSource: TranscriptCorrectionArtifactSource
        )?
        public var translations: [TranscriptTranslation] = []
    }

    public func meetingLibrarySnapshot(
        _ id: MeetingID,
        includeSegmentWords: Bool = false
    ) async throws -> MeetingLibrarySnapshot? {
        let key = id.rawValue.uuidString
        let loaded: (snapshot: MeetingLibrarySnapshot, rawByID: [String: Data])? =
            try await database.read { db in
                guard let core = try Self.fetchMeetingReviewCore(id, in: db) else {
                    return nil
                }
                let summaries = try SummaryRecord
                    .filter(Column("meetingID") == key)
                    .filter(Column("deletedAt") == nil)
                    .order(
                        Column("createdAt").desc,
                        Column("version").desc,
                        Column("recipeID").asc,
                        Column("id").asc)
                    .fetchAll(db)
                    .map {
                        SummaryInfo(
                            recipeID: $0.recipeID,
                            language: $0.language,
                            version: $0.version,
                            createdAt: $0.createdAt)
                    }
                let detail = MeetingDetail(
                    meeting: core.meeting,
                    speakers: core.speakers,
                    segments: core.segments,
                    summaries: summaries)
                let summary = try Self.generalSummarySnapshot(
                    meetingID: id,
                    in: db)
                let rawByID = includeSegmentWords
                    ? try Self.fetchSegmentWordsData(meetingKey: key, in: db)
                    : [:]
                let snapshot = MeetingLibrarySnapshot(
                    detail: detail,
                    corrections: core.corrections,
                    correctionRevision: core.correctionRevision,
                    isRefinedTranscript: core.isRefinedTranscript,
                    summary: summary,
                    translations: try Self.fetchTranscriptTranslations(id, in: db))
                return (snapshot, rawByID)
            }
        guard let loaded else { return nil }
        guard includeSegmentWords, !loaded.rawByID.isEmpty else { return loaded.snapshot }
        let hydratedSegments = Self.hydrateSegmentWords(
            loaded.snapshot.detail.segments,
            rawByID: loaded.rawByID)
        let detail = MeetingDetail(
            meeting: loaded.snapshot.detail.meeting,
            speakers: loaded.snapshot.detail.speakers,
            segments: hydratedSegments,
            summaries: loaded.snapshot.detail.summaries)
        return MeetingLibrarySnapshot(
            detail: detail,
            corrections: loaded.snapshot.corrections,
            correctionRevision: loaded.snapshot.correctionRevision,
            isRefinedTranscript: loaded.snapshot.isRefinedTranscript,
            summary: loaded.snapshot.summary,
            translations: loaded.snapshot.translations)
    }

    private static func generalSummarySnapshot(
        meetingID: MeetingID,
        in database: Database
    ) throws -> (
        draft: SummaryDraft,
        version: Int,
        correctionSource: TranscriptCorrectionArtifactSource
    )? {
        guard let record = try latestGeneralSummaryRecord(meetingID: meetingID, in: database)
        else { return nil }
        let snapshot = try summarySnapshot(record, meetingID: meetingID, in: database)
        let source = try record.generationRunID
            .flatMap { try GenerationRunRecord.fetchOne(database, key: $0) }
            .map { try $0.run.transcriptCorrectionSource }
            ?? .legacyAccepted
        return (snapshot.draft, snapshot.version, source)
    }
}
