import XCTest
@testable import CoreModels

final class DetailPageSettingsTests: XCTestCase {
    private let audience = ExternalRating(source: .rottenTomatoesAudience, value: 89, scale: .percent)
    private let critics = ExternalRating(source: .rottenTomatoes, value: 96, scale: .percent)
    private let imdb = ExternalRating(source: .imdb, value: 8.6, scale: .outOfTen)
    private let tmdb = ExternalRating(source: .tmdb, value: 8.3, scale: .outOfTen)
    private let anilist = ExternalRating(source: .anilist, value: 90, scale: .percent)

    func testDefaultAddsAnAgeRecommendationWithoutDisplacingReviews() {
        let settings = DetailPageSettings.default
        XCTAssertEqual(settings.headerFamilyGuidanceAge(from: 14, hidesRatings: false), 14)
        XCTAssertNil(settings.headerFamilyGuidanceAge(from: nil, hidesRatings: false))
        XCTAssertEqual(settings.headerRatings(
            from: [imdb, audience, critics], isAnime: false, hidesRatings: false
        ), [audience, critics, imdb])
    }

    func testAgeVisibilityIsIndependentOfReviewScoresAndHonorsSpoilers() {
        var settings = DetailPageSettings.default
        XCTAssertNil(settings.headerFamilyGuidanceAge(from: 14, hidesRatings: true))
        settings.showsHeaderFamilyGuidance = false
        XCTAssertNil(settings.headerFamilyGuidanceAge(from: 14, hidesRatings: false))
        XCTAssertEqual(settings.headerRatings(
            from: [imdb], isAnime: false, hidesRatings: false
        ), [imdb])
        settings.showsHeaderFamilyGuidance = true
        settings.showsHeaderRatings = false
        XCTAssertEqual(settings.headerFamilyGuidanceAge(from: 14, hidesRatings: false), 14)
        XCTAssertTrue(settings.headerRatings(from: [imdb], isAnime: false, hidesRatings: false).isEmpty)
        XCTAssertNil(settings.headerFamilyGuidanceAge(from: 14, hidesRatings: true))
        settings.showsHeaderFamilyGuidance = false
        XCTAssertNil(settings.headerFamilyGuidanceAge(from: 14, hidesRatings: false))
    }

    func testLegacyCountDoesNotHideSelectedSources() throws {
        let data = Data(#"{"maxHeaderRatings":1,"enabledRatingSources":["imdb","tmdb"]}"#.utf8)
        let settings = try JSONDecoder().decode(DetailPageSettings.self, from: data)
        XCTAssertEqual(settings.seasonPickerStyle, .tabs)
        XCTAssertEqual(settings.headerRatings(
            from: [critics, audience, imdb, tmdb], isAnime: false, hidesRatings: false
        ), [imdb, tmdb])
    }

    func testLegacyAgePreferenceDoesNotResetExistingReviewChoices() throws {
        let data = Data("""
        {"showsHeaderRatings":true,"maxHeaderRatings":4,"ratingSourceOrder":["imdb"],"enabledRatingSources":["imdb"]}
        """.utf8)
        let settings = try JSONDecoder().decode(DetailPageSettings.self, from: data)
        XCTAssertTrue(settings.showsHeaderFamilyGuidance)
        XCTAssertEqual(settings.ratingSourceOrder, [.imdb])
        XCTAssertEqual(settings.enabledRatingSources, [.imdb])
    }

    func testHomeHasIndependentPersistedPreviewPreferences() throws {
        var home = HeroSettings.default
        XCTAssertEqual(home.ratingPreferences, .default)
        home.ratingPreferences.showsHeaderFamilyGuidance = false
        home.ratingPreferences.setEnabled(false, provider: .init(.imdb), for: .shows)
        let data = try JSONEncoder().encode(home)
        XCTAssertEqual(try JSONDecoder().decode(HeroSettings.self, from: data), home)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "ratingPreferences")
        let restored = try JSONDecoder().decode(
            HeroSettings.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertEqual(restored.ratingPreferences, .default)
        XCTAssertEqual(restored.showsRatings, home.showsRatings)
    }

    @MainActor
    func testHomeSharesDetailRatingSourcesButKeepsItsOwnSwitches() throws {
        let suite = "SharedRatings.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let detail = DetailPageSettingsModel(store: DetailPageSettingsStore(defaults: defaults))
        let hero = HeroSettingsModel(store: HeroSettingsStore(defaults: defaults))
        hero.settings.ratingPreferences.setEnabled(false, provider: .init(.tmdb), for: .movies)
        hero.settings.ratingPreferences.showsHeaderFamilyGuidance = false
        hero.setRatingSources { detail }
        XCTAssertTrue(hero.effectiveSettings.ratingPreferences.isEnabled(.init(.tmdb), for: .movies),
                      "The details selection replaces an earlier Home-only choice.")

        hero.ratingSources.setEnabled(false, provider: .init(.imdb), for: .movies)
        XCTAssertFalse(detail.settings.isEnabled(.init(.imdb), for: .movies))
        XCTAssertFalse(DetailPageSettingsStore(defaults: defaults).load().isEnabled(.init(.imdb), for: .movies))
        XCTAssertFalse(hero.effectiveSettings.ratingPreferences.isEnabled(.init(.imdb), for: .movies))
        XCTAssertTrue(hero.effectiveSettings.ratingPreferences.isEnabled(.init(.imdb), for: .shows))

        let order = [RatingProviderID(.provider, service: "mdblist"), RatingProviderID(.tmdb)]
        detail.settings.setProviderOrder(order)
        XCTAssertEqual(hero.effectiveSettings.ratingPreferences.orderedProviders([order[1], order[0]]), order)

        detail.settings.showsHeaderRatings = false
        detail.settings.showsHeaderFamilyGuidance = true
        XCTAssertTrue(hero.effectiveSettings.ratingPreferences.showsHeaderRatings)
        XCTAssertFalse(hero.effectiveSettings.ratingPreferences.showsHeaderFamilyGuidance)
    }

    func testDefaultPrefersAudienceAndCriticsRatherThanServerOrder() {
        XCTAssertEqual(DetailPageSettings.default.headerRatings(
            from: [tmdb, imdb, critics, audience], isAnime: false, hidesRatings: false
        ), [audience, critics, imdb, tmdb])
    }

    func testSelectionPreservesPriorityAndSpoilerFiltering() {
        var settings = DetailPageSettings()
        let available = [tmdb, anilist, imdb, critics, audience]
        XCTAssertEqual(settings.headerRatings(
            from: available, isAnime: false, hidesRatings: false
        ), [audience, critics, imdb, tmdb])
        XCTAssertEqual(settings.headerRatings(
            from: available, isAnime: true, hidesRatings: false
        ), [audience, critics, imdb, anilist, tmdb])
        settings.enabledRatingSources.remove(.rottenTomatoes)
        XCTAssertEqual(settings.headerRatings(
            from: available, isAnime: false, hidesRatings: false
        ), [audience, imdb, tmdb])
        XCTAssertTrue(settings.headerRatings(
            from: available, isAnime: true, hidesRatings: true
        ).isEmpty)
    }

    func testCategoryOverridesDoNotBackfillOrLeakIntoOtherMedia() {
        var settings = DetailPageSettings(enabledRatingSources: [.imdb])
        settings.setEnabled(false, provider: .init(.imdb), for: .shows)
        settings.setEnabled(true, provider: .init(.tmdb), for: .anime)
        func scores(_ kind: MediaItemKind, anime: Bool = false) -> [ExternalRating] {
            settings.headerRatings(from: [audience, imdb, tmdb], kind: kind, isAnime: anime, hidesRatings: false)
        }
        XCTAssertEqual(scores(.movie), [imdb])
        XCTAssertEqual(scores(.episode), [])
        XCTAssertEqual(scores(.series), [])
        XCTAssertEqual(scores(.season), [])
        XCTAssertEqual(scores(.movie, anime: true), [imdb, tmdb])
        XCTAssertEqual(scores(.series, anime: true), [imdb, tmdb])
    }

    func testCoverageCountsServersNotTitlesAndKeepsCustomServicesSeparate() {
        var sample = RatingAvailability()
        var first = ExternalRating(source: .provider, value: 8, scale: .outOfTen)
        first.providerDisplay = .init(sourceID: "trakt", name: "Trakt", value: "8", order: 1)
        var second = first
        second.providerDisplay = .init(sourceID: "simkl", name: "Simkl", value: "8", order: 2)
        for server in ["a", "b", "b", "c"] {
            sample.record([first, second, imdb], category: .movies, server: server)
        }
        sample.record([tmdb], category: .movies, server: "d")
        sample.record([imdb], category: .shows, server: "d")
        XCTAssertEqual(sample.servers[.movies]?.count, 4)
        XCTAssertEqual(sample.coverage[.movies]?[.init(.imdb)]?.count, 3)
        XCTAssertEqual(sample.coverage[.shows]?[.init(.imdb)]?.count, 1)
        var settings = DetailPageSettings()
        settings.setEnabled(false, provider: .init(first), for: .movies)
        XCTAssertEqual(settings.headerRatings(from: [first, second], isAnime: false, hidesRatings: false), [second])
    }

    func testOnlineProvidersKeepTheirOwnPositionsAndCategoryChoicesAfterReload() throws {
        let first = RatingProviderID(.provider, service: "trakt")
        let second = RatingProviderID(.provider, service: "mdblist")
        let sample = RatingAvailability().includingOnline([first: "Trakt", second: "MDBList"])
        XCTAssertTrue(sample.found(first, category: .movies, online: []))
        var settings = DetailPageSettings()
        settings.setEnabled(false, provider: first, for: .shows)
        let order = [first, RatingProviderID(.imdb), second]
        settings.setProviderOrder(order)
        let suite = "DetailPageSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DetailPageSettingsStore(defaults: defaults, namespace: "viewer")
        store.save(settings)
        let restored = store.load()
        XCTAssertEqual(Array(sample.providers(for: .shows, settings: restored).prefix(3)), order)
        XCTAssertFalse(restored.isEnabled(first, for: .shows))
        XCTAssertTrue(restored.isEnabled(first, for: .movies))
        let preview = RatingAvailability.preview(order, names: sample.names)
        XCTAssertEqual(restored.headerRatings(from: preview, kind: .episode, isAnime: false, hidesRatings: false)
            .map(RatingProviderID.init), [.init(.imdb), second])
    }

    func testProviderSelectedRatingsRetainServerOrderAndViewerVisibility() {
        let imdb = ExternalRating(
            source: .imdb, value: 80, scale: .outOfHundred,
            providerDisplay: .init(sourceID: "imdb", name: "IMDb", value: "8.0", order: 0)
        )
        let tmdb = ExternalRating(
            source: .tmdb, value: 70, scale: .outOfHundred,
            providerDisplay: .init(sourceID: "tmdb", name: "TMDB", value: "7.0", order: 1)
        )
        var settings = DetailPageSettings(ratingSourceOrder: [.tmdb, .imdb])
        XCTAssertEqual(settings.headerRatings(from: [tmdb, imdb], isAnime: false, hidesRatings: false), [imdb, tmdb])
        settings.enabledRatingSources.remove(.imdb)
        XCTAssertEqual(settings.headerRatings(from: [imdb, tmdb], isAnime: false, hidesRatings: false), [tmdb])
    }

    func testCodableReadsLegacySettingsWithoutResettingChoices() throws {
        let selected = DetailPageSettings(
            showsHeaderRatings: false,
            ratingSourceOrder: [.imdb, .tmdb], enabledRatingSources: [.tmdb], seasonPickerStyle: .menu
        )
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(DetailPageSettings.self, from: encoder.encode(selected)), selected)
        var legacy = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoder.encode(selected)) as? [String: Any]
        )
        legacy.removeValue(forKey: "ratingChoices")
        let decoded = try decoder.decode(
            DetailPageSettings.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertFalse(decoded.showsHeaderRatings)
        XCTAssertEqual(decoded.ratingSourceOrder, [.imdb, .tmdb])
        XCTAssertEqual(decoded.enabledRatingSources, [.tmdb])
    }

    func testMissingSourcesFallThroughAndSparseTitlesStaySparse() {
        for (available, expected) in [
            ([imdb, tmdb], [imdb, tmdb]),
            ([tmdb, critics], [critics, tmdb]),
            ([imdb], [imdb]),
            ([], [])
        ] {
            XCTAssertEqual(DetailPageSettings.default.headerRatings(
                from: available, isAnime: false, hidesRatings: false
            ), expected)
        }
    }

    func testPreferencesAndAnimeApplicabilityControlSelection() {
        let settings = DetailPageSettings(
            ratingSourceOrder: [.anilist, .tmdb, .imdb],
            enabledRatingSources: [.anilist, .imdb, .tmdb]
        )
        let available = [audience, critics, imdb, tmdb, anilist]
        XCTAssertEqual(settings.headerRatings(from: available, isAnime: true, hidesRatings: false), [anilist, tmdb, imdb])
        XCTAssertEqual(settings.headerRatings(from: available, isAnime: false, hidesRatings: false), [tmdb, imdb])
    }

    func testHiddenOrDisabledRatingsNeverFillTheHeader() {
        let available = [audience, critics, imdb, tmdb]
        XCTAssertTrue(DetailPageSettings.default.headerRatings(
            from: available, isAnime: false, hidesRatings: true
        ).isEmpty)
        XCTAssertTrue(DetailPageSettings(showsHeaderRatings: false).headerRatings(
            from: available, isAnime: false, hidesRatings: false
        ).isEmpty)
        XCTAssertTrue(DetailPageSettings(enabledRatingSources: []).headerRatings(
            from: available, isAnime: false, hidesRatings: false
        ).isEmpty)
    }

    func testDuplicateSourcesCannotTakeBothSlots() {
        let settings = DetailPageSettings(ratingSourceOrder: [.imdb, .imdb, .tmdb])
        XCTAssertEqual(settings.headerRatings(
            from: [imdb, imdb, tmdb], isAnime: false, hidesRatings: false
        ), [imdb, tmdb])
        XCTAssertEqual(Set(settings.orderedSources), Set(RatingSource.allCases))
        XCTAssertEqual(settings.orderedSources.count, RatingSource.allCases.count)
    }

    func testSettingsPersistPerProfileAndTransferWithoutChangingOtherProfiles() throws {
        let suite = "DetailPageSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DetailPageSettingsStore(defaults: defaults, namespace: "first")
        let second = DetailPageSettingsStore(defaults: defaults, namespace: "second")
        var selected = DetailPageSettings(
            showsHeaderRatings: false,
            showsHeaderFamilyGuidance: false,
            ratingSourceOrder: [.imdb, .community] + DetailPageSettings.defaultRatingOrder.filter {
                $0 != .imdb && $0 != .community
            },
            enabledRatingSources: [.imdb, .community]
        )
        selected.seasonPickerStyle = .adaptive
        selected.setEnabled(false, provider: .init(.imdb), for: .movies)
        first.save(selected)
        XCTAssertEqual(first.load(), selected)
        XCTAssertEqual(second.load(), .default)
        let snapshot = ProfileSettingsTransfer.capture(namespace: "first", defaults: defaults)
        XCTAssertNotNil(snapshot[DetailPageSettingsStore.baseKey])
        ProfileSettingsTransfer.apply(snapshot, namespace: "second", defaults: defaults)
        XCTAssertEqual(second.load(), selected)
        ProfileSettingsTransfer.removeOne(
            baseKey: DetailPageSettingsStore.baseKey, namespace: "second", defaults: defaults
        )
        XCTAssertEqual(second.load(), .default)
        XCTAssertEqual(first.load(), selected)
    }

    func testEmptySavedSelectionSurvivesReload() throws {
        let suite = "DetailPageSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DetailPageSettingsStore(defaults: defaults)
        store.save(DetailPageSettings(enabledRatingSources: []))
        XCTAssertTrue(store.load().enabledRatingSources.isEmpty)
    }

    func testLegacyStorePreservesSourceChoices() throws {
        let suite = "DetailPageSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([
            "showsHeaderRatings": false,
            "ratingSourceOrder": [RatingSource.imdb.rawValue],
            "enabledRatingSources": [RatingSource.imdb.rawValue]
        ], forKey: DetailPageSettingsStore.baseKey)
        let settings = DetailPageSettingsStore(defaults: defaults).load()
        XCTAssertEqual(settings.seasonPickerStyle, .tabs)
        XCTAssertFalse(settings.showsHeaderRatings)
        XCTAssertEqual(settings.ratingSourceOrder, [.imdb])
        XCTAssertEqual(settings.enabledRatingSources, [.imdb])
    }

}
