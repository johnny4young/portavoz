import ApplicationKit
import Foundation
import PortavozCore
import Testing

@testable import StorageKit

/// Another Mac keeps its own copy of a synced meeting, with edits this one has
/// not seen, so a merge refuses as soon as either part may have left or arrived.
@Suite
struct MeetingMergeSyncTests {
    private static let base = Date(timeIntervalSince1970: 1_790_000_000)

    enum Exposed: CaseIterable, Sendable {
        /// Sent and confirmed; sync may be off by now.
        case uploaded
        /// Recorded on another Mac.
        case received
        /// Handed to sync, and no reply ever came back.
        case stagedWithoutReply
        /// The paused transport still holds something of this meeting.
        case queuedWhilePaused
        /// Sync is on, or its state cannot be read.
        case anyMayLeave
    }

    private func meeting(at offset: TimeInterval, in store: MeetingStore) async throws -> Meeting {
        let meeting = Meeting(
            title: "Sync", startedAt: Self.base.addingTimeInterval(offset),
            endedAt: Self.base.addingTimeInterval(offset + 60), lifecycleState: .ready)
        try await store.save(meeting)
        try await store.save([TranscriptSegment(
            meetingID: meeting.id, channel: .system, text: "Texto de prueba", startTime: 0, endTime: 5, isFinal: true)])
        return meeting
    }

    /// Returns what the transport reports once `meeting` is in that state.
    private func expose(
        _ meeting: Meeting, as exposed: Exposed, in store: MeetingStore
    ) async throws -> MeetingSyncExposure {
        switch exposed {
        case .uploaded:
            try await store.acknowledgeMeetingSync(#require(try await store.pendingMeetingSyncChange(for: meeting.id)))
        case .stagedWithoutReply:
            try await store.markMeetingSyncStaged(meeting.id, at: Self.base)
        case .received: break
        case .queuedWhilePaused: return .meetings([meeting.id])
        case .anyMayLeave: return .everyMeeting
        }
        return .meetings([])
    }

    @Test(arguments: Exposed.allCases, [true, false])
    func aSyncedPartIsNeitherSuggestedNorMerged(exposed: Exposed, isLater: Bool) async throws {
        let store = try MeetingStore.inMemory()
        let origin = exposed == .received ? try MeetingStore.inMemory() : store
        let synced = try await meeting(at: isLater ? 180 : 0, in: origin)
        if exposed == .received { try await origin.sendMeetings(to: store) }
        let local = try await meeting(at: isLater ? 0 : 180, in: store)
        let (earlier, later) = isLater ? (local, synced) : (synced, local)
        // Its audio is not the reason: both parts have a trace of it here.
        for part in [earlier, later] { try await store.recordRemovedAudio(of: part) }
        let exposure = try await expose(synced, as: exposed, in: store)

        #expect(try await store.suggestedMerge(around: earlier, syncExposure: exposure) == nil)
        #expect(try await store.suggestedMerge(around: later, syncExposure: exposure) == nil)
        #expect(await store.preflightError(earlier, later, syncExposure: exposure) == .mayBeSynced)
        #expect(await refusal {
            _ = try await store.admitMeetingMerge(targetID: earlier.id, sourceID: later.id, syncExposure: exposure)
        } == .mayBeSynced)
        #expect(await refusal {
            try await store.commitMerge(
                earlier, later, syncExposure: exposure, at: Self.base.addingTimeInterval(600))
        } == .mayBeSynced)
        #expect(try await store.liveMeeting(later.id) != nil)
        #expect(try await store.detail(earlier.id)?.segments.count == 1)
    }

    /// Every meeting has a pending generation, even where sync was never on.
    @Test
    func meetingsThatNeverSyncedStillMergeWhileOthersAreQueued() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = (try await meeting(at: 0, in: store), try await meeting(at: 180, in: store))
        for part in [earlier, later] { try await store.recordRemovedAudio(of: part) }
        let uploaded = try await meeting(at: 86_400, in: store)
        _ = try await expose(uploaded, as: .uploaded, in: store)
        let exposure = MeetingSyncExposure.meetings([uploaded.id, MeetingID()])

        #expect(try await store.suggestedMerge(around: later, syncExposure: exposure) != nil)
        #expect(await store.preflightError(earlier, later, syncExposure: exposure) == nil)
        _ = try await store.admitMeetingMerge(targetID: earlier.id, sourceID: later.id, syncExposure: exposure)
        try await store.commitMerge(earlier, later, syncExposure: exposure, at: Self.base.addingTimeInterval(600))
        #expect(try await store.detail(earlier.id)?.segments.count == 2)
    }

    @Test
    func aMergedMeetingRefusesAThirdPartOnceSynced() async throws {
        let store = try MeetingStore.inMemory()
        let peer = try MeetingStore.inMemory()
        var parts: [Meeting] = []
        for offset in [0.0, 180, 360] { parts.append(try await meeting(at: offset, in: store)) }
        for part in parts { try await store.recordRemovedAudio(of: part) }
        try await store.commitMerge(parts[0], parts[1], at: Self.base.addingTimeInterval(600))
        let merged = try #require(try await store.liveMeeting(parts[0].id))
        #expect(await store.preflightError(merged, parts[2]) == nil)

        try await store.sendMeetings(to: peer)

        #expect(await store.preflightError(merged, parts[2]) == .mayBeSynced)
        #expect(try await peer.detail(merged.id)?.segments.count == 2)
    }

    private func refusal(_ operation: () async throws -> Void) async -> MergeMeetingsError? {
        do {
            try await operation()
            return nil
        } catch {
            return MergeMeetings.mapStorageError(error) as? MergeMeetingsError
        }
    }
}
