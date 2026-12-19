import CoreModels
import Foundation

extension LiveTVMultiviewLayout {
    /// Slots are in display order, with the main picture first.
    package func slot(index: Int, count: Int, in area: CGRect, corner: LiveTVMultiviewCorner,
                      insetSize: LiveTVMultiviewInsetSize) -> CGRect {
        guard count > 1 else { return area }
        switch self {
        case .mainAndStack:
            let gap = min(CGFloat(16), max(0, min(area.width, area.height) / 12))
            let sideWidth = area.width * 0.28
            if index == 0 {
                return CGRect(x: area.minX, y: area.minY, width: area.width - sideWidth - gap, height: area.height)
            }
            let sides = CGFloat(count - 1)
            let height = (area.height - gap * (sides - 1)) / sides
            return CGRect(x: area.maxX - sideWidth, y: area.minY + CGFloat(index - 1) * (height + gap),
                          width: sideWidth, height: height)
        case .sideBySide:
            let columns = count == 2 && area.width < area.height ? 1 : 2
            let row = index / columns
            let width = area.width / CGFloat(min(columns, count - row * columns))
            let height = count > columns ? area.height / 2 : area.height
            return CGRect(x: area.minX + CGFloat(index % columns) * width, y: area.minY + CGFloat(row) * height,
                          width: width, height: height)
        case .corner:
            guard index > 0 else { return area }
            let pictureWidth = min(area.width, area.height * 16 / 9)
            let pictureHeight = pictureWidth * 9 / 16
            let sides = CGFloat(count - 1)
            let spacing: CGFloat = 12
            let availableHeight = max(1, pictureHeight - 32 - spacing * (sides - 1))
            let width = min(pictureWidth * CGFloat(insetSize.fraction), availableHeight / sides * 16 / 9)
            let height = width * 9 / 16
            let left = corner == .topLeading || corner == .bottomLeading
            let atTop = corner == .topLeading || corner == .topTrailing
            let columnHeight = height * sides + spacing * (sides - 1)
            let top = atTop ? area.midY - pictureHeight / 2 + 16 : area.midY + pictureHeight / 2 - columnHeight - 16
            return CGRect(x: left ? area.midX - pictureWidth / 2 + 16 : area.midX + pictureWidth / 2 - width - 16,
                          y: top + CGFloat(index - 1) * (height + spacing), width: width, height: height)
        }
    }
}
