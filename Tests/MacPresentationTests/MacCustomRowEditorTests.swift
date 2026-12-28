import AppKit
@testable import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
extension XCTestCase {
    func homeEditorSession(defaults: UserDefaults) async throws -> MacSession {
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("/DisplayPreferences/") { return .json(#"{"CustomPrefs":{"homesection5":"none"}}"#) }
            if request.target.contains("/Items/Latest") { return .json("[]") }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "films", name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        return session
    }

    func mountHomeEditor(_ session: MacSession, in window: NSWindow, reduced: Bool = true) throws -> NSView {
        let library = try XCTUnwrap(session.library)
        library.hero.settings.isEnabled = false
        library.loaded = true
        library.editHomeRequested = true
        let host = NSHostingView(rootView: MacHome(library: library, openDetails: { _ in XCTFail("Opened Details") },
                                                 openLibrary: { _ in XCTFail("Opened library") })
            .background { MacPageBackground() }.environment(session).macAppearance(session.appearance)
            .environment(\.accessibilityEnabled, true)
            .environment(\.locale, Locale(identifier: "en_US")).environment(\.macTransparencyPreference, .off)
            .environment(\._accessibilityReduceMotion, reduced))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        return host
    }

    func chooseHomeOption(_ name: String, in host: NSView, inspect: @escaping @MainActor (NSMenu) -> Void = { _ in }) async throws {
        let add = try await renderedPoint("Add row", in: host, wordOnly: true)
        let done = try await renderedPoint("Done", in: host, wordOnly: true)
        try await choose(name, inspect: inspect) {
            try queueClick(XCTUnwrap(host.window), at: .init(x: (add.x + done.x) / 2, y: done.y))
        }
    }

    func chooseRowOption(_ name: String, row: HomeRowID, in host: NSView) async throws {
        let grip = try XCTUnwrap(reorderGrip(row, in: host))
        let frame = grip.convert(grip.bounds, to: nil)
        try await choose(name) {
            try queueClick(XCTUnwrap(host.window), at: .init(x: frame.midX + 34, y: frame.midY))
        }
    }

    func undoHomeRemoval(in window: NSWindow) throws {
        let undo = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
        XCTAssertTrue(window.performKeyEquivalent(with: undo))
    }
}

@MainActor
final class MacCustomRowEditorTests: XCTestCase {
    func testDraftSavesOrderedSourcesAndQueryOnlyToItsProfileAndRejectsStaleEdits() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        var draft = MacCustomRowDraft(library: library, section: nil)
        XCTAssertFalse(draft.canSave)
        draft.section.sources = [.init(home: .upcoming), .init(home: .upcoming)]
        XCTAssertFalse(draft.canSave)
        XCTAssertThrowsError(try draft.save())
        draft.section.name = "  Weekend  "
        draft.section.sources = [.init(home: .recentlyAdded), .init(home: .continueWatching)]
        draft.section.cardStyle = .landscape
        draft.section.titleLogo = .on
        draft.section.query = .init(sort: .init(field: .runtime, direction: .ascending), media: .movies,
                                    filters: .init(filter: .unwatched))
        XCTAssertTrue(library.home.visibility.collectionSections.isEmpty)
        try draft.save()
        var expected = draft.section
        expected.name = "Weekend"
        XCTAssertEqual(MacViewer(profileID: library.profileID, defaults: defaults).home.visibility.collectionSections, [expected])
        XCTAssertTrue(MacViewer(profileID: "other", defaults: defaults).home.visibility.collectionSections.isEmpty)

        var edit = MacCustomRowDraft(library: library, section: expected)
        var stale = edit
        edit.section.sources.reverse()
        edit.section.name = "  "
        try edit.save()
        stale.section.sources.removeFirst()
        XCTAssertThrowsError(try stale.save()) { XCTAssertEqual($0 as? AppError, .conflict) }
        let saved = try XCTUnwrap(library.home.visibility.collectionSections.first)
        XCTAssertEqual(saved.id, expected.id)
        XCTAssertEqual(saved.sources, Array(expected.sources.reversed()))
        XCTAssertNotNil(saved.localizedTitle)
        XCTAssertEqual(saved.query, expected.query)
        XCTAssertEqual(library.home.visibility.collectionSections.count, 1)
    }

    func testEmptyHomeCanRestoreARowAndEditTheHeroWithoutOpeningDetails() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.hero.settings.sources = [.continueWatching]
        library.continuing = [MediaItem(id: "film", title: "Mountain", kind: .movie).taggingSource(library.account.id)]
        let choices = MacHome.choices(for: library)
        library.home.applyRows(.init(enabled: [], disabled: choices.map(\.id)), choices: choices)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 580))
        let host = try mountHomeEditor(session, in: window)
        defer { window.close() }
        _ = try await renderedPoint("Home rows are hidden", in: host)
        for item in ["Continue Watching", "Hero"] {
            let add = try await renderedPoint("Add row", in: host)
            try await choose(item) { try queueClick(window, at: add) }
        }
        let point = CGPoint(x: host.bounds.midX, y: host.bounds.height - MacHomeEditor.topInset - 24)
        try clickHomeControl("home-edit-hero", label: "Edit Hero", at: point, in: host)
        try await waitForSheet(window, open: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        _ = try await renderedPoint("Show hero", in: content, capture: "Edit Hero")
        try click(sheet, at: await renderedPoint("Done", in: content))
        try await waitForSheet(window, open: false)
        try click(window, at: await renderedPoint("Done", in: host))
        let saved = MacViewer(profileID: library.profileID, defaults: defaults)
        XCTAssertTrue(saved.hero.settings.isEnabled)
        XCTAssertEqual(saved.home.visibility.rowSections(choices: choices).enabled, [.global(.continueWatching)])
        XCTAssertNil(session.player)
    }

    private func clickHomeControl(_ id: String, label: String, at point: CGPoint, in host: NSView) throws {
        let window = try XCTUnwrap(host.window)
        host.layoutSubtreeIfNeeded()
        let element = try XCTUnwrap(host.accessibilityHitTest(window.convertPoint(toScreen: point)) as? NSAccessibilityElementProtocol)
        XCTAssertEqual(element.accessibilityIdentifier?(), id)
        XCTAssertEqual((element as AnyObject).accessibilityLabel?(), label)
        try click(window, at: point)
    }

    func testCornerButtonsRemoveAndRestoreTheNamedRowAndHero() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let choices = MacHome.choices(for: library)
        let ids: [HomeRowID] = [.global(.continueWatching), .global(.recentlyAdded)]
        library.home.applyRows(.init(enabled: ids, disabled: choices.map(\.id).filter { !ids.contains($0) }), choices: choices)
        library.home.setHomeRowName("Fresh", for: ids[1])
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 580))
        let host = try mountHomeEditor(session, in: window)
        defer { window.close() }
        library.hero.settings.isEnabled = true
        _ = try await renderedPoint("Fresh", in: host)
        var rows: [HomeRowID] { library.home.visibility.rowSections(choices: choices).enabled }
        let grip = try XCTUnwrap(reorderGrip(ids[1], in: host))
        try clickHomeControl("home-remove-\(ids[1].presentationID)", label: "Remove Fresh from Home",
                             at: .init(x: 20, y: grip.convert(grip.bounds, to: nil).midY + 16), in: host)
        XCTAssertEqual(rows, [ids[0]], "Reduce Motion should hide the row immediately")
        try await waitFor("The removed row stayed visible") { self.reorderGrip(ids[1], in: host) == nil }
        XCTAssertTrue(library.hero.settings.isEnabled)
        try undoHomeRemoval(in: window)
        try await waitFor("Undo lost the row's position") { rows == ids && self.reorderGrip(ids[1], in: host) != nil }
        try clickHomeControl("home-remove-hero", label: "Remove Hero from Home",
                             at: .init(x: 20, y: host.bounds.height - MacHomeEditor.topInset - 4), in: host)
        XCTAssertFalse(library.hero.settings.isEnabled)
        host.layoutSubtreeIfNeeded()
        try undoHomeRemoval(in: window)
        try await waitFor("Undo did not restore the hero") { library.hero.settings.isEnabled }
        XCTAssertEqual(rows, ids)
        XCTAssertNil(window.attachedSheet)
    }

    func testOverlappingRemovalsCloseTheGapAtTheBottomWithoutLosingAnEdit() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let home = library.home
        let ids = try (0..<8).map {
            try home.addUpcomingRow(name: "Row \($0)", categories: Set(UpcomingHomeCategory.allCases), catalog: library.homeCatalog)
        }
        let choices = MacHome.choices(for: library)
        home.applyRows(.init(enabled: ids, disabled: choices.map(\.id).filter { !ids.contains($0) }), choices: choices)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 380))
        defer { window.close() }
        let host = try mountHomeEditor(session, in: window, reduced: false)
        try await waitFor("Home editor did not open") { self.reorderGrip(ids[0], in: host) != nil }
        let clip = try XCTUnwrap(reorderGrip(ids[0], in: host)?.enclosingScrollView?.contentView)
        try await waitFor("Last row was not visible") {
            host.layoutSubtreeIfNeeded()
            clip.scroll(to: .init(x: 0, y: clip.documentRect.height - clip.bounds.height))
            guard let grip = self.reorderGrip(ids[7], in: host) else { return false }
            return clip.bounds.contains(grip.convert(grip.bounds, to: clip))
        }
        _ = try await renderedPoint("Row 7", in: host)
        let bottom = clip.bounds.minY
        for id in ids.suffix(2) {
            let grip = try XCTUnwrap(reorderGrip(id, in: host))
            try click(window, at: .init(x: 20, y: grip.convert(grip.bounds, to: nil).midY + 16))
        }
        var offsets = Set<CGFloat>()
        let remaining = Array(ids.dropLast(2))
        try await waitFor("Both hides should persist even when their animations overlap") {
            offsets.insert(clip.bounds.minY)
            return home.visibility.rowSections(choices: choices).enabled == remaining
        }
        let end = clip.bounds.minY
        XCTAssertGreaterThan(offsets.filter { $0 < bottom - 1 && $0 > end + 1 }.count, 1,
                             "The scroll position snapped instead of animating")
    }

    func testHomeDragPreservesHiddenAndPinnedRowsAndCancelsOnEscape() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let home = library.home
        let first = HomeRowID.global(.continueWatching)
        let second = HomeRowID.global(.upcoming)
        let last = HomeRowID.global(.recentlyAdded)
        let hidden = HomeRowID.global(.watchlist)
        library.continuing = [MediaItem(id: "film", title: "Mountain", kind: .movie).taggingSource(library.account.id)]
        let choices = HomeRowChoice.shared.filter { [first, second, last, hidden].contains($0.id) }
        home.applyRows(.init(enabled: [first, second, last], disabled: [hidden]), choices: choices)
        home.setShufflesRowsDaily(true)
        home.setRowPinned(last, pinned: true)
        home.setRowPinned(first, pinned: false)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        let host = try mountHomeEditor(session, in: window)
        defer { window.close() }
        try await waitFor("Home did not load its handles") {
            guard let grip = self.reorderGrip(first, in: host), let frames = grip.input?.reorder.frames else { return false }
            return frames[last] != nil && (frames[first]?.height ?? 0) > 150
        }
        let rows = home.visibility.rowSections(choices: choices)
        XCTAssertNil(reorderGrip(hidden, in: host))
        try await dragRow(first, to: last, in: host) {
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            NSApp.sendEvent(escape)
        }
        XCTAssertEqual(home.visibility.rowSections(choices: choices), rows)
        host.layoutSubtreeIfNeeded()
        try await dragRow(first, to: last, in: host) {
            XCTAssertEqual(home.visibility.rowSections(choices: choices), rows)
        }
        let saved = MacViewer(profileID: library.profileID, defaults: defaults).home.visibility
        XCTAssertTrue(saved.shufflesRowsDaily)
        XCTAssertTrue(saved.isRowPinned(last))
        XCTAssertFalse(saved.isRowPinned(first))
        XCTAssertEqual(saved.rowSections(choices: choices).enabled, [second, last, first])
        XCTAssertEqual(saved.rowSections(choices: choices).disabled, [hidden])
        let other = MacViewer(profileID: "other", defaults: defaults).home.visibility
        XCTAssertFalse(other.shufflesRowsDaily)
        XCTAssertFalse(other.isRowPinned(last))
    }

    func testMountedRowDragAndPinSurviveSwitchingProfiles() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        defer { session.library?.deactivate() }
        let original = session.profileID
        let home = try XCTUnwrap(session.library?.home)
        let recent = HomeRowID.global(.recentlyAdded)
        let resume = HomeRowID.global(.continueWatching)
        let choices = HomeRowChoice.shared.filter { [recent, resume].contains($0.id) }
        home.applyRows(.init(enabled: [recent, resume], disabled: []), choices: choices)
        home.setHomeRowName("Fresh", for: recent)
        home.setHomeRowName("Resume", for: resume)
        let window = keyboardFixtureWindow(size: .init(width: 760, height: 480))
        defer { window.close() }
        let host = try mountHomeEditor(session, in: window, reduced: false)
        let first = try await renderedPoint("Fresh", in: host)
        try await dragRow(recent, to: resume, in: host)
        try await waitFor("Dragging did not change the order") {
            home.visibility.rowSections(choices: choices).enabled == [resume, recent]
        }
        try await chooseHomeOption("Shuffle rows", in: host)
        try await waitFor("Shuffle did not turn on") { home.visibility.shufflesRowsDaily }
        let moved = try await renderedPoint("Fresh", in: host, capture: "Moved row before pinning")
        XCTAssertLessThan(moved.y, first.y)
        try await chooseRowOption("Pin", row: recent, in: host)
        try await waitFor("Pin did not update the moved row") { home.visibility.isRowPinned(recent) }
        session.addProfile(named: "Other")
        XCTAssertNotEqual(session.profileID, original)
        let other = try XCTUnwrap(session.library?.home)
        try await waitFor("Retired editor remained active") { self.reorderGrip(recent, in: host) == nil }
        _ = try await renderedPoint("Done", in: mountHomeEditor(session, in: window))
        XCTAssertFalse(other.visibility.shufflesRowsDaily || other.visibility.isRowPinned(recent))
        XCTAssertNil(other.visibility.homeRowName(for: recent))
        session.select(profile: original)
        let restored = try XCTUnwrap(session.library?.home)
        XCTAssertFalse(restored === home)
        let reopened = try mountHomeEditor(session, in: window)
        let position = try await renderedPoint("Fresh", in: reopened)
        let previous = try await renderedPoint("Resume", in: reopened)
        XCTAssertLessThan(position.y, previous.y)
        XCTAssertTrue(restored.visibility.shufflesRowsDaily && restored.visibility.isRowPinned(recent))
        try await chooseRowOption("Unpin", row: recent, in: reopened)
        try await waitFor("Unpin did not update the restored row") { !restored.visibility.isRowPinned(recent) }
    }

    func testMountedNextSourceChangesTheCardWithoutReplacingTodaysFeedOnSave() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        var row = CollectionSection(name: "Weekend", sources: [.init(home: .recentlyAdded), .init(home: .continueWatching)])
        try library.home.saveCollectionSection(row, catalog: library.homeCatalog)
        library.home.setShufflesRowsDaily(true)
        library.home.prepareRowDay(now: Date(timeIntervalSince1970: 1_800_000_000))
        library.recent = [MediaItem(id: "sun", title: "Sunrise", kind: .movie).taggingSource(library.account.id)]
        library.continuing = [MediaItem(id: "moon", title: "Moonlight", kind: .movie).taggingSource(library.account.id)]
        row.rotatesDaily = true
        let recentFirst = library.presentedRow(row).sources.first?.home == .recentlyAdded
        let today = recentFirst ? "Sunrise" : "Moonlight"
        let next = recentFirst ? "Moonlight" : "Sunrise"
        for reopen in [false, true] {
            let stored = try XCTUnwrap(MacViewer(profileID: library.profileID, defaults: defaults)
                .home.visibility.collectionSections.first)
            XCTAssertEqual(stored.sources, row.sources)
            XCTAssertEqual(stored.rotatesDaily, reopen)
            let window = offscreenWindow(size: .init(width: 760, height: 480))
            window.contentView = NSHostingView(rootView: Host(library: library, section: stored)
                .environment(session).macAppearance(session.appearance)
                .environment(\.locale, Locale(identifier: "en_US")))
            window.orderFront(nil)
            defer { window.close() }
            try await waitFor("No editor presented") { window.attachedSheet?.contentView != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let content = try XCTUnwrap(sheet.contentView)
            let scroll = try XCTUnwrap(verticalScroll(in: content))
            func revealLastControl() throws {
                content.layoutSubtreeIfNeeded()
                let document = try XCTUnwrap(scroll.documentView)
                let bottom = document.isFlipped ? document.bounds.maxY - 1 : document.bounds.minY
                document.scrollToVisible(.init(x: 0, y: bottom, width: 1, height: 1))
            }
            try revealLastControl()
            if !reopen {
                let picker = try await renderedPoint("Combined", in: content)
                try await choose("Rotate daily") { try click(sheet, at: picker) }
            }
            _ = try await renderedPoint("Rotate daily", in: content)
            try revealLastControl()
            _ = try await renderedPoint(today, in: content, capture: reopen ? "Reopened daily source" : "Today's source")
            let advance = try await renderedPoint("Preview next source", in: content)
            try click(sheet, at: advance)
            _ = try await renderedPoint(next, in: content, capture: "Next source preview")
            XCTAssertEqual(library.home.visibility.collectionSections, [stored])
            let action = try await renderedPoint(reopen ? "Cancel" : "Save", in: content)
            try click(sheet, at: action)
            try await waitFor("Editor did not close") { window.attachedSheet == nil }
        }
        XCTAssertTrue(MacViewer(profileID: "other", defaults: defaults).home.visibility.collectionSections.isEmpty)
    }

    private func verticalScroll(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.bounds.height > 100, let document = scroll.documentView,
           document.bounds.height > scroll.bounds.height { return scroll }
        return view.subviews.lazy.compactMap { self.verticalScroll(in: $0) }.first
    }

    func testRotationKeepsAllSourcesInTheEditorAndUsesOnlyTodaysFeedOnHome() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        var draft = MacCustomRowDraft(library: library, section: nil)
        draft.section.sources = [.init(home: .recentlyAdded), .init(home: .continueWatching)]
        draft.section.rotatesDaily = true
        try draft.save()
        let saved = try XCTUnwrap(library.home.visibility.collectionSections.first)
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        library.home.prepareRowDay(now: today)
        let first = library.presentedRow(saved)
        XCTAssertEqual(first.sources.count, 1)
        library.home.prepareRowDay(now: try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: today)))
        let next = library.presentedRow(saved)
        XCTAssertEqual(next.sources.count, 1)
        XCTAssertNotEqual(first.sources, next.sources)
        XCTAssertEqual(library.home.visibility.collectionSections, [draft.section])
    }

    private struct Host: View {
        let library: MacLibrary
        let section: CollectionSection
        @State private var presented = false

        var body: some View {
            Color.clear.onAppear { presented = true }
                .sheet(isPresented: $presented) {
                    MacCustomRowEditor(library: library, section: section)
                        .transaction { $0.disablesAnimations = true }
                }
        }
    }

    private func attach(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        view.window?.displayIfNeeded()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                 uniformTypeIdentifier: "public.png")
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testAddingACustomRowFromTheArrangerPutsItsCardsOnHome() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.hero.settings.isEnabled = false
        library.loaded = true
        library.libraries = [.init(id: "movies", title: "Movies", kind: .movie)]
        let poster = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".tiff")
        defer { try? FileManager.default.removeItem(at: poster) }
        let artwork = LinearGradient(colors: [.indigo, .purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: 300, height: 450).overlay { Image(systemName: "mountain.2.fill").font(.system(size: 80)).foregroundStyle(.white) }
        try XCTUnwrap(ImageRenderer(content: artwork).nsImage?.tiffRepresentation).write(to: poster)
        _ = try await library.artwork.image(url: poster, maxPixels: 560, library: library)
        library.continuing = (1...25).map {
            MediaItem(id: "\($0)", title: "Film \($0)", kind: .movie, posterURL: poster).taggingSource(library.account.id)
        }
        library.home.setGlobalRowEnabled(false, for: .watchlist)
        let window = keyboardFixtureWindow(size: .init(width: 960, height: 480))
        let host = try mountHomeEditor(session, in: window)
        defer { window.close() }
        let add = try await renderedPoint("Add row", in: host)
        try attach(host, name: "Custom-Arranger")
        try await choose("Custom row") { try queueClick(window, at: add) }
        try await waitFor("Add row did not open the editor") { window.attachedSheet?.firstResponder is NSTextView }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
        editor.insertText("Weekend", replacementRange: editor.selectedRange())
        try attach(content, name: "Custom-New")
        try click(sheet, at: .init(x: 351, y: content.bounds.height - 275))
        try await waitFor("Content picker did not open") { sheet.attachedSheet?.contentView != nil }
        let chooser = try XCTUnwrap(sheet.attachedSheet)
        let sourceList = try XCTUnwrap(chooser.contentView)
        try attach(sourceList, name: "Custom-Sources")
        try click(chooser, at: .init(x: 40, y: sourceList.bounds.height - 97))
        await Task.yield()
        try attach(sourceList, name: "Custom-Selection")
        try click(chooser, at: .init(x: sourceList.bounds.width - 44, y: 28))
        try await waitFor("The chosen source did not populate the preview") {
            sheet.attachedSheet == nil && preview(in: content) != nil
        }
        try attach(content, name: "Custom-Preview")
        XCTAssertTrue(library.home.visibility.collectionSections.isEmpty)
        try click(sheet, at: .init(x: content.bounds.width - 46, y: 31))
        try await waitFor("The new row did not save") { window.attachedSheet == nil }
        let section = try XCTUnwrap(library.home.visibility.collectionSections.first)
        XCTAssertEqual(section.sources.compactMap(\.home), [.continueWatching])
        XCTAssertEqual(section.title, "Weekend")
        let choices = MacHome.choices(for: library)
        XCTAssertTrue(choices.contains { $0.collectionSection == section })
        library.home.applyRows(.init(enabled: [section.rowID], disabled: choices.map(\.id).filter { $0 != section.rowID }),
                               choices: choices)
        let home = host
        try click(window, at: await renderedPoint("Done", in: host))
        // Lazy stacks can retain an offscreen NSScrollView. Check the actual visible poster.
        func posterVisible() -> Bool? {
            home.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let rect = CGRect(x: 55, y: home.isFlipped ? 92 : home.bounds.height - 96, width: 4, height: 4)
            guard let image = home.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            home.cacheDisplay(in: rect, to: image)
            guard let color = image.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else { return nil }
            return color.blueComponent - color.greenComponent > 0.25
        }
        try await waitFor("The custom Home rail didn't render") { posterVisible() == true }
        try attach(home, name: "Custom-Home")
        let catalog = library.shelves.catalog(for: library.homeLibraries)
        try library.home.setHomeSectionVisible(false, id: section.rowID, catalog: catalog)
        XCTAssertFalse(library.home.visibility.rowSections(choices: MacHome.choices(for: library)).enabled.contains(section.rowID))
        try await waitFor("Hidden custom row stayed visible") { posterVisible() == false }
        try attach(home, name: "Custom-Hidden")
        try library.home.setHomeSectionVisible(true, id: section.rowID, catalog: catalog)
        try await waitFor("Restoring the saved row lost its content") { posterVisible() == true }
    }

    func testMountedEditorPreviewsDraftLayoutBeforeCancelOrSave() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try await homeEditorSession(defaults: defaults)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.continuing = ["Ocean", "Sky"].map {
            MediaItem(id: $0, title: $0, kind: .movie).taggingSource(library.account.id)
        }
        let section = CollectionSection(sources: [.init(home: .continueWatching), .init(home: .recentlyAdded)])
        try library.home.saveCollectionSection(section, catalog: library.shelves.catalog(for: library.homeLibraries))

        for save in [false, true] {
            let host = NSHostingView(rootView: Host(library: library, section: section)
                .environment(session).macAppearance(session.appearance))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 480),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            try await waitFor("Editor did not load its preview") {
                guard let content = window.attachedSheet?.contentView else { return false }
                return preview(in: content) != nil
            }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let content = try XCTUnwrap(sheet.contentView)
            let posterHeight = try XCTUnwrap(preview(in: content)).bounds.height
            let picker = try XCTUnwrap(layoutPicker(in: content))
            picker.selectedSegment = 1
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
            try await waitFor("Landscape did not immediately replace the poster preview") {
                guard let scroll = preview(in: content) else { return false }
                return scroll.bounds.height > 0 && scroll.bounds.height < posterHeight
            }
            let first = section.sources[0].id
            let last = section.sources[1].id
            let grip = try XCTUnwrap(reorderGrip(last, in: content))
            let document = try XCTUnwrap(grip.enclosingScrollView?.documentView)
            document.scrollToVisible(grip.convert(grip.bounds.insetBy(dx: 0, dy: -40), to: document))
            try await waitFor("Sources did not scroll into view") {
                grip.visibleRect.height > 12 && self.reorderGrip(first, in: content)?.visibleRect.isEmpty == false
            }
            try attach(content, name: "Sources-ready")
            try await dragRow(last, to: first, in: content)
            XCTAssertEqual(library.home.visibility.collectionSections, [section])
            try click(sheet, at: .init(x: content.bounds.width - (save ? 46 : 116), y: 31))
            try await waitFor("Editor did not close") { window.attachedSheet == nil }
            let restored = MacViewer(profileID: library.profileID, defaults: defaults)
            XCTAssertEqual(restored.home.visibility.collectionSections.first?.cardStyle, save ? .landscape : .poster)
            XCTAssertEqual(restored.home.visibility.collectionSections.first?.sources,
                           save ? Array(section.sources.reversed()) : section.sources)
        }
    }

    private func preview(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let document = scroll.documentView,
           document.bounds.width > scroll.bounds.width * 1.5, scroll.bounds.height > 100 { return scroll }
        for child in view.subviews {
            if let match = preview(in: child) { return match }
        }
        return nil
    }

    private func layoutPicker(in view: NSView) -> NSSegmentedControl? {
        if let picker = view as? NSSegmentedControl { return picker }
        for child in view.subviews {
            if let match = layoutPicker(in: child) { return match }
        }
        return nil
    }

    private func waitFor(_ message: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                XCTFail(message)
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
