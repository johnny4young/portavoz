import PortavozCore
import SwiftUI
import PortavozDesignKit
import PortavozFeatureKit

/// Pure column-width solver for GFM tables across wide, narrow, and scrolling panes.
enum MarkdownTableLayoutMath {
    static let minimumEmptyColumnWidth: CGFloat = 44
    static let preferredReadableMinimumWidth: CGFloat = 110
    static let maximumFloorWidth: CGFloat = 220
    static let maximumScrollingColumnWidth: CGFloat = 240
    static let dividerThickness: CGFloat = 1

    struct Solution: Equatable {
        let columnWidths: [CGFloat]
        let requiresHorizontalScroll: Bool

        var totalContentWidth: CGFloat { columnWidths.reduce(0, +) }
    }

    static func columnWidths(
        ideal: [CGFloat],
        unbreakable: [CGFloat],
        availableWidth: CGFloat
    ) -> Solution {
        let count = ideal.count
        guard count > 0 else {
            return Solution(columnWidths: [], requiresHorizontalScroll: false)
        }

        let dividerWidth = CGFloat(max(0, count - 1)) * dividerThickness
        let budget = max(0, floor(availableWidth - dividerWidth))

        var idealWidths: [CGFloat] = []
        var floorWidths: [CGFloat] = []
        idealWidths.reserveCapacity(count)
        floorWidths.reserveCapacity(count)

        for index in 0..<count {
            let idealW = max(minimumEmptyColumnWidth, ceil(ideal[index]))
            let unbreakableW = index < unbreakable.count ? ceil(unbreakable[index]) : minimumEmptyColumnWidth
            let clampedMin = max(
                minimumEmptyColumnWidth,
                max(min(idealW, preferredReadableMinimumWidth), min(unbreakableW, maximumFloorWidth)))
            idealWidths.append(idealW)
            floorWidths.append(min(idealW, clampedMin))
        }

        let totalIdeal = idealWidths.reduce(0, +)
        if totalIdeal <= budget {
            return Solution(columnWidths: idealWidths, requiresHorizontalScroll: false)
        }

        let totalFloor = floorWidths.reduce(0, +)
        if totalFloor <= budget {
            let extra = budget - totalFloor
            let flex = zip(idealWidths, floorWidths).map { max(0, $0 - $1) }
            let totalFlex = flex.reduce(0, +)
            var widths = floorWidths
            var remaining = extra

            if totalFlex > 0 {
                for index in 0..<count where flex[index] > 0 {
                    let share = min(flex[index], floor(extra * flex[index] / totalFlex))
                    widths[index] += share
                    remaining -= share
                }
                // Distribute remainder 1 pt at a time to columns still under ideal width.
                var pass = 0
                while remaining >= 1 && pass < count {
                    let idx = pass % count
                    if widths[idx] < idealWidths[idx] {
                        widths[idx] += 1
                        remaining -= 1
                    }
                    pass += 1
                }
            }
            return Solution(columnWidths: widths, requiresHorizontalScroll: false)
        }

        let scrollingWidths = (0..<count).map { index in
            max(floorWidths[index], min(idealWidths[index], maximumScrollingColumnWidth))
        }
        return Solution(columnWidths: scrollingWidths, requiresHorizontalScroll: true)
    }
}

/// Renders a GFM table with column alignment, wrapped cells, inline formatting,
/// and horizontal scrolling when columns cannot fit without collapsing text.
struct MarkdownTableView: View {
    let table: MarkdownTable
    var citationCount: Int = 0

    @State private var viewportWidth: CGFloat = 0

    private var columnCount: Int { table.headers.count }
    private var rowCount: Int { 1 + table.rows.count }

    var body: some View {
        if columnCount > 0 {
            let shape = RoundedRectangle(cornerRadius: PVDesign.radiusSmall, style: .continuous)
            let effectiveWidth = viewportWidth > 0
                ? viewportWidth
                : MeetingDetailPageMetrics.fallbackWidth
            ScrollView(.horizontal, showsIndicators: true) {
                tableGrid(availableWidth: effectiveWidth)
                    .background(PVDesign.card)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(PVDesign.line2, lineWidth: 1) }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                guard width.isFinite, width > 0, abs(viewportWidth - width) > 0.5 else { return }
                viewportWidth = width
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("markdown-table")
        }
    }

    private func tableGrid(availableWidth: CGFloat) -> some View {
        MarkdownTableGridLayout(
            columnCount: columnCount,
            rowCount: rowCount,
            alignments: table.alignments,
            availableWidth: availableWidth
        ) {
            ForEach(0..<rowCount, id: \.self) { row in
                rowBackground(for: row)
            }
            ForEach(0..<max(0, columnCount - 1), id: \.self) { _ in
                Rectangle().fill(PVDesign.line)
            }
            ForEach(0..<max(0, rowCount - 1), id: \.self) { row in
                Rectangle().fill(row == 0 ? PVDesign.line2 : PVDesign.line)
            }
            ForEach(0..<columnCount, id: \.self) { col in
                cellView(table.headers[col], column: col, isHeader: true)
            }
            ForEach(0..<table.rows.count, id: \.self) { rowIndex in
                let row = table.rows[rowIndex]
                ForEach(0..<columnCount, id: \.self) { col in
                    let value = col < row.count ? row[col] : ""
                    cellView(value, column: col, isHeader: false)
                }
            }
        }
    }

    private func rowBackground(for row: Int) -> some View {
        if row == 0 {
            return PVDesign.paperSunk
        }
        return row.isMultiple(of: 2)
            ? PVDesign.Tone.ink.color(alpha: 0.03)
            : Color.clear
    }

    private func cellView(_ raw: String, column: Int, isHeader: Bool) -> some View {
        let alignment = column < table.alignments.count ? table.alignments[column] : .left
        return MarkdownInlineRenderer.textView(
            for: raw,
            citationCount: citationCount,
            normalizeLineBreaks: true,
            markerFont: .system(size: 12, weight: .semibold))
            .font(isHeader ? .callout.weight(.semibold) : .callout)
            .tracking(0)
            .lineSpacing(2)
            .foregroundStyle(PVDesign.ink)
            .tint(PVDesign.green)
            .multilineTextAlignment(textAlignment(for: alignment))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PVDesign.space3)
            .padding(.vertical, PVDesign.space2)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }

    private func textAlignment(for alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }
}

private struct MarkdownTableGridLayout: Layout {
    struct Cache {
        var availableWidth: CGFloat = .nan
        var columnWidths: [CGFloat] = []
        var rowHeights: [CGFloat] = []
        var totalSize: CGSize = .zero
    }

    let columnCount: Int
    let rowCount: Int
    let alignments: [MarkdownTableAlignment]
    let availableWidth: CGFloat

    private var verticalDividerCount: Int { max(0, columnCount - 1) }
    private var horizontalDividerCount: Int { max(0, rowCount - 1) }
    private var cellsOffset: Int { rowCount + verticalDividerCount + horizontalDividerCount }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = Cache()
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        let metrics = computeMetrics(subviews: subviews)
        cache = metrics
        return metrics.totalSize
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        let metrics: Cache
        if cache.availableWidth == availableWidth,
           cache.columnWidths.count == columnCount,
           cache.rowHeights.count == rowCount {
            metrics = cache
        } else {
            metrics = computeMetrics(subviews: subviews)
        }
        cache.availableWidth = .nan

        let divider = MarkdownTableLayoutMath.dividerThickness
        var rowOrigins: [CGFloat] = []
        var currentY = bounds.minY
        for row in 0..<rowCount {
            rowOrigins.append(currentY)
            currentY += metrics.rowHeights[row] + (row < horizontalDividerCount ? divider : 0)
        }

        var colOrigins: [CGFloat] = []
        var currentX = bounds.minX
        for col in 0..<columnCount {
            colOrigins.append(currentX)
            currentX += metrics.columnWidths[col] + (col < verticalDividerCount ? divider : 0)
        }

        placeRowBackgroundsAndDividers(
            bounds: bounds, metrics: metrics, rowOrigins: rowOrigins,
            colOrigins: colOrigins, subviews: subviews)
        placeTableCells(
            metrics: metrics, rowOrigins: rowOrigins,
            colOrigins: colOrigins, subviews: subviews)
    }

    private func placeRowBackgroundsAndDividers(
        bounds: CGRect,
        metrics: Cache,
        rowOrigins: [CGFloat],
        colOrigins: [CGFloat],
        subviews: Subviews
    ) {
        let divider = MarkdownTableLayoutMath.dividerThickness
        for row in 0..<rowCount where row < subviews.count {
            subviews[row].place(
                at: CGPoint(x: bounds.minX, y: rowOrigins[row]),
                proposal: ProposedViewSize(
                    width: metrics.totalSize.width,
                    height: metrics.rowHeights[row]))
        }

        for col in 0..<verticalDividerCount {
            let subviewIndex = rowCount + col
            guard subviewIndex < subviews.count else { break }
            let dividerX = colOrigins[col] + metrics.columnWidths[col]
            subviews[subviewIndex].place(
                at: CGPoint(x: dividerX, y: bounds.minY),
                proposal: ProposedViewSize(width: divider, height: metrics.totalSize.height))
        }

        for row in 0..<horizontalDividerCount {
            let subviewIndex = rowCount + verticalDividerCount + row
            guard subviewIndex < subviews.count else { break }
            let dividerY = rowOrigins[row] + metrics.rowHeights[row]
            subviews[subviewIndex].place(
                at: CGPoint(x: bounds.minX, y: dividerY),
                proposal: ProposedViewSize(width: metrics.totalSize.width, height: divider))
        }
    }

    private func placeTableCells(
        metrics: Cache,
        rowOrigins: [CGFloat],
        colOrigins: [CGFloat],
        subviews: Subviews
    ) {
        for row in 0..<rowCount {
            for col in 0..<columnCount {
                let subviewIndex = cellsOffset + row * columnCount + col
                guard subviewIndex < subviews.count else { break }
                let alignment = col < alignments.count ? alignments[col] : .left
                let colWidth = metrics.columnWidths[col]
                let (anchorX, anchor) = placement(
                    originX: colOrigins[col],
                    width: colWidth,
                    alignment: alignment)
                subviews[subviewIndex].place(
                    at: CGPoint(x: anchorX, y: rowOrigins[row]),
                    anchor: anchor,
                    proposal: ProposedViewSize(width: colWidth, height: nil))
            }
        }
    }

    func explicitAlignment(
        of guide: HorizontalAlignment,
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment,
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }

    private func computeMetrics(subviews: Subviews) -> Cache {
        guard columnCount > 0, rowCount > 0 else {
            return Cache(
                availableWidth: availableWidth,
                columnWidths: [],
                rowHeights: [],
                totalSize: .zero)
        }

        var ideal = [CGFloat](repeating: 0, count: columnCount)
        var unbreakable = [CGFloat](repeating: 0, count: columnCount)

        for row in 0..<rowCount {
            for col in 0..<columnCount {
                let idx = cellsOffset + row * columnCount + col
                guard idx < subviews.count else { continue }
                let cell = subviews[idx]
                ideal[col] = max(ideal[col], cell.sizeThatFits(.unspecified).width)
                unbreakable[col] = max(
                    unbreakable[col],
                    cell.sizeThatFits(ProposedViewSize(width: 1, height: nil)).width)
            }
        }

        let solution = MarkdownTableLayoutMath.columnWidths(
            ideal: ideal,
            unbreakable: unbreakable,
            availableWidth: availableWidth)

        var rowHeights = [CGFloat](repeating: 0, count: rowCount)
        for row in 0..<rowCount {
            var maxHeight: CGFloat = 0
            for col in 0..<columnCount {
                let idx = cellsOffset + row * columnCount + col
                guard idx < subviews.count else { continue }
                let height = subviews[idx].sizeThatFits(
                    ProposedViewSize(width: solution.columnWidths[col], height: nil)).height
                maxHeight = max(maxHeight, ceil(height))
            }
            rowHeights[row] = maxHeight
        }

        let divider = MarkdownTableLayoutMath.dividerThickness
        let totalWidth = solution.totalContentWidth + CGFloat(verticalDividerCount) * divider
        let totalHeight = rowHeights.reduce(0, +) + CGFloat(horizontalDividerCount) * divider
        return Cache(
            availableWidth: availableWidth,
            columnWidths: solution.columnWidths,
            rowHeights: rowHeights,
            totalSize: CGSize(width: totalWidth, height: totalHeight))
    }

    private func placement(
        originX: CGFloat,
        width: CGFloat,
        alignment: MarkdownTableAlignment
    ) -> (CGFloat, UnitPoint) {
        switch alignment {
        case .left: (originX, .topLeading)
        case .center: (originX + width / 2, .top)
        case .right: (originX + width, .topTrailing)
        }
    }
}
