import AppKit
import CoreModels
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

final class MacHeroBadgeTests: XCTestCase {
    @MainActor
    func testFullInformationPreservesAllScoresAndConcealsUnwatchedTitles() throws {
        var movie = MediaItem(id: "coast", title: "The Coast", kind: .movie, productionYear: 2025)
        movie.overview = "A lighthouse keeper follows a forgotten route across the bay."
        movie.people = [.init(id: "alex", name: "Alex Rivera", kind: "Director")]
        movie.studios = ["Shoreline Films", "Shoreline Films"]
        movie.genres = ["Adventure", "Drama"]
        movie.runtime = 5_400
        movie.originalLanguage = "en"
        movie.officialRating = "PG"
        movie.ratings = [.init(source: .imdb, value: 8.2, scale: .outOfTen),
                         .init(source: .rottenTomatoesAudience, value: 84, scale: .percent),
                         .init(source: .rottenTomatoes, value: 91, scale: .percent),
                         .init(source: .tmdb, value: 8, scale: .outOfTen)]
        let version = MediaVersion(id: "version", width: 3840, videoRange: "HDR10", audioChannels: 6)
        let information = MacDetailInformation(item: movie, version: version, spoilers: .default)
        XCTAssertEqual(information.ratings.map(\.source), [.rottenTomatoes, .rottenTomatoesAudience, .imdb, .tmdb])
        let protected = MacDetailInformation(item: movie, version: version,
                                             spoilers: .init(hideRatingsUntilWatched: true))
        XCTAssertTrue(protected.ratings.isEmpty)
        movie.kind = .episode
        XCTAssertTrue(MacDetailInformation(item: movie, version: version, spoilers: .init(isEnabled: true)).ratings.isEmpty)
        for width in [540, 1040] {
            let palette = width == 540 ? ThemePalette.dark : .light
            let view = information.frame(width: CGFloat(width)).fixedSize(horizontal: true, vertical: true)
                .foregroundStyle(palette.primaryText).background(palette.backgroundBase)
                .environment(\.themePalette, palette).environment(\.colorScheme, palette.isLight ? .light : .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            XCTAssertEqual(image.pixelsWide, width * 2)
            let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                     uniformTypeIdentifier: "public.png")
            shot.name = "Information-\(width)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testSelectedFileReplacesAllFormatsIncludingWhenItsMetadataIsEmpty() {
        let original = MediaVersion(id: "original", width: 3840, videoRange: "HDR10", audioChannels: 8)
        let alternate = MediaVersion(id: "alternate", height: 720, videoRange: "SDR")
        let unknown = MediaVersion(id: "unknown", fileName: "Title.4K.HDR.mkv")
        var item = MediaItem(id: "movie", title: "River", kind: .movie,
                             mediaInfo: .init(video: .init(width: 3840, videoRangeType: "HDR10")),
                             versions: [original, alternate, unknown], selectedVersionID: alternate.id)

        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["720p", "SDR"])
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: original).map(\.label), ["4K", "HDR10", "7.1"])
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: unknown).isEmpty)
        item.selectedVersionID = "removed"
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
    }

    func testSingleFilePrefersRichStreamFactsWithoutRepeatingThemInCopy() {
        let metadata = MediaSourceMetadata(video: .init(width: 3840, videoRangeType: "DOVIWithHDR10"),
                                           audio: .init(codec: "eac3", channels: 6))
        var item = MediaItem(id: "episode", title: "The crossing", kind: .episode, seasonNumber: 1,
                             episodeNumber: 3, officialRating: "TV-G", genres: ["Adventure"], mediaInfo: metadata,
                             versions: [.init(id: "only", width: 3840)])
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.accessibilityText),
                       ["4K", "Dolby Vision HDR10", "Dolby Digital+ 5.1"])
        let copy = MacHeroCopy(item: item, detail: true, spoilers: .init(isEnabled: true))
        XCTAssertEqual(copy.facts, "S1 E3")
        item.mediaInfo = nil
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["4K"])
    }

    func testForeignExternalAndUnplayableFilesSupplyNoFormats() {
        let foreign = MediaVersion(id: "file", height: 720, sourceAccountID: "other")
        var item = MediaItem(id: "movie", title: "River", kind: .movie,
                             mediaInfo: .init(video: .init(width: 3840)), sourceAccountID: "current",
                             versions: [foreign])
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: foreign).isEmpty)
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
        item.versions = [.init(id: "link", height: 1080, container: "strmlnk")]
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
        item.versions = []
        XCTAssertEqual(MacHeroCopy.formats(for: item, version: nil).map(\.label), ["4K"])
        item.locallyValidatedPlayableSource = false
        XCTAssertTrue(MacHeroCopy.formats(for: item, version: nil).isEmpty)
    }

    @MainActor
    func testScoresKeepServerOrderAndDistinctLabelsButOmitDuplicatesAndInvalidNumbers() {
        let server = ExternalRating(source: .provider, value: 8, scale: .outOfTen,
                                    providerDisplay: .init(sourceID: "club", name: "Film Club", value: "A", order: 1))
        let other = ExternalRating(source: .provider, value: 9, scale: .outOfTen,
                                   providerDisplay: .init(sourceID: "festival", name: "Festival", value: "9", order: 2))
        let invalid = ExternalRating(source: .critic, value: .infinity, scale: .percent)
        let badges = MacHeroBadges(ratings: [server, invalid, other, server], familyGuidanceAge: nil, formats: [])
        XCTAssertEqual(badges.ratings, [server, other])
    }

    @MainActor
    func testHeroRendersDistinctCriticAndAudienceMarksAndHonorsExplicitVerdicts() throws {
        func image(_ source: RatingSource, _ value: Double, _ verdict: RatingVerdict? = nil) throws -> Data {
            try renderedScore(.init(source: source, value: value, scale: .percent, verdict: verdict))
        }

        for source in [RatingSource.rottenTomatoes, .rottenTomatoesAudience] {
            XCTAssertEqual(try image(source, 60), try image(source, 60, .positive))
            XCTAssertNotEqual(try image(source, 60), try image(source, 60, .negative))
            XCTAssertEqual(try image(source, 59), try image(source, 59, .negative))
            XCTAssertNotEqual(try image(source, 59), try image(source, 59, .positive))
        }
        XCTAssertNotEqual(try image(.rottenTomatoes, 80), try image(.rottenTomatoesAudience, 80))
        XCTAssertNotEqual(try image(.rottenTomatoes, 35), try image(.rottenTomatoesAudience, 35))
    }

    @MainActor
    func testServerTextOverridesKnownArtworkExceptTMDB() throws {
        let display = ExternalRating.ProviderDisplay(sourceID: "club", name: "Film Club", value: "7.7", order: 0)
        let tmdb = ExternalRating(source: .tmdb, value: 7.7, scale: .outOfTen)
        let imdb = ExternalRating(source: .imdb, value: 7.7, scale: .outOfTen)
        var server = ExternalRating(source: .provider, value: 7.7, scale: .outOfTen, providerDisplay: display)
        let custom = try renderedScore(server)
        server.source = .imdb
        XCTAssertEqual(try renderedScore(server), custom)
        XCTAssertNotEqual(try renderedScore(imdb), custom)
        server.source = .tmdb
        XCTAssertEqual(try renderedScore(server), try renderedScore(tmdb))
        XCTAssertNotEqual(try renderedScore(server), custom)
    }

    @MainActor
    private func renderedScore(_ score: ExternalRating) throws -> Data {
        let badges = MacHeroBadges(ratings: [score], familyGuidanceAge: nil, formats: [])
        return try XCTUnwrap(ImageRenderer(content: badges.fixedSize()).nsImage?.tiffRepresentation)
    }

    @MainActor
    func testHeroRatingArtworkInBothPalettes() throws {
        let ratings: [ExternalRating] = [
            .init(source: .rottenTomatoes, value: 93, scale: .percent),
            .init(source: .rottenTomatoesAudience, value: 48, scale: .percent),
            .init(source: .imdb, value: 8.2, scale: .outOfTen),
            .init(source: .tmdb, value: 7.7, scale: .outOfTen,
                  providerDisplay: .init(sourceID: "tmdb", name: "TMDB", value: "7.7", order: 3)),
            .init(source: .anilist, value: 85, scale: .percent)
        ]
        let other: [ExternalRating] = [
            .init(source: .rottenTomatoes, value: 39, scale: .percent),
            .init(source: .rottenTomatoesAudience, value: 84, scale: .percent),
            .init(source: .metacritic, value: 73, scale: .outOfHundred),
            .init(source: .community, value: 8, scale: .outOfTen),
            .init(source: .critic, value: 86, scale: .percent),
            .init(source: .provider, value: 8, scale: .outOfTen,
                  providerDisplay: .init(sourceID: "club", name: "Film Club", value: "A", order: 5))
        ]
        for palette in [ThemePalette.dark, .light] {
            let fixture = VStack(alignment: .leading) {
                MacHeroBadges(ratings: ratings, familyGuidanceAge: nil, formats: [])
                MacHeroBadges(ratings: other, familyGuidanceAge: nil, formats: [])
            }
            .fixedSize()
            .padding()
            .foregroundStyle(palette.primaryText)
            .background(palette.backgroundBase)
            .tint(.pink)
            .environment(\.themePalette, palette)
            .environment(\.colorScheme, palette.isLight ? .dark : .light)
            let renderer = ImageRenderer(content: fixture)
            renderer.scale = 2
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = palette.isLight ? "Hero ratings – light" : "Hero ratings – dark"
            attachment.lifetime = .keepAlways
            add(attachment)

            let variant = palette.isLight ? "OnLight" : ""
            for asset in ["RatingTomatoFresh", "RatingTomatoRotten", "RatingPopcornFresh" + variant,
                          "RatingPopcornRotten" + variant, "IMDbLogo", "TMDBPrimaryShortBlue",
                          palette.isLight ? "AniListLogoOnLight" : "AniListLogoOnDark"] {
                XCTAssertNotNil(NSImage(named: asset), asset)
            }
        }
    }
}
