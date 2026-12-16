#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public struct WrappingHStackLayout: Layout {
    /// Overrides the gap only when both neighboring subviews opt in.
    public struct AdjacentSpacing: LayoutValueKey {
        public static let defaultValue: CGFloat? = nil
    }

    public enum RowAlignment: Sendable {
        case leading
        case center
        case trailing
    }

    public var alignment: RowAlignment
    public var spacing: CGFloat
    public var lineSpacing: CGFloat
    public var balancesLastRow: Bool

    public init(
        alignment: RowAlignment = .leading,
        spacing: CGFloat = 12,
        lineSpacing: CGFloat = 12,
        balancesLastRow: Bool = false
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.lineSpacing = lineSpacing
        self.balancesLastRow = balancesLastRow
    }

    public func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) -> CGSize {
        // Match makeRows' addition order so rounding cannot wrap a row at its own natural width.
        let naturalWidth = subviews.indices.reduce(CGFloat.zero) {
            partial, index in
            partial
                + (index == subviews.startIndex ? 0 : spacing(before: index, subviews: subviews))
                + subviews[index].sizeThatFits(.unspecified).width
        }
        let maxWidth = finiteWidth(
            from: proposal.width,
            naturalWidth: naturalWidth
        )
        let rows = makeRows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.enumerated().reduce(CGFloat.zero) { result, entry in
            result + entry.element.height
                + (entry.offset == rows.count - 1 ? 0 : lineSpacing)
        }
        return CGSize(width: maxWidth, height: height)
    }

    public func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) {
        let rows = makeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for row in rows {
            var x = bounds.minX + horizontalOffset(
                rowWidth: row.width,
                availableWidth: bounds.width
            )
            for index in row.startIndex..<row.endIndex {
                if index > row.startIndex {
                    x += spacing(before: index, subviews: subviews)
                }
                let size = row.sizes[index - row.startIndex]
                subviews[index].place(
                    at: CGPoint(
                        x: x,
                        y: y + (row.height - size.height) / 2
                    ),
                    proposal: ProposedViewSize(size)
                )
                x += size.width
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        let startIndex: Int
        let endIndex: Int
        let sizes: [CGSize]
        let width: CGFloat
        let height: CGFloat
    }

    private func spacing(before index: Int, subviews: Subviews) -> CGFloat {
        guard index > subviews.startIndex,
              let previous = subviews[index - 1][AdjacentSpacing.self],
              let current = subviews[index][AdjacentSpacing.self] else {
            return spacing
        }
        return max(previous, current)
    }

    private func makeRows(
        maxWidth: CGFloat,
        subviews: Subviews
    ) -> [Row] {
        var rows: [Row] = []
        var startIndex = 0
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0

        for index in subviews.indices {
            let ideal = subviews[index].sizeThatFits(.unspecified)
            let size = ideal.width > maxWidth
                ? subviews[index].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                : ideal
            let gap = spacing(before: index, subviews: subviews)
            let candidateWidth = sizes.isEmpty
                ? size.width
                : width + gap + size.width

            if candidateWidth > maxWidth, !sizes.isEmpty {
                rows.append(
                    Row(
                        startIndex: startIndex,
                        endIndex: index,
                        sizes: sizes,
                        width: width,
                        height: height
                    )
                )
                startIndex = index
                sizes = []
                width = 0
                height = 0
            }

            width = sizes.isEmpty ? size.width : width + gap + size.width
            height = max(height, size.height)
            sizes.append(size)
        }

        if !sizes.isEmpty {
            rows.append(
                Row(
                    startIndex: startIndex,
                    endIndex: subviews.count,
                    sizes: sizes,
                    width: width,
                    height: height
                )
            )
        }
        guard balancesLastRow, rows.count > 1 else { return rows }
        let last = rows[rows.count - 1]
        let previous = rows[rows.count - 2]
        // Prefer 2+2 to 3+1 when an intact item can move without adding a row.
        if last.sizes.count == 1, previous.sizes.count > 2,
           let moved = previous.sizes.last,
           moved.width + spacing(before: last.startIndex, subviews: subviews) + last.width <= maxWidth {
            let remaining = Array(previous.sizes.dropLast())
            rows[rows.count - 2] = Row(
                startIndex: previous.startIndex,
                endIndex: previous.endIndex - 1,
                sizes: remaining,
                width: previous.width - spacing(before: previous.endIndex - 1, subviews: subviews) - moved.width,
                height: remaining.map(\.height).max() ?? 0
            )
            rows[rows.count - 1] = Row(
                startIndex: previous.endIndex - 1,
                endIndex: last.endIndex,
                sizes: [moved] + last.sizes,
                width: moved.width + spacing(before: last.startIndex, subviews: subviews) + last.width,
                height: max(moved.height, last.height)
            )
        }
        return rows
    }

    private func horizontalOffset(
        rowWidth: CGFloat,
        availableWidth: CGFloat
    ) -> CGFloat {
        switch alignment {
        case .leading:
            return 0
        case .center:
            return max(0, (availableWidth - rowWidth) / 2)
        case .trailing:
            return max(0, availableWidth - rowWidth)
        }
    }

    private func finiteWidth(
        from proposedWidth: CGFloat?,
        naturalWidth: CGFloat
    ) -> CGFloat {
        if let proposedWidth, proposedWidth.isFinite, proposedWidth > 0 {
            return proposedWidth
        }
        return naturalWidth
    }
}
#endif
