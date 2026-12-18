import Foundation
import PortavozCore
import XCTest

final class SearchQueryHistoryPolicyTests: XCTestCase {
    func testNormalizerCollapsesWhitespaceRejectsBlankAndCapsLength() {
        XCTAssertNil(SearchQueryNormalizer.normalizeDisplay(""))
        XCTAssertNil(SearchQueryNormalizer.normalizeDisplay("   \n\t  "))
        XCTAssertEqual(
            SearchQueryNormalizer.normalizeDisplay("  Q4   planning\t\nreview  "),
            "Q4 planning review")

        let atLimit = String(repeating: "a", count: SearchQueryNormalizer.maximumQueryCharacters)
        XCTAssertEqual(SearchQueryNormalizer.normalizeDisplay(atLimit), atLimit)

        let overLimit = String(repeating: "a", count: SearchQueryNormalizer.maximumQueryCharacters + 1)
        XCTAssertNil(SearchQueryNormalizer.normalizeDisplay(overLimit))
        XCTAssertNil(SearchQueryNormalizer.canonicalKey(overLimit))
    }

    func testCanonicalKeyFoldsCaseDiacriticsAndWidthConsistently() {
        XCTAssertEqual(
            SearchQueryNormalizer.canonicalKey("  Café  Presupuestó  "),
            "cafe presupuesto")
        XCTAssertEqual(
            SearchQueryNormalizer.canonicalKey("CAFE   PRESUPUESTO"),
            SearchQueryNormalizer.canonicalKey("café presupuesto"))
        XCTAssertEqual(
            SearchQueryNormalizer.canonicalKey("ｐｌａｎｎｉｎｇ  Q4"),
            "planning q4")
    }

    func testFilterRanksPrefixSubstringThenTokensInMostRecentOrderExcludingExactMatch() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: "Plan",
                lastSearchedAt: now.addingTimeInterval(-10)),
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: "weekly plan review",
                lastSearchedAt: now.addingTimeInterval(-20)),
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: "planning roadmap",
                lastSearchedAt: now.addingTimeInterval(-30)),
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: "planificador Q4",
                lastSearchedAt: now.addingTimeInterval(-40)),
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: "Q4 budget",
                lastSearchedAt: now.addingTimeInterval(-50)),
        ]

        // Blank input returns newest entries up to the cap.
        XCTAssertEqual(
            SearchQueryHistoryFilter.suggestions(from: entries, matching: "   ", limit: 3).map(\.query),
            ["Plan", "weekly plan review", "planning roadmap"])
        XCTAssertTrue(
            SearchQueryHistoryFilter.suggestions(from: entries, matching: "", limit: 0).isEmpty)

        // Case-only variant stays visible as suggestion while exact display string is omitted.
        XCTAssertEqual(
            SearchQueryHistoryFilter.suggestions(from: entries, matching: "Plan", limit: 5).map(\.query),
            ["planning roadmap", "planificador Q4", "weekly plan review"])
        XCTAssertEqual(
            SearchQueryHistoryFilter.suggestions(from: entries, matching: "plan", limit: 5).map(\.query),
            ["Plan", "planning roadmap", "planificador Q4", "weekly plan review"])
    }

    func testFilterSupportsMultiTokenQueriesOutOfOrder() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: "Q3 design review with Marta",
                lastSearchedAt: now.addingTimeInterval(-10)),
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: "Marta approval timeline",
                lastSearchedAt: now.addingTimeInterval(-20)),
        ]

        XCTAssertEqual(
            SearchQueryHistoryFilter.suggestions(
                from: entries,
                matching: "Marta review",
                limit: 5
            ).map(\.query),
            ["Q3 design review with Marta"])
    }

    func testRecallMoveUpFromEmptyStepsReverseChronologicallyAndDownRestoresDraft() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let newest = SearchQueryHistoryEntry(id: UUID(), scope: .library, query: "newest", lastSearchedAt: now)
        let older = SearchQueryHistoryEntry(
            id: UUID(), scope: .library, query: "older", lastSearchedAt: now.addingTimeInterval(-10))
        let oldest = SearchQueryHistoryEntry(
            id: UUID(), scope: .library, query: "oldest", lastSearchedAt: now.addingTimeInterval(-20))
        let entries = [newest, older, oldest]

        // Moving Up on non-empty input yields nil so normal caret movement stays intact.
        XCTAssertNil(SearchQueryRecallState.moveUp(current: nil, currentQuery: "draft", entries: entries))
        XCTAssertNil(SearchQueryRecallState.moveUp(current: nil, currentQuery: "", entries: []))

        let step1 = SearchQueryRecallState.moveUp(current: nil, currentQuery: "", entries: entries)
        XCTAssertEqual(step1?.query, "newest")
        XCTAssertEqual(step1?.recall?.savedDraft, "")

        let step2 = SearchQueryRecallState.moveUp(
            current: step1?.recall, currentQuery: "newest", entries: entries)
        XCTAssertEqual(step2?.query, "older")

        let step3 = SearchQueryRecallState.moveUp(
            current: step2?.recall, currentQuery: "older", entries: entries)
        XCTAssertEqual(step3?.query, "oldest")

        // Clamps at oldest.
        let clamped = SearchQueryRecallState.moveUp(
            current: step3?.recall, currentQuery: "oldest", entries: entries)
        XCTAssertEqual(clamped?.query, "oldest")

        // Stepping down returns through newer items back to the original draft.
        let back1 = SearchQueryRecallState.moveDown(
            current: clamped?.recall, currentQuery: "oldest", entries: entries, suggestionLimit: 5)
        XCTAssertEqual(back1?.query, "older")

        let back2 = SearchQueryRecallState.moveDown(
            current: back1?.recall, currentQuery: "older", entries: entries, suggestionLimit: 5)
        XCTAssertEqual(back2?.query, "newest")

        let restored = SearchQueryRecallState.moveDown(
            current: back2?.recall, currentQuery: "newest", entries: entries, suggestionLimit: 5)
        XCTAssertEqual(restored?.query, "")
        XCTAssertNil(restored?.recall)
    }

    func testRecallMoveDownEntersFilteredSuggestionsAndPreservesTypedDraft() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = SearchQueryHistoryEntry(id: UUID(), scope: .library, query: "budget Q4", lastSearchedAt: now)
        let second = SearchQueryHistoryEntry(
            id: UUID(), scope: .library, query: "budget review", lastSearchedAt: now.addingTimeInterval(-5))
        let unrelated = SearchQueryHistoryEntry(
            id: UUID(), scope: .library, query: "hiring sync", lastSearchedAt: now.addingTimeInterval(-1))
        let entries = [first, unrelated, second]

        let down1 = SearchQueryRecallState.moveDown(
            current: nil,
            currentQuery: "bud",
            entries: entries,
            suggestionLimit: 5)
        XCTAssertEqual(down1?.query, "budget Q4")
        XCTAssertEqual(down1?.recall?.savedDraft, "bud")
        XCTAssertEqual(down1?.recall?.candidates.map(\.query), ["budget Q4", "budget review"])

        let down2 = SearchQueryRecallState.moveDown(
            current: down1?.recall,
            currentQuery: "budget Q4",
            entries: entries,
            suggestionLimit: 5)
        XCTAssertEqual(down2?.query, "budget review")

        let upBack = SearchQueryRecallState.moveUp(
            current: down2?.recall,
            currentQuery: "budget review",
            entries: entries)
        XCTAssertEqual(upBack?.query, "budget Q4")

        let restored = SearchQueryRecallState.moveUp(
            current: upBack?.recall,
            currentQuery: "budget Q4",
            entries: entries)
        XCTAssertEqual(restored?.query, "bud")
        XCTAssertNil(restored?.recall)
    }

    func testRecallReconcilesRemovedEntriesAndDrivesVisibleSuggestions() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = ["alpha", "beta", "gamma"].enumerated().map { offset, query in
            SearchQueryHistoryEntry(
                id: UUID(), scope: .library, query: query,
                lastSearchedAt: now.addingTimeInterval(-Double(offset)))
        }
        let recall = SearchQueryRecallState(
            direction: .reverseChronological, savedDraft: "", candidates: entries, selectedIndex: 2)

        // Removing the selected oldest entry clamps onto the new last candidate.
        let reconciled = recall.reconciled(with: Array(entries.prefix(2)))
        XCTAssertEqual(reconciled?.candidates, Array(entries.prefix(2)))
        XCTAssertEqual(reconciled?.selectedEntry, entries[1])
        XCTAssertNil(recall.reconciled(with: []))

        XCTAssertEqual(
            SearchQueryRecallState.visibleSuggestions(recall: recall, entries: entries, query: "", limit: 2),
            Array(entries.prefix(2)))
        XCTAssertEqual(
            SearchQueryRecallState.visibleSuggestions(recall: nil, entries: entries, query: "gam", limit: 2),
            [entries[2]])
    }
}
