#if os(tvOS)
import CoreModels
import CoreUI
@testable import FeaturePlayback
import SwiftUI
import UIKit
import Vision
import XCTest

/// The Apple TV Info card keeps its badges: a long list stacks under the meta line
/// and sheds its lowest ranked badges rather than vanishing, keeps the full synopsis,
/// and never pushes the row out of the card.
@MainActor
final class PlayerInfoBadgeFitHostedTests: XCTestCase {
    /// As the item's own badges arrive, with the audio channel layout attached.
    private static let longList: [MediaBadge] = [
        MediaBadge("4K", style: .prominent),
        MediaBadge("Dolby Vision", style: .dolby),
        MediaBadge("HDR10", style: .hdr),
        MediaBadge("Dolby TrueHD", style: .dolby, detail: "7.1"),
        MediaBadge("Dolby Atmos", style: .dolby)
    ]

    /// Wider than the 760pt column even on a line of its own.
    private static let veryLongList: [MediaBadge] = longList + [
        MediaBadge("DTS-HD MA", style: .dts, detail: "7.1"),
        MediaBadge("Dolby Digital+", style: .dolby, detail: "5.1"),
        MediaBadge("HDR10+", style: .hdr),
        MediaBadge("TV-MA", style: .rating)
    ]

    /// Longer still. TV-MA and the two extra chips rank lowest, so they give way
    /// first.
    private static let overflowingList: [MediaBadge] = veryLongList + [
        MediaBadge("Open Matte Edition", style: .rating),
        MediaBadge("Criterion Collection", style: .rating)
    ]

    private struct Expectation {
        let name: String
        let headline: String
        let badges: [MediaBadge]
        /// Text lines in the text column: title, the synopsis (4 at `PlayerCardMetrics.tv`
        /// whether or not the badges stack), the meta line and, when the badges did not
        /// fit beside it, the badge line.
        let lines: Int
        /// Words that must be read off the badge chips.
        let shows: [String]
        /// Words that must have been dropped, the least valuable badge first to go.
        let hides: [String]
    }

    func testLongBadgeListKeepsTheSynopsisAndStaysInsideTheFixedCard() async throws {
        let metrics = PlayerCardMetrics.tv
        let wrapping = "A very long episode title that certainly wraps onto a second line on the television"
        let cases = [
            // First: the no-badge card is the yardstick for the lit pixels of the rest.
            Expectation(name: "no-badges", headline: "Pilot", badges: [], lines: 6, shows: [], hides: ["Atmos"]),
            Expectation(name: "two-badges", headline: "Pilot", badges: [Self.longList[1], Self.longList[4]],
                        lines: 6, shows: [], hides: []),
            // With its channel layout the list no longer fits beside the meta line.
            Expectation(name: "long-list", headline: "Pilot", badges: Self.longList,
                        lines: 7, shows: ["Atmos", "7.1"], hides: []),
            Expectation(name: "very-long-list", headline: "Pilot", badges: Self.veryLongList,
                        lines: 7, shows: ["Atmos", "DTS"], hides: ["TV-MA"]),
            Expectation(name: "overflowing-list", headline: "Pilot", badges: Self.overflowingList,
                        lines: 7, shows: ["Atmos", "DTS"], hides: ["TV-MA", "Matte", "Criterion"]),
            // The title truncates to one line; the synopsis keeps its four.
            Expectation(name: "very-long-list-wrapping-title", headline: wrapping, badges: Self.veryLongList,
                        lines: 7, shows: ["Atmos", "DTS"], hides: ["TV-MA"])
        ]
        let window = try await makeWindow()
        let previous = window.windowScene?.windows.first(where: \.isKeyWindow)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        var metaOnlyLit = 0
        for card in cases {
            let model = PlayerControlsModel()
            model.controlsVisible = true
            model.infoCard.headline = card.headline
            model.infoCard.overview = String(
                repeating: "A long synopsis that wants every line it can get on the television. ", count: 6)
            model.infoCard.episodeTag = "S1 · E4"
            model.infoCard.runtimeLabel = "21m"
            model.infoCard.releaseLabel = "22 Oct 2021"
            model.infoCard.badges = card.badges
            let probe = BadgeFitProbe()
            window.rootViewController = UIHostingController(rootView:
                BadgeFitFixture(model: model)
                    .frame(width: 1700, height: metrics.cardHeight)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe.frame = $0 }
                    .environment(\.playerCardMetrics, metrics)
                    .padding(80)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(.black)
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
            )
            window.makeKeyAndVisible()
            let image = try await capture(window)
            let attachment = XCTAttachment(image: image)
            attachment.name = "tv-info-\(card.name)"
            attachment.lifetime = .keepAlways
            add(attachment)

            let frame = probe.frame
            // Nothing the card draws may land below it: the area under the card is black.
            let below = CGRect(x: frame.minX, y: frame.maxY + 2, width: frame.width, height: 60)
            XCTAssertEqual(try brightPixels(image, in: below), 0, "\(card.name): the meta row stayed inside the card")

            // The text column, as the lines of text it draws. The synopsis keeps its four
            // lines when the badges stack, so the stacked card has one more line, not one fewer.
            let textLeft = frame.minX + metrics.contentPadding + metrics.contentHeight * 16 / 9 + metrics.columnSpacing
            let column = CGRect(x: textLeft, y: frame.minY, width: metrics.textColumnMaxWidth, height: frame.height)
            let bands = try textLines(image, in: column)
            XCTAssertEqual(bands.count, card.lines, "\(card.name): lines of text in the column \(bands)")
            // The last line (meta or badges) ends inside the card's padding.
            if let last = bands.last {
                XCTAssertLessThanOrEqual(
                    column.minY + last.upperBound, frame.maxY - metrics.contentPadding + 1,
                    "\(card.name): the bottom line stays inside the card's content area"
                )
            }

            // Which badges are kept: read the bottom of the column (meta line and badges).
            let strip = CGRect(
                x: textLeft, y: frame.maxY - metrics.contentPadding - 70,
                width: metrics.textColumnMaxWidth, height: 70
            )
            let lit = try brightPixels(image, in: strip)
            if card.badges.isEmpty {
                metaOnlyLit = lit
            } else {
                XCTAssertGreaterThan(lit, metaOnlyLit + 300, "\(card.name): the badges stay on the card")
            }
            if !card.shows.isEmpty || !card.hides.isEmpty {
                let text = try recognizedText(in: image, rect: strip)
                for word in card.shows {
                    XCTAssertTrue(text.localizedCaseInsensitiveContains(word),
                                  "\(card.name): \(word) was dropped, read: \(text)")
                }
                for word in card.hides {
                    XCTAssertFalse(text.localizedCaseInsensitiveContains(word),
                                   "\(card.name): \(word) should have been dropped, read: \(text)")
                }
            }
        }
    }

    private func makeWindow() async throws -> UIWindow {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        return window
    }

    private func capture(_ window: UIWindow) async throws -> UIImage {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
    }

    /// RGBA bytes of `rect` (scale 1 image).
    private func pixels(_ image: UIImage, in rect: CGRect) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let source = try XCTUnwrap(image.cgImage)
        let crop = try XCTUnwrap(source.cropping(to: rect.integral))
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        return (bytes, crop.width, crop.height)
    }

    /// Pixels in `rect` that are clearly lit (any channel above 90), i.e. text or a chip.
    private func brightPixels(_ image: UIImage, in rect: CGRect) throws -> Int {
        let (bytes, _, _) = try pixels(image, in: rect)
        var count = 0
        for offset in stride(from: 0, to: bytes.count, by: 4)
        where max(bytes[offset], bytes[offset + 1], bytes[offset + 2]) > 90 {
            count += 1
        }
        return count
    }

    /// The rows of `rect` that hold a line of text or chips, as ranges relative to `rect`.
    /// Lines are at least 6 rows tall, which drops specks; the 8pt gaps between lines hold.
    private func textLines(_ image: UIImage, in rect: CGRect) throws -> [Range<CGFloat>] {
        let (bytes, width, height) = try pixels(image, in: rect)
        var lines: [Range<CGFloat>] = []
        var start: Int?
        for row in 0...height {
            var lit = false
            if row < height {
                for column in 0..<width {
                    let offset = (row * width + column) * 4
                    if max(bytes[offset], bytes[offset + 1], bytes[offset + 2]) > 90 { lit = true; break }
                }
            }
            if lit, start == nil { start = row }
            if !lit, let begin = start {
                if row - begin >= 6 { lines.append(CGFloat(begin)..<CGFloat(row)) }
                start = nil
            }
        }
        return lines
    }

    private func recognizedText(in image: UIImage, rect: CGRect) throws -> String {
        let source = try XCTUnwrap(image.cgImage)
        let crop = try XCTUnwrap(source.cropping(to: rect.integral))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: crop).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }
}

private final class BadgeFitProbe {
    var frame: CGRect = .zero
}

private struct BadgeFitFixture: View {
    let model: PlayerControlsModel
    @FocusState private var focus: PlayerControls.FocusSlot?

    var body: some View {
        InfoPanelView(model: model, actions: PlayerOptionsActions(), focus: $focus, onClose: {})
            .playerPlatformAppearance()
    }
}
#endif
