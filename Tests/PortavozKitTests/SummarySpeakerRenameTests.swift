import ApplicationKit
import PortavozCore
import StorageKit
import XCTest

final class SummarySpeakerRenameTests: XCTestCase {
    private let meetingID = MeetingID()

    private func draft(
        markdown: String,
        items: [ActionItem] = [],
        evidence: [SummaryActionItemEvidence] = []
    ) -> SummaryDraft {
        SummaryDraft(
            meetingID: meetingID,
            recipeID: Recipe.general.id,
            language: "en",
            markdown: markdown,
            actionItems: items,
            fingerprint: "cached",
            actionItemEvidence: evidence)
    }

    func testReplacesWholeWordsOnly() throws {
        let source = draft(markdown: "Ana and Anabel agreed. Ana owns it.\n- [ ] Send deck — Ana")

        let renamed = try XCTUnwrap(SummarySpeakerRename.renamed(source, from: "Ana", to: "Ana Ruiz"))

        XCTAssertEqual(
            renamed.markdown,
            "Ana Ruiz and Anabel agreed. Ana Ruiz owns it.\n- [ ] Send deck — Ana Ruiz")
        XCTAssertNil(renamed.fingerprint)
    }

    func testNameWithPatternCharactersIsLiteral() throws {
        let source = draft(markdown: "Speaker 2 (guest) spoke; Speaker 22 did not.")

        let renamed = try XCTUnwrap(
            SummarySpeakerRename.renamed(source, from: "Speaker 2", to: "$1 Leo"))

        XCTAssertEqual(renamed.markdown, "$1 Leo (guest) spoke; Speaker 22 did not.")
    }

    func testUnchangedSummaryIsNotRewritten() {
        let source = draft(markdown: "Nobody named here.")

        XCTAssertNil(SummarySpeakerRename.renamed(source, from: "Ana", to: "Bea"))
        XCTAssertNil(SummarySpeakerRename.renamed(source, from: "Ana", to: "Ana"))
        XCTAssertNil(SummarySpeakerRename.renamed(source, from: " ", to: "Bea"))
    }

    func testActionItemsGetFreshIdentitiesAndKeepTheirState() throws {
        let owner = SpeakerID()
        let item = ActionItem(text: "Ana sends the deck", ownerSpeakerID: owner, isDone: true)
        let source = draft(
            markdown: "Overview.",
            items: [item],
            evidence: [SummaryActionItemEvidence(actionItemID: item.id, evidenceSegmentIDs: [UUID()])])

        let renamed = try XCTUnwrap(SummarySpeakerRename.renamed(source, from: "Ana", to: "Bea"))

        let next = try XCTUnwrap(renamed.actionItems.first)
        XCTAssertEqual(next.text, "Bea sends the deck")
        XCTAssertEqual(next.ownerSpeakerID, owner)
        XCTAssertTrue(next.isDone)
        XCTAssertNotEqual(next.id, item.id)
        XCTAssertEqual(renamed.actionItemEvidence.map(\.actionItemID), [next.id])
    }

    func testStoreSavesTheRenameAsTheNextVersionOnItsOriginalRun() async throws {
        let store = try MeetingStore.inMemory()
        try await store.save(Meeting(id: meetingID, title: "Sync", startedAt: Date()))
        let item = ActionItem(text: "Ana books the room", isDone: true)
        let version = try await store.saveSummary(
            draft(markdown: "Ana opened.\n- [ ] Ana books the room", items: [item]))
        let useCase = ApplySpeakerRenameToSummary(store: store)

        let saved = try await useCase.execute(meetingID: meetingID, from: "Ana", to: "Bea")
        let untouched = try await useCase.execute(meetingID: meetingID, from: "Carl", to: "Dan")

        let stored = try await store.mostRecentSummary(meetingID)
        let current = try XCTUnwrap(stored)
        XCTAssertEqual(saved, version + 1)
        XCTAssertNil(untouched)
        XCTAssertEqual(current.version, version + 1)
        XCTAssertEqual(current.draft.markdown, "Bea opened.\n- [ ] Bea books the room")
        XCTAssertEqual(current.draft.actionItems.map(\.text), ["Bea books the room"])
        XCTAssertEqual(current.draft.actionItems.map(\.isDone), [true])
        let open = try await store.openActionItems()
        XCTAssertTrue(open.isEmpty)
    }

    func testSparingDoesNotBridgeAcrossNewlinesOrBulletsAndPreservesApostropheNames() throws {
        let bulleted = draft(markdown: "- Asked Ana\n- María will follow up\n- Ana María reviewed the plan")
        let renamedBulleted = try XCTUnwrap(
            SummarySpeakerRename.renamed(bulleted, from: "Ana", to: "S1", sparing: ["Ana María"]))
        XCTAssertEqual(
            renamedBulleted.markdown,
            "- Asked S1\n- María will follow up\n- Ana María reviewed the plan")

        let apostrophe = draft(markdown: "O'Connor and Connor agreed.")
        let renamedApostrophe = try XCTUnwrap(
            SummarySpeakerRename.renamed(apostrophe, from: "Connor", to: "S1", sparing: ["O'Connor"]))
        XCTAssertEqual(renamedApostrophe.markdown, "O'Connor and S1 agreed.")
    }

    func testSparingKeepsALongerNameThatIsShortenedOrFormattedDifferently() throws {
        for (name, longer, text) in [
            ("Ana", "Ana María López", "Ana María"),
            ("Ana", "Ana María López", "Ana López"),
            ("Ana", "Dr. Ana López", "Ana López"),
            ("Mary", "Mary J. Smith", "Mary J. Smith"),
            ("Smith", "Mary J. Smith", "Mary J. Smith"),
            ("Ana", "Ana María", "**Ana** María"),
            ("Ana", "Ana-María", "Ana\u{2011}María"),
            ("Connor", "O'Connor", "O\u{02BC}Connor"),
            ("Ana", "Ana María", "Ana Mari\u{0301}a"),
            ("Ana", "Ana María", "Ana\nMaría"),
        ] {
            let renamed = try XCTUnwrap(SummarySpeakerRename.renamed(
                draft(markdown: "\(text) agreed. Thanks, \(name)."), from: name, to: "S1", sparing: [longer]))
            XCTAssertEqual(renamed.markdown, "\(text) agreed. Thanks, S1.", longer)
        }
    }

    func testSparingStillReplacesANameNextToOrdinaryWords() throws {
        let renamed = try XCTUnwrap(SummarySpeakerRename.renamed(
            draft(markdown: "María del equipo habló.\n\nMaría\n* Carmen asked María"),
            from: "María", to: "S1", sparing: ["María del Carmen"]))
        XCTAssertEqual(renamed.markdown, "S1 del equipo habló.\n\nS1\n* Carmen asked S1")
    }

    func testANameFollowedByACombiningAccentIsAnotherName() {
        XCTAssertNil(SummarySpeakerRename.renamed(
            draft(markdown: "Jose\u{0301} agreed."), from: "Jose", to: "S1"))
    }
}
