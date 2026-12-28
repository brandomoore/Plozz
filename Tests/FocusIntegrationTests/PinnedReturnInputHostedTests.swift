@testable import AppShell
import CoreModels
@testable import CoreUI
@testable import FeatureHome
import FeatureHomeCore
@testable import FeatureLiveTV
import FeatureLiveTVCore
import FeatureSearch
import SwiftUI
import UIKit
import XCTest

@MainActor
final class PinnedReturnInputHostedTests: XCTestCase {
    func testDiscoverSwipeOnlyOpensPinnedNavigationFromFirstPoster() async throws {
        let suite = "PinnedDiscover.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DiscoverBrowseModel(store: .init(defaults: defaults), isCurrent: { true }) { feed, _ in
            guard feed == .trending else { return .init(items: [], nextPage: nil) }
            return .init(items: (1...12).map { index in
                let name = "\(feed.rawValue) \(index)"
                return MediaItem(id: name, title: name, kind: .movie)
            }, nextPage: nil)
        }
        await model.load()
        let page = NavigationStack {
            SearchView(viewModel: SearchViewModel(accounts: []), isActive: true, hasBrowse: true) { _ in
                DiscoverBrowseView(model: model, embeddedInSearch: true) { feed, items, _, _ in
                    MediaRowView(title: Text(feed.title), items: items, onSelect: { _ in })
                }
            } onSelect: { _ in }
            .modifier(NavigationRailSearchRootInset())
        }
        try await checkPosterBoundary(.search, page: page, prefix: DiscoverFeed.trending.rawValue)
    }

    func testShowcaseSwipeOnlyOpensPinnedNavigationFromFirstPoster() async throws {
        try await checkShowcaseBoundary(direction: .leftToRight)
    }

    func testPinnedNavigationRespectsEachRowOfAVerticalPosterGrid() async throws {
        let page = ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(220)), count: 4), spacing: 40) {
                ForEach(1...8, id: \.self) { index in
                    let title = index <= 4 ? "Above \(index)" : "Grid \(index - 4)"
                    PosterCardView(item: MediaItem(id: title, title: title, kind: .movie), action: {})
                }
            }
            .focusSection()
        }
        try await checkPosterBoundary(.watchlist, page: page, prefix: "Grid")
    }

    func testNativeLibraryGridKeepsLeftOnInteriorCells() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 220, height: 430)
        layout.sectionInset = .zero
        layout.minimumInteritemSpacing = 40
        layout.minimumLineSpacing = 20
        let grid = UICollectionView(frame: CGRect(x: 300, y: 100, width: 1000, height: 880), collectionViewLayout: layout)
        grid.contentInsetAdjustmentBehavior = .never
        grid.register(NativeTVLibraryCell.self, forCellWithReuseIdentifier: "poster")
        let source = UICollectionViewDiffableDataSource<Int, Int>(collectionView: grid) { grid, path, index in
            let cell = grid.dequeueReusableCell(withReuseIdentifier: "poster", for: path) as? NativeTVLibraryCell
            cell?.configure(item: MediaItem(id: "\(index)", title: "Movie \(index)", kind: .movie),
                            spoilerSettings: .default, environment: EnvironmentValues())
            return cell
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
        snapshot.appendSections([0])
        snapshot.appendItems(Array(0..<8))
        fixture.controller.view.addSubview(grid)
        await source.apply(snapshot, animatingDifferences: false)
        grid.layoutIfNeeded()
        try await wait { grid.visibleCells.count == 8 }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: fixture.window))
        for index in [7, 4] {
            let cell = try XCTUnwrap(grid.cellForItem(at: IndexPath(item: index, section: 0)))
            fixture.controller.target = cell
            system.requestFocusUpdate(to: fixture.controller)
            system.updateFocusIfNeeded()
            try await wait { cell.isFocused }
            fixture.controller.target = nil
            fixture.observer.pressesBegan([TestPress(.leftArrow)], with: UIPressesEvent())
            if index == 4 {
                try await wait { fixture.controller.navigationButton.isFocused }
                XCTAssertEqual(fixture.openCount, 1)
            } else {
                try await Task.sleep(for: .milliseconds(350))
                XCTAssertTrue(cell.isFocused)
                XCTAssertEqual(fixture.openCount, 0)
            }
        }
        withExtendedLifetime(source) {}
    }

    func testRightToLeftShowcaseOpensPinnedNavigationOnlyFromFirstPoster() async throws {
        try await checkShowcaseBoundary(direction: .rightToLeft)
    }

    private func checkShowcaseBoundary(direction: LayoutDirection) async throws {
        let items = (1...4).map { MediaItem(id: "movie-\($0)", title: "Movie \($0)", kind: .movie) }
        let row = FocusHeroRow(id: "movies", itemIDs: items.map(\.id), leadItem: items[0], items: items)
        let page = FocusHeroScrollingRows(rows: [row], model: FocusHeroModel()) { row, reporter in
            MediaRowView(title: Text("Movies"), items: row.items, onFocusEntered: reporter.entered,
                         onFocusChange: { if let item = $0 { reporter.focusedItem(item) } },
                         onCardFocused: reporter.cardFocused, onSelect: { _ in })
        }
        try await checkPosterBoundary(.home, page: page, prefix: "Movie", direction: direction)
    }

    func testPinnedNavigationCannotSkipLiveTVToolbarControls() async throws {
        let toolbar = PrototypeBrowseToolbar(
            model: LiveTVPrototypeModel(channels: []), active: .constant(true),
            focusRequest: 0, compact: false, search: {}, filters: {}, multiviews: {}
        )
        try await checkControlBoundary(.liveTV, page: toolbar, count: 3)
    }

    func testPinnedNavigationCannotSkipNestedLibraryHeaderControls() async throws {
        let header = NativeLibraryScrollingHeader(
            scrollTarget: NativeLibraryScrollTarget(),
            content: HStack {
                Button("Unavailable") {}.disabled(true)
                Button("Titles") {}
                WatchlistBrowseControls(preferences: .constant(.default))
            }.focusSection()
        )
        try await checkControlBoundary(.allLibraries, page: header, count: 3)
    }

    func testPinnedNavigationCannotSkipShorterLeadingControl() async throws {
        let row = ScrollView(.horizontal) {
            HStack(alignment: .top) {
                Button("Short") {}
                Button {} label: { Text("Tall").frame(height: 280) }
            }
        }
        try await checkControlBoundary(.music, page: row, count: 2)
    }

    private func checkControlBoundary(
        _ destination: NavigationRailDestination, page: some View, count: Int
    ) async throws {
        let (window, previous) = try await mount(destination, page: page, direction: .leftToRight)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        try await wait { system.focusedItem != nil }
        let press = try XCTUnwrap(window.gestureRecognizers?.compactMap {
            $0 as? NavigationRailEdgeCatcher.LeftPressRecognizer
        }.first)
        let controls = try DetailTintFocusProbe.nativeFocusItems(in: window).map { item in
            (item: item, x: try DetailTintFocusProbe.nativeFocusFrame(item, in: window).midX)
        }.sorted { $0.x < $1.x }
        XCTAssertEqual(controls.count, count)
        let first = try XCTUnwrap(controls.first?.item)
        let host = try XCTUnwrap(NativeFocusRegion.owningController(of: first)?.viewIfLoaded)
        let owner = try XCTUnwrap(NavigationRailFocusHostController.containing(host))
        for (index, control) in controls.enumerated().reversed() {
            let item = control.item
            try await wait { system.focusedItem === item || owner.requestFocus(to: item, using: system) }
            XCTAssertTrue(press.isEnabled && !press.railHasFocus)
            press.pressesBegan([TestPress(.leftArrow)], with: UIPressesEvent())
            if index == 0 {
                try await wait { owner.isNavigationFocused && press.railHasFocus }
            } else {
                try await Task.sleep(for: .milliseconds(350))
                guard system.focusedItem === item && !owner.isNavigationFocused else {
                    return XCTFail("Focus left control \(index), sidebar open: \(owner.isNavigationFocused)")
                }
            }
        }
    }

    private struct FocusTimeout: Error { let line: UInt }

    private func wait(line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw FocusTimeout(line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func mount(
        _ destination: NavigationRailDestination, page: some View, direction: LayoutDirection
    ) async throws -> (UIWindow, UIWindow?) {
        try await wait { UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive } }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let entries = [NavigationRailLibraryEntry(key: NavigationLibraryLayout.allLibrariesKey, library: nil)]
        window.rootViewController = UIHostingController(rootView: NavigationRailShell(
            profile: Profile(name: "Viewer"), entries: entries,
            destinations: [.home, .allLibraries, .watchlist, .liveTV, .music, .search, .settings],
            selection: .constant(destination), onOpenProfileSwitcher: {}, chrome: NavigationChromeModel(),
            content: page, contentDestination: destination
        ).environment(\.navigationStartupFocusAllowed, false).environment(\.layoutDirection, direction))
        window.makeKeyAndVisible()
        return (window, previous)
    }

    private func checkPosterBoundary(
        _ destination: NavigationRailDestination, page: some View, prefix: String,
        direction: LayoutDirection = .leftToRight
    ) async throws {
        let (window, previous) = try await mount(destination, page: page, direction: direction)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        func find(_ index: Int, in view: UIView) -> NativePosterButton? {
            if let poster = view as? NativePosterButton, poster.accessibilityLabel == "\(prefix) \(index)" { return poster }
            for child in view.subviews {
                if let poster = find(index, in: child) { return poster }
            }
            return nil
        }
        try await wait { find(4, in: window)?.canBecomeFocused == true }
        let fourth = try XCTUnwrap(find(4, in: window))
        let owner = try XCTUnwrap(NavigationRailFocusHostController.containing(fourth))
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let swipe = try XCTUnwrap(window.gestureRecognizers?.compactMap {
            $0 as? NavigationRailEdgeCatcher.BoundarySwipeRecognizer
        }.first)
        let press = try XCTUnwrap(window.gestureRecognizers?.compactMap {
            $0 as? NavigationRailEdgeCatcher.LeftPressRecognizer
        }.first)
        let rtl = direction == .rightToLeft
        XCTAssertEqual(swipe.isRightToLeft, rtl)
        func swipeTowardNavigation() {
            // A short indirect swipe can finish without tvOS advancing focus.
            let touch = TestTouch()
            let event = UIEvent()
            swipe.touchesBegan([touch], with: event)
            touch.point = CGPoint(x: 300, y: 100)
            swipe.touchesMoved([touch], with: event)
            touch.point.x += rtl ? 55 : -55
            swipe.touchesMoved([touch], with: event)
            swipe.touchesEnded([touch], with: event)
        }
        func assertStaysOn(_ poster: NativePosterButton, line: UInt = #line) async throws {
            let deadline = ContinuousClock.now + .milliseconds(350)
            repeat {
                try await Task.sleep(for: .milliseconds(20))
                guard system.focusedItem === poster, poster.isFocused, !owner.isNavigationFocused else {
                    return XCTFail("Focus left \(poster.accessibilityLabel ?? "the poster")", line: line)
                }
            } while ContinuousClock.now < deadline
            XCTAssertTrue(poster.artworkView.adjustsImageWhenAncestorFocused, line: line)
        }
        for index in [4, 3, 2, 1] {
            let poster = try XCTUnwrap(find(index, in: window))
            try await wait { poster.isFocused || owner.requestFocus(to: poster, using: system) }
            try await wait { swipe.isEnabled && !swipe.railHasFocus && press.isEnabled && poster.isFocused }
            if destination == .search, index == 4 {
                // Park the fourth poster at the leading slot with all its predecessors offscreen.
                var parent = poster.superview
                while let current = parent, !(current is UIScrollView) { parent = current.superview }
                let scroll = try XCTUnwrap(parent as? UIScrollView)
                let start = scroll.contentOffset
                let x = poster.convert(poster.bounds, to: scroll).minX - scroll.adjustedContentInset.left
                scroll.setContentOffset(CGPoint(x: x, y: start.y), animated: false)
                try await wait { abs(scroll.contentOffset.x - x) < 1 && poster.isFocused }
                press.pressesBegan([TestPress(.leftArrow)], with: UIPressesEvent())
                try await assertStaysOn(poster)
                XCTAssertEqual(scroll.contentOffset.x, x, accuracy: 1)
                scroll.setContentOffset(start, animated: false)
                try await wait { abs(scroll.contentOffset.x - start.x) < 1 && poster.isFocused }
            }
            swipeTowardNavigation()
            if index > 1 {
                try await assertStaysOn(poster)
                if destination == .home {
                    let earlier = try XCTUnwrap(find(index - 1, in: window))
                    let frame = poster.convert(poster.bounds, to: window)
                    let previousFrame = earlier.convert(earlier.bounds, to: window)
                    XCTAssertTrue(rtl ? frame.maxX <= previousFrame.minX : previousFrame.maxX <= frame.minX)
                }
                continue
            }
            try await wait { owner.isNavigationFocused && swipe.railHasFocus && !poster.isFocused }
            press.pressesBegan([TestPress(rtl ? .leftArrow : .rightArrow)], with: UIPressesEvent())
            try await wait { system.focusedItem === poster && poster.isFocused && !owner.isNavigationFocused }
            try await assertStaysOn(poster)
        }
    }

    func testConsumedHorizontalInputCannotOpenRail() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        fixture.controller.ownsHorizontalNavigationInput = true
        fixture.observer.checkFocusAfterInput(before: fixture.controller.contentButton, wasInRail: false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 0)
        XCTAssertTrue(fixture.controller.contentButton.isFocused)
    }

    func testQueuedBoundaryCheckRechecksInputOwnership() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        fixture.observer.checkFocusAfterInput(before: fixture.controller.contentButton, wasInRail: false)
        fixture.controller.ownsHorizontalNavigationInput = true
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 0)
        XCTAssertTrue(fixture.controller.contentButton.isFocused)
    }

    func testSwipeRechecksInputOwnershipAtRelease() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let swipe = NavigationRailEdgeCatcher.BoundarySwipeRecognizer()
        fixture.window.addGestureRecognizer(swipe)
        var callbacks = 0
        swipe.onSwipe = { _, _, _ in callbacks += 1 }
        let touch = TestTouch()
        let event = UIEvent()
        swipe.touchesBegan([touch], with: event)
        touch.point = CGPoint(x: 300, y: 100)
        swipe.touchesMoved([touch], with: event)
        fixture.controller.ownsHorizontalNavigationInput = true
        touch.point = CGPoint(x: 100, y: 100)
        swipe.touchesMoved([touch], with: event)
        swipe.touchesEnded([touch], with: event)
        XCTAssertEqual(callbacks, 0)
    }

    func testPresentedPlayerControlsCannotOpenBackgroundRail() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let player = Controller()
        player.modalPresentationStyle = .overFullScreen
        await withCheckedContinuation { continuation in
            fixture.controller.present(player, animated: false) { continuation.resume() }
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while !player.contentButton.isFocused, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(player.contentButton.isFocused)
        fixture.observer.checkFocusAfterInput(before: player.contentButton, wasInRail: false)
        let swipe = NavigationRailEdgeCatcher.BoundarySwipeRecognizer()
        fixture.window.addGestureRecognizer(swipe)
        var callbacks = 0
        swipe.onSwipe = { _, _, _ in callbacks += 1 }
        let touch = TestTouch()
        let event = UIEvent()
        swipe.touchesBegan([touch], with: event)
        touch.point = CGPoint(x: 300, y: 100)
        swipe.touchesMoved([touch], with: event)
        touch.point = CGPoint(x: 100, y: 100)
        swipe.touchesMoved([touch], with: event)
        swipe.touchesEnded([touch], with: event)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 0)
        XCTAssertEqual(callbacks, 0)
        XCTAssertTrue(player.contentButton.isFocused)
    }

    func testBlockedLeftCannotOpenRailAfterVisualReturnFinishes() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        fixture.observer.checkFocusAfterInput(before: fixture.controller.contentButton, wasInRail: false)
        guardView.releaseWhenIdle()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 0)
        XCTAssertTrue(fixture.controller.contentButton.isFocused)

        fixture.observer.checkFocusAfterInput(before: fixture.controller.contentButton, wasInRail: false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 1, "A fresh Left after return must still open pinned navigation.")
        XCTAssertTrue(fixture.controller.navigationButton.isFocused)
    }

    func testTransitionInvalidatesAnAlreadyQueuedBoundaryCheck() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        fixture.observer.checkFocusAfterInput(before: fixture.controller.contentButton, wasInRail: false)
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        guardView.releaseWhenIdle()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 0)
    }

    func testHeldArrowRemainsConsumedUntilRelease() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        let press = TestPress(.leftArrow)
        let event = UIPressesEvent()
        guardView.pressesBegan([press], with: event)
        fixture.observer.pressesBegan([press], with: event)
        guardView.releaseWhenIdle()
        XCTAssertTrue(guardView.view === fixture.window)
        XCTAssertNil(DetailTransitionNavigation.navigationInputEpoch(in: fixture.window))
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 0)

        guardView.pressesEnded([press], with: event)
        XCTAssertTrue(guardView.view === fixture.window, "Observers of the same release event must still see suppression.")
        fixture.observer.checkFocusAfterInput(before: fixture.controller.contentButton, wasInRail: false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(guardView.view)
        XCTAssertNotNil(DetailTransitionNavigation.navigationInputEpoch(in: fixture.window))
        XCTAssertEqual(fixture.openCount, 0)
    }

    func testSwipeBeginningDuringReturnCannotOpenNavigationAfterRelease() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        let swipe = NavigationRailEdgeCatcher.BoundarySwipeRecognizer()
        fixture.window.addGestureRecognizer(swipe)
        swipe.onSwipe = { [weak observer = fixture.observer] before, wasInRail, epoch in
            observer?.checkFocusAfterInput(before: before, wasInRail: wasInRail, inputEpoch: epoch)
        }
        let touch = TestTouch()
        let event = UIEvent()
        guardView.touchesBegan([touch], with: event)
        swipe.touchesBegan([touch], with: event)
        touch.point = CGPoint(x: 300, y: 100)
        swipe.touchesMoved([touch], with: event)
        touch.point = CGPoint(x: 100, y: 100)
        swipe.touchesMoved([touch], with: event)
        guardView.releaseWhenIdle()
        guardView.touchesEnded([touch], with: event)
        swipe.touchesEnded([touch], with: event)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 0)
        XCTAssertNil(guardView.view)

        let fresh = TestTouch()
        swipe.touchesBegan([fresh], with: event)
        fresh.point = CGPoint(x: 300, y: 100)
        swipe.touchesMoved([fresh], with: event)
        fresh.point = CGPoint(x: 100, y: 100)
        swipe.touchesMoved([fresh], with: event)
        swipe.touchesEnded([fresh], with: event)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(fixture.openCount, 1)
    }

    func testSwipeCannotCrossACompletedTransitionEpoch() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let swipe = NavigationRailEdgeCatcher.BoundarySwipeRecognizer()
        fixture.window.addGestureRecognizer(swipe)
        var callbacks = 0
        swipe.onSwipe = { _, _, _ in callbacks += 1 }
        let touch = TestTouch()
        let event = UIEvent()
        swipe.touchesBegan([touch], with: event)
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        guardView.releaseWhenIdle()
        touch.point = CGPoint(x: 300, y: 100)
        swipe.touchesMoved([touch], with: event)
        touch.point = CGPoint(x: 100, y: 100)
        swipe.touchesMoved([touch], with: event)
        swipe.touchesEnded([touch], with: event)
        XCTAssertEqual(callbacks, 0)
    }

    func testMixedInputDrainsOnlyAfterBothPressAndTouchEnd() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        let press = TestPress(.downArrow)
        let touch = TestTouch()
        guardView.pressesBegan([press], with: UIPressesEvent())
        guardView.touchesBegan([touch], with: UIEvent())
        guardView.releaseWhenIdle()
        guardView.pressesEnded([press], with: UIPressesEvent())
        await Task.yield()
        XCTAssertTrue(guardView.view === fixture.window)
        guardView.touchesCancelled([touch], with: UIEvent())
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(guardView.view)
    }

    func testBackIsNotCapturedAndForceTeardownDoesNotWaitForInput() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        let back = TestPress(.menu)
        guardView.pressesBegan([back], with: UIPressesEvent())
        guardView.pressesEnded([back], with: UIPressesEvent())
        XCTAssertEqual(guardView.state, .possible)
        guardView.pressesBegan([TestPress(.leftArrow)], with: UIPressesEvent())
        guardView.invalidate()
        XCTAssertNil(guardView.view)
    }

    func testHeroNavigationRequestsRespectTheSameWindowGate() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let interaction = PlozzPinnedSidebarInteraction()
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        interaction.requestOpen()
        XCTAssertEqual(interaction.openRequest, 0)
        guardView.releaseWhenIdle()
        interaction.requestOpen()
        XCTAssertEqual(interaction.openRequest, 1)
    }

    func testLeavingTheAppCannotLeaveAWaitingGuardInstalled() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let guardView = DetailTransitionNavigation.installInputGuard(in: fixture.window)
        guardView.pressesBegan([TestPress(.leftArrow)], with: UIPressesEvent())
        guardView.releaseWhenIdle()
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertNil(guardView.view)
    }

    private func makeFixture() async throws -> Fixture {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let fixture = Fixture(scene: scene)
        while !fixture.controller.contentButton.isFocused, ContinuousClock.now < deadline {
            fixture.window.rootViewController?.setNeedsFocusUpdate()
            fixture.window.rootViewController?.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(fixture.controller.contentButton.isFocused)
        return fixture
    }

    @MainActor
    private final class Fixture {
        let window: UIWindow
        let previous: UIWindow?
        let controller = Controller()
        let observer = NavigationRailEdgeCatcher.LeftPressRecognizer()
        var openCount = 0

        init(scene: UIWindowScene) {
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.view.layoutIfNeeded()
            window.addGestureRecognizer(observer)
            observer.onOpenNavigation = { [weak self] in
                guard let self else { return }
                openCount += 1
                controller.navigationButton.isEnabled = true
                let system = UIFocusSystem.focusSystem(for: window)
                system?.requestFocusUpdate(to: controller)
                system?.updateFocusIfNeeded()
            }
        }

        func close() {
            for recognizer in window.gestureRecognizers ?? [] {
                if let guardView = recognizer as? DetailTransitionInputGuard { guardView.invalidate() }
            }
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
    }

    private final class Controller: UIViewController, HorizontalNavigationInputOwning {
        let contentButton = UIButton(type: .system)
        let navigationButton = UIButton(type: .system)
        weak var target: UIView?
        var ownsHorizontalNavigationInput = false
        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            [target ?? (navigationButton.isEnabled ? navigationButton : contentButton)]
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            contentButton.setTitle("Selected content", for: .normal)
            contentButton.frame = CGRect(x: 800, y: 450, width: 360, height: 100)
            navigationButton.setTitle("Navigation", for: .normal)
            // Match the collapsed rail: its buttons only become eligible on explicit entry.
            navigationButton.isEnabled = false
            navigationButton.frame = CGRect(x: 80, y: 450, width: 320, height: 100)
            view.addSubview(contentButton)
            view.addSubview(navigationButton)
        }
    }
}

private final class TestPress: UIPress {
    private let pressedType: UIPress.PressType
    init(_ type: UIPress.PressType) {
        pressedType = type
        super.init()
    }
    override var type: UIPress.PressType { pressedType }
}

private final class TestTouch: UITouch {
    var point = CGPoint.zero
    override func location(in view: UIView?) -> CGPoint { point }
}
