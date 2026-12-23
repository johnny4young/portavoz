import Foundation
import GRDB
import PortavozCore
import Testing

@testable import StorageKit

/// Another Mac can hold an unsent edit of a part while the merge travels. No
/// arrival order may lose what the merge brought in.
@Suite
struct MeetingMergeSyncTests {
    private static let base = Date(timeIntervalSince1970: 1_790_000_000)

    private struct TwoMacs {
        let recorder: MeetingStore
        let peer: MeetingStore
        let earlier: Meeting
        let later: Meeting

        init() async throws {
            recorder = try MeetingStore.inMemory()
            peer = try MeetingStore.inMemory()
            var saved: [Meeting] = []
            for offset in [0.0, 180.0] {
                let meeting = Meeting(
                    title: "Sync", startedAt: base.addingTimeInterval(offset),
                    endedAt: base.addingTimeInterval(offset + 60), lifecycleState: .ready)
                try await recorder.save(meeting)
                try await recorder.recordRemovedAudio(of: meeting)
                try await recorder.save([TranscriptSegment(
                    meetingID: meeting.id, channel: .system, text: "Parte \(offset)", startTime: 0, endTime: 5,
                    isFinal: true)])
                saved.append(meeting)
            }
            (earlier, later) = (saved[0], saved[1])
            try await recorder.sendMeetings(to: peer)
        }

        func merge() async throws {
            try await recorder.commitMerge(earlier, later, at: base.addingTimeInterval(600))
        }

        /// The other Mac renames the earlier part and adds a note, without sending it.
        func editOnThePeer() async throws {
            var renamed = try #require(try await peer.liveMeeting(earlier.id))
            renamed.title = "Renamed there"
            try await peer.save(renamed)
            try await peer.save([ContextItem(
                meetingID: earlier.id, kind: .note, content: "Nota de allá", timestamp: 1)])
        }

        func expectMerged(_ title: String?, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            for store in [recorder, peer] {
                let detail = try #require(try await store.detail(earlier.id))
                #expect(detail.segments.map(\.text) == ["Parte 0.0", "Parte 180.0"], sourceLocation: sourceLocation)
                #expect(try await store.liveMeeting(later.id) == nil, sourceLocation: sourceLocation)
                if let title {
                    #expect(detail.meeting.title == title, sourceLocation: sourceLocation)
                    let notes = try await store.contextItems(for: earlier.id).map(\.content)
                    #expect(notes.contains("Nota de allá"), sourceLocation: sourceLocation)
                }
            }
        }
    }

    @Test
    func theMergeArrivesWhileTheOtherMacHasAnUnsentEdit() async throws {
        let macs = try await TwoMacs()
        try await macs.editOnThePeer()
        try await macs.merge()
        try await macs.recorder.sendMeetings(to: macs.peer)
        // The kept merge still has to go back with the rename.
        #expect(try await macs.peer.pendingMeetingSyncChanges().map(\.meetingID) == [macs.earlier.id])
        try await macs.peer.sendMeetings(to: macs.recorder)
        try await macs.expectMerged("Renamed there")
    }

    @Test
    func anEditWrittenBeforeTheMergeArrivesAfterIt() async throws {
        let macs = try await TwoMacs()
        try await macs.editOnThePeer()
        try await macs.merge()
        for change in try await macs.recorder.pendingMeetingSyncChanges() {
            try await macs.recorder.acknowledgeMeetingSync(change)
        }
        try await macs.peer.sendMeetings(to: macs.recorder)
        #expect(try await macs.recorder.pendingMeetingSyncChanges().map(\.meetingID) == [macs.earlier.id])

        // The merge itself was sent as a tombstone of the later part and this copy.
        try await macs.peer.delete(macs.later.id)
        for change in try await macs.peer.pendingMeetingSyncChanges() {
            try await macs.peer.acknowledgeMeetingSync(change)
        }
        try await macs.recorder.sendMeetings(to: macs.peer)
        try await macs.expectMerged("Renamed there")
    }

    @Test
    func anOldEditMeetsAMergeThatWasNotSentYet() async throws {
        let macs = try await TwoMacs()
        try await macs.editOnThePeer()
        try await macs.merge()
        try await macs.peer.sendMeetings(to: macs.recorder)
        try await macs.recorder.sendMeetings(to: macs.peer)
        // An unsent local change wins, as with any other edit.
        try await macs.expectMerged(nil)
        #expect(try await macs.recorder.pendingMeetingSyncChanges().isEmpty)
        #expect(try await macs.peer.pendingMeetingSyncChanges().isEmpty)
    }

    @Test
    func aCorrectionTheMergeNeverSawIsNotDroppedSilently() async throws {
        let macs = try await TwoMacs()
        let line = try #require(try await macs.peer.detail(macs.earlier.id)?.segments.first)
        _ = try await macs.peer.appendTranscriptCorrection(TranscriptCorrectionEvent(
            meetingID: macs.earlier.id, baseTranscriptRevision: macs.earlier.transcriptRevision,
            targetSegmentIDs: [line.id], kind: .replaceText(text: "Texto corregido", language: "es"),
            sourceDeviceID: UUID(), createdAt: Self.base))
        try await macs.merge()
        try await macs.recorder.sendMeetings(to: macs.peer)
        // Kept as a conflict: neither the correction nor the merge is thrown away.
        #expect(try await macs.recorder.detail(macs.earlier.id)?.segments.count == 2)
        #expect(try await macs.peer.transcriptCorrectionHistory(for: macs.earlier.id).count == 1)
    }

    @Test
    func aLaterRenameOfTheMergedMeetingStillApplies() async throws {
        let macs = try await TwoMacs()
        try await macs.merge()
        try await macs.recorder.sendMeetings(to: macs.peer)
        try await macs.editOnThePeer()
        try await macs.peer.sendMeetings(to: macs.recorder)
        #expect(try await macs.recorder.pendingMeetingSyncChanges().isEmpty)
        try await macs.expectMerged("Renamed there")
    }

    @Test
    func aChoiceMadeAfterSeeingAnotherOneWinsWithASlowClock() async throws {
        let macs = try await TwoMacs()
        let id = macs.earlier.id
        try await macs.recorder.setExcludeFromSystemIndex(false, for: id, at: Self.base.addingTimeInterval(20))
        try await macs.recorder.sendMeetings(to: macs.peer)
        try await macs.peer.setExcludeFromSystemIndex(true, for: id, at: Self.base.addingTimeInterval(15))
        try await macs.peer.sendMeetings(to: macs.recorder)
        #expect(try await macs.recorder.liveMeeting(id)?.excludeFromSystemIndex == true)
    }

    @Test
    func theExclusionOfAMergeWinsOverANewerDateOfThePart() async throws {
        let macs = try await TwoMacs()
        try await macs.recorder.setExcludeFromSystemIndex(
            false, for: macs.earlier.id, at: Self.base.addingTimeInterval(900))
        try await macs.recorder.setExcludeFromSystemIndex(
            true, for: macs.later.id, at: Self.base.addingTimeInterval(10))
        try await macs.recorder.sendMeetings(to: macs.peer)
        try await macs.merge()
        try await macs.recorder.sendMeetings(to: macs.peer)
        #expect(try await macs.recorder.liveMeeting(macs.earlier.id)?.excludeFromSystemIndex == true)
        #expect(try await macs.peer.liveMeeting(macs.earlier.id)?.excludeFromSystemIndex == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func anExclusionFromAnotherMacIsAnnouncedToSystemSearch() async throws {
        let macs = try await TwoMacs()
        let id = macs.earlier.id
        var hidden = macs.peer.observeMeetingsHiddenFromSystemIndex().makeAsyncIterator()
        #expect(try await hidden.next() == [])
        try await macs.recorder.setExcludeFromSystemIndex(true, for: id, at: Self.base.addingTimeInterval(20))
        try await macs.recorder.sendMeetings(to: macs.peer)
        #expect(try await hidden.next() == [id.rawValue.uuidString])
        try await macs.recorder.delete(macs.later.id)
        try await macs.recorder.sendMeetings(to: macs.peer)
        #expect(try await hidden.next() == [id.rawValue.uuidString, macs.later.id.rawValue.uuidString])
    }
}
