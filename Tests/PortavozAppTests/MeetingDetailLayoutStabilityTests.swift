import AppKit
@testable import ApplicationKit
import Observation
import PortavozCore
import SwiftUI
import XCTest

@testable import portavoz_app

/// Reproduction and regression tests for Meeting Detail layout stability on deep
/// seeks, redundant page/line layout measurements, and docked-player minSize probes.
@MainActor
final class MeetingDetailLayoutStabilityTests: XCTestCase {
    func testDeepSeekAndTallCardScrollPastSettleWithoutLayoutLoop() async {
        for width in [CGFloat(880), CGFloat(1_112)] {
            let model = DeepSeekHostModel(stackTallCardsAt: [0, 12, 48, 95, 150, 210, 260])
            let counter = LayoutPassCounter()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: 863),
                styleMask: [.borderless],
                backing: .buffered,
                defer: true)
            window.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: DeepSeekHostView(model: model, counter: counter))
            hosting.sizingOptions = [.minSize]
            window.contentView = hosting

            await settle(window)

            // Exercise deep seeks (S2 click), scrolling past mega-tall margin cards,
            // and returning to the top across both one-column (880) and wide (1112) layouts.
            for target in [12, 24, 48, 70, 220, 310, 0, 220] {
                let beforePage = counter.pageLayouts
                let beforeMeasures = counter.transcriptMeasures
                model.seek(toRowIndex: target)
                await settle(window, rounds: 5)
                let duringPage = counter.pageLayouts - beforePage
                let duringMeasures = counter.transcriptMeasures - beforeMeasures

                let postStart = counter.pageLayouts
                await settle(window, rounds: 4)
                let postPage = counter.pageLayouts - postStart

                XCTAssertEqual(
                    postPage,
                    0,
                    "width \(width) target \(target): layout kept oscillating after settle (\(postPage) post layouts; initial=\(duringPage)/\(duringMeasures))")
                XCTAssertLessThan(
                    duringPage,
                    15,
                    "width \(width) target \(target): seek spiraled into \(duringPage) page layouts (\(duringMeasures) transcript measures)")
                XCTAssertLessThan(
                    duringMeasures,
                    20,
                    "width \(width) target \(target): seek over-measured transcript \(duringMeasures) times across \(duringPage) page layouts")
            }
            XCTAssertFalse(window.isVisible, "unit tests must not open real host windows")
        }
    }

    func testMeetingDetailPlayerSlotSkipsZeroMinSizeProbe() async {
        let counter = LayoutPassCounter()
        let view = MeetingDetailPlayerSlotLayout {
            MeasureCountingProbe(counter: counter) {
                ViewThatFits(in: .horizontal) {
                    HStack { Text("Skip silence"); Text("Only my voice"); Text("Reduce echo") }
                    Text("Compact")
                }
            }
        }
        let hosting = NSHostingController(rootView: view)
        XCTAssertEqual(hosting.sizeThatFits(in: .zero), .zero)
        XCTAssertEqual(counter.transcriptMeasures, 0, "zero-size minSize probe must not measure the player bar")
        XCTAssertGreaterThan(hosting.sizeThatFits(in: CGSize(width: 800, height: 120)).height, 0)
        XCTAssertGreaterThan(counter.transcriptMeasures, 0)
    }

    func testMeetingDetailPageLayoutCachesMeasurementBetweenSizeAndPlace() async {
        let counter = LayoutPassCounter()
        let view = MeetingDetailPageLayout {
            Color.clear.frame(height: 180)
            Color.clear.frame(height: 220)
            MeasureCountingProbe(counter: counter) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(0..<10, id: \.self) { index in
                        Text("Row \(index)").frame(height: 24)
                    }
                }
            }
        }
        .frame(width: 900)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: view)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        // One layout pass must measure the transcript at most once per sizeThatFits
        // (not again in placeSubviews and not 3x via concrete-height VStack.prioritize).
        XCTAssertEqual(
            counter.transcriptMeasures,
            1,
            "expected cached single-pass measurement, saw \(counter.transcriptMeasures) transcript measures")
    }

    private func settle(_ window: NSWindow, rounds: Int = 4) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(50))
            window.contentView?.updateConstraintsForSubtreeIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }
}

@MainActor
private final class LayoutPassCounter {
    var pageLayouts = 0
    var transcriptMeasures = 0
}

private struct PageLayoutProbe: Layout {
    let counter: LayoutPassCounter

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        MainActor.assumeIsolated { counter.pageLayouts += 1 }
        return subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
    }
}

private struct MeasureCountingProbe: Layout {
    let counter: LayoutPassCounter

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        MainActor.assumeIsolated { counter.transcriptMeasures += 1 }
        return subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
    }
}

@MainActor
@Observable
private final class DeepSeekHostModel {
    let speakers: [Speaker]
    let voiceCast: VoiceCast
    let content: MeetingTranscriptContent
    let margin: MeetingMarginNotesContext
    var focusedRowID: UUID?
    var revealCount = 0

    init(stackTallCardsAt notedRows: [Int] = [12, 48, 95, 150, 210, 260]) {
        let meetingID = MeetingID()
        let me = Speaker(meetingID: meetingID, label: "S1", displayName: "Me", isMe: true)
        let s2 = Speaker(meetingID: meetingID, label: "S2", displayName: nil, isMe: false)
        let s3 = Speaker(meetingID: meetingID, label: "S3", displayName: "Ana", isMe: false)
        self.speakers = [me, s2, s3]

        let longParagraph = Array(
            repeating: "We walked through the deployment timeline and verified every dependency across both services before locking the release window for Friday afternoon.",
            count: 5
        ).joined(separator: " ")

        var segments: [TranscriptSegment] = []
        for index in 0..<320 {
            let speaker: Speaker
            if index % 9 == 0 {
                speaker = s2
            } else if index % 3 == 0 {
                speaker = me
            } else {
                speaker = s3
            }
            let text: String
            switch index % 7 {
            case 0: text = longParagraph
            case 1: text = "Yes."
            case 2: text = "Got it, makes sense."
            case 3: text = longParagraph + " " + longParagraph
            default: text = "Let's check item \(index) and confirm who owns the follow-up."
            }
            let start = TimeInterval(index) * 5
            segments.append(TranscriptSegment(
                meetingID: meetingID,
                speakerID: speaker.id,
                channel: speaker.isMe ? .microphone : .system,
                text: text,
                startTime: start,
                endTime: start + 4.5,
                isFinal: true))
        }
        let chapters: [TimeInterval: String] = [
            0: "Intro",
            300: "Architecture",
            600: "Timeline",
            900: "Risks",
            1100: "Release"
        ]
        let content = MeetingTranscriptContent.accepted(
            baseTranscriptRevision: 1,
            segments: segments,
            chapterTitles: chapters)
        self.content = content
        self.voiceCast = VoiceCast(speakers: speakers, lines: segments)

        var byRow: [UUID: [MeetingMarginNote]] = [:]
        for rowIndex in notedRows {
            let row = content.rows[rowIndex]
            let count = (rowIndex == 0 || rowIndex == 12) ? 4 : 1
            byRow[row.id] = (0..<count).map { cardIndex in
                let item = ContextItem(
                    meetingID: meetingID,
                    kind: .note,
                    content: "Margin note \(cardIndex) anchored to row \(rowIndex) with enough text to sit several lines tall beside the transcript.",
                    timestamp: row.startTime)
                return MeetingMarginNote(rowID: row.id, kind: .note(item))
            }
        }
        let marginNotes = MeetingMarginNotes(byRow: byRow)
        self.margin = MeetingMarginNotesContext(
            notes: marginNotes,
            cast: voiceCast,
            decisionConfirmations: [:],
            ownerChoices: [],
            confirmDecision: { _, _ in },
            retractDecisionTopic: { _ in },
            setDone: { _, _ in },
            commitments: MeetingCommitmentInboxActions(
                focusEvidence: { _ in },
                confirm: { _, _, _, _ in true },
                dismiss: { _ in true },
                deferUntil: { _, _ in true }),
            keepAutomaticName: { _ in },
            undoAutomaticName: { _ in })
    }

    func seek(toRowIndex index: Int) {
        focusedRowID = content.rows[index].id
        revealCount += 1
    }
}

private struct DeepSeekHostView: View {
    let model: DeepSeekHostModel
    let counter: LayoutPassCounter

    var body: some View {
        MeetingDetailViewportLayout {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear.frame(height: 160)
                    PageLayoutProbe(counter: counter) {
                        MeetingDetailPageLayout {
                            Color.clear.frame(height: 420)
                            Color.clear.frame(height: 360)
                            MeasureCountingProbe(counter: counter) {
                                TranscriptSegmentsView(
                                    content: model.content,
                                    speakers: model.speakers,
                                    voiceCast: model.voiceCast,
                                    player: nil,
                                    focusedRowID: model.focusedRowID,
                                    revealCount: model.revealCount,
                                    onSeek: { _ in },
                                    onRenameTap: { _ in },
                                    canCorrect: { _ in true },
                                    onCorrect: { _ in },
                                    margin: model.margin)
                            }
                            .layoutValue(key: MeetingTranscriptHoldsMarginNotes.self, value: true)
                        }
                    }
                }
                .padding(.vertical, 16)
                .meetingPageColumn()
            }
        }
    }
}
