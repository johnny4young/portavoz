import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

/// Names applied after capture, stored suggestions and voice chips in Meeting Detail.
@MainActor
final class MeetingDetailSpeakerNamesTests: XCTestCase {
    func testAConfidentVoiceMatchOnAnOpenedMeetingIsOfferedNeverApplied() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        client.voiceSuggestionsResult = [
            MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.2, speechSeconds: 12),
        ]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()

        let load = Task { await model.send(.loadVoiceSuggestions) }
        load.cancel()
        _ = await load.value

        XCTAssertEqual(model.state.voiceSuggestions.map(\.name), ["Ana"], "the pass finishes and offers a chip")
        XCTAssertTrue(model.state.automaticNames.isEmpty)
        XCTAssertFalse(client.calls.contains { if case .renameSpeaker = $0 { true } else { false } },
                       "history is never renamed by surprise")
        XCTAssertTrue(client.summaryRenames.isEmpty)
    }

    func testANameAppliedAfterCaptureShowsUndoAndUndoResolvesIt() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.core)])
        let applied = fixture.proposal(name: "Ana", source: .calendar, state: .applied)
        client.speakerNameProposalsResult = [applied]
        client.voiceSuggestionsResult = []
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        XCTAssertEqual(model.state.automaticNames, [applied])

        let effect = await model.send(.undoAutomaticName(fixture.speaker.id))

        guard case .automaticNameResolved(.calendar, undone: true) = effect else {
            return XCTFail("\(String(describing: effect))")
        }
        XCTAssertEqual(client.resolvedAutomaticNames.map(\.action), [.undo])
        XCTAssertEqual(client.resolvedAutomaticNames.map(\.speakerID), [fixture.speaker.id])
        XCTAssertTrue(model.state.automaticNames.isEmpty, "the chip goes away once undone")
        XCTAssertEqual(client.searchReindexRequests, 1)
    }

    func testKeepingAnAutomaticNameRetiresItsUndoAndAFailedUndoSaysWhy() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.core)])
        client.speakerNameProposalsResult = [fixture.proposal(name: "Ana", source: .voice, state: .applied)]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await model.send(.loadVoiceSuggestions)

        _ = await model.send(.keepAutomaticName(fixture.speaker.id))
        XCTAssertEqual(client.resolvedAutomaticNames.map(\.action), [.keep])
        XCTAssertTrue(model.state.automaticNames.isEmpty)

        client.resolveAutomaticNameError = ResolveAutomaticSpeakerNameError.speakerChanged
        await model.send(.loadVoiceSuggestions)
        let effect = await model.send(.undoAutomaticName(fixture.speaker.id))
        guard case .operationFailed = effect else { return XCTFail("\(String(describing: effect))") }
        XCTAssertNotNil(model.state.lastActionError)
        XCTAssertTrue(model.state.automaticNames.isEmpty, "a stale Undo does not linger")
    }

    func testStoredSuggestionsShowWithoutPressingSuggestNames() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        client.voiceSuggestionsResult = []
        client.speakerNameProposalsResult = [
            fixture.proposal(name: "Nadia", source: .transcript, state: .suggested, evidence: "Gracias, Nadia."),
        ]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()

        await model.send(.loadVoiceSuggestions)

        XCTAssertEqual(model.state.nameSuggestions, [
            MeetingNameSuggestion(label: "S1", name: "Nadia", evidence: .transcript("Gracias, Nadia.")),
        ])
        XCTAssertFalse(client.calls.contains(.loadNameSuggestions(fixture.meeting.id)))
        XCTAssertEqual(client.deterministicNameSuggestionReads, 0, "stored suggestions skip the no-model pass")

        await model.dismissNameSuggestion(label: "S1")
        await model.send(.loadVoiceSuggestions)
        XCTAssertTrue(model.state.nameSuggestions.isEmpty, "a dismissed suggestion stays away")
        XCTAssertEqual(client.declinedProposals.map(\.speakerID), [fixture.speaker.id])
    }

    func testAnOlderMeetingGetsTheNoModelPassOnceAsAChip() async {
        let fixture = MeetingDetailModelFixture()
        var processing = fixture.meeting
        processing.lifecycleState = .processing
        let early = MeetingDetailModelClientFake(updates: [.core(MeetingReviewCore(
            meeting: processing, speakers: [fixture.unnamedSpeaker], segments: [fixture.segment]))])
        let older = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        for client in [early, older] {
            client.voiceSuggestionsResult = []
            client.deterministicNameSuggestionsResult = [
                MeetingNameSuggestion(label: "S1", name: "Ana", evidence: .calendarCandidate("Ana")),
            ]
            let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
            await model.observe()
            await model.send(.loadVoiceSuggestions)
            await model.send(.loadVoiceSuggestions)
        }

        XCTAssertEqual(early.deterministicNameSuggestionReads, 0, "speakers may still change while processing")
        XCTAssertEqual(older.deterministicNameSuggestionReads, 1)
        XCTAssertFalse(older.calls.contains { if case .renameSpeaker = $0 { true } else { false } })
    }

    func testVoiceMatchesStayChipsWhateverTheirStrength() async {
        let fixture = MeetingDetailModelFixture()
        let weak = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        weak.voiceSuggestionsResult = [
            MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.2, speechSeconds: 4),
        ]
        let strong = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        strong.voiceSuggestionsResult = [
            MeetingVoiceSuggestion(speakerLabel: "S1", name: "Ana", distance: 0.2, speechSeconds: 12),
        ]

        for client in [weak, strong] {
            let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
            await model.observe()
            await model.send(.loadVoiceSuggestions)

            XCTAssertEqual(model.state.voiceSuggestions.map(\.name), ["Ana"])
            XCTAssertTrue(model.state.automaticNames.isEmpty)
            XCTAssertNil(model.state.lastActionError)
            XCTAssertFalse(client.calls.contains(.renameSpeaker("Ana")))
        }
    }

    func testUndoWaitsUntilTheSummaryIsWritten() async {
        let fixture = MeetingDetailModelFixture()
        var processing = fixture.meeting
        processing.lifecycleState = .processing
        let client = MeetingDetailModelClientFake(updates: [.core(MeetingReviewCore(
            meeting: processing, speakers: [fixture.speaker], segments: [fixture.segment]))])
        client.speakerNameProposalsResult = [fixture.proposal(name: "Ana", source: .voice, state: .applied)]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        XCTAssertTrue(model.state.automaticNames.isEmpty, "no Undo while the summary is still being written")

        client.updates = [.core(fixture.core)]
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        XCTAssertEqual(model.state.automaticNames.map(\.name), ["Ana"])

        client.updates = [.core(MeetingReviewCore(
            meeting: processing, speakers: [fixture.speaker], segments: [fixture.segment]))]
        await model.observe()
        XCTAssertTrue(model.state.automaticNames.isEmpty, "a summary written again hides Undo until it is done")

        var attention = fixture.meeting
        attention.lifecycleState = .needsAttention
        client.updates = [.core(MeetingReviewCore(
            meeting: attention, speakers: [fixture.speaker], segments: [fixture.segment]))]
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        XCTAssertEqual(model.state.automaticNames.map(\.name), ["Ana"], "a meeting needing attention keeps Undo")
    }

    func testUndoAndKeepIgnoreASecondTapWhileTheFirstIsSaved() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.core)])
        client.speakerNameProposalsResult = [fixture.proposal(name: "Ana", source: .voice, state: .applied)]
        let gate = HeldResolution()
        client.resolveAutomaticNameHold = { while !gate.isReleased { await Task.yield() } }
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await model.send(.loadVoiceSuggestions)

        let undo = Task { await model.send(.undoAutomaticName(fixture.speaker.id)) }
        while client.resolvedAutomaticNames.isEmpty { await Task.yield() }
        XCTAssertEqual(model.state.resolvingAutomaticNames, [fixture.speaker.id], "both controls wait")
        let keep = Task { await model.send(.keepAutomaticName(fixture.speaker.id)) }
        for _ in 0..<20 { await Task.yield() }
        gate.isReleased = true
        let secondTap = await keep.value
        _ = await undo.value

        XCTAssertNil(secondTap)
        XCTAssertEqual(client.resolvedAutomaticNames.map(\.action), [.undo])
        XCTAssertTrue(model.state.resolvingAutomaticNames.isEmpty)
    }

    func testDismissingAChipDeclinesTheLiveSpeakersRowNotAnEarlierCasts() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.unnamedCore)])
        client.voiceSuggestionsResult = []
        // Re-diarization left the earlier S1's row behind under another identity.
        let earlier = SpeakerNameProposal(
            meetingID: fixture.meeting.id, speakerID: SpeakerID(), speakerLabel: "S1", name: "Nadia",
            source: .transcript, evidence: "Nadia", state: .suggested,
            createdAt: Date(timeIntervalSince1970: 1_600_000_000))
        client.speakerNameProposalsResult = [earlier, fixture.proposal(name: "Bruno", source: .transcript, state: .suggested)]
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await model.send(.loadVoiceSuggestions)
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Bruno"])

        await model.dismissNameSuggestion(label: "S1")

        XCTAssertEqual(client.declinedProposals.map(\.speakerID), [fixture.speaker.id])
    }

    func testTransientKeepErrorPreservesUndoAndManualEditsPruneStaleChips() async {
        let fixture = MeetingDetailModelFixture()
        let client = MeetingDetailModelClientFake(updates: [.core(fixture.core)])
        let applied = fixture.proposal(name: "Ana", source: .voice, state: .applied)
        client.speakerNameProposalsResult = [applied]
        client.voiceSuggestionsResult = []
        client.resolveAutomaticNameError = NSError(domain: "io", code: 5)
        let model = MeetingDetailModel(meetingID: fixture.meeting.id, client: client)
        await model.observe()
        await model.send(.loadVoiceSuggestions)

        let failedKeep = await model.send(.keepAutomaticName(fixture.speaker.id))
        guard case .operationFailed(let message) = failedKeep else {
            return XCTFail("\(String(describing: failedKeep))")
        }
        XCTAssertEqual(message, L10n.text("Could not keep this name."))
        XCTAssertEqual(model.state.automaticNames, [applied], "transient storage error preserves Undo/Keep")

        // Clearing displayName to nil on a projection hides the stale Undo.
        client.updates = [.core(fixture.unnamedCore)]
        await model.observe()
        XCTAssertTrue(model.state.automaticNames.isEmpty)

        // Manual rename prunes open suggestion chips and removes any stored proposal.
        client.speakerNameProposalsResult = [
            fixture.proposal(name: "Nadia", source: .transcript, state: .suggested),
        ]
        await model.send(.loadVoiceSuggestions)
        XCTAssertEqual(model.state.nameSuggestions.map(\.name), ["Nadia"])
        _ = await model.send(.renameSpeaker(fixture.unnamedSpeaker, name: "Nadia"))
        XCTAssertTrue(model.state.nameSuggestions.isEmpty)
        XCTAssertTrue(client.removedProposals.contains(fixture.speaker.id))
    }
}

@MainActor
private final class HeldResolution {
    var isReleased = false
}
