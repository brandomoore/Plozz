import CoreGraphics
import CoreModels
import struct AetherEngine.SubtitleCue
import EngineTransport
import XCTest

/// Aether's `\an`/`\pos` placement and colour runs reach Plozz's cue model
/// instead of being flattened to plain text.
@MainActor
final class PlozzigenCueBridgeTests: XCTestCase {
    private func decode(_ body: SubtitleCue.Body, alignment: Int? = nil, position: CGPoint? = nil) throws -> SubtitleText {
        let cue = SubtitleCue(id: 1, startTime: 0, endTime: 4, body: body,
                              placement: .init(alignment: alignment, position: position))
        let text: SubtitleText? = if case .text(let value) = CoreModels.SubtitleCue(decoding: cue).body { value } else { nil }
        return try XCTUnwrap(text)
    }

    func testPlainTextStaysUnformatted() throws {
        let text = try decode(.text("Hello"))
        XCTAssertEqual(text.string, "Hello")
        XCTAssertNil(text.runs)
        XCTAssertNil(text.layout)
    }

    func testColourRunsAndPlacementCarryAcross() throws {
        let text = try decode(
            .richText([.init(text: "Plain ", color: nil), .init(text: "gold", color: .init(r: 255, g: 204, b: 0))]),
            alignment: 8, position: CGPoint(x: 0.5, y: 0.1)
        )
        XCTAssertEqual(text.string, "Plain gold")
        let runs = try XCTUnwrap(text.runs)
        XCTAssertNil(runs[0].color)
        XCTAssertEqual(runs[1].color?.red, 1)
        XCTAssertEqual(runs[1].color?.green ?? 0, 0.8, accuracy: 0.001)
        XCTAssertEqual(text.layout?.alignment, .topCenter)
        XCTAssertEqual(text.layout?.anchor, CGPoint(x: 0.5, y: 0.1))
    }

    func testWholeCueEmphasisNeedsEveryVisibleRun() throws {
        let italic = try decode(.richText([
            .init(text: "a", color: nil, isItalic: true), .init(text: " ", color: nil),
            .init(text: "b", color: nil, isItalic: true)
        ]))
        XCTAssertTrue(italic.isItalic)
        let mixed = try decode(.richText([.init(text: "a", color: nil, isItalic: true), .init(text: "b", color: nil)]))
        XCTAssertFalse(mixed.isItalic)
    }
}
