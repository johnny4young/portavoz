import Foundation
import GRDB
import PortavozCore

extension MeetingStore {
    /// Only remote-channel segments participate in speaker attribution and
    /// therefore benefit from persisted word timings.
    static func isEligibleForStoredSegmentWords(_ segment: TranscriptSegment) -> Bool {
        segment.channel == .system || segment.channel == .room
    }

    /// Upserts encoded word timings when the segment is remote-channel and
    /// word-aligned; otherwise deletes any stale row keyed to `segment.id`.
    static func syncSegmentWords(_ segment: TranscriptSegment, in db: Database) throws {
        let segmentID = segment.id.uuidString
        if isEligibleForStoredSegmentWords(segment),
           let words = segment.alignedWords,
           let data = SegmentWordsCodec.encode(words, for: segment) {
            try upsertSegmentWordsData(data, segmentID: segmentID, in: db)
        } else {
            try db.execute(
                sql: "DELETE FROM segmentWords WHERE segmentID = ?",
                arguments: [segmentID])
        }
    }

    static func upsertSegmentWordsData(_ data: Data, segmentID: String, in db: Database) throws {
        try db.execute(
            sql: "INSERT OR REPLACE INTO segmentWords (segmentID, data) VALUES (?, ?)",
            arguments: [segmentID, data])
    }

    /// Reconciles `segmentWords` during direct `save(_ segments:)`: writes when
    /// words are present, preserves unchanged rows across unhydrated round-trips,
    /// and deletes stale rows whenever text, timing, channel, or `rawText` changed
    /// or the row is tombstoned.
    static func syncSegmentWordsOnDirectSave(
        _ segment: TranscriptSegment,
        saved record: SegmentRecord,
        existing: SegmentRecord?,
        in db: Database
    ) throws {
        if record.deletedAt == nil {
            if segment.words != nil { return try syncSegmentWords(segment, in: db) }
            if existing.map(record.keepsSegmentWordsAnchor(of:)) == true { return }
        }
        try db.execute(
            sql: "DELETE FROM segmentWords WHERE segmentID = ?",
            arguments: [segment.id.uuidString])
    }

    /// Removes `segmentWords` rows belonging to tombstoned segments of `meetingKey`.
    /// Must run AFTER upserting the live revision's `segment` and `segmentWords` rows.
    static func deleteTombstonedSegmentWords(meetingKey: String, in db: Database) throws {
        try db.execute(
            sql: """
                DELETE FROM segmentWords
                WHERE segmentID IN (
                    SELECT id FROM segment
                    WHERE meetingID = ? AND deletedAt IS NOT NULL
                )
                """,
            arguments: [meetingKey])
    }

    /// Reads raw `segmentWords` blobs for live segments of `meetingKey` inside
    /// an active database transaction (used by both atomic hydration and sync replay).
    static func fetchSegmentWordsData(
        meetingKey: String,
        in db: Database
    ) throws -> [String: Data] {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT sw.segmentID, sw.data
                FROM segmentWords AS sw
                JOIN segment AS s ON s.id = sw.segmentID
                WHERE s.meetingID = ? AND s.deletedAt IS NULL
                """,
            arguments: [meetingKey])
        var result: [String: Data] = [:]
        result.reserveCapacity(rows.count)
        for row in rows {
            if let segmentID: String = row["segmentID"], let data: Data = row["data"] {
                result[segmentID] = data
            }
        }
        return result
    }

    /// Hydrates aligned word timings for eligible remote-channel segments from
    /// raw `segmentWords` blobs read in the same database snapshot.
    static func hydrateSegmentWords(
        _ segments: [TranscriptSegment],
        rawByID: [String: Data]
    ) -> [TranscriptSegment] {
        guard !rawByID.isEmpty else { return segments }
        return segments.map { segment -> TranscriptSegment in
            guard isEligibleForStoredSegmentWords(segment),
                  let data = rawByID[segment.id.uuidString],
                  let words = SegmentWordsCodec.decode(data, for: segment)
            else { return segment }
            var copy = segment
            copy.words = words
            return copy
        }
    }

    /// Reads `MeetingDetail` and its matching `segmentWords` blobs in a single
    /// snapshot transaction and hydrates `segment.words`. Used by
    /// `postCaptureDetail(_:)` before diarization; `detail(_:)` and UI
    /// observations never touch `segmentWords`.
    public func detailWithSegmentWords(_ id: MeetingID) async throws -> MeetingDetail? {
        let key = id.rawValue.uuidString
        let snapshot: (detail: MeetingDetail, rawByID: [String: Data])? = try await database.read { db in
            guard let detail = try Self.fetchDetail(id, in: db) else { return nil }
            let rawByID = try Self.fetchSegmentWordsData(meetingKey: key, in: db)
            return (detail, rawByID)
        }
        guard let snapshot else { return nil }
        let hydratedSegments = Self.hydrateSegmentWords(
            snapshot.detail.segments,
            rawByID: snapshot.rawByID)
        return MeetingDetail(
            meeting: snapshot.detail.meeting,
            speakers: snapshot.detail.speakers,
            segments: hydratedSegments,
            summaries: snapshot.detail.summaries)
    }
}

extension SegmentRecord {
    /// True when stored word timings anchored to `stored` still fit this row:
    /// same raw UTF-8 text, bounds and channel, and no vocabulary rewrite.
    func keepsSegmentWordsAnchor(of stored: SegmentRecord) -> Bool {
        stored.text.utf8.elementsEqual(text.utf8)
            && stored.startTime == startTime
            && stored.endTime == endTime
            && stored.channel == channel
            && rawText == nil
    }
}
