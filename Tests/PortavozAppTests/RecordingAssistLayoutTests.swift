import ApplicationKit
import Foundation
import PortavozCore
import XCTest

@testable import portavoz_app

/// The assist area was pinned at 260 pt while the captions took every flexible
/// point, so a taller window grew only the captions and eight panels shared one
/// scroll. These pin the split, the tab set and the single focus slot (D504).
final class RecordingAssistLayoutTests: XCTestCase {
    func testAReplacedCardCountsAsUnreadUntilTheCompanionTabShowsIt() {
        let kept = UUID()
        let replaced = UUID()
        let replacement = UUID()
        var unread = RecordingAssistUnread()
        unread.observe([kept, replaced], showingCompanion: true)

        unread.observe([kept, replacement], showingCompanion: false)

        XCTAssertEqual(
            unread.count(in: [kept, replacement]), 1,
            "a replacement is unread even when the number of cards stays unchanged")

        unread.markSeen([kept, replacement])

        XCTAssertEqual(unread.count(in: [kept, replacement]), 0)
    }

    func testTheAssistAreaGrowsWithTheWindow() {
        let short = RecordingAssistLayout.split(total: 600, fraction: 0.42)
        let tall = RecordingAssistLayout.split(total: 1_000, fraction: 0.42)

        XCTAssertGreaterThan(
            tall.assist, short.assist,
            "a taller window must grow the assist area, not only the captions")
        XCTAssertGreaterThan(tall.captions, short.captions)
        XCTAssertEqual(
            short.captions + short.assist,
            600 - RecordingAssistLayout.dividerHeight,
            accuracy: 0.5,
            "the two zones plus the divider must fill the height")
        XCTAssertEqual(
            tall.captions + tall.assist,
            1_000 - RecordingAssistLayout.dividerHeight,
            accuracy: 0.5)
    }

    func testNeitherZoneCanBeSqueezedBelowItsFloor() {
        let allAssist = RecordingAssistLayout.split(total: 900, fraction: 5)
        XCTAssertGreaterThanOrEqual(
            allAssist.captions, RecordingAssistLayout.minimumCaptionsHeight)

        let allCaptions = RecordingAssistLayout.split(total: 900, fraction: -5)
        XCTAssertGreaterThanOrEqual(
            allCaptions.assist, RecordingAssistLayout.minimumAssistHeight)
    }

    func testAWindowTooShortForBothFloorsShrinksThemTogether() {
        let floors = RecordingAssistLayout.minimumCaptionsHeight
            + RecordingAssistLayout.minimumAssistHeight

        // Paying one floor in full drove the other to zero, and with several
        // banners stacked on a small window that meant no captions at all.
        // The sweep starts at the divider height, where the arithmetic used to
        // round its way to a negative frame.
        for step in stride(from: 0.0, through: 400.0, by: 0.5) {
            let total = RecordingAssistLayout.dividerHeight + CGFloat(step)
            let split = RecordingAssistLayout.split(total: total, fraction: 0.42)
            XCTAssertGreaterThanOrEqual(
                split.captions, 0, "negative caption height at \(total)")
            XCTAssertGreaterThanOrEqual(
                split.assist, 0, "negative assist height at \(total)")
            XCTAssertEqual(
                split.captions + split.assist,
                total - RecordingAssistLayout.dividerHeight,
                accuracy: 0.001,
                "the two zones must account for every usable point at \(total)")
        }

        // Above a couple of points, neither zone may vanish.
        for total in stride(from: CGFloat(20), through: floors, by: 5) {
            let split = RecordingAssistLayout.split(total: total, fraction: 0.42)
            XCTAssertGreaterThan(
                split.captions, 0,
                "the meeting's words must never be squeezed out at \(total)")
            XCTAssertGreaterThan(split.assist, 0, "total \(total)")
        }
    }

    func testAShortWindowKeepsTheAssistFloorWhileOneClearCaptionLineFits() {
        typealias Layout = RecordingAssistLayout
        let floors = Layout.minimumCaptionsHeight + Layout.minimumAssistHeight
        let compact = Layout.compactCaptionsHeight + Layout.minimumAssistHeight
        for usable in stride(from: compact, to: floors, by: 1) {
            let split = Layout.split(total: usable + Layout.dividerHeight, fraction: 0.42)
            XCTAssertEqual(split.assist, Layout.minimumAssistHeight, "usable \(usable)")
            XCTAssertGreaterThanOrEqual(split.captions, Layout.compactCaptionsHeight)
        }
        var previous = Layout.split(total: Layout.dividerHeight + 1, fraction: 0.42)
        for usable in stride(from: CGFloat(2), to: compact, by: 1) {
            let split = Layout.split(total: usable + Layout.dividerHeight, fraction: 0.42)
            let share = usable * Layout.minimumCaptionsHeight / floors
            XCTAssertGreaterThanOrEqual(
                split.captions, min(Layout.compactCaptionsHeight, share) - 0.001,
                "below one clear line the captions keep their proportional share at \(usable)")
            XCTAssertLessThanOrEqual(split.assist - previous.assist, 2, "no jump at \(usable)")
            XCTAssertLessThanOrEqual(split.captions - previous.captions, 2, "no jump at \(usable)")
            previous = split
        }
    }

    func testANonFiniteHeightYieldsNothingRatherThanNaN() {
        let split = RecordingAssistLayout.split(total: .infinity, fraction: 0.42)

        XCTAssertEqual(split.captions, 0)
        XCTAssertEqual(split.assist, 0)
    }

    func testClampRejectsRunawayAndNonFiniteFractions() {
        XCTAssertEqual(RecordingAssistLayout.clamp(0.9), RecordingAssistLayout.maximumFraction)
        XCTAssertEqual(RecordingAssistLayout.clamp(0.01), RecordingAssistLayout.minimumFraction)
        XCTAssertEqual(RecordingAssistLayout.clamp(.nan), RecordingAssistLayout.defaultFraction)
    }

    func testDraggingTheDividerUpGrowsTheAssistArea() {
        let grown = RecordingAssistLayout.fraction(
            from: 0.42, draggedUpBy: 100, total: 1_000)
        let shrunk = RecordingAssistLayout.fraction(
            from: 0.42, draggedUpBy: -100, total: 1_000)

        XCTAssertGreaterThan(grown, 0.42)
        XCTAssertLessThan(shrunk, 0.42)
        XCTAssertEqual(
            RecordingAssistLayout.fraction(from: 0.42, draggedUpBy: 10_000, total: 1_000),
            RecordingAssistLayout.maximumFraction,
            "a long drag stops at the bound instead of collapsing the captions")
    }

    func testTheAssistAreaKeepsFourTabsLedByApuntador() {
        XCTAssertEqual(RecordingAssistTab.allCases, [.companion, .summary, .objectives, .notes])
    }

    func testVoicesAndThePanelShareARowOnlyWhenBothFit() {
        let needed = RecordingStageLayout.minimumVoicesWidth + RecordingStageLayout.columnGap
            + RecordingStageLayout.panelWidth + 2 * RecordingStageLayout.horizontalPadding
        XCTAssertTrue(RecordingStageLayout.isSideBySide(width: needed))
        XCTAssertFalse(RecordingStageLayout.isSideBySide(width: needed - 1))
        XCTAssertFalse(
            RecordingStageLayout.isSideBySide(width: 900 - 232),
            "the narrowest window stacks the panel under the captions")
    }

    func testAShortStageFoldsVoiceRowsBeforeTheCaptionsLoseTheirFloor() {
        typealias Layout = RecordingStageLayout
        // A 1024 x 768 display leaves the stage about 400 pt: six rows left the captions nothing.
        XCTAssertEqual(Layout.voices(height: 400, sideBySide: true), .rows(3))
        XCTAssertEqual(Layout.voices(height: .infinity, sideBySide: true), .rows(3))
        // Beside the panel only the strip and the captions sit under the table.
        XCTAssertEqual(Layout.voices(height: 474, sideBySide: true), .rows(6))
        XCTAssertEqual(Layout.voices(height: 473, sideBySide: true), .rows(5))
        XCTAssertEqual(Layout.voices(height: 726, sideBySide: false), .rows(6))
        XCTAssertEqual(Layout.voices(height: 725, sideBySide: false), .rows(5))
    }

    func testAStackedStageTooShortForTheTableShowsOnlyWhoLeads() {
        typealias Layout = RecordingStageLayout
        XCTAssertEqual(Layout.voices(height: 576, sideBySide: false), .rows(1))
        XCTAssertEqual(Layout.voices(height: 575, sideBySide: false), .leadOnly)
        XCTAssertEqual(Layout.voices(height: 430, sideBySide: false), .leadOnly)
        XCTAssertEqual(Layout.voices(height: 0, sideBySide: false), .leadOnly)
        XCTAssertEqual(Layout.voices(height: .nan, sideBySide: false), .leadOnly)
    }

    func testAShortStageLowersTheSharedRowInsteadOfOverflowing() {
        XCTAssertEqual(
            RecordingStageLayout.rowMinimumHeight(height: 1_000), RecordingStageLayout.panelMinimumHeight)
        XCTAssertEqual(RecordingStageLayout.rowMinimumHeight(height: 400), 172)
        XCTAssertEqual(RecordingStageLayout.rowMinimumHeight(height: 100), 0)
    }

    func testThePanelKeepsTheBoardShareOfAWideRow() {
        XCTAssertEqual(RecordingStageLayout.panelWidth(for: 800), RecordingStageLayout.panelWidth)
        XCTAssertEqual(RecordingStageLayout.panelWidth(for: 1662), 551)
    }

    func testBesideThePanelTheStripAndCaptionsRunFullWidthUnderTheRow() {
        let frames = RecordingStageLayout.frames(
            size: CGSize(width: 1_000, height: 700), sideBySide: true, voicesHeight: 240, assistFraction: 0.42)
        XCTAssertNil(frames.divider, "nothing to split beside the voices")
        XCTAssertEqual(frames.panel.width, RecordingStageLayout.panelWidth(for: 1_000))
        XCTAssertEqual(frames.panel.maxX, 980)
        XCTAssertEqual(frames.voices.maxX + RecordingStageLayout.columnGap, frames.panel.minX)
        XCTAssertEqual(frames.panel.height, RecordingStageLayout.panelMinimumHeight, "the row keeps the panel's floor")
        XCTAssertEqual(frames.strip.minY, frames.panel.maxY + RecordingStageLayout.spacing)
        XCTAssertEqual(frames.captions.minY, frames.strip.maxY + RecordingStageLayout.spacing)
        XCTAssertEqual(frames.captions.maxY, 700)
        XCTAssertEqual(frames.captions.width, 960)
    }

    func testStackedTheDividerSplitsWhatTheVoicesAndStripLeave() {
        let frames = RecordingStageLayout.frames(
            size: CGSize(width: 668, height: 900), sideBySide: false, voicesHeight: 100, assistFraction: 0.42)
        let total = RecordingStageLayout.assistSplitTotal(stageHeight: 900, voicesHeight: 100)
        let split = RecordingAssistLayout.split(total: total, fraction: 0.42)
        XCTAssertEqual(frames.voices.width, 628)
        XCTAssertEqual(frames.captions.minY, frames.strip.maxY + RecordingStageLayout.spacing)
        XCTAssertEqual(frames.captions.height, split.captions)
        XCTAssertEqual(frames.divider?.minY, frames.captions.maxY)
        XCTAssertEqual(frames.divider?.width, 668, "the divider's pointer target spans the stage")
        XCTAssertEqual(frames.panel.minY, frames.divider?.maxY)
        XCTAssertEqual(frames.panel.height, split.assist)
        XCTAssertEqual(frames.panel.maxY, 900)
    }

    func testAStageShorterThanItsContentNeverPlacesAPartOutsideIt() {
        let cases: [(CGSize, Bool, CGFloat)] = [
            (CGSize(width: 600, height: 150), false, 66), (CGSize(width: 1_000, height: 260), true, 200)
        ]
        for (size, sideBySide, voices) in cases {
            let frames = RecordingStageLayout.frames(
                size: size, sideBySide: sideBySide, voicesHeight: voices, assistFraction: 0.42)
            let parts = [frames.voices, frames.strip, frames.captions, frames.panel]
                + [frames.divider].compactMap { $0 }
            for frame in parts {
                XCTAssertGreaterThanOrEqual(frame.minY, 0)
                XCTAssertLessThanOrEqual(frame.maxY, size.height, "\(frame) in \(size)")
            }
        }
    }

    func testFootFactsDropCallSafeThenTheLanguageWhenNarrow() {
        let facts = RecordingCaptureFact.all(input: "MacBook Pro Microphone", callSafe: true, language: "English, auto")
        XCTAssertEqual(facts.map(\.kind), [.input, .callSafe, .language], "the board's order")
        XCTAssertEqual(
            RecordingCaptureFact.variants(facts).map { $0.map(\.kind) },
            [[.input, .callSafe, .language], [.input, .language], [.input], [.language]])
        let unnamed = RecordingCaptureFact.all(input: nil, callSafe: false, language: "Auto-detect")
        XCTAssertEqual(
            RecordingCaptureFact.fitting(unnamed, width: 10, separator: 0) { _ in 10 }.map(\.kind), [.language])
    }

    func testFootFactsShowTheWidestSetThatFitsAndNeverTruncate() {
        let facts = RecordingCaptureFact.all(input: "Mic", callSafe: true, language: "English")
        let width: (String) -> CGFloat = { CGFloat($0.count * 10) }
        // Mic 30 · call-safe 200 · English 70, separators 10 each.
        XCTAssertEqual(
            RecordingCaptureFact.fitting(facts, width: 320, separator: 10, measure: width).map(\.kind),
            [.input, .callSafe, .language])
        XCTAssertEqual(
            RecordingCaptureFact.fitting(facts, width: 319, separator: 10, measure: width).map(\.kind),
            [.input, .language])
        XCTAssertEqual(
            RecordingCaptureFact.fitting(facts, width: 60, separator: 10, measure: width).map(\.kind), [.input])
        XCTAssertTrue(RecordingCaptureFact.fitting(facts, width: 29, separator: 10, measure: width).isEmpty)
    }

    func testTheFooterNamesThePinnedOrTheHeardLanguage() {
        XCTAssertEqual(RecordingCaptureFact.language(policy: .fixed(.spanish), spoken: "en"), "Español")
        XCTAssertEqual(RecordingCaptureFact.language(policy: .automatic, spoken: "es"), "Español, auto")
        XCTAssertEqual(RecordingCaptureFact.language(policy: .automatic, spoken: "en"), "English, auto")
        XCTAssertEqual(
            RecordingCaptureFact.language(policy: .automatic, spoken: nil), "Auto-detect",
            "a mixed or silent meeting says it is still detecting")
    }

    @MainActor
    func testFooterLanguageSamplesNewRowsAndResetsWithTheCapture() async {
        let model = RecordingCaptureFactsModel()
        model.apply(
            microphone: StartRecordingMicrophone(name: "Mic", isCallSafe: true), language: .automatic, session: nil)
        XCTAssertEqual(model.inputName, "Mic")
        XCTAssertTrue(model.isCallSafe)
        let meeting = Meeting(title: "Sync", startedAt: Date())
        func row(_ index: Int, _ language: String) -> TranscriptSegment {
            TranscriptSegment(
                meetingID: meeting.id, channel: .system, text: "row \(index)", language: language,
                startTime: Double(index), endTime: Double(index) + 1, isFinal: true)
        }
        var rows = (0..<RecordingCaptureFactsModel.eagerRows).map { row($0, "es") }
        model.sample(rows)
        XCTAssertEqual(model.spokenLanguage, "es", "the sixth row is still sampled")
        rows += [row(6, "en"), row(7, "en")]
        model.sample(rows)
        XCTAssertEqual(model.spokenLanguage, "es", "after the sixth, every third new row")
        rows.append(row(8, "en"))
        model.sample(rows)
        XCTAssertNil(model.spokenLanguage, "a mixed window hears no single language")

        model.apply(microphone: nil, language: .fixed(.spanish), session: nil)
        XCTAssertNil(model.inputName)
        XCTAssertFalse(model.isCallSafe)
        model.sample(rows)
        XCTAssertNil(model.spokenLanguage, "a pinned language is never detected")
        XCTAssertEqual(model.languageLabel, "Español")
    }

    func testTheFocusSlotPrefersWhatTheUserIsWaitingFor() {
        let card = UUID()
        XCTAssertEqual(
            RecordingFocusSlot.resolve(
                hasCatchUp: true, directedCardID: card, hasNextQuestion: true),
            .catchUp,
            "the user pressed Catch me up seconds ago")
        XCTAssertEqual(
            RecordingFocusSlot.resolve(
                hasCatchUp: false, directedCardID: card, hasNextQuestion: true),
            .nextQuestion,
            "a card that also lives in the Companion tab must not eat the "
                + "suggestion the user just asked for")
        XCTAssertEqual(
            RecordingFocusSlot.resolve(
                hasCatchUp: false, directedCardID: card, hasNextQuestion: false),
            .directedCard(card))
        XCTAssertEqual(
            RecordingFocusSlot.resolve(
                hasCatchUp: false, directedCardID: nil, hasNextQuestion: false),
            .none)
    }
}
