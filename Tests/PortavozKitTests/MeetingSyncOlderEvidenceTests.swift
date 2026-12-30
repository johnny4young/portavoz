import ApplicationKit
import Foundation
import IntegrationsKit
import PortavozCore
import XCTest

@testable import StorageKit

/// Evidence keeps the transcript revision it was written from. Trimming the
/// tail raises the meeting's revision and leaves that evidence behind, so the
/// receiving Mac must store the older revision instead of refusing the meeting.
final class MeetingSyncOlderEvidenceTests: XCTestCase {
    func testMeetingWithOlderEvidenceAppliesToAMacThatNeverHadIt() async throws {
        for kind in EvidenceKind.allCases {
            let source = try MeetingStore.inMemory()
            let seed = try await seedMeeting(kind, in: source)
            try await trimTail(seed, in: source)
            let destination = try MeetingStore.inMemory()

            await assertApplies(try await latestEnvelope(in: source), to: destination, kind)

            try await assertStaleEvidence(kind, seed, in: source)
            try await assertStaleEvidence(kind, seed, in: destination)
        }
    }

    func testTrimAppliesToAMacThatAlreadyHasTheMeeting() async throws {
        for kind in EvidenceKind.allCases {
            let source = try MeetingStore.inMemory()
            let seed = try await seedMeeting(kind, in: source)
            let destination = try MeetingStore.inMemory()
            await assertApplies(try await latestEnvelope(in: source), to: destination, kind)
            try await acknowledgeAll(in: source)
            try await trimTail(seed, in: source)
            let trimmed = try await latestEnvelope(in: source)

            await assertApplies(trimmed, to: destination, kind)
            await assertApplies(trimmed, to: destination, kind)

            try await assertStaleEvidence(kind, seed, in: destination)
            let pending = try await destination.pendingMeetingSyncChanges()
            XCTAssertTrue(pending.isEmpty, "\(kind)")
        }
    }

    func testEvidenceFromARevisionTheMeetingNeverHadIsRefused() async throws {
        for kind in EvidenceKind.allCases {
            let source = try MeetingStore.inMemory()
            let seed = try await seedMeeting(kind, in: source)
            try await trimTail(seed, in: source)
            let envelope = try await latestEnvelope(in: source)
            for revision in [2, -1] {
                let destination = try MeetingStore.inMemory()
                let malformed = try replacingEvidenceRevision(in: envelope, with: revision)
                do {
                    _ = try await destination.applyRemoteMeetingSyncEnvelope(malformed)
                    XCTFail("\(kind) evidence from revision \(revision) was accepted")
                } catch let error as StorageError {
                    switch error {
                    case .invalidSummaryClaim, .invalidGenerationRun: break
                    default: XCTFail("\(kind) at \(revision): unexpected \(error)")
                    }
                }
                let detail = try await destination.detail(seed.meeting.id)
                XCTAssertNil(detail, "\(kind)")
            }
        }
    }

    func testLocalWritesStillRequireTheCurrentRevision() async throws {
        for kind in EvidenceKind.allCases {
            let store = try MeetingStore.inMemory()
            let seed = try await seedMeeting(kind, in: store)
            try await trimTail(seed, in: store)
            do {
                try await saveEvidence(kind, revision: 0, seed: seed, in: store)
                XCTFail("a local save accepted older \(kind) evidence")
            } catch let error as StorageError {
                switch error {
                case .invalidSummaryClaim, .invalidGenerationRun: break
                default: XCTFail("\(kind): unexpected \(error)")
                }
            }
        }
    }

    func testRenamingASpeakerRewritesAnOlderSummaryOnBothMacs() async throws {
        for kind in EvidenceKind.summaryKinds {
            for (mac, seed, store) in try await trimmedPair(kind) {
                do {
                    let version = try await ApplySpeakerRenameToSummary(store: store)
                        .execute(meetingID: seed.meeting.id, from: "Ana", to: "Bea")
                    XCTAssertEqual(version, 2, "\(kind) on \(mac)")
                } catch {
                    XCTFail("\(kind) on \(mac): \(error)")
                }
                let markdown = try await store.summary(seed.meeting.id)?.draft.markdown
                XCTAssertEqual(markdown?.contains("Bea ships"), true, "\(kind) on \(mac)")
                try await assertStaleEvidence(kind, seed, in: store)
            }
        }
    }

    func testUndoingAnAutomaticNameRewritesAnOlderSummaryOnBothMacs() async throws {
        for kind in EvidenceKind.summaryKinds {
            for (mac, seed, store) in try await trimmedPair(kind) {
                let write = try await store.applyAutomaticSpeakerName(SpeakerNameProposal(
                    meetingID: seed.meeting.id, speakerID: seed.speaker.id, speakerLabel: "S1",
                    name: "Ana", source: .voice, evidence: "Ana", state: .applied, createdAt: Date()))
                guard case .applied = write else { return XCTFail("\(kind) on \(mac): \(write)") }
                do {
                    let undo = try await store.undoAutomaticSpeakerName(
                        meetingID: seed.meeting.id,
                        speakerID: seed.speaker.id,
                        summaryRewrite: { draft, applied in
                            SummarySpeakerRename.renamed(draft, from: applied.name, to: applied.speakerLabel)
                        })
                    guard case .undone(_, summaryVersion: 2) = undo else {
                        return XCTFail("\(kind) on \(mac): \(undo)")
                    }
                } catch {
                    XCTFail("\(kind) on \(mac): \(error)")
                }
                let detail = try await store.detail(seed.meeting.id)
                XCTAssertNil(detail?.speakers.first?.displayName, "\(kind) on \(mac)")
                let markdown = try await store.summary(seed.meeting.id)?.draft.markdown
                XCTAssertEqual(markdown?.contains("S1 ships"), true, "\(kind) on \(mac)")
                try await assertStaleEvidence(kind, seed, in: store)
            }
        }
    }

    // MARK: - Fixture

    private enum EvidenceKind: CaseIterable {
        case claim, decision, section, actionItem, companionCard

        static let summaryKinds = allCases.filter { $0 != .companionCard }
    }

    private struct Seed {
        let meeting: Meeting
        let speaker: Speaker
        let segment: TranscriptSegment
    }

    private func seedMeeting(_ kind: EvidenceKind, in store: MeetingStore) async throws -> Seed {
        let start = Date(timeIntervalSince1970: 1_784_300_000)
        let meeting = Meeting(
            title: "Silent tail",
            startedAt: start,
            endedAt: start.addingTimeInterval(600))
        let speaker = Speaker(meetingID: meeting.id, label: "S1")
        let segment = TranscriptSegment(
            meetingID: meeting.id,
            speakerID: speaker.id,
            channel: .system,
            text: "We ship on Friday",
            startTime: 0,
            endTime: 2,
            isFinal: true)
        try await store.save(meeting)
        try await store.save([speaker])
        try await store.save([segment])
        let seed = Seed(meeting: meeting, speaker: speaker, segment: segment)
        try await saveEvidence(kind, revision: nil, seed: seed, in: store)
        return seed
    }

    private func saveEvidence(
        _ kind: EvidenceKind,
        revision: Int?,
        seed: Seed,
        in store: MeetingStore
    ) async throws {
        let ids = [seed.segment.id]
        if kind == .companionCard {
            let cardID = UUID()
            try await store.save([CompanionCard(
                id: cardID,
                question: "When do we ship?",
                answer: "On Friday.",
                kind: .context,
                source: "on-device",
                askedAt: 2,
                evidence: CompanionCardEvidence(
                    cardID: cardID,
                    sourceTranscriptRevision: revision,
                    questionSegmentIDs: ids,
                    answerSegmentIDs: ids))], for: seed.meeting.id)
            return
        }
        let item = ActionItem(text: "Ship it")
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: seed.meeting.id,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: "## Summary\nShipping\n\n## Decisions\n- Ana ships on Friday.",
            actionItems: [item],
            claims: kind == .claim ? [SummaryClaim(
                kind: .overview,
                sourceTranscriptRevision: revision,
                evidenceSegmentIDs: ids)] : [],
            decisionEvidence: kind == .decision ? [SummaryDecisionEvidence(
                sectionOrdinal: 1,
                bulletOrdinal: 0,
                sourceTranscriptRevision: revision,
                evidenceSegmentIDs: ids)] : [],
            sectionEvidence: kind == .section ? [SummarySectionEvidence(
                sectionOrdinal: 1,
                bulletOrdinal: 0,
                sourceTranscriptRevision: revision,
                evidenceSegmentIDs: ids)] : [],
            actionItemEvidence: kind == .actionItem ? [SummaryActionItemEvidence(
                actionItemID: item.id,
                sourceTranscriptRevision: revision,
                evidenceSegmentIDs: ids)] : []))
    }

    /// The Mac that trimmed the meeting and one that received it through sync.
    private func trimmedPair(
        _ kind: EvidenceKind
    ) async throws -> [(mac: String, seed: Seed, store: MeetingStore)] {
        let source = try MeetingStore.inMemory()
        let seed = try await seedMeeting(kind, in: source)
        try await trimTail(seed, in: source)
        let destination = try MeetingStore.inMemory()
        await assertApplies(try await latestEnvelope(in: source), to: destination, kind)
        return [("source", seed, source), ("destination", seed, destination)]
    }

    private func trimTail(_ seed: Seed, in store: MeetingStore) async throws {
        try await store.trimMeetingTail(
            meetingID: seed.meeting.id,
            expectedTranscriptRevision: 0,
            cutoff: 60)
    }

    private func latestEnvelope(in store: MeetingStore) async throws -> MeetingSyncEnvelope {
        let pending = try await store.pendingMeetingSyncChanges()
        let envelope = try await store.meetingSyncEnvelope(
            for: XCTUnwrap(pending.first),
            sourceDeviceID: UUID())
        return try MeetingSyncEnvelopeCodec.decode(MeetingSyncEnvelopeCodec.encode(envelope))
    }

    private func acknowledgeAll(in store: MeetingStore) async throws {
        for change in try await store.pendingMeetingSyncChanges() {
            try await store.acknowledgeMeetingSync(change)
        }
    }

    private func replacingEvidenceRevision(
        in envelope: MeetingSyncEnvelope,
        with revision: Int
    ) throws -> MeetingSyncEnvelope {
        let json = try XCTUnwrap(String(
            data: MeetingSyncEnvelopeCodec.encode(envelope), encoding: .utf8))
        let replaced = json.replacingOccurrences(
            of: "\"sourceTranscriptRevision\":0",
            with: "\"sourceTranscriptRevision\":\(revision)")
        XCTAssertNotEqual(json, replaced)
        return try MeetingSyncEnvelopeCodec.decode(Data(replaced.utf8))
    }

    private func assertApplies(
        _ envelope: MeetingSyncEnvelope,
        to store: MeetingStore,
        _ kind: EvidenceKind,
        line: UInt = #line
    ) async {
        do {
            let result = try await store.applyRemoteMeetingSyncEnvelope(envelope)
            XCTAssertEqual(result, .applied, "\(kind)", line: line)
        } catch {
            XCTFail("\(kind): \(error)", line: line)
        }
    }

    private func assertStaleEvidence(
        _ kind: EvidenceKind,
        _ seed: Seed,
        in store: MeetingStore,
        line: UInt = #line
    ) async throws {
        guard let detail = try await store.detail(seed.meeting.id) else {
            return XCTFail("\(kind): the meeting is missing", line: line)
        }
        let revision = detail.meeting.transcriptRevision
        XCTAssertEqual(revision, 1, "\(kind)", line: line)
        let segments = detail.segments
        let draft = try await store.summary(seed.meeting.id)?.draft
        let source: Int?
        let status: TranscriptEvidenceStatus?
        switch kind {
        case .claim:
            let evidence = draft?.claims.first
            source = evidence?.sourceTranscriptRevision
            status = evidence?.resolveEvidence(currentTranscriptRevision: revision, segments: segments).status
        case .decision:
            let evidence = draft?.decisionEvidence.first
            source = evidence?.sourceTranscriptRevision
            status = evidence?.resolveEvidence(currentTranscriptRevision: revision, segments: segments).status
        case .section:
            let evidence = draft?.sectionEvidence.first
            source = evidence?.sourceTranscriptRevision
            status = evidence?.resolveEvidence(currentTranscriptRevision: revision, segments: segments).status
        case .actionItem:
            let evidence = draft?.actionItemEvidence.first
            source = evidence?.sourceTranscriptRevision
            status = evidence?.resolveEvidence(currentTranscriptRevision: revision, segments: segments).status
        case .companionCard:
            let evidence = try await store.companionCards(for: seed.meeting.id).first?.evidence
            source = evidence?.sourceTranscriptRevision
            status = evidence?.resolveQuestion(currentTranscriptRevision: revision, segments: segments).status
        }
        XCTAssertEqual(source, 0, "\(kind)", line: line)
        XCTAssertEqual(status, .stale, "\(kind)", line: line)
    }
}
