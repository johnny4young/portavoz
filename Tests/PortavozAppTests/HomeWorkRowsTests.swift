import AppKit
import ApplicationKit
import Foundation
import PortavozCore
import SwiftUI
import XCTest

@testable import portavoz_app

final class HomeWorkRowsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private let me = OpenItemSource.Voice(speakerID: SpeakerID(), isMe: true, label: "Me", displayName: nil)
    private let marta = OpenItemSource.Voice(speakerID: SpeakerID(), isMe: false, label: "S1", displayName: "Marta")
    private let unnamed = OpenItemSource.Voice(speakerID: SpeakerID(), isMe: false, label: "S3", displayName: nil)

    func testWhoSaidItNamesTheSpeakerAndWhetherTheOwnerSpokeIt() {
        XCTAssertEqual(HomeYoursToDo.whoSaid(me, ownerSaidIt: true), L10n.text("You said it"))
        XCTAssertEqual(HomeYoursToDo.whoSaid(me, ownerSaidIt: false), L10n.text("You asked"))
        XCTAssertEqual(HomeYoursToDo.whoSaid(marta, ownerSaidIt: true), L10n.format("%@ said it", "Marta"))
        XCTAssertEqual(HomeYoursToDo.whoSaid(unnamed, ownerSaidIt: false), L10n.format("%@ asked", "S3"))
        let source = OpenItemSource(saidBy: marta, time: 10, owner: me, dueAt: nil)
        XCTAssertFalse(source.ownerSaidIt)
    }

    private func item(
        _ title: String, in meeting: MeetingID = MeetingID(), hint: String? = nil
    ) -> LibraryOpenItem {
        LibraryOpenItem(
            meetingID: meeting, meetingTitle: title, item: ActionItem(text: "Ship", ownerHint: hint))
    }

    func testMineHoldsYoursAndUnownedAndTeamHoldsTheRest() {
        func source(owner: OpenItemSource.Voice? = nil, proposed: OpenItemSource.Voice? = nil) -> OpenItemSource {
            OpenItemSource(saidBy: nil, time: nil, owner: owner, proposedOwner: proposed, dueAt: nil)
        }
        let items = (0..<5).map { item("\($0)") }
        let sources = [
            items[0].id: source(owner: me), items[1].id: source(proposed: me), items[2].id: source(),
            items[3].id: source(owner: marta), items[4].id: source(proposed: unnamed),
        ]
        XCTAssertEqual(
            HomeYoursToDo.filteredItems(items, sources: sources, userName: nil, filter: .mine).map(\.id),
            items[...2].map(\.id))
        XCTAssertEqual(
            HomeYoursToDo.filteredItems(items, sources: sources, userName: nil, filter: .team).map(\.id),
            items[3...].map(\.id))
    }

    func testAToDoNamedForSomeoneElseIsTeamUntilRadarSettlesIt() {
        let items = [
            item("other", hint: "Luis"), item("me", hint: "morgan"), item("full", hint: "Morgan Lee Díaz"),
            item("blank", hint: "  "), item("nobody", hint: "Luis"),
        ]
        let settled = OpenItemSource(saidBy: nil, time: nil, owner: nil, dueAt: nil, isConfirmed: true)
        let unowned = OpenItemSource(saidBy: nil, time: nil, owner: nil, dueAt: nil)
        let sources = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.id == items[4].id ? settled : unowned) })
        func titles(_ filter: HomeYoursToDo.OwnerFilter, userName: String?) -> [String] {
            HomeYoursToDo.filteredItems(
                items, sources: sources, userName: userName, filter: filter).map(\.meetingTitle)
        }
        XCTAssertEqual(titles(.team, userName: "Morgan Lee"), ["other"])
        XCTAssertEqual(titles(.mine, userName: "Morgan Lee"), ["me", "full", "blank", "nobody"])
        XCTAssertEqual(titles(.team, userName: nil), ["other", "me", "full"])
    }

    func testTheChipNamesOnlyAnOwnerRadarWouldPreload() {
        let proposal = OpenItemSource(saidBy: me, time: 1, owner: nil, proposedOwner: marta, dueAt: nil)
        XCTAssertNil(HomeYoursToDo.shownOwner(proposal))
        XCTAssertNil(
            HomeYoursToDo.unnamedSpeaker(
                in: OpenItemSource(saidBy: me, time: 1, owner: nil, proposedOwner: unnamed, dueAt: nil)),
            "naming an unconfirmed owner would show who it is")
        XCTAssertEqual(
            HomeYoursToDo.shownOwner(OpenItemSource(saidBy: me, time: 1, owner: marta, dueAt: nil)), marta)
    }

    func testAFullReadNeverClaimsNothingIsYours() {
        XCTAssertEqual(HomeYoursToDo.emptyKey(listed: 0), "All caught up — nothing open.")
        XCTAssertEqual(
            HomeYoursToDo.emptyKey(listed: TodayPickUp.openItemReadLimit - 1),
            "All caught up — nothing assigned to you.")
        XCTAssertEqual(
            HomeYoursToDo.emptyKey(listed: TodayPickUp.openItemReadLimit),
            "The latest to-dos are all for other people.")
    }

    func testAToDoWhoseOwnerHasNotLoadedIsNobodysYet() {
        let items = [item("known"), item("loading")]
        let sources = [items[0].id: OpenItemSource(saidBy: nil, time: nil, owner: nil, dueAt: nil)]
        XCTAssertFalse(HomeYoursToDo.isAttributed(items, sources: sources))
        XCTAssertTrue(HomeYoursToDo.isAttributed([items[0]], sources: sources))
        XCTAssertEqual(
            HomeYoursToDo.filteredItems(items, sources: sources, userName: nil, filter: .mine).map(\.id), [items[0].id])
        XCTAssertEqual(
            HomeYoursToDo.filteredItems(items, sources: sources, userName: nil, filter: .team).map(\.id), [])
    }

    @MainActor
    func testASourceChipSaysOtherOnlyWhenASpeakerWasLookedUp() async {
        let line = TranscriptSegment(
            meetingID: MeetingID(), channel: .microphone, text: "Ship it", startTime: 42, endTime: 44)
        XCTAssertNil(MeetingEvidenceSources.speakerLabel(line, name: nil))
        XCTAssertEqual(MeetingEvidenceSources.speakerLabel(line) { _ in nil }, L10n.text("Other"))
        XCTAssertEqual(MeetingEvidenceSources.speakerLabel(line) { _ in "Marta" }, "Marta")
    }

    /// The choice lives in the Library model, so without this a teammate's next
    /// to-do would switch a Mine list to Team hours later.
    @MainActor
    func testTheTeamChoiceEndsWithItsLastToDo() async {
        let open = item("Standup")
        func choice(owner: OpenItemSource.Voice) async -> HomeYoursToDo.OwnerFilter {
            var filter = HomeYoursToDo.OwnerFilter.team
            let view = HomeYoursToDo(
                items: [open], sources: [open.id: OpenItemSource(saidBy: nil, time: nil, owner: owner, dueAt: nil)],
                page: TodayPageCast(day: nil, hero: nil, meetings: []), userName: nil, suggestionsToReview: 0,
                filter: Binding(get: { filter }, set: { filter = $0 }),
                onToggle: { _, _ in }, onOpen: { _, _ in }, onOpenRadar: {})
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(x: 0, y: 0, width: 600, height: 300)
            for _ in 0..<5 {
                hosting.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
            }
            return filter
        }
        let withTeam = await choice(owner: marta)
        XCTAssertEqual(withTeam, .team)
        let withoutTeam = await choice(owner: me)
        XCTAssertEqual(withoutTeam, .mine)
    }

    func testTeamGivesWayToMineOnceItsLastToDoIsDone() {
        XCTAssertEqual(HomeYoursToDo.activeFilter(.team, hasTeam: true), .team)
        XCTAssertEqual(HomeYoursToDo.activeFilter(.team, hasTeam: false), .mine)
    }

    func testOnlyTitlesSharedByTwoMeetingsNeedADate() {
        let standup = MeetingID()
        XCTAssertEqual(HomeYoursToDo.sharedTitles([item("Standup", in: standup), item("Standup", in: standup)]), [])
        XCTAssertEqual(HomeYoursToDo.sharedTitles([item("Standup"), item("Standup"), item("Demo")]), ["Standup"])
    }

    func testRadarCountsOnlyWhatNeitherOwnerListShows() {
        XCTAssertEqual(HomeYoursToDo.hiddenCount(mine: 3, team: 4), 0)
        XCTAssertEqual(HomeYoursToDo.hiddenCount(mine: 7, team: 6), 3)
    }

    func testWhereSaidPairsTheMeetingWithTheMoment() {
        let open = LibraryOpenItem(
            meetingID: MeetingID(), meetingTitle: "2026-07-10 Sprint Demo · Zephyr", item: ActionItem(text: "Ship"))
        XCTAssertEqual(HomeYoursToDo.whereSaid(open, time: 138, led: true), "· Sprint Demo · Zephyr · 02:18")
        XCTAssertEqual(HomeYoursToDo.whereSaid(open, time: nil, led: false), "Sprint Demo · Zephyr")
    }

    func testTheOwnerChipAddsTheDueWeekday() {
        XCTAssertEqual(HomeYoursToDo.ownerChip(marta, due: nil), "Marta")
        let chip = HomeYoursToDo.ownerChip(me, due: now, now: now, calendar: calendar)
        XCTAssertEqual(chip, "\(L10n.text("You")) · \(now.formatted(Meeting.weekdayStyle))")
        let later = now.addingTimeInterval(20 * 86_400)
        XCTAssertEqual(
            HomeYoursToDo.ownerChip(marta, due: later, now: now, calendar: calendar),
            "Marta · \(later.formatted(Meeting.dayStyle))", "a due day weeks away names its date")
        let overdue = now.addingTimeInterval(-2 * 86_400)
        XCTAssertEqual(
            HomeYoursToDo.ownerChip(marta, due: overdue, now: now, calendar: calendar),
            "Marta · \(overdue.formatted(Meeting.dayStyle))", "a past due day never reads as the coming weekday")
    }

    func testTheRadarLinkPrefersSuggestionsToReview() {
        XCTAssertEqual(HomeYoursToDo.radarLink(suggestions: 4, hidden: 2), L10n.format("%d suggestions to review in Radar", 4))
        XCTAssertEqual(HomeYoursToDo.radarLink(suggestions: 1, hidden: 0), L10n.text("1 suggestion to review in Radar"))
        XCTAssertEqual(HomeYoursToDo.radarLink(suggestions: 0, hidden: 2), L10n.format("%d more in Radar", 2))
        XCTAssertNil(HomeYoursToDo.radarLink(suggestions: 0, hidden: 0))
    }

    func testPickUpRowsSayWhereListeningStopped() {
        XCTAssertEqual(HomePickUp.progressText(.stopped(at: 1_880)), L10n.format("stopped at %@", "31:20"))
        XCTAssertEqual(HomePickUp.progressText(.unheard), L10n.text("unheard"))
        XCTAssertNotNil(HomePickUp.stoppedHelp(.stopped(at: 10)))
        XCTAssertNil(HomePickUp.stoppedHelp(.unheard), "an unheard row never claims you stopped")
    }

    func testPickUpFactsUseTheWeekdayWithinAWeek() {
        let recent = Meeting(
            title: "Planning", startedAt: now.addingTimeInterval(-2 * 86_400),
            endedAt: now.addingTimeInterval(-2 * 86_400 + 38 * 60))
        let older = Meeting(
            title: "Retro", startedAt: now.addingTimeInterval(-20 * 86_400),
            endedAt: now.addingTimeInterval(-20 * 86_400 + 40 * 60))
        let minutes = L10n.format("%d min", 38)
        let recentFacts = recent.recentDayAndLength(now: now, calendar: calendar)
        XCTAssertTrue(recentFacts.hasSuffix(" · \(minutes)"), recentFacts)
        XCTAssertLessThan(recentFacts.count, older.dayAndLength.count, "a recent meeting names only its weekday")
        XCTAssertEqual(older.recentDayAndLength(now: now, calendar: calendar), older.dayAndLength)
    }
}
