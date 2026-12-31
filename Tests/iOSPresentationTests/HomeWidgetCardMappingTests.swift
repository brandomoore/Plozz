#if os(iOS)
import CoreModels
@testable import CoreUI
import UIKit
import XCTest
@testable import AppShelliOS

@MainActor
final class HomeWidgetCardMappingTests: XCTestCase {
    func testRowsDeduplicateWithoutHidingOtherSourcesAndKeepTheCorrectTapAction() async throws {
        let owner = "share:private-host/viewer", file = "private-path/feature.mkv"
        let item = MediaItem(id: "f:" + file, title: "Feature", kind: .movie, productionYear: 2020,
                             runtime: 1_800, resumePosition: 600, sourceAccountID: "local-share")
        var context = PlozziOSHomeWidgetCards.Context(linkOwners: ["local-share": owner, "other": "another-owner"])
        context.visibility.continueWatchingAction = .play
        let release = UpcomingRelease(id: item.stablePresentationID, titleKey: "feature", item: item, date: .now,
                                      datePrecision: .dateOnly, kind: .digital, interests: [.watchlist])
        let other = item.taggingSource("other")
        let cards = await PlozziOSHomeWidgetCards.make(watching: [item, item, other], upcoming: [release], context: context)
        XCTAssertEqual(cards.watching.count, 2)
        XCTAssertEqual(Set((cards.watching + cards.upcoming).map(\.id)).count, 3)
        let first = try XCTUnwrap(cards.watching.first)
        let link = try XCTUnwrap(first.destination.flatMap(MediaDeepLink.parse))
        let hashedOwner = MediaDeepLink.fingerprint(owner)
        let parts = file.split(separator: "/").map { MediaDeepLink.fileComponent(String($0), owner: hashedOwner) }
        XCTAssertEqual(link.target, .exact(owner: hashedOwner, locator: .file(parts), version: nil))
        XCTAssertTrue(link.play)
        XCTAssertEqual(try XCTUnwrap(first.progress), 1.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(first.remainingTime), item.resumeRemainingText)
        let next = try XCTUnwrap(cards.upcoming.first)
        XCTAssertNil(next.destination)
        XCTAssertEqual(next.id, PlozziOSHomeWidgetCards.upcomingID(release))
        XCTAssertNil(next.progress)
        XCTAssertNil(next.remainingTime)
        XCTAssertEqual(next.releaseDate, release.date)
        XCTAssertFalse(next.hasReleaseTime)
        let encoded = String(decoding: try JSONEncoder().encode(cards.watching + cards.upcoming), as: UTF8.self)
        for secret in [owner, "private-path", "feature.mkv", "local-share"] { XCTAssertFalse(encoded.contains(secret)) }

        context.visibility.continueWatchingAction = .openDetails
        let reordered = await PlozziOSHomeWidgetCards.make(watching: [other, item], upcoming: [], context: context)
        XCTAssertEqual(reordered.watching.map(\.id), Array(cards.watching.map(\.id).reversed()))
        XCTAssertFalse(try XCTUnwrap(reordered.watching.last?.destination.flatMap(MediaDeepLink.parse)).play)
    }

    func testUpcomingCardsAddressLiveReleasesNotTheirCatalogOrLibraryCopies() async throws {
        let date = Date(timeIntervalSince1970: 1_850_000_000)
        var show = MediaItem(id: "catalog-show", title: "The Show", kind: .series,
                             providerIDs: ["TheMovieDB": "42"], locallyValidatedPlayableSource: false)
        let episode = UpcomingEpisode(seriesIdentity: .external(source: "tmdb", value: "42"),
                                      seasonNumber: 2, episodeNumber: 1, title: "Secret outcome", airDate: date,
                                      datePrecision: .dateAndTime, source: .tvmaze, refreshedAt: date)
        func release(_ id: String, _ item: MediaItem) -> UpcomingRelease {
            UpcomingRelease(id: id, titleKey: "show", item: item, date: date, datePrecision: .dateAndTime,
                            kind: .episode, interests: [.requested], episodes: [episode])
        }
        let premiere = release("private-release-key", show)
        let nextRelease = release("another-release-of-the-same-show", show)
        var libraryCopy = premiere
        libraryCopy.item = show.taggingSource("series-library")
        libraryCopy.item.locallyValidatedPlayableSource = true
        libraryCopy.item.id = "new-library-item"
        libraryCopy.item.title = "Updated title"
        show.title = "https://viewer:pass@private.invalid/fixture"
        let rows = [premiere, libraryCopy, nextRelease, release("not-display-text", show)]
        let cards = await PlozziOSHomeWidgetCards.make(watching: [], upcoming: rows,
            context: .init(linkOwners: ["series-library": "library-owner"], locale: Locale(identifier: "en")))
        XCTAssertEqual(cards.upcoming.map(\.title), ["The Show", "The Show"])
        XCTAssertTrue(cards.upcoming.allSatisfy { $0.destination == nil })
        XCTAssertNotEqual(PlozziOSHomeWidgetCards.upcomingID(premiere), PlozziOSHomeWidgetCards.upcomingID(nextRelease))
        XCTAssertEqual(cards.upcoming.map(\.id), [libraryCopy, nextRelease].map(PlozziOSHomeWidgetCards.upcomingID))
        let card = try XCTUnwrap(cards.upcoming.first)
        var cue = rows[0].cardCue
        cue.locale = Locale(identifier: "en")
        XCTAssertEqual(card.subtitle, String(localized: cue))
        XCTAssertEqual(card.releaseDate, date)
        XCTAssertTrue(card.hasReleaseTime)
        let encoded = String(decoding: try JSONEncoder().encode(cards.upcoming), as: UTF8.self)
        for secret in ["Secret outcome", premiere.id, "private.invalid"] { XCTAssertFalse(encoded.contains(secret)) }
    }

    func testCachedArtworkIsReencodedAndProtectedEpisodesNeverExportTheirStills() async throws {
        let series = URL(string: "fixture://art.invalid/series?token=series-secret")!
        let still = URL(string: "fixture://art.invalid/still?token=still-secret")!
        let seriesImage = image(width: 960, height: 480), stillImage = image(width: 480, height: 960)
        let cache = ArtworkImageCache(derivedCache: .init(), remoteDataLoader: { $0 == series ? seriesImage : stillImage })
        for url in [series, still] {
            let warmed = await cache.image(for: url, variant: .landscapeCard)
            XCTAssertNotNil(warmed)
        }
        var item = MediaItem(id: "child", title: "Secret outcome", kind: .episode, parentTitle: "The Show",
                             seasonNumber: 2, episodeNumber: 3, posterURL: still, fallbackArtworkURL: series)
        var context = PlozziOSHomeWidgetCards.Context(allowsArtworkFetch: false)
        context.visibility.continueWatchingLayout = .landscape
        context.visibility.continueWatchingShowsSeriesArtwork = false
        func project() async throws -> HomeWidgetCard {
            let cards = await PlozziOSHomeWidgetCards.make(watching: [item], upcoming: [], context: context, cache: cache)
            return try XCTUnwrap(cards.watching.first)
        }
        let ordinary = try await project()
        XCTAssertEqual(UIImage(data: try XCTUnwrap(ordinary.artwork))?.cgImage?.height, 320)
        for mode in [SpoilerSettings.Mode.blur, .placeholder] {
            context.spoilers = SpoilerSettings(isEnabled: true, mode: mode)
            let safe = try await project()
            let jpeg = try XCTUnwrap(safe.artwork), pixels = try XCTUnwrap(UIImage(data: jpeg)?.cgImage)
            XCTAssertEqual(Array(jpeg.prefix(2)), [0xff, 0xd8])
            XCTAssertLessThanOrEqual(jpeg.count, 64 * 1_024)
            XCTAssertEqual(pixels.width, 320)
            XCTAssertEqual(pixels.height, 160)
            XCTAssertEqual(safe.title, "The Show")
            XCTAssertEqual(safe.subtitle, item.seasonEpisodeLabel)
            let encoded = String(decoding: try JSONEncoder().encode(safe), as: UTF8.self)
            for secret in ["art.invalid", "series-secret", "still-secret", item.title] { XCTAssertFalse(encoded.contains(secret)) }
        }
        context.spoilers = .default
        context.visibility.continueWatchingShowsSeriesArtwork = true
        let seriesCard = try await project()
        XCTAssertEqual(UIImage(data: try XCTUnwrap(seriesCard.artwork))?.cgImage?.width, 320)

        context.spoilers.isEnabled = true
        item.parentTitle = nil
        item.fallbackArtworkURL = nil
        let masked = try await project()
        XCTAssertEqual(masked.title, String(localized: context.spoilers.maskedTitle(for: item)))
        XCTAssertNil(masked.artwork)

        let resized = still.appending(queryItems: [.init(name: "maxWidth", value: "400")])
        let warmed = await cache.image(for: resized, variant: .landscapeCard)
        XCTAssertNotNil(warmed)
        item.seriesPosterURL = resized
        let release = UpcomingRelease(id: "next", titleKey: "show", item: item, date: .now,
                                      datePrecision: .dateOnly, kind: .episode, interests: [.watching])
        let protected = await PlozziOSHomeWidgetCards.make(watching: [], upcoming: [release], context: context, cache: cache)
        XCTAssertNil(try XCTUnwrap(protected.upcoming.first).artwork)
    }

    func testColdArtworkCoversVisibleQueueAndFallsBackWithoutExportingOversizedResponses() async throws {
        let bytes = image(width: 64, height: 32)
        let oversized = try cacheWidgetImageResponse(bytes + Data(repeating: 0, count: 512 * 1_024))
        let items = try (0...HomeWidgetStore.cardLimit).map { index in
            let poster = index == 1 ? oversized : try cacheWidgetImageResponse(bytes)
            return MediaItem(id: "movie-\(index)", title: "Movie \(index)", kind: .movie,
                             posterURL: poster, backdropURL: index == 3 ? oversized : nil)
        }

        let cacheOnly = await PlozziOSHomeWidgetCards.make(watching: items, upcoming: [],
                                                           context: .init(allowsArtworkFetch: false))
        XCTAssertEqual(cacheOnly.watching.count, HomeWidgetStore.cardLimit)
        XCTAssertTrue(cacheOnly.watching.allSatisfy { $0.artwork == nil })
        let limited = await PlozziOSHomeWidgetCards.make(watching: items, upcoming: [], context: .init())
        let tallWidgetsAvailable: Bool
        if #available(iOS 27.0, *) { tallWidgetsAvailable = true } else { tallWidgetsAvailable = false }
        XCTAssertEqual(limited.watching.map { $0.artwork != nil }, [true, false, true, true, true, tallWidgetsAvailable, false, false])

        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await PlozziOSHomeWidgetCards.make(watching: items, upcoming: [], context: .init())
        }.value
        XCTAssertTrue(cancelled.watching.isEmpty)
    }

    func testWideWidgetCardsPreferBackdropsAndOnlyLayerWarmWordmarksOnUntitledArt() async throws {
        let poster = try XCTUnwrap(URL(string: "fixture://art.invalid/widget-poster"))
        let backdrop = try XCTUnwrap(URL(string: "fixture://art.invalid/widget-backdrop"))
        let logo = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try UIGraphicsImageRenderer(size: CGSize(width: 120, height: 48)).pngData { _ in
            ("Film" as NSString).draw(at: CGPoint(x: 8, y: 4), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 32), .foregroundColor: UIColor.white
            ])
        }.write(to: logo)
        defer { try? FileManager.default.removeItem(at: logo) }
        let wide = image(width: 160, height: 90), tall = image(width: 90, height: 160)
        let cache = ArtworkImageCache(derivedCache: .init(), remoteDataLoader: { $0 == backdrop ? wide : tall })
        for url in [poster, backdrop] {
            let loaded = await cache.image(for: url, variant: .landscapeCard)
            XCTAssertNotNil(loaded)
        }
        var item = MediaItem(id: "film", title: "Film", kind: .movie, posterURL: poster, backdropURL: backdrop)
        item.artworkSelections = [.init(placement: .landscapeCard, references: [.remote(poster)])]
        item.logoURL = logo
        let release = UpcomingRelease(id: "new", titleKey: "film", item: item, date: .now, datePrecision: .dateOnly,
                                      kind: .digital, interests: [.watchlist])
        var context = PlozziOSHomeWidgetCards.Context(allowsArtworkFetch: false)
        context.visibility.continueWatchingLayout = .portrait
        let cold = await PlozziOSHomeWidgetCards.make(watching: [item], upcoming: [], context: context, cache: cache)
        XCTAssertNil(try XCTUnwrap(cold.watching.first).wordmark)
        let warmed = await HeroLogoPipeline.shared.preparedLogo(for: .remote(logo))
        XCTAssertNotNil(warmed)
        var queued = item
        queued.id = "queued"
        let cards = await PlozziOSHomeWidgetCards.make(watching: [item, queued], upcoming: [release], context: context, cache: cache)
        for card in [try XCTUnwrap(cards.watching.first), try XCTUnwrap(cards.upcoming.first)] {
            let bitmap = try XCTUnwrap(UIImage(data: try XCTUnwrap(card.artwork))?.cgImage)
            XCTAssertGreaterThan(bitmap.width, bitmap.height)
            let mark = try XCTUnwrap(card.wordmark)
            XCTAssertEqual(Array(mark.prefix(4)), [137, 80, 78, 71])
            XCTAssertLessThanOrEqual(mark.count, 32 * 1_024)
        }
        let row = try XCTUnwrap(cards.watching.last)
        let rowImage = try XCTUnwrap(UIImage(data: try XCTUnwrap(row.artwork))?.cgImage)
        XCTAssertEqual(rowImage.width, 90)
        XCTAssertNil(row.wordmark)
        context.artwork.usesPlainTextTitles = true
        let plain = await PlozziOSHomeWidgetCards.make(watching: [item], upcoming: [release], context: context, cache: cache)
        for card in [try XCTUnwrap(plain.watching.first), try XCTUnwrap(plain.upcoming.first)] {
            XCTAssertEqual(card.title, item.title)
            XCTAssertNotNil(card.artwork)
            XCTAssertNil(card.wordmark)
        }
        context.artwork.usesPlainTextTitles = false
        item.backdropURL = nil
        let titled = await PlozziOSHomeWidgetCards.make(watching: [item], upcoming: [], context: context, cache: cache)
        XCTAssertNil(try XCTUnwrap(titled.watching.first).wordmark)
    }

    private func image(width: CGFloat, height: CGFloat) -> Data {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }
}

extension XCTestCase {
    func cacheWidgetImageResponse(_ data: Data) throws -> URL {
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        let url = try XCTUnwrap(URL(string: "https://widget-art.invalid/\(UUID()).png"))
        let request = URLRequest(url: url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": "image/png", "Content-Length": String(data.count), "Cache-Control": "max-age=3600"
        ]))
        cache.storeCachedResponse(.init(response: response, data: data, storagePolicy: .allowedInMemoryOnly), for: request)
        addTeardownBlock { cache.removeCachedResponse(for: request) }
        return url
    }
}
#endif
