import Foundation
import PortavozCore
import StorageKit
import XCTest

final class RefinedCastLiveNameCarryTests: XCTestCase {
    private let meeting = Meeting(title: "Sync", startedAt: Date(timeIntervalSince1970: 1_000))

    func testARenameMadeWhileRefineRanIsTheNameThatCarries() async throws {
        let store = try await seededStore()
        let ana = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        try await store.save([ana])
        try await store.save([line(ana, 0, 10)])
        let fresh = Speaker(meetingID: meeting.id, label: "S1")

        _ = try await store.renameSpeaker(
            ana.id, in: meeting.id, expectedLabel: "S1", expectedDisplayName: "Ana", to: "Ana María")
        try await apply([fresh], [line(fresh, 0, 10)], to: store)

        let cast = try await store.detail(meeting.id)?.speakers
        XCTAssertEqual(cast?.map(\.displayName), ["Ana María"])
    }

    func testMergedVoicesCarryTheNameTheirLinesNowRead() async throws {
        let store = try await seededStore()
        let ana = Speaker(meetingID: meeting.id, label: "S1", displayName: "Ana")
        let echo = Speaker(meetingID: meeting.id, label: "S2")
        try await store.save([ana, echo])
        let moved = line(echo, 10, 20)
        try await store.save([line(ana, 0, 10), moved])
        _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
            meetingID: meeting.id, baseTranscriptRevision: 0, targetSegmentIDs: [moved.id],
            kind: .changeSpeaker(ana.id), sourceDeviceID: UUID(), createdAt: Date()))
        let whole = Speaker(meetingID: meeting.id, label: "S1")

        try await apply([whole], [line(whole, 0, 20)], to: store)

        let cast = try await store.detail(meeting.id)?.speakers
        XCTAssertEqual(cast?.map(\.displayName), ["Ana"], "raw lines split the voice 50/50; the merge makes it all Ana's")
    }

    func testAnAutomaticNameKeepsItsUndoOnTheNewVoice() async throws {
        let store = try await seededStore()
        let voice = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save([voice])
        try await store.save([line(voice, 0, 10)])
        let write = try await store.applyAutomaticSpeakerName(SpeakerNameProposal(
            meetingID: meeting.id, speakerID: voice.id, speakerLabel: "S1", name: "Nora",
            source: .voice, state: .applied, createdAt: Date(timeIntervalSince1970: 0)))
        guard case .applied = write else { return XCTFail("seed name not applied: \(write)") }
        let fresh = Speaker(meetingID: meeting.id, label: "S2")

        try await apply([fresh], [line(fresh, 0, 10)], to: store)

        let proposals = try await store.speakerNameProposals(for: meeting.id)
        XCTAssertEqual(proposals.map(\.speakerID), [fresh.id])
        XCTAssertEqual(proposals.map(\.speakerLabel), ["S2"])
        let undo = try await store.undoAutomaticSpeakerName(meetingID: meeting.id, speakerID: fresh.id)
        guard case .undone = undo else { return XCTFail("Undo did not follow the name: \(undo)") }
        let cast = try await store.detail(meeting.id)?.speakers
        XCTAssertEqual(cast?.map(\.displayName), [nil])
    }

    func testANameTheUserTypedOverAnAutomaticOneCarriesWithoutAnUndo() async throws {
        let store = try await seededStore()
        let voice = Speaker(meetingID: meeting.id, label: "S1")
        try await store.save([voice])
        try await store.save([line(voice, 0, 10)])
        _ = try await store.applyAutomaticSpeakerName(SpeakerNameProposal(
            meetingID: meeting.id, speakerID: voice.id, speakerLabel: "S1", name: "Nora",
            source: .voice, state: .applied, createdAt: Date(timeIntervalSince1970: 0)))
        _ = try await store.renameSpeaker(
            voice.id, in: meeting.id, expectedLabel: "S1", expectedDisplayName: "Nora", to: "Norma")
        let fresh = Speaker(meetingID: meeting.id, label: "S1")

        try await apply([fresh], [line(fresh, 0, 10)], to: store)

        let cast = try await store.detail(meeting.id)?.speakers
        XCTAssertEqual(cast?.map(\.displayName), ["Norma"])
        let proposals = try await store.speakerNameProposals(for: meeting.id)
        XCTAssertFalse(proposals.contains { $0.speakerID == fresh.id })
    }

    private func seededStore() async throws -> MeetingStore {
        let store = try MeetingStore.inMemory()
        try await store.save(meeting)
        return store
    }

    private func apply(_ speakers: [Speaker], _ segments: [TranscriptSegment], to store: MeetingStore) async throws {
        try await store.applyRefinedCast(
            for: meeting.id, expectedTranscriptRevision: 0, language: "es",
            speakers: speakers, segments: segments)
    }

    private func line(_ speaker: Speaker, _ start: TimeInterval, _ end: TimeInterval) -> TranscriptSegment {
        TranscriptSegment(
            meetingID: meeting.id, speakerID: speaker.id, channel: .system,
            text: "Hola a todos.", startTime: start, endTime: end, isFinal: true)
    }
}
