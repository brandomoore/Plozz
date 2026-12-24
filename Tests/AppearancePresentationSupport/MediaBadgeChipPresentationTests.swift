import CoreModels
@testable import CoreUI
@testable import SharedRendering
import SwiftUI
import UIKit
import XCTest

/// The text chips keep one height and stay legible on every surface they sit on.
@MainActor
final class MediaBadgeChipPresentationTests: XCTestCase {
    private typealias Style = MediaBadgeChipStyle
    private typealias RGBA = MediaBadgeChipStyle.RGBA

    private static let representativeBadges: [MediaBadge] = [
        MediaBadge("4K", style: .prominent),
        MediaBadge("Dolby Vision", style: .dolby),
        MediaBadge("HDR10", style: .hdr),
        MediaBadge("Dolby Atmos", style: .dolby),
        MediaBadge("Dolby TrueHD", style: .dolby, detail: "7.1"),
        MediaBadge("TV-14", style: .rating),
        MediaBadge("CC", style: .spec),
        MediaBadge("SDH", style: .spec),
        MediaBadge("AD", style: .spec)
    ]

    private let board: [MediaBadge] = MediaBadgeChipPresentationTests.representativeBadges + [
        MediaBadge("Dolby Vision", style: .dolby, detail: "HDR10"),
        MediaBadge("DTS:X", style: .dts),
        MediaBadge("DTS-HD MA", style: .dts, detail: "5.1"),
        MediaBadge("HDR10+", style: .hdr),
        MediaBadge("HLG", style: .hdr),
        MediaBadge("Dolby Digital+", style: .dolby, detail: "5.1"),
        MediaBadge("AAC", style: .audio),
        MediaBadge("FLAC", style: .audio),
        MediaBadge("HEVC", style: .spec),
        MediaBadge("SDR", style: .sdr),
        MediaBadge("1080p", style: .prominent),
        MediaBadge("TV-14", style: .rating),
        MediaBadge("PG-13", style: .rating),
        MediaBadge("FR/Tous publics avec avertissement", style: .rating)
    ]

    /// Surfaces a chip sits on, as the page colour behind it and which token set it uses.
    private struct Backdrop {
        let name: String
        let color: RGBA
        let isLight: Bool
    }

    private let backdrops: [Backdrop] = [
        Backdrop(name: "dark glass", color: RGBA(0.20, 0.20, 0.23), isLight: false),
        Backdrop(name: "dark page", color: RGBA(0.13, 0.13, 0.14), isLight: false),
        Backdrop(name: "black page", color: RGBA(0.025, 0.025, 0.03), isLight: false),
        Backdrop(name: "glass over a bright picture", color: RGBA(0.25, 0.36, 0.33), isLight: false),
        Backdrop(name: "light page", color: RGBA(1, 1, 1), isLight: true),
        Backdrop(name: "warm light page", color: RGBA(0.99, 0.93, 0.82), isLight: true),
        Backdrop(name: "peach page", color: RGBA(0.96, 0.80, 0.66), isLight: true),
        Backdrop(name: "sage page", color: RGBA(0.80, 0.90, 0.78), isLight: true)
    ]

    private func size(of view: some View) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 2_000, height: 500))
    }

    func testOnlyResolutionIsFilled() {
        for badge in board {
            let expected: Style.Treatment = badge.style == .prominent ? .solid : .outlined
            XCTAssertEqual(Style.treatment(for: badge), expected, badge.label)
        }
        for (label, style) in [
            ("HDR10", MediaBadge.Style.hdr), ("HLG", .hdr), ("Dolby Vision", .dolby), ("Dolby Atmos", .dolby),
            ("DTS:X", .dts), ("Dolby TrueHD", .dolby), ("AAC", .audio), ("CC", .spec), ("SDH", .spec),
            ("AD", .spec), ("SDR", .sdr), ("PG-13", .rating)
        ] {
            XCTAssertEqual(Style.treatment(for: MediaBadge(label, style: style)), .outlined, label)
        }
    }

    func testNamesAreWrittenOutInPlainText() {
        XCTAssertEqual(MediaBadge("Dolby Vision", style: .dolby).chipLabel, "Dolby Vision")
        XCTAssertEqual(MediaBadge("Dolby Atmos", style: .dolby).chipLabel, "Dolby Atmos")
        XCTAssertEqual(MediaBadge("Dolby TrueHD", style: .dolby).chipLabel, "TrueHD")
        XCTAssertEqual(MediaBadge("DTS:X", style: .dts).chipLabel, "DTS:X")
        XCTAssertEqual(MediaBadge("DTS-HD MA", style: .dts).chipLabel, "DTS-HD MA")
        XCTAssertEqual(MediaBadge("HDR10+", style: .hdr).chipLabel, "HDR10+")
        XCTAssertEqual(MediaBadge("Dolby Vision", style: .dolby).accessibilityText, "Dolby Vision")
        XCTAssertEqual(
            MediaBadge("Dolby TrueHD", style: .dolby, detail: "7.1").accessibilityText, "Dolby TrueHD 7.1"
        )
    }

    private func chipHeight(_ badge: MediaBadge) -> CGFloat {
        badge.style == .rating ? Style.Metrics.ratingHeight : Style.Metrics.height
    }

    func testOnlyTVDrawsTheAgeRatingLarger() {
        #if os(tvOS)
        XCTAssertEqual(Style.Metrics.ratingHeight, 34, accuracy: 0.01)
        XCTAssertEqual(Style.Metrics.labelSize * Style.Metrics.ratingScale, 20, accuracy: 0.1)
        #else
        XCTAssertEqual(Style.Metrics.ratingHeight, Style.Metrics.height)
        #endif
    }

    func testEveryFormatChipHasTheSameHeightAtEveryScale() {
        for palette in [ThemePalette.dark, .pureBlack, .light] {
            for scale: CGFloat in [0.75, 1, 1.5] {
                let heights = board.map { badge in
                    size(of: MediaBadgeChip(badge: badge)
                        .environment(\.themePalette, palette)
                        .environment(\.mediaBadgeScale, scale)).height
                }
                for (badge, height) in zip(board, heights) {
                    XCTAssertEqual(height, chipHeight(badge) * scale, accuracy: 0.5,
                                   "\(badge.label) @\(scale)")
                }
            }
        }
    }

    func testRenderedPixelsHaveEqualHeightOnEverySurface() throws {
        for surface in [ThemePalette.dark, .light] {
            for badge in Self.representativeBadges {
                let renderer = ImageRenderer(content: MediaBadgeChip(badge: badge)
                    .environment(\.themePalette, surface))
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.uiImage?.cgImage)
                XCTAssertEqual(CGFloat(image.height), chipHeight(badge), accuracy: 0.5, badge.label)
            }
        }
    }

    func testCompactChipsAlsoShareOneHeightAcrossDynamicType() {
        for textSize in [DynamicTypeSize.xSmall, .large, .xxxLarge] {
            let heights = board.filter { $0.style != .rating }.map {
                size(of: MetadataMediaBadgeChip(badge: $0).environment(\.dynamicTypeSize, textSize)).height
            }
            XCTAssertEqual(Set(heights.map { ($0 * 10).rounded() }).count, 1, "\(textSize): \(heights)")
        }
    }

    func testTextIsLegibleOnEverySurfaceAndSetting() {
        for backdrop in backdrops {
            for badge in board {
                let treatment = Style.treatment(for: badge)
                for increased in [false, true] {
                    for opaque in [false, true] {
                        let tokens = Style.tokens(
                            for: treatment, isLight: backdrop.isLight,
                            increasedContrast: increased, reduceTransparency: opaque
                        )
                        let context = "\(badge.label) on \(backdrop.name), increased=\(increased), opaque=\(opaque)"
                        XCTAssertGreaterThanOrEqual(tokens.contrast(over: backdrop.color), 4.5, context)
                        if badge.detail != nil {
                            XCTAssertGreaterThanOrEqual(tokens.detailContrast(over: backdrop.color), 4.5,
                                                        "detail of \(context)")
                        }
                    }
                }
            }
        }
    }

    func testSolidAndOutlinedChipsSeparateFromTheirSurface() {
        for backdrop in backdrops {
            for increased in [false, true] {
                let solid = Style.tokens(for: .solid, isLight: backdrop.isLight, increasedContrast: increased)
                XCTAssertGreaterThanOrEqual(
                    RGBA.contrast(solid.fill.over(backdrop.color), backdrop.color), 3,
                    "solid fill on \(backdrop.name), increased=\(increased)"
                )
                let outlined = Style.tokens(for: .outlined, isLight: backdrop.isLight, increasedContrast: increased)
                XCTAssertGreaterThanOrEqual(
                    RGBA.contrast(outlined.border.over(backdrop.color), backdrop.color), 3,
                    "outline on \(backdrop.name), increased=\(increased)"
                )
            }
        }
    }

    func testChipsUseFullInkWithAQuieterOutlineAndNoTint() {
        for isLight in [false, true] {
            let outlined = Style.tokens(for: .outlined, isLight: isLight)
            let solid = Style.tokens(for: .solid, isLight: isLight)
            for ink in [outlined.border, outlined.text, solid.fill] {
                XCTAssertEqual(ink.red, ink.green)
                XCTAssertEqual(ink.green, ink.blue, "chips carry no tint")
                XCTAssertEqual(ink.red, isLight ? 0 : 1)
            }
            XCTAssertEqual(outlined.text.alpha, 1, "text is full strength")
            XCTAssertEqual(solid.fill.alpha, 1, "the fill is full strength")
            XCTAssertEqual(outlined.border.alpha, 0.60, accuracy: 0.001, "the outline is quieter")
            XCTAssertEqual(outlined.fill.alpha, 0, "an outlined chip has no fill")
        }
    }

    func testReduceTransparencyUsesOpaqueInk() {
        for isLight in [false, true] {
            for treatment: Style.Treatment in [.outlined, .solid] {
                let tokens = Style.tokens(for: treatment, isLight: isLight, reduceTransparency: true)
                XCTAssertEqual(treatment == .solid ? tokens.fill.alpha : tokens.border.alpha, 1,
                               "\(treatment) light=\(isLight)")
                XCTAssertEqual(tokens.text.alpha, 1)
            }
        }
    }

    func testIncreaseContrastStrengthensLinesAndInk() {
        for isLight in [false, true] {
            let normal = Style.tokens(for: .outlined, isLight: isLight)
            let increased = Style.tokens(for: .outlined, isLight: isLight, increasedContrast: true)
            XCTAssertGreaterThan(increased.borderWidth, normal.borderWidth)
            XCTAssertEqual(increased.border.alpha, 1)
            XCTAssertEqual(increased.text.alpha, 1)
            XCTAssertEqual(Style.tokens(for: .solid, isLight: isLight, increasedContrast: true).fill.alpha, 1)
        }
    }

    func testRendersEveryChipWithoutClippingOnCompactAndLargeScales() throws {
        for scale: CGFloat in [0.82, 1, 1.5] {
            for badge in board {
                let content = MediaBadgeChip(badge: badge)
                    .environment(\.themePalette, .dark)
                    .environment(\.mediaBadgeScale, scale)
                let natural = size(of: content)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.uiImage)
                // The renderer snaps the chip's paddings, text and symbol to whole points, so the
                // canvas can be a little wider than the measured size; the chip is never cut off.
                XCTAssertGreaterThanOrEqual(image.size.width, natural.width - 0.5, badge.label)
                // A rating with a warning draws its symbol as a second view, which snaps separately
                // and adds up to one more point.
                let slack: CGFloat = ContentRatingPresentation(badge.label).hasWarning ? 3 : 2
                XCTAssertLessThanOrEqual(image.size.width, natural.width + slack, badge.label)
                XCTAssertEqual(image.size.height, natural.height, accuracy: 1, badge.label)
            }
        }
    }
}
