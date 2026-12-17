import AppKit
import CoreModels
import FeatureAuthCore
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacContinueWatchingSettingsTests: XCTestCase {
    func testCardAndProgressStoresKeepLegacyDefaultAndGuestSeparate() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacy = CardCaptionSettings(preference: .hide)
        legacy.setOverride(.show, for: .continueWatching)
        CardCaptionSettingsStore(defaults: defaults).save(legacy)
        WatchStatusIndicatorSettingsStore(defaults: defaults).saveShowsProgressBars(false)

        let guest = MacViewer(profileID: "guest", defaults: defaults)
        XCTAssertEqual(guest.cards.captions, .default)
        XCTAssertTrue(guest.watchStatus.showsProgressBars)
        guest.cards.style = .framed
        guest.cards.focusStyle = .outlined
        guest.cards.artwork.preference = .library
        guest.cards.captions.setOverride(.hide, for: .continueWatching)
        guest.watchStatus.showsProgressBars = false

        let restored = MacViewer(profileID: "guest", defaults: defaults)
        XCTAssertEqual(restored.cards.style, .framed)
        XCTAssertEqual(restored.cards.focusStyle, .outlined)
        XCTAssertEqual(restored.cards.artwork.preference, .library)
        XCTAssertEqual(restored.cards.captions.customization(in: .continueWatching), .hide)
        XCTAssertFalse(restored.watchStatus.showsProgressBars)
        restored.watchStatus.showsProgressBars = true

        let primary = MacViewer(profileID: ProfileStore.defaultProfileID, defaults: defaults)
        XCTAssertEqual(primary.cards.captions, legacy)
        XCTAssertEqual(primary.cards.style, .default)
        XCTAssertEqual(primary.cards.focusStyle, .default)
        XCTAssertEqual(primary.cards.artwork, .default)
        XCTAssertFalse(primary.watchStatus.showsProgressBars)
    }

    func testMountedDraftPreviewsChangesAndPersistsOnlyOnSave() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: ProfileStore.defaultProfileID, defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        let login = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, http: StubHTTPClient(), viewer: viewer)
        defer { library.deactivate() }
        library.libraries = [.init(id: "series", title: "Series", kind: .series)]
        viewer.cards.captions.setOverride(.hide, for: .home)
        let draft = MacContinueWatchingDraft(library: library)
        let host = NSHostingView(rootView: Form {
            MacContinueWatchingSettings(library: library, home: draft.home, cards: draft.cards)
        }
        .formStyle(.grouped)
        .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 490, height: 372),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func labels(in view: NSView) -> NSSegmentedControl? {
            if let picker = view as? NSSegmentedControl, !picker.isHiddenOrHasHiddenAncestor { return picker }
            for child in view.subviews {
                if let picker = labels(in: child) { return picker }
            }
            return nil
        }
        func previews() async throws -> Data {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let rect = CGRect(x: 24, y: host.isFlipped ? 24 : host.bounds.height - 164, width: 442, height: 140)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: bitmap)
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        _ = try await previews()
        for (x, style) in [(245, ContinueWatchingArtworkStyle.thumbnail), (94, .logoAndArtwork), (396, .portraitPosters)] {
            try click(window, at: host.convert(.init(x: CGFloat(x), y: host.isFlipped ? 84 : host.bounds.height - 84), to: nil))
            XCTAssertEqual(draft.home.continueWatchingArtworkStyle, style)
            XCTAssertEqual(viewer.home.continueWatchingArtworkStyle, .logoAndArtwork)
        }

        let inherited = try await previews()
        for (index, override) in [(2, CardCaptionOverride.hide), (0, .automatic), (1, .show)] {
            let picker = try XCTUnwrap(labels(in: host))
            picker.selectedSegment = index
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
            let rendered = try await previews()
            XCTAssertEqual(draft.cards.captions.customization(in: .continueWatching), override)
            XCTAssertEqual(draft.cards.captions.customization(in: .home), .hide)
            XCTAssertEqual(viewer.cards.captions.customization(in: .continueWatching), .automatic)
            if override == .show { XCTAssertNotEqual(rendered, inherited) }
        }
        let detailed = try await previews()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        shot.name = "ContinueWatching-Settings"
        shot.lifetime = .keepAlways
        add(shot)
        draft.home.setContinueWatchingPlaybackDetails(.progressOnly)
        let progress = try await previews()
        XCTAssertNotEqual(progress, detailed)
        XCTAssertEqual(viewer.home.continueWatchingPlaybackDetails, .detailed)

        draft.home.setContinueWatchingAction(.play)
        draft.home.setMergeNextUpIntoContinueWatching(false)
        viewer.cards.captions.setOverride(.show, for: .search)
        draft.apply(to: library)
        let restored = MacViewer(profileID: viewer.profileID, defaults: defaults)
        XCTAssertEqual(restored.home.continueWatchingArtworkStyle, .portraitPosters)
        XCTAssertEqual(restored.home.continueWatchingPlaybackDetails, .progressOnly)
        XCTAssertEqual(restored.home.continueWatchingAction, .play)
        XCTAssertFalse(restored.home.visibility.mergeNextUpIntoContinueWatching)
        XCTAssertEqual(restored.cards.captions.customization(in: .continueWatching), .show)
        XCTAssertEqual(restored.cards.captions.override(for: .search), .show)
    }
}
