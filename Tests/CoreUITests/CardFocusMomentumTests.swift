import XCTest
@testable import CoreUI

#if canImport(SwiftUI)
import SwiftUI

@MainActor
final class CardFocusMomentumTests: XCTestCase {
    private func card(x: CGFloat, y: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: 300, height: 450)
    }

    func testFirstArrivalHasNoDirection() {
        let momentum = CardFocusMomentum()
        XCTAssertNil(momentum.arrive(at: card(x: 0, y: 0)))
    }

    func testMovingRightLeansAlongTheHorizontal() throws {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        let travel = try XCTUnwrap(momentum.arrive(at: card(x: 340, y: 0)))
        XCTAssertEqual(travel.dx, 1)
        XCTAssertEqual(travel.dy, 0)
    }

    func testMovingLeftReversesIt() throws {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 340, y: 0))
        let travel = try XCTUnwrap(momentum.arrive(at: card(x: 0, y: 0)))
        XCTAssertEqual(travel.dx, -1)
    }

    func testMovingDownLeansAlongTheVertical() throws {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        let travel = try XCTUnwrap(momentum.arrive(at: card(x: 0, y: 500)))
        XCTAssertEqual(travel.dx, 0)
        XCTAssertEqual(travel.dy, 1)
    }

    func testDiagonalNormalisesTheDominantAxis() throws {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        let travel = try XCTUnwrap(momentum.arrive(at: card(x: 400, y: 200)))
        XCTAssertEqual(travel.dx, 1)
        XCTAssertEqual(travel.dy, 0.5)
    }

    func testNegligibleMoveHasNoDirection() {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        XCTAssertNil(momentum.arrive(at: card(x: 4, y: 0)))
    }

    func testImplausibleJumpHasNoDirection() {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        XCTAssertNil(momentum.arrive(at: card(x: 5000, y: 0)))
    }

    func testAJumpStillBecomesTheNewReferencePoint() throws {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        momentum.depart(from: card(x: 5000, y: 0))
        let travel = try XCTUnwrap(momentum.arrive(at: card(x: 5340, y: 0)))
        XCTAssertEqual(travel.dx, 1)
    }

    func testSecondStepInARailLeansLikeTheFirst() throws {
        let momentum = CardFocusMomentum()
        let centre: CGFloat = 660     // where the rail parks the focused card
        let incoming: CGFloat = 960   // where its neighbour sits before the scroll

        momentum.depart(from: card(x: centre, y: 0))
        let first = try XCTUnwrap(momentum.arrive(at: card(x: incoming, y: 0)))
        XCTAssertEqual(first.dx, 1)

        momentum.depart(from: card(x: centre, y: 0))
        let second = try XCTUnwrap(momentum.arrive(at: card(x: incoming, y: 0)))
        XCTAssertEqual(second.dx, 1, "the second step in a direction must lean like the first")
    }

    func testAnUnmeasuredCardHasNoDirection() {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        XCTAssertNil(momentum.arrive(at: .zero))
    }

    func testResetStartsFresh() {
        let momentum = CardFocusMomentum()
        momentum.depart(from: card(x: 0, y: 0))
        momentum.reset()
        XCTAssertNil(momentum.arrive(at: card(x: 340, y: 0)))
    }
}
#endif
