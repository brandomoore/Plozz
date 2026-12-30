#if canImport(SwiftUI)
import SwiftUI

public struct ProportionalWrapLayout: Layout {
    public var preferredColumns: Int
    public var minimumCellWidth: CGFloat
    public var spacing: CGFloat
    public var rowSpacing: CGFloat?
    public var lastSubviewFillsRemainingColumns: Bool
    public var maximumLastSubviewSpan: Int?
    public var fillsProposedHeight: Bool
    public var minimumHeight: CGFloat

    public init(
        preferredColumns: Int,
        minimumCellWidth: CGFloat,
        spacing: CGFloat,
        minimumHeight: CGFloat = 0,
        rowSpacing: CGFloat? = nil,
        lastSubviewFillsRemainingColumns: Bool = false,
        maximumLastSubviewSpan: Int? = nil,
        fillsProposedHeight: Bool = false
    ) {
        self.preferredColumns = max(1, preferredColumns)
        self.minimumCellWidth = max(1, minimumCellWidth)
        self.spacing = max(0, spacing)
        self.minimumHeight = max(0, minimumHeight)
        self.rowSpacing = rowSpacing.map { max(0, $0) }
        self.lastSubviewFillsRemainingColumns = lastSubviewFillsRemainingColumns
        self.maximumLastSubviewSpan = maximumLastSubviewSpan.map { max(1, $0) }
        self.fillsProposedHeight = fillsProposedHeight
    }

    private func metrics(forWidth width: CGFloat) -> (columns: Int, cellWidth: CGFloat) {
        guard width > 0 else { return (1, minimumCellWidth) }
        let preferredWidth = (width - spacing * CGFloat(preferredColumns - 1))
            / CGFloat(preferredColumns)
        if preferredWidth >= minimumCellWidth {
            return (preferredColumns, preferredWidth)
        }
        let fitting = max(1, Int((width + spacing) / (minimumCellWidth + spacing)))
        let columns = min(preferredColumns, fitting)
        let cellWidth = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        return (columns, cellWidth)
    }

    public func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = proposal.width ?? minimumCellWidth * CGFloat(preferredColumns)
        let (columns, cellWidth) = metrics(forWidth: width)
        let heights = rowHeights(subviews, columns: columns, cellWidth: cellWidth)
        let natural = heights.reduce(0, +) + (rowSpacing ?? spacing) * CGFloat(max(0, heights.count - 1))
        let allocatedHeight = fillsProposedHeight ? proposal.height ?? 0 : 0
        return CGSize(width: width, height: max(natural, minimumHeight, allocatedHeight))
    }

    public func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) {
        guard !subviews.isEmpty else { return }
        let (columns, cellWidth) = metrics(forWidth: bounds.width)
        let heights = rowHeights(subviews, columns: columns, cellWidth: cellWidth)
        let gap = rowSpacing ?? spacing
        let natural = heights.reduce(0, +) + gap * CGFloat(max(0, heights.count - 1))
        let surplus = max(0, bounds.height - natural) / CGFloat(heights.count)
        var rowY = bounds.minY
        for (index, subview) in subviews.enumerated() {
            let column = index % columns
            let row = index / columns
            if column == 0, row > 0 { rowY += heights[row - 1] + surplus + gap }
            let rowHeight = heights[row] + surplus
            let width = itemWidth(at: index, count: subviews.count, columns: columns, cellWidth: cellWidth)
            let origin = CGPoint(
                x: bounds.minX + CGFloat(column) * (cellWidth + spacing),
                y: rowY
            )
            subview.place(
                at: origin,
                proposal: ProposedViewSize(width: width, height: rowHeight)
            )
        }
    }

    private func rowHeights(_ subviews: Subviews, columns: Int, cellWidth: CGFloat) -> [CGFloat] {
        var heights = Array(repeating: CGFloat.zero, count: (subviews.count + columns - 1) / columns)
        for (index, subview) in subviews.enumerated() {
            let width = itemWidth(at: index, count: subviews.count, columns: columns, cellWidth: cellWidth)
            let height = subview.sizeThatFits(.init(width: width, height: nil)).height
            heights[index / columns] = max(heights[index / columns], height)
        }
        return heights
    }

    private func itemWidth(at index: Int, count: Int, columns: Int, cellWidth: CGFloat) -> CGFloat {
        let span = lastSubviewFillsRemainingColumns && index == count - 1
            ? min(columns - index % columns, maximumLastSubviewSpan ?? columns) : 1
        return CGFloat(span) * cellWidth + CGFloat(span - 1) * spacing
    }
}
#endif
