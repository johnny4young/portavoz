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

    func preflightError(_ first: Meeting, _ second: Meeting) async -> MergeMeetingsError? {
        do {
            _ = try await mergePreflightSummary(firstID: first.id, secondID: second.id)
            return nil
        } catch {
            return MergeMeetings.mapStorageError(error) as? MergeMeetingsError
        }
    }

    func commitMerge(
        _ first: Meeting, _ second: Meeting, joinedDuration: TimeInterval? = nil, at timestamp: Date
    ) async throws {
        _ = try await mergeMeeting(MeetingMergeCommitRequest(
            sourceID: second.id, targetID: first.id, offsetSeconds: 60, mergedAudioDuration: joinedDuration,
            newAudioDirectory: nil, audioAssets: [],
            expectedTargetRevision: first.transcriptRevision, expectedSourceRevision: second.transcriptRevision,
            timestamp: timestamp))
    }

    func suggestedMerge(around meeting: Meeting) async throws -> MeetingMergeCandidate? {
        guard let inputs = try await mergeCandidateInputs(around: meeting.id) else { return nil }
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

    private func pair(in store: MeetingStore, earlier: LocalAudio, later: LocalAudio) async throws -> (Meeting, Meeting) {
        var saved: [Meeting] = []
        for (offset, audio) in [(0.0, earlier), (180.0, later)] {
            let id = MeetingID()
            let meeting = Meeting(
                id: id, title: "Sync", startedAt: Self.base.addingTimeInterval(offset),
                endedAt: Self.base.addingTimeInterval(offset + 60),
                audioDirectory: audio == .folder ? "Audio/\(id.rawValue.uuidString)" : nil)
            try await store.save(meeting)
            try await store.save([TranscriptSegment(
                meetingID: id, channel: .microphone, text: "Texto de prueba", startTime: 0, endTime: 5, isFinal: true)])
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
            _ = try await store.admitMeetingMerge(targetID: earlier.id, sourceID: later.id)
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

    @Test
    func allowsLegacyFoldersThatHaveNoAssetRows() async throws {
        let store = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: store, earlier: .folder, later: .folder)
        #expect(try await store.suggestedMerge(around: later) != nil)
        #expect(await store.preflightError(earlier, later) == nil)
        _ = try await store.admitMeetingMerge(targetID: earlier.id, sourceID: later.id)
    }

    @Test
    func anotherMacCannotMergeWhatItOnlyReceivedAsText() async throws {
        let recorder = try MeetingStore.inMemory()
        let peer = try MeetingStore.inMemory()
        let (earlier, later) = try await pair(in: recorder, earlier: .folder, later: .folder)
        try await recorder.sendMeetings(to: peer)

        #expect(try await peer.liveMeeting(earlier.id)?.audioDirectory == nil)
        #expect(try await peer.suggestedMerge(around: later) == nil)
        #expect(await peer.preflightError(earlier, later) == .audioMayBeElsewhere)
        await expectRefusal(.audioMayBeElsewhere) {
            try await peer.commitMerge(earlier, later, at: Self.base.addingTimeInterval(600))
        }
        #expect(try await recorder.suggestedMerge(around: later) != nil)
        #expect(await recorder.preflightError(earlier, later) == nil)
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

        let preflight = try await store.mergePreflightSummary(firstID: earlier.id, secondID: later.id)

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
        let peer = try MeetingStore.inMemory()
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
        #expect(try await store.mergePreflightSummary(firstID: merged.id, secondID: third.id).gapSeconds == 60)
        let inputs = try #require(try await store.mergeCandidateInputs(around: earlier.id))
        #expect(inputs.subject.endedAt == later.endedAt)
        #expect(MeetingMergeTimeline.canonicalPair(merged, inside) == nil)
        await expectRefusal(.overlappingMeetings) {
            try await store.commitMerge(merged, inside, at: Self.base.addingTimeInterval(700))
        }

        // A peer keeps the real end when an older version sends the meeting without it.
        try await store.sendMeetings(to: peer)
        #expect(try await peer.liveMeeting(earlier.id)?.lastSessionEndedAt == later.endedAt)
        try await store.database.write { db in
            try db.execute(sql: "UPDATE meeting SET lastSessionEndedAt = NULL, title = 'Renamed'")
        }
        try await store.sendMeetings(to: peer)
        #expect(try await peer.liveMeeting(earlier.id)?.title == "Renamed")
        #expect(try await peer.liveMeeting(earlier.id)?.lastSessionEndedAt == later.endedAt)
    }
}

/// The Spotlight and Siri exclusion follows the latest choice across Macs.
@Suite
struct SystemIndexExclusionSyncTests {
    private static let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func syncedPair() async throws -> (MeetingStore, MeetingStore, Meeting) {
        let first = try MeetingStore.inMemory()
        let second = try MeetingStore.inMemory()
        let meeting = Meeting(title: "HR review", startedAt: Self.base)
        try await first.save(meeting)
        try await first.sendMeetings(to: second)
        return (first, second, meeting)
    }

    @Test
    func theLatestChoiceReachesTheOtherMac() async throws {
        let (first, second, meeting) = try await syncedPair()
        try await first.setExcludeFromSystemIndex(true, for: meeting.id, at: Self.base.addingTimeInterval(10))
        try await first.sendMeetings(to: second)
        #expect(try await second.liveMeeting(meeting.id)?.excludeFromSystemIndex == true)

        try await second.setExcludeFromSystemIndex(false, for: meeting.id, at: Self.base.addingTimeInterval(20))
        try await second.sendMeetings(to: first)
        #expect(try await first.liveMeeting(meeting.id)?.excludeFromSystemIndex == false)
    }

    @Test
    func aPeerThatOmitsTheChoiceNeverTurnsItOff() async throws {
        let (first, second, meeting) = try await syncedPair()
        try await second.setExcludeFromSystemIndex(true, for: meeting.id, at: Self.base.addingTimeInterval(10))
        var renamed = meeting
        renamed.title = "Renamed elsewhere"
        try await first.save(renamed)
        let change = try #require(try await first.pendingMeetingSyncChanges().first)
        let envelope = try await first.meetingSyncEnvelope(for: change, sourceDeviceID: UUID())
        let encoded = try MeetingSyncEnvelopeCodec.encode(envelope)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("systemIndexExclusionChangedAt"))
        for pending in try await second.pendingMeetingSyncChanges() { try await second.acknowledgeMeetingSync(pending) }

        _ = try await second.applyRemoteMeetingSyncEnvelope(MeetingSyncEnvelopeCodec.decode(encoded))

        let stored = try await second.liveMeeting(meeting.id)
        #expect(stored?.title == renamed.title)
        #expect(stored?.excludeFromSystemIndex == true)
    }

    @Test
    func aPendingLocalEditStillCarriesANewerExclusion() async throws {
        let (first, second, meeting) = try await syncedPair()
        var renamed = meeting
        renamed.title = "Pending rename"
        try await second.save(renamed)
        try await first.setExcludeFromSystemIndex(true, for: meeting.id, at: Self.base.addingTimeInterval(10))
        try await first.sendMeetings(to: second)

        #expect(try await second.liveMeeting(meeting.id)?.title == renamed.title)
        #expect(try await second.liveMeeting(meeting.id)?.excludeFromSystemIndex == true)
        try await second.sendMeetings(to: first)
        #expect(try await first.liveMeeting(meeting.id)?.title == renamed.title)
        #expect(try await first.liveMeeting(meeting.id)?.excludeFromSystemIndex == true)
    }

    @Test
    func aTieStaysPrivateAndAnOlderChoiceLoses() {
        func choice(_ excluded: Bool, _ seconds: TimeInterval?) -> SystemIndexExclusion {
            SystemIndexExclusion(Meeting(
                title: "", startedAt: Self.base, excludeFromSystemIndex: excluded,
                systemIndexExclusionChangedAt: seconds.map(Self.base.addingTimeInterval)))
        }
        #expect(choice(true, 5).resolved(over: choice(false, 5)) == choice(true, 5))
        #expect(choice(false, 5).resolved(over: choice(true, 5)) == choice(true, 5))
        #expect(choice(true, 4).resolved(over: choice(false, 5)) == choice(false, 5))
        #expect(choice(false, 6).resolved(over: choice(true, nil)) == choice(false, 6))
        #expect(choice(false, nil).resolved(over: choice(true, nil)) == choice(true, nil))
        #expect(choice(true, nil).resolved(over: nil) == choice(true, nil))
    }

    @Test
    func upgradingDatesTheExclusionsThatAlreadyExist() throws {
        let database = try DatabaseQueue()
        let migrator = StorageSchema.migrator()
        try migrator.migrate(database, upTo: "v74")
        try database.write { db in
            for excluded in [true, false] {
                try db.execute(
                    sql: """
                        INSERT INTO meeting (id, title, startedAt, retention, visibility, lifecycleState,
                            transcriptRevision, excludeFromSystemIndex, createdAt, updatedAt)
                        VALUES (?, ?, ?, 'keep', 'private', 'ready', 0, ?, ?, ?)
                        """,
                    arguments: [UUID().uuidString, "\(excluded)", Self.base, excluded, Self.base, Self.base])
            }
        }
        try migrator.migrate(database)
        let dated = try database.read { db in
            try String.fetchAll(db, sql: "SELECT title FROM meeting WHERE systemIndexExclusionChangedAt = updatedAt")
        }
        #expect(dated == ["true"])
    }
}
