import CoreModels
import Foundation
import XCTest
@testable import FeatureHomeCore

final class HeroLoadKeyTests: XCTestCase {
    private let scope = NSObject()
    private let connection = UUID()

    private var featured: HeroSettings {
        var settings = HeroSettings.default
        settings.sources = [.featured]
        return settings
    }

    private func curation(
        _ settings: HeroSettings, revision: Int,
        content: HomeViewModel.Content = .init(),
        membershipRevision: Int = 0,
        scopeID: ObjectIdentifier? = nil,
        isPreparingHome: Bool = false,
        isShowingTrackerPreview: Bool = false,
        loadingRows: Set<HomeRowKind> = [],
        language: String = "en"
    ) -> HeroCurationLoadKey {
        HeroCurationLoadKey(
            content: content, settings: settings, visibility: .default,
            freshnessRevision: 0, identityIndexRevision: revision,
            watchlistMembershipRevision: membershipRevision,
            scopeID: scopeID ?? ObjectIdentifier(scope), seerRevision: connection,
            isPreparingHome: isPreparingHome, isShowingTrackerPreview: isShowingTrackerPreview,
            loadingRows: loadingRows, language: language
        )
    }

    func testLiveOpeningWaitsForPreferredSourceButNotForUnrelatedFeeds() {
        let rows = HomeContent(latest: [item()], watchlist: [item()])
        var settings = HeroSettings.default
        let pending = curation(settings, revision: 0, content: rows, loadingRows: [.continueWatching, .libraries])
        let emptyHistory = curation(settings, revision: 0, content: rows, loadingRows: [.libraries])
        XCTAssertNil(pending.openingSource)
        XCTAssertTrue(emptyHistory.isAwaitingSources)
        XCTAssertEqual(emptyHistory.openingSource, .recentlyAdded)
        XCTAssertNotEqual(pending, emptyHistory)
        XCTAssertTrue(curation(settings, revision: 0, content: rows).canRetainOpening(from: emptyHistory))
        let resumed = HomeContent(continueWatching: [item("resume")], latest: rows.latest)
        XCTAssertFalse(curation(settings, revision: 0, content: resumed).canRetainOpening(from: emptyHistory))
        settings.sources = [.randomFromLibrary, .recentlyAdded]
        XCTAssertNil(curation(settings, revision: 0, content: rows).openingSource)
        settings.sources = [.watchlist, .recentlyAdded]
        XCTAssertEqual(curation(settings, revision: 0, content: rows).openingSource, .watchlist)
        settings.isEnabled = false
        XCTAssertNil(curation(settings, revision: 0, content: rows).openingSource)
    }

    func testTrackerPreviewAllowsAnOpeningButNotACompleteLineup() {
        let preview = curation(.default, revision: 0, content: .init(continueWatching: [item("first")]),
                               isShowingTrackerPreview: true)
        XCTAssertTrue(preview.isAwaitingSources)
        XCTAssertEqual(preview.openingSource, .continueWatching)
        let complete = curation(.default, revision: 0, content: .init(continueWatching: [item("first"), item("next")]))
        XCTAssertFalse(complete.isAwaitingSources)
        XCTAssertTrue(complete.canRetainOpening(from: preview))
        XCTAssertFalse(curation(.default, revision: 0).canRetainOpening(from: preview))
    }

    func testPendingEmptySourcesCannotCompleteHeroAndReadyEmptySourcesRestartCuration() {
        let dependencies: [(HeroSourceKind, HomeRowKind)] = [
            (.continueWatching, .continueWatching), (.recentlyAdded, .recentlyAdded),
            (.watchlist, .watchlist), (.randomFromLibrary, .libraries)
        ]
        for (source, row) in dependencies {
            var settings = HeroSettings.default
            settings.sources = [source]
            let preparing = curation(settings, revision: 0, isPreparingHome: true)
            let pending = curation(settings, revision: 0, loadingRows: [row])
            let ready = curation(settings, revision: 0)
            XCTAssertTrue(preparing.isAwaitingSources)
            XCTAssertTrue(pending.isAwaitingSources)
            XCTAssertFalse(ready.isAwaitingSources)
            XCTAssertNotEqual(pending, ready, "Even a successful empty source must restart the task.")
            XCTAssertEqual(
                ready,
                curation(settings, revision: 0, loadingRows: Set(HomeRowKind.allCases).subtracting([row])),
                "Unrelated Home rows must not delay or restart this hero."
            )
        }

    }

    func testDiscoveryLanguageSwitchRestartsCurationAndSeparatesRegionalCaches() throws {
        for (first, second) in [("en", "fr"), ("pt-PT", "pt-BR"), ("zh-Hans", "zh-Hant")] {
            let initial = curation(featured, revision: 0, language: first)
            let changed = curation(featured, revision: 0, language: second)
            XCTAssertNotEqual(initial, changed)
            let restored = try JSONDecoder().decode(
                HeroConfigurationKey.self,
                from: JSONEncoder().encode(HeroConfigurationKey(settings: featured, language: first))
            )
            XCTAssertNotEqual(restored, HeroConfigurationKey(settings: featured, language: second))
        }
        XCTAssertEqual(
            curation(featured, revision: 0, language: "pt_BR"),
            curation(featured, revision: 0, language: "pt-BR")
        )
        var nativeOnly = featured
        nativeOnly.sources = [.recentlyAdded]
        XCTAssertEqual(
            curation(nativeOnly, revision: 0, language: "en"),
            curation(nativeOnly, revision: 0, language: "fr")
        )
        var disabled = featured
        disabled.isEnabled = false
        XCTAssertEqual(
            curation(disabled, revision: 0, language: "en"),
            curation(disabled, revision: 0, language: "fr")
        )
        XCTAssertEqual(HeroConfigurationKey(settings: featured, language: "pt-BR").metadataLanguage, "pt-BR")
    }

    func testAsyncHeroSourcesWaitForPreparationButNotUnrelatedRows() {
        for source: HeroSourceKind in [.featured, .collection] {
            var settings = HeroSettings.default
            settings.sources = [source]
            let preparing = curation(settings, revision: 0, isPreparingHome: true)
            let pendingRows = curation(settings, revision: 0, loadingRows: Set(HomeRowKind.allCases))
            XCTAssertTrue(preparing.isAwaitingSources)
            XCTAssertEqual(pendingRows.isAwaitingSources, settings.usesDiscoveryWatchlistSeeds)
            XCTAssertFalse(curation(settings, revision: 0).isAwaitingSources)
        }
        var settings = featured
        settings.isEnabled = false
        XCTAssertFalse(curation(settings, revision: 0, loadingRows: Set(HomeRowKind.allCases)).isAwaitingSources)
    }

    func testFeaturedOnlyReloadsWhenItsIndexWarmsWithoutHomeRowChanges() {
        let cold = curation(featured, revision: 0)
        let unrelated = HomeViewModel.Content(
            watchlist: [MediaItem(id: "saved", title: "Saved", kind: .movie)]
        )
        XCTAssertEqual(cold, curation(featured, revision: 0, content: unrelated))
        XCTAssertNotEqual(cold, curation(featured, revision: 1))
        XCTAssertEqual(curation(featured, revision: 1), curation(featured, revision: 1))
        var unfiltered = featured
        unfiltered.hideWatched = false
        XCTAssertNotEqual(curation(unfiltered, revision: 0), curation(unfiltered, revision: 1))
    }

    func testIndexUpdatesDoNotRestartDisabledOrNonDiscoveryHeroes() {
        var settings = featured
        settings.sources = [.watchlist]
        XCTAssertEqual(curation(settings, revision: 1), curation(settings, revision: 2))
        settings = featured
        settings.isEnabled = false
        XCTAssertEqual(curation(settings, revision: 1), curation(settings, revision: 2))
        settings = featured
        settings.discoverySources = []
        XCTAssertEqual(curation(settings, revision: 1), curation(settings, revision: 2))
    }

    func testNewProfileScopeReloadsEvenWhenIndexRevisionAndSettingsMatch() {
        let otherScope = NSObject()
        XCTAssertNotEqual(
            curation(featured, revision: 1),
            curation(featured, revision: 1, scopeID: ObjectIdentifier(otherScope))
        )
    }

    func testMergedSameIDAccountReplacementRestartsEnabledRows() throws {
        // Plex rating keys are server-local. Different active servers can both use 42.
        let movie = MediaItem(id: "42", title: "Movie", kind: .movie, providerIDs: ["Tmdb": "42"])
        let first = movie.taggingSource("account-a")
        let second = movie.taggingSource("account-b")
        let merged = MediaItemMerger.merge([first, second])
        XCTAssertEqual(merged.count, 1)
        let original = try XCTUnwrap(merged.first)
        let replacement = try XCTUnwrap(MediaItemMerger.merge([second]).first)
        XCTAssertEqual(original.id, replacement.id)
        XCTAssertEqual(original.sourceAccountID, "account-a")
        XCTAssertEqual(replacement.sourceAccountID, "account-b")
        let before = HomeViewModel.Content(
            continueWatching: [original], latest: [original], watchlist: [original]
        )
        let after = HomeViewModel.Content(
            continueWatching: [replacement], latest: [replacement], watchlist: [replacement]
        )
        for source: HeroSourceKind in [.continueWatching, .recentlyAdded, .watchlist] {
            var settings = HeroSettings.default
            settings.sources = [source]
            let opening = curation(settings, revision: 0, content: before)
            let updated = curation(settings, revision: 0, content: after)
            XCTAssertFalse(updated.canRetainOpening(from: opening))
            XCTAssertNotEqual(
                opening, updated,
                "\(source) must reload when the primary account changes within the same Home scope."
            )
        }
        var unrelated = HeroSettings.default
        unrelated.sources = [.randomFromLibrary]
        XCTAssertEqual(
            curation(unrelated, revision: 0, content: before),
            curation(unrelated, revision: 0, content: after)
        )
    }

    func testRowProgressDoesNotRestartCuration() {
        let original = item().taggingSource("account-a")
        var updated = original
        updated.resumePosition = 120
        updated.playedPercentage = 0.25
        updated.downloadProgress = 0.5
        updated.availability = .processing
        let before = HomeViewModel.Content(
            continueWatching: [original], latest: [original], watchlist: [original]
        )
        let after = HomeViewModel.Content(
            continueWatching: [updated], latest: [updated], watchlist: [updated]
        )
        for source: HeroSourceKind in [.continueWatching, .recentlyAdded, .watchlist] {
            var settings = HeroSettings.default
            settings.sources = [source]
            XCTAssertEqual(
                curation(settings, revision: 0, content: before),
                curation(settings, revision: 0, content: after)
            )
        }
    }

    func testWatchlistBecomingPlayableRehydratesSameIDHeroOnlyOnce() {
        var settings = HeroSettings.default
        settings.sources = [.watchlist]
        var row = MediaItem(id: "global", title: "Film", kind: .movie,
                            watchlistAliasID: MediaAliasID(), locallyValidatedPlayableSource: false)
        func key(_ item: MediaItem) -> HeroCurationLoadKey {
            curation(settings, revision: 0, content: .init(watchlist: [item]))
        }
        let initial = key(row)
        row.locallyValidatedPlayableSource = true
        row.sources = [.init(accountID: "library", itemID: "42", kind: .movie)]
        let owned = key(row)
        XCTAssertNotEqual(initial, owned)
        row.heroBackdropURL = URL(string: "https://library.example/new-revision")
        XCTAssertEqual(owned, key(row))
    }

    func testWatchlistIntentRollbackReloadsWithoutRowIDChanges() {
        var settings = featured
        settings.sources = [.watchlist]
        XCTAssertNotEqual(
            curation(settings, revision: 0, membershipRevision: 1),
            curation(settings, revision: 0, membershipRevision: 2)
        )
        XCTAssertEqual(
            curation(featured, revision: 0, membershipRevision: 1),
            curation(featured, revision: 0, membershipRevision: 2)
        )
    }

    func testPresentationPreferencesCannotRestartDiscoveryVerification() {
        var restyled = featured
        restyled.showsDiscoverySources = true
        restyled.showsRatings = true
        restyled.autoAdvance.toggle()
        XCTAssertEqual(curation(featured, revision: 1), curation(restyled, revision: 1))
    }

    func testCollectionSelectionAndHistoryRevisionRestartCuration() {
        var settings = featured
        settings.sources = [.collection]
        settings.collections = [.init(accountID: "a", libraryID: "l", collectionID: "c", title: "Collection")]
        let initial = curation(settings, revision: 0)
        XCTAssertNotEqual(initial, curation(settings, revision: 1))
        settings.collections.append(.init(accountID: "a", libraryID: "l", collectionID: "other", title: "Collection"))
        XCTAssertNotEqual(initial, curation(settings, revision: 0))
        settings.hideWatched = false
        XCTAssertEqual(curation(settings, revision: 0), curation(settings, revision: 1))
    }

    private func status(
        _ items: [MediaItem], context: String = "profile-a/connection-a",
        configured: Bool = true, settings: HeroSettings? = nil
    ) -> HeroStatusRefreshKey {
        HeroStatusRefreshKey(
            requestableItems: items, settings: settings ?? featured,
            isConfigured: configured, contextID: context, scopeID: ObjectIdentifier(scope)
        )
    }

    private func item(_ id: String = "42") -> MediaItem {
        MediaItem(
            id: id, title: "Movie", kind: .movie, providerIDs: ["Tmdb": id],
            availability: .unknown, locallyValidatedPlayableSource: false
        )
    }

    func testPublishingHeroStartsStatusTaskButReceivingStatusDoesNotRestartIt() {
        let empty = status([])
        let published = status([item()])
        XCTAssertFalse(empty.isActive)
        XCTAssertTrue(published.isActive)
        XCTAssertNotEqual(empty, published)
        var downloading = item()
        downloading.availability = .processing
        downloading.downloadProgress = 0.35
        XCTAssertEqual(published, status([downloading]))
        XCTAssertNotEqual(published, status([item("43")]))
    }

    func testStatusTaskRestartsForChangedRequestIdentityAndProfileOrConnection() {
        let original = status([item()])
        var changed = item()
        changed.providerIDs = ["Tmdb": "99"]
        XCTAssertNotEqual(original, status([changed]))
        changed = item()
        changed.kind = .series
        XCTAssertNotEqual(original, status([changed]))
        XCTAssertNotEqual(original, status([item()], context: "profile-b/connection-a"))
        XCTAssertNotEqual(original, status([item()], context: "profile-a/connection-b"))
    }

    func testStatusTaskIsInactiveWithoutConfiguredFeaturedAndIgnoresCosmeticChanges() {
        XCTAssertFalse(status([item()], configured: false).isActive)
        XCTAssertFalse(HeroStatusRefreshKey(
            requestableItems: [item()], settings: nil, isConfigured: true,
            contextID: "profile", scopeID: ObjectIdentifier(scope)
        ).isActive)
        var settings = featured
        settings.isEnabled = false
        XCTAssertFalse(status([item()], settings: settings).isActive)
        settings = featured
        settings.sources = [.watchlist]
        XCTAssertFalse(status([item()], settings: settings).isActive)
        settings = featured
        settings.showsDiscoverySources = true
        XCTAssertEqual(status([item()]), status([item()], settings: settings))
    }

    func testPinnedPlaybackResolutionRestartsWhenOwnershipChangesWithoutChangingDisplayID() {
        var external = item()
        external.kind = .series
        external.discoverySources = [.tmdb]
        let cold = resolution(external)
        var owned = external
        owned.locallyValidatedPlayableSource = true
        owned.sources = [.init(accountID: "a", itemID: "physical-series", kind: .series)]
        owned.availability = nil
        let verified = resolution(owned)
        XCTAssertEqual(owned.id, external.id)
        XCTAssertNotEqual(cold, verified)

        let episode = MediaItem(id: "physical-episode", title: "Episode", kind: .episode)
        let cached = HeroResolutionCacheEntry(key: verified, item: episode)
        XCTAssertEqual(cached.value(for: verified)?.id, episode.id)
        XCTAssertNil(cached.value(for: cold), "Revoked ownership must not expose a cached playable episode.")
        owned.sources = [.init(accountID: "b", itemID: "different-series", kind: .series)]
        XCTAssertNil(cached.value(for: resolution(owned)), "Replacing routing must resolve a new episode.")
    }

    func testPlaybackResolutionKeyTracksVersionsIndexAndProfileNotStatusOrArtwork() {
        let original = item()
        let key = resolution(original)
        var presentation = original
        presentation.title = "Updated title"
        presentation.availability = .processing
        presentation.downloadProgress = 0.5
        presentation.posterURL = URL(string: "https://images.example.test/new.jpg")
        XCTAssertEqual(key, resolution(presentation))
        presentation.selectedVersionID = "version-b"
        XCTAssertNotEqual(key, resolution(presentation))
        XCTAssertNotEqual(key, resolution(original, revision: 1))
        let otherScope = NSObject()
        XCTAssertNotEqual(key, HeroPlaybackResolutionKey(
            item: original, scopeID: ObjectIdentifier(otherScope), identityIndexRevision: 0
        ))
    }

    private func resolution(_ item: MediaItem, revision: Int = 0) -> HeroPlaybackResolutionKey {
        HeroPlaybackResolutionKey(
            item: item, scopeID: ObjectIdentifier(scope), identityIndexRevision: revision
        )
    }
}
