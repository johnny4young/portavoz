import ApplicationKit
import Foundation
import GRDB
import IntegrationsKit
import PortavozCore
import Testing

@testable import StorageKit

extension MeetingStore {
    /// What audio retention leaves behind: no folder, and a tombstoned asset.
    func recordRemovedAudio(of meeting: Meeting) async throws {
        try await database.write { db in
            try AudioAssetRecord(AudioAsset(
                meetingID: meeting.id, channel: .microphone, role: .capture,
                relativePath: "Audio/\(meeting.id.rawValue.uuidString)/microphone.caf",
                createdAt: meeting.startedAt, deletedAt: meeting.startedAt)).insert(db)
        }
    }

    func preflightError(
        _ first: Meeting, _ second: Meeting, syncExposure: MeetingSyncExposure = .meetings([])
    ) async -> MergeMeetingsError? {
        do {
            _ = try await mergePreflightSummary(
                firstID: first.id, secondID: second.id, syncExposure: syncExposure)
            return nil
        } catch {
            return MergeMeetings.mapStorageError(error) as? MergeMeetingsError
        }
    }

    func commitMerge(
        _ first: Meeting, _ second: Meeting, joinedDuration: TimeInterval? = nil,
        syncExposure: MeetingSyncExposure = .meetings([]), at timestamp: Date
    ) async throws {
        _ = try await mergeMeeting(MeetingMergeCommitRequest(
            sourceID: second.id, targetID: first.id, offsetSeconds: 60, mergedAudioDuration: joinedDuration,
            newAudioDirectory: nil, audioAssets: [],
            expectedTargetRevision: first.transcriptRevision, expectedSourceRevision: second.transcriptRevision,
            syncExposure: syncExposure, timestamp: timestamp))
    }

    func suggestedMerge(
        around meeting: Meeting, syncExposure: MeetingSyncExposure = .meetings([])
    ) async throws -> MeetingMergeCandidate? {
        guard let inputs = try await mergeCandidateInputs(around: meeting.id, syncExposure: syncExposure) else { return nil }
        return MeetingMergeCandidatePolicy.suggestedCandidate(
            for: inputs.subject, from: inputs.peers, dismissedPairKeys: inputs.dismissedPairKeys)
    }

    func sendMeetings(to peer: MeetingStore) async throws {
        for change in try await pendingMeetingSyncChanges() {
            let envelope = try await meetingSyncEnvelope(for: change, sourceDeviceID: UUID())
            _ = try await peer.applyRemoteMeetingSyncEnvelope(
                MeetingSyncEnvelopeCodec.decode(MeetingSyncEnvelopeCodec.encode(envelope)))
            try await acknowledgeMeetingSync(change)
        }
    }
}

/// A merge must not run where the audio of either meeting was never present.
@Suite
struct MeetingMergeCustodyTests {
    private static let base = Date(timeIntervalSince1970: 1_790_000_000)

    private enum LocalAudio { case none, removed, folder }

    private func pair(
        in store: MeetingStore, earlier: LocalAudio, later: LocalAudio, removedHasText: Bool = true
    ) async throws -> (Meeting, Meeting) {
        var saved: [Meeting] = []
        for (offset, audio) in [(0.0, earlier), (180.0, later)] {
            let id = MeetingID()
            let meeting = Meeting(
                id: id, title: "Sync", startedAt: Self.base.addingTimeInterval(offset),
                endedAt: Self.base.addingTimeInterval(offset + 60),
                audioDirectory: audio == .folder ? "Audio/\(id.rawValue.uuidString)" : nil)
            try await store.save(meeting)
            if removedHasText || audio != .removed {
                try await store.save([TranscriptSegment(
                    meetingID: id, channel: .microphone, text: "Texto de prueba", startTime: 0, endTime: 5, isFinal: true)])
            }
            if audio == .removed { try await store.recordRemovedAudio(of: meeting) }
            saved.append(meeting)
        }
        return (saved[0], saved[1])
    }

    private func expectRefusal(
        _ expected: MergeMeetingsError,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            Issue.record("Expected \(expected)", sourceLocation: sourceLocation)
        } catch {
            #expect(
                MergeMeetings.mapStorageError(error) as? MergeMeetingsError == expected, sourceLocation: sourceLocation)
        }
    }

    @Test(arguments: [true, false])
    func refusesAMeetingWithoutFolderOrAssetRow(laterIsMissing: Bool) async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(
            in: store, earlier: laterIsMissing ? .folder : .none, later: laterIsMissing ? .none : .folder)

        #expect(try await store.suggestedMerge(around: later) == nil)
        #expect(await store.preflightError(earlier, later) == .audioMayBeElsewhere)
        await expectRefusal(.audioMayBeElsewhere) {
            _ = try await store.admitMeetingMerge(
                targetID: earlier.id, sourceID: later.id, syncExposure: .meetings([]))
        }
        await expectRefusal(.audioMayBeElsewhere) {
            try await store.commitMerge(earlier, later, at: Self.base.addingTimeInterval(600))
        }
        #expect(try await store.liveMeeting(later.id) != nil)
    }

    @Test
    func allowsAudioThatRetentionRemovedHere() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store, earlier: .removed, later: .removed)
        #expect(try await store.suggestedMerge(around: later) != nil)
        #expect(await store.preflightError(earlier, later) == nil)
        try await store.commitMerge(earlier, later, at: Self.base.addingTimeInterval(600))
        #expect(try await store.liveMeeting(later.id) == nil)
    }

    /// Improving the merged meeting would rewrite it from the audio of one part.
    @Test(arguments: [true, false])
    func refusesTextWithoutAudioBesideAPartWithAudio(laterIsRemoved: Bool) async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(
            in: store, earlier: laterIsRemoved ? .folder : .removed, later: laterIsRemoved ? .removed : .folder)

        #expect(try await store.suggestedMerge(around: earlier) == nil)
        #expect(try await store.suggestedMerge(around: later) == nil)
        #expect(await store.preflightError(earlier, later) == .transcriptWithoutAudio)
        await expectRefusal(.transcriptWithoutAudio) {
            _ = try await store.admitMeetingMerge(
                targetID: earlier.id, sourceID: later.id, syncExposure: .meetings([]))
        }
        await expectRefusal(.transcriptWithoutAudio) {
            try await store.commitMerge(earlier, later, at: Self.base.addingTimeInterval(600))
        }
        #expect(try await store.liveMeeting(later.id) != nil)
        #expect(try await store.detail(earlier.id)?.segments.count == 1)
    }

    @Test(arguments: [true, false])
    func allowsAPartWithNeitherTextNorAudio(laterIsRemoved: Bool) async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(
            in: store, earlier: laterIsRemoved ? .folder : .removed, later: laterIsRemoved ? .removed : .folder,
            removedHasText: false)
        #expect(await store.preflightError(earlier, later) == nil)
        try await store.commitMerge(earlier, later, at: Self.base.addingTimeInterval(600))
        #expect(try await store.liveMeeting(later.id) == nil)
    }

    @Test
    func allowsLegacyFoldersThatHaveNoAssetRows() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store, earlier: .folder, later: .folder)
        #expect(try await store.suggestedMerge(around: later) != nil)
        #expect(await store.preflightError(earlier, later) == nil)
        _ = try await store.admitMeetingMerge(
                targetID: earlier.id, sourceID: later.id, syncExposure: .meetings([]))
    }

    @Test
    func theSheetWarnsAboutTheReportAndTheTodosThatStayBehind() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, savedLater) = try await pair(in: store, earlier: .removed, later: .removed)
        var later = savedLater
        later.captureReport = try CaptureReport(channels: [
            CaptureChannelReport(channel: .microphone, failure: .overloaded)
        ])
        try await store.save(later)
        let segments = try #require(try await store.detail(later.id)).segments
        let inRadar = ActionItem(text: "Publicar notas")
        func summary(_ items: [ActionItem]) -> SummaryDraft {
            SummaryDraft(
                meetingID: later.id, recipeID: Recipe.general.id, language: "es", markdown: "Resumen", actionItems: items,
                actionItemEvidence: items.map {
                    SummaryActionItemEvidence(actionItemID: $0.id, evidenceSegmentIDs: [segments[0].id])
                })
        }
        _ = try await store.saveSummary(summary([ActionItem(text: "Versión anterior")]))
        _ = try await store.saveSummary(summary([
            ActionItem(text: "Abierto"), ActionItem(text: "Hecho", isDone: true), inRadar
        ]))
        _ = try await store.confirmCommitment(CommitmentConfirmation(
            title: inRadar.text, origin: .generatedActionItem(inRadar.id)))

        let preflight = try await store.mergePreflightSummary(firstID: earlier.id, secondID: later.id, syncExposure: .meetings([]))

        #expect(preflight.sourceHasCaptureReport)
        #expect(preflight.sourceOpenActionItemCount == 1)
        #expect(preflight.sourceCompletedActionItemCount == 1)
        #expect(preflight.sourceConfirmedCommitmentCount == 1)
        #expect(preflight.hasWarnings)
        #expect(MeetingMergePreflightSummary(
            targetID: earlier.id, sourceID: later.id, targetTitle: "", sourceTitle: "", gapSeconds: 0,
            sourceHasCaptureReport: true).hasWarnings)
        #expect(MeetingMergePreflightSummary(
            targetID: earlier.id, sourceID: later.id, targetTitle: "", sourceTitle: "", gapSeconds: 0,
            sourceOpenActionItemCount: 1).hasWarnings)
    }

    @Test
    func aThirdPartMeasuresItsGapFromTheRealEnd() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store, earlier: .removed, later: .removed)
        let third = Meeting(
            title: "Sync", startedAt: Self.base.addingTimeInterval(300), endedAt: Self.base.addingTimeInterval(360))
        // Starts after the joined timeline ends, but while the later part was running.
        let inside = Meeting(
            title: "Sync", startedAt: Self.base.addingTimeInterval(200), endedAt: Self.base.addingTimeInterval(230))
        for meeting in [third, inside] {
            try await store.save(meeting)
            try await store.recordRemovedAudio(of: meeting)
        }
        try await store.commitMerge(earlier, later, joinedDuration: 120, at: Self.base.addingTimeInterval(600))

        let merged = try #require(try await store.liveMeeting(earlier.id))
        #expect(merged.endedAt == Self.base.addingTimeInterval(120))
        #expect(merged.lastSessionEndedAt == later.endedAt)
        let gap = try await store.mergePreflightSummary(
            firstID: merged.id, secondID: third.id, syncExposure: .meetings([])).gapSeconds
        #expect(gap == 60)
        let inputs = try #require(try await store.mergeCandidateInputs(around: earlier.id, syncExposure: .meetings([])))
        #expect(inputs.subject.endedAt == later.endedAt)
        #expect(MeetingMergeTimeline.canonicalPair(merged, inside) == nil)
        await expectRefusal(.overlappingMeetings) {
            try await store.commitMerge(merged, inside, at: Self.base.addingTimeInterval(700))
        }
    }
}
