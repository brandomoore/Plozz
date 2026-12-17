import AppKit
import CoreModels
import FeatureAuthCore
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacPlayerShelvesTests: XCTestCase {
    private let playing = MediaItem(id: "two", title: "Night", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                                    seriesID: "show", seasonID: "first", sourceAccountID: "home")

    func testResumeCardsFitTheDrawerAndKeepAQuarterCardVisibleWithAndWithoutCaptions() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        var episode = playing
        episode.parentTitle = "A long series title that needs to truncate in the drawer"
        episode.runtime = 3600
        episode.resumePosition = 1200
        let movie = MediaItem(id: "film", title: "Coast", kind: .movie)
        func measure(_ item: MediaItem, viewport: CGFloat) throws -> CGSize {
            let card = MacPlayerResumeCard(item: item, viewer: viewer, viewport: viewport) {}.environment(session)
            var size: CGSize?
            ImageRenderer(content: card).render(rasterizationScale: 4) { rendered, _ in size = rendered }
            return try XCTUnwrap(size)
        }
        for style in ContinueWatchingArtworkStyle.allCases {
            viewer.home.continueWatchingArtworkStyle = style
            for captions in [false, true] {
                viewer.cards.captions.setOverride(captions ? .show : .hide, for: .continueWatching)
                for viewport in [CGFloat(258), 427, 674] {
                    let size = try measure(episode, viewport: viewport)
                    XCTAssertEqual(try measure(movie, viewport: viewport), size)
                    XCTAssertLessThanOrEqual(size.height, 155)
                    let captionHeight = size.height - size.width / style.macCardAspect
                    if captions { XCTAssertGreaterThan(captionHeight, 30) }
                    else { XCTAssertEqual(captionHeight, 0, accuracy: 1) }
                    let whole = ((viewport - size.width / 4) / (size.width + 10)).rounded()
                    XCTAssertGreaterThanOrEqual(whole, 1)
                    XCTAssertEqual(size.width, (viewport - whole * 10) / (whole + 0.25), accuracy: 0.5)
                }
            }
        }
    }

    func testMountedResumeCardUpdatesPlaybackDetailsButAlwaysPlaysInTheDrawer() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let viewer = try XCTUnwrap(session.viewer)
        viewer.home.continueWatchingArtworkStyle = .thumbnail
        viewer.home.setContinueWatchingAction(.openDetails)
        viewer.home.setContinueWatchingPlaybackDetails(.detailed)
        viewer.cards.captions.setOverride(.hide, for: .continueWatching)
        var item = playing
        item.runtime = 3600
        item.resumePosition = 1200
        var plays = 0
        let card = MacPlayerResumeCard(item: item, viewer: viewer, viewport: 674) { plays += 1 }
        let host = NSHostingView(rootView: card.environment(session).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 220, height: 155),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func snapshot() async throws -> Data {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        }
        let detailed = try await snapshot()
        viewer.home.setContinueWatchingPlaybackDetails(.progressOnly)
        let progress = try await snapshot()
        XCTAssertNotEqual(progress, detailed)
        try click(window, at: CGPoint(x: 110, y: 78))
        XCTAssertEqual(plays, 1)
    }

    func testContinueWatchingKeepsSameIDsOnOtherAccountsAndRejectsUnscopedOrUnplayableRows() {
        let other = playing.taggingSource("away")
        let movie = MediaItem(id: "movie", title: "Coast", kind: .movie, resumePosition: 480, sourceAccountID: "home")
        let merged = MediaItem(id: "alias", title: "Night", kind: .episode, sourceAccountID: "away",
                               sources: [.init(accountID: "home", itemID: playing.id)])
        let rows = MacPlayerShelves.resumeItems([
            playing, other, other, merged,
            MediaItem(id: "sibling", title: "Dawn", kind: .episode, seriesID: "show", sourceAccountID: "home"),
            MediaItem(id: "unknown", title: "Missing account", kind: .movie),
            MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: "home"),
            MediaItem(id: "virtual", title: "Future", kind: .episode, locallyValidatedPlayableSource: false,
                      sourceAccountID: "home"),
            movie, movie.taggingSource("away")
        ], excluding: playing)
        XCTAssertEqual(rows.map(\.id), ["two", "movie", "movie"])
        XCTAssertEqual(rows.compactMap(\.sourceAccountID), ["away", "home", "away"])
        XCTAssertEqual(rows.last?.resumePosition, 480)
    }

    func testSeasonOrdersPlayableRowsAndNeverRetagsConflictingChildren() {
        let first = MediaItem(id: "one", title: "Morning", kind: .episode, episodeNumber: 1)
        let third = MediaItem(id: "three", title: "Evening", kind: .episode, episodeNumber: 3)
        let episodes = MacPlayerShelves.episodeItems([
            third, playing, first.taggingSource("away"), first, first,
            MediaItem(id: "wrong", title: "Another season", kind: .episode, seasonID: "second"),
            MediaItem(id: "conflict", title: "Another show", kind: .episode, seriesID: "other"),
            MediaItem(id: "bonus", title: "Bonus", kind: .episode, isExtra: true),
            MediaItem(id: "future", title: "Not aired", kind: .episode, scheduledAirDate: .distantFuture)
        ], for: playing, seasonID: playing.seasonID, number: playing.seasonNumber)
        XCTAssertEqual(episodes.map(\.id), ["one", "two", "three"])
        XCTAssertTrue(episodes.allSatisfy { $0.sourceAccountID == "home" && $0.seriesID == "show" && $0.seasonID == "first" })
        XCTAssertEqual(episodes.first?.seasonEpisodeLabel, "S1 E1")
    }
}
