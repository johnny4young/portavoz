import ApplicationKit
import Foundation
import IntelligenceKit
import PortavozCore
import XCTest

final class TranscriptRowCompositionTests: XCTestCase {
    private let meetingID = MeetingID()
    private let marta = SpeakerID()
    private let me = SpeakerID()

    private func segment(
        _ speaker: SpeakerID, _ text: String, _ start: TimeInterval, _ end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meetingID, speakerID: speaker, channel: speaker == me ? .microphone : .system,
            text: text, startTime: start, endTime: end, isFinal: true)
    }

    private func correction(
        _ targets: [UUID], _ kind: TranscriptCorrectionKind, meeting: MeetingID? = nil
    ) -> TranscriptCorrectionEvent {
        TranscriptCorrectionEvent(
            meetingID: meeting ?? meetingID, baseTranscriptRevision: 0, targetSegmentIDs: targets,
            kind: kind, sourceDeviceID: UUID(), createdAt: Date(timeIntervalSince1970: 10))
    }

    func testAMergeReadsTheSameInTheTranscriptAndInSearch() throws {
        let first = segment(marta, "We should ship", 0, 4)
        let second = segment(marta, "before Friday", 5, 9)
        let merge = correction(
            [first.id, second.id], .merge(replacementText: "We must ship before Friday", language: "en"))

        let rows = try TranscriptRowComposition.compose(
            baseTranscriptRevision: 0, segments: [second, first], corrections: [merge]).rows
        let search = TranscriptStructuralSearchProjection.activeRows(
            history: [merge], meetingID: meetingID, baseTranscriptRevision: 0, segments: [first, second])

        XCTAssertEqual(rows.map(\.id), [merge.id])
        XCTAssertEqual(rows.map(\.text), search.map(\.text))
        XCTAssertEqual(rows.map(\.language), search.map(\.language))
        XCTAssertEqual(rows.map(\.startTime), search.map(\.startTime))
        XCTAssertEqual(rows.map(\.endTime), search.map(\.endTime))
    }

    func testReadableRowsFallBackToAcceptedRowsWhenCorrectionsDoNotCompose() throws {
        let line = segment(marta, "hola", 5, 6)
        let noise = segment(marta, "…", 7, 8)
        let missing = correction([UUID()], .split([
            TranscriptCorrectionPart(text: "a", speakerID: marta, language: nil, startTime: 0, endTime: 1),
            TranscriptCorrectionPart(text: "b", speakerID: marta, language: nil, startTime: 1, endTime: 2),
        ]))

        let rows = try TranscriptRowComposition.readableRows(
            history: [missing], meetingID: meetingID, baseTranscriptRevision: 0, segments: [noise, line])

        XCTAssertEqual(rows, [TranscriptRow(segment: line)])
    }

    func testReadableRowsRejectAHistoryFromAnotherMeeting() {
        let line = segment(marta, "hola", 0, 1)
        let foreign = correction([line.id], .suppress, meeting: MeetingID())

        XCTAssertThrowsError(try TranscriptRowComposition.readableRows(
            history: [foreign], meetingID: meetingID, baseTranscriptRevision: 0, segments: [line]))
    }

    func testCastVoicesAndHealthFollowTheCorrectedRows() throws {
        let speakers = [
            Speaker(id: me, meetingID: meetingID, label: "Me", isMe: true),
            Speaker(id: marta, meetingID: meetingID, label: "S1", displayName: "Marta"),
        ]
        let question = segment(marta, "Can you send it?", 0, 10)
        let answer = segment(marta, "Yes, today.", 10, 30)
        let reassign = correction([answer.id], .changeSpeaker(me))
        let core = MeetingReviewCore(
            meeting: Meeting(
                id: meetingID, title: "Sync", startedAt: Date(timeIntervalSince1970: 0),
                endedAt: Date(timeIntervalSince1970: 30)),
            speakers: speakers, segments: [question, answer], corrections: [reassign])

        XCTAssertEqual(core.readableRows.map(\.speakerID), [marta, me])
        XCTAssertEqual(
            core.voiceCast.voices.map(\.talkSeconds).sorted(), [10, 20])
        XCTAssertEqual(core.voiceCast.voices.first(where: \.isMe)?.talkSeconds, 20)
        XCTAssertEqual(core.voiceTable.rows.first { $0.speakerID == me }?.turns, [10...30])
        XCTAssertEqual(core.health.stats.first { $0.speakerID == me }?.speechSeconds, 20)
        XCTAssertEqual(core.health.stats.first { $0.speakerID == marta }?.questions, 1)
    }
}
