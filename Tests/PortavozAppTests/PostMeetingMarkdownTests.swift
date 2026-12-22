import ApplicationKit
import Foundation
import PortavozCore
import StorageKit
import XCTest

@testable import portavoz_app

@MainActor
final class PostMeetingMarkdownTests: XCTestCase {
    func testTheShortcutCountsAndNamesWhoeverSaysACorrectedLine() async throws {
        // Lines 0 to 3 are said by Me, Ana, Ana and S2; each case reassigns some of them.
        for (why, moves, facts, voices) in [
            ("as captured", [:], "3 speaker(s)", ["Me", "Ana", "Ana", "S2"]),
            ("merged into Ana", [3: 1], "2 speaker(s)", ["Me", "Ana", "Ana", "Ana"]),
            ("merged, but given one of Ana's lines", [3: 1, 2: 2], "3 speaker(s)", ["Me", "Ana", "S2", "Ana"]),
        ] as [(String, [Int: Int], String, [String])] {
            let store = try MeetingStore.inMemory()
            let meeting = Meeting(title: "1:1", startedAt: Date(timeIntervalSince1970: 1_000))
            let cast = [
                Speaker(meetingID: meeting.id, label: "Me", isMe: true),
                Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana"),
                Speaker(meetingID: meeting.id, label: "S2"),
            ]
            let lines = [0, 1, 1, 2].enumerated().map { index, voice in
                TranscriptSegment(
                    meetingID: meeting.id, speakerID: cast[voice].id, channel: voice == 0 ? .microphone : .system,
                    text: "Line \(index).", startTime: Double(index) * 10, endTime: Double(index) * 10 + 5,
                    isFinal: true)
            }
            try await store.save(meeting)
            try await store.save(cast)
            try await store.save(lines)
            _ = try await store.appendTranscriptCorrections(moves.map { line, voice in
                TranscriptCorrectionEvent(
                    meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
                    targetSegmentIDs: [lines[line].id], kind: .changeSpeaker(cast[voice].id),
                    sourceDeviceID: UUID(), createdAt: Date(timeIntervalSince1970: 2_000))
            })

            let written = try await AppPostCaptureProcessingCapabilities.postMeetingMarkdown(
                for: meeting.id, store: store)

            let markdown = try XCTUnwrap(written)
            XCTAssertTrue(markdown.contains(facts), "\(why): \(markdown)")
            let said = markdown.split(separator: "\n").filter { $0.contains("Line ") }
            XCTAssertEqual(said.count, voices.count, why)
            for (line, voice) in zip(said, voices) {
                XCTAssertTrue(line.contains(voice), "\(why): \(line)")
            }
        }
    }

    /// Bob says both lines; each is given to Ana later, one at a time.
    func testTheShortcutReadsTheLinesItsSummaryWasWrittenFrom() async throws {
        enum Source { case accepted, firstCorrection, removedCorrection }
        for (source, facts, voices) in [
            (.accepted, "2 speaker(s)", ["Bob", "Bob"]),
            (.firstCorrection, "2 speaker(s)", ["Ana", "Bob"]),
            // That state is gone: the summary still goes out, with the current lines.
            (.removedCorrection, "1 speaker(s)", ["Ana", "Ana"]),
        ] as [(Source, String, [String])] {
            let store = try MeetingStore.inMemory()
            let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000))
            let ana = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
            let bob = Speaker(meetingID: meeting.id, label: "S2", displayName: "Bob")
            let lines = [0, 10].map { start in
                TranscriptSegment(
                    meetingID: meeting.id, speakerID: bob.id, channel: .system, text: "Line \(Int(start)).",
                    startTime: start, endTime: start + 5, isFinal: true)
            }
            try await store.save(meeting)
            try await store.save([ana, bob])
            try await store.save(lines)
            func giveToAna(_ index: Int, at seconds: TimeInterval) async throws -> TranscriptCorrectionEvent {
                try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
                    meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
                    targetSegmentIDs: [lines[index].id], kind: .changeSpeaker(ana.id), sourceDeviceID: UUID(),
                    createdAt: Date(timeIntervalSince1970: seconds)))
            }
            let first = source == .accepted ? nil : try await giveToAna(0, at: 2_000)
            let revision = try TranscriptCorrectionRevision.current(
                meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
                history: first.map { [$0] } ?? []).rawValue
            let draft = SummaryDraft(
                meetingID: meeting.id, recipeID: Recipe.general.id, language: "en", markdown: "Done.",
                actionItems: [ActionItem(text: "Send the report", ownerSpeakerID: bob.id)], fingerprint: "fixture")
            _ = try await store.saveSummary(draft, generationRun: GenerationRun(
                meetingID: meeting.id, kind: .summary, providerID: "fixture", modelID: "fixture",
                inputFingerprint: "fixture",
                configJSON: #"{"sourceCorrectionRevision":"\#(revision)","sourceTranscriptRevision":0}"#,
                outputLanguage: "en", startedAt: Date(timeIntervalSince1970: 1_500),
                finishedAt: Date(timeIntervalSince1970: 1_501), outcome: .succeeded, metricsJSON: "{}"))
            if source == .removedCorrection, let first {
                _ = try await store.tombstoneTranscriptCorrection(first.id, meetingID: meeting.id)
            }
            if source != .firstCorrection { _ = try await giveToAna(0, at: 3_000) }
            _ = try await giveToAna(1, at: 4_000)

            let written = try await AppPostCaptureProcessingCapabilities.postMeetingMarkdown(
                for: meeting.id, store: store)

            let markdown = try XCTUnwrap(written)
            XCTAssertTrue(markdown.contains(facts), "\(source): \(markdown)")
            XCTAssertTrue(markdown.contains("- [ ] Send the report — Bob"), "\(source): \(markdown)")
            let said = markdown.split(separator: "\n").filter { $0.contains("Line ") }
            XCTAssertEqual(said.count, voices.count)
            for (line, voice) in zip(said, voices) {
                XCTAssertTrue(line.contains(voice), "\(source): \(line)")
            }
        }
    }
}
