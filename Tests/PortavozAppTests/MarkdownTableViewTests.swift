import AppKit
import ApplicationKit
import PortavozCore
import SwiftUI
import XCTest

@testable import portavoz_app

final class MarkdownTableLayoutMathTests: XCTestCase {
    func testLayoutMathFitsNarrowColumnsWithoutHorizontalScroll() {
        let solution = MarkdownTableLayoutMath.columnWidths(
            ideal: [90, 80, 120],
            unbreakable: [48, 48, 60],
            availableWidth: 500)

        XCTAssertFalse(solution.requiresHorizontalScroll)
        XCTAssertEqual(solution.columnWidths, [90, 80, 120])
        XCTAssertEqual(solution.totalContentWidth, 290)
    }

    func testLayoutMathWrapsWideContentWithinMediumPaneWithoutScroll() {
        let solution = MarkdownTableLayoutMath.columnWidths(
            ideal: [320, 260, 140],
            unbreakable: [80, 75, 65],
            availableWidth: 520)

        XCTAssertFalse(solution.requiresHorizontalScroll)
        let dividers = CGFloat(2) * MarkdownTableLayoutMath.dividerThickness
        XCTAssertLessThanOrEqual(solution.totalContentWidth + dividers, 520)
        for width in solution.columnWidths {
            XCTAssertGreaterThanOrEqual(width, 110)
        }
    }

    func testLayoutMathEnablesHorizontalScrollAndBoundsColumnsForWideTableInNarrowPane() {
        let solution = MarkdownTableLayoutMath.columnWidths(
            ideal: [200, 340, 280, 220, 310, 190],
            unbreakable: [90, 140, 120, 100, 130, 80],
            availableWidth: 340)

        XCTAssertTrue(solution.requiresHorizontalScroll)
        XCTAssertEqual(solution.columnWidths.count, 6)
        for width in solution.columnWidths {
            XCTAssertGreaterThanOrEqual(width, MarkdownTableLayoutMath.minimumEmptyColumnWidth)
            XCTAssertLessThanOrEqual(width, MarkdownTableLayoutMath.maximumScrollingColumnWidth)
        }
    }
}

@MainActor
final class MarkdownTableViewTests: XCTestCase {
    func testInlineRendererParsesFormattingLineBreaksAndValidCitationsOnly() async {
        let attr = MarkdownInlineRenderer.attributed(
            "**Bold** and *italic*<br>and `code`",
            normalizeLineBreaks: true)
        XCTAssertEqual(String(attr.characters), "Bold and italic\nand code")

        XCTAssertEqual(
            citationPieces("You own it [1]. Blocked [2][3] until [9].", citationCount: 3),
            ["You own it", "[1]", ". Blocked", "[2]", "[3]", " until [9]."])
        XCTAssertEqual(
            citationPieces("A web answer [1].", citationCount: 0), ["A web answer [1]."],
            "notes and web answers have no meeting rows, so their markers stay text")
        XCTAssertEqual(
            citationPieces("**Ana [1]** matched `[1]` and [see \\[2\\]](https://example.com)", citationCount: 2),
            ["Ana", "[1]", " matched [1] and see [2]"],
            "markers inside code spans and links stay text")

        let pieces = MarkdownInlineRenderer.pieces(
            of: MarkdownInlineRenderer.attributed("**Ana [1]**"), citationCount: 1)
        guard case .text(let bold) = pieces.first else { return XCTFail("expected a text run first") }
        XCTAssertEqual(bold.runs.first?.inlinePresentationIntent, .stronglyEmphasized)
    }

    private func citationPieces(_ raw: String, citationCount: Int) -> [String] {
        MarkdownInlineRenderer.pieces(
            of: MarkdownInlineRenderer.attributed(raw), citationCount: citationCount
        ).map { piece in
            switch piece {
            case .text(let run): String(run.characters)
            case .marker(let number): "[\(number)]"
            }
        }
    }

    func testTableViewAdaptsToNarrowAndWidePanesInLightAndDarkModes() async {
        let table = MarkdownTable(
            headers: ["Owner", "Scope", "Status", "Notes", "Deadline", "Confidence"],
            alignments: [.left, .left, .center, .left, .right, .right],
            rows: [
                [
                    "**Ana** [1]",
                    "Implement parser and `MarkdownTableView` grid renderer",
                    "Ready",
                    "Handles `inline code`, *emphasis*, and `<br>`<br>multi-line cells cleanly",
                    "Friday",
                    "98%"
                ],
                [
                    "Luis [2]",
                    "Export pipelines (`Slack`, `Notion`, `PDF`)",
                    "Done",
                    "Keeps column alignment and header repetition across page breaks",
                    "Monday",
                    "100%"
                ]
            ])

        for appearanceName: NSAppearance.Name in [.aqua, .darkAqua] {
            for width: CGFloat in [360, 580, 900] {
                let counter = ProbeCounter()
                let root = MeasureProbe(counter: counter) {
                    MarkdownTableView(table: table, citationCount: 2)
                        .frame(width: width)
                        .padding(12)
                }
                let (window, hosting) = makeHostWindow(
                    width: width + 24,
                    appearance: appearanceName,
                    rootView: root)
                await settle(window, rounds: 5)

                let postStart = counter.passes
                await settle(window, rounds: 4)
                let postDelta = counter.passes - postStart

                let measured = counter.lastSize
                XCTAssertEqual(postDelta, 0, "Table layout kept re-measuring at width \(width)")
                XCTAssertGreaterThan(measured.height, 80, "Table must have non-zero height at width \(width)")
                XCTAssertGreaterThan(hosting.fittingSize.height, 80)
                XCTAssertLessThanOrEqual(
                    measured.width,
                    width + 26,
                    "Scrolling table must remain bounded to viewport width \(width)")
                XCTAssertFalse(window.isVisible)
            }
        }
    }

    func testAskAnswerCardRendersStructuredTableAndPreservesHostStability() async {
        let markdown = """
            Two owners confirmed the rollout schedule [1]:

            | Owner | Target | Confidence |
            |:------|:------:|-----------:|
            | **Ana [1]** | Friday | 95% |
            | Luis [2] | Monday | 90% |
            """
        let doc = MarkdownDocument.parse(markdown)
        XCTAssertTrue(doc.hasStructuredBlocks)

        let card = AskAnswerCard(
            answer: markdown,
            document: doc,
            citationCount: 2,
            generatedFrom: "Portavoz · from 2 meetings",
            openCommitments: [],
            copied: false,
            identifier: "test",
            onCopy: {},
            onOpenCommitments: { _ in },
            status: nil)
            .frame(width: 480)

        let counter = ProbeCounter()
        let root = MeasureProbe(counter: counter) { card }
        let (window, hosting) = makeHostWindow(width: 500, appearance: .aqua, rootView: root)
        await settle(window, rounds: 5)
        let measured = counter.lastSize
        XCTAssertGreaterThan(measured.height, 140)
        XCTAssertGreaterThan(hosting.fittingSize.height, 140)
        XCTAssertLessThanOrEqual(measured.width, 502)
        XCTAssertFalse(window.isVisible)
    }

    private func makeHostWindow<Content: View>(
        width: CGFloat,
        appearance: NSAppearance.Name,
        rootView: Content
    ) -> (NSWindow, NSHostingView<Content>) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 800),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 800)
        window.contentView = hosting
        return (window, hosting)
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
private final class ProbeCounter {
    var passes = 0
    var lastSize: CGSize = .zero
}

private struct MeasureProbe: Layout {
    let counter: ProbeCounter

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        MainActor.assumeIsolated {
            counter.passes += 1
            counter.lastSize = size
        }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: proposal)
        }
    }
}
