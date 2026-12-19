import SwiftUI
import PortavozFeatureKit

/// The page scroll's slot above the player. It takes the size it is offered
/// without asking the scroll, so a minimum or ideal size query from the window
/// never lays the lazy transcript out at a width the page does not have.
struct MeetingDetailViewportLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let fallback = MeetingDetailPageMetrics.fallbackWidth
        return proposal.replacingUnspecifiedDimensions(by: CGSize(width: fallback, height: fallback))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? { nil }
}

/// The docked player's slot below the page scroll. Answers AppKit's zero-size
/// `minSize()` probe without measuring `MeetingPlayerBar`'s nested `ViewThatFits`.
struct MeetingDetailPlayerSlotLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if proposal.width == 0, proposal.height == 0 {
            return .zero
        }
        return subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }

    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? { nil }
}

/// The meeting page below its header: generated material, the margin and the
/// transcript, in that subview order. A wide detail puts the margin beside the
/// material, top-aligned with the standfirst, and gives the transcript the full
/// width so its notes can sit in the margin beside their lines; a narrower one
/// reads as one column with the margin between the material and the
/// transcript, so it never takes width from the reading column.
struct MeetingDetailPageLayout: Layout {
    struct Cache {
        var width: CGFloat = .nan
        var holdsNotes = false
        var frames: [CGRect] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? MeetingDetailPageMetrics.fallbackWidth
        let holdsNotes = subviews.last?[MeetingTranscriptHoldsMarginNotes.self] ?? false
        let frames = Self.frames(width: width, holdsNotes: holdsNotes, subviews: subviews)
        cache = Cache(width: width, holdsNotes: holdsNotes, frames: frames)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let holdsNotes = subviews.last?[MeetingTranscriptHoldsMarginNotes.self] ?? false
        let frames: [CGRect]
        if cache.width == bounds.width, cache.holdsNotes == holdsNotes, cache.frames.count == subviews.count {
            frames = cache.frames
        } else {
            frames = Self.frames(width: bounds.width, holdsNotes: holdsNotes, subviews: subviews)
        }
        cache.width = .nan
        for (subview, frame) in zip(subviews, frames) {
            // Propose height: nil so VStacks holding lazy transcript runs keep
            // their natural height instead of re-measuring min/max via prioritize.
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    // The default merges the subviews' guides by placing them again, which
    // lays the lazy transcript out a second time on every measurement.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }

    private static func frames(width: CGFloat, holdsNotes: Bool, subviews: Subviews) -> [CGRect] {
        MeetingDetailPageMetrics.frames(
            width: width, count: subviews.count, transcriptHoldsMarginNotes: holdsNotes
        ) { index, width in
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
    }
}

/// A transcript item across the page: the line in the reading column and, when
/// given, its notes in the margin beside it or folded under it. Widths come
/// from the proposal alone, so no measured width ever reaches view state.
struct MeetingTranscriptLineLayout: Layout {
    struct Cache {
        var width: CGFloat = .nan
        var arrangement = MeetingDetailPageMetrics.LineArrangement(frames: [], height: 0)
    }

    /// How far the line's active outline overhangs the page on each side.
    var overhang: CGFloat = 0
    /// Where folded notes sit inside the row, under the line's text.
    var foldedInsets = EdgeInsets()

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? MeetingDetailPageMetrics.fallbackWidth
        let arrangement = arrangement(width: width, subviews: subviews)
        cache = Cache(width: width, arrangement: arrangement)
        return CGSize(width: width, height: arrangement.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let arrangement: MeetingDetailPageMetrics.LineArrangement
        if cache.width == bounds.width, cache.arrangement.frames.count == subviews.count {
            arrangement = cache.arrangement
        } else {
            arrangement = self.arrangement(width: bounds.width, subviews: subviews)
        }
        cache.width = .nan
        for (subview, frame) in zip(subviews, arrangement.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    // No guides to merge; the default would place the line and notes to measure a row.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }

    private func arrangement(width: CGFloat, subviews: Subviews) -> MeetingDetailPageMetrics.LineArrangement {
        MeetingDetailPageMetrics.lineArrangement(
            width: width, overhang: overhang, hasNotes: subviews.count > 1, foldedInsets: foldedInsets
        ) { index, width in
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
    }
}

/// Set on the transcript when a line carries margin notes, which need the
/// margin clear beside them.
struct MeetingTranscriptHoldsMarginNotes: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    /// The page column: side gutters, capped and centred past the readable width.
    func meetingPageColumn() -> some View {
        padding(.horizontal, MeetingDetailPageMetrics.sideGutter)
            .frame(maxWidth: MeetingDetailPageMetrics.maximumPageWidth, alignment: .topLeading)
            .frame(maxWidth: .infinity)
    }
}

enum MeetingDetailPageMetrics {
    static let gap: CGFloat = 28
    static let sectionSpacing: CGFloat = 16
    static let minimumMainWidth: CGFloat = 540
    static let marginRange: ClosedRange<CGFloat> = 260...300
    /// Past this the lines grow too long to read; the page centres instead.
    static let maximumPageWidth: CGFloat = 1240
    static let sideGutter: CGFloat = 28
    static let fallbackWidth: CGFloat = 640
    static let inlineGutterBelow: CGFloat = 640

    /// Whether a column this wide puts the summary's counts and the
    /// transcript's speaker margin above their text.
    static func usesInlineGutter(width: CGFloat) -> Bool {
        width > 0 && width < inlineGutterBelow
    }

    /// The margin's width beside the reading column, or nil for one column.
    static func marginWidth(forPageWidth width: CGFloat) -> CGFloat? {
        let margin = min(marginRange.upperBound, max(marginRange.lowerBound, (width - gap) * 0.3))
        return width - margin - gap >= minimumMainWidth ? margin : nil
    }

    /// The reading column inside a page this wide: what is left beside the margin.
    static func readingWidth(forPageWidth width: CGFloat) -> CGFloat {
        marginWidth(forPageWidth: width).map { width - $0 - gap } ?? width
    }

    struct LineArrangement: Equatable {
        var frames: [CGRect]
        var height: CGFloat
    }

    /// A transcript line and its notes in a row `width` wide, whose line
    /// overhangs the page by `overhang` on each side; `height` measures one of
    /// them at a width.
    static func lineArrangement(
        width: CGFloat,
        overhang: CGFloat,
        hasNotes: Bool,
        foldedInsets: EdgeInsets,
        height: (Int, CGFloat) -> CGFloat
    ) -> LineArrangement {
        let page = max(0, width - 2 * overhang)
        let lineWidth = readingWidth(forPageWidth: page) + 2 * overhang
        let line = CGRect(x: 0, y: 0, width: lineWidth, height: height(0, lineWidth))
        guard hasNotes else { return LineArrangement(frames: [line], height: line.height) }
        if let margin = marginWidth(forPageWidth: page) {
            let notes = CGRect(x: lineWidth + gap - overhang, y: 0, width: margin, height: height(1, margin))
            return LineArrangement(frames: [line, notes], height: max(line.maxY, notes.maxY))
        }
        let notesWidth = max(0, width - foldedInsets.leading - foldedInsets.trailing)
        let notes = CGRect(
            x: foldedInsets.leading, y: line.maxY + foldedInsets.top,
            width: notesWidth, height: height(1, notesWidth))
        return LineArrangement(frames: [line, notes], height: notes.maxY + foldedInsets.bottom)
    }

    /// Frames for material, margin and transcript; `height` measures one of
    /// them at a width. An empty section adds no spacing. The transcript spans
    /// the page so its margin notes line up under the margin; with notes it
    /// also starts below a margin taller than the material, so no card meets it.
    static func frames(
        width: CGFloat,
        count: Int,
        transcriptHoldsMarginNotes: Bool = false,
        height: (Int, CGFloat) -> CGFloat
    ) -> [CGRect] {
        guard count == 3, let margin = marginWidth(forPageWidth: width) else {
            return stacked((0..<count).map { ($0, width) }, height: height)
        }
        let main = width - margin - gap
        let marginHeight = height(1, margin)
        var frames = stacked([(0, main), (2, width)], height: height)
        if transcriptHoldsMarginNotes, marginHeight > 0, frames[1].height > 0 {
            frames[1].origin.y = max(frames[1].minY, marginHeight + sectionSpacing)
        }
        frames.insert(CGRect(x: main + gap, y: 0, width: margin, height: marginHeight), at: 1)
        return frames
    }

    private static func stacked(
        _ sections: [(index: Int, width: CGFloat)],
        height: (Int, CGFloat) -> CGFloat
    ) -> [CGRect] {
        var y: CGFloat = 0
        return sections.map { section in
            let sectionHeight = height(section.index, section.width)
            if sectionHeight > 0, y > 0 { y += sectionSpacing }
            defer { y += sectionHeight }
            return CGRect(x: 0, y: y, width: section.width, height: sectionHeight)
        }
    }
}
