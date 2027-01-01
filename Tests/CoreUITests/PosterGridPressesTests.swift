#if os(tvOS)
import SwiftUI
import XCTest
@testable import CoreUI

@MainActor
final class PosterGridPressesTests: XCTestCase {
    /// SwiftUI's gesture views must stop looking at arrows while a grid has focus, and only then.
    func testArrowsReturnToSwiftUIWhenFocusLeaves() throws {
        final class Grid: UIView {}
        struct Embedded: UIViewRepresentable {
            func makeUIView(context: Context) -> Grid { Grid() }
            func updateUIView(_ view: Grid, context: Context) {}
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = UIHostingController(rootView: Embedded().onExitCommand {}.onPlayPauseCommand {})
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        func grid(in view: UIView) -> Grid? { (view as? Grid) ?? view.subviews.lazy.compactMap(grid(in:)).first }
        let view = try XCTUnwrap(grid(in: window))
        func recognizers() -> [UIGestureRecognizer] {
            sequence(first: view as UIView, next: \.superview).flatMap { $0.gestureRecognizers ?? [] }
        }
        func hearingArrows() -> Int {
            recognizers().filter { recognizer in
                NSStringFromClass(type(of: recognizer)).contains("SwiftUI")
                    && recognizer.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.downArrow.rawValue))
            }.count
        }
        let before = hearingArrows()
        XCTAssertGreaterThan(before, 0, "SwiftUI no longer listens this way, so there is nothing to quieten")
        let menu = NSNumber(value: UIPress.PressType.menu.rawValue)
        let menus = recognizers().filter { $0.allowedPressTypes.contains(menu) }.count

        let presses = PosterGridPresses()
        presses.moved(in: view)
        XCTAssertEqual(hearingArrows(), 0)
        XCTAssertEqual(recognizers().filter { $0.allowedPressTypes.contains(menu) }.count, menus)
        presses.left()
        XCTAssertEqual(hearingArrows(), before)
    }
}
#endif
