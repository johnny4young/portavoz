import PortavozCore
@testable import StorageKit
import XCTest

final class OpenItemSourcesStorageTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    func testSourcesNameWhoSaidEachItemWhenAndWhoOwnsIt() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Weekly sync", startedAt: base, endedAt: base.addingTimeInterval(600))
        try await store.save(meeting)
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let marta = Speaker(meetingID: meeting.id, label: "S1", displayName: "Marta")
        try await store.save([me, marta])
        let segments = [(marta, 10.0), (me, 40.0), (marta, 90.0)].map { speaker, start in
            TranscriptSegment(
                meetingID: meeting.id, speakerID: speaker.id, channel: speaker.isMe ? .microphone : .system,
                text: "Line at \(start)", startTime: start, endTime: start + 20, isFinal: true)
        }
        try await store.save(segments)
        let asked = ActionItem(text: "Send the plan", ownerSpeakerID: me.id)
        let said = ActionItem(text: "Review the docs", ownerSpeakerID: me.id)
        let corrected = ActionItem(text: "Book the room", ownerSpeakerID: marta.id)
        let bare = ActionItem(text: "Somebody books lunch")
        let reassigned = ActionItem(text: "Share the deck", ownerSpeakerID: marta.id)
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meeting.id, recipeID: Recipe.general.id, language: "en", markdown: "Summary.",
            actionItems: [asked, said, corrected, bare, reassigned],
            actionItemEvidence: [
                SummaryActionItemEvidence(actionItemID: asked.id, evidenceSegmentIDs: [segments[0].id]),
                SummaryActionItemEvidence(actionItemID: said.id, evidenceSegmentIDs: [segments[1].id]),
                SummaryActionItemEvidence(actionItemID: corrected.id, evidenceSegmentIDs: [segments[2].id]),
                SummaryActionItemEvidence(actionItemID: reassigned.id, evidenceSegmentIDs: [segments[0].id]),
            ]))
        let due = base.addingTimeInterval(86_400)
        _ = try await store.confirmCommitment(
            CommitmentConfirmation(title: said.text, dueAt: due, origin: .generatedActionItem(said.id)), at: base)
        // Radar's assignee wins over the proposal's owner.
        _ = try await store.confirmCommitment(
            CommitmentConfirmation(title: reassigned.text, assignee: .me, origin: .generatedActionItem(reassigned.id)),
            at: base)
        // Attribution follows the corrected transcript, like the voice strip.
        _ = try await store.appendTranscriptCorrections([
            TranscriptCorrectionEvent(
                meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
                targetSegmentIDs: [segments[2].id], kind: .changeSpeaker(me.id),
                sourceDeviceID: UUID(), createdAt: base),
        ])

        let sources = try await store.openItemSources(
            for: [asked.id, said.id, corrected.id, bare.id, reassigned.id, UUID()])

        XCTAssertEqual(sources.count, 5, "an unknown item has no source")
        let askedSource = try XCTUnwrap(sources[asked.id])
        XCTAssertEqual(askedSource.saidBy?.displayName, "Marta")
        XCTAssertNil(askedSource.owner, "a proposal names only a voice linked to a person")
        XCTAssertEqual(askedSource.time, 10)
        XCTAssertNil(askedSource.dueAt, "only a confirmed commitment carries a due date")

        let saidSource = try XCTUnwrap(sources[said.id])
        XCTAssertTrue(saidSource.ownerSaidIt)
        XCTAssertEqual(saidSource.time, 40)
        XCTAssertEqual(saidSource.dueAt, due)
        XCTAssertNil(saidSource.owner, "confirmed unassigned, as Radar shows it")

        // The owner was read off the line's speaker, so fixing the speaker moves both.
        XCTAssertEqual(sources[corrected.id]?.saidBy?.isMe, true)
        XCTAssertNil(sources[corrected.id]?.owner, "the fixed speaker is you, not linked to a person")

        let reassignedSource = try XCTUnwrap(sources[reassigned.id])
        XCTAssertEqual(reassignedSource.owner?.isMe, true)
        XCTAssertEqual(reassignedSource.saidBy?.displayName, "Marta")
        XCTAssertFalse(reassignedSource.ownerSaidIt)

        let bareSource = try XCTUnwrap(sources[bare.id])
        XCTAssertNil(bareSource.saidBy)
        XCTAssertNil(bareSource.time)
        XCTAssertNil(bareSource.owner)
        let none = try await store.openItemSources(for: [])
        XCTAssertTrue(none.isEmpty)
    }

    func testAnUnreadableMeetingKeepsOtherSourcesAndCorrectionsWritable() async throws {
        let store = try MeetingStore.inMemory()
        var items: [(meeting: Meeting, segment: TranscriptSegment, item: ActionItem)] = []
        for title in ["Healthy", "Unreadable"] {
            let meeting = Meeting(title: title, startedAt: base, endedAt: base.addingTimeInterval(600))
            try await store.save(meeting)
            let marta = Speaker(meetingID: meeting.id, label: "S1", displayName: "Marta")
            try await store.save([marta])
            let segment = TranscriptSegment(
                meetingID: meeting.id, speakerID: marta.id, channel: .system,
                text: "Send the plan", startTime: 10, endTime: 20, isFinal: true)
            try await store.save([segment])
            let item = ActionItem(text: "Send the plan")
            _ = try await store.saveSummary(SummaryDraft(
                meetingID: meeting.id, recipeID: Recipe.general.id, language: "en", markdown: "Summary.",
                actionItems: [item],
                actionItemEvidence: [SummaryActionItemEvidence(actionItemID: item.id, evidenceSegmentIDs: [segment.id])]))
            items.append((meeting, segment, item))
        }
        let unreadable = items[1]
        try await store.database.write { db in
            try db.execute(
                sql: "UPDATE segment SET channel = 'future' WHERE id = ?",
                arguments: [unreadable.segment.id.uuidString])
        }

        let sources = try await store.openItemSources(for: items.map(\.item.id))

        XCTAssertEqual(sources[items[0].item.id]?.time, 10)
        XCTAssertNil(sources[unreadable.item.id]?.time)
        _ = try await store.appendTranscriptCorrections([TranscriptCorrectionEvent(
            meetingID: unreadable.meeting.id, baseTranscriptRevision: unreadable.meeting.transcriptRevision,
            targetSegmentIDs: [unreadable.segment.id], kind: .replaceText(text: "Send the new plan", language: nil),
            sourceDeviceID: UUID(), createdAt: base)])
    }

    func testASuppressedFirstLineFallsBackToTheNextEvidence() async throws {
        let store = try MeetingStore.inMemory()
        let meeting = Meeting(title: "Sync", startedAt: base, endedAt: base.addingTimeInterval(300))
        try await store.save(meeting)
        let me = Speaker(meetingID: meeting.id, label: "Me", isMe: true)
        let marta = Speaker(meetingID: meeting.id, label: "S1", displayName: "Marta")
        try await store.save([me, marta])
        let segments = [(marta, 5.0), (me, 50.0)].map { speaker, start in
            TranscriptSegment(
                meetingID: meeting.id, speakerID: speaker.id, channel: speaker.isMe ? .microphone : .system,
                text: "Line at \(start)", startTime: start, endTime: start + 10, isFinal: true)
        }
        try await store.save(segments)
        let item = ActionItem(text: "Send the notes", ownerSpeakerID: me.id)
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meeting.id, recipeID: Recipe.general.id, language: "en", markdown: "Summary.",
            actionItems: [item],
            actionItemEvidence: [
                SummaryActionItemEvidence(actionItemID: item.id, evidenceSegmentIDs: segments.map(\.id)),
            ]))
        _ = try await store.appendTranscriptCorrections([
            TranscriptCorrectionEvent(
                meetingID: meeting.id, baseTranscriptRevision: meeting.transcriptRevision,
                targetSegmentIDs: [segments[0].id], kind: .suppress, sourceDeviceID: UUID(), createdAt: base),
        ])

        let sources = try await store.openItemSources(for: [item.id])
        let source = try XCTUnwrap(sources[item.id])

        XCTAssertEqual(source.saidBy?.isMe, true)
        XCTAssertEqual(source.time, 50)
        XCTAssertTrue(source.ownerSaidIt)
    }

    func testOwnersAreLinkedVoicesOrConfirmedPeopleOutsideTheMeeting() async throws {
        let store = try MeetingStore.inMemory()
        let earlier = Meeting(title: "Kickoff", startedAt: base, endedAt: base.addingTimeInterval(60))
        let meeting = Meeting(
            title: "Sync", startedAt: base.addingTimeInterval(600), endedAt: base.addingTimeInterval(900))
        try await store.save(earlier)
        try await store.save(meeting)
        let carlaVoice = Speaker(meetingID: earlier.id, label: "S1", displayName: "Carla")
        let marta = Speaker(meetingID: meeting.id, label: "S1", displayName: "Marta")
        try await store.save([carlaVoice, marta])
        let martaPerson = try await store.createPersonAndLink(
            speakerID: marta.id, preferredName: "Marta", source: .manualName).person
        let carla = try await store.createPersonAndLink(
            speakerID: carlaVoice.id, preferredName: "Carla", source: .manualName).person
        let segment = TranscriptSegment(
            meetingID: meeting.id, speakerID: marta.id, channel: .system,
            text: "Someone sends the deck", startTime: 10, endTime: 20, isFinal: true)
        try await store.save([segment])
        let proposed = ActionItem(text: "Send the deck", ownerSpeakerID: marta.id)
        let handedOff = ActionItem(text: "Book the venue", ownerSpeakerID: marta.id)
        _ = try await store.saveSummary(SummaryDraft(
            meetingID: meeting.id, recipeID: Recipe.general.id, language: "en", markdown: "Summary.",
            actionItems: [proposed, handedOff],
            actionItemEvidence: [proposed, handedOff].map {
                SummaryActionItemEvidence(actionItemID: $0.id, evidenceSegmentIDs: [segment.id])
            }))
        _ = try await store.confirmCommitment(
            CommitmentConfirmation(
                title: handedOff.text, assignee: .person(carla.id), origin: .generatedActionItem(handedOff.id)),
            at: base)

        let sources = try await store.openItemSources(for: [proposed.id, handedOff.id])

        XCTAssertEqual(sources[proposed.id]?.owner?.personID, martaPerson.id, "a linked voice may own a proposal")
        XCTAssertEqual(sources[handedOff.id]?.owner?.displayName, "Carla", "a confirmed owner need not have spoken")
        XCTAssertEqual(sources[handedOff.id]?.ownerSaidIt, false)
        let states = try await store.commitmentReviewStates(for: meeting.id)
        XCTAssertEqual(states.first { $0.actionItemID == handedOff.id }?.assigneeName, "Carla")
        XCTAssertNil(states.first { $0.actionItemID == proposed.id }?.assigneeName)
    }
}
