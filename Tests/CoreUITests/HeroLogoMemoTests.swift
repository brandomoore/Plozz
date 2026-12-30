import CoreModels
import SharedRendering
import SwiftUI
import XCTest
@testable import CoreUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class HeroLogoMemoTests: XCTestCase {
    func testLogoResolutionSkipsDuplicateReferencesAndStopsOnDeniedAccess() async throws {
        let first = try XCTUnwrap(URL(string: "https://example.test/shared.png"))
        let second = try XCTUnwrap(URL(string: "https://example.test/alternate.png"))
        let attempts = AsyncStream.makeStream(of: ArtworkReference.self)
        let result: LogoResolver.Selection<String>? = await LogoResolver.resolve(
            library: [.remote(first), .remote(second)], prefersOnline: true, online: { first }
        ) { reference in
            attempts.continuation.yield(reference)
            return reference == .remote(second) ? .ready("alternate") : .unavailable
        }
        attempts.continuation.finish()
        var visited: [ArtworkReference] = []
        for await reference in attempts.stream { visited.append(reference) }
        XCTAssertEqual(visited, [.remote(first), .remote(second)])
        XCTAssertEqual(result?.logo, "alternate")

        let denied: LogoResolver.Selection<String>? = await LogoResolver.resolve(
            library: [.remote(first), .remote(second)], prefersOnline: false,
            online: { XCTFail("Access denial must not start a metadata lookup"); return nil }
        ) { reference in
            XCTAssertEqual(reference, .remote(first))
            return .stop
        }
        XCTAssertNil(denied)
    }

    func testWorkingLibraryLogoDoesNotStartOnlineLookup() async throws {
        let local = ArtworkReference.remote(try XCTUnwrap(URL(string: "https://example.test/library.png")))
        let selection: LogoResolver.Selection<String>? = await LogoResolver.resolve(
            library: [local], prefersOnline: false,
            online: { XCTFail("A usable library logo wins without fetching metadata"); return nil }
        ) { _ in .ready("library") }
        XCTAssertEqual(selection?.reference, local)
    }

    func testAppLocaleReachesLogoResolutionAndSeparatesMemoEntries() async {
        let item = MediaItem(id: "series", title: "Series", kind: .series)
        let fallback = HeroLogoFallback(for: item, localizedResolve: { language in
            URL(string: "https://example.test/\(language).png")
        })
        var environment = EnvironmentValues()
        environment.locale = Locale(identifier: "fr_CA")
        let policy = environment.plozzArtworkPolicy
        XCTAssertEqual(policy.logoLanguage, "fr")
        XCTAssertEqual(policy.forArea(.home).forPlacement(.logo).logoLanguage, "fr")
        let french = fallback.localized(to: policy.logoLanguage)
        let english = fallback.localized(to: "en")
        let frenchURL = await french.resolve()
        let englishURL = await english.resolve()
        XCTAssertEqual(frenchURL?.lastPathComponent, "fr.png")
        XCTAssertEqual(englishURL?.lastPathComponent, "en.png")
        XCTAssertNotEqual(
            HeroLogoMemo.key(for: [], fallback: french),
            HeroLogoMemo.key(for: [], fallback: english)
        )
        environment.locale = Locale(identifier: "en")
        XCTAssertNotEqual(
            policy.forPlacement(.logo).identity,
            environment.plozzArtworkPolicy.forPlacement(.logo).identity
        )
        XCTAssertNotEqual(policy.identity, environment.plozzArtworkPolicy.identity,
                          "Language changes must invalidate all language-sensitive artwork selections.")
        XCTAssertEqual(
            HeroLogoMemo.key(for: [], fallback: french),
            HeroLogoMemo.key(for: [], fallback: fallback.localized(to: "fr-FR"))
        )
    }

    func testFallbackOnlyTitlesHaveDifferentKeysWithEitherArtworkPreference() {
        let first = MediaItem(id: "first", title: "First series", kind: .series)
        let second = MediaItem(id: "second", title: "Second series", kind: .series)
        for prefersOnline in [false, true] {
            XCTAssertNotEqual(key(first, prefersOnline: prefersOnline), key(second, prefersOnline: prefersOnline))
        }
    }

    func testSharedOrFailingServerReferenceCannotMergeDifferentFallbacks() throws {
        let reference = ArtworkReference.remote(try XCTUnwrap(URL(string: "https://logo.example.test/missing.png")))
        let first = MediaItem(id: "first", title: "First series", kind: .series)
        let second = MediaItem(id: "second", title: "Second series", kind: .series)
        XCTAssertNotEqual(key(first, references: [reference]), key(second, references: [reference]))
    }

    func testSameProviderLocalIDRemainsAccountScoped() {
        var first = MediaItem(id: "123", title: "Shared title", kind: .series)
        first.sourceAccountID = "plex-account"
        var second = first
        second.sourceAccountID = "jellyfin-account"
        XCTAssertNotEqual(key(first), key(second))
    }

    func testLookupIdentityChangesWhenMetadataIsCorrected() {
        let original = MediaItem(id: "123", title: "Same name", kind: .series)
        var enriched = original
        enriched.providerIDs["Tmdb"] = "789"
        XCTAssertNotEqual(key(original), key(enriched))
        var corrected = enriched
        corrected.providerIDs["Tmdb"] = "456"
        XCTAssertNotEqual(key(enriched), key(corrected))
        var movie = original
        movie.kind = .movie
        XCTAssertNotEqual(key(original), key(movie))
    }

    func testEquivalentLookupReusesMemoDespiteNewClosureAndPlaybackState() {
        let original = MediaItem(id: "123", title: "Same series", kind: .series)
        var changed = original
        changed.isPlayed = true
        changed.resumePosition = 100
        XCTAssertEqual(key(original), key(changed))
    }

    func testChangingArtworkPreferenceInvalidatesFallbackPresentation() {
        let item = MediaItem(id: "123", title: "Same series", kind: .series)
        XCTAssertNotEqual(key(item, prefersOnline: false), key(item, prefersOnline: true))
    }

    func testOnlyLibraryFirstWatchlistReplacesPaintedCatalogLogoOnVerification() throws {
        let catalog = try XCTUnwrap(URL(string: "https://catalog.example/logo"))
        let local = try XCTUnwrap(URL(string: "https://library.example/logo"))
        let item = MediaItem(id: "42", title: "Film", kind: .movie, watchlistAliasID: MediaAliasID(),
                             logoURL: catalog, sourceAccountID: "server")
        var verified = item
        verified.preferWatchlistArtwork(poster: nil, backdrop: nil, logo: local, accountID: "server")
        func logo(_ value: MediaItem, online: Bool = false) -> HeroLogoMemo.Key {
            key(value, references: value.artworkReferences(for: .logo), prefersOnline: online)
        }
        XCTAssertFalse(logo(verified).canRetainImage(from: logo(item)))
        XCTAssertTrue(logo(verified, online: true).canRetainImage(from: logo(item, online: true)))
        XCTAssertTrue(key(item).canPreview(from: logo(verified), awaitingSource: true))
        var refreshed = verified
        refreshed.logoURL = local.appending(queryItems: [.init(name: "token", value: "refreshed")])
        XCTAssertTrue(logo(refreshed).canRetainImage(from: logo(verified)))
        var ordinary = verified
        ordinary.watchlistAliasID = nil
        XCTAssertTrue(logo(ordinary).canRetainImage(from: logo(item)))
    }

    func testReferenceOnlyMemoStillSharesChannelArtworkRegardlessOfOnlinePreference() throws {
        let reference = ArtworkReference.remote(try XCTUnwrap(URL(string: "https://logo.example.test/channel.png")))
        XCTAssertEqual(
            HeroLogoMemo.key(for: [reference]),
            HeroLogoMemo.key(for: [reference], prefersOnlineArtwork: true)
        )
    }

    #if canImport(UIKit)
    func testCachedFallbackCannotLeakToAnotherTitleOrArtworkPreference() throws {
        let first = MediaItem(id: UUID().uuidString, title: "First series", kind: .series)
        let second = MediaItem(id: UUID().uuidString, title: "Second series", kind: .series)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80)).image {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 10, y: 10, width: 100, height: 60))
        }
        let prepared = try XCTUnwrap(HeroLogoPipeline.decodeAndPrepare(XCTUnwrap(image.pngData())))
        let processed = HeroLogoAnalysis.analyze(prepared, backgroundSample: nil)
        HeroLogoMemo.store(processed, for: key(first))
        XCTAssertTrue(HeroLogoMemo.value(for: key(first))?.image === processed.image)
        XCTAssertNil(HeroLogoMemo.value(for: key(second)))
        XCTAssertNil(HeroLogoMemo.value(for: key(first, prefersOnline: true)))
    }
    #endif

    private func key(
        _ item: MediaItem,
        references: [ArtworkReference] = [],
        prefersOnline: Bool = false
    ) -> HeroLogoMemo.Key {
        HeroLogoMemo.key(
            for: references, fallback: HeroLogoFallback(for: item) { nil },
            prefersOnlineArtwork: prefersOnline
        )
    }
}
