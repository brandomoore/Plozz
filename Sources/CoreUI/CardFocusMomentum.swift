#if canImport(SwiftUI)
import SwiftUI

public final class CardFocusMomentum: @unchecked Sendable {
    public static let shared = CardFocusMomentum()

    private var lastCenter: CGPoint?

    private static let implausibleTravel: CGFloat = 2000
    private static let negligibleTravel: CGFloat = 8

    public init() {}

    @MainActor
    public func depart(from frame: CGRect) {
        guard frame != .zero else { return }
        lastCenter = CGPoint(x: frame.midX, y: frame.midY)
    }

    @MainActor
    public func arrive(at frame: CGRect) -> CGVector? {
        guard frame != .zero else { return nil }
        let centre = CGPoint(x: frame.midX, y: frame.midY)

        guard let previous = lastCenter else { return nil }
        let delta = CGVector(dx: centre.x - previous.x, dy: centre.y - previous.y)
        let distance = max(abs(delta.dx), abs(delta.dy))
        guard distance > Self.negligibleTravel, distance < Self.implausibleTravel else {
            return nil
        }
        return CGVector(dx: delta.dx / distance, dy: delta.dy / distance)
    }

    @MainActor
    public func reset() {
        lastCenter = nil
    }
}
#endif
