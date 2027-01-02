import XCTest
import Vision

@MainActor
final class SettingsWorkspaceRemoteTests: XCTestCase {
    func testSonosIndicatorsAreSeparateOptIns() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(syncEnabled: false)
        defer { app.terminate() }
        let category = section("experimental", in: app)
        try focus(category, in: app)
        XCUIRemote.shared.press(.select)
        let volume = app.switches["sonos-volume"]
        let format = app.switches["sonos-format"]
        XCTAssertTrue(volume.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(volume.value as? String, "0")
        XCTAssertEqual(format.value as? String, "0")
        capture("sonos-defaults", in: app)
        let speaker = app.buttons["sonos-speaker"]
        try focus(speaker, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.textFields["Speaker IP address"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Connect"].isEnabled)
        XCUIRemote.shared.press(.menu)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(speaker) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed, app.debugDescription)
        try focus(volume, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertEqual(volume.value as? String, "1")
        XCTAssertEqual(format.value as? String, "0")
        XCUIRemote.shared.press(.select)
        try focus(format, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertEqual(volume.value as? String, "0")
        XCTAssertEqual(format.value as? String, "1")
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("experimental", in: app)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testChoosingNearbySonosRoomDoesNotEnableIndicators() throws {
        #if targetEnvironment(simulator)
        guard let room = ProcessInfo.processInfo.environment["PLOZZ_SONOS_TEST_ROOM"] else {
            throw XCTSkip("Requires a nearby Sonos test room and a fresh simulator.")
        }
        let app = try launchSettings(syncEnabled: false)
        defer { app.terminate() }
        try focus(section("experimental", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let speaker = app.buttons["sonos-speaker"]
        try focus(speaker, in: app)
        XCUIRemote.shared.press(.select)
        let nearby = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", room)).firstMatch
        XCTAssertTrue(nearby.waitForExistence(timeout: 12), app.debugDescription)
        try focus(nearby, in: app)
        capture("sonos-nearby", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(speaker.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(speaker.label.contains(room), app.debugDescription)
        XCTAssertEqual(app.switches["sonos-volume"].value as? String, "0")
        XCTAssertEqual(app.switches["sonos-format"].value as? String, "0")
        capture("sonos-selected", in: app)
        try focus(speaker, in: app)
        XCUIRemote.shared.press(.select)
        let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Remove speaker")).firstMatch
        try focus(remove, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(speaker.waitForExistence(timeout: 5))
        XCTAssertFalse(speaker.label.contains(room))
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testSettingsFirstEntryPrefersContentAndBackRestoresSource() throws {
        #if targetEnvironment(simulator)
        for style in ["tabBar", "rail", "sidebar"] {
            let app = try launchSettings(style: style, syncEnabled: false)
            defer { app.terminate() }
            let appearance = section("appearance", in: app)
            try focus(appearance, in: app)
            XCUIRemote.shared.press(.select)
            let theme = app.buttons["settings-page-theme"]
            let firstEntry = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(theme) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [firstEntry], timeout: 5), .completed,
                           "A new category must start at its first row. \(app.debugDescription)")
            XCTAssertFalse(hasFocus(pageBack("settings-category-back", in: app)))
            capture("first-category-entry-\(style)", in: app)

            let circadian = app.buttons["settings-page-night-shift"]
            try focus(circadian, in: app)
            XCUIRemote.shared.press(.select)
            let off = app.buttons["Off"].firstMatch
            let nestedEntry = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(off) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [nestedEntry], timeout: 5), .completed,
                           "A new nested page must start at its top control. \(app.debugDescription)")
            capture("first-nested-entry-\(style)", in: app)
            try focus(app.buttons["Always On"], in: app)
            XCUIRemote.shared.press(.up)
            let back = pageBack(in: app)
            let backFocused = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(back) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [backFocused], timeout: 5), .completed)
            XCUIRemote.shared.press(.select)
            let returned = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(circadian) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed,
                           "Back must restore the source row, not reset the retained parent to its first row.")
        }
        #else
        throw XCTSkip("Simulator-only Settings entry review.")
        #endif
    }

    func testNewRowExitOnlyPromptsForChangesAndCanDiscard() throws {
        let app = try launchCollectionExitFixture()
        defer { app.terminate() }
        try activateCollectionEditorButton("fixture-open-row", in: app)
        try focus(pageBack(in: app), in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["fixture-open-row"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "An untouched row must close without prompting.")

        try activateCollectionEditorButton("fixture-open-row", in: app)
        try activateCollectionEditorButton("collection-section-source", in: app)
        try activateCollectionEditorButton("home-content-choice-watchlist", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["collection-section-source"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "Returning from Content must retain the draft silently.")

        try focus(pageBack(in: app), in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.alerts["Save this row?"].waitForExistence(timeout: 5))
        try activateRowExitAction("Keep Editing", in: app)
        XCTAssertTrue(app.buttons["collection-section-source"].waitForExistence(timeout: 5))
        try activateCollectionEditorButton("collection-section-source", in: app)
        try activateCollectionEditorButton("home-content-selected", in: app)
        XCTAssertTrue(app.buttons["home-content-remove-watchlist"].waitForExistence(timeout: 5))
        try activateCollectionEditorButton("home-content-remove-watchlist", in: app)
        let done = app.buttons["home-content-done"]
        XCTAssertTrue(done.wait(for: \.hasFocus, toEqual: true, timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["collection-section-source"].waitForExistence(timeout: 5))
        try activateCollectionEditorButton("settings-workspace-back", in: app)
        XCTAssertTrue(app.buttons["fixture-open-row"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "Reverting every edit must clear the exit confirmation.")

        try activateCollectionEditorButton("fixture-open-row", in: app)
        try activateCollectionEditorButton("collection-section-source", in: app)
        try activateCollectionEditorButton("home-content-choice-watchlist", in: app)
        XCUIRemote.shared.press(.menu)
        try activateCollectionEditorButton("settings-workspace-back", in: app)
        XCTAssertTrue(app.alerts["Save this row?"].waitForExistence(timeout: 5))
        try activateRowExitAction("Discard", in: app)
        XCTAssertTrue(app.staticTexts["Saved rows: 0"].waitForExistence(timeout: 5))
        try activateCollectionEditorButton("fixture-open-row", in: app)
        XCTAssertFalse(app.buttons["collection-section-save"].isEnabled)
        try focus(pageBack(in: app), in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["fixture-open-row"].waitForExistence(timeout: 5))
    }

    func testNewRowCanAddToHomeFromExitConfirmation() throws {
        let app = try launchCollectionExitFixture()
        defer { app.terminate() }
        try activateCollectionEditorButton("fixture-open-row", in: app)
        try activateCollectionEditorButton("collection-section-source", in: app)
        try activateCollectionEditorButton("home-content-choice-watchlist", in: app)
        try activateCollectionEditorButton("home-content-done", in: app)
        try focus(pageBack(in: app), in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.alerts["Save this row?"].waitForExistence(timeout: 5))
        try activateRowExitAction("Add to Home", in: app)
        XCTAssertTrue(app.staticTexts["Saved rows: 1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testNewRowWithOnlyLayoutChangesCannotSaveOnExit() throws {
        let app = try launchCollectionExitFixture()
        defer { app.terminate() }
        try activateCollectionEditorButton("fixture-open-row", in: app)
        try activateCollectionEditorButton("collection-section-layout-landscape", in: app)
        try focus(pageBack(in: app), in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.alerts["Save this row?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.buttons.matching(identifier: "Add to Home")
            .matching(NSPredicate(format: "enabled == false")).firstMatch.exists)
        try activateRowExitAction("Keep Editing", in: app)
        XCTAssertTrue(app.buttons["collection-section-title-logo"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        try activateRowExitAction("Discard", in: app)
        XCTAssertTrue(app.staticTexts["Saved rows: 0"].waitForExistence(timeout: 5))
    }

    private func activateRowExitAction(_ title: String, in app: XCUIApplication) throws {
        let button = app.alerts["Save this row?"].buttons.matching(identifier: title).firstMatch
        try focus(button, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.alerts["Save this row?"].waitForNonExistence(timeout: 5))
    }

    private func launchCollectionExitFixture() throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator-only custom-row fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--collection-row-editor-fixture", "--collection-row-isolated",
            "--collection-row-exit", "-AppleLanguages", "(en)"
        ]
        app.launch()
        return app
        #endif
    }

    func testCustomRowContentNavigationHasVisibleNativeFocus() throws {
        let app = try launchIsolatedCollectionEditor(existing: false)
        defer { app.terminate() }
        try activateCollectionEditorButton("collection-section-source", in: app)
        for identifier in ["home-content-collections", "home-content-playlists"] {
            let row = app.buttons[identifier]
            try focus(row, in: app)
            capture("\(identifier)-visible-focus", in: app)
            XCTAssertTrue(hasFocus(row))
            try assertStandardFormFocusFill(row)
        }
    }

    func testCustomRowMovieCollectionCheckmarkRedrawsAfterSelectAndDeselect() throws {
        try verifyContainerCheckmark(playlists: false)
    }

    func testCustomRowMoviePlaylistCheckmarkRedrawsAfterSelectAndDeselect() throws {
        try verifyContainerCheckmark(playlists: true)
    }

    func testExistingCustomRowPreservesMixedSourceOrderAndLastSelection() throws {
        let app = try launchIsolatedCollectionEditor(existing: true)
        defer { app.terminate() }
        try activateCollectionEditorButton("collection-section-source", in: app)
        let original = app.buttons["Remove Weekend picks"]
        try activateCollectionEditorButton("home-content-selected", in: app)
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        XCTAssertFalse(original.isEnabled)
        XCUIRemote.shared.press(.menu)
        for (route, title) in [
            ("home-content-collections", "Movie classics"), ("home-content-playlists", "Movie marathon")
        ] {
            try activateCollectionEditorButton(route, in: app)
            let choice = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "hero-collection-choice:", title
            )).firstMatch
            try focus(choice, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(choice.isSelected)
            try leaveContainerPicker(in: app)
        }
        try activateCollectionEditorButton("home-content-selected", in: app)
        let classics = app.buttons["Remove Movie classics"]
        let marathon = app.buttons["Remove Movie marathon"]
        XCTAssertLessThan(original.frame.midY, classics.frame.midY)
        XCTAssertLessThan(classics.frame.midY, marathon.frame.midY, "Mixed types must retain selection order.")
        capture("mixed-source-selection-order", in: app)
        for removal in [original, classics] {
            try focus(removal, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(removal.waitForNonExistence(timeout: 5))
        }
        XCTAssertFalse(marathon.isEnabled, "An existing row cannot lose its last source.")
        XCUIRemote.shared.press(.menu)
        try activateCollectionEditorButton("home-content-playlists", in: app)
        let last = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "hero-collection-choice:", "Movie marathon"
        )).firstMatch
        try focus(last, in: app)
        XCTAssertTrue(last.isSelected)
        let checked = try trailingCheckmarkInk(in: last)
        XCUIRemote.shared.press(.select)
        capture("last-playlist-selection-retained", in: app)
        XCTAssertTrue(last.isSelected)
        XCTAssertLessThanOrEqual(abs(try trailingCheckmarkInk(in: last) - checked), 30)
        try leaveContainerPicker(in: app)
        try activateCollectionEditorButton("home-content-selected", in: app)
        XCTAssertTrue(marathon.waitForExistence(timeout: 5))
        XCTAssertFalse(marathon.isEnabled)
    }

    private func verifyContainerCheckmark(playlists: Bool) throws {
        for existing in [false, true] {
            let app = try launchIsolatedCollectionEditor(existing: existing)
            defer { app.terminate() }
            try activateCollectionEditorButton("collection-section-source", in: app)
            try activateCollectionEditorButton(
                playlists ? "home-content-playlists" : "home-content-collections", in: app
            )
            let source = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "hero-collection-source:", "Movies"
            )).firstMatch
            XCTAssertTrue(source.waitForExistence(timeout: 5), app.debugDescription)
            try focus(source, in: app)
            XCUIRemote.shared.press(.select)
            let title = playlists ? "Movie marathon" : "Movie classics"
            let row = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "hero-collection-choice:", title
            )).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            try focus(row, in: app)
            let prefix = "\(playlists ? "playlist" : "collection")-\(existing ? "existing" : "new")"
            capture("\(prefix)-unchecked", in: app)
            XCTAssertFalse(row.isSelected)
            let unchecked = try trailingCheckmarkInk(in: row)
            XCUIRemote.shared.press(.select)
            capture("\(prefix)-checked", in: app)
            XCTAssertTrue(row.isSelected, "Selection must redraw without leaving Movies.")
            let checked = try trailingCheckmarkInk(in: row)
            XCTAssertGreaterThan(checked, unchecked + 30, "The selected state must paint a visible checkmark.")
            XCUIRemote.shared.press(.select)
            capture("\(prefix)-deselected", in: app)
            XCTAssertFalse(row.isSelected, "A second click must immediately clear the selection.")
            XCTAssertLessThanOrEqual(
                try trailingCheckmarkInk(in: row), unchecked + 30,
                "The checkmark must disappear without reopening the picker."
            )
            try leaveContainerPicker(in: app)
            try activateCollectionEditorButton("home-content-selected", in: app)
            let removals = app.buttons.matching(identifier: "home-content-remove-server")
            XCTAssertTrue(removals.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(
                removals.count, 1,
                "Deselecting restores the original sources without adding or removing unrelated content."
            )
        }
    }

    private func launchIsolatedCollectionEditor(existing: Bool) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator-only custom-row fixture.")
        #else
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--collection-row-editor-fixture", "--collection-row-isolated", "-AppleLanguages", "(en)"
        ] + (existing ? ["--collection-row-existing"] : [])
        app.launch()
        return app
        #endif
    }

    private func activateCollectionEditorButton(_ identifier: String, in app: XCUIApplication) throws {
        let button = app.buttons.matching(identifier: identifier)
            .matching(NSPredicate(format: "enabled == true")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
        try focus(button, in: app)
        XCUIRemote.shared.press(.select)
    }

    private func leaveContainerPicker(in app: XCUIApplication) throws {
        // A redrawn SwiftUI choice can keep native focus without its accessibility trait.
        // This fixture's only result sits immediately above Done.
        XCUIRemote.shared.press(.down)
        try activateCollectionEditorButton("home-content-done", in: app)
    }

    private func trailingCheckmarkInk(in row: XCUIElement) throws -> Int {
        let image = try XCTUnwrap(row.screenshot().image.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let scale = CGFloat(image.width) / row.frame.width
        let leading = max(0, image.width - Int(90 * scale))
        let trailing = max(leading, image.width - Int(20 * scale))
        var count = 0
        for y in (image.height / 4)..<(image.height * 3 / 4) {
            for x in leading..<trailing {
                let offset = (y * image.width + x) * 4
                if bytes[offset] < 100 && bytes[offset + 1] < 100 && bytes[offset + 2] < 100 { count += 1 }
            }
        }
        return count
    }

    func testSavedRowSortAndFilterUseNativeMenusAndSurviveRelaunch() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--collection-row-editor-fixture", "--collection-row-existing", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let sort = app.buttons["collection-section-sort"]
        let filter = app.buttons["collection-section-filter"]
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        try focus(sort, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "Release Date").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (sort.value as? String)?.contains("Release Date") == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        try focus(filter, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "TV Shows").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        let filtered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            filter.value as? String == "TV Shows"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [filtered], timeout: 5), .completed)
        capture("saved-row-query-native-controls", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        XCTAssertTrue((sort.value as? String)?.contains("Release Date") == true)
        XCTAssertEqual(filter.value as? String, "TV Shows")
        XCTAssertFalse(app.buttons["collection-section-save"].exists)
        XCTAssertFalse(app.staticTexts["Couldn't update this row. Try again."].exists)
        #else
        throw XCTSkip("Simulator-only custom-row editing.")
        #endif
    }

    func testContentPickerSummaryRemovalAndDonePreserveExistingRow() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--collection-row-editor-fixture", "--collection-row-existing", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        func select(_ identifier: String) throws {
            let button = app.buttons.matching(identifier: identifier)
                .matching(NSPredicate(format: "enabled == true")).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
            try focus(button, in: app)
            XCUIRemote.shared.press(.select)
        }
        try select("collection-section-source")
        let watchlist = app.buttons["home-content-choice-watchlist"]
        XCTAssertTrue(watchlist.waitForExistence(timeout: 5))
        if !watchlist.isSelected {
            try select("home-content-choice-watchlist")
        }
        try select("home-content-selected")
        let removeOther = app.buttons["home-content-remove-server"].firstMatch
        if removeOther.exists {
            try focus(removeOther, in: app)
            XCUIRemote.shared.press(.select)
        }
        if app.buttons["home-content-remove-continueWatching"].exists {
            try select("home-content-remove-continueWatching")
        }
        let watchlistRemoval = app.buttons["home-content-remove-watchlist"]
        XCTAssertTrue(watchlistRemoval.waitForExistence(timeout: 5))
        XCTAssertFalse(watchlistRemoval.isEnabled, "An existing row must retain its last source.")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(watchlist.waitForExistence(timeout: 5))
        XCTAssertFalse(watchlist.isEnabled)
        try select("home-content-choice-continueWatching")
        try select("home-content-selected")
        XCTAssertTrue(app.buttons["home-content-remove-continueWatching"].waitForExistence(timeout: 5))
        XCTAssertTrue(watchlistRemoval.isEnabled)
        capture("content-selected-summary", in: app)
        XCUIRemote.shared.press(.menu)
        try select("home-content-collections")
        try select("home-content-done")
        XCTAssertTrue(watchlist.waitForExistence(timeout: 5), "Nested Done must return to Content, not the editor.")
        try select("home-content-selected")
        try select("home-content-remove-continueWatching")
        XCTAssertTrue(app.buttons["home-content-remove-continueWatching"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(watchlistRemoval.isEnabled)
        XCUIRemote.shared.press(.menu)
        try select("home-content-done")
        XCTAssertTrue(app.buttons["collection-section-source"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["home-content-choice-watchlist"].exists)
        XCTAssertFalse(app.buttons["collection-section-save"].exists)
        try select("collection-section-source")
        try select("home-content-selected")
        XCTAssertTrue(watchlistRemoval.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["home-content-remove-continueWatching"].exists)
        capture("content-selection-retained", in: app)
        #else
        throw XCTSkip("Simulator-only custom-row editing.")
        #endif
    }

    func testExistingCollectionPreferencesAutosaveWithoutASaveButton() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--collection-row-editor-fixture", "--collection-row-existing", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let layout = app.buttons["collection-section-layout-poster"]
        let logo = app.buttons["collection-section-title-logo"]
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["collection-section-save"].exists)
        try focus(logo, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "Off").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertEqual(logo.value as? String, "Off")
        try activateCollectionEditorButton("collection-section-layout-poster", in: app)
        XCTAssertTrue(layout.isSelected)
        XCTAssertFalse(app.staticTexts["Couldn't update this row. Try again."].exists)
        capture("collection-preferences-autosaved", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        XCTAssertTrue(layout.isSelected)
        try activateCollectionEditorButton("collection-section-layout-landscape", in: app)
        XCTAssertTrue(logo.waitForExistence(timeout: 5))
        XCTAssertEqual(logo.value as? String, "Off")
        XCTAssertFalse(app.buttons["collection-section-save"].exists)
        #else
        throw XCTSkip("Simulator-only collection editing.")
        #endif
    }

    func testBuiltInRowLayoutCanBeChangedAndRestoredWithRemote() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--home-section-editor-fixture", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        assertHomeRows(in: app)
        let row = "home-section-home-upcoming"
        let layout = "collection-section-card-style"
        for selection in ["Landscape", "Default"] {
            try activateCollectionEditorButton(row, in: app)
            try activateCollectionEditorButton(layout, in: app)
            try focus(app.cells.containing(.any, identifier: selection).firstMatch, in: app)
            XCUIRemote.shared.press(.select)
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.buttons[layout].value as? String == selection
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
            XCTAssertEqual(app.buttons["collection-section-title-logo"].exists, selection == "Landscape")
            XCUIRemote.shared.press(.menu)
        }
        try activateCollectionEditorButton(row, in: app)
        XCTAssertEqual(app.buttons[layout].value as? String, "Default")
        #else
        throw XCTSkip("Simulator-only Home editor fixture.")
        #endif
    }

    func testHomeRowNameAutosavesWithKeyboardBackAndDone() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--home-section-editor-fixture", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        assertHomeRows(in: app)
        let row = app.buttons["home-section-home-watchlist"]
        try focus(row, in: app)
        XCUIRemote.shared.press(.select)
        let field = app.textFields["home-section-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["home-section-name-save"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Saved")).firstMatch.exists)
        for useDone in [false, true] {
            try focus(field, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Saved")).firstMatch.exists)
            XCUIRemote.shared.press(.select)
            if useDone {
                try focus(app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Done")).firstMatch, in: app)
                XCUIRemote.shared.press(.select)
            } else {
                XCUIRemote.shared.press(.menu)
            }
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertTrue(field.exists, "Keyboard Back must not also leave the editor.")
            let value = try XCTUnwrap(field.value as? String)
            XCTAssertFalse(value.isEmpty)
            let status = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Saved")).firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(hasFocus(status))
            capture(useDone ? "home-name-saved-with-done" : "home-name-saved-with-back", in: app)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            try focus(row, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, value, "The saved name must survive leaving and reopening.")
        }
        #else
        throw XCTSkip("Simulator-only name editing.")
        #endif
    }

    func testAutomaticVersionHelpDoesNotSelectAutomatic() throws {
        let app = try launchSettings(style: "tabBar", syncEnabled: false)
        defer { app.terminate() }
        try focus(section("playback", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let ask = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Ask every time")).firstMatch
        try focus(ask, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(ask.isSelected)
        let automatic = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Choose automatically"
        )).firstMatch
        let info = app.buttons["How automatic selection works"]
        try focus(info, in: app)
        XCTAssertGreaterThanOrEqual(info.frame.minY, automatic.frame.maxY,
                                    "Help belongs below the choices, not in the checkmark column.")
        XCTAssertEqual(ask.frame.maxX, automatic.frame.maxX, accuracy: 1,
                       "Both choices must retain the same full-width selection area.")
        let description = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Ask each time, let Plozz choose"
        )).firstMatch
        XCTAssertTrue(description.exists)
        XCTAssertLessThan(description.frame.minY, info.frame.maxY)
        XCTAssertGreaterThan(description.frame.maxY, info.frame.minY)
        capture("automatic-version-setting", in: app)
        XCUIRemote.shared.press(.select)
        let help = app.alerts["How automatic selection works"]
        XCTAssertTrue(help.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(help.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "lower-bitrate HDR", "previous choice takes priority"
        )).firstMatch.exists)
        capture("automatic-version-examples", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(help.waitForNonExistence(timeout: 5))
        XCTAssertTrue(ask.isSelected, "Reading help must not change the playback mode.")
        XCTAssertTrue(info.exists)
        try focus(automatic, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(automatic.isSelected)
        XCTAssertFalse(ask.isSelected)
        try focus(info, in: app)
        capture("automatic-version-selected", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(help.waitForNonExistence(timeout: 5))
        XCTAssertTrue(automatic.isSelected, "Help must also preserve the Automatic selection.")
    }

    func testGeneralSourceEntryPointsOpenTheSharedChooser() throws {
        try verifyGeneralSourceEntryPoints(style: "tabBar")
    }

    func testSidebarSourceEntryPointsOpenTheSharedChooser() throws {
        try verifyGeneralSourceEntryPoints(style: "sidebar")
    }

    private func verifyGeneralSourceEntryPoints(style: String) throws {
        let app = try launchSettings(style: style, syncEnabled: false)
        defer { app.terminate() }
        let sources = section("myLibraries", in: app)
        try focus(sources, in: app)
        XCTAssertFalse(section("servers", in: app).exists)
        capture("source-entry-settings-\(style)", in: app)
        XCUIRemote.shared.press(.select)
        let add = app.buttons["sources-add-source"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        try focus(add, in: app)
        capture("source-entry-\(style)", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Jellyfin"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Add Source"].exists)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(app.screenshot().image.cgImage)).perform([request])
        let visibleText = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        XCTAssertTrue(visibleText.contains("Jellyfin"), "\(visibleText)")
        let plex = app.buttons.matching(NSPredicate(format: "label == %@", "Plex")).firstMatch
        try focus(plex, in: app)
        XCTAssertTrue(hasFocus(plex))
        let music = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Navidrome")).firstMatch
        try focus(music, in: app)
        XCUIRemote.shared.press(.select)
        let signIn = app.buttons["subsonic-sign-in"]
        let cancel = app.buttons["subsonic-cancel"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(cancel.exists)
        XCTAssertFalse(signIn.isEnabled)
        XCTAssertEqual(signIn.frame.width, 840, accuracy: 2)
        XCTAssertEqual(cancel.frame.width, signIn.frame.width, accuracy: 2)
        XCTAssertEqual(cancel.frame.minX, signIn.frame.minX, accuracy: 2)
        capture("source-navidrome-actions-\(style)", in: app)
        try focus(cancel, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(plex.waitForExistence(timeout: 10), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(sources.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testInlineSearchKeepsQueryAndReturnsToCardInPinnedNavigation() throws {
        for style in ["rail", "sidebar"] {
            let app = try launchSettings(style: style, syncEnabled: false)
            defer { app.terminate() }
            let search = app.textFields["settings-section-search"]
            try focus(search, in: app)
            XCTAssertFalse(app.buttons["settings-search-result-theme"].exists,
                           "Focusing the card alone must not replace Settings.")
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
            let a = app.keys["a"]
            XCTAssertTrue(a.waitForExistence(timeout: 5))
            XCTAssertGreaterThan(a.frame.height, app.keys["b"].frame.height,
                                 "The native keyboard must visibly focus its initial key.")
            XCUIRemote.shared.press(.select)
            for _ in 0..<20 { XCUIRemote.shared.press(.right) }
            XCTAssertGreaterThan(app.keys["u"].frame.height, app.keys["v"].frame.height)
            XCUIRemote.shared.press(.select)
            try focus(app.buttons["search"], in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertEqual(search.value as? String, "au")
            XCTAssertFalse(app.buttons["settings-category-back"].exists)
            let autoplay = app.buttons["settings-search-result-autoplay-next-episode"]
            try focus(autoplay, in: app)
            capture("settings-search-\(style)-query", in: app)
            let rowFrame = autoplay.frame
            let icon = autoplay.images["play.rectangle"]
            let title = autoplay.staticTexts["Autoplay next episode"]
            let path = autoplay.staticTexts["Playback"]
            XCTAssertTrue(icon.exists)
            XCTAssertTrue(title.exists)
            XCTAssertTrue(path.exists)
            XCTAssertGreaterThanOrEqual(icon.frame.minX - rowFrame.minX, 8,
                                        "Even the symbol's optical bounds must clear the focus fill's edge.")
            XCTAssertEqual(title.frame.minY - rowFrame.minY, 14, accuracy: 1)
            XCTAssertEqual(rowFrame.maxY - path.frame.maxY, 14, accuracy: 1)
            XCTAssertEqual(title.frame.minX, path.frame.minX, accuracy: 1)
            XCTAssertEqual(title.frame.minX, app.staticTexts["Automatically Sign In"].frame.minX, accuracy: 1,
                           "Different symbols must keep result titles on the same keyline.")
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.switches["Autoplay next episode"].waitForExistence(timeout: 5))
            XCUIRemote.shared.press(.menu)
            let restored = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(autoplay) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed, app.debugDescription)
            XCTAssertEqual(search.value as? String, "au")
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(section("playback", in: app).waitForExistence(timeout: 5))
            XCTAssertEqual(search.value as? String, "Search settings")
            XCTAssertTrue(hasFocus(search), "Back must restore the search field, not leave Settings.")
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            capture("settings-search-\(style)-restored", in: app)
        }
    }

    func testSearchSuggestionLandsOnSubtitleSizeAndRestoresResultFocus() throws {
        let app = try launchSettings(style: "tabBar", syncEnabled: false)
        defer { app.terminate() }
        let search = app.textFields["settings-section-search"]
        try focus(search, in: app)
        capture("settings-search-top-card", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "One Select must open native text entry, not another page. \(app.debugDescription)")
        capture("settings-search-first-press-keyboard", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings-category-back"].exists)
        XCTAssertFalse(section("playback", in: app).exists)
        let result = app.buttons["settings-search-result-subtitle-size"]
        XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
        try focus(result, in: app)
        capture("settings-search-suggestions", in: app)
        XCUIRemote.shared.press(.select)
        let size = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Text Size")).firstMatch
        XCTAssertTrue(size.waitForExistence(timeout: 5), app.debugDescription)
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(size) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, app.debugDescription)
        capture("settings-search-subtitle-size", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(hasFocus(result), "Back must restore the result's native focus.")
        let autoplay = app.buttons["settings-search-result-autoplay-next-episode"]
        try focus(autoplay, in: app)
        XCUIRemote.shared.press(.select)
        let toggle = app.switches["Autoplay next episode"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
        let toggleFocused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(toggle) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [toggleFocused], timeout: 5), .completed, app.debugDescription)
        capture("settings-search-playback-toggle", in: app)
        XCUIRemote.shared.press(.menu)
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(autoplay) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
        let theme = app.buttons["settings-search-result-theme"]
        try focus(theme, in: app)
        XCUIRemote.shared.press(.select)
        let themeFocused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            ["Light", "Dark", "Black", "System"].contains { self.hasFocus(app.buttons[$0]) }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [themeFocused], timeout: 5), .completed, app.debugDescription)
        capture("settings-search-theme", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(theme.waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(section("playback", in: app).waitForExistence(timeout: 5))
        let returnedToField = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(search) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returnedToField], timeout: 5), .completed, app.debugDescription)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Returning to the card must not reopen the keyboard.")
        capture("settings-search-back-to-cards", in: app)
    }

    func testProfileHintAnimatesWithinStableSettingsHeader() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        let profile = app.buttons["settings-profile-switch"]
        let name = app.staticTexts["settings-profile-name"]
        let edit = app.buttons["settings-profile-edit"]
        let initialProfile = profile.frame
        let initialName = name.frame
        let initialEdit = edit.frame
        XCTAssertEqual(name.frame.midY, profile.frame.midY, accuracy: 1)
        capture("profile-hint-resting", in: app)
        try focus(profile, in: app)
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            name.frame.minY < initialName.minY - 15
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, app.debugDescription)
        XCTAssertEqual(profile.frame, initialProfile)
        XCTAssertEqual(edit.frame, initialEdit)
        XCTAssertEqual(name.frame.minY, initialName.minY - 17, accuracy: 1)
        XCTAssertTrue(profile.frame.contains(name.frame))
        capture("profile-hint-focused", in: app)
        let screenshot = app.screenshot().image
        let scale = screenshot.scale
        let crop = CGRect(x: profile.frame.minX * scale, y: profile.frame.minY * scale,
                          width: profile.frame.width * scale, height: profile.frame.height * scale)
        let image = try XCTUnwrap(screenshot.cgImage?.cropping(to: crop))
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let hint = try XCTUnwrap(request.results?.first { $0.topCandidates(1).first?.string == "Switch profile" })
        XCTAssertGreaterThanOrEqual(hint.boundingBox.minY * profile.frame.height, 12,
                                    "The visible hint needs breathing room above the control's bottom edge.")
        XCTAssertGreaterThanOrEqual(hint.boundingBox.height * profile.frame.height, 20,
                                    "Use readable Settings subtext rather than a tiny caption.")
        try focus(section("playback", in: app), in: app)
        XCTAssertEqual(profile.frame, initialProfile)
        XCTAssertEqual(name.frame, initialName)
        try focus(section("language", in: app), in: app)
        XCTAssertFalse(app.buttons["top-navigation-settings"].isHittable)
        capture("settings-top-navigation-scrolled-away", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(hasFocus(app.buttons["top-navigation-settings"]))
        XCTAssertEqual(profile.frame.minY, initialProfile.minY, accuracy: 1)
        capture("settings-back-restores-page-and-navigation", in: app)
        XCUIRemote.shared.press(.down)
        let reentered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isHittable == true"), object: profile
        )
        XCTAssertEqual(XCTWaiter.wait(for: [reentered], timeout: 5), .completed,
                       "Content re-entry must not restore a deep offscreen row.")
        XCTAssertEqual(profile.frame.minY, initialProfile.minY, accuracy: 1)
        capture("settings-reentered-at-top", in: app)
        #else
        throw XCTSkip("Simulator-only Settings presentation.")
        #endif
    }

    func testCompactSkipDefaultMenuAndContentExceptions() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--skip-settings-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let shared = app.buttons["Default behavior"]
        XCTAssertTrue(shared.waitForExistence(timeout: 10), app.debugDescription)
        try focus(shared, in: app)
        XCTAssertEqual(shared.value as? String, "Skip instantly")
        capture("compact-skip-TV-default-page", in: app)
        let intro = app.buttons["Intros"]
        try focus(intro, in: app)
        XCUIRemote.shared.press(.select)
        let movie = app.buttons["Movies"]
        let anime = app.buttons["Anime"]
        XCTAssertTrue(movie.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(movie.value as? String, "Skip instantly (default)")
        XCTAssertEqual(anime.value as? String, "Show skip button")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Default:")).firstMatch.exists)
        try focus(anime, in: app)
        capture("compact-skip-TV-closed", in: app)
        try focus(movie, in: app)
        XCUIRemote.shared.press(.select)
        let choices = ["Use default", "Show skip button", "Skip instantly", "Skip after", "Off"]
        for title in choices {
            XCTAssertTrue(app.cells.containing(.any, identifier: title).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        }
        for (previous, next) in zip(choices, choices.dropFirst()) {
            XCTAssertLessThan(
                app.cells.containing(.any, identifier: previous).firstMatch.frame.midY,
                app.cells.containing(.any, identifier: next).firstMatch.frame.midY
            )
        }
        XCTAssertGreaterThan(
            app.cells.containing(.any, identifier: "Off").firstMatch.frame.minY
                - app.cells.containing(.any, identifier: "Skip after").firstMatch.frame.maxY,
            app.cells.containing(.any, identifier: "Skip after").firstMatch.frame.minY
                - app.cells.containing(.any, identifier: "Skip instantly").firstMatch.frame.maxY
        )
        capture("compact-skip-TV-menu-open", in: app)
        try focus(app.cells.containing(.any, identifier: "Show skip button").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.cells.containing(.any, identifier: "Use default").firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(movie.value as? String, "Show skip button")
        XCTAssertEqual(anime.value as? String, "Show skip button")
        try focus(movie, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "Use default").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.cells.containing(.any, identifier: "Use default").firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(movie.value as? String, "Skip instantly (default)")
        try focus(movie, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "Off").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.cells.containing(.any, identifier: "Use default").firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(movie.value as? String, "Off")
        XCTAssertEqual(anime.value as? String, "Show skip button")
        try focus(movie, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "Use default").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.cells.containing(.any, identifier: "Use default").firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(movie.value as? String, "Skip instantly (default)")
        try focus(pageBack(in: app), in: app)
        XCUIRemote.shared.press(.select)
        waitForEnabled(intro)
        XCTAssertTrue(hasFocus(intro), "Back must restore the marker link.")
        #else
        throw XCTSkip("Never changes skipping preferences on a physical device.")
        #endif
    }

    func testAppNavigationEntryAndTitleStayConsistent() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { app.terminate() }
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let navigation = app.buttons["settings-page-navigation"]
        try focus(navigation, in: app)
        XCTAssertEqual(navigation.label, "App navigation")
        XCTAssertLessThan(navigation.frame.maxY, app.buttons["settings-page-customize-libraries"].frame.minY)
        capture("app-navigation-entry", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["Top Bar"].waitForExistence(timeout: 5))
        assertInlineSettingsHeader("App navigation", back: pageBack("settings-workspace-back", in: app), in: app)
        XCTAssertFalse(app.switches["detail-zoom-enabled"].exists)
        XCTAssertFalse(app.staticTexts["Zoom when opening titles"].exists)
        capture("app-navigation-page", in: app)
        try focus(app.buttons["Reset Navigation"], in: app)
        capture("app-navigation-arrangement", in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(navigation)
        XCTAssertTrue(hasFocus(navigation), "Back must restore focus to App navigation.")
        #else
        throw XCTSkip("Simulator-only navigation screenshot review.")
        #endif
    }

    func testSharedTrailerPolicyKeepsThemeMusicAndIndependentHomeAutoplay() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar", syncEnabled: false)
        defer { app.terminate() }
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-title-details"], in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-group-detail-page-hero-mode"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Trailers & theme music"].waitForExistence(timeout: 5))
        func select(_ value: String, in pickerID: String) throws {
            try focus(app.buttons[pickerID], in: app)
            XCUIRemote.shared.press(.select)
            let option = app.cells.containing(.any, identifier: value).firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
            try focus(option, in: app)
            XCUIRemote.shared.press(.select)
        }
        let trailerVolume = app.buttons["Trailer volume"]
        try focus(trailerVolume, in: app)
        let initialTrailer = try XCTUnwrap(trailerVolume.value as? String)
        XCUIRemote.shared.press(.right)
        let adjustedTrailer = try XCTUnwrap(trailerVolume.value as? String)
        XCTAssertNotEqual(adjustedTrailer, initialTrailer)
        capture("trailer-volume", in: app)
        try select("Theme music", in: "detail-background")
        let volume = app.buttons["Theme music volume"]
        XCTAssertTrue(volume.waitForExistence(timeout: 5), app.debugDescription)
        try focus(volume, in: app)
        let original = try XCTUnwrap(volume.value as? String)
        XCUIRemote.shared.press(.right)
        let adjusted = try XCTUnwrap(volume.value as? String)
        XCTAssertNotEqual(adjusted, original)
        XCTAssertEqual(trailerVolume.value as? String, adjustedTrailer)
        try select("Off", in: "trailer-sources")
        XCTAssertFalse(trailerVolume.exists)
        XCTAssertTrue(volume.exists, "Disabling trailers must not disable theme music.")
        XCTAssertEqual(volume.value as? String, adjusted)
        XCTAssertFalse(app.switches["hero-trailers"].isEnabled)
        capture("trailers-off-theme-music-on", in: app)
        try select("Server only", in: "trailer-sources")
        XCTAssertEqual(trailerVolume.value as? String, adjustedTrailer)
        XCTAssertTrue(app.switches["hero-trailers"].isEnabled)
        XCTAssertEqual(volume.value as? String, adjusted)
        try select("Trailer", in: "detail-background")
        XCTAssertFalse(volume.exists)
        capture("server-trailers-independent-autoplay", in: app)
        #else
        throw XCTSkip("Never changes detail settings on a physical device.")
        #endif
    }

    func testDetailSizingCannotBeSkippedBetweenBackAndBackground() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar", syncEnabled: false)
        defer { app.terminate() }
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-title-details"], in: app)
        XCUIRemote.shared.press(.select)
        let logo = app.buttons["Logo size"]
        let text = app.buttons["Text size"]
        let back = pageBack(in: app)
        XCTAssertTrue(logo.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(text.exists, app.debugDescription)

        func press(_ direction: XCUIRemote.Button, expecting target: XCUIElement) {
            XCUIRemote.shared.press(direction)
            let focused = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(target) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed,
                           "Vertical navigation must reach \(target.label). \(app.debugDescription)")
        }

        try focus(back, in: app)
        press(.down, expecting: logo)
        press(.down, expecting: text)
        XCUIRemote.shared.press(.down)
        let trailers = app.buttons["settings-group-detail-page-hero-mode"]
        XCTAssertTrue(hasFocus(trailers), "Down from Text size must reach Trailers & theme music.")
        do {
            try focus(trailers, in: app)
            press(.up, expecting: text)
            press(.up, expecting: logo)
            press(.up, expecting: back)
            for control in [logo, text] {
                press(.down, expecting: control)
                let original = try XCTUnwrap(control.value as? String)
                XCUIRemote.shared.press(.right)
                XCTAssertTrue(hasFocus(control), "Left/Right must still adjust without navigating.")
                XCTAssertNotEqual(control.value as? String, original)
                XCUIRemote.shared.press(.left)
                XCTAssertEqual(control.value as? String, original)
            }
            XCUIRemote.shared.press(.down)
        }
        capture("detail-size-vertical-focus", in: app)
        let labels = app.buttons["settings-group-detail-page-card-labels"]
        try focus(labels, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Cards")).firstMatch.exists)
        XCTAssertLessThan(trailers.frame.maxY, labels.frame.minY)
        capture("detail-customization-scopes", in: app)
        #else
        throw XCTSkip("Never changes detail settings on a physical device.")
        #endif
    }

    func testCustomizeLibrariesPlacesNavigationBeforeRecommendedPageSettings() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { app.terminate() }
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-customize-libraries"], in: app)
        XCUIRemote.shared.press(.select)
        let navigation = app.buttons["library-navigation-settings"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5), app.debugDescription)
        let recommended = app.staticTexts.matching(
            NSPredicate(format: "label ==[c] %@", "Recommended Page")
        ).firstMatch
        let libraries = app.staticTexts["Recommended rows"]
        let appearance = app.staticTexts.matching(
            NSPredicate(format: "label ==[c] %@", "Page appearance")
        ).firstMatch
        XCTAssertTrue(recommended.exists, app.debugDescription)
        XCTAssertTrue(libraries.exists, app.debugDescription)
        XCTAssertTrue(appearance.exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["Recommended Page Rows"].exists,
                       "This page lists libraries; row settings belong inside the selected library.")
        XCTAssertLessThan(navigation.frame.maxY, appearance.frame.minY)
        XCTAssertLessThan(appearance.frame.maxY, recommended.frame.minY)
        XCTAssertLessThan(recommended.frame.maxY, libraries.frame.minY)
        let back = pageBack(in: app)
        try focus(back, in: app)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(hasFocus(navigation), "Down from Back must reach Library Navigation before logo or row controls.")
        capture("libraries-navigation-first", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["Reset Navigation"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        waitForEnabled(navigation)
        XCTAssertTrue(hasFocus(navigation), "Returning from the tab editor must restore its originating action.")
        #else
        throw XCTSkip("Simulator-only library settings navigation review.")
        #endif
    }

    func testSharedChevronHeaderKeepsRightAlignedFocusBridge() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        try focus(section("appearance", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let link = app.buttons["settings-page-night-shift"]
        try focus(link, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["Always On"], in: app)
        XCUIRemote.shared.press(.up)
        let back = pageBack(in: app)
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(back) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed,
                       "Up from the rightmost mode must reach the shared chevron button.")
        XCTAssertEqual(back.label, "Back")
        XCTAssertLessThan(back.frame.width, back.frame.height * 2)
        capture("shared-chevron-header-right-aligned-focus", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Simulator-only shared header review.")
        #endif
    }

    func testContinueWatchingGroupsFollowArtworkAndKeepNativeFocus() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        try openCustomizeHome(in: app)
        try focus(app.buttons["home-section-home-continueWatching"], in: app)
        XCUIRemote.shared.press(.select)
        let artwork = app.buttons["continue-watching-style-portraitPosters"]
        let details = app.buttons["continue-watching-playback-details"]
        let labels = app.buttons["card-label-view-continueWatchingPortrait"]
        let merge = app.switches["home-merge-next-up"]
        let action = app.buttons["continue-watching-action"]
        try focus(artwork, in: app)
        let back = pageBack(in: app)
        assertInlineSettingsHeader("Continue Watching", back: back, in: app)
        XCTAssertEqual(back.label, "Back")
        XCTAssertLessThan(back.frame.width, back.frame.height * 2)
        capture("continue-watching-artwork-first", in: app)
        XCTAssertLessThan(artwork.frame.maxY, details.frame.minY)
        for control in [details, labels, merge, action] {
            XCUIRemote.shared.press(.down)
            let focused = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(control) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed,
                           "Down must reach \(control.identifier). \(app.debugDescription)")
        }
        XCTAssertEqual(
            app.staticTexts["continue-watching-remote-help"].label,
            "You can also press Play/Pause on your remote to play the focused item."
        )
        let mergeBefore = merge.value as? String
        let actionBefore = action.value as? String
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(action.value as? String, actionBefore)
        XCTAssertEqual(merge.value as? String, mergeBefore)
        XCTAssertTrue(hasFocus(action))
        capture("continue-watching-behavior-group", in: app)
        for control in [merge, labels, details] {
            XCUIRemote.shared.press(.up)
            let focused = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(control) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed,
                           "Up must reach \(control.identifier). \(app.debugDescription)")
        }
        try focus(back, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["home-section-home-continueWatching"].waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Never changes Home preferences on a physical device.")
        #endif
    }

    func testEpisodeCountStyleMenuKeepsWatchModeAndRetainsHiddenChoice() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        try focus(section("appearance", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-cards"], in: app)
        XCUIRemote.shared.press(.select)
        let style = app.buttons["episode-count-style"]
        let watched = app.buttons["watch-indicator-preview-watched"]
        let wasSelected = watched.isSelected
        for choice in ["Attached", "Floating"] {
            try focus(style, in: app)
            XCUIRemote.shared.press(.select)
            let option = app.cells.containing(.any, identifier: choice).firstMatch
            try focus(option, in: app)
            XCUIRemote.shared.press(.select)
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in style.value as? String == choice && self.hasFocus(style) },
                object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
            XCTAssertEqual(watched.isSelected, wasSelected)
        }
        let toggle = app.switches["unwatched-episode-count-toggle"]
        try focus(toggle, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(style.waitForNonExistence(timeout: 5))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        XCTAssertEqual(style.value as? String, "Floating")
        capture("episode-count-floating", in: app)
        #else
        throw XCTSkip("Never changes appearance preferences on a physical device.")
        #endif
    }

    func testWatchIndicatorColorRailSupportsDirectionalSelectionAndExit() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        try focus(section("appearance", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-cards"], in: app)
        XCUIRemote.shared.press(.select)
        let colors = ["white", "blue", "green", "yellow", "orange", "red", "pink", "purple"]
        let white = app.buttons["watch-indicator-color-white"]
        try focus(white, in: app)
        for (index, color) in colors.enumerated() {
            let button = app.buttons["watch-indicator-color-\(color)"]
            if index > 0 { XCUIRemote.shared.press(.right) }
            XCTAssertTrue(hasFocus(button), "Right must traverse the colour row in order.")
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(button.isSelected)
            XCTAssertTrue(hasFocus(button), "Selecting a colour must not replace its focus target.")
        }
        capture("watch-color-purple", in: app)
        XCUIRemote.shared.press(.down)
        XCTAssertFalse(hasFocus(app.buttons["watch-indicator-color-purple"]))
        try focus(white, in: app)
        XCUIRemote.shared.press(.up)
        XCTAssertFalse(hasFocus(white), "The colour row must allow returning to the indicator previews.")
        #else
        throw XCTSkip("Never changes appearance preferences on a physical device.")
        #endif
    }

    func testSwitchingFromPinnedSidebarKeepsNavigationSettingsResponsive() throws {
        try exerciseSidebarSwitch(from: "rail")
    }

    func testSwitchingFromTopBarKeepsNavigationSettingsResponsive() throws {
        try exerciseSidebarSwitch(from: "tabBar")
    }

    func testTopBarProfilePickerCogReturnsToActiveProfileSettings() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        let profile = app.buttons["settings-profile-switch"]
        XCTAssertEqual(profile.value as? String, "Alex")
        try focus(profile, in: app)
        XCUIRemote.shared.press(.select)
        let activeProfile = app.buttons.matching(NSPredicate(format: "label == %@", "Alex")).firstMatch
        let profileFocused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(activeProfile) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [profileFocused], timeout: 5), .completed, app.debugDescription)
        try openProfilePickerSettings(in: app)
        XCTAssertTrue(section("playback", in: app).waitForExistence(timeout: 10))
        XCTAssertEqual(profile.value as? String, "Alex")
        capture("profile-picker-opened-active-settings", in: app)
        XCUIRemote.shared.press(.menu)
        let navigation = settingsNavigationItem(style: "tabBar", in: app)
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(navigation) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, app.debugDescription)
        XCTAssertTrue(app.buttons["settings-section-playback"].exists)
        XCUIRemote.shared.press(.select)
        waitForCategoryFocus("playback", in: app)
        XCTAssertEqual(profile.value as? String, "Alex")
        #else
        throw XCTSkip("Never changes profile selection on a physical device.")
        #endif
    }

    func testStartupPickerCogOpensActiveProfileSettings() throws {
        #if targetEnvironment(simulator)
        let seeded = try launchSettings(style: "tabBar")
        seeded.terminate()
        let app = try launchSettings(style: "tabBar", settingsFromStartupPicker: true)
        defer { app.terminate() }
        XCTAssertEqual(app.buttons["settings-profile-switch"].value as? String, "Alex")
        try enterAndReturn("playback", in: app)
        #else
        throw XCTSkip("Never changes profile selection on a physical device.")
        #endif
    }

    func testTopBarProfileCancellationKeepsProductionNavigationResponsive() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        XCUIRemote.shared.press(.menu)
        let profile = app.buttons["top-navigation-profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        let focusedNavigation = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND hasFocus == true", "top-navigation-"
        )).firstMatch
        for _ in 0..<3 {
            if !focusedNavigation.exists { XCUIRemote.shared.press(.menu) }
            let count = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "top-navigation-"
            )).count
            for _ in 0..<count {
                if profile.hasFocus { break }
                XCUIRemote.shared.press(.left)
            }
            XCTAssertTrue(profile.hasFocus, app.debugDescription)
            XCTAssertFalse(app.buttons["profile-picker-settings"].exists)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
            XCUIRemote.shared.press(.menu)
            let returned = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in focusedNavigation.exists }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed, app.debugDescription)
            XCUIRemote.shared.press(.right)
            XCTAssertTrue(focusedNavigation.exists, app.debugDescription)
            XCUIRemote.shared.press(.left)
        }
        capture("horizontal-profile-cancel-return", in: app)
        #else
        throw XCTSkip("Never changes profile selection on a physical device.")
        #endif
    }

    private func exerciseSidebarSwitch(from style: String) throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: style)
        defer { app.terminate() }
        let navigation = app.buttons["settings-page-navigation"]
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(navigation, in: app)
        XCUIRemote.shared.press(.select)
        let choice = app.buttons["Sidebar"]
        try focus(choice, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(hasFocus(choice), "Changing chrome must preserve the focused Settings control. \(app.debugDescription)")
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(hasFocus(app.buttons["Pinned Sidebar"]), "The next directional input must work.")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(navigation.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(hasFocus(navigation), "Back must return to the Navigation action.")

        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(section("screensNavigation", in: app).waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertFalse(section("screensNavigation", in: app).exists, app.debugDescription)
        try openSettingsIfNeeded(in: app)
        try enterAndReturn("playback", in: app)
        #else
        throw XCTSkip("Never changes navigation settings on a physical device.")
        #endif
    }

    func testDeviceSetupOpensAndReturnsToICloudSettings() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { app.terminate() }
        try focus(section("syncSetup", in: app), in: app)
        XCUIRemote.shared.press(.select)
        for attempt in 1...2 {
            let setup = app.buttons.containing(.staticText, identifier: "Set Up Another Device").firstMatch
            XCTAssertTrue(setup.waitForExistence(timeout: 5), app.debugDescription)
            try focus(setup, in: app)
            XCUIRemote.shared.press(.select)
            let heading = app.staticTexts["Set up another device"]
            XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
            let disappeared = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in !heading.exists }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [disappeared], timeout: 2), .timedOut,
                           "Setup must not disappear without user input.")
            capture("device-setup-open-\(attempt)", in: app)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(setup.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(heading.exists)
        }
        #else
        throw XCTSkip("Simulator-only setup presentation review.")
        #endif
    }

    func testSettingsMenusShareWholeRowFocusAndRestoreChoices() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { capture("settings-menus-final", in: app) }
        let language = section("language", in: app)
        try focus(language, in: app)
        let menuWidth = language.frame.width
        XCTAssertGreaterThan(menuWidth, 800)
        capture("settings-language-whole-row", in: app)
        try focus(section("playback", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let audio = app.buttons["Preferred audio language"]
        try focus(audio, in: app)
        XCTAssertTrue(hasFocus(audio))
        XCTAssertEqual(audio.frame.width, menuWidth, accuracy: 1)
        XCTAssertEqual(audio.value as? String, "Original language")
        capture("settings-audio-whole-row", in: app)
        XCUIRemote.shared.press(.select)
        let device = app.cells.containing(.any, identifier: "Device language").firstMatch
        XCTAssertTrue(device.waitForExistence(timeout: 5), app.debugDescription)
        try focus(device, in: app)
        XCUIRemote.shared.press(.select)
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in audio.value as? String == "Device language" }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        XCTAssertTrue(hasFocus(audio), "Selecting a menu value must restore the full row's focus.")
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "Original language").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertEqual(audio.value as? String, "Original language")

        let separate = app.switches["Set separately for movies, TV shows & anime"]
        try focus(separate, in: app)
        XCUIRemote.shared.press(.select)
        let movies = app.buttons["Movies"]
        try focus(movies, in: app)
        XCTAssertEqual(movies.frame.width, menuWidth, accuracy: 1)
        capture("settings-audio-per-type", in: app)
        try focus(separate, in: app)
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("playback", in: app)
        try focus(section("subtitles", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let subtitles = app.buttons["Subtitle language"]
        try focus(subtitles, in: app)
        XCTAssertEqual(subtitles.frame.width, menuWidth, accuracy: 1)
        capture("settings-subtitle-whole-row", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.cells.containing(.any, identifier: "Device Default")
            .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(subtitles) }, object: nil
        )
        let restoration = XCTWaiter.wait(for: [restored], timeout: 5)
        capture("settings-subtitle-menu-return", in: app)
        XCTAssertEqual(restoration, .completed, app.debugDescription)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("subtitles", in: app)
        #else
        throw XCTSkip("Never changes language preferences on a physical device.")
        #endif
    }

    func testSettingsSectionsAndNestedPagesInTheProductionApp() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { capture("final-state", in: app) }
        let playback = section("playback", in: app)
        XCTAssertTrue(playback.isSelected, app.debugDescription)
        XCTAssertTrue(app.buttons["settings-profile-switch"].exists)
        XCTAssertTrue(app.buttons["settings-profile-edit"].exists)
        XCTAssertFalse(app.buttons["settings-group-language"].exists,
                       "Categories must not preview a second page beside the list.")
        assertCenteredSettingsColumn(in: app)
        capture("01-playback", in: app)
        XCTAssertFalse(section("general", in: app).exists)
        XCTAssertEqual(section("customizeHome", in: app).label, "Customize Home")
        XCTAssertFalse(app.buttons["settings-page-theme"].exists)
        let profileRows = ["playback", "subtitles", "trailersAndMusic", "liveTV", "appearance",
                           "customizeHome", "screensNavigation", "language", "myLibraries", "integrations", "seerr"]
            .map { section($0, in: app) }
        XCTAssertTrue(profileRows.allSatisfy(\.exists), app.debugDescription)
        let positions = profileRows.map(\.frame.minY)
        XCTAssertEqual(positions, positions.sorted())
        try enterAndReturn("playback", in: app)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(section("subtitles", in: app).isSelected, app.debugDescription)

        for (index, name) in [
            "subtitles", "trailersAndMusic", "liveTV", "appearance", "customizeHome", "screensNavigation",
            "myLibraries", "integrations", "seerr", "profile", "topShelf", "parentalPIN", "syncSetup", "metadata", "help"
        ].enumerated() {
            let target = section(name, in: app)
            XCTAssertTrue(target.exists, "Missing Settings section: \(name)")
            try focus(target, in: app)
            XCTAssertTrue(hasFocus(target))
            capture(String(format: "%02d-%@", index + 2, name), in: app)
            try enterAndReturn(name, in: app, usingRight: index.isMultiple(of: 2))
        }
        try focus(section("playback", in: app), in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Autoplay & Up Next"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["settings-page-subtitles"].exists)
        XCTAssertFalse(app.staticTexts["Show subtitles"].exists)
        capture("19-playback-entered", in: app)
        let headingKeyline = app.staticTexts["Autoplay & Up Next"].frame.minX
        for label in [
            "Autoplay next episode", "Autoplay next playlist item", "Show Up Next card"
        ] {
            let text = app.staticTexts[label].firstMatch
            XCTAssertTrue(text.exists, label)
            XCTAssertEqual(text.frame.minX, headingKeyline, accuracy: 1,
                           "\(label) must share the section-heading keyline.")
        }
        let helper = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "How Plozz picks the audio language")
        ).firstMatch
        XCTAssertFalse(helper.exists)
        XCTAssertFalse(section("screensNavigation", in: app).exists, app.debugDescription)
        XCUIRemote.shared.press(.menu)
        try focus(section("subtitles", in: app), in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Show subtitles"].waitForExistence(timeout: 5), app.debugDescription)
        capture("20-subtitles", in: app)
        let style = app.buttons["Customize subtitle style"]
        try focus(style, in: app)
        capture("subtitles-lower", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "Back"))
            .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        capture("subtitle-style", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(style.waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("subtitles", in: app)
        #else
        throw XCTSkip("Never seeds or changes settings on a physical device.")
        #endif
    }

    func testLanguageOpensItsPickerDirectlyAndKeepsFeedbackReachable() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        let language = section("language", in: app)
        try focus(language, in: app)
        if language.value as? String != "System", language.value as? String != "English" {
            XCUIRemote.shared.press(.select)
            try focus(app.cells.containing(.any, identifier: "English").firstMatch, in: app)
            XCUIRemote.shared.press(.select)
            try focus(language, in: app)
        }
        capture("language-row", in: app)
        XCTAssertEqual(language.label, "Language")
        let originalValue = try XCTUnwrap(language.value as? String)
        XCTAssertTrue(originalValue.contains("System") || originalValue.contains("English"), originalValue)
        let originalOption = originalValue.contains("System") ? "System" : "English"
        XCTAssertLessThanOrEqual(language.frame.height, 80)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.cells.containing(.any, identifier: "English").firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["settings-category-back"].exists)
        capture("language-picker", in: app)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("language", in: app)

        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "Français").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        let updated = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                language.exists && (language.value as? String)?.contains("Français") == true
            }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
        try focus(language, in: app)
        XCUIRemote.shared.press(.select)
        let feedback = app.cells.containing(.any, identifier: "settings-language-feedback").firstMatch
        for _ in 0..<50 where !feedback.exists { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(feedback.waitForExistence(timeout: 5), app.debugDescription)
        try focus(feedback, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-language-feedback-close"].waitForExistence(timeout: 5), app.debugDescription)
        capture("language-feedback", in: app)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("language", in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.cells.containing(.any, identifier: "English").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        if originalOption == "System" {
            try focus(language, in: app)
            XCUIRemote.shared.press(.select)
            try focus(app.cells.containing(.any, identifier: "System").firstMatch, in: app)
            XCUIRemote.shared.press(.select)
        }
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        XCTAssertEqual(language.value as? String, originalValue)
        try focus(section("playback", in: app), in: app)
        #else
        throw XCTSkip("Never changes language on a physical device.")
        #endif
    }

    func testCompactAboutRemainsAtSettingsRoot() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(syncEnabled: false)
        XCTAssertTrue(section("screensNavigation", in: app).exists)
        let trackerSummary = section("integrations", in: app).staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Trakt, Simkl,", "AniList, MyAnimeList, Last.fm")
        ).firstMatch
        XCTAssertTrue(trackerSummary.exists)
        XCTAssertFalse(section("about", in: app).exists)
        let version = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Version ")).firstMatch
        try focus(version, in: app)
        let introduction = app.staticTexts["Bring all of your media together into one unified experience."]
        let tagline = app.staticTexts["Free forever and open source."]
        XCTAssertTrue(tagline.exists)
        XCTAssertEqual(tagline.frame.minX, introduction.frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(tagline.frame.minY, introduction.frame.maxY - 1)
        capture("about-version-focused", in: app)
        let privacy = app.buttons["Privacy Policy"]
        try focus(privacy, in: app)
        capture("about-privacy-focused", in: app)
        let attributions = app.buttons["Attributions"]
        try focus(attributions, in: app)
        capture("about-inline", in: app)
        let discord = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Scan to join the Plozz Discord community")
        ).firstMatch
        let github = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Scan to view the Plozz GitHub repository")
        ).firstMatch
        XCTAssertTrue(discord.exists)
        XCTAssertTrue(github.exists)
        // Community cards share the panel's outer edges and sit 12 points below it.
        XCTAssertEqual(discord.frame.minY - 12 - privacy.frame.maxY,
                       privacy.frame.minX - discord.frame.minX, accuracy: 1)
        XCTAssertLessThanOrEqual(discord.frame.minY - version.frame.minY, 400,
                                 "About should remain a compact root summary.")
        XCTAssertEqual(discord.frame.minY, github.frame.minY, accuracy: 1)
        XCTAssertEqual(discord.frame.height, github.frame.height, accuracy: 1)
        XCTAssertEqual(discord.frame.width, github.frame.width, accuracy: 1)
        XCTAssertLessThanOrEqual(github.frame.height, 180, "The QR code must not wrap below its caption.")
        XCUIRemote.shared.press(.select)
        let back = pageBack("settings-category-back", in: app)
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        assertInlineSettingsHeader("Attributions", back: back, in: app)
        XCUIRemote.shared.press(.menu)
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(attributions) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed)
        try focus(section("playback", in: app), in: app)
        #else
        throw XCTSkip("Never seeds or changes settings on a physical device.")
        #endif
    }

    func testAppearancePagesAndNavigationStyleChanges() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { capture("appearance-final-state", in: app) }
        try focus(section("appearance", in: app), in: app)
        XCUIRemote.shared.press(.select)
        assertInlineSettingsHeader("Appearance", back: pageBack("settings-category-back", in: app), in: app)
        for id in ["theme", "cards", "artwork", "night-shift"] {
            XCTAssertTrue(app.buttons["settings-page-\(id)"].exists)
        }
        for id in ["display-size", "navigation", "music-player", "title-details", "customize-home", "spoilers"] {
            XCTAssertFalse(app.buttons["settings-page-\(id)"].exists)
        }
        let cards = app.buttons["settings-page-cards"]
        let artwork = app.buttons["settings-page-artwork"]
        XCTAssertEqual(artwork.frame.minY - cards.frame.maxY, 8, accuracy: 1)
        let theme = app.buttons["settings-page-theme"]
        XCTAssertTrue(theme.waitForExistence(timeout: 5), app.debugDescription)
        try focus(theme, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Gradient Backgrounds"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Liquid Glass")).firstMatch.exists,
                      app.debugDescription)
        capture("theme", in: app)
        assertCenteredSettingsColumn(in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(theme)
        try focus(app.buttons["settings-page-artwork"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["artwork-customization"].waitForExistence(timeout: 5))
        capture("artwork", in: app)
        try focus(app.buttons["artwork-customization"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["view-customization-back"].waitForExistence(timeout: 5), app.debugDescription)
        assertInlineSettingsHeader("Artwork by view", back: pageBack("view-customization-back", in: app), in: app)
        capture("artwork-customization", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["artwork-customization"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        try focus(app.buttons["settings-page-cards"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["Default"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["DISPLAY SIZE"].waitForExistence(timeout: 5), app.debugDescription)
        let cardHeadings = ["Labels", "Watch indicators", "Focus", "Style", "Display Size"].map {
            app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", $0)).firstMatch
        }
        XCTAssertTrue(cardHeadings.allSatisfy(\.exists))
        let cardPositions = cardHeadings.map(\.frame.minY)
        XCTAssertEqual(cardPositions, cardPositions.sorted(), "Display Size must be the final Cards group.")
        capture("cards-top", in: app)
        try focus(app.buttons["Default"], in: app)
        capture("display-size", in: app)
        XCTAssertTrue(app.buttons["card-label-customization"].waitForExistence(timeout: 5))
        capture("cards", in: app)
        try focus(app.buttons["card-label-customization"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["view-customization-back"].waitForExistence(timeout: 5), app.debugDescription)
        assertInlineSettingsHeader("Customize labels", back: pageBack("view-customization-back", in: app), in: app)
        capture("card-label-customization", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["card-label-customization"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        for (page, heading) in [("night-shift", "Circadian Mode")] {
            let link = app.buttons["settings-page-\(page)"]
            try focus(link, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts[heading].waitForExistence(timeout: 5), app.debugDescription)
            capture(page, in: app)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        }
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("appearance", in: app)
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        assertInlineSettingsHeader("Screens & Navigation", back: pageBack("settings-category-back", in: app), in: app)
        XCTAssertFalse(app.buttons["settings-page-customize-home"].exists)
        for id in ["customize-libraries", "navigation", "title-details", "music-player"] {
            XCTAssertTrue(app.buttons["settings-page-\(id)"].exists)
        }
        XCTAssertFalse(app.buttons["settings-page-cards"].exists)
        XCTAssertFalse(app.buttons["settings-page-all-screens"].exists)
        XCTAssertFalse(app.staticTexts["Customize individual screens"].exists)
        XCTAssertFalse(app.switches["settings-group-content-ratings"].exists)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("screensNavigation", in: app)
        try focus(section("allScreens", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let ratings = app.switches["settings-group-content-ratings"]
        XCTAssertTrue(ratings.waitForExistence(timeout: 5))
        try focus(ratings, in: app)
        capture("content-ratings-focused", in: app)
        let ratingValue = ratings.value as? String
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(ratings.value as? String, ratingValue)
        XCTAssertTrue(app.staticTexts["Spoiler Protection"].exists, "Toggling must not navigate away.")
        capture("content-ratings-off", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertFalse(app.buttons["settings-page-spoilers"].exists)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("allScreens", in: app)
        try openCustomizeHome(in: app)
        XCTAssertTrue(app.buttons["home-section-hero"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["home-customize-labels"].exists)
        let filtering = app.buttons["home-filtering-settings"]
        XCTAssertTrue(filtering.exists)
        try focus(filtering, in: app)
        XCUIRemote.shared.press(.select)
        let recentlyAdded = app.switches["home-hide-watched-recently-added"]
        let heroFiltering = app.switches["hero-hide-watched"]
        XCTAssertTrue(recentlyAdded.waitForExistence(timeout: 5))
        XCTAssertTrue(heroFiltering.exists)
        try focus(recentlyAdded, in: app)
        let originalRecent = recentlyAdded.value as? String
        let originalHero = heroFiltering.value as? String
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(recentlyAdded.value as? String, originalRecent)
        XCTAssertEqual(heroFiltering.value as? String, originalHero)
        XCUIRemote.shared.press(.select)
        capture("home-filtering", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(filtering.waitForExistence(timeout: 5))
        capture("customize-home", in: app)
        assertCenteredSettingsColumn(in: app)
        try focus(app.buttons["home-section-home-continueWatching"], in: app)
        XCUIRemote.shared.press(.select)
        capture("home-rows", in: app)
        assertCenteredSettingsColumn(in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(app.buttons["home-section-home-continueWatching"])
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("customizeHome", in: app)
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-navigation"], in: app)
        XCUIRemote.shared.press(.select)
        for style in ["Top Bar", "Sidebar", "Pinned Sidebar"] {
            let choice = app.buttons[style]
            XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
            try focus(choice, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts["Prevent Accidental Exit"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(section("screensNavigation", in: app).exists)
            capture("navigation-\(style)", in: app)
        }
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["settings-page-navigation"].waitForExistence(timeout: 5), app.debugDescription)
        for (page, heading) in [
            ("music-player", "Music player"),
            ("title-details", "Movie & show details")
        ] {
            let link = app.buttons["settings-page-\(page)"]
            try focus(link, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts[heading].waitForExistence(timeout: 5), app.debugDescription)
            if page == "title-details" {
                for title in ["Episode browser", "Related titles", "Extras"] {
                    let labels = app.buttons.matching(identifier: "settings-group-detail-page-card-labels")
                        .matching(NSPredicate(format: "label == %@", title)).firstMatch
                    try focus(labels, in: app)
                    let value = labels.value as? String
                    XCUIRemote.shared.press(.select)
                    XCTAssertNotEqual(labels.value as? String, value)
                }
            }
            capture(page, in: app)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
        }
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("screensNavigation", in: app)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testPinnedSettingsRootKeepsNavigationAndAppliesTopBarAfterExit() throws {
        try assertSettingsNavigationLifecycle(style: "rail", nextStyle: "tabBar", choice: "Top Bar")
    }

    func testRightFromPinnedSettingsReturnsToVisibleSettingsContent() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "rail", diagnostics: true, syncEnabled: false)
        defer { app.terminate() }
        let playback = section("playback", in: app)
        let rail = settingsNavigationItem(style: "rail", in: app)
        XCUIRemote.shared.press(.menu)
        let railFocused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.hasFocus(rail)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [railFocused], timeout: 5), .completed, app.debugDescription)
        XCTAssertTrue(playback.exists)
        XCUIRemote.shared.press(.right)
        waitForCategoryFocus("playback", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-category-back"].waitForExistence(timeout: 5), app.debugDescription)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testReenteringPinnedSettingsAfterLeavingADeepCategoryHasFocusableContent() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "rail", diagnostics: true, syncEnabled: false)
        defer { app.terminate() }
        try focus(section("help", in: app), in: app)
        XCUIRemote.shared.press(.menu)
        let settings = settingsNavigationItem(style: "rail", in: app)
        let railFocused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.hasFocus(settings)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [railFocused], timeout: 5), .completed, app.debugDescription)
        XCUIRemote.shared.press(.menu)
        let home = app.buttons.matching(NSPredicate(format: "label == %@", "Home")).firstMatch
        let homeFocused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.hasFocus(home)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [homeFocused], timeout: 5), .completed, app.debugDescription)
        try focus(settings, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-profile-switch"].waitForExistence(timeout: 5), app.debugDescription)
        if hasFocus(settings) { XCUIRemote.shared.press(.right) }
        waitForCategoryFocus("help", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-category-back"].waitForExistence(timeout: 5), app.debugDescription)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testTopBarSettingsRootKeepsNavigationAndAppliesSidebarAfterExit() throws {
        try assertSettingsNavigationLifecycle(style: "tabBar", nextStyle: "sidebar", choice: "Sidebar")
    }

    func testSidebarSettingsRootKeepsNavigationAndAppliesPinnedAfterExit() throws {
        try assertSettingsNavigationLifecycle(style: "sidebar", nextStyle: "rail", choice: "Pinned Sidebar")
    }

    func testTopBarReturnsToDeepSettingsCategoryWithoutScrollingToLibraries() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { app.terminate() }
        for route in ["profile", "help", "profile"] {
            let origin = section(route, in: app)
            try focus(origin, in: app)
            XCTAssertTrue(origin.isSelected)
            XCTAssertFalse(try settingsNavigationIsVisible(style: "tabBar", in: app))
            let originY = origin.frame.minY
            capture("deep-settings-before-\(route)", in: app)
            XCUIRemote.shared.press(.select)
            let back = app.buttons["settings-category-back"]
            let entered = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(back) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [entered], timeout: 5), .completed, app.debugDescription)
            XCUIRemote.shared.press(.menu)
            waitForCategoryFocus(route, in: app)
            XCTAssertEqual(origin.frame.minY, originY, accuracy: 1,
                           "Back must preserve the scrolled category's position.")
            XCTAssertFalse(try settingsNavigationIsVisible(style: "tabBar", in: app))
            XCTAssertFalse(hasFocus(section("myLibraries", in: app)))
            capture("deep-settings-return-\(route)", in: app)
        }
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testScreenDestinationsAndIndependentHomeFiltering() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "sidebar")
        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        for (id, label) in [
            ("navigation", "App navigation"),
            ("customize-libraries", "Libraries"),
            ("title-details", "Movie & show details"), ("music-player", "Music player")
        ] {
            let link = app.buttons["settings-page-\(id)"]
            XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(link.label, label)
        }
        XCTAssertFalse(app.switches["settings-group-content-ratings"].exists)
        XCTAssertFalse(app.buttons["settings-page-all-screens"].exists)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("screensNavigation", in: app)
        try focus(section("allScreens", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let ratings = app.switches["settings-group-content-ratings"]
        XCTAssertTrue(ratings.waitForExistence(timeout: 5))
        try focus(ratings, in: app)
        let initialRatings = ratings.value as? String
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(ratings.value as? String, initialRatings)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Spoiler Protection"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings-page-spoilers"].exists)
        let spoilers = app.switches.matching(NSPredicate(
            format: "label CONTAINS %@", "Hide spoilers for unwatched episodes"
        )).firstMatch
        XCTAssertTrue(spoilers.exists)
        try focus(spoilers, in: app)
        let initialSpoilers = spoilers.value as? String
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(spoilers.value as? String, initialSpoilers)
        XCTAssertEqual(ratings.value as? String, initialRatings)
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("allScreens", in: app)
        try openCustomizeHome(in: app)
        let filtering = app.buttons["home-filtering-settings"]
        XCTAssertTrue(filtering.waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["home-hide-watched-recently-added"].exists)
        try focus(filtering, in: app)
        XCUIRemote.shared.press(.select)
        let recent = app.switches["home-hide-watched-recently-added"]
        let hero = app.switches["hero-hide-watched"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        XCTAssertTrue(hero.exists)
        let initialRecent = recent.value as? String
        let initialHero = hero.value as? String
        try focus(recent, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(recent.value as? String, initialRecent)
        XCTAssertEqual(hero.value as? String, initialHero)
        XCUIRemote.shared.press(.select)
        try focus(hero, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(hero.value as? String, initialHero)
        XCTAssertEqual(recent.value as? String, initialRecent)
        XCUIRemote.shared.press(.select)
        capture("home-filtering-navigation", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(filtering.waitForExistence(timeout: 5))
        assertHomeRows(in: app)
        XCTAssertFalse(app.switches["home-hide-watched-recently-added"].exists)
        #else
        throw XCTSkip("Simulator-only settings navigation.")
        #endif
    }

    private func assertSettingsNavigationLifecycle(style: String, nextStyle: String, choice: String) throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: style)
        defer { app.terminate() }
        let navigation = settingsNavigationItem(style: style, in: app)
        let initialRootTop = app.buttons["settings-profile-switch"].frame.minY
        capture("root-navigation-\(style)", in: app)
        XCTAssertTrue(try settingsNavigationIsVisible(style: style, in: app),
                      "Root Settings keeps its navigation affordance visible.")
        if style == "tabBar" {
            XCTAssertGreaterThanOrEqual(
                app.buttons["settings-profile-switch"].frame.minY, navigation.frame.maxY + 16,
                "Settings foreground must clear the top navigation."
            )
        }
        let origin = section("screensNavigation", in: app)
        try focus(origin, in: app)
        var originY = origin.frame.minY
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let y = origin.frame.minY
            defer { originY = y }
            return y == originY && origin.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
        let expectsNavigationOnReturn = try settingsNavigationIsVisible(style: style, in: app)
        XCUIRemote.shared.press(.select)
        let page = app.buttons["settings-page-navigation"]
        try focus(page, in: app)
        capture("category-navigation-hidden-\(style)", in: app)
        XCTAssertFalse(try settingsNavigationIsVisible(style: style, in: app), "Categories hide app navigation.")
        assertCenteredSettingsColumn(in: app)
        XCUIRemote.shared.press(.select)
        let option = app.buttons[choice]
        try focus(option, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(hasFocus(option), "Changing style must not recreate or steal focus from its picker.")
        XCTAssertFalse(try settingsNavigationIsVisible(style: style, in: app), "Nested Settings pages keep navigation hidden.")
        capture("nested-navigation-hidden-\(style)", in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(page)
        XCTAssertTrue(hasFocus(page), "Back must restore the originating Settings row.")
        XCTAssertFalse(try settingsNavigationIsVisible(style: style, in: app))
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("screensNavigation", in: app)
        XCTAssertEqual(origin.frame.minY, originY, accuracy: 1)
        XCTAssertEqual(try settingsNavigationIsVisible(style: style, in: app), expectsNavigationOnReturn,
                       "Root return must preserve navigation at the original scroll position.")
        capture("root-navigation-return-\(style)", in: app)
        let rootEntryAfterBack = style == "tabBar"
            && app.buttons["settings-profile-switch"].frame.minY < initialRootTop - 1
            ? "playback" : "screensNavigation"
        if style == "sidebar", !expectsNavigationOnReturn {
            XCUIRemote.shared.press(.menu)
            let returnedToTop = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                abs(app.buttons["settings-profile-switch"].frame.minY - initialRootTop) <= 1
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [returnedToTop], timeout: 5), .completed, app.debugDescription)
            XCTAssertTrue(try settingsNavigationIsVisible(style: style, in: app))
        }
        XCUIRemote.shared.press(.menu)
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(navigation) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, app.debugDescription)
        if style == "tabBar" {
            XCTAssertTrue(navigation.isHittable)
            XCTAssertEqual(app.buttons["settings-profile-switch"].frame.minY, initialRootTop, accuracy: 1)
        }
        XCTAssertTrue(app.buttons["settings-section-screensNavigation"].exists,
                      "Root Back focuses app navigation instead of dismissing Settings.")
        XCUIRemote.shared.press(.select)
        if style == "sidebar" {
            // Same-tab reentry may select the first action or restore the row. Back
            // from a subpage must restore the exact row.
            let entered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                self.hasFocus(self.section("screensNavigation", in: app))
                    || self.hasFocus(app.buttons["settings-profile-switch"])
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [entered], timeout: 5), .completed, app.debugDescription)
        } else {
            waitForCategoryFocus(rootEntryAfterBack, in: app)
        }
        XCUIRemote.shared.press(.menu)
        XCUIRemote.shared.press(style == "tabBar" ? .left : .up)
        XCUIRemote.shared.press(.select)
        let leftSettings = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !app.buttons["settings-section-screensNavigation"].exists },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [leftSettings], timeout: 5), .completed, app.debugDescription)
        try openSettingsIfNeeded(in: app)
        XCTAssertTrue(try settingsNavigationIsVisible(style: nextStyle, in: app),
                      "The saved navigation style takes effect after leaving Settings.")
        capture("root-navigation-new-\(nextStyle)", in: app)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    private func settingsNavigationItem(style: String, in app: XCUIApplication) -> XCUIElement {
        if style == "tabBar" { return app.buttons["top-navigation-settings"] }
        if style == "sidebar" {
            return app.collectionViews["Sidebar"].cells.containing(.button, identifier: "gearshape.fill").firstMatch
        }
        return app.buttons.matching(NSPredicate(format: "label == %@", "Settings")).firstMatch
    }

    private func settingsNavigationIsVisible(style: String, in app: XCUIApplication) throws -> Bool {
        if style == "sidebar" {
            return try app.screenshot().showsNativeSidebar(in: app.frame)
        }
        let item = settingsNavigationItem(style: style, in: app)
        return item.exists && item.isHittable
    }

    func testRootCategoriesOnlyStaySelectedWhileFocused() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { app.terminate() }
        let playback = section("playback", in: app)
        for identifier in ["settings-profile-switch", "settings-profile-edit"] {
            try focus(playback, in: app)
            XCTAssertTrue(playback.isSelected)
            try focus(app.buttons[identifier], in: app)
            XCTAssertFalse(playback.isSelected, "Remembering Playback for Back must not keep it highlighted.")
            capture("selection-\(identifier)", in: app)
        }
        try focus(playback, in: app)
        try enterAndReturn("playback", in: app)
        XCTAssertTrue(playback.isSelected)

        let language = section("language", in: app)
        try focus(language, in: app)
        XCTAssertTrue(language.isSelected)
        try focus(app.buttons["settings-profile-switch"], in: app)
        XCTAssertFalse(language.isSelected, "Native menu rows must release their selected state too.")

        let help = section("help", in: app)
        try focus(help, in: app)
        try enterAndReturn("help", in: app)
        XCTAssertTrue(help.isSelected)
        try focus(app.buttons.containing(.staticText, identifier: "Attributions").firstMatch, in: app)
        XCTAssertFalse(help.isSelected)
        XCTAssertFalse(playback.isSelected)
        capture("selection-after-help", in: app)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testProfileEditorAndSwitcherShareTheWorkspace() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        try focus(app.buttons["settings-profile-edit"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["How this profile looks, and who can open it."].waitForExistence(timeout: 5))
        capture("profile-edit", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(section("playback", in: app).waitForExistence(timeout: 5))
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in app.buttons["settings-profile-switch"].isEnabled }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed, app.debugDescription)
        try focus(app.buttons["settings-profile-switch"], in: app)
        capture("profile-switch-ready", in: app)
        XCUIRemote.shared.press(.select)
        let sam = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", "Sam")).firstMatch
        XCTAssertTrue(sam.waitForExistence(timeout: 5), app.debugDescription)
        capture("profile-switcher", in: app)
        try focus(sam, in: app)
        XCUIRemote.shared.press(.select)
        try openSettingsIfNeeded(in: app)
        XCTAssertEqual(app.buttons["settings-profile-switch"].value as? String, "Sam")
        XCTAssertTrue(section("playback", in: app).isSelected)
        capture("profile-switched", in: app)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testProfileAppearanceAndPINUseFullWidthDestinations() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        try focus(app.buttons["settings-profile-edit"], in: app)
        XCUIRemote.shared.press(.select)
        let appearance = app.buttons["profile.appearance"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 5), app.debugDescription)
        try focus(appearance, in: app)
        XCUIRemote.shared.press(.select)
        let heading = app.staticTexts["Edit Profile"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(heading.frame.height, 90, "The editor heading must stay on one line.")
        XCTAssertGreaterThan(heading.frame.width, 200)
        let done = app.buttons["Done"]
        let back = pageBack("settings-workspace-back", in: app)
        let revert = app.buttons["Revert All Changes"]
        for action in [back, revert] {
            XCTAssertEqual(action.frame.midY, done.frame.midY, accuracy: 1,
                           "All profile editor actions must share one center-aligned row.")
        }
        XCTAssertTrue(app.textFields["profile-name-input"].exists)
        XCTAssertFalse(revert.isEnabled)
        XCUIRemote.shared.press(.right)
        try focus(done, in: app)
        XCTAssertTrue(app.frame.contains(done.frame), "The editor actions must fit on screen.")
        capture("profile-appearance-full-width", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(appearance.waitForExistence(timeout: 5), app.debugDescription)
        let lock = app.buttons["profile.lock"]
        try focus(lock, in: app)
        XCUIRemote.shared.press(.select)
        let pinTitle = app.staticTexts["pin-entry-title"]
        XCTAssertTrue(pinTitle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThan(pinTitle.frame.minX, app.frame.midX - 400,
                          "PIN prose must start in the left half of a centered two-column composition.")
        try focus(app.buttons["1"], in: app)
        capture("profile-lock-full-width", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(lock.waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(section("playback", in: app).waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testKidsSettingsRequirePINOnlyWhenConfigured() throws {
        #if targetEnvironment(simulator)
        for mode in ["no-pin", "pin"] {
            let app = try launchSettings(profile: "Sam", kids: mode)
            XCTAssertFalse(section("servers", in: app).exists)
            XCTAssertFalse(section("metadata", in: app).exists)
            capture("kids-\(mode)", in: app)
            for personal in ["appearance", "customizeHome", "screensNavigation", "language"] {
                XCTAssertTrue(section(personal, in: app).exists)
            }
            for household in ["metadata", "servers", "profile", "parentalPIN", "seerr", "syncSetup"] {
                XCTAssertFalse(section(household, in: app).exists)
            }
            try focus(section("screensNavigation", in: app), in: app)
            try enterAndReturn("screensNavigation", in: app)
            try focus(section("myLibraries", in: app), in: app)
            XCUIRemote.shared.press(.select)
            if mode == "pin" {
                XCTAssertTrue(app.buttons["1"].waitForExistence(timeout: 5), app.debugDescription)
                let keypadFocused = XCTNSPredicateExpectation(
                    predicate: NSPredicate { _, _ in self.hasFocus(app.buttons["1"]) }, object: nil
                )
                XCTAssertEqual(XCTWaiter.wait(for: [keypadFocused], timeout: 5), .completed,
                               "The PIN page must take native focus before Menu can cancel it.")
                capture("kids-pin-required", in: app)
                XCUIRemote.shared.press(.menu)
                waitForCategoryFocus("myLibraries", in: app)
                XCUIRemote.shared.press(.select)
                for digit in ["1", "2", "3", "4"] {
                    try focus(app.buttons[digit], in: app)
                    XCUIRemote.shared.press(.select)
                }
                let unlocked = XCTNSPredicateExpectation(
                    predicate: NSPredicate { _, _ in !app.buttons["1"].exists }, object: nil
                )
                XCTAssertEqual(XCTWaiter.wait(for: [unlocked], timeout: 5), .completed, app.debugDescription)
                XCTAssertTrue(app.buttons["sources-back"].waitForExistence(timeout: 5), "Unlock must stay in Sources.")
                XCTAssertFalse(section("myLibraries", in: app).exists)
                capture("kids-unlocked", in: app)
            } else {
                XCTAssertTrue(app.buttons["sources-back"].waitForExistence(timeout: 5))
            }
            XCTAssertFalse(section("metadata", in: app).exists)
            XCTAssertFalse(section("servers", in: app).exists)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(section("playback", in: app).waitForExistence(timeout: 5))
            XCTAssertFalse(section("metadata", in: app).exists)
            XCTAssertFalse(section("servers", in: app).exists)
            app.terminate()
        }
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testWatchStatusShowsExperimentalLabelAndMovesFocusBetweenSwitches() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar", syncEnabled: false)
        try focus(section("integrations", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let toggle = app.switches.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Use only trackers for watch history"
        )).firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
        try focus(toggle, in: app)
        XCTAssertTrue(toggle.label.contains("Experimental"), toggle.label)
        capture("tracker-only-experimental", in: app)

        let sync = app.switches["Sync across servers"]
        XCTAssertTrue(sync.exists, app.debugDescription)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(sync.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        capture("sync-across-servers-focused", in: app)
        XCUIRemote.shared.press(.up)
        XCTAssertTrue(toggle.wait(for: \.hasFocus, toEqual: true, timeout: 3), app.debugDescription)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testTrackersHideUnreleasedWetrakr() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        try focus(section("integrations", in: app), in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-page-trakt"].waitForExistence(timeout: 5), app.debugDescription)
        for tracker in ["trakt", "simkl", "anilist", "mal", "lastfm"] {
            XCTAssertTrue(app.buttons["settings-page-\(tracker)"].exists, app.debugDescription)
        }
        XCTAssertFalse(app.buttons["settings-page-wetrakr"].exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["WeTrakr"].exists, app.debugDescription)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testPlaybackLiveTVAndTrackerChildPages() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        for (category, pages) in [
            ("playback", []),
            ("liveTV", ["sources", "hidden-channels"]),
            ("integrations", ["trakt", "simkl", "anilist", "mal", "lastfm"])
        ] {
            try focus(section(category, in: app), in: app)
            XCUIRemote.shared.press(.select)
            if category == "playback" {
                let enabled = app.switches["Skip intros, credits & more"]
                XCTAssertTrue(enabled.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertFalse(app.buttons["settings-page-skip-intros-mode"].exists)
                XCTAssertFalse(app.switches["Set each marker separately"].exists)
                let customize = app.buttons["Customize"]
                XCTAssertTrue(customize.exists, app.debugDescription)
                try focus(customize, in: app)
                XCTAssertFalse(app.switches["Use community markers"].exists, "Customization belongs on the child page.")
                capture("playback-inline-skip-controls", in: app)
            }
            for page in pages {
                let link = app.buttons["settings-page-\(page)"]
                XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
                try focus(link, in: app)
                XCUIRemote.shared.press(.select)
                XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", "Back"))
                    .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
                capture("child-\(page)", in: app)
                XCUIRemote.shared.press(.menu)
                XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
            }
            for _ in 0..<9 { XCUIRemote.shared.press(.down) }
            capture("lower-\(category)", in: app)
            XCUIRemote.shared.press(.menu)
        }
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testUninstrumentedSettingsEntry() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(diagnostics: false)
        try enterAndReturn("playback", in: app)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testRowStyleShowsShowcaseFirstAndEditsRatingsInline() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--view-customization-fixture", "--preview-row-style", "--preview-ratings-off",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        defer { app.terminate() }
        let showcase = app.buttons["home-rows-showcase"]
        let classic = app.buttons["home-rows-classic"]
        XCTAssertTrue(showcase.waitForExistence(timeout: 5))
        XCTAssertLessThan(showcase.frame.minX, classic.frame.minX)
        XCTAssertTrue(showcase.isSelected)
        let ratings = app.switches["hero-ratings"]
        let age = app.switches["hero-common-sense-age"]
        XCTAssertTrue(ratings.exists)
        XCTAssertFalse(app.buttons["hero-settings-ratings"].exists)
        XCTAssertFalse(age.exists)
        try focus(ratings, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(age.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Rating sources"].exists)
        XCTAssertTrue(showcase.exists, "Editing ratings must stay on the Row style page.")
        try focus(classic, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertFalse(ratings.exists)
        try focus(showcase, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(age.waitForExistence(timeout: 5), "Changing row style must preserve ratings.")
        try focus(ratings, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(age.waitForNonExistence(timeout: 5))
        XCTAssertTrue(showcase.exists)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testHomeSectionEditorKeepsHeroFixedAndUsesNativeBack() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        defer { app.terminate() }
        try openCustomizeHome(in: app)
        let hero = app.buttons["home-section-hero"]
        XCTAssertTrue(hero.waitForExistence(timeout: 5), app.debugDescription)
        try focus(hero, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Hero"].waitForExistence(timeout: 5))
        let heroOn = app.buttons["home-hero-on"]
        let heroOff = app.buttons["home-hero-off"]
        XCTAssertTrue(heroOn.waitForExistence(timeout: 5))
        XCTAssertTrue(heroOff.exists)
        XCTAssertEqual(heroOn.label, "On")
        XCTAssertEqual(heroOff.label, "Off")
        try focus(heroOff, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(heroOff.isSelected)
        XCTAssertFalse(heroOn.isSelected)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(hero)
        XCTAssertEqual(hero.label, "Hero")
        XCTAssertEqual(hero.value as? String, "Off")
        let rows = app.buttons["home-row-style"]
        try focus(rows, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["home-rows-classic"], in: app)
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(hero)
        XCTAssertEqual(rows.value as? String, "Classic")
        XCTAssertEqual(hero.value as? String, "Off")
        XCTAssertFalse(app.staticTexts["Pinned at top"].exists)
        try focus(hero, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(heroOff.isSelected)
        try focus(heroOn, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(heroOn.isSelected)
        XCTAssertFalse(heroOff.isSelected)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(hero)
        XCTAssertEqual(hero.label, "Hero")
        XCTAssertEqual(hero.value as? String, "On")
        XCTAssertEqual(rows.value as? String, "Classic")
        XCTAssertFalse(app.staticTexts["Pinned at top"].exists)
        capture("home-hero-pin", in: app)
        let reorder = app.buttons["home-section-reorder"]
        let preset = app.buttons["home-row-preset"]
        XCTAssertGreaterThanOrEqual(preset.frame.minY - reorder.frame.maxY, 16)
        XCTAssertTrue(hero.isEnabled)
        try focus(reorder, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertFalse(hero.isEnabled)
        XCTAssertFalse(app.staticTexts["Pinned at top"].exists)
        capture("home-hero-pin-reordering", in: app)
        XCTAssertFalse(app.staticTexts["HIDDEN"].exists)
        let watching = app.buttons.containing(.staticText, identifier: "Continue Watching").firstMatch
        try focus(watching, in: app)
        let originalY = watching.frame.minY
        let watchlist = app.buttons.containing(.staticText, identifier: "Watchlist").firstMatch
        let movingUp = originalY > watchlist.frame.minY
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(movingUp ? .up : .down)
        let moved = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                watching.exists && self.hasFocus(watching)
                    && (movingUp ? watching.frame.minY < originalY : watching.frame.minY > originalY)
            }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed, app.debugDescription)
        XCUIRemote.shared.press(.select)
        waitForEnabled(reorder)
        try focus(reorder, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(hero.isEnabled)
        XCTAssertFalse(app.staticTexts["Pinned at top"].exists)
        let configured = app.buttons["home-section-home-continueWatching"]
        try focus(configured, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["home-section-remove"].waitForExistence(timeout: 5), app.debugDescription)
        capture("home-section-continue-watching", in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(configured)
        XCTAssertTrue(hasFocus(configured), "Back must restore the section that opened its configuration.")
        try focus(reorder, in: app)
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(hasFocus(pageBack("settings-category-back", in: app)), app.debugDescription)
        capture("home-section-header-back", in: app)
        let watchingWasBelowWatchlist = configured.frame.minY > app.buttons["home-section-home-watchlist"].frame.minY
        XCTAssertEqual(preset.value as? String, "Custom")
        try focus(preset, in: app)
        XCUIRemote.shared.press(.select)
        let combinedOption = app.cells.containing(.other, identifier: "Combined rows").firstMatch
        XCTAssertTrue(combinedOption.waitForExistence(timeout: 5), app.debugDescription)
        try focus(combinedOption, in: app)
        XCUIRemote.shared.press(.select)
        let confirmation = app.sheets["Replace your row arrangement?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
        try focus(confirmation.buttons.matching(identifier: "Cancel").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(configured.exists)
        XCTAssertEqual(configured.frame.minY > app.buttons["home-section-home-watchlist"].frame.minY, watchingWasBelowWatchlist)
        try focus(preset, in: app)
        XCUIRemote.shared.press(.select)
        try focus(combinedOption, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
        try focus(confirmation.buttons.matching(identifier: "Combined rows").firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["home-section-home-recentlyAdded"].waitForExistence(timeout: 5))
        try assertAddSectionActions(in: app)
        #else
        throw XCTSkip("Simulator-only Home editor navigation.")
        #endif
    }

    func testHomeSectionAddActionsFillTheListAndReturnFocus() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--home-section-editor-fixture", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["home-section-hero"].waitForExistence(timeout: 5))
        assertHomeRows(in: app)
        try assertAddSectionActions(in: app)
        #else
        throw XCTSkip("Simulator-only Home editor navigation.")
        #endif
    }

    func testSingleHomeRowCanBeEditedAndRemoved() throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--home-section-editor-fixture", "--single-home-row", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        assertHomeRows(in: app)
        let edit = app.buttons["home-section-reorder"]
        XCTAssertTrue(edit.isEnabled, "A single row still supports removal through Edit.")
        try focus(edit, in: app)
        XCUIRemote.shared.press(.select)
        let row = app.buttons.containing(.staticText, identifier: "Continue Watching").firstMatch
        try focus(row, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(edit.isEnabled, "A lone row cannot be lifted for reordering.")
        XCUIRemote.shared.press(.select, forDuration: 1)
        let remove = app.cells.containing(.other, identifier: "Remove from Home").firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 3), app.debugDescription)
        try focus(remove, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(row.waitForNonExistence(timeout: 3))
        try focus(edit, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertFalse(edit.isEnabled)
        try openExistingHomeRows(in: app)
        XCTAssertTrue(app.buttons["home-add-home-continueWatching"].waitForExistence(timeout: 3))
        capture("home-ux-last-row-removed", in: app)
        #else
        throw XCTSkip("Simulator-only Home editor interaction.")
        #endif
    }

    private func assertAddSectionActions(in app: XCUIApplication) throws {
        let section = app.buttons["home-section-home-continueWatching"]
        let add = app.buttons["home-section-add"]
        let order = app.buttons["home-row-order"]
        XCTAssertFalse(app.buttons["home-section-add-bottom"].exists)
        try focus(add, in: app)
        XCTAssertGreaterThanOrEqual(add.frame.width, section.frame.width,
                                   "Add row must fill the rows' content width.")
        XCTAssertLessThanOrEqual(add.frame.width - section.frame.width, 16,
                                 "Only the native focused button's outer margin may exceed the row width.")
        XCTAssertEqual(add.frame.midX, section.frame.midX, accuracy: 1)
        XCTAssertLessThan(add.frame.maxY, order.frame.minY)
        XCTAssertLessThan(order.frame.maxY, section.frame.minY)
        capture("home-section-add", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Add row"].waitForExistence(timeout: 5), app.debugDescription)
        let custom = app.buttons["home-add-collection"]
        XCTAssertEqual(custom.label, "Custom row")
        XCTAssertFalse(app.buttons["home-section-reorder"].exists)
        try focus(custom, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["home-content-collections"], in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(custom)
        XCTAssertTrue(hasFocus(custom))
        XCUIRemote.shared.press(.menu)
        waitForEnabled(add)
        XCTAssertTrue(hasFocus(add))
    }

    private func openExistingHomeRows(in app: XCUIApplication) throws {
        try focus(app.buttons["home-section-add"], in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["home-add-existing"], in: app)
        XCUIRemote.shared.press(.select)
    }

    private func openCustomizeHome(in app: XCUIApplication) throws {
        try focus(section("customizeHome", in: app), in: app)
        XCUIRemote.shared.press(.select)
        assertHomeRows(in: app)
    }

    private func assertHomeRows(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["home-section-add"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["home-row-order"].exists)
        XCTAssertTrue(app.buttons["home-row-preset"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["home-sections-settings"].exists)
    }

    func testHomeCustomizationOpensOnRowsWithHomeSettingsBelow() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(syncEnabled: false)
        defer { app.terminate() }
        try openCustomizeHome(in: app)
        let back = pageBack("settings-category-back", in: app)
        assertInlineSettingsHeader("Customize Home", back: back, in: app)
        assertCenteredSettingsColumn(in: app)
        let hero = app.buttons["home-section-hero"]
        let style = app.buttons["home-row-style"]
        let labels = app.buttons["home-customize-labels"]
        let filtering = app.buttons["home-filtering-settings"]
        let reorder = app.buttons["home-section-reorder"]
        let preset = app.buttons["home-row-preset"]
        let add = app.buttons["home-section-add"]
        let order = app.buttons["home-row-order"]
        let watching = app.buttons["home-section-home-continueWatching"]
        let entry = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(add) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [entry], timeout: 5), .completed, app.debugDescription)
        XCTAssertLessThan(add.frame.maxY, order.frame.minY)
        XCTAssertLessThan(order.frame.maxY, watching.frame.minY)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(hasFocus(order))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.switches["home-row-shuffle-daily"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        waitForEnabled(order)
        XCTAssertTrue(hasFocus(order))
        XCTAssertTrue(hero.waitForExistence(timeout: 5))
        try focus(hero, in: app)
        XCTAssertGreaterThanOrEqual(hero.frame.height, 74,
                                    "A disclosure must use full row geometry, never the deprecated text-height strip.")
        XCTAssertLessThan(watching.frame.maxY, hero.frame.minY)
        XCTAssertLessThan(hero.frame.minY, style.frame.minY)
        XCTAssertLessThan(style.frame.minY, labels.frame.minY)
        XCTAssertLessThan(labels.frame.minY, filtering.frame.minY)
        XCTAssertLessThan(filtering.frame.minY, preset.frame.minY)
        try focus(labels, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["card-label-view-home"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["card-label-page"].exists)
        try focus(app.buttons["card-label-view-home"], in: app)
        XCTAssertTrue(app.staticTexts["Card labels"].exists)
        let preview = app.descendants(matching: .any)["view-customization-help"].firstMatch
        let watchingLabels = app.buttons["card-label-view-continueWatchingPortrait"]
        XCTAssertTrue(preview.exists)
        XCTAssertTrue(app.buttons["card-label-view-homeLibraries"].exists)
        XCTAssertLessThan(app.buttons["card-label-view-home"].frame.maxY, preview.frame.minY)
        XCTAssertLessThan(preview.frame.maxY, watchingLabels.frame.minY,
                          "Overrides belong below the preview.")
        capture("home-ux-card-labels", in: app)
        XCUIRemote.shared.press(.menu)
        capture("home-labels-return", in: app)
        waitForEnabled(labels)
        XCTAssertTrue(hasFocus(labels))
        capture("home-customization-scopes", in: app)
        try focus(hero, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["home-hero-off"], in: app)
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(hero)
        try focus(style, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["home-rows-showcase"], in: app)
        XCUIRemote.shared.press(.select)
        capture("home-ux-layout", in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(style)
        try focus(hero, in: app)
        capture("home-layout-full-height-focus", in: app)
        try focus(reorder, in: app)
        XCTAssertEqual(reorder.frame.midY, back.frame.midY, accuracy: 8,
                       "Edit belongs inline with the title and Back, not on a separate row.")
        capture("home-ux-rows", in: app)
        XCUIRemote.shared.press(.left)
        XCTAssertTrue(hasFocus(back))
        XCUIRemote.shared.press(.right)
        XCTAssertTrue(hasFocus(reorder), "Header actions must share native horizontal navigation.")
        XCUIRemote.shared.press(.left)
        XCUIRemote.shared.press(.down)
        XCTAssertTrue(hasFocus(add), "Down from the header should enter the row actions.")
        let discovery = app.buttons["home-layout-discovery"]
        try focus(discovery, in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["home-rows-showcase"], in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(discovery)
        XCTAssertTrue(hasFocus(discovery))
        try focus(reorder, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertFalse(hero.isEnabled)
        XCTAssertFalse(labels.isEnabled)
        XCTAssertFalse(preset.isEnabled)
        XCTAssertFalse(add.isEnabled)
        XCTAssertFalse(order.isEnabled)
        XCTAssertTrue(reorder.isEnabled)
        XCTAssertEqual(reorder.label, "Done")
        XCTAssertFalse(discovery.isEnabled, "Layout-managed Discovery must not become an editable section.")
        try focus(reorder, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertEqual(reorder.label, "Edit")
        XCTAssertEqual(hero.value as? String, "Off")
        XCTAssertEqual(style.value as? String, "Showcase")
        XCTAssertTrue(labels.isEnabled)
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("customizeHome", in: app)
        #else
        throw XCTSkip("Simulator-only Home editor hierarchy.")
        #endif
    }

    func testHomeSectionWarningDetailsAndRetryUseNativeControls() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--home-section-warning-fixture", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let details = app.buttons["Details"]
        XCTAssertTrue(details.waitForExistence(timeout: 5), app.debugDescription)
        try focus(details, in: app)
        XCUIRemote.shared.press(.select)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "serverUnreachable")).firstMatch.exists)
        try focus(alert.buttons["OK"].firstMatch, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        let retry = app.buttons["Retry"]
        try focus(retry, in: app)
        XCTAssertTrue(hasFocus(retry), app.debugDescription)
        XCUIRemote.shared.press(.select)
        XCTAssertEqual(app.staticTexts["section-warning-retries"].label, "Retries: 1")
        capture("home-section-native-warning-actions", in: app)
    }

    func testHomeReorderAcceptsHeldAndRapidDirectionalInput() throws {
        try verifyHomeReorder(fromHoldMenu: false)
    }

    func testHomeHoldMenuLiftsSelectedRowAndAcceptsImmediateMovement() throws {
        try verifyHomeReorder(fromHoldMenu: true)
    }

    private func verifyHomeReorder(fromHoldMenu: Bool) throws {
        #if targetEnvironment(simulator)
        continueAfterFailure = false
        let app: XCUIApplication
        if fromHoldMenu {
            app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
            app.launchArguments = ["--home-section-editor-fixture", "-AppleLanguages", "(en)"]
            app.launch()
        } else {
            app = try launchSettings()
            try openCustomizeHome(in: app)
        }
        defer { app.terminate() }
        assertHomeRows(in: app)
        XCTAssertTrue(app.buttons["home-section-home-continueWatching"].waitForExistence(timeout: 5))
        let controls: Set<String> = [
            "home-section-hero", "home-section-reorder", "home-section-add", "home-section-add-bottom"
        ]
        let count = app.buttons.allElementsBoundByIndex.filter {
            $0.identifier.hasPrefix("home-section-") && !controls.contains($0.identifier)
        }.count
        XCTAssertGreaterThan(count, 2)
        let reorder = app.buttons["home-section-reorder"]
        let watching = app.buttons.containing(.staticText, identifier: "Continue Watching").firstMatch
        if fromHoldMenu {
            let original = app.buttons["home-section-home-continueWatching"]
            try focus(original, in: app)
            XCUIRemote.shared.press(.select, forDuration: 1)
            let startReorder = app.cells.containing(.other, identifier: "Reorder").firstMatch
            XCTAssertTrue(startReorder.waitForExistence(timeout: 3), app.debugDescription)
            XCTAssertTrue(app.cells.containing(.other, identifier: "Remove from Home").firstMatch.exists)
            try focus(startReorder, in: app)
            XCUIRemote.shared.press(.select)
        } else {
            try focus(reorder, in: app)
            XCUIRemote.shared.press(.select)
            try focus(watching, in: app)
            XCUIRemote.shared.press(.select)
        }
        let lifted = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(watching) && !reorder.isEnabled }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [lifted], timeout: 5), .completed, app.debugDescription)
        XCUIRemote.shared.press(.down, forDuration: 3)
        capture("home-reorder-held-down", in: app)
        XCTAssertTrue(watching.staticTexts[String(count)].exists,
                      "Holding Down must move the lifted row all the way to the bottom. \(app.debugDescription)")
        XCTAssertTrue(hasFocus(watching))
        XCUIRemote.shared.press(.up, forDuration: 3)
        capture("home-reorder-held-up", in: app)
        XCTAssertTrue(watching.staticTexts["1"].exists,
                      "Holding Up must reach the top without reversing direction. \(app.debugDescription)")
        XCTAssertTrue(hasFocus(watching))
        let moves = min(3, count - 1)
        for _ in 0..<moves { XCUIRemote.shared.press(.down) }
        XCTAssertTrue(watching.staticTexts[String(moves + 1)].exists, app.debugDescription)
        for _ in 0..<moves { XCUIRemote.shared.press(.up) }
        XCTAssertTrue(watching.staticTexts["1"].exists, app.debugDescription)
        XCTAssertTrue(hasFocus(watching))
        XCUIRemote.shared.press(.select)
        waitForEnabled(reorder)
        func menuAction(_ title: String) throws {
            XCUIRemote.shared.press(.select, forDuration: 1)
            let action = app.cells.containing(.other, identifier: title).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 3), app.debugDescription)
            try focus(action, in: app)
            XCUIRemote.shared.press(.select)
        }
        for (title, rank) in [("Move to bottom", count), ("Move to top", 1)] {
            try menuAction(title)
            let followed = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in watching.staticTexts[String(rank)].exists && self.hasFocus(watching) },
                object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [followed], timeout: 3), .completed, app.debugDescription)
        }
        try menuAction("Remove from Home")
        XCTAssertTrue(watching.waitForNonExistence(timeout: 3), app.debugDescription)
        XCTAssertFalse(app.staticTexts["HIDDEN"].exists)
        waitForEnabled(reorder)
        try focus(reorder, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertFalse(app.buttons["home-section-home-continueWatching"].exists)
        if fromHoldMenu { return }
        try openExistingHomeRows(in: app)
        let addWatching = app.buttons["home-add-home-continueWatching"]
        XCTAssertTrue(addWatching.waitForExistence(timeout: 3), app.debugDescription)
        try focus(addWatching, in: app)
        XCUIRemote.shared.press(.select)
        let restored = app.buttons["home-section-home-continueWatching"]
        XCTAssertTrue(restored.waitForExistence(timeout: 3), app.debugDescription)
        try focus(restored, in: app)
        try menuAction("Remove from Home")
        XCTAssertTrue(restored.waitForNonExistence(timeout: 3))
        try openExistingHomeRows(in: app)
        try focus(addWatching, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(restored.waitForExistence(timeout: 3), app.debugDescription)
        #else
        throw XCTSkip("Simulator-only Home reorder input regression.")
        #endif
    }

    func testHeldReorderScrollsLongListsAndCrossesVisibilityDivider() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PLOZZ_SETTINGS_REVIEW"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        defer { app.terminate() }
        for allowsHiding in [false, true] {
            app.launchArguments = ["--reorder-input-fixture"] + (allowsHiding ? ["--with-hidden-rows"] : [])
            app.launch()
            let row = app.buttons.containing(.staticText, identifier: "Row 0").firstMatch
            try focus(row, in: app)
            XCUIRemote.shared.press(.select)
            XCUIRemote.shared.press(.down, forDuration: 4)
            let position = app.staticTexts["reorder-fixture-position"]
            XCTAssertEqual(position.label, "Position \(allowsHiding ? 25 : 23); hidden \(allowsHiding)")
            func positions() throws -> [Int] {
                let value = try XCTUnwrap(position.value as? String)
                return try value.split(separator: ",").map { try XCTUnwrap(Int($0)) }
            }
            let downward = try positions()
            XCTAssertEqual(downward, Array(1...23) + (allowsHiding ? [23, 24, 25] : []),
                           "Every delivered move must advance, never bounce or skip a row.")
            XCTAssertTrue(hasFocus(row), app.debugDescription)
            XCTAssertTrue(row.isHittable)
            XCTAssertGreaterThan(row.frame.minY, 0)
            XCTAssertLessThan(row.frame.maxY, app.frame.maxY)
            capture("long-reorder-bottom-hidden-\(allowsHiding)", in: app)
            XCUIRemote.shared.press(.up, forDuration: 4)
            XCTAssertEqual(position.label, "Position 0; hidden false")
            let upward = Array(try positions().dropFirst(downward.count))
            XCTAssertEqual(upward, (allowsHiding ? [24, 23] : []) + Array((0...23).reversed().dropFirst(allowsHiding ? 0 : 1)))
            XCTAssertTrue(hasFocus(row), app.debugDescription)
            XCTAssertTrue(row.isHittable)
            capture("long-reorder-top-hidden-\(allowsHiding)", in: app)
            XCUIRemote.shared.press(.down, forDuration: 0.7)
            let releasedPosition = position.label
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            XCTAssertEqual(position.label, releasedPosition, "Repetition must stop when the button is released.")
            XCUIRemote.shared.press(.up, forDuration: 4)
            XCUIRemote.shared.press(.select)
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(hasFocus(app.buttons.containing(.staticText, identifier: "Row 1").firstMatch))
            app.terminate()
        }
        #else
        throw XCTSkip("Task-owned simulator input fixture.")
        #endif
    }

    func testHeroRandomAndDiscoverySourcesKeepSettingsResponsive() throws {
        #if targetEnvironment(simulator)
        func openSources(in app: XCUIApplication) throws {
            try openCustomizeHome(in: app)
            try focus(app.buttons["home-section-hero"], in: app)
            XCUIRemote.shared.press(.select)
            try focus(app.buttons["home-hero-on"], in: app)
            XCUIRemote.shared.press(.select)
            try focus(app.buttons["hero-settings-titles"], in: app)
            XCUIRemote.shared.press(.select)
        }

        var app = try launchSettings()
        defer { app.terminate() }
        try openSources(in: app)

        let random = app.switches["Random from Library"]
        let discovery = app.switches["Discovery"]
        for source in [random, discovery] {
            try focus(source, in: app)
            if source.value as? String == "1" { XCUIRemote.shared.press(.select) }
            XCTAssertEqual(source.value as? String, "0")
        }
        for source in [random, discovery] {
            try focus(source, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertEqual(source.value as? String, "1")
            XCTAssertTrue(hasFocus(source), app.debugDescription)
        }
        capture("hero-random-and-discovery-enabled", in: app)
        let providers = app.buttons["hero-settings-discovery"]
        for visit in 0..<3 {
            try focus(providers, in: app)
            XCUIRemote.shared.press(.select)
            let labels = app.switches["Show provider labels"]
            XCTAssertTrue(labels.waitForExistence(timeout: 5), app.debugDescription)
            try focus(labels, in: app)
            let previous = labels.value as? String
            XCUIRemote.shared.press(.select)
            XCTAssertNotEqual(labels.value as? String, previous)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(providers.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(hasFocus(providers), app.debugDescription)
            if visit == 0 {
                XCUIRemote.shared.press(.menu)
                let sources = app.buttons["hero-settings-titles"]
                XCTAssertTrue(sources.waitForExistence(timeout: 5))
                try focus(sources, in: app)
                XCUIRemote.shared.press(.select)
            }
        }

        app.terminate()
        app = try launchSettings(style: "tabBar")
        try openSources(in: app)
        for title in ["Random from Library", "Discovery"] {
            XCTAssertEqual(app.switches[title].value as? String, "1", "The enabled sources must survive restart.")
        }
        let restoredDiscovery = app.switches["Discovery"]
        try focus(restoredDiscovery, in: app)
        for value in ["0", "1"] {
            XCUIRemote.shared.press(.select)
            XCTAssertEqual(restoredDiscovery.value as? String, value)
            XCTAssertTrue(hasFocus(restoredDiscovery), app.debugDescription)
        }
        let restoredProviders = app.buttons["hero-settings-discovery"]
        try focus(restoredProviders, in: app)
        XCUIRemote.shared.press(.select)
        let labels = app.switches["Show provider labels"]
        XCTAssertTrue(labels.waitForExistence(timeout: 5), app.debugDescription)
        try focus(labels, in: app)
        let previous = labels.value as? String
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(labels.value as? String, previous)
        XCUIRemote.shared.press(.menu)
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(restoredProviders) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed, app.debugDescription)
        #else
        throw XCTSkip("Simulator-only Hero source investigation.")
        #endif
    }

    func testHeroEditorsRemainInsideTheSettingsPane() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar", syncEnabled: false)
        try openCustomizeHome(in: app)
        let hero = app.buttons["home-section-hero"]
        XCTAssertTrue(hero.waitForExistence(timeout: 5))
        try focus(hero, in: app)
        XCUIRemote.shared.press(.select)
        let fullscreen = app.buttons["home-hero-on"]
        XCTAssertTrue(fullscreen.waitForExistence(timeout: 5))
        try focus(fullscreen, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["hero-settings-titles"].waitForExistence(timeout: 5))
        capture("hero", in: app)
        for label in ["Items to show", "Seconds per item"] {
            let stepper = app.buttons[label]
            try focus(stepper, in: app)
            XCTAssertGreaterThan(stepper.frame.width, 700)
            let title = app.staticTexts[label].firstMatch
            let peer = app.staticTexts["Advance automatically"].firstMatch
            XCTAssertEqual(title.frame.minX, peer.frame.minX, accuracy: 1)
            XCTAssertEqual(title.frame.height, peer.frame.height, accuracy: 1)
            let original = try XCTUnwrap(stepper.value as? String)
            XCUIRemote.shared.press(.right)
            XCTAssertNotEqual(stepper.value as? String, original)
            XCTAssertTrue(stepper.hasFocus)
            XCUIRemote.shared.press(.left)
            XCTAssertEqual(stepper.value as? String, original)
            capture("hero-stepper-\(label)", in: app)
        }
        for (page, content) in [
            ("titles", "Content sources"), ("ratings", "Ratings"), ("trailers", "Trailers & theme music")
        ] {
            let link = app.buttons["hero-settings-\(page)"]
            try focus(link, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.buttons["view-customization-back"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts[content].exists)
            capture("hero-\(page)", in: app)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(link.waitForExistence(timeout: 5))
        }
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(hero.waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testCircadianSteppersKeepWholeRowFocusAndRestoreValues() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings()
        try focus(section("appearance", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-night-shift"], in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["Manual"], in: app)
        XCUIRemote.shared.press(.select)
        for label in ["Turns on", "Turns off", "Fade", "Darkness", "Warmth"] {
            let stepper = app.buttons[label]
            try focus(stepper, in: app)
            XCTAssertGreaterThan(stepper.frame.width, 700)
            let original = try XCTUnwrap(stepper.value as? String)
            XCUIRemote.shared.press(.right)
            XCTAssertNotEqual(stepper.value as? String, original)
            XCTAssertTrue(stepper.hasFocus)
            XCUIRemote.shared.press(.left)
            XCTAssertEqual(stepper.value as? String, original)
            capture("circadian-stepper-\(label)", in: app)
        }
        try focus(app.buttons["Always On"], in: app)
        XCUIRemote.shared.press(.up)
        let back = pageBack(in: app)
        let headerFocused = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(back) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [headerFocused], timeout: 5), .completed,
                       "Up from the rightmost mode must reach Back across the full header width.")
        capture("circadian-header-back", in: app)
        XCUIRemote.shared.press(.down)
        XCUIRemote.shared.press(.select)
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !app.buttons["Darkness"].exists }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed,
                       "Restore the fixture before later visual checks.")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["settings-page-night-shift"].waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testPlozzChannelsOpensFromSourcesAndReturnsFromCustomEditor() throws {
        #if targetEnvironment(simulator)
        let app = launchSourcesNavigationFixture()
        defer { app.terminate() }
        let manage = app.buttons["live-tv-manage-library-channels"]
        for _ in 0..<2 {
            try focus(manage, in: app)
            XCUIRemote.shared.press(.select)
            let automatic = app.switches["live-tv-automatic-enabled"]
            XCTAssertTrue(automatic.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(manage.exists && manage.isEnabled,
                           "The retained Sources page must not accept input behind its child.")
            let previous = automatic.value as? String
            try focus(automatic, in: app)
            XCUIRemote.shared.press(.select)
            let updated = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in automatic.value as? String != previous }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed,
                           "The management page must reflect the live enabled state.")
            XCUIRemote.shared.press(.select)
            let restored = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in automatic.value as? String == previous }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)
            capture("sources-plozz-channels", in: app)
            let create = app.buttons["live-tv-create-custom-channel"]
            try focus(create, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.buttons["library-channel-preview-save"].waitForExistence(timeout: 5),
                          app.debugDescription)
            XCTAssertFalse(automatic.exists && automatic.isEnabled)
            try focus(pageBack("live-tv-settings-back", in: app), in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(create.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(automatic.exists, "Back from the editor must return one level to Plozz channels.")
            XCUIRemote.shared.press(.menu)
            waitForEnabled(manage)
        }
        #else
        throw XCTSkip("Never seeds sources on a physical device.")
        #endif
    }

    func testChannelAvailabilityOpensDirectlyFromSources() throws {
        #if targetEnvironment(simulator)
        let app = launchSourcesNavigationFixture()
        defer { app.terminate() }
        let check = app.buttons["Check channel availability"]
        for _ in 0..<2 {
            try focus(check, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts["Check channels"].waitForExistence(timeout: 5),
                          app.debugDescription)
            XCTAssertTrue(app.buttons.matching(identifier: "live-tv-scan-source").firstMatch
                .waitForExistence(timeout: 10), app.debugDescription)
            let manage = app.buttons["live-tv-manage-library-channels"]
            XCTAssertFalse(manage.exists && manage.isEnabled)
            XCTAssertFalse(app.buttons["live-tv-cancel-scan"].exists, "Opening the page must not start a scan.")
            capture("sources-channel-availability", in: app)
            try focus(pageBack("live-tv-settings-back", in: app), in: app)
            XCUIRemote.shared.press(.select)
            waitForEnabled(check)
        }
        #else
        throw XCTSkip("Never seeds sources on a physical device.")
        #endif
    }

    func testGeneratedChannelsScrollWithinTheirSectionAndReleaseFocus() throws {
        #if targetEnvironment(simulator)
        let app = launchChannelSettingsFixture()
        defer { app.terminate() }
        let rows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "live-tv-generated-channel-")
        ).allElementsBoundByIndex
        XCTAssertGreaterThan(rows.count, 8, "Exercise a lineup longer than its viewport.")
        let first = try XCTUnwrap(rows.first)
        let lineup = app.descendants(matching: .any)["live-tv-generated-lineup"].firstMatch
        try focus(first, in: app)
        capture("generated-lineup-entry", in: app)
        let viewport = lineup.frame.intersection(app.frame)
        for row in rows.prefix(4) {
            XCTAssertGreaterThanOrEqual(row.frame.minY, viewport.minY)
            XCTAssertLessThanOrEqual(row.frame.maxY, viewport.maxY)
        }
        let fifth = rows[4].frame
        let visibleFraction = viewport.intersection(fifth).height / fifth.height
        XCTAssertEqual(visibleFraction, 0.5, accuracy: 0.05,
                       "Show half of the fifth row before scrolling to advertise the remaining lineup.")
        for (index, row) in rows.enumerated() {
            if index > 0 { XCUIRemote.shared.press(.down) }
            XCTAssertTrue(hasFocus(row), "Down must browse every generated channel. \(app.debugDescription)")
            let visible = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    row.frame.minY >= lineup.frame.minY - 1 && row.frame.maxY <= lineup.frame.maxY + 1
                }, object: nil
            )
            let result = XCTWaiter.wait(for: [visible], timeout: 3)
            if result != .completed { capture("generated-lineup-clipped-\(index)", in: app) }
            XCTAssertEqual(result, .completed, "The focused row must be fully inside its scrolling section.")
        }
        capture("generated-lineup-end", in: app)
        XCUIRemote.shared.press(.down)
        let create = app.buttons["live-tv-create-custom-channel"]
        XCTAssertTrue(hasFocus(create), "Down at the end must leave the lineup.")
        XCTAssertGreaterThanOrEqual(create.frame.height, 74)
        XCUIRemote.shared.press(.up)
        XCTAssertTrue(hasFocus(try XCTUnwrap(rows.last)), "Up must reenter at the last channel.")
        for _ in 1..<rows.count { XCUIRemote.shared.press(.up) }
        XCTAssertTrue(hasFocus(first))
        XCUIRemote.shared.press(.up)
        XCTAssertTrue(hasFocus(app.buttons["live-tv-automatic-retry"]), "Up at the start must leave the lineup.")
        #else
        throw XCTSkip("Never seeds libraries on a physical device.")
        #endif
    }

    func testCustomChannelControlsUseSharedSizingAndIndependentLibraryChecks() throws {
        #if targetEnvironment(simulator)
        let app = launchChannelSettingsFixture()
        defer { app.terminate() }
        let create = app.buttons["live-tv-create-custom-channel"]
        try focus(create, in: app)
        capture("channel-create-action", in: app)
        XCUIRemote.shared.press(.select)
        let movies = app.switches["library-channel-movies"]
        XCTAssertTrue(movies.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Comedy preset"].exists)
        for identifier in ["library-channel-icon", "library-channel-order"] {
            let control = app.buttons[identifier]
            try focus(control, in: app)
            XCTAssertGreaterThanOrEqual(control.frame.height, 74)
            XCTAssertEqual(control.frame.height, movies.frame.height, accuracy: 1)
        }
        capture("channel-editor-controls", in: app)
        let order = app.buttons["library-channel-order"]
        for title in ["Movies", "Shows in episode order"] {
            try focus(order, in: app)
            XCUIRemote.shared.press(.select)
            let option = app.cells.containing(.any, identifier: title).firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
            try focus(option, in: app)
            XCUIRemote.shared.press(.select)
            let applied = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    app.switches["library-channel-episodes"].isEnabled == (title != "Movies")
                }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 5), .completed)
        }
        let icon = app.buttons["library-channel-icon"]
        try focus(icon, in: app)
        XCUIRemote.shared.press(.select)
        let favorite = app.cells.containing(.any, identifier: "Favorites").firstMatch
        XCTAssertTrue(favorite.waitForExistence(timeout: 5), app.debugDescription)
        try focus(favorite, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(icon.label.contains("Favorites") || icon.staticTexts["Favorites"].exists)
        let libraries = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "library-channel-source-")
        ).allElementsBoundByIndex
        XCTAssertEqual(libraries.count, 2, "Both provider libraries must be available.")
        for library in libraries {
            try focus(library, in: app)
            XCTAssertGreaterThanOrEqual(library.frame.height, 74)
            XCTAssertFalse(library.isSelected)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(library.isSelected)
        }
        let first = try XCTUnwrap(libraries.first)
        try focus(first, in: app)
        capture("channel-source-libraries", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertFalse(first.isSelected)
        XCTAssertTrue(try XCTUnwrap(libraries.last).isSelected, "Changing one library must preserve the other.")
        let preview = app.buttons["library-channel-preview-save"]
        try focus(preview, in: app)
        XCTAssertGreaterThanOrEqual(preview.frame.height, 74)
        capture("channel-editor-rules", in: app)
        XCUIRemote.shared.press(.menu)
        waitForEnabled(create)
        #else
        throw XCTSkip("Never seeds libraries on a physical device.")
        #endif
    }

    private func launchChannelSettingsFixture() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--channel-settings-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.buttons["live-tv-create-custom-channel"].waitForExistence(timeout: 15),
                      app.debugDescription)
        return app
    }

    private func launchSourcesNavigationFixture() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = [
            "--sources-navigation-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        XCTAssertTrue(app.buttons["live-tv-manage-library-channels"].waitForExistence(timeout: 10),
                      app.debugDescription)
        return app
    }

    func testLiveTVOverviewKeepsAllSourcesReachableAndAddInTheHeader() throws {
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--sources-navigation-fixture", "--settings-overview-fixture",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let first = app.buttons["live-tv-source-details-fixture"]
        XCTAssertTrue(first.waitForExistence(timeout: 15), app.debugDescription)
        let add = app.buttons["live-tv-add-source"]
        XCTAssertTrue(add.exists)
        let lineup = app.descendants(matching: .any)["live-tv-sources-list"].firstMatch
        try focus(first, in: app)
        let viewport = lineup.frame.intersection(app.frame)
        for index in 0..<4 {
            let suffix = index == 0 ? "fixture" : "fixture-\(index)"
            let row = app.buttons["live-tv-source-details-\(suffix)"]
            XCTAssertGreaterThanOrEqual(row.frame.minY, viewport.minY - 1)
            XCTAssertLessThanOrEqual(row.frame.maxY, viewport.maxY + 1)
        }
        let fifth = app.buttons["live-tv-source-details-fixture-4"].frame
        XCTAssertEqual(viewport.intersection(fifth).height / fifth.height, 0.5, accuracy: 0.08)
        capture("live-tv-overview-entry", in: app)
        for index in 1..<6 {
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(hasFocus(app.buttons["live-tv-source-details-fixture-\(index)"]),
                          "Down must reach each source without escaping the bounded list.")
        }
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.switches["live-tv-source-enabled-fixture-5"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        try focus(add, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["live-tv-add-server"].waitForExistence(timeout: 5))
        for identifier in ["live-tv-add-playlist", "live-tv-add-server"] {
            let action = app.buttons[identifier]
            try focus(action, in: app)
            XCTAssertEqual(try assertStandardFormFocusFill(action), 74, accuracy: 1)
        }
        let rootHidden = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let automatic = app.switches["live-tv-automatic-enabled"]
                return !automatic.exists || !automatic.isEnabled
            },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [rootHidden], timeout: 5), .completed,
                       "The retained root must not accept input behind Add source.\n\(app.debugDescription)")
        capture("live-tv-add-source-page", in: app)
        try focus(app.buttons["live-tv-add-server"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts["Media server"].waitForExistence(timeout: 5), app.debugDescription)
        capture("live-tv-media-server-setup", in: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(app.buttons["live-tv-add-server"].waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.menu)
        let automatic = app.switches["live-tv-automatic-enabled"]
        try focus(automatic, in: app)
        XCTAssertTrue(automatic.label.contains("Auto-create channels from your libraries"))
        let automaticTitle = automatic.staticTexts["Auto-create channels from your libraries"].firstMatch
        XCTAssertTrue(automaticTitle.exists)
        XCTAssertLessThanOrEqual(automaticTitle.frame.height, 40,
                                "The TV label should fit on one line without shrinking.")
        XCTAssertTrue(app.buttons["live-tv-manage-library-channels"].label.contains("Manage channels"))
        XCTAssertFalse(app.staticTexts["Channels made from your movies and shows."].exists)
        capture("live-tv-automatic-action-label", in: app)
        for identifier in [
            "live-tv-manage-library-channels", "live-tv-start-view", "live-tv-channel-order",
            "live-tv-guide-preferences", "live-tv-channel-visibility"
        ] {
            let row = app.buttons[identifier]
            try focus(row, in: app)
            XCTAssertEqual(try assertStandardFormFocusFill(row), 74, accuracy: 1,
                           "Single-line navigation and menu controls must share their painted height.")
        }
        let order = app.buttons["live-tv-channel-order"]
        for choice in ["Name", "Channel number"] {
            try focus(order, in: app)
            XCUIRemote.shared.press(.select)
            let option = app.cells.containing(.any, identifier: choice).firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), app.debugDescription)
            try focus(option, in: app)
            XCUIRemote.shared.press(.select)
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in order.value as? String == choice }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
            XCTAssertTrue(hasFocus(order), "Changing channel order must return to the root menu row.")
            XCTAssertTrue(app.buttons["live-tv-manage-library-channels"].isEnabled)
        }
        try focus(app.buttons["live-tv-guide-preferences"], in: app)
        capture("live-tv-standard-form-controls", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["live-tv-preview-corner"].waitForExistence(timeout: 5))
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    func testGuidePreviewPlacementChangesOnlyOnSelection() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz.FocusHost")
        app.launchArguments = ["--sources-navigation-fixture", "--preview-settings-fixture",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let corner = app.buttons["live-tv-preview-corner"]
        try focus(corner, in: app)
        XCTAssertFalse(corner.isSelected)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(corner.isSelected)
        let off = app.buttons["live-tv-preview-disable"]
        try focus(off, in: app)
        XCTAssertTrue(corner.isSelected)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(off.isSelected)
        XCTAssertFalse(app.switches["Preview after watching"].isEnabled)
    }

    @discardableResult
    private func assertStandardFormFocusFill(_ row: XCUIElement) throws -> CGFloat {
        let image = try XCTUnwrap(row.screenshot().image.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var longest = 0
        var current = 0
        for y in 0..<image.height {
            let pixel = (y * image.width + image.width / 2) * 4
            if bytes[pixel] > 230 && bytes[pixel + 1] > 230 && bytes[pixel + 2] > 230 {
                current += 1
                longest = max(longest, current)
            } else {
                current = 0
            }
        }
        let scale = CGFloat(image.width) / row.frame.width
        XCTAssertGreaterThanOrEqual(CGFloat(longest) / scale, 70,
                                   "The painted focus fill, not just outer padding, must span a standard form row.")
        return CGFloat(longest) / scale
    }

    func testCompactIPTVSourcesAndChildBackNavigation() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar", sources: true)
        defer { capture("compact-final-state", in: app) }
        try focus(section("metadata", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let recommended = app.buttons["Recommended"]
        XCTAssertTrue(recommended.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThanOrEqual(recommended.frame.height, 66)
        capture("compact-metadata-options", in: app)
        XCUIRemote.shared.press(.menu)
        try focus(section("liveTV", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let first = app.buttons["live-tv-source-details-settings-review-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["settings-page-sources"].exists,
                       "Sources belong directly on the Live TV settings page.")
        let add = app.buttons["live-tv-add-source"]
        XCTAssertTrue(add.exists)
        XCTAssertTrue(app.switches["live-tv-automatic-enabled"].exists)
        let lineup = app.descendants(matching: .any)["live-tv-sources-list"].firstMatch
        try focus(first, in: app)
        let viewport = lineup.frame.intersection(app.frame)
        for index in 0..<4 {
            let row = app.buttons["live-tv-source-details-settings-review-\(index)"]
            XCTAssertGreaterThanOrEqual(row.frame.minY, viewport.minY - 1)
            XCTAssertLessThanOrEqual(row.frame.maxY, viewport.maxY + 1)
        }
        let fifth = app.buttons["live-tv-source-details-settings-review-4"].frame
        XCTAssertEqual(viewport.intersection(fifth).height / fifth.height, 0.5, accuracy: 0.08,
                       "The shared fade must reveal part of the fifth source.")
        for index in 0..<6 {
            let row = app.buttons["live-tv-source-details-settings-review-\(index)"]
            XCTAssertTrue(row.exists)
            if index > 0 { XCUIRemote.shared.press(.down) }
            XCTAssertTrue(hasFocus(row), "Every source must be reachable in order.")
        }
        capture("live-tv-sources-scrolled", in: app)
        XCTAssertFalse(app.buttons["live-tv-remove-source-settings-review-0"].exists)
        try focus(add, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["live-tv-add-server"].waitForExistence(timeout: 5))
        capture("live-tv-add-source", in: app)
        let detailScroll = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.first {
            $0.buttons["live-tv-add-server"].exists
        })
        let detailMaxX = detailScroll.frame.maxX
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        try focus(app.buttons["live-tv-guide-preferences"], in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["live-tv-preview-enable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["live-tv-preview-corner"].exists)
        XCTAssertTrue(app.buttons["live-tv-preview-disable"].exists)
        capture("live-tv-guide-preferences", in: app)
        XCUIRemote.shared.press(.menu)
        try focus(first, in: app)
        XCUIRemote.shared.press(.select)
        let back = pageBack("live-tv-settings-back", in: app)
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Northstar TV"].exists)
        capture("iptv-source-controls", in: app)
        for link in [
            "live-tv-edit-source-settings-review-0",
            "live-tv-source-guides-settings-review-0"
        ] {
            try focus(app.buttons[link], in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
            if link == "live-tv-source-guides-settings-review-0" {
                for identifier in ["live-tv-guide-lookback", "live-tv-guide-lookahead"] {
                    let menu = app.buttons[identifier]
                    XCTAssertTrue(menu.exists)
                    XCTAssertLessThanOrEqual(menu.frame.maxX, detailMaxX - 28)
                }
            }
            capture(link, in: app)
            try focus(back, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.buttons[link].waitForExistence(timeout: 5), app.debugDescription)
        }
        try focus(back, in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        #else
        throw XCTSkip("Never seeds sources on a physical device.")
        #endif
    }

    func testSubtitleStyleEditorsExpandAndRestoreTheWorkspace() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { capture("subtitle-fullscreen-final-state", in: app) }
        try focus(section("subtitles", in: app), in: app)
        XCUIRemote.shared.press(.select)
        let primaryStyle = app.buttons["Customize subtitle style"]
        let styleVisible = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in primaryStyle.exists && primaryStyle.isHittable }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [styleVisible], timeout: 5), .completed,
                       "Subtitle style must be visible near the top without scrolling after the transition.")
        XCTAssertLessThan(primaryStyle.frame.minY, app.staticTexts["Subtitle language"].firstMatch.frame.minY)
        for (title, captureName) in [
            ("Customize subtitle style", "subtitle-style"),
            ("Customize Live TV subtitles", "subtitle-style-live-tv")
        ] {
            if title == "Customize Live TV subtitles", !app.buttons[title].exists {
                let separateStyle = app.switches["Use a separate style for Live TV"]
                try focus(separateStyle, in: app)
                XCUIRemote.shared.press(.select)
            }
            let link = app.buttons[title]
            XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
            try focus(link, in: app)
            capture("\(captureName)-before", in: app)
            XCUIRemote.shared.press(.select)
            let heading = app.staticTexts[title]
            XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(section("subtitles", in: app).exists, app.debugDescription)
            XCTAssertFalse(app.buttons["settings-profile-switch"].exists)
            let back = pageBack(in: app)
            XCTAssertLessThan(back.frame.minX, 200, "The editor must reclaim the sidebar column.")
            let controlColumn = app.scrollViews["subtitle-style-editor-card"]
            XCTAssertTrue(controlColumn.waitForExistence(timeout: 5))
            XCTAssertFalse(controlColumn.buttons["settings-workspace-back"].exists)
            XCTAssertFalse(controlColumn.staticTexts[title].exists)
            let headingAtEntry = heading.frame
            assertInlineSettingsHeader(title, back: back, in: app)
            XCTAssertGreaterThan(controlColumn.frame.minY, heading.frame.maxY)
            XCTAssertFalse(app.staticTexts["Appearance"].exists)
            let preview = app.otherElements["subtitle-style-preview"]
            XCTAssertTrue(preview.exists)
            let previewAtEntry = preview.frame
            XCTAssertTrue(back.exists)
            let editorCard = controlColumn
            XCTAssertTrue(editorCard.exists)
            XCTAssertFalse(editorCard.buttons["settings-workspace-back"].exists,
                           "Page navigation belongs outside the Appearance card.")
            capture(captureName, in: app)
            let font = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Font")).firstMatch
            let matchedSystemStyle = !font.isEnabled
            let matchSystemStyle = app.buttons["Match Apple TV Subtitle Style"]
            if matchedSystemStyle {
                try focus(matchSystemStyle, in: app)
                XCUIRemote.shared.press(.select)
            }
            try focus(font, in: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts["Font"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(section("subtitles", in: app).exists)
            try focus(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "System Fonts")).firstMatch,
                      in: app)
            XCTAssertEqual(heading.frame, headingAtEntry, "Only the editor pane may scroll.")
            XCTAssertEqual(preview.frame.minY, previewAtEntry.minY, accuracy: 1)
            XCTAssertEqual(preview.frame.width, previewAtEntry.width, accuracy: 1)
            XCTAssertEqual(preview.frame.height, previewAtEntry.height, accuracy: 1)
            capture("\(captureName)-fonts", in: app)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(matchSystemStyle.waitForExistence(timeout: 5), app.debugDescription)
            if matchedSystemStyle {
                try focus(matchSystemStyle, in: app)
                XCUIRemote.shared.press(.select)
            }
            let paneBeforePreview = controlColumn.frame
            let previewHeader = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Preview")).firstMatch
            try focus(previewHeader, in: app)
            let expanded = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    app.buttons["HDR preview"].exists
                        && controlColumn.frame.height < paneBeforePreview.height - 100
                }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
            XCTAssertEqual(heading.frame, headingAtEntry)
            XCTAssertEqual(preview.frame, previewAtEntry)
            let previewControls = app.otherElements["subtitle-preview-controls"]
            XCTAssertGreaterThan(previewControls.frame.minY, controlColumn.frame.maxY)
            XCTAssertLessThan(previewControls.frame.maxY, app.frame.maxY)
            capture("\(captureName)-preview-expanded", in: app)
            XCUIRemote.shared.press(.select)
            let fullScreenBack = app.buttons["Back"].firstMatch
            XCTAssertTrue(fullScreenBack.waitForExistence(timeout: 5))
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(previewHeader.waitForExistence(timeout: 5))
            try focus(matchSystemStyle, in: app)
            let collapsed = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    abs(controlColumn.frame.height - paneBeforePreview.height) < 1
                }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [collapsed], timeout: 5), .completed)
            XCTAssertEqual(heading.frame, headingAtEntry)
            if title == "Customize subtitle style" {
                XCUIRemote.shared.press(.menu)
            } else {
                let back = pageBack(in: app)
                try focus(back, in: app)
                XCUIRemote.shared.press(.select)
            }
            XCTAssertTrue(link.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(section("subtitles", in: app).exists)
            XCTAssertFalse(app.buttons["settings-profile-switch"].exists)
            XCTAssertTrue(app.buttons["settings-category-back"].exists)
            capture("\(captureName)-returned", in: app)
        }
        XCUIRemote.shared.press(.menu)
        waitForCategoryFocus("subtitles", in: app)
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    func testDirectionalSteppersAdjustWithoutMovingFocus() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        defer { capture("directional-steppers-final", in: app) }
        try focus(section("playback", in: app), in: app)
        XCUIRemote.shared.press(.select)
        var trailingEdge: CGFloat?
        for label in ["Show at least", "Jump back", "Jump forward", "Rewind on resume"] {
            let stepper = app.buttons[label]
            XCTAssertTrue(stepper.waitForExistence(timeout: 5), app.debugDescription)
            try focus(stepper, in: app)
            let initialValue = stepper.value as? String
            XCTAssertNotNil(initialValue)
            let title = app.staticTexts[label].firstMatch
            let labelInsideTarget = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in stepper.frame.contains(title.frame) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [labelInsideTarget], timeout: 3), .completed,
                           "After native scrolling settles, the focus target must contain its label.")
            let initialFrame = stepper.frame
            XCTAssertGreaterThan(initialFrame.width, 800, "The entire Settings row must receive native focus.")
            let peer = app.staticTexts["Show Up Next card"].firstMatch
            XCTAssertEqual(title.frame.minX, peer.frame.minX, accuracy: 1,
                           "Stepper text must align with neighboring setting rows.")
            XCTAssertEqual(title.frame.height, peer.frame.height, accuracy: 1)
            if let trailingEdge {
                XCTAssertEqual(initialFrame.maxX, trailingEdge, accuracy: 2)
            } else {
                trailingEdge = initialFrame.maxX
            }
            XCUIRemote.shared.press(.right)
            XCTAssertTrue(hasFocus(stepper), "Right must adjust rather than move focus.")
            XCTAssertNotEqual(stepper.value as? String, initialValue)
            XCTAssertEqual(stepper.frame.width, initialFrame.width, accuracy: 1)
            XCTAssertEqual(stepper.frame.height, initialFrame.height, accuracy: 1)
            XCTAssertEqual(stepper.frame.minX, initialFrame.minX, accuracy: 1)
            XCUIRemote.shared.press(.left)
            XCTAssertEqual(stepper.value as? String, initialValue)
            XCTAssertTrue(hasFocus(stepper))
            capture("directional-stepper-\(label)", in: app)
            XCUIRemote.shared.press(.down)
            XCTAssertFalse(hasFocus(stepper), "Down must remain native navigation.")
            try focus(stepper, in: app)
            XCUIRemote.shared.press(.up)
            XCTAssertFalse(hasFocus(stepper), "Up must remain native navigation.")
        }
        XCTAssertEqual(
            app.staticTexts["Jump back"].firstMatch.frame.height,
            app.staticTexts["Rewind on resume"].firstMatch.frame.height, accuracy: 1
        )
        #else
        throw XCTSkip("Never changes settings on a physical device.")
        #endif
    }

    func testAlignedIdentityHeadersAndCompactDetailPageControls() throws {
        #if targetEnvironment(simulator)
        let app = try launchSettings(style: "tabBar")
        let profile = app.staticTexts["settings-profile-name"]
        let everyone = app.staticTexts["settings-everyone-name"]
        XCTAssertTrue(profile.exists && everyone.exists, app.debugDescription)
        XCTAssertEqual(profile.frame.minX, everyone.frame.minX, accuracy: 2)
        XCTAssertEqual(profile.frame.height, everyone.frame.height, accuracy: 2)
        XCTAssertLessThanOrEqual(profile.frame.height, 46)
        let avatar = app.descendants(matching: .any).matching(identifier: "settings-profile-avatar").firstMatch
        let scope = app.descendants(matching: .any).matching(identifier: "settings-everyone-icon").firstMatch
        XCTAssertTrue(avatar.exists && scope.exists, app.debugDescription)
        XCTAssertEqual(avatar.frame.width, scope.frame.width, accuracy: 1)
        XCTAssertEqual(avatar.frame.height, scope.frame.height, accuracy: 1)
        XCTAssertEqual(scope.frame.width, 52, accuracy: 1)
        capture("aligned-settings-headers", in: app)
        try focus(section("profile", in: app), in: app)
        capture("everyone-circular-badge-and-divider", in: app)

        try focus(section("screensNavigation", in: app), in: app)
        XCUIRemote.shared.press(.select)
        try focus(app.buttons["settings-page-title-details"], in: app)
        XCUIRemote.shared.press(.select)
        let showScores = app.switches["Show ratings"]
        XCTAssertTrue(showScores.waitForExistence(timeout: 5), app.debugDescription)
        let back = pageBack(in: app)
        XCTAssertTrue(back.exists)
        let scroll = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.first {
            $0.buttons["settings-workspace-back"].exists
        }, "Back must be inside the page scroll view, not overlaid above it.")
        capture("detail-page-scrolling-back", in: app)
        try focus(showScores, in: app)
        let sources = app.buttons["Rating sources"]
        try focus(sources, in: app)
        XCUIRemote.shared.press(.select)
        let unavailable = app.buttons["rating-sources-unavailable"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5), app.debugDescription)
        try focus(unavailable, in: app)
        XCUIRemote.shared.press(.select)
        let imdb = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "IMDb")).firstMatch
        XCTAssertTrue(imdb.waitForExistence(timeout: 5), app.debugDescription)
        try focus(imdb, in: app)
        let original = imdb.value as? String
        capture("rating-sources-focused", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertNotEqual(imdb.value as? String, original)
        XCTAssertTrue(hasFocus(imdb))
        capture("rating-sources-toggled", in: app)
        XCUIRemote.shared.press(.select)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        let age = app.switches["Show Common Sense age"]
        try focus(age, in: app)
        XCTAssertTrue(scroll.buttons["settings-workspace-back"].exists)
        capture("detail-page-scrolled", in: app)
        try focus(back, in: app)
        capture("detail-page-back-returned", in: app)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["settings-page-title-details"].waitForExistence(timeout: 5))
        #else
        throw XCTSkip("Simulator-only Settings review.")
        #endif
    }

    private func launchSettings(
        style: String = "rail", profile: String = "Alex", kids: String = "off",
        diagnostics: Bool = false, sources: Bool = false, settingsFromStartupPicker: Bool = false,
        syncEnabled: Bool = true
    ) throws -> XCUIApplication {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["PLOZZ_SETTINGS_REVIEW"] == "1",
            "Requires the production app installed on a task-owned simulator."
        )
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.thatcube.Plozz")
        app.launchEnvironment["PLOZZ_SHOTS_SETTINGS"] = "1"
        app.launchEnvironment["PLOZZ_SHOTS_SETTINGS_NAVIGATION"] = style
        app.launchEnvironment["PLOZZ_SHOTS_SETTINGS_KIDS"] = kids
        if sources {
            app.launchEnvironment["PLOZZ_SHOTS_SETTINGS_SOURCES"] = try XCTUnwrap(
                ProcessInfo.processInfo.environment["PLOZZ_SETTINGS_SOURCE_ORIGIN"],
                "Source review requires an owned loopback fixture server."
            )
        }
        if diagnostics { app.launchEnvironment["PLZHFOCUS"] = "1" }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if !syncEnabled { app.launchArguments += ["-com.plozz.syncSetup.enabled", "NO"] }
        app.launch()
        let declineDiagnostics = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR (identifier == %@ AND label == %@)",
            "diagnostics-consent-decline", "diagnostics-consent-card", "No Thanks"
        )).firstMatch
        if declineDiagnostics.waitForExistence(timeout: 2) {
            try focus(declineDiagnostics, in: app)
            XCUIRemote.shared.press(.select)
        }
        let skipSync = app.buttons["icloud-onboarding-decline"]
        if skipSync.exists {
            try focus(skipSync, in: app)
            XCUIRemote.shared.press(.select)
            // First-run setup opens the primary profile without presenting the roster.
            if profile != "Alex" {
                XCTAssertTrue(skipSync.waitForNonExistence(timeout: 5))
                app.launch()
            }
        }
        if app.buttons["Looks good"].waitForExistence(timeout: 2) {
            try focus(app.buttons["Looks good"], in: app)
            XCUIRemote.shared.press(.select)
        }
        try completeAppearanceChoices(in: app)
        if settingsFromStartupPicker {
            let activeProfile = app.buttons.matching(NSPredicate(format: "label == %@", profile)).firstMatch
            let focused = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in self.hasFocus(activeProfile) }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, app.debugDescription)
            try openProfilePickerSettings(in: app)
            XCTAssertTrue(section("playback", in: app).waitForExistence(timeout: 20), app.debugDescription)
            try focus(section("playback", in: app), in: app)
            return app
        }
        let alex = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", profile)).firstMatch
        if app.staticTexts["Who's watching?"].exists, alex.waitForExistence(timeout: 2) {
            try focus(alex, in: app)
            XCUIRemote.shared.press(.select)
        }
        try completeAppearanceChoices(in: app)
        let keepPreviewsOff = app.buttons["live-tv-preview-disable"]
        if keepPreviewsOff.waitForExistence(timeout: 2) {
            try focus(keepPreviewsOff, in: app)
            XCUIRemote.shared.press(.select)
        }
        if sources { capture("source-fixture-entry", in: app) }
        try openSettingsIfNeeded(in: app)
        return app
    }

    private func completeAppearanceChoices(in app: XCUIApplication) throws {
        for title in [
            "Theme for this profile",
            "Choose navigation for this profile"
        ] {
            if app.staticTexts[title].waitForExistence(timeout: 2) {
                try focus(app.buttons["Continue"], in: app)
                XCUIRemote.shared.press(.select)
            }
        }
    }

    private func openSettingsIfNeeded(in app: XCUIApplication) throws {
        let playback = section("playback", in: app)
        if !playback.waitForExistence(timeout: 3) {
            XCTAssertEqual(app.state, .runningForeground, "Settings navigation requires the actual foreground app.")
            if app.buttons["profile-picker-settings"].exists {
                try openProfilePickerSettings(in: app)
                XCTAssertTrue(playback.waitForExistence(timeout: 20), app.debugDescription)
                try focus(playback, in: app)
                return
            }
            var settings = app.buttons.matching(NSPredicate(
                format: "label IN %@", ["Settings", "Réglages"]
            )).firstMatch
            let profileAction = app.buttons["top-navigation-profile"]
            if !settings.exists, profileAction.exists {
                let focusedTab = app.buttons.matching(NSPredicate(
                    format: "identifier BEGINSWITH %@ AND hasFocus == true", "top-navigation-"
                )).firstMatch
                if !focusedTab.exists { XCUIRemote.shared.press(.menu) }
                let navigationFocused = XCTNSPredicateExpectation(
                    predicate: NSPredicate { _, _ in focusedTab.exists }, object: nil
                )
                XCTAssertEqual(XCTWaiter.wait(for: [navigationFocused], timeout: 5), .completed, app.debugDescription)
                let itemCount = app.buttons.matching(NSPredicate(
                    format: "identifier BEGINSWITH %@", "top-navigation-"
                )).count
                for _ in 0..<itemCount {
                    if profileAction.hasFocus { break }
                    XCUIRemote.shared.press(.left)
                }
                XCTAssertTrue(profileAction.hasFocus, app.debugDescription)
                XCUIRemote.shared.press(.select)
                try openProfilePickerSettings(in: app)
                XCTAssertTrue(playback.waitForExistence(timeout: 20), app.debugDescription)
                try focus(playback, in: app)
                return
            }
            XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
            let sidebarCell = app.collectionViews["Sidebar"].cells
                .containing(.button, identifier: settings.identifier).firstMatch
            if sidebarCell.exists { settings = sidebarCell }
            if !settings.isEnabled {
                XCUIRemote.shared.press(.menu)
                waitForEnabled(settings)
            }
            try focus(settings, in: app, stoppingWhen: { playback.exists })
            if !playback.waitForExistence(timeout: 2) { XCUIRemote.shared.press(.select) }
        }
        XCTAssertTrue(playback.waitForExistence(timeout: 20), app.debugDescription)
        try focus(playback, in: app)
    }

    private func openProfilePickerSettings(in app: XCUIApplication) throws {
        let cog = app.buttons["profile-picker-settings"]
        XCTAssertTrue(cog.waitForExistence(timeout: 5), app.debugDescription)
        XCUIRemote.shared.press(.up)
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(cog) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, app.debugDescription)
        capture("production-profile-picker-settings-cog", in: app)
        XCUIRemote.shared.press(.select)
    }

    private func section(_ route: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "settings-section-\(route)")
            .matching(NSPredicate(format: "enabled == true")).firstMatch
    }

    private func waitForCategoryFocus(_ route: String, in app: XCUIApplication) {
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(self.section(route, in: app)) }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed,
                       "Native focus must return after the page transition. \(app.debugDescription)")
    }

    private func enterAndReturn(_ route: String, in app: XCUIApplication, usingRight: Bool = false) throws {
        let selected = section(route, in: app)
        let other = section(route == "playback" ? "subtitles" : "playback", in: app)
        let backID = switch route {
        case "liveTV": "live-tv-settings-back"
        case "myLibraries": "sources-back"
        default: "settings-category-back"
        }
        let back = pageBack(backID, in: app)
        XCUIRemote.shared.press(usingRight ? .right : .select)
        let arrived = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                !selected.exists && !other.exists && back.exists
            },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [arrived], timeout: 4), .completed,
                       "Native focus did not enter \(route). \(app.debugDescription)")
        assertCenteredSettingsColumn(in: app)
        capture("editing-\(route)", in: app)
        if route == "appearance" {
            try focus(app.buttons["settings-page-cards"], in: app)
            capture("appearance-options", in: app)
        }
        if usingRight {
            try focus(back, in: app)
            XCUIRemote.shared.press(.select)
        } else {
            XCUIRemote.shared.press(.menu)
        }
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.hasFocus(selected) && selected.isSelected && other.exists && other.isEnabled },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 4), .completed,
                       "Native focus did not return from \(route). \(app.debugDescription)")
        assertCenteredSettingsColumn(in: app)
    }

    private func waitForEnabled(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in element.exists && element.isEnabled }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    }

    private func assertInlineSettingsHeader(_ title: String, back: XCUIElement, in app: XCUIApplication) {
        let heading = app.staticTexts[title].firstMatch
        let aligned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                heading.exists && back.exists
                    && back.frame.maxX < heading.frame.minX
                    && abs(back.frame.midY - heading.frame.midY) <= 1
            }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [aligned], timeout: 5), .completed,
                       "The shared Back button and title must form one horizontal header. \(app.debugDescription)")
    }

    private func assertCenteredSettingsColumn(in app: XCUIApplication) {
        let scroll = app.scrollViews.allElementsBoundByIndex.first { scroll in
            scroll.isEnabled && scroll.buttons.allElementsBoundByIndex.contains {
                $0.isEnabled && ($0.identifier.hasPrefix("settings-section-")
                    || ["settings-category-back", "settings-workspace-back",
                        "live-tv-settings-back", "sources-back", "view-customization-back"].contains($0.identifier))
            }
        }
        guard let scroll else {
            XCTFail("No current Settings column. \(app.debugDescription)")
            return
        }
        XCTAssertEqual(scroll.frame.width, 960, accuracy: 1, "Every ordinary Settings page shares one width.")
        XCTAssertEqual(scroll.frame.midX, app.frame.midX, accuracy: 1, "Settings pages stay centered.")
    }

    private func focus(
        _ target: XCUIElement, in app: XCUIApplication, stoppingWhen: () -> Bool = { false }
    ) throws {
        guard target.waitForExistence(timeout: 5) else {
            XCTFail("Missing focus target. \(app.debugDescription)")
            return
        }
        if target.identifier == "settings-profile-edit" {
            try focus(app.buttons["settings-profile-switch"], in: app)
            let restingWidth = target.frame.width
            XCUIRemote.shared.press(.right)
            let arrived = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                self.hasFocus(target) || target.frame.width > restingWidth + 2
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [arrived], timeout: 5), .completed, app.debugDescription)
            return
        }
        var requestedNavigation = false
        var lastDirection: XCUIRemote.Button = .left
        for _ in 0..<35 {
            if stoppingWhen() { return }
            if hasFocus(target) { return }
            let nativeFocused = app.descendants(matching: .any)
                .matching(NSPredicate(format: "hasFocus == true")).firstMatch
            let selected = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings-section-"))
                .allElementsBoundByIndex.first(where: \.isSelected)
            guard let focused = nativeFocused.exists ? nativeFocused : selected else {
                if !requestedNavigation && target.label == "Settings" {
                    XCUIRemote.shared.press(.menu)
                    requestedNavigation = true
                } else {
                    // Single-label SwiftUI buttons can highlight without
                    // exposing accessibility focus.
                    XCUIRemote.shared.press(lastDirection)
                }
                continue
            }
            let from = focused.frame
            let to = target.frame
            let playback = section("playback", in: app)
            let fullWidthSettings = pageBack("settings-category-back", in: app).exists
                || pageBack(in: app).exists || pageBack("live-tv-settings-back", in: app).exists
                || pageBack("sources-back", in: app).exists
                || app.navigationBars["Customize Home"].exists
            let sameDetail = fullWidthSettings
                || (playback.exists && from.minX > playback.frame.maxX && to.minX > playback.frame.maxX)
            if sameDetail && to.maxY <= from.minY {
                lastDirection = .up
            } else if sameDetail && to.minY >= from.maxY {
                lastDirection = .down
            } else if to.minX > from.maxX {
                lastDirection = .right
            } else if to.maxX < from.minX {
                lastDirection = .left
            } else if min(to.maxY, from.maxY) > max(to.minY, from.minY),
                      abs(to.midX - from.midX) > abs(to.midY - from.midY) {
                lastDirection = to.midX > from.midX ? .right : .left
            } else {
                lastDirection = to.midY < from.midY ? .up : .down
            }
            XCUIRemote.shared.press(lastDirection)
        }
        capture("unreachable-focus-\(target.identifier)", in: app)
        XCTFail("Could not focus \(target.identifier) \(target.label). \(app.debugDescription)")
    }

    private func hasFocus(_ target: XCUIElement) -> Bool {
        guard target.exists, target.isEnabled else { return false }
        if target.identifier == "settings-profile-switch" {
            // The button may omit accessibility focus. Only actual native focus moves
            // the profile name.
            let name = target.staticTexts["settings-profile-name"]
            if name.exists, abs(name.frame.midY - target.frame.midY + 17) < 1 { return true }
        }
        // Section selection reflects live FocusState, not the saved section. Nested UIKit
        // hosts may omit the accessibility focus trait.
        if target.identifier.hasPrefix("settings-section-"), target.isSelected { return true }
        return target.hasFocus || target.descendants(matching: .any)
            .matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
    }

    private func pageBack(_ identifier: String = "settings-workspace-back", in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: identifier)
            .matching(NSPredicate(format: "enabled == true")).firstMatch
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "settings-native-\(name)"
        image.lifetime = .keepAlways
        add(image)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "settings-native-\(name)-accessibility"
        tree.lifetime = .keepAlways
        add(tree)
    }
}
