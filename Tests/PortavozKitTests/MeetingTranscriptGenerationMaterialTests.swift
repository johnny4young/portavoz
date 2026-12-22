import ApplicationKit
import Foundation
import PortavozCore
import XCTest

final class MeetingTranscriptGenerationMaterialTests: XCTestCase {
    func testComposedMaterialFeedsGenerationAndProjectsEvidenceToAcceptedRows() throws {
        let meeting = Meeting(
            title: "Corrected generation",
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            transcriptRevision: 4)
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        let first = segment(
            1,
            meeting: meeting,
            speaker: speaker,
            text: "First source",
            start: 0,
            end: 2)
        let second = segment(
            2,
            meeting: meeting,
            speaker: speaker,
            text: "Second source",
            start: 3,
            end: 5)
        let merge = TranscriptCorrectionEvent(
            id: id(101),
            meetingID: meeting.id,
            baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [first.id, second.id],
            kind: .merge(replacementText: "Combined source", language: "en"),
            sourceDeviceID: id(900),
            createdAt: Date(timeIntervalSince1970: 101))
        let review = MeetingReviewReadModel(
            core: MeetingReviewCore(
                meeting: meeting,
                speakers: [speaker],
                segments: [first, second],
                corrections: [merge]),
            summary: nil,
            companionCards: [],
            privacyReceipt: nil,
            processingJobs: [])

        let material = review.transcriptGenerationMaterial()

        XCTAssertEqual(material.segments.map(\.id), [merge.id])
        XCTAssertEqual(material.segments.map(\.text), ["Combined source"])
        XCTAssertEqual(
            material.sourceSegmentIDsByGeneratedID[merge.id],
            [first.id, second.id])
        XCTAssertFalse(material.correctionRevision.isAccepted)

        let action = ActionItem(text: "Ship it")
        let projected = material.projectingEvidence(in: SummaryDraft(
            meetingID: meeting.id,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "## Summary",
            actionItems: [action],
            claims: [SummaryClaim(
                kind: .overview,
                sourceTranscriptRevision: 99,
                evidenceSegmentIDs: [merge.id, merge.id],
                unavailableEvidenceCount: 2)],
            decisionEvidence: [SummaryDecisionEvidence(
                sectionOrdinal: 0,
                bulletOrdinal: 0,
                sourceTranscriptRevision: 99,
                evidenceSegmentIDs: [merge.id])],
            actionItemEvidence: [SummaryActionItemEvidence(
                actionItemID: action.id,
                sourceTranscriptRevision: 99,
                evidenceSegmentIDs: [merge.id])]))

        XCTAssertEqual(projected.claims.first?.sourceTranscriptRevision, 4)
        XCTAssertEqual(projected.claims.first?.evidenceSegmentIDs, [first.id, second.id])
        XCTAssertEqual(projected.claims.first?.unavailableEvidenceCount, 2)
        XCTAssertEqual(
            projected.decisionEvidence.first?.evidenceSegmentIDs,
            [first.id, second.id])
        XCTAssertEqual(
            projected.actionItemEvidence.first?.evidenceSegmentIDs,
            [first.id, second.id])
    }

    func testMaterialKeepsTheAcceptedRowsAndTheRevisionWhenCorrectionsDoNotCompose() throws {
        let meeting = Meeting(title: "Odd row", startedAt: Date(timeIntervalSince1970: 1_000), transcriptRevision: 4)
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        let first = segment(1, meeting: meeting, speaker: speaker, text: "First source", start: 0, end: 2)
        var odd = segment(2, meeting: meeting, speaker: speaker, text: "Second source", start: 3, end: 5)
        odd.confidence = 1.5
        let edit = TranscriptCorrectionEvent(
            id: id(101), meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
            targetSegmentIDs: [first.id], kind: .replaceText(text: "Edited", language: "en"),
            sourceDeviceID: id(900), createdAt: Date(timeIntervalSince1970: 101))
        let detail = MeetingLibraryDetail(
            meeting: meeting, speakers: [speaker], segments: [first, odd], corrections: [edit],
            summary: nil, summaryVersion: nil)

        let material = try detail.transcriptGenerationMaterial()

        XCTAssertEqual(material.segments.map(\.text), ["First source", "Second source"])
        XCTAssertEqual(material.correctionRevision, detail.correctionRevision)
        XCTAssertFalse(material.correctionRevision.isAccepted)
    }

    func testWhoeverSaysACorrectedLineIsActive() throws {
        let meeting = Meeting(title: "Split voice", startedAt: Date(timeIntervalSince1970: 1_000))
        let cast = ["S1", "S2", "S3"].map { Speaker(meetingID: meeting.id, label: $0) }
            + [Speaker(meetingID: meeting.id, label: "Me", isMe: true)]
        // S1 says lines 1 and 2, S2 line 3, the user line 4, and S3 was never given one.
        let lines = [0, 0, 1, 3].enumerated().map { index, voice in
            segment(index + 1, meeting: meeting, speaker: cast[voice], text: "Line \(index).",
                    start: Double(index) * 10, end: Double(index) * 10 + 5)
        }
        for (why, corrections, active) in [
            ("as captured", [:], ["S1", "S2", "S3", "Me"]),
            ("merged", [2: .changeSpeaker(cast[0].id)], ["S1", "S3", "Me"]),
            ("merged, then given another line", [2: .changeSpeaker(cast[0].id), 1: .changeSpeaker(cast[1].id)],
             ["S1", "S2", "S3", "Me"]),
            ("its only line hidden", [2: .suppress], ["S1", "S3", "Me"]),
            ("the user's only line given away", [3: .changeSpeaker(cast[0].id)], ["S1", "S2", "S3", "Me"]),
        ] as [(String, [Int: TranscriptCorrectionKind], [String])] {
            let history = corrections.map { line, kind in
                TranscriptCorrectionEvent(
                    meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
                    targetSegmentIDs: [lines[line].id], kind: kind, sourceDeviceID: id(900),
                    createdAt: Date(timeIntervalSince1970: 101))
            }
            let detail = MeetingLibraryDetail(
                meeting: meeting, speakers: cast, segments: lines, corrections: history,
                summary: nil, summaryVersion: nil)
            let core = MeetingReviewCore(meeting: meeting, speakers: cast, segments: lines, corrections: history)

            XCTAssertEqual(detail.activeSpeakers.map(\.label), active, why)
            XCTAssertEqual(core.activeSpeakers.map(\.label), active, why)
        }
    }

    private func segment(
        _ value: Int,
        meeting: Meeting,
        speaker: Speaker,
        text: String,
        start: TimeInterval,
        end: TimeInterval
    ) -> TranscriptSegment {
        TranscriptSegment(
            id: id(value),
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: text,
            language: "en",
            startTime: start,
            endTime: end,
            confidence: 0.9,
            isFinal: true)
    }

    private func id(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", value))!
    }
}
