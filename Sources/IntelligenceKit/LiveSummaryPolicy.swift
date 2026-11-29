import Foundation

/// Display policy for the rolling live summary: what the user sees during a
/// recording must feel accumulative. The model re-renders the whole summary
/// from accumulated notes each tick, and a render can come out shorter or
/// drop a section — replacing the display with it reads as the summary
/// "shrinking". These rules keep the visible summary monotonic.
public enum LiveSummaryPolicy {
    /// The accumulated notes get collapsed once they pass this size, keeping
    /// the per-tick render cost flat on arbitrarily long meetings.
    public static let notesCollapseThreshold = 6000

    /// A fresh render replaces the current display only when it isn't
    /// meaningfully shorter (≥ 90% of the current length). A shorter render
    /// is kept back — the notes it came from only ever grow, so the next
    /// tick recovers the lost content.
    public static func shouldReplace(current: String?, candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        guard let current, !current.isEmpty else { return true }
        return candidate.count * 10 >= current.count * 9
    }

    /// Model refinement of an extractive checkpoint is intentionally more
    /// concise than raw transcript quotes. Admit substantive synthesis when
    /// upgrading from extractive text (rejecting short refusal stubs); keep the
    /// monotonic 90% floor between consecutive model refinements.
    public static func shouldPublishRefinement(
        current: String?,
        candidate: String,
        replacesExtractive: Bool
    ) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let current, !current.isEmpty else { return true }
        if replacesExtractive {
            let wordCount = trimmed.split(whereSeparator: \.isWhitespace).count
            let floor = current.count >= 320
                ? max(80, min(160, current.count / 8))
                : max(24, current.count / 2)
            return trimmed.count >= floor && wordCount >= 8
        }
        return shouldReplace(current: current, candidate: trimmed)
    }
}
