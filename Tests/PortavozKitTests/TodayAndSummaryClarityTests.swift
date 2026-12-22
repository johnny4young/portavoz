import ApplicationKit
import Foundation
import IntegrationsKit
import IntelligenceKit
import PortavozCore
import StorageKit
import XCTest

final class TodayAndSummaryClarityTests: XCTestCase {
    func testCalendarDeduplicationPrefersLinkThenAttendeesThenNonDeclinedThenID() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let end = start.addingTimeInterval(1_800)
        let bare = UpcomingEvent(
            id: "a-bare", title: "Weekly Sync", startDate: start, attendees: ["Ana"], endDate: end)
        let linked = UpcomingEvent(
            id: "z-linked", title: " weekly sync ", startDate: start, attendees: [], endDate: end,
            platform: .googleMeet)
        let declined = UpcomingEvent(
            id: "b-declined", title: "Design Review", startDate: start, attendees: ["Ana"],
            endDate: end, isDeclinedByUser: true)
        let accepted = UpcomingEvent(
            id: "c-accepted", title: "Design Review", startDate: start, attendees: ["Ana"],
            endDate: end, isDeclinedByUser: false)

        let deduped = CalendarAttendeeSource.deduplicate([bare, linked, declined, accepted])
        XCTAssertEqual(deduped.map(\.id), ["z-linked", "c-accepted"])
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

        let dismissed = try await store.dismissAllProposedSkillOffers(since: since, at: now)
        XCTAssertEqual(dismissed, 22)

        let afterCount = try await store.proposedSkillOfferCount(since: since, at: now)
        XCTAssertEqual(afterCount, 0)
    }
}
