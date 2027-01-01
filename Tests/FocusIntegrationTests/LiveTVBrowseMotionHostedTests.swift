import Observation
import SwiftUI
import UIKit
import XCTest
import FeatureLiveTVCore
@testable import AppShell
@testable import FeatureLiveTV
@testable import CoreUI
@testable import FeaturePlayback

@MainActor
final class LiveTVBrowseMotionHostedTests: XCTestCase {
    func testGuideCategoryHandoffOwnsPinnedNavigationFallbackUntilFocusLeaves() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        typealias Guide = LiveTVNativeGuideList<Int, Button<Text>, Text>
        let controller = Guide.Controller()
        controller.parentView = Guide(
            rows: [.init(channelID: "channel")], scrollController: LiveTVGuideScrollController(),
            scrolled: { _, _ in }, revision: { _ in 0 }, leadingExit: {}, timelineWidth: 5_000, pinnedWidth: 140,
            stationaryContent: { _ in Button("Channel") {} }, scrollingContent: { _ in Text("Programme") }
        )
        controller.swiftUIEnvironment = EnvironmentValues()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let observer = NavigationRailEdgeCatcher.LeftPressRecognizer()
        window.addGestureRecognizer(observer)
        var opens = 0
        observer.onOpenNavigation = { opens += 1 }
        defer {
            window.removeGestureRecognizer(observer)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        for _ in 0..<50 where system.focusedItem == nil {
            window.layoutIfNeeded()
            system.requestFocusUpdate(to: controller)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let item = try XCTUnwrap(system.focusedItem)
        XCTAssertFalse(NavigationRailEdgeCatcher.permitsNavigationFallback(from: item))
        observer.checkFocusAfterInput(before: item, wasInRail: false)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertTrue(system.focusedItem === item)
        XCTAssertEqual(opens, 0)

        controller.parentView?.leadingExit = nil
        XCTAssertTrue(NavigationRailEdgeCatcher.permitsNavigationFallback(from: item),
                      "Guides without a category handoff must retain normal edge navigation.")
        observer.checkFocusAfterInput(before: item, wasInRail: false)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(opens, 1)
    }

    func testCategoryFastScrollKeepsVisibleRowsFocusableAfterEntry() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let state = CategoryFocusFixtureState()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let host = CategoryFocusHost(rootView: CategoryFocusPage(state: state))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        for _ in 0..<30 where system.focusedItem == nil {
            window.layoutIfNeeded()
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(250))
        let initial = try XCTUnwrap(system.focusedItem)
        let scroll = try XCTUnwrap(categoryScrollView(in: window))
        let initialFrame = try XCTUnwrap(NavigationRowFocusRequester.frame(of: initial, relativeTo: scroll))
        XCTAssertTrue(scroll.bounds.contains(CGPoint(x: initialFrame.midX, y: initialFrame.midY)))
        XCTAssertLessThan(initialFrame.minY - scroll.bounds.minY, LiveTVLayout.controlHeight)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height * 3)
        XCTAssertGreaterThan(visibleCategoryFocusItems(in: window, scroll: scroll).count, 2,
                             "The initial category entry must complete before the scrolling reproduction.")

        for fraction in [0.7, 0.9, 0.45] {
            scroll.setContentOffset(
                CGPoint(x: 0, y: (scroll.contentSize.height - scroll.bounds.height) * fraction),
                animated: false
            )
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }
        let visible = visibleCategoryFocusItems(in: window, scroll: scroll)
        XCTAssertGreaterThan(visible.count, 2, "Fast scrolling must not disable the newly visible categories.")
        let target = try XCTUnwrap(visible.first)
        host.target = target
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(system.focusedItem === target, "A visible category must still accept real native focus.")
    }

    func testCategoryEntryRestoresLastFocusAfterThePaneIsRecreated() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let state = CategoryFocusFixtureState()
        state.allowsExternalFocus = true
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let host = CategoryFocusHost(rootView: CategoryFocusPage(state: state))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        for _ in 0..<30 where system.focusedItem == nil {
            window.layoutIfNeeded()
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(250))
        let scroll = try XCTUnwrap(categoryScrollView(in: window))
        let initial = try XCTUnwrap(system.focusedItem)
        let initialFrame = try XCTUnwrap(NavigationRowFocusRequester.frame(of: initial, relativeTo: scroll))
        XCTAssertTrue(scroll.bounds.contains(CGPoint(x: initialFrame.midX, y: initialFrame.midY)))
        XCTAssertLessThan(initialFrame.minY - scroll.bounds.minY, LiveTVLayout.controlHeight)
        XCTAssertGreaterThan(visibleCategoryFocusItems(in: window, scroll: scroll).count, 2,
                             "The initial category entry must complete before moving focus away.")
        let otherPane = try XCTUnwrap(categoryFocusItems(in: window).first {
            (NavigationRowFocusRequester.frame(of: $0, relativeTo: window)?.minX ?? 0) > 500
        })
        host.target = otherPane
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(system.focusedItem === otherPane)
        let category = try XCTUnwrap(visibleCategoryFocusItems(in: window, scroll: scroll).first { $0 === initial },
                                     "The selected category must remain eligible after departure.")
        host.target = category
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(system.focusedItem === category)
        XCTAssertGreaterThan(visibleCategoryFocusItems(in: window, scroll: scroll).count, 2,
                             "Returning to the selected category must release the entry gate again.")

        host.target = nil
        let next = try XCTUnwrap(visibleCategoryFocusItems(in: window, scroll: scroll).first {
            (NavigationRowFocusRequester.frame(of: $0, relativeTo: scroll)?.minY ?? 0) > initialFrame.maxY
        })
        host.target = next
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        let lastControl = try XCTUnwrap(state.lastFocusedControl)
        XCTAssertNotEqual(lastControl, .category(state.model.category),
                          "Focus a category without selecting it.")
        let nextFrame = try XCTUnwrap(NavigationRowFocusRequester.frame(of: next, relativeTo: scroll))
        host.target = nil
        state.request += 1
        try await Task.sleep(for: .milliseconds(250))
        let restored = try XCTUnwrap(system.focusedItem)
        let restoredFrame = try XCTUnwrap(NavigationRowFocusRequester.frame(of: restored, relativeTo: scroll))
        XCTAssertEqual(restoredFrame.minY, nextFrame.minY, accuracy: 1,
                       "Entry must restore the last focused category, not the selected filter.")

        host.target = otherPane
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        host.target = nil
        state.showsSidebar = false
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(state.lastFocusedControl, lastControl)
        state.isRevealing = true
        state.showsSidebar = true
        state.request += 1
        try await Task.sleep(for: .milliseconds(80))
        state.isRevealing = false
        try await Task.sleep(for: .milliseconds(250))
        let reopenedScroll = try XCTUnwrap(categoryScrollView(in: window))
        XCTAssertTrue(NativeFocusRegion.contains(system.focusedItem, in: reopenedScroll))
        XCTAssertEqual(state.lastFocusedControl, lastControl)
        XCTAssertNil(state.model.category, "Restoring focus must not select a different filter.")

        guard case .category(let removedCategory) = lastControl else {
            return XCTFail("Expected a remembered category")
        }
        host.target = otherPane
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        host.target = nil
        state.showsSidebar = false
        try await Task.sleep(for: .milliseconds(80))
        try state.model.replaceChannels(state.model.channels.filter { $0.category != removedCategory })
        state.isRevealing = true
        state.showsSidebar = true
        state.request += 1
        try await Task.sleep(for: .milliseconds(80))
        state.isRevealing = false
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(NativeFocusRegion.contains(system.focusedItem, in: try XCTUnwrap(categoryScrollView(in: window))))
        XCTAssertEqual(state.lastFocusedControl, .category(nil),
                       "A removed category must fall back to the current filter.")
    }

    func testCategoryFocusRequestWaitsForRevealCompletionWithoutNativeOwner() async throws {
        try await assertCategoryRevealHandoff(usesNativeOwner: false)
    }

    func testNativeCategoryFocusArrivesDuringRevealAndDoesNotReplayOnCompletion() async throws {
        try await assertCategoryRevealHandoff(usesNativeOwner: true)
    }

    private func assertCategoryRevealHandoff(usesNativeOwner: Bool) async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let state = CategoryFocusFixtureState()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let host = CategoryFocusHost(rootView: CategoryFocusPage(state: state))
        var nativeRequests = 0
        if usesNativeOwner {
            state.nativeFocusRequest = { [weak host] marker in
                guard let host, let window = marker.window,
                      let system = UIFocusSystem.focusSystem(for: window),
                      let target = NavigationRowFocusRequester.target(for: marker, in: window) else { return false }
                nativeRequests += 1
                host.target = target
                defer { host.target = nil }
                system.requestFocusUpdate(to: host)
                system.updateFocusIfNeeded()
                return system.focusedItem === target
            }
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let deadline = ContinuousClock.now + .seconds(2)
        while system.focusedItem == nil, ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(250))
        let scroll = try XCTUnwrap(categoryScrollView(in: window))
        let selected = try XCTUnwrap(system.focusedItem)
        XCTAssertTrue(NativeFocusRegion.contains(selected, in: scroll))
        XCTAssertEqual(state.lastFocusedControl, .category(nil))
        let selectedFrame = try XCTUnwrap(NavigationRowFocusRequester.frame(of: selected, relativeTo: scroll))
        state.allowsExternalFocus = true
        await Task.yield()
        window.layoutIfNeeded()
        let guide = try XCTUnwrap(categoryFocusItems(in: window).first {
            (NavigationRowFocusRequester.frame(of: $0, relativeTo: window)?.minX ?? 0) > 500
        })
        host.target = guide
        system.requestFocusUpdate(to: host)
        system.updateFocusIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(system.focusedItem === guide)
        host.target = nil
        state.active = false

        state.isRevealing = true
        state.request += 1
        if usesNativeOwner {
            let deadline = ContinuousClock.now + .seconds(2)
            while (!state.active || !NativeFocusRegion.contains(system.focusedItem, in: scroll)),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(state.active, "SwiftUI must acknowledge the native category focus before departure.")
            XCTAssertTrue(state.isRevealing)
            XCTAssertTrue(NativeFocusRegion.contains(system.focusedItem, in: scroll),
                          "The native handoff must not wait for animation completion.")
            let early = try XCTUnwrap(system.focusedItem)
            XCTAssertEqual(try XCTUnwrap(NavigationRowFocusRequester.frame(of: early, relativeTo: scroll)).minY,
                           selectedFrame.minY, accuracy: 1)
            let count = nativeRequests
            host.target = guide
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await waitForHostedLayout(window)
            XCTAssertTrue(system.focusedItem === guide, "The guide must receive focus before reveal completion.")
            host.target = nil
            state.isRevealing = false
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertTrue(system.focusedItem === guide,
                          "Leaving during reveal must not let completion pull focus back.")
            XCTAssertEqual(nativeRequests, count)
            return
        }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(system.focusedItem === guide, "SwiftUI-only hosts still wait for the pane to finish opening.")

        state.isRevealing = false
        try await Task.sleep(for: .milliseconds(250))
        let focused = try XCTUnwrap(system.focusedItem)
        let focusedFrame = try XCTUnwrap(NavigationRowFocusRequester.frame(of: focused, relativeTo: scroll))
        XCTAssertTrue(NativeFocusRegion.contains(focused, in: scroll))
        XCTAssertEqual(focusedFrame.minY, selectedFrame.minY, accuracy: 1,
                       "Presentation completion must focus the selected category without another input.")
    }

    func testCategoryReturnPreservesItsScrollPosition() async throws {
        try await assertCategoryScrollRestoration()
    }

    func testCategoryReturnPreservesItsScrollPositionInRightToLeftLayout() async throws {
        try await assertCategoryScrollRestoration(direction: .rightToLeft)
    }

    func testCategoryReturnPreservesItsScrollPositionWithoutAnimation() async throws {
        try await assertCategoryScrollRestoration(disablesAnimations: true)
    }

    private func assertCategoryScrollRestoration(
        direction: LayoutDirection = .leftToRight, disablesAnimations: Bool = false
    ) async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let state = CategoryFocusFixtureState()
        state.active = true
        state.usesBrowseLayout = true
        state.direction = direction
        state.disablesAnimations = disablesAnimations
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let host = CategoryFocusHost(rootView: CategoryFocusPage(state: state))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let entryDeadline = ContinuousClock.now + .seconds(3)
        while state.lastFocusedControl == nil, ContinuousClock.now < entryDeadline {
            window.layoutIfNeeded()
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try await waitForHostedLayout(window)
        let scroll = try XCTUnwrap(categoryScrollView(in: window))
        XCTAssertTrue(NativeFocusRegion.contains(system.focusedItem, in: scroll))

        for fraction in [0.45, 0.8, 0.6] {
            // A deep jump recycles the old focus item before the new category receives focus.
            state.active = false
            scroll.setContentOffset(
                CGPoint(x: 0, y: (scroll.contentSize.height - scroll.bounds.height) * fraction),
                animated: false
            )
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let target = try XCTUnwrap(visibleCategoryFocusItems(in: window, scroll: scroll).first {
                guard let frame = NavigationRowFocusRequester.frame(of: $0, relativeTo: scroll) else { return false }
                let viewportY = frame.minY - scroll.bounds.minY
                return viewportY > 60 && viewportY < scroll.bounds.height / 3
            })
            host.target = target
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await waitForHostedLayout(window)
            let deadline = ContinuousClock.now + .seconds(3)
            var stable = 0
            while stable < 5, ContinuousClock.now < deadline {
                let previous = scroll.contentOffset
                try await Task.sleep(for: .milliseconds(20))
                stable = !scroll.isScrollAnimating && scroll.contentOffset == previous ? stable + 1 : 0
            }
            XCTAssertEqual(stable, 5)
            XCTAssertTrue(system.focusedItem === target)
            let remembered = try XCTUnwrap(state.lastFocusedControl)
            XCTAssertNotEqual(remembered, .category(nil), "The fixture must register a deep category before leaving.")
            let before = try XCTUnwrap(NavigationRowFocusRequester.frame(of: target, relativeTo: window))
            let offset = scroll.contentOffset.y
            state.active = false
            state.allowsExternalFocus = true
            try await waitForHostedLayout(window)
            let guide = try XCTUnwrap(categoryFocusItems(in: window).first {
                guard let frame = NavigationRowFocusRequester.frame(of: $0, relativeTo: window) else { return false }
                return abs(frame.width - 300) < 1 && abs(frame.height - 100) < 1
            })
            host.target = guide
            system.requestFocusUpdate(to: host)
            system.updateFocusIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertTrue(system.focusedItem === guide)
            host.target = nil
            state.collapsed = true
            try await waitForHostedLayout(window)
            XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1)

            state.isRevealing = true
            state.request += 1
            withAnimation(
                disablesAnimations ? nil : LiveTVLayout.sidebarAnimation, completionCriteria: .removed
            ) {
                state.collapsed = false
                state.active = true
            } completion: {
                state.isRevealing = false
            }
            let returnDeadline = ContinuousClock.now + .seconds(3)
            while (state.isRevealing || !NativeFocusRegion.contains(system.focusedItem, in: scroll)),
                  ContinuousClock.now < returnDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(state.isRevealing)
            try await waitForHostedLayout(window)
            let reopenedScroll = try XCTUnwrap(categoryScrollView(in: window))
            let restored = try XCTUnwrap(system.focusedItem)
            let after = try XCTUnwrap(NavigationRowFocusRequester.frame(of: restored, relativeTo: window))
            XCTAssertTrue(reopenedScroll === scroll, "Collapsing must retain the native category viewport.")
            XCTAssertTrue(NativeFocusRegion.contains(restored, in: scroll),
                          "Expected \(remembered) at \(before), got focus at \(after).")
            XCTAssertEqual(state.lastFocusedControl, remembered)
            XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1, "Returning must not recenter the category.")
            XCTAssertEqual(after.minY, before.minY, accuracy: 1, "The focused category must stay at the same screen height.")
            XCTAssertNil(state.model.category, "Focus restoration must not select the category.")
        }
    }

    private func categoryScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height {
            return scroll
        }
        return view.subviews.lazy.compactMap { self.categoryScrollView(in: $0) }.first
    }

    private func categoryFocusItems(in window: UIWindow) -> [any UIFocusItem] {
        var containers: [any UIFocusItemContainer] = [window]
        var seen = Set<ObjectIdentifier>()
        var result: [any UIFocusItem] = []
        while let container = containers.popLast() {
            guard seen.insert(ObjectIdentifier(container)).inserted else { continue }
            let frame = container.coordinateSpace.convert(window.bounds, from: window)
            for item in container.focusItems(in: frame) {
                if let children = item.focusItemContainer { containers.append(children) }
                if let view = item as? UIView { containers.append(view) }
                if item.canBecomeFocused, !(item is UIScrollView) { result.append(item) }
            }
        }
        return result
    }

    private func visibleCategoryFocusItems(in window: UIWindow, scroll: UIScrollView) -> [any UIFocusItem] {
        categoryFocusItems(in: window).filter { item in
            guard let frame = NavigationRowFocusRequester.frame(of: item, relativeTo: scroll) else { return false }
            return scroll.bounds.contains(CGPoint(x: frame.midX, y: frame.midY))
                && frame.width > 300 && frame.height > 30
        }
    }

    @MainActor @Observable final class CategoryFocusFixtureState {
        var active = false
        var request = 1
        var allowsExternalFocus = false
        var isRevealing = false
        var showsSidebar = true
        var usesBrowseLayout = false
        var collapsed = false
        var direction = LayoutDirection.leftToRight
        var disablesAnimations = false
        var nativeFocusRequest: (@MainActor (UIView) -> Bool)?
        var lastFocusedControl: LiveTVBrowseSidebar.Control?
        let model = LiveTVModel(channels: (0..<80).map {
            LiveTVChannel(
                id: "category-\($0)", number: $0, name: "Channel \($0)",
                category: String(format: "Category %02d", $0), symbol: "tv", accent: 0,
                source: .iptv, tagline: ""
            )
        })
    }

    private struct CategoryFocusPage: View {
        @Bindable var state: CategoryFocusFixtureState

        var body: some View {
            Group {
                if state.usesBrowseLayout {
                    let layout = LiveTVPreviewLayout(
                        size: CGSize(width: 1800, height: 960), hidesSidebar: state.collapsed
                    )
                    LiveTVBrowseLayout(layout: layout) {
                        Color.clear.frame(height: layout.heroHeight)
                    } sidebar: {
                        sidebar
                    } guide: {
                        guide
                            .liveTVFocusGate(state.active && !state.collapsed)
                    }
                    .frame(width: layout.contentFrame.width, height: layout.contentFrame.height)
                } else {
                    HStack(alignment: .top, spacing: 80) {
                        if state.showsSidebar {
                            sidebar.frame(width: 384, height: 900)
                        }
                        guide
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(60)
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
            .environment(\.layoutDirection, state.direction)
            .environment(\.plozzNativeControlFocusRequest, state.nativeFocusRequest)
            .transaction { $0.disablesAnimations = state.disablesAnimations }
        }

        private var sidebar: some View {
            LiveTVBrowseSidebar(
                model: state.model, configuration: .empty, active: $state.active,
                lastFocusedControl: $state.lastFocusedControl, focusRequest: 0,
                categoryFocusRequest: state.request, restoresCategoryFocus: true,
                isRevealing: state.isRevealing,
                search: {}, enterGuide: {}, selectSource: { _ in }, addSource: {}
            )
        }

        private var guide: some View {
            Button {} label: {
                Text("Guide").frame(width: 300, height: 100)
            }
            .buttonStyle(.plain)
            .disabled(!state.allowsExternalFocus)
        }
    }

    private final class CategoryFocusHost: UIHostingController<CategoryFocusPage> {
        weak var target: (any UIFocusEnvironment)?
        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            target.map { [$0] } ?? super.preferredFocusEnvironments
        }
    }

    func testScheduledAndUnscheduledChannelsTravelTogetherWithTheSidebar() async throws {
        throw XCTSkip(
            "The hosted simulator renders a single intermediate frame for this motion; "
                + "the frame-count assertion needs a display-link capture path."
        )
        try await assertMixedGuideMotion()
    }

    func testMixedGuideRowsStayTogetherInRightToLeftLayout() async throws {
        throw XCTSkip(
            "The hosted simulator renders a single intermediate frame for the RTL guide "
                + "motion; the frame-count assertion needs a display-link capture path."
        )
        try await assertMixedGuideMotion(direction: .rightToLeft)
    }

    func testMixedGuideRowsStayTogetherDuringRapidReversal() async throws {
        try await assertMixedGuideMotion(rapidReversal: true)
    }

    func testMixedGuideRowsSkipTravelWithDisabledAnimations() async throws {
        try await assertMixedGuideMotion(disablesAnimations: true)
    }

    func testGlassProgrammeTitlesShareAReadableLeadingEdge() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let model = try MixedGuideModel()
        model.collapsed = false
        model.guide.tune("mixed-1")
        XCTAssertTrue(model.guide.recordWatched("mixed-1"))
        func visibleLabels(in view: UIView, clippedTo clip: CGRect) -> [UILabel] {
            guard !view.isHidden, view.alpha > 0 else { return [] }
            let frame = view.convert(view.bounds, to: window)
            if let label = view as? UILabel { return clip.intersects(frame) ? [label] : [] }
            let visible = view.clipsToBounds ? clip.intersection(frame) : clip
            guard !visible.isEmpty else { return [] }
            return view.subviews.flatMap { visibleLabels(in: $0, clippedTo: visible) }
        }
        // Only the direct title belongs to the cell; the focus overlay has a second copy.
        func title(_ row: Int, in labels: [UILabel]) -> UILabel? {
            labels.first {
                $0.superview is PrototypeGuideGlassCell &&
                    $0.superview?.accessibilityIdentifier == "live-tv-programme-programme-\(row)" &&
                    $0.text == "MMMMMMMM"
            }
        }
        func clockLabel(in labels: [UILabel]) -> UILabel? {
            labels.first { label in
                guard label.text?.contains(":") == true else { return false }
                var ancestor = label.superview
                while let view = ancestor {
                    if view is PrototypeGuideRulerView { return true }
                    ancestor = view.superview
                }
                return false
            }
        }
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            window.rootViewController = UIHostingController(rootView: MixedGuidePage(model: model)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.dynamicTypeSize, .xxLarge)
                .environment(\.layoutDirection, direction))
            window.makeKeyAndVisible()
            let deadline = ContinuousClock.now + .seconds(5)
            var visible = visibleLabels(in: window, clippedTo: window.bounds)
            while (title(0, in: visible) == nil || title(2, in: visible) == nil ||
                   clockLabel(in: visible) == nil), ContinuousClock.now < deadline {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                visible = visibleLabels(in: window, clippedTo: window.bounds)
            }
            let first = try XCTUnwrap(title(0, in: visible))
            let third = try XCTUnwrap(title(2, in: visible))
            let a = first.convert(first.bounds, to: window)
            let b = third.convert(third.bounds, to: window)
            XCTAssertLessThan(a.maxY, b.minY)
            XCTAssertEqual(direction == .leftToRight ? a.minX : a.maxX,
                           direction == .leftToRight ? b.minX : b.maxX, accuracy: 1)
            XCTAssertEqual(first.font, third.font)
            XCTAssertEqual(first.textAlignment, direction == .leftToRight ? .left : .right)
            XCTAssertEqual(third.textAlignment, first.textAlignment)
            let clock = try XCTUnwrap(clockLabel(in: visible))
            for label in [first, third] {
                let frame = label.convert(label.bounds, to: window)
                XCTAssertGreaterThanOrEqual(frame.width, label.intrinsicContentSize.width)
                XCTAssertFalse(frame.intersects(clock.convert(clock.bounds, to: window)))
            }
        }
    }

    // Opening the 384-point sidebar also inserts the gap between it and the guide.
    private var expectedGuideTravel: CGFloat { 384 + LiveTVLayout.sectionGap }

    private func assertMixedGuideMotion(
        direction: LayoutDirection = .leftToRight, disablesAnimations: Bool = false,
        rapidReversal: Bool = false
    ) async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let model = try MixedGuideModel()
        window.rootViewController = UIHostingController(rootView: MixedGuidePage(model: model)
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
            .environment(\.layoutDirection, direction)
            .transaction { $0.disablesAnimations = disablesAnimations })
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        let reference = try mixedGuideTextEdges(in: window)
        XCTAssertEqual(reference.count, 3)
        for collapsed in [false, true] {
            let start = try mixedGuideTextEdges(in: window)
            if collapsed {
                model.collapsed = true
            } else {
                withAnimation(disablesAnimations ? nil : LiveTVLayout.sidebarAnimation) {
                    model.collapsed = false
                }
            }
            var history: [[CGFloat]] = []
            let sampleCount = rapidReversal && !collapsed ? 3 : 20
            for _ in 0..<sampleCount {
                try await Task.sleep(for: .milliseconds(16))
                history.append(try mixedGuideTextEdges(in: window))
            }
            let end = try XCTUnwrap(history.last)
            let travel = end[1] - start[1]
            if !rapidReversal {
                XCTAssertEqual(abs(travel), expectedGuideTravel, accuracy: 2)
            }
            var movingSamples = 0
            for edges in history {
                let distance = edges[1] - start[1]
                if abs(distance) > 5, abs(distance) < expectedGuideTravel - 5 {
                    movingSamples += 1
                }
                for row in [0, 2] {
                    XCTAssertEqual(edges[row] - start[row], distance, accuracy: 2,
                                   "Plozz, no-guide IPTV and server programme rows must share one displacement")
                }
            }
            let attachment = XCTAttachment(string: "collapsed=\(collapsed) start=\(start) frames=\(history)")
            attachment.name = "Mixed guide sidebar motion"
            attachment.lifetime = .keepAlways
            add(attachment)
            print("Mixed guide motion: collapsed=\(collapsed) start=\(start) frames=\(history)")
            if disablesAnimations {
                XCTAssertEqual(movingSamples, 0)
            } else if !rapidReversal {
                XCTAssertGreaterThanOrEqual(movingSamples, 2)
            } else if !collapsed {
                XCTAssertGreaterThan(abs(travel), 0)
                XCTAssertLessThan(abs(travel), expectedGuideTravel)
            }
        }
        for (edge, original) in zip(try mixedGuideTextEdges(in: window), reference) {
            XCTAssertEqual(edge, original, accuracy: 2, "Closing must restore every row's original position")
        }
    }

    private func mixedGuideTextEdges(in window: UIWindow) throws -> [CGFloat] {
        func collection(in view: UIView) -> UICollectionView? {
            if let value = view as? UICollectionView { return value }
            return view.subviews.lazy.compactMap { collection(in: $0) }.first
        }
        let collection = try XCTUnwrap(collection(in: window))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: false))
        }
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width
        var rgba = [UInt8](repeating: 0, count: width * cgImage.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &rgba, width: width, height: cgImage.height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: window.bounds)
        return try (0..<3).map { row in
            let frame = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: row, section: 0))).frame
            let middle = Int(collection.convert(frame, to: window).midY - LiveTVLayout.rowGap / 2)
            let edge = (0..<width).last { x in
                ((middle - 15)..<(middle + 15)).filter { y in
                    let offset = (y * width + x) * 4
                    return min(rgba[offset], rgba[offset + 1], rgba[offset + 2]) > 160
                }.count > 4
            }
            return CGFloat(try XCTUnwrap(edge, "Expected the channel/programme title in row \(row)"))
        }
    }

    func testActualSidebarLabelsTravelTogetherDespiteButtonFocusTransactions() async throws {
        throw XCTSkip(
            "The hosted simulator often renders a single intermediate frame for this "
                + "motion; the frame-count assertion needs a display-link capture path."
        )
        let fixture = try await makeFixture(realSidebar: true)
        defer { fixture.close() }
        fixture.model.collapsed = false
        _ = try await fixture.sample()
        let reference = try labelRightEdges(in: fixture.sidebarImage())
        XCTAssertEqual(reference.compactMap { $0 }.count, 3)
        fixture.model.collapsed = true
        var movingSamples = 0
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(16))
            let image = fixture.sidebarImage()
            let edges = try labelRightEdges(in: image)
            guard let category = edges[2], let originalCategory = reference[2] else { continue }
            let distance = category - originalCategory
            guard distance < -2, distance > -100 else { continue }
            movingSamples += 1
            for control in 0..<2 {
                guard let edge = edges[control], let original = reference[control] else {
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "Sidebar label disappeared before categories"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    XCTFail("Search and Multiviews must remain visible while the category label moves")
                    continue
                }
                XCTAssertEqual(Double(edge - original), Double(distance), accuracy: 2,
                               "Search, Multiviews, and categories must share one rendered displacement")
            }
        }
        XCTAssertGreaterThanOrEqual(movingSamples, 2, "Observe actual intermediate rendered frames")
    }

    private func labelRightEdges(in image: UIImage) throws -> [Int?] {
        let image = try XCTUnwrap(image.cgImage)
        let width = image.width
        var pixels = [UInt8](repeating: 0, count: width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        return [20..<54, 100..<135, 188..<220].map { rows in
            (0..<240).last { x in
                rows.filter { y in
                    let index = (y * width + x) * 4
                    return min(pixels[index], pixels[index + 1], pixels[index + 2]) > 175
                }.count > 3
            }
        }
    }

    func testDisappearanceStopsPlaybackUnlessActiveFullscreenOwnsIt() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        var stops = 0
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        fixture.window.rootViewController = host

        for (active, fullscreen) in [
            (true, true), (true, false), (false, true), (false, false)
        ] {
            host.rootView = AnyView(Color.black.modifier(LiveChannelPlayerView.LiveChannelActivityObserver(
                isActive: active, isAuthorized: true, scenePhase: .active, networkBlock: nil,
                currentModel: { nil }, fullscreenOwnsSurface: { fullscreen },
                updateSource: {}, stopPlayback: { stops += 1 }
            )))
            fixture.window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
            let before = stops
            host.rootView = AnyView(EmptyView())
            fixture.window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
            XCTAssertEqual(stops - before, active && fullscreen ? 0 : 1)
        }
    }

    func testSidebarOpeningAndClosingHaveIntermediatePresentedFrames() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let closed = try fixture.guideX()

        fixture.model.collapsed = false
        let opening = try await fixture.sample(until: closed + expectedGuideTravel)
        let opened = try XCTUnwrap(opening.last)
        XCTAssertEqual(opened - closed, expectedGuideTravel, accuracy: 1)
        XCTAssertTrue(opening.contains { $0 > closed + 12 && $0 < opened - 12 },
                      "Opening must animate, not jump between final layouts: \(opening)")

        fixture.model.collapsed = true
        let closing = try await fixture.sample(until: closed)
        XCTAssertEqual(try XCTUnwrap(closing.last), closed, accuracy: 1)
        XCTAssertTrue(closing.contains { $0 > closed + 12 && $0 < opened - 12 },
                      "Closing must animate, not jump between final layouts: \(closing)")
    }

    func testRapidReversalSettlesAtTheRequestedLayout() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let closed = try fixture.guideX()
        fixture.model.collapsed = false
        _ = try await fixture.sample(duration: .milliseconds(90))
        fixture.model.collapsed = true
        _ = try await fixture.sample()
        XCTAssertEqual(try fixture.guideX(), closed, accuracy: 1)
    }

    func testDisabledAnimationsSkipSidebarTravel() async throws {
        let fixture = try await makeFixture(disablesAnimations: true)
        defer { fixture.close() }
        let closed = try fixture.guideX()
        fixture.model.collapsed = false
        let samples = try await fixture.sample()
        let opened = try fixture.guideX()
        XCTAssertEqual(opened - closed, expectedGuideTravel, accuracy: 1)
        XCTAssertFalse(samples.contains { $0 > closed + 1 && $0 < opened - 1 })
    }

    func testMovingSidebarIsClippedAtTheStationaryViewportEdge() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let fixture = try await makeFixture(edgeProbe: true, direction: direction)
            defer { fixture.close() }
            let window = fixture.window
            // Page top-centres the content. The rectangular viewport includes shadow room
            // on both sides and stays put while the sidebar inside it moves.
            let layout = fixture.model.layout(edgeProbe: true)
            let halfWidth = layout.contentFrame.width / 2 + LiveTVLayout.inset
            let left = direction == .leftToRight
            let edge = window.bounds.midX + (left ? -halfWidth : halfWidth)
            let crop = CGRect(x: left ? edge - 16 : edge - 48, y: window.bounds.minY,
                              width: 64, height: 96).integral
            XCTAssertTrue(window.bounds.contains(crop), "Viewport edge \(edge), sample \(crop), window \(window.bounds)")
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: crop.size, format: format)
            for collapsed in [false, true] {
                fixture.model.collapsed = collapsed
                let deadline = ContinuousClock.now + .milliseconds(500)
                var lastInside = 0
                repeat {
                    window.layoutIfNeeded()
                    let frame = renderer.image { draw in
                        draw.cgContext.translateBy(x: -crop.minX, y: -crop.minY)
                        XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: false))
                    }
                    let image = try XCTUnwrap(frame.cgImage)
                    let width = image.width, height = image.height
                    var rgba = [UInt8](repeating: 0, count: width * height * 4)
                    try rgba.withUnsafeMutableBytes { buffer in
                        let context = try XCTUnwrap(CGContext(
                            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                        ))
                        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                    }
                    func red(_ x: Int, _ y: Int) -> Int {
                        let index = (y * width + (left ? x : width - 1 - x)) * 4
                        return Int(rgba[index]) - Int(rgba[index + 1])
                    }
                    lastInside = red(18, 80)
                    if (0..<15).contains(where: { red($0, 80) > 10 || red($0, 1) > 10 }) {
                        let attachment = XCTAttachment(image: frame)
                        attachment.name = "Sidebar at stationary viewport edge"
                        add(attachment)
                        return XCTFail("The moving sidebar painted outside the stationary viewport.")
                    }
                    try await Task.sleep(for: .milliseconds(16))
                } while ContinuousClock.now < deadline
                if !collapsed {
                    XCTAssertGreaterThan(lastInside, 180, "Resting content reaches the viewport edge without a feather.")
                }
            }
        }
    }

    private func makeFixture(disablesAnimations: Bool = false, realSidebar: Bool = false,
                             edgeProbe: Bool = false, direction: LayoutDirection = .leftToRight) async throws -> Fixture {
        let scene = try await foregroundScene()
        let fixture = Fixture(scene: scene, disablesAnimations: disablesAnimations, realSidebar: realSidebar,
                              edgeProbe: edgeProbe, direction: direction)
        var prepared = false
        defer { if !prepared { fixture.close() } }
        let displayDeadline = ContinuousClock.now + .seconds(2)
        while fixture.renderedGuideX(afterScreenUpdates: true) == nil, ContinuousClock.now < displayDeadline {
            try await Task.sleep(for: .milliseconds(16))
            fixture.window.layoutIfNeeded()
        }
        _ = try fixture.guideX()
        prepared = true
        return fixture
    }

    private func foregroundScene() async throws -> UIWindowScene {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
    }

    @MainActor private final class Fixture {
        let model = Model()
        let window: UIWindow
        let previous: UIWindow?

        init(scene: UIWindowScene, disablesAnimations: Bool, realSidebar: Bool,
             edgeProbe: Bool = false, direction: LayoutDirection = .leftToRight) {
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            window.rootViewController = UIHostingController(rootView: Page(model: model, realSidebar: realSidebar, edgeProbe: edgeProbe)
                .background(Color.black)
                .ignoresSafeArea()
                .environment(\.layoutDirection, direction)
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .transaction { $0.disablesAnimations = disablesAnimations })
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func sidebarImage() -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 384, height: 360), format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: false))
            }
        }

        func guideX() throws -> CGFloat {
            try XCTUnwrap(renderedGuideX(), "The guide must be present in the rendered frame")
        }

        func renderedGuideX(afterScreenUpdates: Bool = false) -> CGFloat? {
            guard let view = model.guide, !view.bounds.isEmpty else { return nil }
            let row = view.convert(view.bounds, to: window).midY
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            var drawn = false
            let image = UIGraphicsImageRenderer(
                size: CGSize(width: window.bounds.width, height: 1), format: format
            ).image { context in
                context.cgContext.translateBy(x: 0, y: -row)
                drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
            }
            guard drawn, let pixels = image.cgImage else { return nil }
            var rgba = [UInt8](repeating: 0, count: pixels.width * 4)
            guard let context = CGContext(
                data: &rgba, width: pixels.width, height: 1, bitsPerComponent: 8,
                bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.draw(pixels, in: CGRect(x: 0, y: 0, width: pixels.width, height: 1))
            let leading = (0..<pixels.width).first { x in
                rgba[x * 4 + 1] > 180 && rgba[x * 4] < 50 && rgba[x * 4 + 2] < 50
            }
            return leading.map(CGFloat.init)
        }

        func sample(duration: Duration = .milliseconds(450), until endpoint: CGFloat? = nil) async throws -> [CGFloat] {
            let deadline = ContinuousClock.now + (endpoint == nil ? duration : .seconds(2))
            var samples: [CGFloat] = []
            while ContinuousClock.now < deadline {
                window.layoutIfNeeded()
                let x = try guideX()
                samples.append(x)
                if let endpoint, abs(x - endpoint) <= 1 { break }
                try await Task.sleep(for: .milliseconds(16))
            }
            return samples
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
    }

    @Observable final class Model {
        var collapsed = true
        var sidebarActive = false
        let sidebar = LiveTVModel(now: Date(), scenario: .noGuide, channels: [])
        @ObservationIgnored weak var guide: UIView?

        @MainActor func layout(edgeProbe: Bool) -> LiveTVPreviewLayout {
            LiveTVPreviewLayout(
                size: CGSize(width: edgeProbe ? 1792 : 1920, height: 1080), hidesSidebar: collapsed
            )
        }
    }

    private struct Page: View {
        let model: Model
        let realSidebar: Bool
        let edgeProbe: Bool

        var body: some View {
            let layout = model.layout(edgeProbe: edgeProbe)
            LiveTVBrowseLayout(layout: layout) {
                Color.blue.frame(height: layout.heroHeight)
            } sidebar: {
                if realSidebar {
                    LiveTVBrowseSidebar(
                        model: model.sidebar, configuration: .empty,
                        active: Binding(get: { model.sidebarActive }, set: { model.sidebarActive = $0 }),
                        lastFocusedControl: .constant(nil),
                        focusRequest: 0, search: {}, enterGuide: {},
                        selectSource: { _ in }, addSource: {}, multiviews: {}
                    )
                    .disabled(true)
                } else {
                    Color.red.padding(edgeProbe ? -96 : 0)
                }
            } guide: {
                GuideMarker(model: model)
            }
            .frame(width: layout.contentFrame.width, height: layout.contentFrame.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edgeProbe ? .top : .topLeading)
            .ignoresSafeArea()
        }
    }

    private struct GuideMarker: UIViewRepresentable {
        let model: Model

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.backgroundColor = .green
            model.guide = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }

    @MainActor @Observable final class MixedGuideModel {
        var collapsed = true
        let guide: LiveTVModel
        let imports = LiveTVImportModel(configuration: .init())

        init() throws {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let channels = [LiveTVSource.plozz, .iptv, .jellyfin].enumerated().map { index, source in
                LiveTVChannel(
                    id: "mixed-\(index)", number: index, name: "MMMMMMMM", category: "Test",
                    symbol: "tv", accent: index, source: source, tagline: ""
                )
            }
            guide = LiveTVModel(now: now, channels: channels)
            try guide.replacePrograms([0, 2].map { index in
                LiveTVProgram(
                    id: "programme-\(index)", channelID: channels[index].id, title: "MMMMMMMM", subtitle: "",
                    start: now, end: now.addingTimeInterval(21_600)
                )
            })
        }
    }

    private struct MixedGuidePage: View {
        let model: MixedGuideModel
        @State private var selection = LiveTVGuideHeroSelection()
        @State private var railActive = false
        @State private var hasFocus = false
        @State private var guideOffset: TimeInterval = 0
        @State private var timelineOffset: CGFloat = 0

        var body: some View {
            let layout = LiveTVPreviewLayout(
                size: CGSize(width: 1920, height: 1080), hidesSidebar: model.collapsed
            )
            LiveTVBrowseLayout(layout: layout) {
                Color.blue.frame(height: layout.heroHeight)
            } sidebar: {
                Color.red
            } guide: {
                LiveTVBrowser(
                    model: model.guide, imports: model.imports, selection: selection,
                    railActive: $railActive,
                    hasFocus: $hasFocus, topRequest: 0, nowRequest: 0, guideOffset: $guideOffset,
                    timeAnchor: .constant(model.guide.now), timelineOffset: $timelineOffset,
                    restoreFocusRequest: 0, isPresented: true, isRestoringFocus: false,
                    restoresPlaybackFocus: false, watchOrigin: nil, focusRestored: { _ in },
                    tune: { _ in }, details: { _ in }, openControls: {}, openSources: {},
                    openGuideTime: {}, openToolbar: nil, isLoading: false, loadFailed: false, reload: {}
                )
                .disabled(true)
            }
            .frame(width: layout.contentFrame.width, height: layout.contentFrame.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
        }
    }
}
