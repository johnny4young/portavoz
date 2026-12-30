import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    static func insertAllSummaryEvidence(
        draft: SummaryDraft,
        summaryID: String,
        allowClaimFeedback: Bool,
        revisionRule: EvidenceRevisionRule = .current,
        at timestamp: Date,
        in db: Database
    ) throws {
        try insertSummaryActionItemEvidence(
            draft.actionItemEvidence,
            draft: draft,
            revisionRule: revisionRule,
            at: timestamp,
            in: db)
        try insertSummaryClaims(
            draft: draft,
            summaryID: summaryID,
            allowFeedback: allowClaimFeedback,
            revisionRule: revisionRule,
            at: timestamp,
            in: db)
        try insertSummaryDecisionEvidence(
            draft.decisionEvidence,
            summaryID: summaryID,
            draft: draft,
            revisionRule: revisionRule,
            at: timestamp,
            in: db)
        try insertSummarySectionEvidence(
            draft.sectionEvidence,
            summaryID: summaryID,
            draft: draft,
            revisionRule: revisionRule,
            at: timestamp,
            in: db)
    }

    static func insertSummarySectionEvidence(
        _ entries: [SummarySectionEvidence],
        summaryID: String,
        draft: SummaryDraft,
        revisionRule: EvidenceRevisionRule,
        at timestamp: Date,
        in db: Database
    ) throws {
        guard !entries.isEmpty else { return }
        let outline = SummaryMarkdownOutline.parse(draft.markdown)
        let positions = entries.map { SectionPosition($0) }
        guard Set(entries.map(\.id)).count == entries.count,
              Set(positions).count == positions.count
        else {
            throw StorageError.invalidSummaryClaim(
                "section evidence identities and positions must be unique")
        }

        for entry in entries {
            guard outline.sections.indices.contains(entry.sectionOrdinal),
                  outline.sections[entry.sectionOrdinal].bulletLines.indices.contains(
                    entry.bulletOrdinal)
            else {
                throw StorageError.invalidSummaryClaim(
                    "section evidence must address a rendered summary bullet")
            }
            let evidence = try validatedSummaryEvidence(
                entry.evidenceSegmentIDs,
                unavailableCount: entry.unavailableEvidenceCount,
                sourceRevision: entry.sourceTranscriptRevision,
                revisionRule: revisionRule,
                meetingID: draft.meetingID,
                in: db)
            let entryKey = entry.id.uuidString
            try SummarySectionEvidenceRecord(
                id: entryKey,
                summaryID: summaryID,
                sectionOrdinal: entry.sectionOrdinal,
                bulletOrdinal: entry.bulletOrdinal,
                sourceTranscriptRevision: evidence.revision,
                createdAt: timestamp)
                .insert(db)
            for (ordinal, evidenceID) in evidence.ids.enumerated() {
                try SummarySectionEvidenceSegmentRecord(
                    id: UUID().uuidString,
                    sectionEvidenceID: entryKey,
                    segmentID: evidenceID.uuidString,
                    ordinal: ordinal,
                    createdAt: timestamp)
                    .insert(db)
            }
        }
    }

    static func summarySectionEvidence(
        summaryID: String,
        in db: Database
    ) throws -> [SummarySectionEvidence] {
        try SummarySectionEvidenceRecord
            .filter(Column("summaryID") == summaryID)
            .order(Column("sectionOrdinal"), Column("bulletOrdinal"))
            .fetchAll(db)
            .map { record in
                let links = try SummarySectionEvidenceSegmentRecord
                    .filter(Column("sectionEvidenceID") == record.id)
                    .order(Column("ordinal"))
                    .fetchAll(db)
                let evidenceIDs = try links.compactMap { link -> UUID? in
                    guard let value = link.segmentID else { return nil }
                    guard let id = UUID(uuidString: value) else {
                        throw StorageError.invalidPersistedUUID(
                            table: SummarySectionEvidenceSegmentRecord.databaseTableName,
                            column: "segmentID",
                            value: value)
                    }
                    return id
                }
                return SummarySectionEvidence(
                    id: try PersistedIdentity.required(
                        record.id,
                        table: SummarySectionEvidenceRecord.databaseTableName,
                        column: "id"),
                    sectionOrdinal: record.sectionOrdinal,
                    bulletOrdinal: record.bulletOrdinal,
                    sourceTranscriptRevision: record.sourceTranscriptRevision,
                    evidenceSegmentIDs: evidenceIDs,
                    unavailableEvidenceCount: links.count - evidenceIDs.count)
            }
    }

    private struct SectionPosition: Hashable {
        let sectionOrdinal: Int
        let bulletOrdinal: Int

        init(_ entry: SummarySectionEvidence) {
            sectionOrdinal = entry.sectionOrdinal
            bulletOrdinal = entry.bulletOrdinal
        }
    }
}

struct SummarySectionEvidenceRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "summarySectionEvidence"

    var id: String
    var summaryID: String
    var sectionOrdinal: Int
    var bulletOrdinal: Int
    var sourceTranscriptRevision: Int
    var createdAt: Date
}

struct SummarySectionEvidenceSegmentRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "summarySectionEvidenceSegment"

    var id: String
    var sectionEvidenceID: String
    var segmentID: String?
    var ordinal: Int
    var createdAt: Date
}
