import ApplicationKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import PortavozCore
import StorageKit
import XCTest

final class TodayAndSummaryClarityTests: XCTestCase {
    func testCalendarCopiesCollapseToTheBestOneTheUserHasNotDeclined() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        func event(
            _ id: String, _ title: String, attendees: [String] = [], platform: MeetingPlatform? = nil,
            declined: Bool = false
        ) -> UpcomingEvent {
            UpcomingEvent(
                id: id, title: title, startDate: start, attendees: attendees,
                endDate: start.addingTimeInterval(1_800), platform: platform, isDeclinedByUser: declined)
        }

        let shown = CalendarAttendeeSource.deduplicate([
            event("a-bare", "Weekly Sync", attendees: ["Ana"]),
            event("z-linked", " weekly sync ", platform: .googleMeet),
            event("a-declined", "Design Review", attendees: ["Ana", "Luis"], platform: .zoom, declined: true),
            event("b-accepted", "Design Review"),
            event("c-declined", "Retro", declined: true),
        ].map { ($0, nil) })
        XCTAssertEqual(shown.map(\.id), ["z-linked", "b-accepted"])
    }

    func testTwoMeetingsSharingTitleAndTimeStayApart() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        func copy(
            _ id: String, _ attendees: [String], invite: String? = nil, platform: MeetingPlatform? = nil
        ) -> (event: UpcomingEvent, externalID: String?) {
            (UpcomingEvent(
                id: id, title: "1:1", startDate: start, attendees: attendees,
                endDate: start.addingTimeInterval(1_800), platform: platform), invite)
        }
        func shown(_ copies: (event: UpcomingEvent, externalID: String?)...) -> [String] {
            CalendarAttendeeSource.deduplicate(copies).map(\.id)
        }
        XCTAssertEqual(shown(copy("a", ["Ana"], invite: "1"), copy("b", ["Luis"], invite: "2")), ["a", "b"])
        XCTAssertEqual(shown(copy("a", ["Ana"], invite: "1"), copy("b", ["Ana", "Luis"], invite: "1")), ["b"])
        XCTAssertEqual(shown(copy("a", ["Ana"]), copy("b", ["ana"])), ["a"])
        XCTAssertEqual(
            shown(copy("a", ["Ana"]), copy("bare", [], platform: .zoom), copy("b", ["Luis"])), ["bare", "b"],
            "a copy without names joins one meeting and never bridges two")
    }

    func testPromptInstructionsEnforceDirectionIsolationAndAliasConsolidation() {
        let prompt = PromptFactory.summaryInstructions(
            recipe: .general,
            targetLanguage: "en",
            glossary: [])
        XCTAssertTrue(prompt.contains("never assign X an action to contact X"))
        XCTAssertTrue(prompt.contains("scoped to the turn that states it"))
        XCTAssertTrue(prompt.contains("consolidate under the clarified canonical name"))
    }

    func testSkillOfferCountIsUncappedAndDismissAllClearsWindow() async throws {
        let store = try MeetingStore.inMemory()
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let recent = now.addingTimeInterval(-3_600)
        let stale = now.addingTimeInterval(-20 * 24 * 3_600)
        let meeting = Meeting(title: "Sync", startedAt: recent, endedAt: recent.addingTimeInterval(600))
        try await store.save(meeting)

        var offers: [SkillOfferRegistration] = []
        for idx in 0..<25 {
            let observed = idx < 22 ? recent.addingTimeInterval(Double(idx)) : stale.addingTimeInterval(Double(idx))
            let offer = SkillOfferRegistration(
                offerKey: "recap-draft:meeting:\(meeting.id.rawValue.uuidString):\(idx)",
                definition: RecapDraftSkill.definition,
                requestedInputDataClasses: [.meetingSummary],
                subject: .meeting(meeting.id),
                reason: .meetingSummaryReady,
                proposedAt: observed)
            offers.append(offer)
        }
        try await store.reconcileSkillOffers(
            candidateOfferKeys: offers.map(\.offerKey),
            active: offers)

        let since = now.addingTimeInterval(-SkillOfferReviewSnapshot.defaultRecencyWindowSeconds)
        let snapshot = try await LoadSkillOfferReview(store: store, now: { now }).execute(
            LoadSkillOfferReviewRequest(limit: 20, since: since))
        XCTAssertEqual(snapshot.offers.count, 20)
        XCTAssertEqual(snapshot.totalCount, 22, "Total count must not truncate at defaultLimit = 20")

        // One more arrives while the confirmation is open.
        let late = SkillOfferRegistration(
            offerKey: "recap-draft:meeting:\(meeting.id.rawValue.uuidString):late",
            definition: RecapDraftSkill.definition,
            requestedInputDataClasses: [.meetingSummary],
            subject: .meeting(meeting.id),
            reason: .meetingSummaryReady,
            proposedAt: now)
        try await store.reconcileSkillOffers(
            candidateOfferKeys: (offers + [late]).map(\.offerKey),
            active: offers + [late])

        let dismissed = try await store.dismissProposedSkillOffers(reviewIDs: snapshot.offerIDs, at: now)
        XCTAssertEqual(dismissed, 22, "exactly the offers the confirmation counted")
        let left = try await store.proposedSkillOffers(limit: 20, since: since, at: now)
        XCTAssertEqual(left.map(\.proposedAt), [now], "the late arrival stays")

        try await store.reconcileSkillOffers(
            candidateOfferKeys: offers.map(\.offerKey),
            active: Array(offers.prefix(22)))
        let returned = try await store.proposedSkillOfferIDs(since: since, at: now)
        XCTAssertEqual(returned, left.map(\.id), "a dismissed offer never comes back")
    }
}
