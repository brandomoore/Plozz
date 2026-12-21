import CoreModels
import CoreUI
import SwiftUI
import UIKit
import XCTest
@testable import AppShelliOS

@MainActor
final class SeasonPickerLayoutTests: XCTestCase {
    func testExplicitStyleOverridesAvailableSpace() async throws {
        let scrolling = try await usesTabs(width: 320, titles: Self.titles(16), style: .tabs)
        let menu = try await usesTabs(width: 1032, titles: Self.titles(2), style: .menu)
        XCTAssertTrue(scrolling)
        XCTAssertFalse(menu)
    }

    func testTabsStayWhileEverySeasonFitsAndAMenuTakesOverWhenTheyDoNot() async throws {
        for (width, seasons, expectsTabs) in [
            (320.0, 2, true), (320, 4, false),
            (375, 2, true), (375, 4, false),
            (402, 3, true), (402, 4, false),
            (440, 3, true), (440, 4, false),
            (1032, 6, true), (1032, 14, false)
        ] {
            let usesTabs = try await usesTabs(width: width, titles: Self.titles(seasons))
            XCTAssertEqual(usesTabs, expectsTabs, "\(seasons) seasons at \(width)pt")
        }
    }

    func testLargeTextAndLongNamesMoveToTheMenuAtTheSameWidth() async throws {
        let large = try await usesTabs(width: 402, titles: Self.titles(3), textSize: .accessibility3)
        XCTAssertFalse(large)
        let long = try await usesTabs(width: 402, titles: ["The Beginning of the Long Voyage", "The Return"])
        XCTAssertFalse(long)
    }

    func testOneSeasonKeepsItsTabHoweverLongItsName() async throws {
        let single = try await usesTabs(
            width: 320, titles: ["A Single Season With a Remarkably Long Name"], textSize: .accessibility3
        )
        XCTAssertTrue(single)
    }

    func testChoosingASeasonNeverChangesTheLayout() async throws {
        for width in stride(from: 300.0, through: 460, by: 2) {
            let titles = ["Season 1", "Season 2", "Specials"]
            var layouts: Set<Bool> = []
            for selected in titles.indices {
                let layout = try await usesTabs(width: width, titles: titles, selected: selected)
                layouts.insert(layout)
            }
            XCTAssertEqual(layouts.count, 1, "\(width)pt")
        }
    }

    private static func titles(_ count: Int) -> [String] { (1...count).map { "Season \($0)" } }

    /// The tabs live in a horizontal scroll view; the menu has none.
    private func usesTabs(
        width: CGFloat, titles: [String], selected: Int = 0, textSize: DynamicTypeSize = .large,
        style: SeasonPickerStyle = .adaptive
    ) async throws -> Bool {
        let seasons = titles.enumerated().map { MediaItem(id: "\($0.offset)", title: $0.element, kind: .season) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        window.rootViewController = UIHostingController(rootView: SeriesSeasonPicker(
            seasons: seasons, selection: "\(selected)", style: style, horizontalInset: 22,
            tabStyle: PlozzSeasonTabStyle.init(isSelected:), onSelect: { _ in }
        )
        .environment(\.dynamicTypeSize, textSize)
        .environment(\.themePalette, .dark)
        .frame(width: width))
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        await Task.yield()
        window.layoutIfNeeded()
        return Self.containsScrollView(window)
    }

    private static func containsScrollView(_ view: UIView) -> Bool {
        view is UIScrollView || view.subviews.contains(where: containsScrollView)
    }
}
