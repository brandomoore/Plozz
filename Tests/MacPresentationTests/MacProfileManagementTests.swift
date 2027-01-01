import AppKit
import CoreModels
import FeatureAuthCore
import ProviderPlex
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacProfileManagementTests: XCTestCase {
    private func household() throws -> (MacSession, AccountStore, ProfileStore) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        profiles.setFirstRunProfileSetupComplete(true)
        return (MacSession(defaults: defaults, initialVolume: 0), AccountStore(secureStore: InMemorySecureStore()), profiles)
    }

    private func account(_ id: String, provider: ProviderKind, in store: AccountStore) throws -> Account {
        let server = MediaServer(id: id, name: id, baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: provider)
        return try store.registerAuthenticatedSession(.init(server: server, userID: "owner", userName: "Owner",
                                                            deviceID: "test", accessToken: "fixture")).account
    }

    private func largeProfile() throws -> (MacSession, ProfileStore, [String], Profile, Profile) {
        let (session, store, profiles) = try household()
        let names = ["North", "South"] + (2..<20).map { "Server \($0)" }
        let ids = try names.map { try account($0, provider: .jellyfin, in: store).id }
        let peer = Profile(id: ProfileStore.defaultProfileID, name: "Other")
        let profile = Profile(name: "Viewer")
        profiles.saveProfiles([peer, profile])
        profiles.setActiveAccountIDs([ids[1]], forProfile: peer.id)
        profiles.setActiveAccountIDs(ids, forProfile: profile.id)
        profiles.setActiveProfileID(profile.id)
        session.restore { store }
        let root = try XCTUnwrap(session.library)
        for owner in [root] + root.additional {
            owner.libraries = (0..<6).map { .init(id: "films-\($0)", title: "Films \($0)", kind: .movie) }
        }
        return (session, profiles, ids, profile, peer)
    }

    private func controls<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        if let control = view as? T { return [control] }
        return view.subviews.flatMap { controls(type, in: $0) }
    }

    private func press(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            if modifiers.contains(.command) || code == 53 {
                XCTAssertTrue(window.performKeyEquivalent(with: event))
                return
            }
            window.sendEvent(event)
        }
    }

    private func toggle(_ label: String, in content: NSView, usingKeyboard: Bool = true) async throws {
        let window = try XCTUnwrap(content.window)
        let point = try await renderedPoint(label, in: content)
        let table = try XCTUnwrap(controls(NSTableView.self, in: content).first)
        let row = table.row(at: table.convert(point, from: nil))
        func mountedSwitch() -> NSSwitch? {
            guard let view = table.rowView(atRow: row, makeIfNecessary: false) else { return nil }
            return controls(NSSwitch.self, in: view).first
        }
        let control = try XCTUnwrap(mountedSwitch())
        XCTAssertEqual(control.state, .on)
        XCTAssertTrue(control.isEnabled)
        if usingKeyboard {
            XCTAssertTrue(window.makeFirstResponder(control))
            XCTAssertTrue(window.firstResponder === control)
            try press(" ", code: 49, in: window)
        } else {
            try click(window, at: point)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while mountedSwitch()?.state != .off, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(mountedSwitch()?.state, .off, "\(label) row \(row); original still mounted: \(mountedSwitch() === control)")
    }

    func testManageProfilesUsesOneSheetSurfaceAndKeepsPictureControlsReachable() async throws {
        let (session, store, profiles) = try household()
        let source = try account("Cinema", provider: .jellyfin, in: store)
        let profile = Profile(id: ProfileStore.defaultProfileID, name: "Morgan", avatarSymbol: "film.fill")
        profiles.saveProfiles([profile, Profile(name: "Taylor")])
        profiles.setActiveAccountIDs([source.id], forProfile: profile.id)
        profiles.setActiveProfileID(profile.id)
        session.restore { store }
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.libraries = [.init(id: "movies", title: "Movies", kind: .movie),
                             .init(id: "shows", title: "TV Shows", kind: .series)]
        for scheme in [ColorScheme.dark, .light] {
            library.viewer.appearance.theme = scheme == .dark ? .dark : .light
            @Bindable var presentation = ProfilePresentation()
            let host = NSHostingView(rootView: MacPageBackground(settings: true)
                .sheet(isPresented: $presentation.presented) {
                    MacProfileManagement(session: session) { _, _ in XCTFail("Unexpected Plex selection") }
                }
                .environment(session).environment(\.locale, Locale(identifier: "en_US"))
                .macAppearance(library.viewer.appearance))
            host.sizingOptions = []
            let window = backgroundFixturePanel(size: .init(width: 720, height: 620))
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }
            try await waitForSheet(window, open: true)
            let sheet = try XCTUnwrap(window.attachedSheet)
            let content = try XCTUnwrap(sheet.contentView)
            try await waitForProfileControls(in: content)
            let table = try XCTUnwrap(controls(NSTableView.self, in: content).first)
            let pictureRow = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: false))
            let picture = pictureRow.convert(CGPoint(x: pictureRow.bounds.midX, y: pictureRow.bounds.midY), to: nil)
            let image = try await compositedFixture(sheet)
            try captureControl(image, name: scheme == .dark ? "Manage-Profiles-Dark" : "Manage-Profiles-Light")
            let scroll = try XCTUnwrap(table.enclosingScrollView)
            let bounds = scroll.convert(scroll.bounds, to: nil)
            func sample(_ x: CGFloat) throws -> NSColor {
                let scale = sheet.backingScaleFactor
                return try XCTUnwrap(image.colorAt(x: Int(x * scale), y: Int((sheet.frame.height - picture.y) * scale))?
                    .usingColorSpace(.sRGB))
            }
            let outside = try sample(bounds.minX - 5)
            let inside = try sample(bounds.minX + 3)
            XCTAssertEqual(inside.brightnessComponent, outside.brightnessComponent, accuracy: 0.008)
            XCTAssertGreaterThan(try sample(picture.x - 36).saturationComponent, 0.4, "Expected the full-size profile picture")
            try click(sheet, at: picture)
            let deadline = ContinuousClock.now + .seconds(3)
            while controls(NSSegmentedControl.self, in: content).isEmpty {
                guard ContinuousClock.now < deadline else { return XCTFail("Picture options did not open") }
                try await Task.sleep(for: .milliseconds(20))
            }
            if scheme == .dark {
                try captureControl(await compositedFixture(sheet), name: "Manage-Profiles-Picture")
            }
            try press("\u{1b}", code: 53, in: sheet)
            try await waitForSheet(window, open: false)
        }
    }

    @Observable fileprivate final class ProfilePresentation {
        var presented = true
    }

    private func waitForProfileControls(in content: NSView) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while controls(NSSwitch.self, in: content).count < 2 {
            guard ContinuousClock.now < deadline else { return XCTFail("Missing profile and server toggles") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testKeyboardDiscardsOrSavesServerAndLibraryAfterRowReuse() async throws {
        let (session, profiles, ids, profile, peer) = try largeProfile()
        defer { session.library?.deactivate() }
        let host = NSHostingView(rootView: MacProfilesSettings(session: session)
            .environment(session).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 650, height: 580))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let saved = HomeLibraryVisibilityStore(defaults: session.cloud.defaults, namespace: profile.id)
        let lastLibrary = "\(try XCTUnwrap(ids.last)):films-5"
        for save in [false, true] {
            try click(window, at: await renderedPoint("Manage Profiles", in: host))
            try await waitForSheet(window, open: true)
            let sheet = try XCTUnwrap(window.attachedSheet)
            let content = try XCTUnwrap(sheet.contentView)
            try await toggle("North", in: content)
            let table = try XCTUnwrap(controls(NSTableView.self, in: content).first)
            XCTAssertTrue(sheet.makeFirstResponder(table))
            try press("\u{f72b}", code: 119, modifiers: [.function, .numericPad], in: sheet)
            try await toggle("Films 5", in: content)
            XCTAssertGreaterThan(table.rows(in: table.visibleRect).location, 120)
            XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: profile.id), ids)
            XCTAssertTrue(saved.load().disabledKeys.isEmpty)
            if save {
                XCTAssertTrue(sheet.makeFirstResponder(table))
                try press("\u{f729}", code: 115, modifiers: [.function, .numericPad], in: sheet)
                _ = try await renderedPoint("North", in: content)
                try press("s", code: 1, modifiers: .command, in: sheet)
            } else {
                try press("\u{1b}", code: 53, in: sheet)
            }
            try await waitForSheet(window, open: false)
            XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: profile.id), save ? Array(ids.dropFirst()) : ids)
            XCTAssertEqual(saved.load().disabledKeys, save ? [lastLibrary] : [])
            XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: peer.id), [ids[1]])
        }
    }

    func testSwitchingEditorsDiscardsUnsavedDraftsWithoutSwitchingViewers() async throws {
        let (session, profiles, ids, profile, peer) = try largeProfile()
        defer { session.library?.deactivate() }
        let window = offscreenWindow(size: .init(width: 650, height: 580))
        window.contentView = NSHostingView(rootView: Color.clear.sheet(isPresented: .constant(true)) {
            MacProfileManagement(session: session) { _, _ in XCTFail() }
                .pickerStyle(.segmented).environment(session).environment(\.locale, Locale(identifier: "en_US"))
        })
        window.orderBack(nil)
        defer { window.close() }
        try await waitForSheet(window, open: true)
        let host = try XCTUnwrap(window.attachedSheet?.contentView)

        func select(_ name: String) async throws {
            let picker = try XCTUnwrap(controls(NSSegmentedControl.self, in: host).first)
            picker.selectedSegment = try XCTUnwrap((0..<picker.segmentCount).first { picker.label(forSegment: $0) == name })
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
            let deadline = ContinuousClock.now + .seconds(3)
            while !controls(NSTextField.self, in: host).contains(where: { $0.stringValue == name }) {
                guard ContinuousClock.now < deadline else { return XCTFail("Missing draft for \(name)") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await toggle("North", in: host, usingKeyboard: false)
        try await select(peer.name)
        try await toggle("South", in: host, usingKeyboard: false)
        try await select(profile.name)
        try await toggle("North", in: host, usingKeyboard: false)
        try await select(peer.name)
        try await toggle("South", in: host, usingKeyboard: false)
        XCTAssertEqual(session.profileID, profile.id)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: profile.id), ids)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: peer.id), [ids[1]])
    }

    func testLargeProfileKeepsDraftAcrossRecycledRowsUntilSave() async throws {
        let (session, profiles, ids, profile, peer) = try largeProfile()
        defer { session.library?.deactivate() }
        let root = try XCTUnwrap(session.library)
        let host = NSHostingView(rootView: MacProfileManagement(session: session) { _, _ in XCTFail("Unexpected Plex selection") }
            .environment(session).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 510, height: 560))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        let north = try await renderedPoint("North", in: host)
        XCTAssertLessThan(controls(NSSwitch.self, in: host).count, ids.count,
                          "The editor should not mount the entire inventory at once.")
        let table = try XCTUnwrap(controls(NSTableView.self, in: host).first)
        let serverRow = table.row(at: table.convert(north, from: nil))
        let initialCount = table.numberOfRows
        XCTAssertGreaterThan(initialCount, 120)
        try click(window, at: north)
        let deadline = ContinuousClock.now + .seconds(3)
        while table.numberOfRows == initialCount, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(table.numberOfRows, initialCount - 7, "Remove just North's header and six libraries.")
        table.scrollRowToVisible(serverRow + ids.count + 4)
        try click(window, at: await renderedPoint("Films 0", in: host))
        table.scrollRowToVisible(table.numberOfRows - 1)
        let save = try await renderedPoint("Save", in: host)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: profile.id), ids)
        XCTAssertTrue(root.home.visibility.disabledKeys.isEmpty)
        try click(window, at: save)
        let saved = ContinuousClock.now + .seconds(3)
        while root.active, ContinuousClock.now < saved { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(root.active)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: profile.id), Array(ids.dropFirst()))
        XCTAssertEqual(session.viewer?.home.visibility.disabledKeys, ["\(ids[1]):films-0"])
        session.select(profile: peer.id)
        XCTAssertEqual(session.accounts.map(\.id), [ids[1]])
        XCTAssertEqual(session.viewer?.home.visibility.disabledKeys, [])
    }

    func testSourcesOpensSignInAndProfileAccessInSettings() async throws {
        let (session, store, profiles) = try household()
        let sources = try [account("Cinema", provider: .emby, in: store), account("Family", provider: .plex, in: store)]
        let profile = Profile(id: ProfileStore.defaultProfileID, name: "Viewer")
        profiles.saveProfiles([profile])
        profiles.setActiveAccountIDs(sources.map(\.id), forProfile: profile.id)
        profiles.setActiveProfileID(profile.id)
        session.restore { store }
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let cinema = try XCTUnwrap(root.source(sources[0].id))
        cinema.libraries = [.init(id: "movies", title: "Movies", kind: .movie),
                            .init(id: "shows", title: "TV Shows", kind: .series)]
        let family = try XCTUnwrap(root.source(sources[1].id))
        family.libraries = [.init(id: "movies", title: "Movies", kind: .movie)]
        XCTAssertEqual(MacSettingsCatalog(session: session).pages["sources-add-source"], .libraries)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .libraries)
            .defaultAppStorage(session.cloud.defaults).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.appearsActive, true).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 800, height: 620))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let point = try await renderedPoint("Cinema", in: host, capture: "Sources-accounts")
        try click(window, at: point)
        _ = try await renderedPoint("Rename source", in: host, capture: "Sources-expanded")
        try click(window, at: try await renderedPoint("Movies", in: host))
        XCTAssertFalse(root.home.isEnabled("\(cinema.account.id):movies"))
        XCTAssertTrue(root.home.isEnabled("\(family.account.id):movies"))
        try queueClick(window, at: try await renderedPoint("Add Source", in: host))
        try await waitForSheet(window, open: true)
        XCTAssertEqual(session.serverSheet, .settings)
        let picker = try XCTUnwrap(window.attachedSheet)
        _ = try await renderedPoint("Connect a server", in: XCTUnwrap(picker.contentView), capture: "Sources-add")
        try press("\u{1b}", code: 53, in: picker)
        try await waitForSheet(window, open: false)
        XCTAssertFalse(session.choosingServer)
        try queueClick(window, at: try await renderedPoint("Manage Profiles", in: host))
        try await waitForSheet(window, open: true)
        let editor = try XCTUnwrap(window.attachedSheet)
        _ = try await renderedPoint("Cinema", in: XCTUnwrap(editor.contentView), capture: "Sources-profiles")
        try press("\u{1b}", code: 53, in: editor)
        try await waitForSheet(window, open: false)
    }

    func testSidebarLabelsOnlyDisambiguateAccountsWithIncludedLibraries() throws {
        let (session, store, profiles) = try household()
        let first = try account("North", provider: .jellyfin, in: store)
        let second = try account("South", provider: .plex, in: store)
        let profile = Profile(id: ProfileStore.defaultProfileID, name: "Viewer")
        profiles.saveProfiles([profile])
        profiles.setActiveAccountIDs([first.id, second.id], forProfile: profile.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        let root = try XCTUnwrap(session.library)
        let north = try XCTUnwrap(root.source(first.id))
        let south = try XCTUnwrap(root.source(second.id))
        north.libraries = [.init(id: "films", title: "Movies", kind: .movie), .init(id: "tv", title: "TV", kind: .series)]
        south.libraries = []
        func source(_ account: Account) throws -> String? {
            let plan = MacNavigationPlan(library: root)
            return try XCTUnwrap(plan.shortcuts["\(account.id):films"]?.rows.first).source
        }
        XCTAssertNil(try source(first))
        south.libraries = [.init(id: "films", title: "Movies", kind: .movie)]
        XCTAssertEqual(try source(first), "North · Owner")
        XCTAssertEqual(try source(second), "South · Owner")
        root.home.setEnabled(false, for: "\(second.id):films")
        XCTAssertNil(try source(first))
    }

    func testRenameSourceUpdatesOnlyTheSelectedAccountAndSurvivesRelaunch() async throws {
        let (session, store, profiles) = try household()
        let server = MediaServer(id: "cinema", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        let accounts = try ["East", "West"].map { user in
            try store.registerAuthenticatedSession(.init(server: server, userID: user, userName: user,
                                                         deviceID: "test", accessToken: "fixture")).account
        }
        let original = Profile(id: ProfileStore.defaultProfileID, name: "Owner")
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([original, guest])
        let ids = accounts.map(\.id)
        profiles.setActiveAccountIDs(ids + ["offline"], forProfile: original.id)
        profiles.setActiveAccountIDs(ids, forProfile: guest.id)
        profiles.setActiveProfileID(original.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        let root = try XCTUnwrap(session.library)
        let peer = try XCTUnwrap(root.additional.first)
        let ownerID = root.account.id
        let peerID = peer.account.id
        XCTAssertNotEqual(ownerID, peerID)
        XCTAssertEqual(root.sourceName, peer.sourceName)
        XCTAssertEqual(MacSettingsCatalog(session: session).pages["mac-rename-source"], .libraries)
        let host = NSHostingView(rootView: MacSourcesSettings(session: session)
            .formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\._accessibilityReduceMotion, true))
        host.sizingOptions = []
        let window = backgroundFixturePanel(size: .init(width: 560, height: 400))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try click(window, at: try await renderedPoint(root.account.userName, in: host))
        try click(window, at: try await renderedPoint("Rename source", in: host))
        let deadline = ContinuousClock.now + .seconds(3)
        while !(window.attachedSheet?.firstResponder is NSTextView), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, "Cinema")
        editor.insertText("  Harbor  ", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        XCTAssertTrue(sheet.makeFirstResponder(nil))
        await Task.yield()
        try click(sheet, at: .init(x: 340, y: 30))
        await Task.yield()
        XCTAssertTrue(session.library === root)
        XCTAssertEqual(root.sourceName, "Harbor")
        XCTAssertEqual(peer.sourceName, "Cinema")
        XCTAssertEqual(session.activeProfile?.sourceNames, [ownerID: "Harbor"])
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: original.id), ids + ["offline"])
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: guest.id), ids)
        XCTAssertTrue(store.loadAccounts().allSatisfy { $0.server.name == "Cinema" })
        for owner in [root, peer] { owner.libraries = [.init(id: "films", title: "Movies", kind: .movie)] }
        let plan = MacNavigationPlan(library: root)
        XCTAssertEqual(plan.shortcuts["\(ownerID):films"]?.rows.first?.source, "Harbor · \(root.account.userName)")
        XCTAssertEqual(plan.shortcuts["\(peerID):films"]?.rows.first?.source, "Cinema · \(peer.account.userName)")
        XCTAssertEqual(root.homeLibraries.map(\.serverName), ["Harbor", "Cinema"])

        let restored = MacSession(defaults: session.cloud.defaults, initialVolume: 0)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        XCTAssertEqual(restored.library?.source(ownerID)?.sourceName, "Harbor")
        restored.select(profile: guest.id)
        XCTAssertEqual(restored.library?.source(ownerID)?.sourceName, "Cinema")
        XCTAssertEqual(restored.library?.source(peerID)?.sourceName, "Cinema")
    }

    func testSourceRenameRejectsInvalidNamesAndStaleEditors() throws {
        let (session, store, profiles) = try household()
        let source = try account("cinema", provider: .emby, in: store)
        let owner = Profile(id: ProfileStore.defaultProfileID, name: "Owner")
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([owner, guest])
        for profile in [owner, guest] { profiles.setActiveAccountIDs([source.id], forProfile: profile.id) }
        profiles.setActiveProfileID(owner.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        let first = try MacHousehold(session: session)
        XCTAssertThrowsError(try first.renameSource(source, to: "  \n ", in: session))
        XCTAssertThrowsError(try first.renameSource(source, to: String(repeating: "é", count: 257), in: session))
        session.select(profile: guest.id)
        XCTAssertThrowsError(try first.renameSource(source, to: "Wrong viewer", in: session))
        session.select(profile: owner.id)
        XCTAssertThrowsError(try first.renameSource(source, to: "Retired", in: session))
        let stale = try MacHousehold(session: session)
        try MacHousehold(session: session).renameSource(source, to: "Current", in: session)
        XCTAssertThrowsError(try stale.renameSource(source, to: "Outdated", in: session))
        let revoked = try MacHousehold(session: session)
        profiles.setActiveAccountIDs([], forProfile: owner.id)
        XCTAssertThrowsError(try revoked.renameSource(source, to: "Removed", in: session))
        XCTAssertEqual(try profiles.readProfiles().first?.sourceNames, [source.id: "Current"])
        XCTAssertNil(try profiles.readProfiles().last?.sourceNames)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: owner.id), [])
    }

    func testLegacyMembershipFreezesOnceWithoutReplacingEmptySelectionsOrExistingSettings() throws {
        let (session, store, profiles) = try household()
        let first = try account("first", provider: .jellyfin, in: store)
        let excluded = try account("second", provider: .emby, in: store)
        store.setActiveAccountIDs([first.id])
        let original = Profile(id: ProfileStore.defaultProfileID, name: "Original", avatarEmoji: "🍿")
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([original, guest])
        profiles.setActiveAccountIDs([], forProfile: guest.id)
        profiles.setActiveProfileID(original.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        XCTAssertEqual(session.activeProfile, original)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: original.id), [first.id])
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: guest.id), [])
        let viewer = try XCTUnwrap(session.viewer)
        XCTAssertNil(viewer.namespace)
        viewer.home.setEnabled(false, for: "\(first.id):movies")
        store.setActiveAccountIDs([excluded.id, first.id])
        let restored = MacSession(defaults: session.cloud.defaults)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        XCTAssertEqual(restored.accounts.map(\.id), [first.id])
        XCTAssertFalse(try XCTUnwrap(restored.viewer).home.isEnabled("\(first.id):movies"))
        restored.select(profile: guest.id)
        XCTAssertTrue(restored.accounts.isEmpty)
        XCTAssertEqual(restored.viewer?.namespace, guest.id)
    }

    func testBoundViewerKeepsIdentityAndOnlyEditsOwnAppearanceAfterAuthorization() async throws {
        let (session, store, profiles) = try household()
        let source = try account("cinema", provider: .plex, in: store)
        let family = try account("family", provider: .jellyfin, in: store)
        let adult = Profile(name: "Adult")
        let binding = PlexHomeUserBinding(homeUserID: "kid", name: "Kid", requiresPIN: true, isManaged: true)
        let child = Profile(name: "Child", plexHomeUserBindings: [source.id: binding], isKidsProfile: true,
                            plexHomeImportIdentity: .init(ownerUserID: source.userID, homeUserID: "kid"))
        profiles.saveProfiles([adult, child])
        profiles.setActiveAccountIDs([source.id, family.id], forProfile: adult.id)
        profiles.setActiveAccountIDs([source.id, "offline"], forProfile: child.id)
        profiles.setActiveProfileID(adult.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        let edit = try MacHousehold(session: session).edit(child)
        XCTAssertThrowsError(try edit.save(in: session, name: child.name, selected: ["offline"], kids: true))
        XCTAssertThrowsError(try edit.save(in: session, name: child.name, selected: [source.id], kids: true))
        try edit.save(in: session, name: "  Cinema  ", selected: [source.id, "offline", family.id], kids: true)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: child.id), [source.id, "offline", family.id])
        let renamed = try XCTUnwrap(session.roster.first { $0.id == child.id })
        XCTAssertEqual(renamed.name, "Cinema")
        XCTAssertEqual(renamed.plexHomeUserBindings, child.plexHomeUserBindings)
        XCTAssertEqual(renamed.plexHomeImportIdentity, child.plexHomeImportIdentity)

        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"uuid":"kid","title":"Kid","restricted":true,"protected":true}]}"#)
        http.stub(pathSuffix: "/api/v2/home/users/kid/switch", json: #"{"authToken":"cloud-fixture"}"#)
        http.stub(pathSuffix: "/api/v2/resources", json: #"[{"clientIdentifier":"cinema","provides":"server","accessToken":"viewer-fixture"}]"#)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        session.select(profile: child.id)
        XCTAssertThrowsError(try MacHousehold(session: session))
        let request = try XCTUnwrap(session.plexHome.pending)
        let challenge = try await session.advancePlexSwitch(request, challenge: nil, pin: "")
        _ = try await session.advancePlexSwitch(request, challenge: challenge, pin: "1234")
        let library = try XCTUnwrap(session.library)
        XCTAssertFalse(session.canManageProfiles)
        XCTAssertFalse(session.canOpenFile)
        XCTAssertNil(MacSettingsCatalog(session: session).pages["sources-add-source"])
        let own = try MacHousehold(session: session)
        XCTAssertEqual(own.profiles, [renamed])
        XCTAssertThrowsError(try own.renameSource(library.account, to: "Restricted", in: session))
        XCTAssertNil(MacSettingsCatalog(session: session).pages["mac-rename-source"])
        XCTAssertThrowsError(try own.edit(adult))
        let cosmetics = try own.edit(renamed)
        let selected: Set<String> = [source.id, "offline", family.id]
        XCTAssertThrowsError(try cosmetics.save(in: session, name: "Wrong", selected: selected, kids: false))
        XCTAssertThrowsError(try cosmetics.delete(in: session))
        try cosmetics.save(in: session, name: "Movies", avatar: .emoji("🎥", color: 3), selected: selected, kids: true)
        XCTAssertTrue(session.library === library)
        XCTAssertEqual(library.resolvedAccount.plexHomeUserID, "kid")
        XCTAssertEqual(session.activeProfile?.avatarEmoji, "🎥")
        XCTAssertEqual(session.activeProfile?.plexHomeUserBindings, child.plexHomeUserBindings)
        XCTAssertEqual(store.loadAccounts().first { $0.id == source.id }?.userID, "owner")
    }

    func testEnablingPlexWaitsForIdentityAcrossCancellationAndRelaunch() throws {
        let (session, store, profiles) = try household()
        let source = try account("cinema", provider: .plex, in: store)
        let adult = Profile(name: "Adult")
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([adult, guest])
        profiles.setActiveAccountIDs([source.id], forProfile: adult.id)
        profiles.setActiveAccountIDs([], forProfile: guest.id)
        profiles.setActiveProfileID(adult.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        try session.saveAccess(guest, membership: [], selected: [source.id], kids: false)
        session.select(profile: guest.id)
        XCTAssertEqual(session.plexHome.pending?.selection.target.pendingIdentityAccountIDs, [source.id])
        session.cancelPlexSwitch()
        XCTAssertEqual(session.viewer?.profileID, adult.id)
        let restored = MacSession(defaults: session.cloud.defaults)
        restored.restore { store }
        defer { restored.library?.deactivate() }
        restored.select(profile: guest.id)
        XCTAssertEqual(restored.plexHome.pending?.selection.target.id, guest.id)
        XCTAssertEqual(restored.viewer?.profileID, adult.id)
    }

    func testFullWindowPlexChooserShowsEveryHomeUserWithoutScrolling() async throws {
        let (session, store, profiles) = try household()
        let source = try account("cinema", provider: .plex, in: store)
        let adult = Profile(name: "Adult")
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([adult, guest])
        profiles.setActiveAccountIDs([source.id], forProfile: adult.id)
        profiles.setActiveAccountIDs([], forProfile: guest.id)
        profiles.setActiveProfileID(adult.id)
        session.restore { store }
        defer { session.cancelPlexSwitch(); session.library?.deactivate() }
        let names = ["Alex", "Bailey", "Casey", "Drew", "Emery", "Finley", "Harper", "Jordan", "Morgan", "Parker", "Quinn", "Rowan"]
        let users = names.map { #"{"uuid":"\#($0)","title":"\#($0)","protected":\#($0 == "Alex")}"# }.joined(separator: ",")
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[\#(users)]}"#)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        try session.saveAccess(guest, membership: [], selected: [source.id], kids: false)
        session.select(profile: guest.id)
        let request = try XCTUnwrap(session.plexHome.pending)
        let size = CGSize(width: 1000, height: 700)
        let identity = MacProfileChoiceLabel(profile: guest, size: 96, namespace: Namespace().wrappedValue)
        let host = NSHostingView(rootView: MacPlexUnlock(session: session, request: request,
                                                         chooser: .init(identity: identity, size: size, fromGrid: true))
            .frame(width: size.width, height: size.height).macSheetSurface().environment(session)
            .environment(\.themePalette, .dark).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let window = offscreenWindow(size: size)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        let first = try await renderedPoint("Alex", in: host, capture: "Plex-chooser-full-window")
        let last = try await renderedPoint("Rowan", in: host)
        XCTAssertEqual(abs(first.y - last.y), 440, accuracy: 4)
    }

    func testLockedEditorProofDoesNotAuthorizeActivationOrSurviveReplacement() async throws {
        let (session, store, profiles) = try household()
        let owner = Profile(id: ProfileStore.defaultProfileID, name: "Owner")
        let locked = Profile(name: "Private", lock: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 10)))
        profiles.saveProfiles([owner, locked])
        profiles.setActiveAccountIDs([], forProfile: owner.id)
        profiles.setActiveAccountIDs([], forProfile: locked.id)
        profiles.setActiveProfileID(owner.id)
        session.restore { store }
        let household = try MacHousehold(session: session)
        XCTAssertThrowsError(try household.edit(owner).delete(in: session))
        let edit = try household.edit(locked)
        XCTAssertThrowsError(try edit.delete(in: session))
        XCTAssertThrowsError(try edit.save(in: session, name: "Wrong", selected: [], kids: false))
        do {
            _ = try await edit.unlocked(in: session, pin: "1111")
            XCTFail("Incorrect PIN allowed editing")
        } catch AppError.accessRestricted {}
        let cancelled = Task { try await edit.unlocked(in: session, pin: "1234") }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled proof allowed editing")
        } catch is CancellationError {}
        let unlocked = try await edit.unlocked(in: session, pin: "1234")
        session.select(profile: locked.id)
        XCTAssertEqual(session.unlockRequest?.profile.id, locked.id)
        XCTAssertThrowsError(try unlocked.delete(in: session))
        session.unlockRequest = nil
        session.select(profile: owner.id)
        XCTAssertThrowsError(try unlocked.delete(in: session))
        let fresh = try await MacHousehold(session: session).edit(locked).unlocked(in: session, pin: "1234")
        profiles.setActiveAccountIDs(["changed"], forProfile: locked.id)
        XCTAssertThrowsError(try fresh.delete(in: session))
        XCTAssertEqual(try profiles.readProfiles(), [owner, locked])
    }

    func testLastManagerCannotBeRemovedOrRestrictedAndChildDeletionKeepsTheHouseholdPIN() throws {
        let (session, store, profiles) = try household()
        let manager = Profile(name: "Parent", parentalPIN: try XCTUnwrap(ParentalPIN.make(pin: "2468")))
        let child = Profile(name: "Child", isKidsProfile: true)
        profiles.saveProfiles([manager, child])
        profiles.setActiveAccountIDs([], forProfile: manager.id)
        profiles.setActiveAccountIDs([], forProfile: child.id)
        profiles.setActiveProfileID(manager.id)
        session.restore { store }
        let viewer = try XCTUnwrap(session.viewer)
        let household = try MacHousehold(session: session)
        let edit = try household.edit(manager)
        XCTAssertThrowsError(try edit.delete(in: session))
        XCTAssertThrowsError(try edit.save(in: session, name: "Parent", selected: [], kids: true))
        try household.edit(child).delete(in: session)
        XCTAssertTrue(session.viewer === viewer)
        XCTAssertEqual(try profiles.readProfiles(), [manager])
        XCTAssertEqual(try session.managementModel().parentalPIN, manager.parentalPIN)
    }

    func testDeletingActiveViewerRetiresLibraryAndGatesLockedFallbackWithoutRemovingAccounts() async throws {
        let (session, store, profiles) = try household()
        let source = try account("family", provider: .emby, in: store)
        let owner = Profile(id: ProfileStore.defaultProfileID, name: "Owner",
                            lock: try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 10)))
        let guest = Profile(name: "Guest")
        profiles.saveProfiles([owner, guest])
        for profile in [owner, guest] { profiles.setActiveAccountIDs([source.id], forProfile: profile.id) }
        profiles.setActiveProfileID(guest.id)
        session.restore { store }
        defer { session.library?.deactivate() }
        let previous = try XCTUnwrap(session.library)
        try MacHousehold(session: session).edit(guest).delete(in: session)
        XCTAssertFalse(previous.active)
        XCTAssertNil(session.library)
        XCTAssertNil(session.viewer)
        XCTAssertEqual(try profiles.readProfiles(), [owner])
        XCTAssertNil(try profiles.readActiveAccountIDs(forProfile: guest.id))
        XCTAssertEqual(store.loadAccounts(), [source])
        try await session.unlock(XCTUnwrap(session.unlockRequest), pin: "1234")
        XCTAssertEqual(session.library?.account.id, source.id)
        XCTAssertThrowsError(try MacHousehold(session: session).edit(owner).delete(in: session))
    }
}
