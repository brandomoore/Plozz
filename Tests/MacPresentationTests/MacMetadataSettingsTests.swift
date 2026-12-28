import AppKit
import CoreModels
import CoreSecureStore
import FeatureAuthCore
@testable import MetadataKit
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacMetadataSettingsTests: XCTestCase {
    func testArtworkOverridesAreSearchableAndIsolatedFromHouseholdAndOtherViewers() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        let household = session.metadata.providers.settings
        let catalog = MacSettingsCatalog(session: session)
        let targets = Set(catalog.entries.map(\.id))
        XCTAssertTrue(targets.contains("artwork-preset"))
        for area in MacArtworkPreferences.areas {
            XCTAssertTrue(targets.contains("artwork-view-\(area.rawValue)"))
        }
        viewer.cards.artwork.applyPreset(.library)
        viewer.cards.artwork.setOverride(.online, for: .browse)
        let restored = MacViewer(profileID: viewer.profileID, defaults: defaults).cards.artwork
        XCTAssertTrue(restored.prefersOnlineArtwork(in: .browse, placement: .poster))
        XCTAssertFalse(restored.prefersOnlineArtwork(in: .continueWatching, placement: .detailBackdrop))
        XCTAssertEqual(MacViewer(profileID: "guest", defaults: defaults).cards.artwork, .default)
        XCTAssertEqual(session.metadata.providers.settings, household)
    }

    func testOnlyHeroSurfacesChooseTheHomeAndDetailPairFromOnlineArtwork() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = MetadataDiskCache(directory: nil)
        let runtime = MacMetadataRuntime(defaults: defaults, diskCache: cache,
                                         baseline: .init(order: [.tvmaze], priority: .init(rules: [])),
                                         acceptsOnlineLookups: true)
        let session = MacSession(defaults: defaults, initialVolume: 0, metadata: runtime)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let base = try XCTUnwrap(URL(string: "https://fixture.invalid"))
        let server = MediaServer(id: suite, name: "Cinema", baseURL: base, provider: .jellyfin)
        try session.connect(.init(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let first = base.appendingPathComponent("first")
        let next = base.appendingPathComponent("next")
        var item = MediaItem(id: "coast", title: "Coast", kind: .series, providerIDs: ["Tvdb": "42"])
            .taggingSource(library.account.id)
        item.artworkSelections = [.init(placement: .homeHero, references: [.remote(first), .remote(next)]),
                                  .init(placement: .detailBackdrop, references: [.remote(first)])]
        item.recordArtworkMetadataSource(.tvmaze, for: first)
        item.recordArtworkMetadataSource(.tvmaze, for: next)
        // Use the saved provider candidates without contacting the service.
        await cache.store(nil, for: ArtworkRouter.providerCacheKey(query: MetadataQuery(item), kind: .hero, source: .tvmaze))
        for (area, placement, expected) in [(ArtworkArea.home, ArtworkPlacement.homeHero, first),
                                           (.details, .detailBackdrop, next), (.continueWatching, .detailBackdrop, first)] {
            let result = await runtime.onlineArtwork(for: item, placements: [placement], language: "en", session: session, area: area)
            XCTAssertEqual(result, expected)
        }
    }

    func testRatingAvailabilityTracksKeyAndDisabledProvidersBeforeAnyNetworkLookup() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = MacMetadataRuntime(defaults: defaults, baseline: .init(order: [.tmdb, .anilist, .omdb]),
                                         providerBaseline: .init(tmdb: .directToken("fixture")), acceptsOnlineLookups: true)
        XCTAssertTrue(runtime.availableRatingSources().isSuperset(of: [.tmdb, .anilist]))
        runtime.orderMode = .custom
        runtime.apply(.hide, to: .anilist)
        runtime.apply(.hide, to: .tmdb)
        XCTAssertTrue(runtime.availableRatingSources().isDisjoint(with: [.tmdb, .anilist]))
        runtime.apply(.show, to: .tmdb)
        XCTAssertTrue(runtime.availableRatingSources().contains(.tmdb))
    }

    func testPriorityEditsReachSharesAndRestoreCustomOrderWithoutChangingArtwork() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let baseline = MetadataEnrichmentConfig(disabledSources: [.tmdb], order: [.tvdb, .tmdb, .tvmaze])
        let runtime = MacMetadataRuntime(defaults: defaults, baseline: baseline,
                                         providerBaseline: .init(tmdb: .directToken("fixture")))
        let shares = runtime.shareComposition
        runtime.providers.settings.preferOnlineArtwork = false
        runtime.orderMode = .custom
        let initial = runtime.sections
        XCTAssertEqual(initial.disabled, [.tmdb])
        runtime.apply(.show, to: .tmdb)
        runtime.apply(.moveUp, to: .tmdb)
        // A drop from the old list must not reorder the new list.
        runtime.move(from: IndexSet(integer: 0), to: 2, in: initial)
        XCTAssertEqual(shares.enrichmentConfig().order, [.tvdb, .tmdb, .tvmaze])
        XCTAssertNotEqual(shares.providerConfig().tmdb, .disabled)
        runtime.move(from: IndexSet(integer: 0), to: 4, in: runtime.sections)
        XCTAssertEqual(shares.enrichmentConfig().disabledSources, [.tvdb])
        XCTAssertEqual(runtime.sections.enabled, [.tmdb, .tvmaze])
        runtime.orderMode = .recommended
        XCTAssertEqual(shares.providerConfig().tmdb, .disabled)
        XCTAssertFalse(shares.enrichmentConfig().usesGlobalOrder)
        let restored = MacMetadataRuntime(defaults: defaults, baseline: baseline)
        restored.orderMode = .custom
        XCTAssertEqual(restored.sections.enabled, [.tmdb, .tvmaze])
        XCTAssertEqual(restored.sections.disabled, [.tvdb])
        restored.resetOrder()
        XCTAssertEqual(restored.sections, initial)
        XCTAssertFalse(restored.enrichmentConfig.preferOnlineArtwork)
    }

    func testDraggingAcrossDisabledHeaderChangesProviderAvailabilityOnDrop() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = MacMetadataRuntime(defaults: defaults, baseline: .init(disabledSources: [.tmdb], order: [.tvdb, .tmdb, .tvmaze]))
        let session = MacSession(defaults: defaults, initialVolume: 0, metadata: runtime)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        runtime.orderMode = .custom
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .metadata)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US")))
        host.sizingOptions = []
        let window = offscreenWindow(size: .init(width: 760, height: 720))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        _ = try await renderedPoint("Disabled", in: host, capture: "Metadata-priority")
        typealias Item = MetadataProviderListLogic.ListItem
        XCTAssertNil(reorderGrip(Item.divider, in: host))
        let lastEnabled = try XCTUnwrap(reorderGrip(Item.element(.tvmaze), in: host))
        XCTAssertEqual(lastEnabled.accessibilityCustomActions()?.map(\.name), ["Move Up"])
        let disabled = try XCTUnwrap(reorderGrip(Item.element(.tmdb), in: host))
        XCTAssertFalse(disabled.acceptsFirstResponder)
        try await dragRow(Item.element(.tvdb), to: .element(.tmdb), in: host) {
            XCTAssertEqual(runtime.sections.disabled, [.tmdb])
        }
        XCTAssertEqual(runtime.sections, .init(enabled: [.tvmaze], disabled: [.tmdb, .tvdb]))
    }

    func testCredentialReplacementAndRemovalInvalidateOnlySupersededResultsAndBreakers() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secure = InMemorySecureStore()
        let cache = MetadataDiskCache(directory: nil)
        let baseline = MetadataEnrichmentConfig(order: [.tmdb], priority: .init(rules: []))
        let runtime = MacMetadataRuntime(defaults: defaults, secureStore: secure, diskCache: cache,
                                         baseline: baseline, validator: { $0 == "first-fixture" ? .valid : .unreachable })
        let editor = runtime.makeKeyEditor()
        editor.draftKey = " first-fixture "
        await editor.verify()
        XCTAssertEqual(editor.verifyState, .valid)
        XCTAssertNil(TMDBUserKeyStore(secureStore: secure).load())
        XCTAssertTrue(runtime.makeKeyEditor().draftKey.isEmpty)
        await runtime.commitKey(editor)
        let id = try XCTUnwrap(runtime.shareComposition.providerConfig().tmdb.credentialID)
        XCTAssertEqual(id, TMDbAccess.userToken("first-fixture").credentialID)
        XCTAssertTrue(editor.draftKey.isEmpty)
        let enabled = await runtime.artwork.isTMDbEnabled
        XCTAssertTrue(enabled)
        let query = MetadataQuery(MediaItem(id: "movie", title: "Movie", kind: .movie))
        let fallback = try XCTUnwrap(URL(string: "https://example.invalid/poster"))
        await cache.store(fallback, for: ArtworkRouter.providerCacheKey(query: query, kind: .poster, source: .tmdb))
        await cache.store(nil, for: ArtworkRouter.providerCacheKey(query: query, kind: .poster, source: .tmdb,
                                                                   tmdbCredentialID: id))
        let scoped = await runtime.artwork.artworkURL(.poster, for: query)
        XCTAssertNil(scoped)

        let shared = try XCTUnwrap(runtime.shareComposition.providerRuntime)
        let breaker = shared.breakerRegistry.breaker(for: .init(source: .tmdb, credentialID: id))
        await breaker.record(.failure(.unauthorized))
        await shared.resultCache.store(nil, source: .tmdb, version: 1, requestKey: "title", credential: id)
        await shared.resultCache.store(nil, source: .tmdb, version: 1, requestKey: "title")
        let before = await runtime.diagnosticsSnapshot()
        XCTAssertTrue(before.providerBreakers.contains { $0.source == .tmdb && $0.isTripped })
        XCTAssertEqual(before.resultCacheEntryCount, 2)
        editor.draftKey = "replacement-fixture"
        await runtime.commitKey(editor)
        let after = await runtime.diagnosticsSnapshot()
        XCTAssertNotEqual(runtime.providerConfig().tmdb.credentialID, id)
        XCTAssertEqual(after.resultCacheEntryCount, 1)
        let stillTripped = await breaker.isTripped
        XCTAssertFalse(stillTripped)
        let builtIn = await shared.resultCache.cached(source: .tmdb, version: 1, requestKey: "title")
        XCTAssertTrue(builtIn != nil)
        await runtime.commitKey(editor, remove: true)
        XCTAssertNil(TMDBUserKeyStore(secureStore: secure).load())
        XCTAssertEqual(runtime.providerConfig().tmdb, .disabled)
        let stillEnabled = await runtime.artwork.isTMDbEnabled
        XCTAssertFalse(stillEnabled)
        let restored = await runtime.artwork.artworkURL(.poster, for: query)
        XCTAssertEqual(restored, fallback)
    }

    func testLiveCacheBudgetsAndClearKeepImagePartitionsIsolated() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CacheBudgetSettingsStore(defaults: defaults)
        store.save(.init(artworkCacheBytes: 64 << 20, metadataCacheBytes: 32 << 20))
        let cache = MetadataDiskCache(directory: nil)
        let runtime = MacMetadataRuntime(defaults: defaults, diskCache: cache)
        let first = MacArtworkMemory.Partition(runtime.artworkMemory)
        let second = MacArtworkMemory.Partition(runtime.artworkMemory)
        let image = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let empty = await runtime.diagnosticsSnapshot()
        let initialLimit = await cache.maxBytes
        XCTAssertEqual(initialLimit, 32 << 20)
        first.setObject(image, forKey: "cover", cost: 20 << 20)
        XCTAssertNil(second.object(forKey: "cover"))
        second.setObject(image, forKey: "cover", cost: 16)
        second.removeAllObjects()
        XCTAssertNotNil(first.object(forKey: "cover"))
        await cache.store(nil, for: "remembered-missing")
        await runtime.providerRuntime.resultCache.store(nil, source: .tvmaze, version: 1, requestKey: "fixture")
        let populated = await runtime.diagnosticsSnapshot()
        XCTAssertEqual(populated.artworkCacheBytes, 20 << 20)
        XCTAssertGreaterThan(try XCTUnwrap(populated.metadataCacheBytes), try XCTUnwrap(empty.metadataCacheBytes))
        await runtime.applyCacheBudgets(.init(artworkCacheBytes: 16 << 20, metadataCacheBytes: 4 << 20))
        let appliedLimit = await cache.maxBytes
        XCTAssertEqual(appliedLimit, 4 << 20)
        XCTAssertEqual(store.load().metadataCacheBytes, appliedLimit)
        XCTAssertNil(first.object(forKey: "cover"))
        first.setObject(image, forKey: "cover", cost: 16)
        await runtime.clearCaches()
        let cleared = await runtime.diagnosticsSnapshot()
        XCTAssertEqual(cleared.artworkCacheBytes, 0)
        XCTAssertEqual(cleared.metadataCacheBytes, empty.metadataCacheBytes)
        XCTAssertEqual(cleared.resultCacheEntryCount, 0)
        XCTAssertNil(first.object(forKey: "cover"))
    }

    func testHouseholdControlsAndSearchRetireAcrossProfileChanges() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, liveTVStorage: InMemorySecureStore())
        XCTAssertFalse(MacMetadataSettings.canEdit(session))
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let adult = session.profileID
        let runtime = session.metadata
        runtime.orderMode = .custom
        runtime.apply(.hide, to: .tvmaze)
        XCTAssertTrue(MacMetadataSettings.canEdit(session))
        let ids = Set(MacMetadataSettings.searchIDs)
        XCTAssertTrue(ids.isSubset(of: MacSettingsCatalog(session: session).entries.map(\.id)))
        session.addProfile(named: "Child", kids: true)
        XCTAssertTrue(try XCTUnwrap(session.activeProfile).isKids)
        XCTAssertFalse(MacMetadataSettings.canEdit(session))
        XCTAssertTrue(ids.isDisjoint(with: MacSettingsCatalog(session: session).entries.map(\.id)))
        session.select(profile: adult)
        XCTAssertTrue(session.metadata === runtime)
        XCTAssertFalse(session.metadata.enrichmentConfig.isEnabled(.tvmaze))
    }
}
