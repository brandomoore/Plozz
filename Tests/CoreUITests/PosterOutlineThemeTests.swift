#if os(tvOS)
import CoreModels
@testable import SharedRendering
import SwiftUI
import XCTest
@testable import CoreUI

@MainActor
final class PosterOutlineThemeTests: XCTestCase {
    /// On the Apple TV HD and first 4K the outline is the only sign of focus, so it must stand out from the page.
    func testTheFocusOutlineStandsOutFromThePageInEveryTheme() throws {
        for (name, palette) in [("light", ThemePalette.light), ("dark", .dark)] {
            var environment = EnvironmentValues()
            environment.themePalette = palette
            environment.plozzHardwareTier = .legacy
            environment.compositedLibraryPosters = true
            let cell = NativeTVLibraryCell(frame: CGRect(x: 0, y: 0, width: 300, height: 560))
            cell.configure(item: MediaItem(id: "film", title: "Film", kind: .movie), spoilerSettings: .default,
                           environment: environment)
            cell.updateConfiguration(using: cell.configurationState)
            let poster = try XCTUnwrap(cell.subviews.compactMap { $0 as? PosterLiftView }.first)
            XCTAssertEqual(poster.effect, .outline)
            let border = try XCTUnwrap(poster.subviews.first { $0.layer.borderWidth > 0 }?.layer.borderColor)
            var page: CGFloat = 0, line: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(UIColor(palette.backgroundBase).getWhite(&page, alpha: &alpha), name)
            XCTAssertTrue(UIColor(cgColor: border).getWhite(&line, alpha: &alpha), name)
            XCTAssertGreaterThan(abs(line * alpha + page * (1 - alpha) - page), 0.5, name)
        }
    }
}
#endif
