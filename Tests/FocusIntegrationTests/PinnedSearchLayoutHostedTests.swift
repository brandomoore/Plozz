@testable import AppShell
import CoreModels
@testable import CoreUI
import FeatureSearch
import Observation
import SwiftUI
import UIKit
import XCTest

@MainActor
final class PinnedSearchLayoutHostedTests: XCTestCase {
    func testDictationBeforeMountIsOneShotAndDoesNotCrossProfiles() throws {
        let inbox = TVSearchIntentInbox()
        inbox.submit("first title")
        let first = try XCTUnwrap(inbox.pending?.id)
        inbox.submit("  replacement  ")
        inbox.submit(" \n ")
        let latest = try XCTUnwrap(inbox.pending?.id)
        XCTAssertNil(inbox.take(id: first, for: "viewer"))
        XCTAssertEqual(inbox.take(id: latest, for: "viewer"), "replacement")
        XCTAssertNil(inbox.take(id: latest, for: "viewer"))
        inbox.submit("private title")
        let previousViewer = try XCTUnwrap(inbox.pending?.id)
        XCTAssertNil(inbox.take(id: previousViewer, for: "another viewer"))
        XCTAssertNil(inbox.pending)
    }

    func testSubmittedTermUsesRetainedSearchFieldAndResetsThePreviousScope() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let bar = try XCTUnwrap(searchBar(in: fixture.window))
        try await waitFor { (bar.scopeButtonTitles?.count ?? 0) >= 2 }
        bar.selectedScopeButtonIndex = 1
        bar.delegate?.searchBar?(bar, selectedScopeButtonIndexDidChange: 1)
        fixture.model.path.append(1)
        try await waitFor { fixture.model.detailView?.window === fixture.window }
        fixture.model.submittedTerm = "A different title"
        XCTAssertEqual(fixture.model.search.query, "Movie")
        fixture.model.path.removeLast()
        try await waitFor {
            fixture.model.submittedTerm == nil && self.searchBar(in: fixture.window)?.text == "A different title"
        }

        XCTAssertEqual(fixture.model.search.query, "A different title")
        try await waitFor { self.searchBar(in: fixture.window)?.selectedScopeButtonIndex == 0 }
    }

    func testCastScopeFiltersTitleCardsWithoutReplacingSearchField() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let bar = try XCTUnwrap(searchBar(in: fixture.window))
        fixture.model.search.query = "Alex Rivera"
        try await waitFor { bar.scopeButtonTitles?.contains("Cast & Crew") == true }
        func hasMovie(in view: UIView) -> Bool {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if let card = view as? NativePosterButton, card.accessibilityLabel == "Movie" {
                let frame = card.convert(card.bounds, to: fixture.window)
                return card.canBecomeFocused && fixture.window.bounds.intersects(frame)
            }

            return view.subviews.contains { hasMovie(in: $0) }
        }
        try await waitFor { hasMovie(in: fixture.window) }
        let index = try XCTUnwrap(bar.scopeButtonTitles?.firstIndex(of: "Cast & Crew"))
        bar.selectedScopeButtonIndex = index
        bar.delegate?.searchBar?(bar, selectedScopeButtonIndexDidChange: index)
        try await waitFor { !hasMovie(in: fixture.window) }
        XCTAssertEqual(bar.text, "Alex Rivera")
        XCTAssertIdentical(searchBar(in: fixture.window), bar)
    }

    func testStudioSearchOpensFocusableMovieDirectlyFromTopResults() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        fixture.model.search.query = "Pixar"
        func movieCard(_ view: UIView) -> NativePosterButton? {
            if let card = view as? NativePosterButton, card.accessibilityLabel == "Up",
               card.canBecomeFocused, fixture.window.bounds.intersects(card.convert(card.bounds, to: fixture.window)) { return card }
            for child in view.subviews {
                if let card = movieCard(child) { return card }
            }
            return nil
        }
        try await waitFor { movieCard(fixture.window) != nil }
        let bar = try XCTUnwrap(searchBar(in: fixture.window))
        XCTAssertEqual(bar.selectedScopeButtonIndex, 0)
        XCTAssertFalse(bar.scopeButtonTitles?.contains("Studios") == true)
        try XCTUnwrap(movieCard(fixture.window)).sendActions(for: .primaryActionTriggered)
        try await waitFor { fixture.model.detailView?.window === fixture.window }
        fixture.model.path.removeLast()
        try await waitFor { self.searchBar(in: fixture.window)?.text == "Pixar" }
    }

    func testSearchHeaderDoesNotMoveTheNavigationContainerWhenChromeHides() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let navigation = try XCTUnwrap(navigationController(in: fixture.host))
        let initial = navigation.view.convert(navigation.view.bounds, to: fixture.window)
        let search = try XCTUnwrap(searchBar(in: fixture.window))
        let searchFrame = search.convert(search.bounds, to: fixture.window)

        fixture.model.chrome.setStackDepth(1)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(navigation.view.convert(navigation.view.bounds, to: fixture.window), initial)
        XCTAssertEqual(search.convert(search.bounds, to: fixture.window), searchFrame)

        fixture.model.chrome.setStackDepth(0)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(navigation.view.convert(navigation.view.bounds, to: fixture.window), initial)
        XCTAssertEqual(search.convert(search.bounds, to: fixture.window), searchFrame)
    }

    func testSearchPushAndPopKeepAStationaryFullScreenContainer() async throws {
        let fixture = try await makeFixture()
        defer { fixture.close() }
        let navigation = try XCTUnwrap(navigationController(in: fixture.host))
        let search = try XCTUnwrap(searchBar(in: fixture.window))
        let initialSearch = search.convert(search.bounds, to: fixture.window)
        let initialContainer = navigation.view.convert(navigation.view.bounds, to: fixture.window)
        XCTAssertEqual(initialContainer, fixture.window.bounds)
        XCTAssertEqual(initialSearch.minY, 60 + NavigationRailMetrics.searchHeaderHeight, accuracy: 0.5)

        for _ in 0..<2 {
            withAnimation { fixture.model.path.append(1) }
            try await sampleContainer(navigation.view, in: fixture.window, expected: initialContainer)
            let detail = try XCTUnwrap(fixture.model.detailView)
            XCTAssertEqual(detail.convert(detail.bounds, to: fixture.window), fixture.window.bounds)
            withAnimation { fixture.model.path.removeLast() }
            try await sampleContainer(navigation.view, in: fixture.window, expected: initialContainer)
            let returned = try XCTUnwrap(searchBar(in: fixture.window))
            XCTAssertEqual(returned.convert(returned.bounds, to: fixture.window), initialSearch)
        }
    }

    func testSearchRootDoesNotReservePinnedHeaderOutsidePinnedShell() async throws {
        let fixture = try await makeFixture(isPinned: false)
        defer { fixture.close() }
        let navigation = try XCTUnwrap(navigationController(in: fixture.host))
        let search = try XCTUnwrap(searchBar(in: fixture.window))
        XCTAssertEqual(navigation.view.convert(navigation.view.bounds, to: fixture.window), fixture.window.bounds)
        XCTAssertEqual(search.convert(search.bounds, to: fixture.window).minY, 60, accuracy: 0.5)
    }

    func testNativeSearchRemainsAboveDiscoverWhenTypingAndClearing() async throws {
        let fixture = try await makeFixture(hasBrowse: true)
        defer { fixture.close() }
        let browse = try XCTUnwrap(fixture.model.browseView)
        XCTAssertTrue(browse.isUserInteractionEnabled)
        try await waitFor { self.searchBar(in: fixture.window)?.bounds.isEmpty == false }
        let bar = try XCTUnwrap(searchBar(in: fixture.window))
        let barFrame = bar.convert(bar.bounds, to: fixture.window)
        let browseFrame = browse.convert(browse.bounds, to: fixture.window)
        XCTAssertGreaterThan(browseFrame.height, 0)
        XCTAssertGreaterThanOrEqual(browseFrame.minY, barFrame.maxY - 1)
        XCTAssertLessThan(browseFrame.minY, fixture.window.bounds.maxY)
        XCTAssertFalse(bar.showsScopeBar)

        fixture.model.search.query = "Movie"
        try await waitFor {
            !browse.isUserInteractionEnabled && self.searchBar(in: fixture.window) != nil
                && fixture.model.search.state.value != nil
        }
        let sections = try XCTUnwrap(fixture.model.search.state.value)
        XCTAssertEqual(SearchSection.results(in: sections, scope: .topResults).map(\.id), ["movie"])
        XCTAssertTrue(SearchSection.scopes(in: sections).contains(.movies))
        try await waitFor { self.searchBar(in: fixture.window)?.showsScopeBar == true }
        XCTAssertEqual(searchBar(in: fixture.window)?.scopeButtonTitles?.count, sections.count)
        XCTAssertIdentical(searchBar(in: fixture.window), bar)

        fixture.model.search.query = ""
        try await waitFor { browse.isUserInteractionEnabled && !bar.showsScopeBar }
        XCTAssertIdentical(searchBar(in: fixture.window), bar)
        XCTAssertIdentical(fixture.model.browseView, browse)
        XCTAssertIdentical(browse.window, fixture.window)
    }

    private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func sampleContainer(_ view: UIView, in window: UIWindow, expected: CGRect) async throws {
        let deadline = ContinuousClock.now + .milliseconds(700)
        var frames: [CGRect] = []
        while ContinuousClock.now < deadline {
            let layer = view.layer.presentation() ?? view.layer
            let windowLayer = window.layer.presentation() ?? window.layer
            frames.append(layer.convert(layer.bounds, to: windowLayer))
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertFalse(frames.isEmpty)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.minY).min()), expected.minY, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.minY).max()), expected.minY, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.height).min()), expected.height, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames.map(\.height).max()), expected.height, accuracy: 0.5)
    }

    private func navigationController(in controller: UIViewController) -> UINavigationController? {
        if let navigation = controller as? UINavigationController { return navigation }
        return controller.children.lazy.compactMap { self.navigationController(in: $0) }.first
    }

    private func searchBar(in view: UIView) -> UISearchBar? {
        if let search = view as? UISearchBar { return search }
        return view.subviews.lazy.compactMap { self.searchBar(in: $0) }.first
    }

    private func makeFixture(isPinned: Bool = true, hasBrowse: Bool = false) async throws -> Fixture {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let fixture = Fixture(scene: scene, isPinned: isPinned, hasBrowse: hasBrowse)
        do {
            if hasBrowse {
                try await waitFor { fixture.model.browseView?.window === fixture.window }
                return fixture
            }
            let layoutDeadline = ContinuousClock.now + .seconds(5)
            while (searchBar(in: fixture.window)?.bounds.isEmpty != false
                   || fixture.model.search.state.value == nil),
                  ContinuousClock.now < layoutDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let sections = try XCTUnwrap(fixture.model.search.state.value)
            XCTAssertEqual(SearchSection.results(in: sections, scope: .topResults).map(\.id), ["movie"])
            try await Task.sleep(for: .milliseconds(250))
            return fixture
        } catch {
            fixture.close()
            throw error
        }
    }

    @MainActor private final class Fixture {
        let model = Model()
        let window: UIWindow
        let previous: UIWindow?
        let host: UIHostingController<SearchRoot>

        init(scene: UIWindowScene, isPinned: Bool, hasBrowse: Bool) {
            if hasBrowse { model.search.query = "" }
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            host = UIHostingController(rootView: SearchRoot(model: model, isPinned: isPinned, hasBrowse: hasBrowse))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
    }

    @MainActor @Observable
    final class Model {
        let profile = Profile(name: "Viewer")
        let chrome = NavigationChromeModel()
        var selection = NavigationRailDestination.search
        var path = NavigationPath()
        var submittedTerm: String?
        let search = SearchViewModel(
            accounts: [.init(account: .init(id: "fixture", from: SearchStudioFixture().session), provider: SearchStudioFixture())],
            debounceMilliseconds: 0,
            seerSearch: { query in
                let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
                guard query == "Alex Rivera" else { return .init(items: [movie]) }
                let person = MediaPerson(id: "tmdb:person:42", name: "Alex Rivera")
                return .init(items: [movie], people: [person], knownForIDs: [movie.id],
                             knownForByPerson: [person.id: [movie.id]])
            }
        )
        var selectedPerson: SearchPerson?
        @ObservationIgnored weak var detailView: UIView?
        @ObservationIgnored weak var browseView: UIView?

        init() { search.query = "Movie" }
    }

    private struct SearchRoot: View {
        @Bindable var model: Model
        let isPinned: Bool
        let hasBrowse: Bool

        var body: some View {
            if isPinned {
                NavigationRailShell(
                    profile: model.profile, entries: [],
                    destinations: [.home, .search, .settings],
                    selection: $model.selection, onOpenProfileSwitcher: {},
                    chrome: model.chrome, content: stack, contentDestination: .search
                )
            } else {
                stack.ignoresSafeArea()
            }
        }

        private var stack: some View {
            NavigationStack(path: $model.path) {
                SearchView(viewModel: model.search, isActive: model.path.isEmpty, hasBrowse: hasBrowse,
                           submittedTerm: $model.submittedTerm, onSelectPerson: { hit in
                               model.selectedPerson = hit
                               model.path.append(1)
                           }) { active in
                    BrowseProbe(model: model, active: active)
                } onSelect: { _ in model.path.append(1) }
                    .modifier(NavigationRailSearchRootInset())
                    .navigationDestination(for: Int.self) { _ in
                        DetailProbe(model: model)
                            .ignoresSafeArea()
                            .toolbar(.hidden, for: .navigationBar)
                    }
            }
            .reportsNavigationDepth(model.path.count, to: isPinned ? model.chrome : nil)
        }
    }

    private struct BrowseProbe: UIViewRepresentable {
        let model: Model
        let active: Bool

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            model.browseView = view
            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) { uiView.isUserInteractionEnabled = active }
    }

    private struct DetailProbe: UIViewRepresentable {
        let model: Model

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.backgroundColor = .blue
            model.detailView = view
            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) {}
    }
}
