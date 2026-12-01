import ApplicationKit
import DiarizationKit
import Foundation
import PortavozCore
import XCTest

final class MergeMeetingVoicesTests: XCTestCase {
    func testMergeMovesEveryLineOfTheVoiceAndSeparateRestoresThem() async throws {
        let fixture = VoiceMergeFixture()
        let repository = VoiceMergeRepositoryFake()
        let useCase = fixture.useCase(repository: repository)

        let moved = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            action: .merge(voice: fixture.fragment.id, into: fixture.main.id)))

        XCTAssertEqual(moved, 2)
        let history = await repository.history()
        XCTAssertEqual(history.map(\.kind), [.changeSpeaker(fixture.main.id), .changeSpeaker(fixture.main.id)])
        XCTAssertEqual(
            MeetingVoiceMerges.merged(
                segments: fixture.segments, corrections: history,
                meetingID: fixture.meetingID, revision: 0),
            [MergedMeetingVoice(voiceID: fixture.fragment.id, intoID: fixture.main.id)])

        let restored = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            action: .separate(voice: fixture.fragment.id, from: fixture.main.id)))

        XCTAssertEqual(restored, 2)
        let after = await repository.history()
        XCTAssertTrue(MeetingVoiceMerges.merged(
            segments: fixture.segments, corrections: after,
            meetingID: fixture.meetingID, revision: 0).isEmpty)
        XCTAssertTrue(try TranscriptCorrectionPolicy.effectiveCorrections(
            in: after, meetingID: fixture.meetingID, baseTranscriptRevision: 0).isEmpty)
    }

    func testMergeRefusesTheOwnerAndTheSameVoice() async throws {
        let fixture = VoiceMergeFixture()
        let useCase = fixture.useCase(repository: VoiceMergeRepositoryFake())

        for action in [
            MergeMeetingVoicesAction.merge(voice: fixture.me.id, into: fixture.main.id),
            .merge(voice: fixture.main.id, into: fixture.main.id)
        ] {
            do {
                _ = try await useCase.execute(.init(meetingID: fixture.meetingID, action: action))
                XCTFail("expected invalid voices for \(action)")
            } catch {
                XCTAssertEqual(error as? MergeMeetingVoicesError, .invalidVoices)
            }
        }
    }

    func testMergeSuggestionSkipsVoicesNamedDifferently() async throws {
        let fixture = VoiceMergeFixture(fragmentName: "Ana", mainName: "Daniel")
        let suggestions = try await fixture.voiceMemory().execute(.init(
            action: .mergeSuggestions(meetingID: fixture.meetingID)))

        XCTAssertEqual(suggestions, .mergeSuggestions([]))
    }

    func testMergeSuggestionKeepsTheNamedVoiceEvenWithLessSpeech() async throws {
        let fixture = VoiceMergeFixture(fragmentName: "Ana")
        let suggestions = try await fixture.voiceMemory().execute(.init(
            action: .mergeSuggestions(meetingID: fixture.meetingID)))

        XCTAssertEqual(suggestions, .mergeSuggestions([
            MeetingVoiceMergeSuggestion(speakerLabel: "S2", intoLabel: "S1", distance: 0)
        ]))
    }

    func testMergeSuggestionFoldsTheShorterVoiceIntoTheCloseOne() async throws {
        let fixture = VoiceMergeFixture()
        let suggestions = try await fixture.voiceMemory().execute(.init(
            action: .mergeSuggestions(meetingID: fixture.meetingID)))

        XCTAssertEqual(suggestions, .mergeSuggestions([
            MeetingVoiceMergeSuggestion(speakerLabel: "S1", intoLabel: "S2", distance: 0)
        ]))
    }

    func testSingleLineReassignmentAndMeCorrectionAreNotReportedAsFullVoiceMerge() {
        let fixture = VoiceMergeFixture()
        let oneLineMoved = [
            TranscriptCorrectionEvent(
                meetingID: fixture.meetingID,
                baseTranscriptRevision: 0,
                targetSegmentIDs: [fixture.segments[0].id],
                kind: .changeSpeaker(fixture.main.id),
                sourceDeviceID: UUID(),
                createdAt: Date(timeIntervalSince1970: 50))
        ]
        XCTAssertTrue(MeetingVoiceMerges.merged(
            segments: fixture.segments, corrections: oneLineMoved,
            meetingID: fixture.meetingID, revision: 0, speakers: fixture.detail.speakers).isEmpty)

        let movedToMe = [fixture.segments[0], fixture.segments[2]].map {
            TranscriptCorrectionEvent(
                meetingID: fixture.meetingID,
                baseTranscriptRevision: 0,
                targetSegmentIDs: [$0.id],
                kind: .changeSpeaker(fixture.me.id),
                sourceDeviceID: UUID(),
                createdAt: Date(timeIntervalSince1970: 50))
        }
        XCTAssertTrue(MeetingVoiceMerges.merged(
            segments: fixture.segments, corrections: movedToMe,
            meetingID: fixture.meetingID, revision: 0, speakers: fixture.detail.speakers).isEmpty)
    }

    func testStructurallyEditedSegmentsAreSkippedByMergeSeparateAndMergedRead() async throws {
        let fixture = VoiceMergeFixture()
        let repository = VoiceMergeRepositoryFake()
        let useCase = fixture.useCase(repository: repository)

        // Structurally suppress one fragment segment before merging; only the live segment moves.
        let suppression = TranscriptCorrectionEvent(
            meetingID: fixture.meetingID,
            baseTranscriptRevision: 0,
            targetSegmentIDs: [fixture.segments[0].id],
            kind: .suppress,
            sourceDeviceID: UUID(),
            createdAt: Date(timeIntervalSince1970: 50))
        _ = await repository.appendTranscriptCorrections([suppression])

        let moved = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            action: .merge(voice: fixture.fragment.id, into: fixture.main.id)))
        XCTAssertEqual(moved, 1)

        let mergedHistory = await repository.history()
        XCTAssertEqual(
            MeetingVoiceMerges.merged(
                segments: fixture.segments, corrections: mergedHistory,
                meetingID: fixture.meetingID, revision: 0, speakers: fixture.detail.speakers),
            [MergedMeetingVoice(voiceID: fixture.fragment.id, intoID: fixture.main.id)])

        let restored = try await useCase.execute(.init(
            meetingID: fixture.meetingID,
            action: .separate(voice: fixture.fragment.id, from: fixture.main.id)))
        XCTAssertEqual(restored, 1)
        let after = await repository.history()
        XCTAssertTrue(MeetingVoiceMerges.merged(
            segments: fixture.segments, corrections: after,
            meetingID: fixture.meetingID, revision: 0, speakers: fixture.detail.speakers).isEmpty)
    }

    func testMergeSuggestionsHandlesWhitespaceNamesDuplicateLabelsAndCancellation() async throws {
        let fixture = VoiceMergeFixture(fragmentName: "   ", mainName: nil)
        let suggestions = try await fixture.voiceMemory().execute(.init(
            action: .mergeSuggestions(meetingID: fixture.meetingID)))
        XCTAssertEqual(suggestions, .mergeSuggestions([
            MeetingVoiceMergeSuggestion(speakerLabel: "S1", intoLabel: "S2", distance: 0)
        ]))

        let duplicateSpeaker = Speaker(meetingID: fixture.meetingID, label: "S1")
        let duplicateDetail = MeetingLibraryDetail(
            meeting: fixture.detail.meeting,
            speakers: fixture.detail.speakers + [duplicateSpeaker],
            segments: fixture.segments, summary: nil, summaryVersion: nil)
        let duplicateMemory = ManageMeetingVoiceMemory(
            library: QueryMeetingLibrary(reader: VoiceMergeReaderFake(detail: duplicateDetail)),
            memory: VoiceMergeNoMemory(),
            extractor: VoiceMergeExtractorFake())
        let duplicateResult = try await duplicateMemory.execute(.init(
            action: .mergeSuggestions(meetingID: fixture.meetingID)))
        XCTAssertEqual(duplicateResult, .mergeSuggestions([
            MeetingVoiceMergeSuggestion(speakerLabel: "S1", intoLabel: "S2", distance: 0)
        ]))

        let cancellingMemory = ManageMeetingVoiceMemory(
            library: QueryMeetingLibrary(reader: VoiceMergeReaderFake(detail: fixture.detail)),
            memory: VoiceMergeNoMemory(),
            extractor: VoiceMergeCancellingExtractorFake())
        do {
            _ = try await cancellingMemory.execute(.init(action: .mergeSuggestions(meetingID: fixture.meetingID)))
            XCTFail("expected CancellationError to propagate")
        } catch is CancellationError {
            // Expected.
        }
    }
}

private struct VoiceMergeFixture {
    let meetingID = MeetingID()
    let me: Speaker
    let fragment: Speaker
    let main: Speaker
    let segments: [TranscriptSegment]

    init(fragmentName: String? = nil, mainName: String? = nil) {
        me = Speaker(meetingID: meetingID, label: "Me", isMe: true)
        fragment = Speaker(meetingID: meetingID, label: "S1", displayName: fragmentName)
        main = Speaker(meetingID: meetingID, label: "S2", displayName: mainName)
        segments = [
            (fragment, 1.0, 3.0), (main, 4.0, 30.0), (fragment, 31.0, 33.0), (me, 34.0, 40.0)
        ].map { [meetingID] speaker, start, end in
            TranscriptSegment(
                meetingID: meetingID, speakerID: speaker.id,
                channel: speaker.isMe ? .microphone : .system,
                text: "Sí, claro.", startTime: start, endTime: end, isFinal: true)
        }
    }

    var detail: MeetingLibraryDetail {
        MeetingLibraryDetail(
            meeting: Meeting(id: meetingID, title: "Review", startedAt: Date(timeIntervalSince1970: 0)),
            speakers: [me, fragment, main], segments: segments, summary: nil, summaryVersion: nil)
    }

    func useCase(repository: VoiceMergeRepositoryFake) -> MergeMeetingVoices {
        MergeMeetingVoices(
            library: QueryMeetingLibrary(reader: VoiceMergeReaderFake(detail: detail)),
            repository: repository,
            sourceDeviceID: UUID(),
            now: { Date(timeIntervalSince1970: 100) })
    }

    func voiceMemory() -> ManageMeetingVoiceMemory {
        ManageMeetingVoiceMemory(
            library: QueryMeetingLibrary(reader: VoiceMergeReaderFake(detail: detail)),
            memory: VoiceMergeNoMemory(),
            extractor: VoiceMergeExtractorFake())
    }
}

private actor VoiceMergeRepositoryFake: TranscriptCorrectionRepository {
    private var stored: [TranscriptCorrectionEvent] = []

    func transcriptCorrectionHistory(for meetingID: MeetingID) -> [TranscriptCorrectionEvent] {
        stored.filter { $0.meetingID == meetingID }
    }

    func appendTranscriptCorrections(_ events: [TranscriptCorrectionEvent]) -> [TranscriptCorrectionEvent] {
        stored.append(contentsOf: events)
        return events
    }

    func history() -> [TranscriptCorrectionEvent] { stored }
}

private actor VoiceMergeReaderFake: MeetingLibraryQueryReading {
    let detail: MeetingLibraryDetail
    init(detail: MeetingLibraryDetail) { self.detail = detail }

    func meetingLibraryMeetings(limit: Int?) -> [Meeting] { [] }
    func meetingLibraryDetail(_ id: MeetingID) -> MeetingLibraryDetail? { detail }
    func meetingLibrarySearch(_ query: String, limit: Int) -> [LibrarySearchHit] { [] }
    func meetingLibraryOpenItems(limit: Int) -> [LibraryOpenItem] { [] }
}

private struct VoiceMergeNoMemory: RememberedVoiceMemory {
    func rememberedVoices() async throws -> [RememberedVoice] { [] }
    func rememberVoice(_ voice: RememberedVoice) async throws {}
}

private struct VoiceMergeExtractorFake: MeetingVoiceprintExtracting {
    func extractVoiceprints(
        from detail: MeetingLibraryDetail, speakerLabels: [String]
    ) async throws -> [String: Voiceprint] {
        Dictionary(uniqueKeysWithValues: speakerLabels.map { ($0, Voiceprint(embedding: [1, 0])) })
    }
}

private struct VoiceMergeCancellingExtractorFake: MeetingVoiceprintExtracting {
    func extractVoiceprints(
        from detail: MeetingLibraryDetail, speakerLabels: [String]
    ) async throws -> [String: Voiceprint] {
        throw CancellationError()
    }
}
