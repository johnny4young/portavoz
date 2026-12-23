import Foundation
import GRDB
import PortavozCore

/// Only the Mac that holds the audio raises a transcript revision, so for a
/// merged meeting it orders the copies: a lower one was written before the merge.
extension MeetingSyncAggregate {
    func predatesMerge(in other: MeetingSyncAggregate) -> Bool {
        other.meeting.value.lastSessionEndedAt != nil
            && meeting.value.transcriptRevision < other.meeting.value.transcriptRevision
    }

    /// The merged meeting with what a person changed in a copy that never saw
    /// the merge: its title, names, notes, to-dos and corrections. Nothing the
    /// merge brought in is replaced or removed.
    func keepingEdits(of stale: MeetingSyncAggregate) -> MeetingSyncAggregate {
        var root = meeting.value
        root.title = stale.meeting.value.title
        let exclusion = SystemIndexExclusion(stale.meeting.value).resolved(over: SystemIndexExclusion(root))
        root.excludeFromSystemIndex = exclusion.isExcluded
        root.systemIndexExclusionChangedAt = exclusion.changedAt
        let speakerIDs = Set(speakers.map(\.value.id))
        let toDos = Dictionary(
            stale.summaries.flatMap(\.actionItems).map { ($0.value.id, $0) }, uniquingKeysWith: { first, _ in first })
        let knownCorrections = Set(transcriptCorrections.map(\.id))
        return MeetingSyncAggregate(
            meeting: MeetingSyncTimed(
                value: root, createdAt: meeting.createdAt, updatedAt: max(meeting.updatedAt, stale.meeting.updatedAt)),
            speakers: Self.newest(speakers, stale.speakers, id: \.id),
            segments: Self.newest(segments, stale.segments, id: \.id) {
                $0.speakerID.map { speakerIDs.contains($0) } ?? true
            },
            summaries: summaries.map { $0.withCompletion(from: toDos) },
            contextItems: Self.newest(contextItems, stale.contextItems, id: \.id)
                + stale.contextItems.filter { note in !contextItems.contains { $0.value.id == note.value.id } },
            companionCards: companionCards,
            transcriptCorrections: transcriptCorrections
                + stale.transcriptCorrections.filter { !knownCorrections.contains($0.id) })
    }

    func hasEveryCorrection(of other: MeetingSyncAggregate) -> Bool {
        Set(other.transcriptCorrections.map(\.id)).isSubset(of: transcriptCorrections.map(\.id))
    }

    private static func newest<Value, ID: Hashable>(
        _ current: [MeetingSyncTimed<Value>],
        _ stale: [MeetingSyncTimed<Value>],
        id: KeyPath<Value, ID>,
        where isUsable: (Value) -> Bool = { _ in true }
    ) -> [MeetingSyncTimed<Value>] {
        let edits = Dictionary(stale.map { ($0.value[keyPath: id], $0) }, uniquingKeysWith: { first, _ in first })
        return current.map { row in
            guard let edit = edits[row.value[keyPath: id]], edit.updatedAt > row.updatedAt, isUsable(edit.value)
            else { return row }
            return edit
        }
    }
}

private extension MeetingSyncSummary {
    /// Everything else in a published summary is immutable.
    func withCompletion(from edits: [UUID: MeetingSyncTimed<ActionItem>]) -> MeetingSyncSummary {
        MeetingSyncSummary(
            id: id, meetingID: meetingID, recipeID: recipeID, language: language, markdown: markdown,
            version: version, fingerprint: fingerprint, createdAt: createdAt,
            actionItems: actionItems.map { item in
                guard let edit = edits[item.value.id], edit.updatedAt > item.updatedAt else { return item }
                var value = item.value
                value.isDone = edit.value.isDone
                return MeetingSyncTimed(value: value, createdAt: item.createdAt, updatedAt: edit.updatedAt)
            },
            claims: claims, decisionEvidence: decisionEvidence, sectionEvidence: sectionEvidence,
            actionItemEvidence: actionItemEvidence)
    }
}

extension MeetingStore {
    /// Two copies of one meeting met, and only one of them has the merge. The
    /// result keeps it and stays unsent, so every Mac ends up with it. Nil when
    /// the copies are not in that relation, or when a correction that only the
    /// unmerged copy has needs the user's decision.
    static func rebaseOntoMerge(
        _ remote: MeetingSyncAggregate,
        hasPendingChange: Bool,
        in db: Database
    ) throws -> MeetingSyncRemoteApplyResult? {
        let meetingID = remote.meeting.value.id
        guard let local = try meetingSyncAggregate(meetingID: meetingID, includingDeleted: true, in: db)
        else { return nil }
        if remote.predatesMerge(in: local) {
            if hasPendingChange {
                // The unsent local copy replaces the peer's, merge included.
                guard local.hasEveryCorrection(of: remote) else { return nil }
            } else {
                try replaceWithRemoteMeetingSyncAggregate(local.keepingEdits(of: remote), in: db)
            }
        } else if hasPendingChange, local.predatesMerge(in: remote) {
            guard remote.hasEveryCorrection(of: local) else { return nil }
            try replaceWithRemoteMeetingSyncAggregate(remote.keepingEdits(of: local), in: db)
        } else {
            return nil
        }
        guard let state = try MeetingSyncStateRecord.fetchOne(db, key: meetingID.rawValue.uuidString),
              state.localGeneration > state.acknowledgedGeneration
        else { throw StorageError.invalidSyncState("a rebased merge must stay unsent") }
        return .localChangePending(generation: state.localGeneration)
    }
}
