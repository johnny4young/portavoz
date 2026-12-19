import Foundation
import GRDB
import IntegrationsKit
import PortavozCore
import XCTest
@testable import StorageKit

final class CaptureReportTests: XCTestCase {
    private func interrupted() throws -> CaptureReport {
        try CaptureReport(channels: [CaptureChannelReport(
            channel: .microphone, acceptedFrames: 48_010, paddingFrames: 10,
            rejectedFrames: 4, writtenFrames: 48_010, failure: .overloaded)])
    }

    func testEvidenceDistinguishesUnknownCountersAndTimelinePaddingFromCompletePCM() throws {
        XCTAssertFalse(try CaptureReport(channels: [CaptureChannelReport(channel: .system)]).requiresAttention)
        XCTAssertTrue(try interrupted().requiresAttention)
        let padded = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: 10, paddingFrames: 2, rejectedFrames: 0, writtenFrames: 10)])
        XCTAssertTrue(padded.requiresAttention, "conserved silence is still missing original audio")
        let complete = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: 10, paddingFrames: 0, rejectedFrames: 0, writtenFrames: 10)])
        XCTAssertFalse(complete.requiresAttention)
    }

    func testPersistedCaptureReportBytesAreCanonicalAcrossIndependentEncoders() throws {
        let report = try interrupted()
        let expected = try MeetingRecord.encodeCaptureReport(report)
        for _ in 0..<100 { XCTAssertEqual(try MeetingRecord.encodeCaptureReport(report), expected) }
        XCTAssertEqual(try JSONDecoder().decode(CaptureReport.self, from: expected), report)
    }

    func testInvalidOrDuplicateCountsFailClosedAtCodecAdmission() throws {
        for rows in [
            [], [CaptureChannelReport(channel: .system), CaptureChannelReport(channel: .system)],
            [CaptureChannelReport(channel: .system, acceptedFrames: -1)],
            [CaptureChannelReport(channel: .system, acceptedFrames: 2, paddingFrames: 3)],
            [CaptureChannelReport(channel: .system, acceptedFrames: 2, writtenFrames: 3)]
        ] {
            XCTAssertThrowsError(try CaptureReport(channels: rows))
        }
        let corrupt = Data(#"{"channels":[{"channel":"microphone","acceptedFrames":-1,"publicationFailed":false}]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(CaptureReport.self, from: corrupt))
    }

    func testBundleRoundTripAndIdentityRemapPreserveReportWhileLegacyMeansUnknown() throws {
        var meeting = Meeting(title: "Public synthetic capture", startedAt: Date(), captureReport: try interrupted())
        let bundle = MeetingBundle(meeting: meeting, speakers: [], segments: [])
        let remapped = try MeetingBundle.decode(bundle.encoded()).remappedForImport()
        XCTAssertNotEqual(remapped.meeting.id, meeting.id)
        XCTAssertEqual(remapped.meeting.captureReport, meeting.captureReport)
        meeting.captureReport = nil
        let legacy = try JSONEncoder().encode(meeting)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("captureReport"))
        XCTAssertNil(try JSONDecoder().decode(Meeting.self, from: legacy).captureReport)
    }

    func testReopenAndSuccessfulProcessingStateCannotEraseCaptureFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.sqlite")
        var meeting = Meeting(title: "Synthetic", startedAt: Date(), captureReport: try interrupted())
        do {
            let store = try MeetingStore(databaseURL: url)
            try await store.save(meeting)
            meeting.lifecycleState = .ready
            meeting.lastProcessingError = nil
            try await store.save(meeting)
        }
        let reopened = try MeetingStore(databaseURL: url)
        let stored = try await reopened.detail(meeting.id)
        XCTAssertEqual(stored?.meeting.captureReport, meeting.captureReport)
        XCTAssertTrue(stored?.meeting.captureReport?.requiresAttention == true)
    }

    func testSchema49MigrationRetainsLegacyRowsAsUnknown() throws {
        let database = try DatabaseQueue()
        let migrator = StorageSchema.migrator()
        try migrator.migrate(database, upTo: "v49")
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO meeting(id,title,startedAt,retention,visibility,lifecycleState,transcriptRevision,createdAt,updatedAt)
                VALUES (?, 'Legacy', 0, '{"keep":{}}', 'private', 'ready', 0, 0, 0)
                """, arguments: [UUID().uuidString])
        }
        try migrator.migrate(database)
        try database.read { db in
            let row = try XCTUnwrap(MeetingRecord.fetchOne(db))
            XCTAssertNil(try row.meeting.captureReport)
        }
    }

    func testDiscontinuityMetadataRoundTripsCanonicallyAndValidatesFrameSums() throws {
        let report = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system,
            acceptedFrames: 240_000,
            paddingFrames: 9_600,
            rejectedFrames: 0,
            writtenFrames: 240_000,
            sampleRate: 48_000,
            alignmentPaddingFrames: 48_000,
            discontinuities: [
                CaptureDiscontinuity(startFrame: 0, frameCount: 48_000, reason: .initialOffset),
                CaptureDiscontinuity(startFrame: 96_000, frameCount: 9_600, reason: .processJoined)
            ])])
        let encoded = try MeetingRecord.encodeCaptureReport(report)
        for _ in 0..<25 {
            XCTAssertEqual(try MeetingRecord.encodeCaptureReport(report), encoded)
        }
        let decoded = try JSONDecoder().decode(CaptureReport.self, from: encoded)
        XCTAssertEqual(decoded, report)
        XCTAssertEqual(
            decoded.discontinuityIntervals(for: .system),
            [0.0..<1.0, 2.0..<2.2])
        XCTAssertTrue(decoded.channels[0].hasValidDiagnostics)
    }

    func testReshapedDiscontinuityMapIsDroppedInsteadOfFailingTheReport() throws {
        let json = Data("""
        {"channels":[{"channel":"system","acceptedFrames":100000,"paddingFrames":9600,"rejectedFrames":0,\
        "writtenFrames":100000,"publicationFailed":false,"sampleRate":48000,\
        "discontinuities":[{"startFrame":48000}]}]}
        """.utf8)
        let decoded = try JSONDecoder().decode(CaptureReport.self, from: json)
        XCTAssertEqual(decoded.channels[0].acceptedFrames, 100_000)
        XCTAssertNil(decoded.channels[0].discontinuities)
        XCTAssertEqual(decoded.channels[0].discontinuitiesTruncated, true)
    }

    func testTolerantDecodeAcceptsUnknownReasonAndSanitizesBrokenDiagnostics() throws {
        let futureReasonJSON = Data("""
        {"channels":[{"channel":"system","acceptedFrames":100000,"paddingFrames":9600,"rejectedFrames":0,\
        "writtenFrames":100000,"publicationFailed":false,"sampleRate":48000,\
        "discontinuities":[{"startFrame":48000,"frameCount":9600,"reason":"deviceLostFuture"}]}]}
        """.utf8)
        let futureDecoded = try JSONDecoder().decode(CaptureReport.self, from: futureReasonJSON)
        XCTAssertEqual(futureDecoded.channels[0].acceptedFrames, 100_000)
        XCTAssertEqual(futureDecoded.channels[0].paddingFrames, 9_600)
        XCTAssertNil(futureDecoded.channels[0].discontinuities)
        XCTAssertEqual(futureDecoded.channels[0].discontinuitiesTruncated, true)

        let mismatchedSumJSON = Data("""
        {"channels":[{"channel":"system","acceptedFrames":100000,"paddingFrames":9600,"rejectedFrames":0,\
        "writtenFrames":100000,"publicationFailed":false,"sampleRate":48000,\
        "discontinuities":[{"startFrame":48000,"frameCount":1200,"reason":"routeChange"}]}]}
        """.utf8)
        let mismatchedDecoded = try JSONDecoder().decode(CaptureReport.self, from: mismatchedSumJSON)
        XCTAssertEqual(mismatchedDecoded.channels[0].acceptedFrames, 100_000)
        XCTAssertNil(mismatchedDecoded.channels[0].discontinuities)
        XCTAssertEqual(mismatchedDecoded.channels[0].discontinuitiesTruncated, true)

        let overlappingJSON = Data("""
        {"channels":[{"channel":"system","acceptedFrames":100000,"paddingFrames":9600,"rejectedFrames":0,\
        "writtenFrames":100000,"publicationFailed":false,"sampleRate":48000,\
        "discontinuities":[{"startFrame":1000,"frameCount":4800,"reason":"routeChange"},\
        {"startFrame":4000,"frameCount":4800,"reason":"routeChange"}]}]}
        """.utf8)
        let overlapDecoded = try JSONDecoder().decode(CaptureReport.self, from: overlappingJSON)
        XCTAssertNil(overlapDecoded.channels[0].discontinuities)
        XCTAssertEqual(overlapDecoded.channels[0].discontinuitiesTruncated, true)
    }

    func testRequiresAttentionUsesSingleMidStreamGapThresholdAndIgnoresInitialOffset() throws {
        // Single 200 ms rebuild -> aligned, no banner.
        let singleSmall = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: 240_000, paddingFrames: 9_600, rejectedFrames: 0,
            writtenFrames: 240_000, sampleRate: 48_000,
            discontinuities: [CaptureDiscontinuity(startFrame: 48_000, frameCount: 9_600, reason: .processJoined)])])
        XCTAssertFalse(singleSmall.requiresAttention)

        // Three 200 ms rebuilds (600 ms total, each <= 0.5 s) -> still no banner.
        let threeSmall = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: 500_000, paddingFrames: 28_800, rejectedFrames: 0,
            writtenFrames: 500_000, sampleRate: 48_000,
            discontinuities: [
                CaptureDiscontinuity(startFrame: 48_000, frameCount: 9_600, reason: .processJoined),
                CaptureDiscontinuity(startFrame: 120_000, frameCount: 9_600, reason: .processJoined),
                CaptureDiscontinuity(startFrame: 240_000, frameCount: 9_600, reason: .routeChange)
            ])])
        XCTAssertFalse(threeSmall.requiresAttention)

        // Single 1 s outage -> requiresAttention true.
        let oneSecond = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: 500_000, paddingFrames: 48_000, rejectedFrames: 0,
            writtenFrames: 500_000, sampleRate: 48_000,
            discontinuities: [CaptureDiscontinuity(startFrame: 48_000, frameCount: 48_000, reason: .recovery)])])
        XCTAssertTrue(oneSecond.requiresAttention)

        // 248 s initial offset -> aligned, no banner.
        let lateStartFrames: Int64 = 248 * 48_000
        let lateStart = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: lateStartFrames + 48_000, paddingFrames: 0,
            rejectedFrames: 0, writtenFrames: lateStartFrames + 48_000, sampleRate: 48_000,
            alignmentPaddingFrames: lateStartFrames,
            discontinuities: [CaptureDiscontinuity(startFrame: 0, frameCount: lateStartFrames, reason: .initialOffset)])])
        XCTAssertFalse(lateStart.requiresAttention)
    }

    func testHasSameEvidenceIgnoresOptionalDiagnosticMetadataAndSanitizingPreservesCounters() throws {
        let legacy = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: 240_000, paddingFrames: 9_600, rejectedFrames: 0,
            writtenFrames: 240_000)])
        let enriched = try CaptureReport(channels: [CaptureChannelReport(
            channel: .system, acceptedFrames: 240_000, paddingFrames: 9_600, rejectedFrames: 0,
            writtenFrames: 240_000, sampleRate: 48_000, alignmentPaddingFrames: 4_800,
            discontinuities: [
                CaptureDiscontinuity(startFrame: 0, frameCount: 4_800, reason: .initialOffset),
                CaptureDiscontinuity(startFrame: 48_000, frameCount: 9_600, reason: .processJoined)
            ])])
        XCTAssertTrue(enriched.hasSameEvidence(as: legacy))
        XCTAssertTrue(legacy.hasSameEvidence(as: enriched))

        let broken = CaptureChannelReport(
            channel: .system, acceptedFrames: 100_000, paddingFrames: 9_600, rejectedFrames: 0,
            writtenFrames: 100_000, sampleRate: 48_000,
            discontinuities: [CaptureDiscontinuity(startFrame: 10_000, frameCount: 100, reason: .clockJump)])
        XCTAssertFalse(broken.hasValidDiagnostics)
        let sanitized = broken.sanitizingInvalidDiagnostics()
        XCTAssertTrue(sanitized.hasValidCounts)
        XCTAssertTrue(sanitized.hasValidDiagnostics)
        XCTAssertNil(sanitized.discontinuities)
        XCTAssertEqual(sanitized.discontinuitiesTruncated, true)
        XCTAssertEqual(sanitized.acceptedFrames, 100_000)
        XCTAssertEqual(sanitized.paddingFrames, 9_600)
        XCTAssertNil(sanitized.failure)
    }
}
