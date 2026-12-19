import GRDB
import XCTest
@testable import StorageKit

extension MeetingRecord {
    /// Frozen v6–v49 row shape. Historical migration seeds must not encode
    /// newly added current-model columns into a database that predates them.
    func insertPreCaptureReportFixture(_ db: Database) throws {
        XCTAssertNil(captureReport, "legacy rows cannot carry future capture evidence")
        try db.execute(sql: """
            INSERT INTO meeting
            (id,title,startedAt,endedAt,language,audioDirectory,retention,visibility,
             lifecycleState,transcriptRevision,lastProcessingError,createdAt,updatedAt,deletedAt)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, arguments: [
                id, title, startedAt, endedAt, language, audioDirectory, retention, visibility,
                lifecycleState, transcriptRevision, lastProcessingError, createdAt, updatedAt, deletedAt
            ])
    }
}

extension SegmentRecord {
    /// Frozen v17–v72 row shape before v73 added `segment.rawText`.
    func insertPreRawTextFixture(_ db: Database) throws {
        XCTAssertNil(rawText, "legacy rows cannot carry future rawText provenance")
        try db.execute(sql: """
            INSERT INTO segment
            (id,meetingID,speakerID,channel,text,language,startTime,endTime,
             confidence,isFinal,generationRunID,createdAt,updatedAt,deletedAt,
             embedding,embeddingFingerprint)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, arguments: [
                id, meetingID, speakerID, channel, text, language, startTime, endTime,
                confidence, isFinal, generationRunID, createdAt, updatedAt, deletedAt,
                embedding, embeddingFingerprint
            ])
    }
}
