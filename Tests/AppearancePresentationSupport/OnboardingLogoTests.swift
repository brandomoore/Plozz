#if canImport(UIKit)
import CoreUI
import SwiftUI
import XCTest

@MainActor
final class OnboardingLogoTests: XCTestCase {
    func testOneSelectedLogoInBothPalettes() throws {
        for palette in [ThemePalette.light, .dark] {
            func render(_ view: some View) throws -> Data {
                let renderer = ImageRenderer(content: view.environment(\.themePalette, palette)
                    .frame(width: 184, height: 88))
                return try XCTUnwrap(renderer.uiImage?.pngData())
            }
            let wordmark = try render(PlozzBrandArtwork(.wordmark))
            XCTAssertEqual(try render(PlozzOnboardingLogo()), wordmark)
            var images = Set<Data>()
            for brand in PlozzBrand.allCases {
                let actual = try render(PlozzOnboardingLogo().environment(\.plozzBrand, brand))
                let expected = PlozzBrandArtwork(brand == .standard ? .wordmark : .neutral)
                XCTAssertEqual(actual, try render(expected.environment(\.plozzBrand, brand)))
                XCTAssertNotEqual(actual, try render(Color.clear))
                XCTAssertTrue(images.insert(actual).inserted)
            }
        }
    }
}
#endif
