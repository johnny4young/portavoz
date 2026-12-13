import Foundation
import PortavozCore
import XCTest

final class LiveTimelineFormatterTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    /// 2026-12-04 14:00:00 UTC
    private let startedAt = Date(timeIntervalSince1970: 1_796_392_800)

    func testChronologicalMergeOfMarkersAndConfirmedTurnsWithWallClockTimestamps() {
        let meetingID = MeetingID()
        let turns = [
            LiveTimelineTurn(startTime: 120, speakerLabel: "Me", text: "Let's review the rollout."),
            LiveTimelineTurn(startTime: 240, speakerLabel: "S1", text: "QA signed off this morning."),
            LiveTimelineTurn(startTime: 360, speakerLabel: "Me", text: "Great, I'll publish the notes.")
        ]
        let items = [
            ContextItem(meetingID: meetingID, kind: .note, content: "[Decision] Ship v2.5 on Friday", timestamp: 180),
            ContextItem(meetingID: meetingID, kind: .note, content: "[Action] Ana to tag release candidate", timestamp: 240),
            ContextItem(meetingID: meetingID, kind: .note, content: "[Question] Do we notify beta users first?", timestamp: 300),
            ContextItem(meetingID: meetingID, kind: .note, content: "Double-check changelog date", timestamp: 420)
        ]

        let snapshot = LiveTimelineFormatter.format(
            meetingTitle: "Release Sync",
            meetingStartedAt: startedAt,
            turns: turns,
            contextItems: items,
            options: LiveTimelineOptions(timeZone: utc, includeTitleHeader: true))

        XCTAssertEqual(snapshot.entryCount, 7)
        XCTAssertEqual(snapshot.totalMatchedCount, 7)
        XCTAssertEqual(snapshot.turnCount, 3)
        XCTAssertEqual(snapshot.markerCount, 4)
        XCTAssertFalse(snapshot.truncated)

        let expected = """
            # Release Sync

            - 14:02 · Me: Let's review the rollout.
            - 14:03 · [Decision] Ship v2.5 on Friday
            - 14:04 · S1: QA signed off this morning.
            - 14:04 · [Action] Ana to tag release candidate
            - 14:05 · [Question] Do we notify beta users first?
            - 14:06 · Me: Great, I'll publish the notes.
            - 14:07 · [Note] Double-check changelog date
            """
        XCTAssertEqual(snapshot.text, expected)
    }

    func testRespectsInjectedNonUTCTimeZone() {
        let bogota = TimeZone(secondsFromGMT: -5 * 3600)!
        let turn = LiveTimelineTurn(startTime: 90, speakerLabel: "Ana", text: "Buenos días equipo.")
        let snapshot = LiveTimelineFormatter.format(
            meetingStartedAt: startedAt,
            turns: [turn],
            contextItems: [],
            options: LiveTimelineOptions(timeZone: bogota))

        XCTAssertEqual(snapshot.text, "- 09:01 · Ana: Buenos días equipo.")
    }

    func testEmptyAndSilentInputsProduceEmptySnapshotWithoutInventingText() {
        let meetingID = MeetingID()
        let silentTurns = [
            LiveTimelineTurn(startTime: 5, speakerLabel: "Them", text: ""),
            LiveTimelineTurn(startTime: 10, speakerLabel: "Me", text: "   \n\t  "),
            LiveTimelineTurn(startTime: 15, speakerLabel: "Them", text: "...")
        ]
        let emptyItems = [
            ContextItem(meetingID: meetingID, kind: .note, content: "   ", timestamp: 20),
            ContextItem(meetingID: meetingID, kind: .note, content: "[Decision]", timestamp: 25),
            ContextItem(meetingID: meetingID, kind: .objective, content: "Review budget", timestamp: 0)
        ]

        let snapshot = LiveTimelineFormatter.format(
            meetingTitle: "Quiet Call",
            meetingStartedAt: startedAt,
            turns: silentTurns,
            contextItems: emptyItems,
            options: LiveTimelineOptions(timeZone: utc, includeTitleHeader: true))

        XCTAssertEqual(snapshot.text, "")
        XCTAssertEqual(snapshot.entryCount, 0)
        XCTAssertEqual(snapshot.totalMatchedCount, 0)
        XCTAssertEqual(snapshot.markerCount, 0)
        XCTAssertEqual(snapshot.turnCount, 0)
        XCTAssertFalse(snapshot.truncated)
    }

    func testMarkersOnlyOmitsSpokenTurnsAndPreservesMilestones() {
        let meetingID = MeetingID()
        let turns = [
            LiveTimelineTurn(startTime: 60, speakerLabel: "Me", text: "Some spoken discussion.")
        ]
        let items = [
            ContextItem(meetingID: meetingID, kind: .note, content: "[Decision] Keep local-only storage", timestamp: 120),
            ContextItem(meetingID: meetingID, kind: .note, content: "[Action] Add unit tests", timestamp: 180)
        ]

        let snapshot = LiveTimelineFormatter.format(
            meetingStartedAt: startedAt,
            turns: turns,
            contextItems: items,
            options: LiveTimelineOptions(markersOnly: true, timeZone: utc))

        XCTAssertEqual(snapshot.entryCount, 2)
        XCTAssertEqual(snapshot.turnCount, 0)
        XCTAssertEqual(snapshot.markerCount, 2)
        XCTAssertFalse(snapshot.text.contains("Some spoken discussion"))
        XCTAssertTrue(snapshot.text.contains("- 14:02 · [Decision] Keep local-only storage"))
        XCTAssertTrue(snapshot.text.contains("- 14:03 · [Action] Add unit tests"))
    }

    func testLastMinutesWindowFiltersOlderEntriesAndClampsBounds() {
        XCTAssertEqual(LiveTimelineOptions.clampWindowMinutes(nil), LiveTimelineOptions.defaultWindowMinutes)
        XCTAssertEqual(LiveTimelineOptions.clampWindowMinutes(-10), LiveTimelineOptions.minimumWindowMinutes)
        XCTAssertEqual(LiveTimelineOptions.clampWindowMinutes(0), LiveTimelineOptions.minimumWindowMinutes)
        XCTAssertEqual(LiveTimelineOptions.clampWindowMinutes(10), 10)
        XCTAssertEqual(LiveTimelineOptions.clampWindowMinutes(120), LiveTimelineOptions.maximumWindowMinutes)

        let turns = [
            LiveTimelineTurn(startTime: 60, speakerLabel: "Me", text: "Early opening remark."),
            LiveTimelineTurn(startTime: 1_200, speakerLabel: "S1", text: "Recent milestone update.")
        ]
        let snapshot = LiveTimelineFormatter.format(
            meetingStartedAt: startedAt,
            turns: turns,
            contextItems: [],
            options: LiveTimelineOptions(
                lastMinutes: 10,
                referenceElapsed: 1_260,
                timeZone: utc))

        XCTAssertEqual(snapshot.entryCount, 1)
        XCTAssertFalse(snapshot.text.contains("Early opening remark"))
        XCTAssertTrue(snapshot.text.contains("14:20 · S1: Recent milestone update."))

        // Direct formatter callers passing very large windows must not overflow Int * 60.
        let unbounded = LiveTimelineFormatter.format(
            meetingStartedAt: startedAt,
            turns: turns,
            contextItems: [],
            options: LiveTimelineOptions(lastMinutes: .max, timeZone: utc))
        XCTAssertEqual(unbounded.entryCount, 2)
    }

    func testBoundedTruncationKeepsNewestEntriesAndRespectsCharacterCap() {
        let cap = 3
        let total = 6
        let turns = (0..<total).map { index in
            LiveTimelineTurn(
                startTime: TimeInterval((index + 1) * 60),
                speakerLabel: "Me",
                text: "Confirmed turn number \(index)")
        }

        let entryCapped = LiveTimelineFormatter.format(
            meetingStartedAt: startedAt,
            turns: turns,
            contextItems: [],
            options: LiveTimelineOptions(maxEntries: cap, timeZone: utc))

        XCTAssertEqual(entryCapped.entryCount, cap)
        XCTAssertEqual(entryCapped.totalMatchedCount, total)
        XCTAssertTrue(entryCapped.truncated)
        XCTAssertFalse(entryCapped.text.contains("Confirmed turn number 0"))
        XCTAssertTrue(entryCapped.text.contains("Confirmed turn number \(total - 1)"))

        let charCap = 90
        let charCapped = LiveTimelineFormatter.format(
            meetingStartedAt: startedAt,
            turns: turns,
            contextItems: [],
            options: LiveTimelineOptions(maxEntries: 50, maxCharacters: charCap, timeZone: utc))

        XCTAssertTrue(charCapped.truncated)
        XCTAssertLessThanOrEqual(charCapped.text.count, charCap)
        XCTAssertTrue(charCapped.text.contains("Confirmed turn number \(total - 1)"))
    }

    func testSanitizesNonFiniteAndNegativeOffsetsAndCollapsesMultilineText() {
        let turns = [
            LiveTimelineTurn(startTime: .nan, speakerLabel: "  ", text: "Line one\nline two"),
            LiveTimelineTurn(startTime: -45, speakerLabel: "S1", text: "Negative offset handled")
        ]
        let snapshot = LiveTimelineFormatter.format(
            meetingStartedAt: startedAt,
            turns: turns,
            contextItems: [],
            options: LiveTimelineOptions(timeZone: utc))

        XCTAssertEqual(snapshot.entryCount, 2)
        XCTAssertTrue(snapshot.text.contains("- 14:00 · Speaker: Line one line two"))
        XCTAssertTrue(snapshot.text.contains("- 14:00 · S1: Negative offset handled"))
    }
}
