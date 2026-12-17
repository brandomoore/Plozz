import CoreModels
import SwiftUI
import XCTest
@testable import CoreUI
@testable import MetadataKit
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class ArtworkPresentationPolicyTests: XCTestCase {
    func testDisplayIdentityRetainsCandidatesButNotSubjectPolicyOrCredentialChanges() throws {
        let first = ArtworkReference.remote(URL(string: "https://example.test/first.jpg")!)
        let second = ArtworkReference.remote(URL(string: "https://example.test/second.jpg")!)
        func identity(
            _ references: [ArtworkReference], subject: String? = "account:item", policy: String = "library"
        ) -> ArtworkDisplayIdentity {
            .init(subject: subject, policy: policy, references: references, variant: .posterCard)
        }
        XCTAssertEqual(identity([first]), identity([second, first]))
        XCTAssertNotEqual(identity([first]), identity([first], subject: "other-account:item"))
        XCTAssertNotEqual(identity([first]), identity([first], policy: "online"))
        XCTAssertNotEqual(identity([first], subject: nil), identity([second], subject: nil))
        func network(_ revision: CredentialRevision) throws -> ArtworkReference {
            .networkFile(try NetworkArtworkReference(
                accountID: "share", credentialRevision: revision, catalogArtworkID: "poster",
                representation: RemoteFileRepresentation(
                    size: 1024, identity: RemoteFileIdentity(kind: .modificationTime, modifiedAt: .distantPast),
                    consistency: .changeDetecting
                ), sourceRevision: "1"
            ))
        }
        XCTAssertNotEqual(
            identity([try network(CredentialRevision())]),
            identity([try network(CredentialRevision())])
        )
    }

    #if canImport(UIKit)
    func testWarmWatchlistCardReconsidersTrackerPosterAndHonorsEachSurface() async throws {
        let tracker = try XCTUnwrap(URL(string: "https://tracker.example/poster"))
        let library = try XCTUnwrap(URL(string: "https://library.example/poster"))
        let online = try XCTUnwrap(URL(string: "https://online.example/poster"))
        var item = MediaItem(id: "movie", title: "Movie", kind: .movie, watchlistAliasID: MediaAliasID(),
                             posterURL: tracker, locallyValidatedPlayableSource: false)
        let policy = CardArtworkPolicy.standard
        let original = policy.pinIdentity(for: item)
        item.locallyValidatedPlayableSource = true
        let playable = policy.pinIdentity(for: item)
        item.preferWatchlistArtwork(poster: library, backdrop: nil, accountID: "server", retainingFallbacks: true)
        XCTAssertNotEqual(policy.pinIdentity(for: item), original)
        XCTAssertNotEqual(policy.pinIdentity(for: item), playable)
        let settings = ArtworkSettings(preference: .library, overrides: [.homeRows: .online])
        let image = heroImage(width: 2, height: 3)
        for area in [ArtworkArea.watchlist, .homeRows, .search] {
            let presentation = ArtworkPresentationPolicy(area: area, settings: settings)
            let result = await ArtworkFirstPaintResolver.resolve(
                references: policy.references(for: item, style: .poster, policy: presentation),
                variant: .posterCard, asyncOnlineURL: { online }, prefersOnlineArtwork: presentation.prefersOnlineArtwork,
                imageLoader: { _ in image }
            )
            XCTAssertEqual(result?.reference, .remote(area == .homeRows ? online : library))
        }
        let missing = await ArtworkFirstPaintResolver.resolve(
            references: policy.references(for: item, style: .poster), variant: .posterCard,
            asyncOnlineURL: nil, prefersOnlineArtwork: false, imageLoader: { $0 == .remote(tracker) ? image : nil }
        )
        XCTAssertEqual(missing?.reference, .remote(tracker))

        var attributed = MediaItem(id: "movie", title: "Movie", kind: .movie, posterURL: tracker)
        attributed.metadataProvenance[.posterURL] = .init(source: .tmdb)
        attributed.preferWatchlistArtwork(poster: library, backdrop: nil, accountID: "server", retainingFallbacks: true)
        XCTAssertEqual(attributed.artworkReferences(for: .poster), [.remote(library)])
        XCTAssertEqual(attributed.metadataArtworkURLs(for: .poster).first?.value, tracker)
        XCTAssertEqual(attributed.metadataArtworkURLs(for: .poster).first?.source, .tmdb)
    }

    func testLandscapeHeroesKeepSourcePreferenceBetweenUsableBackdrops() async {
        let library = ArtworkReference.remote(URL(string: "https://example.test/library.jpg")!)
        let online = URL(string: "https://example.test/online.jpg")!
        let landscape = heroImage(width: 16, height: 9)
        for prefersOnline in [true, false] {
            let result = await ArtworkFirstPaintResolver.resolve(
                references: [library], variant: .heroPreview, maxAspectRatio: 3,
                prefersLandscape: true, asyncOnlineURL: { online },
                prefersOnlineArtwork: prefersOnline,
                imageLoader: { _ in landscape }
            )
            XCTAssertEqual(result?.reference, prefersOnline ? .remote(online) : library)
        }
    }

    func testLandscapeHeroesDeferPostersUntilBothSourcesHaveBeenChecked() async {
        let libraryPoster = ArtworkReference.remote(URL(string: "https://example.test/library-poster.jpg")!)
        let libraryBackdrop = ArtworkReference.remote(URL(string: "https://example.test/library-backdrop.jpg")!)
        let online = URL(string: "https://example.test/online.jpg")!
        let portrait = heroImage(width: 2, height: 3)
        let landscape = heroImage(width: 16, height: 9)
        for prefersOnline in [true, false] {
            for onlineIsLandscape in [true, false] {
                let result = await ArtworkFirstPaintResolver.resolve(
                    references: [libraryPoster, libraryBackdrop],
                    variant: .heroPreview, maxAspectRatio: 3, prefersLandscape: true,
                    asyncOnlineURL: { online }, prefersOnlineArtwork: prefersOnline,
                    imageLoader: { reference in
                        reference == libraryBackdrop || (reference == .remote(online) && onlineIsLandscape)
                            ? landscape : portrait
                    }
                )
                XCTAssertEqual(result?.reference,
                               prefersOnline && onlineIsLandscape ? .remote(online) : libraryBackdrop)
                XCTAssertEqual(result?.isLandscape, true)
            }
        }
        let onlineOnlyBackdrop = await ArtworkFirstPaintResolver.resolve(
            references: [libraryPoster], variant: .heroPreview,
            prefersLandscape: true, asyncOnlineURL: { online }, prefersOnlineArtwork: false,
            imageLoader: { $0 == libraryPoster ? portrait : landscape }
        )
        XCTAssertEqual(onlineOnlyBackdrop?.reference, .remote(online))
    }

    func testPosterOnlyHeroesRetainFallbacksWhenLibraryBackdropsFail() async {
        let broken = ArtworkReference.remote(URL(string: "https://example.test/broken.jpg")!)
        let library = ArtworkReference.remote(URL(string: "https://example.test/poster.jpg")!)
        let online = URL(string: "https://example.test/online.jpg")!
        let portrait = heroImage(width: 2, height: 3)
        for prefersOnline in [true, false] {
            for hasLibraryPoster in [true, false] {
                let result = await ArtworkFirstPaintResolver.resolve(
                    references: hasLibraryPoster ? [broken, library] : [broken],
                    variant: .heroPreview, maxAspectRatio: 3, prefersLandscape: true,
                    asyncOnlineURL: { online }, prefersOnlineArtwork: prefersOnline,
                    imageLoader: { $0 == broken ? nil : portrait }
                )
                XCTAssertEqual(result?.reference,
                               prefersOnline || !hasLibraryPoster ? .remote(online) : library)
                XCTAssertEqual(result?.isLandscape, false)
            }
        }
        let unavailable = await ArtworkFirstPaintResolver.resolve(
            references: [broken], variant: .heroPreview, prefersLandscape: true,
            asyncOnlineURL: { online }, imageLoader: { _ in nil }
        )
        XCTAssertNil(unavailable)
    }

    func testLandscapeHeroCancellationCannotPublishADeferredPoster() async {
        let library = ArtworkReference.remote(URL(string: "https://example.test/library.jpg")!)
        let online = URL(string: "https://example.test/online-poster.jpg")!
        let portrait = heroImage(width: 2, height: 3)
        let task = Task {
            await ArtworkFirstPaintResolver.resolve(
                references: [library], variant: .heroPreview, prefersLandscape: true,
                asyncOnlineURL: { online },
                imageLoader: { reference in
                    if reference == library {
                        withUnsafeCurrentTask { $0?.cancel() }
                        return nil
                    }
                    return portrait
                }
            )
        }
        let result = await task.value
        XCTAssertNil(result)
    }

    func testLandscapeHeroResolutionDoesNotReuseCompactPortraitFirstPaint() async {
        let library = ArtworkReference.remote(URL(string: "https://example.test/library.jpg")!)
        let online = URL(string: "https://example.test/online-poster.jpg")!
        let portrait = heroImage(width: 2, height: 3)
        let landscape = heroImage(width: 16, height: 9)
        let sharedKey = UUID().uuidString
        for prefersLandscape in [false, true] {
            let result = await ArtworkFirstPaintResolver.resolve(
                references: [library], variant: .heroPreview,
                prefersLandscape: prefersLandscape, asyncOnlineURL: { online },
                sharedKey: sharedKey,
                imageLoader: { $0 == library ? landscape : portrait }
            )
            XCTAssertEqual(result?.reference, prefersLandscape ? library : .remote(online))
        }
        XCTAssertNotEqual(
            ArtworkResolveKey.make(
                references: [library], variant: .heroPreview, maxAspectRatio: 3, pinIdentity: "hero"
            ),
            ArtworkResolveKey.make(
                references: [library], variant: .heroPreview, maxAspectRatio: 3, pinIdentity: "hero",
                prefersLandscape: true
            )
        )
    }

    private func heroImage(width: CGFloat, height: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func testTextlessPrimaryWinsBeforeOrdinaryProviderArtwork() async throws {
        let clean = ArtworkReference.remote(URL(string: "https://example.test/clean.jpg")!)
        let library = ArtworkReference.remote(URL(string: "https://example.test/library.jpg")!)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).image {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        for preference in [ArtworkPreference.recommended, .online] {
            let policy = ArtworkPresentationPolicy(area: .continueWatching, settings: .init(preference: preference))
            let lookup = PolicyOnlineProbe()
            let result = await ArtworkFirstPaintResolver.resolve(
                references: [clean, library], prefersPrimaryReference: policy.prefersTextlessArtwork,
                variant: .landscapeCard, asyncOnlineURL: { await lookup.lookup() },
                prefersOnlineArtwork: policy.prefersOnlineArtwork,
                imageLoader: { _ in image }
            )
            XCTAssertEqual(result?.reference, clean)
            let count = await lookup.requests
            XCTAssertEqual(count, 0, "A known textless image must not be bypassed by a generic lookup.")
        }
    }

    func testUnavailableTextlessPrimaryRetainsProviderThenLibraryFallbacks() async throws {
        let clean = ArtworkReference.remote(URL(string: "https://example.test/unavailable-clean.jpg")!)
        let library = ArtworkReference.remote(URL(string: "https://example.test/library.jpg")!)
        let generic = URL(string: "https://example.test/generic.jpg")!
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).image {
            UIColor.green.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        for genericLoads in [true, false] {
            let result = await ArtworkFirstPaintResolver.resolve(
                references: [clean, library], prefersPrimaryReference: true,
                variant: .landscapeCard, asyncOnlineURL: { generic },
                imageLoader: { reference in
                    reference == library || (genericLoads && reference == .remote(generic)) ? image : nil
                }
            )
            XCTAssertEqual(result?.reference, genericLoads ? .remote(generic) : library)
        }
    }

    func testTextlessPriorityHasASeparateFirstPaintCacheIdentity() {
        let references = [ArtworkReference.remote(URL(string: "https://example.test/clean.jpg")!)]
        let normal = ArtworkResolveKey.make(
            references: references, variant: .landscapeCard, maxAspectRatio: nil, pinIdentity: "series"
        )
        let textless = ArtworkResolveKey.make(
            references: references, variant: .landscapeCard, maxAspectRatio: nil, pinIdentity: "series",
            prefersPrimaryReference: true
        )
        XCTAssertNotEqual(normal, textless, "A pinned generic winner must not seed a textless-priority request.")
    }
    #endif

    func testSharedRowLayoutsResolveIndependentPageScopes() {
        for (view, area) in [
            (CardCaptionView.home, ArtworkArea.homeRows),
            (.recommended, .recommended), (.browse, .browse),
            (.collections, .collections), (.playlists, .playlists), (.watchlist, .watchlist),
            (.episodes, .episodes), (.search, .search)
        ] {
            var environment = EnvironmentValues()
            environment.plozzCardCaptionView = view
            environment.plozzArtworkSettings = .init(overrides: [area: .online])
            XCTAssertEqual(environment.plozzArtworkPolicy.area, area)
            XCTAssertTrue(environment.plozzArtworkPolicy.prefersOnlineArtwork)
        }
    }

    func testHomeAndLibraryHeroesDoNotUseTheirRowsOrEachOthersChoice() {
        let settings = ArtworkSettings(preference: .library, overrides: [.home: .online, .recommended: .online])
        let home = ArtworkPresentationPolicy(area: .homeRows, settings: settings)
        let library = home.forArea(.recommended)
        XCTAssertFalse(home.prefersOnlineArtwork)
        XCTAssertEqual(home.heroPolicy.area, .home)
        XCTAssertTrue(home.heroPolicy.prefersOnlineArtwork)
        XCTAssertTrue(library.prefersOnlineArtwork)
        XCTAssertEqual(library.heroPolicy.area, .recommendedHero)
        XCTAssertFalse(library.heroPolicy.prefersOnlineArtwork)
        XCTAssertEqual(library.heroPolicy.heroPolicy, library.heroPolicy)
    }

    func testRecommendedDetailHeroPolicyIsScopedAndPreservesProviderPermissions() {
        let providers = MetadataProviderSettings(orderMode: .custom, enabledOrder: ["tvdb"], disabledOrder: ["tmdb"])
        let cards = ArtworkPresentationPolicy(area: .details, providers: providers)
        let hero = cards.forPlacement(.detailBackdrop)
        let logo = cards.forPlacement(.logo)
        XCTAssertFalse(cards.prefersOnlineArtwork)
        XCTAssertTrue(hero.prefersOnlineArtwork)
        XCTAssertTrue(logo.prefersOnlineArtwork)
        XCTAssertEqual(hero.providers, cards.providers)
        XCTAssertEqual(hero.metadataSettings.disabledOrder, ["tmdb"])
        XCTAssertNotEqual(hero.identity, cards.identity)
        XCTAssertEqual(hero.metadataSettings.artworkPolicyIdentity, logo.metadataSettings.artworkPolicyIdentity)
        XCTAssertNotEqual(logo.identity, hero.identity)
        XCTAssertNotEqual(
            hero.identity,
            ArtworkPresentationPolicy(area: .details, providers: providers, placement: .detailBackdrop, logoLanguage: "fr").identity
        )
        XCTAssertNotEqual(
            hero.identity,
            ArtworkPresentationPolicy(area: .details, settings: .init(preference: .online), providers: providers, placement: .detailBackdrop).identity
        )
        XCTAssertFalse(hero.forPlacement(.poster).prefersOnlineArtwork)
        XCTAssertFalse(hero.forArea(.episodes).prefersOnlineArtwork)
        let item = MediaItem(id: "detail", title: "Detail", kind: .movie)
        XCTAssertTrue(MediaArtworkSource(item: item, placement: .detailBackdrop, policy: cards).policy.prefersOnlineArtwork)
        XCTAssertFalse(MediaArtworkSource(item: item, placement: .poster, policy: cards).policy.prefersOnlineArtwork)
        #if os(tvOS)
        XCTAssertTrue(DetailBackdropArtworkSource(item: item, policy: cards).settings.preferOnlineArtwork)
        #endif
    }

    func testContinueWatchingRowScopeDoesNotDependOnItsParentPage() {
        for view in [CardCaptionView.home, .recommended] {
            var environment = EnvironmentValues()
            environment.plozzCardCaptionView = view
            environment.plozzArtworkSettings = .init(overrides: [.continueWatching: .library])
            environment.plozzArtworkArea = .continueWatching
            let policy = environment.plozzArtworkPolicy
            XCTAssertEqual(policy.area, .continueWatching)
            XCTAssertFalse(policy.prefersOnlineArtwork)
            XCTAssertFalse(policy.prefersTextlessArtwork)
            let episode = EpisodeArtworkSource(
                item: .init(id: "episode", title: "Episode", kind: .episode),
                spoilerSettings: .default, policy: policy
            )
            XCTAssertEqual(episode.policy.area, .continueWatching)
        }
    }

    #if canImport(UIKit)
    func testCancellingPendingProviderLookupReturnsWithoutWaitingForItsAnswer() async throws {
        let lookup = PolicyOnlineGate()
        let returned = expectation(description: "Cancelled artwork returns promptly")
        let task = Task {
            let result = await ArtworkFirstPaintResolver.resolve(
                references: [], variant: .posterCard,
                asyncOnlineURL: { await lookup.lookup() }, prefersOnlineArtwork: true
            )
            returned.fulfill()
            return result
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while await lookup.requests == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let requests = await lookup.requests
        XCTAssertEqual(requests, 1)
        task.cancel()
        await fulfillment(of: [returned], timeout: 1)
        await lookup.finish()
        let result = await task.value
        XCTAssertNil(result)
    }
    #endif

    func testAreaOverrideChangesSelectionWithoutChangingProviderPermissions() {
        var settings = ArtworkSettings(preference: .online)
        settings.setOverride(.library, for: .continueWatching)
        let providers = MetadataProviderSettings(
            orderMode: .custom, enabledOrder: ["tvdb"], disabledOrder: ["tmdb"]
        )
        let home = ArtworkPresentationPolicy(area: .home, settings: settings, providers: providers)
        let resume = home.forArea(.continueWatching)
        XCTAssertTrue(home.prefersOnlineArtwork)
        XCTAssertFalse(resume.prefersOnlineArtwork)
        XCTAssertFalse(resume.prefersTextlessArtwork)
        XCTAssertEqual(resume.providers, providers)
        XCTAssertEqual(resume.metadataSettings.disabledOrder, ["tmdb"])
        XCTAssertNotEqual(home.identity, resume.identity)
        XCTAssertEqual(home.identity, home.forArea(.search).identity)
    }

    func testCaptionContextAndExplicitAreaSelectTheCorrectOverride() {
        var environment = EnvironmentValues()
        var settings = ArtworkSettings(preference: .library)
        settings.setOverride(.online, for: .search)
        environment.plozzArtworkSettings = settings
        environment.plozzCardCaptionView = .search
        XCTAssertEqual(environment.plozzArtworkPolicy.area, .search)
        XCTAssertTrue(environment.plozzArtworkPolicy.prefersOnlineArtwork)
        environment.plozzArtworkArea = .details
        XCTAssertFalse(environment.plozzArtworkPolicy.prefersOnlineArtwork)
        environment.plozzArtworkArea = nil
        XCTAssertTrue(environment.plozzArtworkPolicy.prefersOnlineArtwork)
    }

    func testEpisodePreparationDoesNotReuseAnOppositeProfileChoice() {
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode)
        let online = EpisodeArtworkSource(
            item: item, spoilerSettings: .default,
            policy: .init(area: .episodes, settings: .init(preference: .online))
        )
        let library = EpisodeArtworkSource(
            item: item, spoilerSettings: .default,
            policy: .init(area: .episodes, settings: .init(preference: .library))
        )
        XCTAssertNotEqual(online.requestIdentity, library.requestIdentity)
        var providers = MetadataProviderSettings.default
        providers.orderMode = .custom
        providers.disabledOrder = ["tmdb"]
        let disabled = EpisodeArtworkSource(
            item: item, spoilerSettings: .default,
            policy: .init(area: .episodes, providers: providers)
        )
        XCTAssertNotEqual(online.requestIdentity, disabled.requestIdentity)
    }

    func testBrowseIncludesAnOnlineLookupEvenWhenTheLibraryHasArtwork() {
        let item = MediaItem(
            id: "movie", title: "Movie", kind: .movie,
            posterURL: URL(string: "https://library.example.test/poster.jpg")
        )
        XCTAssertNotNil(CardArtworkPolicy.standard.posterFallback(for: item))
        XCTAssertNil(CardArtworkPolicy.extra.posterFallback(for: item))
        XCTAssertNil(CardArtworkPolicy.standard.posterFallback(
            for: MediaItem(id: "folder", title: "Folder", kind: .folder)
        ))
        let source = MediaArtworkSource(item: item, placement: .poster, policy: .init(area: .browse))
        XCTAssertEqual(source.references, item.artworkReferences(for: .poster))
        XCTAssertNotNil(source.fallbackURL)
        XCTAssertFalse(source.policy.prefersOnlineArtwork)
        let providerFirst = MediaArtworkSource(
            item: item, placement: .poster,
            policy: .init(area: .browse, settings: .init(preference: .online))
        )
        XCTAssertTrue(providerFirst.policy.prefersOnlineArtwork)
        XCTAssertNotEqual(source.policy.identity, providerFirst.policy.identity)
    }

    func testBackdropSourcesRespectPerAreaLibraryOverrides() throws {
        let selected = try XCTUnwrap(URL(string: "https://library.example.test/selected.jpg"))
        let alternate = ArtworkReference.remote(try XCTUnwrap(URL(string: "https://library.example.test/alternate.jpg")))
        let item = MediaItem(
            id: "series", title: "Series", kind: .series, heroBackdropURL: selected,
            artworkSelections: [.init(placement: .detailBackdrop, references: [alternate, .remote(selected)])]
        )
        var settings = ArtworkSettings()
        settings.setOverride(.library, for: .details)
        let policy = ArtworkPresentationPolicy(area: .home, settings: settings)
        XCTAssertEqual(
            MediaArtworkSource(item: item, placement: .detailBackdrop, policy: policy.forArea(.details)).references.first,
            .remote(selected)
        )
        XCTAssertEqual(
            MediaArtworkSource(item: item, placement: .detailBackdrop, policy: policy.forArea(.playback)).references.first,
            .remote(selected)
        )
        #if os(tvOS)
        let detail = DetailBackdropArtworkSource(item: item, policy: policy)
        let recommended = DetailBackdropArtworkSource(item: item, policy: .init())
        XCTAssertEqual(detail.references.first, .remote(selected))
        XCTAssertEqual(recommended.references.first, alternate)
        XCTAssertNotEqual(detail.key, recommended.key)
        XCTAssertNotEqual(detail.previewKey, recommended.previewKey)
        #endif
    }

    #if canImport(UIKit)
    func testLandscapeAndRecognizedFolderRecoverAnExternalOnlyPoster() async throws {
        let external = try XCTUnwrap(URL(string: "https://art.example.test/catalog-poster.jpg"))
        var movie = MediaItem(id: "movie", title: "Catalog Movie", kind: .movie, posterURL: external)
        movie.recordArtworkMetadataSource(.tvdb, for: external)
        let settings = PolicyArtworkSettings(.init(orderMode: .custom, enabledOrder: ["tvdb", "tmdb"]))
        let router = await policyRouter(for: movie, settings: settings)
        let policy = ArtworkPresentationPolicy(settings: .init(preference: .library), providers: settings.load())
        let landscape = CardArtworkPolicy.standard.artworkFallback(for: movie, style: .landscape, router: router)
        let landscapeURL = await landscape?()
        XCTAssertEqual(landscapeURL, external)

        var folder = MediaItem(id: "d:movie", title: "Physical Folder", kind: .folder, posterURL: external)
        folder.recordArtworkMetadataSource(.tvdb, for: external)
        folder.artworkLookupSubject = try XCTUnwrap(ArtworkLookupSubject(catalog: movie))
        XCTAssertNotNil(CardArtworkPolicy.standard.posterFallback(for: folder))
        XCTAssertNil(CardArtworkPolicy.extra.posterFallback(for: folder))
        let source = MediaArtworkSource(
            item: folder, placements: [.detailBackdrop, .poster], policy: policy, router: router
        )
        XCTAssertTrue(source.references.isEmpty)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12)).image {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 8, height: 12))
        }
        let resolved = await ArtworkFirstPaintResolver.resolve(
            references: source.references, variant: .posterCard,
            asyncOnlineURL: source.fallbackURL, prefersOnlineArtwork: policy.prefersOnlineArtwork,
            imageLoader: { $0 == .remote(external) ? image : nil }
        )
        XCTAssertEqual(resolved?.reference, .remote(external))
        XCTAssertEqual(folder.kind, .folder)
        XCTAssertEqual(folder.id, "d:movie")
        var corrected = folder
        var differentCatalog = movie
        differentCatalog.providerIDs = ["Tvdb": "corrected-title"]
        corrected.artworkLookupSubject = ArtworkLookupSubject(catalog: differentCatalog)
        XCTAssertEqual(folder.stablePresentationID, corrected.stablePresentationID)
        XCTAssertNotEqual(
            CardArtworkPolicy.standard.pinIdentity(for: folder),
            CardArtworkPolicy.standard.pinIdentity(for: corrected)
        )
        settings.save(.init(orderMode: .custom, disabledOrder: ["tvdb", "tmdb"]))
        let disabled = await source.fallbackURL?()
        XCTAssertNil(disabled, "The retained URL cannot bypass a live provider disable.")
    }

    func testHeroFallbackKeepsLibraryPosterWhenExternalProvidersHaveNoArtwork() async throws {
        let poster = try XCTUnwrap(URL(string: "https://art.example.test/library-poster.jpg"))
        var item = MediaItem(id: "poster-only", title: "Poster only", kind: .movie, posterURL: poster)
        let settings = PolicyArtworkSettings(.init(orderMode: .custom, enabledOrder: ["tvdb", "tmdb"]))
        let router = await policyRouter(for: item, settings: settings)
        for supportsLookup in [true, false] {
            item.allowsTitleBasedMetadataMatching = supportsLookup
            for prefersPortrait in [true, false] {
                let fallback = try XCTUnwrap(MediaArtworkSource.heroFallback(
                    for: item, placement: .detailBackdrop, prefersPortrait: prefersPortrait, router: router
                ))
                let selected = await fallback()
                XCTAssertEqual(selected, poster)
            }
        }
    }

    func testEpisodeSourceUsesSeriesPosterAfterMissingHeroWithoutExposingTheStill() async throws {
        let still = try XCTUnwrap(URL(string: "https://art.example.test/still.jpg"))
        let poster = try XCTUnwrap(URL(string: "https://art.example.test/show.jpg"))
        var item = MediaItem(
            id: "episode", title: "Episode", kind: .episode, parentTitle: "Series",
            seasonNumber: 1, episodeNumber: 1, posterURL: still, seriesPosterURL: poster
        )
        item.recordArtworkMetadataSource(.tvdb, for: still)
        item.recordArtworkMetadataSource(.tvdb, for: poster)
        let settings = PolicyArtworkSettings(.init(orderMode: .custom, enabledOrder: ["tvdb", "tmdb"]))
        let router = await policyRouter(for: item, settings: settings)
        let hidden = EpisodeArtworkSource(
            item: item, spoilerSettings: .init(isEnabled: true, mode: .placeholder), router: router
        )
        let visible = EpisodeArtworkSource(item: item, spoilerSettings: .default, router: router)
        let hiddenURL = await hidden.fallbackURL()
        let visibleURL = await visible.fallbackURL()
        XCTAssertEqual(hiddenURL, poster)
        XCTAssertEqual(visibleURL, still)
        XCTAssertTrue(hidden.references.isEmpty)
        XCTAssertNotEqual(hidden.requestIdentity, visible.requestIdentity)
        item.seriesPosterURL = nil
        let unavailable = EpisodeArtworkSource(
            item: item, spoilerSettings: .init(isEnabled: true, mode: .placeholder), router: router
        )
        let missingSeries = await unavailable.fallbackURL()
        XCTAssertNil(missingSeries)

        // Even with spoilers off, a schedule-only card cannot use a provider's episode still.
        item.scheduledAirDate = .distantFuture
        let upcoming = EpisodeArtworkSource(item: item, spoilerSettings: .default, router: router)
        let upcomingFallback = await upcoming.fallbackURL()
        XCTAssertNil(upcomingFallback)
    }

    private func policyRouter(
        for item: MediaItem, settings: PolicyArtworkSettings
    ) async -> ArtworkRouter {
        let cache = MetadataDiskCache(directory: nil)
        for subject in [item, ArtworkRouter.seriesArtworkItem(for: item)] {
            for source in [MetadataSource.tvdb, .tmdb] {
                for kind in [ArtworkKind.poster, .hero, .thumbnail] {
                    await cache.store(nil, for: ArtworkRouter.providerCacheKey(
                        query: MetadataQuery(subject), kind: kind, source: source
                    ))
                }
            }
        }
        return ArtworkRouter(
            cache: cache, enrichmentBaseline: .init(order: [.tvdb, .tmdb], priority: .init(rules: [])),
            settingsStore: settings
        )
    }

    func testLibraryFirstUsesSuppliedNetworkFileWithoutAnOnlineLookup() async throws {
        let reference = try NetworkArtworkReference(
            accountID: UUID().uuidString, credentialRevision: CredentialRevision(),
            catalogArtworkID: UUID().uuidString,
            representation: RemoteFileRepresentation(
                size: 1_024,
                identity: RemoteFileIdentity(kind: .modificationTime, modifiedAt: .distantPast),
                consistency: .changeDetecting
            ),
            sourceRevision: UUID().uuidString,
            dimensions: ArtworkDimensions(width: 16, height: 9)
        )
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).image {
            UIColor.green.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        let loader = PolicyArtworkLoader(data: try XCTUnwrap(image.pngData()))
        ArtworkImageCache.shared.configure(networkFileService: ArtworkNetworkFileService(loader: loader))
        defer { ArtworkImageCache.shared.configure(networkFileService: nil) }
        let external = try XCTUnwrap(URL(string: "https://art.example.test/stored-provider.jpg"))
        var item = MediaItem(
            id: "share-artwork", title: "Share artwork", kind: .movie, posterURL: external,
            artworkSelections: [.init(placement: .poster, references: [.networkFile(reference)])]
        )
        item.metadataProvenance[.posterURL] = MetadataAttribution(source: .tmdb)
        XCTAssertEqual(CardArtworkPolicy.standard.references(for: item, style: .landscape), [.networkFile(reference)])
        let online = PolicyOnlineProbe()
        for preference in [ArtworkPreference.recommended, .library, .online] {
            let policy = ArtworkPresentationPolicy(
                area: .browse, settings: .init(preference: preference)
            )
            let source = MediaArtworkSource(item: item, placement: .poster, policy: policy)
            XCTAssertEqual(source.references, [.networkFile(reference)])
            let result = await ArtworkFirstPaintResolver.resolve(
                references: source.references, variant: .landscapeCard,
                asyncOnlineURL: { await online.lookup() },
                prefersOnlineArtwork: policy.prefersOnlineArtwork
            )
            XCTAssertEqual(result?.reference, .networkFile(reference))
            let count = await online.requests
            XCTAssertEqual(count, preference == .online ? 1 : 0)
        }
    }

    func testPersistedExternalArtworkCannotSkipCurrentProviderLookup() async throws {
        let external = try XCTUnwrap(URL(string: "https://art.example.test/stored-provider.jpg"))
        var item = MediaItem(
            id: "external-only", title: "External only", kind: .movie,
            posterURL: external, backdropURL: external
        )
        item.metadataProvenance[.posterURL] = MetadataAttribution(source: .tmdb)
        item.metadataProvenance[.backdropURL] = MetadataAttribution(source: .tmdb)
        for preference in [ArtworkPreference.recommended, .library] {
            let policy = ArtworkPresentationPolicy(area: .browse, settings: .init(preference: preference))
            let source = MediaArtworkSource(item: item, placement: .poster, policy: policy)
            XCTAssertTrue(source.references.isEmpty)
            XCTAssertTrue(CardArtworkPolicy.standard.references(for: item, style: .landscape).isEmpty)
            XCTAssertTrue(item.artworkCandidates(for: .poster).isEmpty)
            let online = PolicyOnlineProbe()
            let result = await ArtworkFirstPaintResolver.resolve(
                references: source.references, variant: .posterCard,
                asyncOnlineURL: { await online.lookup() },
                prefersOnlineArtwork: policy.prefersOnlineArtwork
            )
            XCTAssertNil(result)
            let requests = await online.requests
            XCTAssertEqual(requests, 1, "Library-first must route cached external art under today's provider policy.")
        }
    }

    func testSpoilerSafeSeriesSidecarPaintsBeforeExternalSeriesArt() async throws {
        let sidecar = ArtworkReference.networkFile(try NetworkArtworkReference(
            accountID: UUID().uuidString, credentialRevision: CredentialRevision(),
            catalogArtworkID: UUID().uuidString,
            representation: RemoteFileRepresentation(
                size: 1_024,
                identity: RemoteFileIdentity(kind: .modificationTime, modifiedAt: .distantPast),
                consistency: .changeDetecting
            ),
            sourceRevision: UUID().uuidString,
            dimensions: ArtworkDimensions(width: 8, height: 12)
        ))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12)).image {
            UIColor.green.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 8, height: 12))
        }
        let loader = PolicyArtworkLoader(data: try XCTUnwrap(image.pngData()))
        ArtworkImageCache.shared.configure(networkFileService: ArtworkNetworkFileService(loader: loader))
        defer { ArtworkImageCache.shared.configure(networkFileService: nil) }
        var item = MediaItem(
            id: "episode-sidecar", title: "Episode", kind: .episode, parentTitle: "Series",
            posterURL: URL(string: "https://library.example.test/episode-still.jpg"),
            seriesPosterURL: URL(string: "https://art.example.test/series-poster.jpg"),
            fallbackArtworkURL: URL(string: "https://art.example.test/series-backdrop.jpg"),
            artworkSelections: [.init(placement: .seriesPoster, references: [sidecar])]
        )
        item.metadataProvenance[.backdropURL] = MetadataAttribution(source: .tvdb)
        for preference in [ArtworkPreference.recommended, .library] {
            let policy = ArtworkPresentationPolicy(area: .episodes, settings: .init(preference: preference))
            let source = EpisodeArtworkSource(
                item: item, spoilerSettings: .init(isEnabled: true, mode: .placeholder), policy: policy
            )
            XCTAssertEqual(source.references.first, sidecar)
            XCTAssertFalse(source.references.contains(.remote(try XCTUnwrap(item.posterURL))))
            let online = PolicyOnlineProbe()
            let result = await ArtworkFirstPaintResolver.resolve(
                references: source.references, variant: .landscapeCard,
                asyncOnlineURL: { await online.lookup() },
                prefersOnlineArtwork: policy.prefersOnlineArtwork
            )
            XCTAssertEqual(result?.reference, sidecar)
            let requests = await online.requests
            XCTAssertEqual(requests, 0)
        }
    }

    func testLibraryFirstStillLooksUpMissingArtwork() async {
        let online = PolicyOnlineProbe()
        let result = await ArtworkFirstPaintResolver.resolve(
            references: [], variant: .posterCard,
            asyncOnlineURL: { await online.lookup() },
            prefersOnlineArtwork: false
        )
        XCTAssertNil(result)
        let count = await online.requests
        XCTAssertEqual(count, 1)
    }
    #endif
}

#if canImport(UIKit)
private struct PolicyArtworkLoader: ArtworkNetworkFileLoading {
    let data: Data
    func loadArtwork(_ reference: NetworkArtworkReference, maximumBytes: Int) async throws -> Data { data }
}
#endif

private actor PolicyOnlineProbe {
    private(set) var requests = 0
    func lookup() -> URL? {
        requests += 1
        return nil
    }
}

private final class PolicyArtworkSettings: MetadataProviderSettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: MetadataProviderSettings
    init(_ value: MetadataProviderSettings) { self.value = value }
    func load() -> MetadataProviderSettings { lock.lock(); defer { lock.unlock() }; return value }
    func save(_ value: MetadataProviderSettings) { lock.lock(); self.value = value; lock.unlock() }
}

private actor PolicyOnlineGate {
    private(set) var requests = 0
    private var continuation: CheckedContinuation<URL?, Never>?

    func lookup() async -> URL? {
        requests += 1
        return await withCheckedContinuation { continuation = $0 }
    }

    func finish() {
        continuation?.resume(returning: nil)
        continuation = nil
    }
}
