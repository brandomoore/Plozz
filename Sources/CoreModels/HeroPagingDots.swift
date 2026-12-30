import Foundation

public enum HeroPagingDots {
    public enum Size: Equatable, Sendable {
        case full
        case medium
        case small
    }

    public struct Dot: Equatable, Identifiable, Sendable {
        public let index: Int
        public let size: Size
        public var id: Int { index }
    }

    public static func layout(
        count: Int,
        index: Int,
        maxVisible: Int = 8,
        edgeShrink: Int = 2
    ) -> [Dot] {
        guard count > maxVisible else {
            return (0..<max(count, 0)).map { Dot(index: $0, size: .full) }
        }

        let clampedIndex = min(max(index, 0), count - 1)
        let holdSlot = maxVisible - 1 - edgeShrink
        let maxStart = count - maxVisible
        let windowStart = min(max(clampedIndex - holdSlot, 0), maxStart)
        let hasHiddenLeft = windowStart > 0
        let hasHiddenRight = windowStart + maxVisible < count

        return (0..<maxVisible).map { slot in
            var size = Size.full
            if hasHiddenLeft {
                size = smaller(size, sizeForDepth(slot, edgeShrink: edgeShrink))
            }
            if hasHiddenRight {
                size = smaller(size, sizeForDepth(maxVisible - 1 - slot, edgeShrink: edgeShrink))
            }
            return Dot(index: windowStart + slot, size: size)
        }
    }

    private static func sizeForDepth(_ depth: Int, edgeShrink: Int) -> Size {
        guard depth < edgeShrink else { return .full }
        return depth == 0 ? .small : .medium
    }

    private static func smaller(_ a: Size, _ b: Size) -> Size {
        func rank(_ s: Size) -> Int {
            switch s {
            case .small: return 0
            case .medium: return 1
            case .full: return 2
            }
        }
        return rank(a) <= rank(b) ? a : b
    }
}

public enum HeroPagingIndicatorMetrics {
    public static let dotSize: CGFloat = 10
    public static let dotSpacing: CGFloat = 12
    public static let activeWidth: CGFloat = 30
    public static let morphDuration: TimeInterval = 0.3
    public static let maxVisible = 8
    public static let edgeShrink = 2

    public static func fillUpdateInterval(dwellSeconds: Double) -> Double {
        let travel = Double(activeWidth - dotSize)
        let duration = max(dwellSeconds, 1)
        return min(max(duration / (travel * 2), 1.0 / 15), 1.0 / 2)
    }

    public static func scale(for size: HeroPagingDots.Size) -> CGFloat {
        switch size {
        case .full: 1
        case .medium: 0.78
        case .small: 0.55
        }
    }

    public static func rowWidth(count: Int) -> CGFloat? {
        guard count > maxVisible else { return nil }
        let otherDots = CGFloat(maxVisible - 1)
        return otherDots * dotSize
            + activeWidth
            + otherDots * dotSpacing
    }
}
