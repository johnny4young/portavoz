import PortavozCore
import XCTest

final class MarkdownDocumentTests: XCTestCase {
    func testParsesGFMTableWithAlignmentsAndMultiRowBody() {
        let markdown = """
            Summary overview.

            | Feature | Owner | Target | Notes |
            | :--- | :---: | ---: | --- |
            | **Tables** | `Ana` | 100% | *Ready* |
            | Citations | Me | 42 | [link](https://example.com) |
            """

        let document = MarkdownDocument.parse(markdown)

        XCTAssertTrue(document.hasStructuredBlocks)
        XCTAssertEqual(document.blocks, [
            .paragraph("Summary overview."),
            .table(MarkdownTable(
                headers: ["Feature", "Owner", "Target", "Notes"],
                alignments: [.left, .center, .right, .left],
                rows: [
                    ["**Tables**", "`Ana`", "100%", "*Ready*"],
                    ["Citations", "Me", "42", "[link](https://example.com)"],
                ])),
        ])
    }

    func testParsesMinimalAlignmentsAndOptionalOuterPipes() {
        let markdown = """
            Left | Center | Right
            :- | :-: | -:
            a | b | c
            """

        let document = MarkdownDocument.parse(markdown)

        XCTAssertEqual(document.blocks, [
            .table(MarkdownTable(
                headers: ["Left", "Center", "Right"],
                alignments: [.left, .center, .right],
                rows: [["a", "b", "c"]])),
        ])
    }

    func testParsesSingleColumnAndHeaderOnlyTables() {
        let markdown = """
            | Topic |
            | --- |
            """

        let document = MarkdownDocument.parse(markdown)

        XCTAssertEqual(document.blocks, [
            .table(MarkdownTable(
                headers: ["Topic"],
                alignments: [.left],
                rows: [])),
        ])
    }

    func testHandlesEscapedPipesAndBackslashParity() {
        let markdown = #"""
            | Pattern | Rendered | Trailing |
            | --- | --- | --- |
            | a \| b | `x \| y` | end\|
            | path\\| next | \\\|pipe | ok |
            """#

        let document = MarkdownDocument.parse(markdown)

        XCTAssertEqual(document.blocks, [
            .table(MarkdownTable(
                headers: ["Pattern", "Rendered", "Trailing"],
                alignments: [.left, .left, .left],
                rows: [
                    ["a | b", "`x | y`", "end|"],
                    ["path\\\\", "next", "\\\\|pipe"],
                ])),
        ])
    }

    func testNormalizesUnevenBodyRowsToHeaderColumnCount() {
        let markdown = """
            | A | B | C |
            | --- | --- | --- |
            | only-one |
            | 1 | 2 | 3 | 4 | 5 |
            | | middle | |
            """

        let document = MarkdownDocument.parse(markdown)

        XCTAssertEqual(document.blocks, [
            .table(MarkdownTable(
                headers: ["A", "B", "C"],
                alignments: [.left, .left, .left],
                rows: [
                    ["only-one", "", ""],
                    ["1", "2", "3"],
                    ["", "middle", ""],
                ])),
        ])
    }

    func testRejectsMismatchedHeadersSetextHeadingsAndInvalidDelimiters() {
        let mismatched = """
            | A | B | C |
            | --- | --- |
            | 1 | 2 | 3 |
            """
        XCTAssertEqual(MarkdownDocument.parse(mismatched).blocks, [
            .paragraph("| A | B | C |"),
            .paragraph("| --- | --- |"),
            .paragraph("| 1 | 2 | 3 |"),
        ])

        let setext = """
            Section Title
            ---
            """
        XCTAssertFalse(MarkdownDocument.containsStructuredBlocks(setext))

        let invalidDelimiter = """
            | A | B |
            | :--- | --x |
            | 1 | 2 |
            """
        XCTAssertFalse(MarkdownDocument.containsStructuredBlocks(invalidDelimiter))

        let spaceInDelimiter = """
            | A | B |
            | : --- | --- |
            """
        XCTAssertFalse(MarkdownDocument.containsStructuredBlocks(spaceInDelimiter))
    }

    func testDoesNotParseTablesInsideFencedCodeBlocks() {
        let markdown = """
            ```markdown
            | A | B |
            | --- | --- |
            | 1 | 2 |
            ```

            ~~~
            | C | D |
            | --- | --- |
            ~~~
            """

        let document = MarkdownDocument.parse(markdown)

        XCTAssertEqual(document.blocks, [
            .codeBlock(
                language: "markdown",
                code: "| A | B |\n| --- | --- |\n| 1 | 2 |"),
            .codeBlock(
                language: nil,
                code: "| C | D |\n| --- | --- |"),
        ])
    }

    func testUnclosedFenceStaysLiteralText() {
        XCTAssertEqual(MarkdownDocument.parse("```swift\n## Later\n- item").blocks, [
            .paragraph("```swift"),
            .heading(level: 2, text: "Later"),
            .bullet(text: "item"),
        ])
    }

    func testTerminatesTableOnBlankLineHeadingBulletOrNonPipeParagraph() {
        let markdown = """
            | Col | Value |
            | --- | --- |
            | Alpha | 1 |
            ## Next Heading
            - Bullet item
            - ▸ Coauthored note
            > Quote
            """

        let document = MarkdownDocument.parse(markdown)

        XCTAssertEqual(document.blocks, [
            .table(MarkdownTable(
                headers: ["Col", "Value"],
                alignments: [.left, .left],
                rows: [["Alpha", "1"]])),
            .heading(level: 2, text: "Next Heading"),
            .bullet(text: "Bullet item"),
            .coauthorBullet(text: "Coauthored note"),
            .blockquote(text: "Quote"),
        ])
    }

    func testHandlesCRLFLineEndingsWithoutSplittingClusters() {
        let markdown = "| Col 1 | Col 2 |\r\n| :--- | ---: |\r\n| A | B |\r\n\r\nFollowing line."

        let document = MarkdownDocument.parse(markdown)

        XCTAssertEqual(document.blocks, [
            .table(MarkdownTable(
                headers: ["Col 1", "Col 2"],
                alignments: [.left, .right],
                rows: [["A", "B"]])),
            .paragraph("Following line."),
        ])
    }

    func testNormalizesLineBreakTagsOutsideInlineCode() {
        XCTAssertEqual(
            MarkdownDocument.normalizingLineBreakTags(
                in: "First<br>Second<br/>Third<br />`<br>`"),
            "First\nSecond\nThird\n`<br>`")
    }

    func testContainsStructuredBlocksDistinguishesPlainProse() {
        XCTAssertFalse(MarkdownDocument.containsStructuredBlocks(
            "Plain answer with **bold** and `code` [1]."))
        XCTAssertFalse(MarkdownDocument.containsStructuredBlocks(
            "Line 1\n\nLine 2"))
        XCTAssertTrue(MarkdownDocument.containsStructuredBlocks(
            "| A | B |\n| --- | --- |\n| 1 | 2 |"))
        XCTAssertTrue(MarkdownDocument.containsStructuredBlocks("## Decisions"))
        XCTAssertTrue(MarkdownDocument.containsStructuredBlocks("- Item"))
    }
}
