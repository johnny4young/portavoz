import Foundation

/// Provider-neutral formatter for structured per-chunk map-phase notes so
/// decisions, commitments (with owners/deadlines), blockers, and `[E#]` source
/// tags survive multi-level map-reduce condensation on long meetings.
public enum StructuredChunkNotesFormatter {
    public static func render(
        decisions: [String],
        commitments: [String],
        openItems: [String],
        facts: [String]
    ) -> String {
        var lines: [String] = []
        append(decisions, prefix: "Decision:", to: &lines)
        append(commitments, prefix: "Commitment:", to: &lines)
        append(openItems, prefix: "Open:", to: &lines)
        append(facts, prefix: "Fact:", to: &lines)
        return lines.joined(separator: "\n")
    }

    private static func append(_ items: [String], prefix: String, to lines: inout [String]) {
        for raw in items {
            let clean = raw
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            guard !clean.isEmpty else { continue }
            lines.append("- \(prefix) \(clean)")
        }
    }
}

#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26.0, iOS 26.0, *)
@Generable(description: "Structured factual notes extracted from one meeting transcript chunk")
struct CondensedChunkNotes {
    @Guide(
        description:
            "Explicit decisions reached in this excerpt, with exact speaker labels and [E#] tags; empty if none",
        .maximumCount(6)
    )
    var decisions: [String]

    @Guide(
        description:
            "Explicit commitments with owner speaker label, spoken deadline if any, and [E#] tags; empty if none",
        .maximumCount(6)
    )
    var commitments: [String]

    @Guide(
        description:
            "Blockers, risks, or unresolved questions mentioned in this excerpt with [E#] tags; empty if none",
        .maximumCount(6)
    )
    var openItems: [String]

    @Guide(
        description:
            "Key factual context, metrics, or numbers not covered above, with speaker labels and [E#] tags",
        .maximumCount(6)
    )
    var facts: [String]

    var rendered: String {
        StructuredChunkNotesFormatter.render(
            decisions: decisions,
            commitments: commitments,
            openItems: openItems,
            facts: facts)
    }
}
#endif
