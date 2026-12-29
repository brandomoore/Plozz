#if canImport(SwiftUI)
import Foundation
import XCTest
import CoreModels
@testable import CoreUI

final class MediaRowPolicyTests: XCTestCase {
    func testContinueWatchingEpisodeNameRespectsSpoilersAndOtherRowCaptions() {
        var episode = MediaItem(id: "e", title: "The Letter", kind: .episode)
        episode.parentTitle = "Example Show"
        episode.seasonNumber = 1
        episode.episodeNumber = 2
        episode.resumePosition = 40
        var spoilers = SpoilerSettings.default
        spoilers.isEnabled = false
        XCTAssertEqual(episode.posterCaptionSubtitle(showsRuntime: false, continueWatchingSpoilers: spoilers), "S1 E2 · The Letter")
        spoilers.isEnabled = true
        XCTAssertEqual(episode.posterCaptionSubtitle(showsRuntime: false, continueWatchingSpoilers: spoilers), "S1 E2")
        XCTAssertEqual(episode.posterCaptionSubtitle(showsRuntime: false), "S1 · E2")
        episode.seasonNumber = nil
        XCTAssertNil(episode.episodeCaptionDetail(spoilers: spoilers))
        spoilers.isEnabled = false
        XCTAssertEqual(episode.episodeCaptionDetail(spoilers: spoilers), "The Letter")
        episode.parentTitle = nil
        XCTAssertNil(episode.episodeCaptionDetail(spoilers: spoilers))
    }

    func testQueuedPreviewDoesNotRepeatURLComparison() {
        var prefetchedIDs = Set<String>()
        var comparisons = 0
        func isDistinct() -> Bool {
            comparisons += 1
            return true
        }

        XCTAssertTrue(MediaArtworkPrefetchPolicy.claimPreview(
            for: "first", prefetchedIDs: &prefetchedIDs, isDistinct: isDistinct()
        ))
        for _ in 0..<20 {
            XCTAssertFalse(MediaArtworkPrefetchPolicy.claimPreview(
                for: "first", prefetchedIDs: &prefetchedIDs, isDistinct: isDistinct()
            ))
        }
        XCTAssertEqual(comparisons, 1)
        XCTAssertEqual(prefetchedIDs, ["first"])

        XCTAssertTrue(MediaArtworkPrefetchPolicy.claimPreview(
            for: "second", prefetchedIDs: &prefetchedIDs, isDistinct: isDistinct()
        ))
        prefetchedIDs.removeAll(keepingCapacity: true)
        XCTAssertTrue(MediaArtworkPrefetchPolicy.claimPreview(
            for: "first", prefetchedIDs: &prefetchedIDs, isDistinct: isDistinct()
        ))
        XCTAssertEqual(comparisons, 3, "Reset/reversal must allow the same artwork to warm again.")
    }

    func testRejectedPreviewDoesNotPreventLaterEligibleArtwork() throws {
        var prefetchedIDs = Set<String>()
        for width in [200, 320, 2000] {
            let url = try XCTUnwrap(URL(
                string: "https://jellyfin.example.test/Items/one/Images/Primary?maxWidth=\(width)"
            ))
            let claimed = MediaArtworkPrefetchPolicy.claimPreview(
                for: "same-item", prefetchedIDs: &prefetchedIDs,
                isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(from: .posterCard, for: url)
            )
            XCTAssertEqual(claimed, width == 2000)
            XCTAssertEqual(prefetchedIDs.isEmpty, width != 2000)
        }
    }

    func testPreviewAdmissionPreservesLegacyQueueAcrossURLKindsAndResets() throws {
        let urls = try [
            "https://jellyfin.example.test/Items/one/Images/Primary?maxWidth=2000",
            "https://emby.example.test/Items/one/Images/Primary?maxWidth=2000",
            "https://plex.example.test/photo/:/transcode?url=%2Flibrary%2Fmetadata%2F1%2Fthumb&width=2000&height=3000",
            "https://image.tmdb.org/t/p/original/one.jpg",
            "https://jellyfin.example.test/Items/one/Images/Primary?maxWidth=200",
            "https://example.test/unresizable.jpg",
            "file:///tmp/fixture-poster.jpg"
        ].map { try XCTUnwrap(URL(string: $0)) }
        var actualIDs = Set<String>()
        var legacyIDs = Set<String>()
        for traversal in [Array(urls.indices), Array(urls.indices.reversed())] {
            actualIDs.removeAll()
            legacyIDs.removeAll()
            var actualQueue: [Int] = []
            var legacyQueue: [Int] = []
            for _ in 0..<3 {
                for index in traversal {
                    let id = String(index)
                    if ArtworkImageVariant.posterPreview.hasDistinctRequestURL(from: .posterCard, for: urls[index]),
                       legacyIDs.insert(id).inserted {
                        legacyQueue.append(index)
                    }
                    if MediaArtworkPrefetchPolicy.claimPreview(
                        for: id, prefetchedIDs: &actualIDs,
                        isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(from: .posterCard, for: urls[index])
                    ) {
                        actualQueue.append(index)
                    }
                }
            }
            XCTAssertEqual(actualQueue, legacyQueue)
            XCTAssertEqual(actualIDs, legacyIDs)
            XCTAssertEqual(actualQueue.count, 4)
        }
    }

    @MainActor
    func testOverlappingWindowsScheduleEachPresentationOnlyOnce() async throws {
        let window = ArtworkPrefetchWindow(limiter: ConcurrencyLimiter(limit: 16))
        defer { window.cancelAll() }
        let probe = PrefetchProbe()
        for index in 0..<5 {
            let requests = MediaRowPrefetchWindow.indices(
                from: index, direction: 1, count: 75,
                lookahead: MediaRowPrefetchWindow.fullArtworkLookahead
            ).map { candidate in
                ArtworkPrefetchWindow.Request(id: "item-\(candidate)") {
                    await probe.start("item-\(candidate)")
                }
            }
            window.update(requests)
            try await waitForPrefetch { await probe.started.count == 9 + index }
        }
        let started = await probe.started
        XCTAssertEqual(started.count, 13, "Overlapping windows must not restart completed preparation.")
    }

    @MainActor
    func testReversalCancelsObsoleteQueuedArtworkWithoutWaitingForIt() async throws {
        let window = ArtworkPrefetchWindow(limiter: ConcurrencyLimiter(limit: 1))
        defer { window.cancelAll() }
        let probe = PrefetchProbe()
        window.update((0..<9).map { index in
            .init(id: "old-\(index)") { await probe.hold("old-\(index)") }
        })
        try await waitForPrefetch { await probe.started.count == 1 }
        window.update([.init(id: "new-policy") { await probe.start("new-policy") }])
        try await waitForPrefetch { await probe.started.contains("new-policy") }
        let started = await probe.started
        XCTAssertEqual(started.count, 2, "Cancelled queued jobs must never start.")
    }

    @MainActor
    func testHeldTitleWindowsLeaveCapacityForDirectionalPosters() async throws {
        let hero = ArtworkPrefetchWindow.homeTitles()
        let series = ArtworkPrefetchWindow.homeTitles()
        let posters = ArtworkPrefetchWindow()
        defer {
            hero.cancelAll()
            series.cancelAll()
            posters.cancelAll()
        }
        let probe = PrefetchProbe()
        for (name, window) in [("hero", hero), ("series", series)] {
            window.update((0..<4).map { index in
                .init(id: "\(name)-\(index)") { await probe.hold(name) }
            })
        }
        try await waitForPrefetch { await probe.started.count >= 2 }
        posters.update([.init(id: "right") { await probe.start("right") }])
        try await waitForPrefetch { await probe.started.contains("right") }
        let started = await probe.started
        XCTAssertEqual(started.count, 3, "All speculative title windows must share one budget.")
    }

    @MainActor
    func testHeldBackgroundMetadataDoesNotOccupyForegroundPermits() async throws {
        let probe = PrefetchProbe()
        let background = Task {
            await ArtworkSession.resolveArtwork(background: true) {
                await probe.hold("background")
                return nil
            }
        }
        defer { background.cancel() }
        try await waitForPrefetch { await probe.started.contains("background") }
        let foreground = Task {
            await ArtworkSession.resolveArtwork(background: false) {
                await probe.start("foreground")
                return nil
            }
        }
        defer { foreground.cancel() }
        try await waitForPrefetch { await probe.started.contains("foreground") }
        background.cancel()
        _ = await background.value
        _ = await foreground.value
    }

    @MainActor
    private func waitForPrefetch(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let satisfied = await condition()
        XCTAssertTrue(satisfied)
    }

    private actor PrefetchProbe {
        var started: [String] = []

        func start(_ id: String) { started.append(id) }

        func hold(_ id: String) async {
            started.append(id)
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func testPrefetchWindowFollowsRightwardTraversal() {
        XCTAssertEqual(
            MediaRowPrefetchWindow.indices(
                from: 5,
                direction: 1,
                count: 20,
                lookahead: 3
            ),
            [5, 6, 7, 8]
        )
    }

    func testPrefetchWindowReversesForReturnTraversal() {
        XCTAssertEqual(
            MediaRowPrefetchWindow.direction(
                from: 12,
                to: 11,
                fallback: 1
            ),
            -1
        )
        XCTAssertEqual(
            MediaRowPrefetchWindow.indices(
                from: 11,
                direction: -1,
                count: 20,
                lookahead: 3
            ),
            [11, 10, 9, 8]
        )
    }

    func testPrefetchWindowClampsAtRowEdges() {
        XCTAssertEqual(
            MediaRowPrefetchWindow.indices(
                from: 1,
                direction: -1,
                count: 20,
                lookahead: 8
            ),
            [1, 0]
        )
        XCTAssertEqual(
            MediaRowPrefetchWindow.indices(
                from: 18,
                direction: 1,
                count: 20,
                lookahead: 8
            ),
            [18, 19]
        )
    }

    func testArtworkLookaheadKeepsFullImagesNearAndPreviewsFurtherAhead() {
        XCTAssertEqual(MediaRowPrefetchWindow.fullArtworkLookahead, 8)
        XCTAssertEqual(MediaRowPrefetchWindow.previewArtworkLookahead, 16)
        XCTAssertEqual(
            MediaRowPrefetchWindow.indices(
                from: 0,
                direction: 1,
                count: 30,
                lookahead: MediaRowPrefetchWindow.fullArtworkLookahead
            ),
            Array(0...8)
        )
    }

    func testEntryCallbackObservesFocusWithoutCreatingAnEntryGate() {
        XCTAssertTrue(MediaRowFocusPolicy.observesFocus(
            initialFocusID: nil,
            defaultFocusID: nil,
            hasOnFocusEntered: true,
            hasOnFocusChange: false
        ))
        XCTAssertFalse(MediaRowFocusPolicy.usesEntryGate(defaultFocusID: nil))
    }

    func testDefaultTargetObservesFocusAndCreatesAnEntryGate() {
        XCTAssertTrue(MediaRowFocusPolicy.observesFocus(
            initialFocusID: nil,
            defaultFocusID: "episode-8",
            hasOnFocusEntered: false,
            hasOnFocusChange: false
        ))
        XCTAssertTrue(MediaRowFocusPolicy.usesEntryGate(defaultFocusID: "episode-8"))
    }

    func testPlaceholderModePrefetchesOnlySpoilerSafeFallbackArtwork() {
        let artwork = artworkURLs()
        let candidates = MediaArtworkPrefetchPolicy.candidates(
            for: episode(artwork: artwork),
            style: .landscape,
            spoilerSettings: SpoilerSettings(isEnabled: true, mode: .placeholder)
        )

        XCTAssertEqual(candidates, [artwork.fallback])
        XCTAssertFalse(candidates.contains(artwork.still))
        XCTAssertFalse(candidates.contains(artwork.backdrop))
    }

    /// A landscape card wants the show's wide backdrop, keeping its vertical
    /// poster as a last resort — a cropped poster still identifies the show, and a
    /// blank card does not.
    func testPlaceholderModePrefersSeriesBackdropThenSeriesPosterOnLandscape() {
        let artwork = artworkURLs()
        let candidates = MediaArtworkPrefetchPolicy.candidates(
            for: episode(artwork: artwork, seriesPoster: artwork.seriesPoster),
            style: .landscape,
            spoilerSettings: SpoilerSettings(isEnabled: true, mode: .placeholder)
        )

        XCTAssertEqual(candidates, [artwork.fallback, artwork.seriesPoster])
        XCTAssertFalse(candidates.contains(artwork.still))
        XCTAssertFalse(candidates.contains(artwork.backdrop))
    }

    /// A poster card wants the vertical show poster first — the reverse order.
    func testPlaceholderModePrefersSeriesPosterOnAPosterCard() {
        let artwork = artworkURLs()
        let candidates = MediaArtworkPrefetchPolicy.candidates(
            for: episode(artwork: artwork, seriesPoster: artwork.seriesPoster),
            style: .poster,
            spoilerSettings: SpoilerSettings(isEnabled: true, mode: .placeholder)
        )

        XCTAssertEqual(candidates, [artwork.seriesPoster, artwork.fallback])
        XCTAssertFalse(candidates.contains(artwork.still))
    }

    /// The shape Plex and direct shares sent for years: no `fallbackArtworkURL` at
    /// all, because neither provider ever populated it. A ladder that knew only
    /// that field warmed nothing here — which is how "Placeholder Art" became a
    /// row of grey boxes on two of the three backends.
    func testPlaceholderModeStillFindsArtWithoutASeriesBackdrop() {
        let artwork = artworkURLs()
        let candidates = MediaArtworkPrefetchPolicy.candidates(
            for: episode(
                artwork: artwork,
                seriesPoster: artwork.seriesPoster,
                includesSeriesBackdrop: false
            ),
            style: .landscape,
            spoilerSettings: SpoilerSettings(isEnabled: true, mode: .placeholder)
        )

        XCTAssertEqual(candidates, [artwork.seriesPoster])
        XCTAssertFalse(candidates.contains(artwork.still),
                       "never the episode's own frame, however little else is available")
        XCTAssertFalse(candidates.contains(artwork.backdrop))
    }

    func testBlurModePrefetchesRealArtworkNeededForBlur() {
        let artwork = artworkURLs()
        XCTAssertEqual(
            MediaArtworkPrefetchPolicy.candidates(
                for: episode(artwork: artwork),
                style: .landscape,
                spoilerSettings: SpoilerSettings(isEnabled: true, mode: .blur)
            ),
            [artwork.still, artwork.backdrop]
        )
    }

    /// A poster card of an episode paints the SHOW's poster whatever the spoiler
    /// mode — there is no episode frame on it to mask — so blur mode must warm the
    /// series ladder here too, not the still it will never draw.
    func testBlurModePrefetchesSeriesArtworkOnAPosterCard() {
        let artwork = artworkURLs()
        let candidates = MediaArtworkPrefetchPolicy.candidates(
            for: episode(artwork: artwork, seriesPoster: artwork.seriesPoster),
            style: .poster,
            spoilerSettings: SpoilerSettings(isEnabled: true, mode: .blur)
        )

        XCTAssertEqual(candidates, [artwork.seriesPoster, artwork.fallback])
        XCTAssertFalse(candidates.contains(artwork.still),
                       "the episode's own frame is the one thing a poster card must never warm")
    }

    /// The mask is what changes by shape, not the rule: a landscape card really
    /// does carry the still, so blur mode keeps warming it.
    func testBlurModeStillPrefetchesTheStillOnALandscapeCard() {
        let artwork = artworkURLs()
        XCTAssertEqual(
            MediaArtworkPrefetchPolicy.candidates(
                for: episode(artwork: artwork, seriesPoster: artwork.seriesPoster),
                style: .landscape,
                spoilerSettings: SpoilerSettings(isEnabled: true, mode: .blur)
            ),
            [artwork.still, artwork.backdrop]
        )
    }

    /// A watched episode is hidden by no rule, so a poster card goes back to the
    /// ordinary ladder — the series poster first (a poster grid always wants the
    /// vertical art), but with the episode's own image restored behind it.
    func testWatchedEpisodeKeepsTheOrdinaryPosterLadder() {
        let artwork = artworkURLs()
        XCTAssertEqual(
            MediaArtworkPrefetchPolicy.candidates(
                for: episode(artwork: artwork, isPlayed: true, seriesPoster: artwork.seriesPoster),
                style: .poster,
                spoilerSettings: SpoilerSettings(isEnabled: true, mode: .blur)
            ),
            [artwork.seriesPoster, artwork.still, artwork.fallback]
        )
    }

    func testWatchedEpisodePrefetchesRealArtworkInPlaceholderMode() {
        let artwork = artworkURLs()
        XCTAssertEqual(
            MediaArtworkPrefetchPolicy.candidates(
                for: episode(artwork: artwork, isPlayed: true),
                style: .landscape,
                spoilerSettings: SpoilerSettings(isEnabled: true, mode: .placeholder)
            ),
            [artwork.still, artwork.backdrop]
        )
    }

    /// Series-artwork mode paints show art on every card whatever the watch state,
    /// so the prefetcher must warm that rather than a thumbnail the card will
    /// never draw — including for a watched episode, which no spoiler rule hides.
    func testSeriesArtworkModePrefetchesShowArtRegardlessOfWatchState() {
        let artwork = artworkURLs()
        for isPlayed in [false, true] {
            let candidates = MediaArtworkPrefetchPolicy.candidates(
                for: episode(artwork: artwork, isPlayed: isPlayed, seriesPoster: artwork.seriesPoster),
                style: .landscape,
                spoilerSettings: SpoilerSettings(isEnabled: false),
                showsSeriesArtwork: true
            )
            XCTAssertEqual(candidates, [artwork.fallback, artwork.seriesPoster])
            XCTAssertFalse(candidates.contains(artwork.still), "isPlayed: \(isPlayed)")
        }
    }

    /// A movie in Continue Watching already *is* the show, so it keeps its own
    /// art rather than being routed down the series ladder.
    func testSeriesArtworkModeLeavesNonEpisodesOnTheirOwnArtwork() {
        let backdrop = URL(string: "https://example.com/movie-backdrop.jpg")!
        let poster = URL(string: "https://example.com/movie-poster.jpg")!
        let movie = MediaItem(
            id: "movie-1",
            title: "A Movie",
            kind: .movie,
            posterURL: poster,
            backdropURL: backdrop
        )

        XCTAssertEqual(
            MediaArtworkPrefetchPolicy.candidates(
                for: movie,
                style: .landscape,
                spoilerSettings: SpoilerSettings(isEnabled: true, mode: .placeholder),
                showsSeriesArtwork: true
            ),
            [backdrop, poster]
        )
    }

    /// A movie is never a spoiler candidate, so a poster card draws its OWN
    /// poster and the prefetcher must warm that. Guards the `.episode` clause in
    /// the policy: without it, widening the spoiler rule to another kind (as
    /// `shouldHideRatings` was widened to series and seasons) would have the
    /// prefetcher warm series art for a card still drawing the item's own.
    func testPosterPolicyLeavesNonEpisodesOnTheirOwnArtwork() {
        let poster = URL(string: "https://example.com/movie-poster.jpg")!
        let fallback = URL(string: "https://example.com/movie-fallback.jpg")!
        let movie = MediaItem(
            id: "movie-1",
            title: "A Movie",
            kind: .movie,
            posterURL: poster,
            fallbackArtworkURL: fallback
        )

        for mode in [SpoilerSettings.Mode.blur, .placeholder] {
            XCTAssertEqual(
                MediaArtworkPrefetchPolicy.candidates(
                    for: movie,
                    style: .poster,
                    spoilerSettings: SpoilerSettings(isEnabled: true, mode: mode)
                ),
                [poster, fallback],
                "mode: \(mode)"
            )
        }
    }

    private typealias ArtworkURLs = (still: URL, backdrop: URL, fallback: URL, seriesPoster: URL)

    private func artworkURLs() -> ArtworkURLs {
        (
            URL(string: "https://example.com/episode-still.jpg")!,
            URL(string: "https://example.com/episode-backdrop.jpg")!,
            URL(string: "https://example.com/series-fallback.jpg")!,
            URL(string: "https://example.com/series-poster.jpg")!
        )
    }

    private func episode(
        artwork: ArtworkURLs,
        isPlayed: Bool = false,
        seriesPoster: URL? = nil,
        includesSeriesBackdrop: Bool = true
    ) -> MediaItem {
        MediaItem(
            id: "episode-8",
            title: "Finale",
            kind: .episode,
            isPlayed: isPlayed,
            posterURL: artwork.still,
            seriesPosterURL: seriesPoster,
            backdropURL: artwork.backdrop,
            fallbackArtworkURL: includesSeriesBackdrop ? artwork.fallback : nil
        )
    }
}
#endif
