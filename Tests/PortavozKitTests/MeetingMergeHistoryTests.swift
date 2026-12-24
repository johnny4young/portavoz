import ApplicationKit
import Foundation
import GRDB
import PortavozCore
import Testing

@testable import StorageKit

/// Confirmed Radar items and topics follow the later meeting into the merged one.
@Suite
struct MeetingMergeHistoryTests {
    @Test
    func confirmedHistoryMovesWithItsEvidence() async throws {
        let fixture = try await HistoryFixture()
        try await fixture.projectGraph()
        let before = try await fixture.fingerprint()

        try await fixture.merge()

        try await fixture.expectEverythingRelinked()
        #expect(try await fixture.fingerprint() == before)
        let store = fixture.store
        let revision = try #require(try await store.liveMeeting(fixture.earlier.id)).transcriptRevision
        let commitment = try await store.commitmentContinuityEnvelope(for: fixture.commitmentID)
        #expect(commitment.sources.map(\.meetingID) == [fixture.earlier.id])
        #expect(commitment.sources.map(\.transcriptRevision) == [revision])
        #expect(commitment.events.last?.evidence?.meetingID == fixture.earlier.id)
        let note = try #require(try await store.contextItems(for: fixture.earlier.id).first { $0.content == "Pedir acceso" })
        let fromNote = try await store.commitmentContinuityEnvelope(for: fixture.noteCommitmentID)
        #expect(fromNote.sources.map(\.contextItemID) == [note.id])
        #expect(try await store.decisionContinuity(for: fixture.decisionID).sources.map(\.availability) == [.current])
        let question = try await store.meetingQuestionContinuity(for: fixture.questionID)
        #expect(question.events.map(\.evidence.meetingID) == [fixture.earlier.id])
        #expect(try await store.database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meetingMergeRelink")
        } == 0)
    }

    @Test
    func historyOfTheMeetingThatKeepsItsIdentityStaysCurrent() async throws {
        let fixture = try await HistoryFixture(onEarlier: true)
        let before = try await fixture.fingerprint()

        try await fixture.merge()

        try await fixture.expectEverythingRelinked()
        #expect(try await fixture.fingerprint() == before)
        #expect(try await fixture.revisions() == [1])
        let store = fixture.store
        #expect(try await store.decisionContinuity(for: fixture.decisionID).sources.map(\.availability) == [.current])
    }

    @Test(arguments: [true, false])
    func aCorrectedLineNeverBecomesCurrentEvidence(onEarlier: Bool) async throws {
        let fixture = try await HistoryFixture(onEarlier: onEarlier)
        let owner = onEarlier ? fixture.earlier : fixture.later
        let store = fixture.store
        let cited = try #require(try await store.detail(owner.id)).segments
        for segment in cited {
            _ = try await store.appendTranscriptCorrection(TranscriptCorrectionEvent(
                meetingID: owner.id, baseTranscriptRevision: owner.transcriptRevision,
                targetSegmentIDs: [segment.id], kind: .replaceText(text: "Texto corregido", language: "es"),
                sourceDeviceID: UUID(), createdAt: owner.startedAt))
        }

        try await fixture.merge()

        // Topic links cite a decision, not a line.
        #expect(try await fixture.revisions(except: "decisionTopicLinkSource") == [owner.transcriptRevision])
        #expect(try await store.decisionContinuity(for: fixture.decisionID).sources.map(\.availability) == [.stale])
    }

    @Test
    func evidenceThatWasAlreadyStaleKeepsItsOldRevision() async throws {
        let fixture = try await HistoryFixture()
        var later = fixture.later
        later.transcriptRevision += 1
        try await fixture.store.save(later)

        try await fixture.merge(sourceRevision: later.transcriptRevision)

        let source = try #require(try await fixture.store.commitmentContinuityEnvelope(for: fixture.commitmentID).sources.first)
        #expect(source.meetingID == fixture.earlier.id)
        #expect(source.transcriptRevision == fixture.later.transcriptRevision)
    }

    @Test
    func aStaleRevisionNeverMatchesTheMergedOneByChance() async throws {
        let fixture = try await HistoryFixture(laterRevision: 1)
        var later = fixture.later
        later.transcriptRevision = 2
        try await fixture.store.save(later)

        try await fixture.merge(sourceRevision: 2)

        let merged = try #require(try await fixture.store.liveMeeting(fixture.earlier.id))
        #expect(try await fixture.revisions() == [1])
        #expect(merged.transcriptRevision > 2)
    }

    @Test
    func theMemoryGraphFollowsTheMovedItems() async throws {
        let fixture = try await HistoryFixture()
        try await fixture.projectGraph()

        try await fixture.merge()
        try await fixture.projectGraph()

        try await fixture.store.database.read { db in
            for table in ["Topic", "Decision", "Commitment", "Question", "Blocker"] {
                let meetings = try String.fetchAll(
                    db, sql: "SELECT DISTINCT meetingID FROM meetingMemoryGraphMeeting\(table)")
                #expect(meetings == [fixture.earlier.id.rawValue.uuidString], "\(table)")
            }
        }
    }

    @Test
    func historyStaysImmutableOutsideAMerge() async throws {
        let fixture = try await HistoryFixture()
        let target = fixture.earlier.id.rawValue.uuidString
        try await fixture.store.database.write { db in
            for history in MeetingMergeHistory.all {
                #expect(throws: DatabaseError.self, "\(history.table)") {
                    try db.execute(sql: "UPDATE \(history.table) SET \(history.meetingColumn) = ?", arguments: [target])
                }
                if let evidence = history.evidence {
                    #expect(throws: DatabaseError.self, "\(evidence.table)") {
                        try db.execute(sql: "UPDATE \(evidence.table) SET segmentID = ?", arguments: [UUID().uuidString])
                    }
                }
            }
            // Even during a merge, only a mapped identity may change.
            try db.execute(sql: "INSERT INTO meetingMergeRelink (oldID, newID) VALUES ('a', 'b')")
            for history in MeetingMergeHistory.all {
                #expect(throws: DatabaseError.self, "\(history.table)") {
                    try db.execute(sql: "UPDATE \(history.table) SET \(history.meetingColumn) = ?", arguments: [target])
                }
            }
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: "UPDATE commitmentSource SET firstSeenAt = '2020-01-01 00:00:00.000'")
            }
            try db.execute(sql: "DELETE FROM meetingMergeRelink")
        }
    }

    /// The first sync after a merge: the other Mac never had either part.
    @Test(arguments: [true, false])
    func anotherMacReceivesTheMergedMeetingInEitherArrivalOrder(targetFirst: Bool) async throws {
        let fixture = try await HistoryFixture()
        let peer = try MeetingStore.inMemory()
        try await fixture.merge()

        let changes = try await fixture.store.pendingMeetingSyncChanges()
        let ordered = changes.sorted { first, _ in (first.meetingID == fixture.earlier.id) == targetFirst }
        #expect(ordered.count == 2)
        for change in ordered {
            _ = try await peer.applyRemoteMeetingSyncEnvelope(
                fixture.store.meetingSyncEnvelope(for: change, sourceDeviceID: UUID()))
            try await fixture.store.acknowledgeMeetingSync(change)
        }
        #expect(try await peer.liveMeeting(fixture.later.id) == nil)
        #expect(try await peer.detail(fixture.earlier.id)?.segments.map(\.startTime) == [0, 60, 65])

        // A later edit replays the merged meeting here; the moved evidence must survive it.
        var renamed = try #require(try await peer.liveMeeting(fixture.earlier.id))
        renamed.title = "Renamed on the other Mac"
        try await peer.save(renamed)
        try await peer.sendMeetings(to: fixture.store)
        let stored = try #require(try await fixture.store.liveMeeting(fixture.earlier.id))
        #expect(stored.title == renamed.title)
        #expect(stored.lastSessionEndedAt == fixture.later.endedAt)
        try await fixture.expectEverythingRelinked()
    }

    @Test
    func aSummarizedEarlierPartReachesTheOtherMac() async throws {
        let fixture = try await HistoryFixture(onEarlier: true)
        let peer = try MeetingStore.inMemory()
        try await fixture.merge()
        try await fixture.store.sendMeetings(to: peer)
        #expect(try await peer.detail(fixture.earlier.id)?.segments.count == 3)
        let sent = try #require(try await fixture.store.summary(fixture.earlier.id)).draft
        let received = try #require(try await peer.summary(fixture.earlier.id)).draft
        #expect(received.decisionEvidence.map(\.evidenceSegmentIDs) == sent.decisionEvidence.map(\.evidenceSegmentIDs))
        // The merge raised the revision, so the evidence stays stale instead of looking current.
        #expect(received.decisionEvidence.map(\.sourceTranscriptRevision) == [fixture.earlier.transcriptRevision])
    }
}

struct HistoryFixture {
    let store: MeetingStore
    let earlier: Meeting
    let later: Meeting
    let commitmentID: CommitmentID
    let noteCommitmentID: CommitmentID
    let decisionID = DecisionID()
    let questionID = MeetingQuestionID()

    private static let base = Date(timeIntervalSince1970: 1_790_000_000)

    /// `onEarlier` confirms everything in the meeting that keeps its identity.
    init(onEarlier: Bool = false, laterRevision: Int = 0) async throws {
        store = try MeetingStore.inMemory()
        earlier = Meeting(title: "Sync", startedAt: Self.base, endedAt: Self.base.addingTimeInterval(60))
        later = Meeting(
            title: "Sync", startedAt: Self.base.addingTimeInterval(180), endedAt: Self.base.addingTimeInterval(240),
            transcriptRevision: laterRevision)
        try await store.save(earlier)
        try await store.save(later)
        for meeting in [earlier, later] { try await store.recordRemovedAudio(of: meeting) }
        let (owner, other) = onEarlier ? (earlier, later) : (later, earlier)
        let texts = [(other.id, 0.0), (owner.id, 0.0), (owner.id, 5.0)]
        let segments = texts.map { meetingID, start in
            TranscriptSegment(
                meetingID: meetingID, channel: .system, text: "Texto de prueba", startTime: start,
                endTime: start + 4, isFinal: true)
        }
        try await store.save(segments)
        let evidence = [segments[1].id, segments[2].id]
        let action = ActionItem(text: "Publicar notas")
        let observation = SummaryDecisionID()
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: owner.id, recipeID: Recipe.general.id, language: "es",
            markdown: "# Resumen\n\n## Decisiones\n- Usar el plan B", actionItems: [action],
            decisionEvidence: [SummaryDecisionEvidence(
                id: observation, sectionOrdinal: 0, bulletOrdinal: 0,
                sourceTranscriptRevision: owner.transcriptRevision, evidenceSegmentIDs: evidence)],
            actionItemEvidence: [SummaryActionItemEvidence(actionItemID: action.id, evidenceSegmentIDs: evidence)]))
        func at(_ seconds: TimeInterval) -> Date { Self.base.addingTimeInterval(1_000 + seconds) }

        let confirmed = try await store.confirmCommitment(
            CommitmentConfirmation(title: action.text, origin: .generatedActionItem(action.id)), at: at(0))
        commitmentID = confirmed.commitment.id
        _ = try await store.applyCommitmentTransition(
            .complete, to: commitmentID, sourceMeetingID: owner.id,
            evidence: CommitmentEventEvidence(
                meetingID: owner.id, sourceTranscriptRevision: owner.transcriptRevision, segmentIDs: [evidence[1]]),
            at: at(1))
        let note = ContextItem(
            meetingID: owner.id, kind: .note, content: "Pedir acceso", timestamp: 2)
        try await store.save([note])
        noteCommitmentID = try await store.confirmCommitment(
            CommitmentConfirmation(title: note.content, origin: .userNote(note.id)), at: at(2)).commitment.id
        _ = try await store.confirmDecision(DecisionConfirmation(
            decisionID: decisionID, observationID: observation, confirmedAt: at(3)))

        let topic = try await store.createTopicAndLink(TopicLinkProposal(
            meetingID: owner.id, segmentID: evidence[0], sourceTranscriptRevision: owner.transcriptRevision,
            observedLabel: "Plan B", language: "es", origin: .manual, confirmedAt: at(4)))
        _ = try await store.confirmDecisionTopicLink(DecisionTopicLinkConfirmation(
            decisionID: decisionID, topicID: topic.canonicalTopic.id, observationID: observation, confirmedAt: at(5)))
        let questionEvidence = MeetingQuestionEvidence(
            meetingID: owner.id, sourceTranscriptRevision: owner.transcriptRevision, segmentIDs: evidence)
        _ = try await store.confirmMeetingQuestion(MeetingQuestionConfirmation(
            questionID: questionID, topicID: topic.canonicalTopic.id, text: "¿Quién aprueba?",
            evidence: questionEvidence, confirmedAt: at(6)))
        _ = try await store.applyMeetingQuestionTransition(MeetingQuestionTransitionConfirmation(
            questionID: questionID, transition: .resolve, evidence: questionEvidence, confirmedAt: at(7)))
        let blockerID = DecisionCommitmentBlockerID()
        let blockerEvidence = DecisionCommitmentBlockerEvidence(
            meetingID: owner.id, sourceTranscriptRevision: owner.transcriptRevision, segmentIDs: evidence)
        _ = try await store.confirmDecisionCommitmentBlocker(DecisionCommitmentBlockerConfirmation(
            blockerID: blockerID, decisionID: decisionID, commitmentID: noteCommitmentID,
            evidence: blockerEvidence, confirmedAt: at(8)))
        for (transition, seconds) in [(DecisionCommitmentBlockerTransition.clear, 9.0), (.reopen, 10)] {
            _ = try await store.applyDecisionCommitmentBlockerTransition(DecisionBlockerTransitionConfirmation(
                blockerID: blockerID, transition: transition, evidence: blockerEvidence, confirmedAt: at(seconds)))
        }
    }

    func merge(sourceRevision: Int? = nil) async throws {
        _ = try await store.mergeMeeting(MeetingMergeCommitRequest(
            sourceID: later.id, targetID: earlier.id, offsetSeconds: 60, mergedAudioDuration: nil,
            newAudioDirectory: nil, audioAssets: [], expectedTargetRevision: earlier.transcriptRevision,
            expectedSourceRevision: sourceRevision ?? later.transcriptRevision, syncExposure: .meetings([]),
            timestamp: Self.base.addingTimeInterval(2_000)))
    }

    /// Every history table has rows, none names the later meeting, and all the
    /// evidence is a line of the merged meeting.
    func expectEverythingRelinked() async throws {
        let target = earlier.id.rawValue.uuidString
        try await store.database.read { db in
            let lines = try Set(String.fetchAll(db, sql: "SELECT id FROM segment WHERE meetingID = ?", arguments: [target]))
            for history in MeetingMergeHistory.all {
                let owners = try String.fetchAll(
                    db, sql: "SELECT \(history.meetingColumn) FROM \(history.table) WHERE \(history.meetingColumn) IS NOT NULL")
                #expect(!owners.isEmpty, "\(history.table)")
                #expect(owners.allSatisfy { $0 == target }, "\(history.table)")
                var evidence = history.evidence.map { [($0.table, "segmentID")] } ?? []
                evidence += history.copiedColumns.filter { $0 != "contextItemID" }.map { (history.table, $0) }
                for (table, column) in evidence {
                    let cited = try String.fetchAll(db, sql: "SELECT \(column) FROM \(table)")
                    #expect(!cited.isEmpty, "\(table)")
                    #expect(cited.allSatisfy(lines.contains), "\(table)")
                }
            }
        }
    }

    /// What a merge may never change: wording, status and dates of each item.
    func fingerprint() async throws -> [String] {
        try await store.database.read { db in
            try String.fetchAll(db, sql: """
                SELECT id || title || status || updatedAt FROM commitment
                UNION ALL SELECT id || kind || occurredAt FROM commitmentEvent
                UNION ALL SELECT id || kind || firstSeenAt FROM commitmentSource
                UNION ALL SELECT id || statement || status || updatedAt FROM decisionContinuity
                UNION ALL SELECT id || text || status || updatedAt FROM meetingQuestion
                UNION ALL SELECT id || status || updatedAt FROM decisionCommitmentBlocker
                ORDER BY 1
                """)
        }
    }

    /// Every revision that confirmed evidence cites, across the history tables.
    func revisions(except skipped: String = "") async throws -> Set<Int> {
        try await store.database.read { db in
            try Set(MeetingMergeHistory.all.filter { $0.table != skipped }.flatMap { history in
                try history.revisionColumn.map {
                    try Int.fetchAll(db, sql: "SELECT \($0) FROM \(history.table) WHERE \($0) IS NOT NULL"
                        + (history.copiedColumns == ["contextItemID"] ? " AND contextItemID IS NULL" : ""))
                } ?? []
            })
        }
    }

    func projectGraph() async throws {
        let owner = UUID().uuidString
        let fingerprint = MeetingMemoryGraphProjectionProfile.fingerprint
        _ = try await store.admitMeetingMemoryGraphMaintenance(targetFingerprint: fingerprint, at: Date())
        let claimed = try await store.claimMeetingMemoryGraphMaintenance(
            targetFingerprint: fingerprint, owner: owner, leaseDuration: 600, at: Date())
        let job = try #require(claimed)
        _ = try await ProjectMeetingMemoryGraph(store: store, now: { Date() }).all(job: job, owner: owner, batchSize: 256)
        _ = try await store.completeMeetingMemoryGraphMaintenance(job.id, owner: owner, at: Date())
    }
}
