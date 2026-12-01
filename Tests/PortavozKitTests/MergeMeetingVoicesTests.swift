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
