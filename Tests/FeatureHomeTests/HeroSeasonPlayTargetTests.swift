import XCTest
import CoreModels
import FeatureHomeCore

/// A season reaching the player directly is a real, shipped bug: Plex and
/// Jellyfin both return SEASONS in a show's Recently Added, so one lands in the
/// hero, and a Play tap handed the season's ratingKey straight to the player.
/// The container holds no media, so Plex answered `notFound` and the viewer got
/// "We couldn't find what you were looking for" — while the same title played
/// fine from its detail page, because that path walks down to an episode.
final class HeroSeasonPlayTargetTests: XCTestCase {

    func testSeasonResolvesToNextUpEpisodeRatherThanPlayingItself() async {
        let episodes = [
            episode("e1", season: 1, number: 1, played: true),
            episode("e2", season: 1, number: 2, played: false),
        ]
        let provider = FakeMediaProvider(allItems: episodes)
        provider.childrenByParent = ["season-1": episodes]

        let target = await HeroPlayTargetResolver.playbackTarget(
            for: season("season-1", number: 1),
            provider: provider
        )

        XCTAssertEqual(target?.id, "e2", "a season must resolve to its next-up episode")
        XCTAssertEqual(target?.kind, .episode)
    }

    /// The season's own account must survive resolution, or best-source routing
    /// sends playback at the wrong server.
    func testResolvedEpisodeInheritsTheSeasonsAccount() async {
        let episodes = [episode("e1", season: 2, number: 1, played: false)]
        let provider = FakeMediaProvider(allItems: episodes)
        provider.childrenByParent = ["season-2": episodes]

        var input = season("season-2", number: 2)
        input.sourceAccountID = "account-A"

        let target = await HeroPlayTargetResolver.playbackTarget(
            for: input,
            provider: provider
        )

        XCTAssertEqual(target?.sourceAccountID, "account-A")
    }

    /// A season whose episodes can't be fetched must yield nil so the caller
    /// opens the detail page, rather than falling through to the player.
    func testSeasonWithNoEpisodesResolvesToNil() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = ["season-3": []]

        let target = await HeroPlayTargetResolver.playbackTarget(
            for: season("season-3", number: 3),
            provider: provider
        )

        XCTAssertNil(target)
    }

    func testContainerKindsAreFlaggedForResolution() {
        XCTAssertTrue(MediaItemKind.series.needsPlaybackTargetResolution)
        XCTAssertTrue(MediaItemKind.season.needsPlaybackTargetResolution)
        // Directly playable kinds must keep going straight to the player.
        XCTAssertFalse(MediaItemKind.movie.needsPlaybackTargetResolution)
        XCTAssertFalse(MediaItemKind.episode.needsPlaybackTargetResolution)
        XCTAssertFalse(MediaItemKind.video.needsPlaybackTargetResolution)
        // Deliberately unchanged pass-through kinds.
        XCTAssertFalse(MediaItemKind.folder.needsPlaybackTargetResolution)
        XCTAssertFalse(MediaItemKind.collection.needsPlaybackTargetResolution)
        XCTAssertFalse(MediaItemKind.unknown.needsPlaybackTargetResolution)
    }

    func testLinkedSeasonSelectsNextUpOnlyFromItsVisiblePlayableChildren() async throws {
        var parent = season("s1", number: 1)
        parent.sourceAccountID = "a"
        parent.seriesID = "show"
        parent.libraryID = "lib"
        var owned = episode("owned", season: 1, number: 3, played: false)
        owned.seasonID = parent.id
        var metadata = episode("missing", season: 1, number: 1, played: false)
        metadata.locallyValidatedPlayableSource = false
        var hidden = episode("hidden", season: 1, number: 2, played: false)
        hidden.libraryID = "hidden"
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = [parent.id: [metadata, hidden, owned]]
        let scope = LibraryMatchScope(accountIDs: ["a"], disabledKeys: ["a:hidden"])
        let next = try await HeroPlayTargetResolver.linkedPlaybackTarget(for: parent, provider: provider, scope: scope)
        XCTAssertEqual(next.id, "owned")
        XCTAssertEqual(next.libraryID, "lib")
        XCTAssertEqual(next.sourceAccountID, "a")
        provider.childrenByParent = [parent.id: [metadata, hidden]]
        do {
            _ = try await HeroPlayTargetResolver.linkedPlaybackTarget(for: parent, provider: provider, scope: scope)
            XCTFail("A season with no accessible video must not start playback")
        } catch AppError.notFound {}
    }

    func testLinkedVersionPickRetainsOnlyTheSamePhysicalItemsVerifiedLibrary() async throws {
        let provider = FakeMediaProvider(allItems: [])
        let scope = LibraryMatchScope(accountIDs: ["a", "b"], disabledKeys: ["a:hidden", "b:hidden"])
        let opened = episode("e3", season: 2, number: 3, played: false).taggingSource("a").taggingLibrary("tv")
        let file = MediaVersion(id: "alternate-file")
        let source = MediaSourceRef(accountID: "a", itemID: opened.id, kind: .episode, versions: [file])
        var refreshed = opened
        refreshed.libraryID = nil
        let selected = DetailPlaybackSelection.playItem(
            for: refreshed, sources: [source], activeAccountID: "a", versionID: file.id, explicit: true
        ).retainingLinkedLibrary(from: opened)
        let target = try await HeroPlayTargetResolver.linkedPlaybackTarget(for: selected, provider: provider, scope: scope)
        XCTAssertEqual(target.libraryID, "tv")
        XCTAssertEqual(target.selectedVersionID, file.id)

        let sibling = MediaSourceRef(accountID: "a", itemID: "sibling", kind: .episode)
        let otherAccount = MediaSourceRef(accountID: "b", itemID: opened.id, kind: .episode)
        for candidate in [opened.selectingSource(sibling), opened.selectingSource(otherAccount),
                          refreshed.taggingLibrary("hidden"), MediaItem(id: opened.id, title: "Movie", kind: .movie).taggingSource("a")] {
            do {
                _ = try await HeroPlayTargetResolver.linkedPlaybackTarget(
                    for: candidate.retainingLinkedLibrary(from: opened), provider: provider, scope: scope
                )
                XCTFail("An unrelated copy or a hidden library must not inherit the opening library")
            } catch AppError.notFound {}
        }
        var verifiedSibling = sibling
        verifiedSibling.libraryID = "other-tv"
        let alternate = opened.selectingSource(verifiedSibling).retainingLinkedLibrary(from: opened)
        let other = try await HeroPlayTargetResolver.linkedPlaybackTarget(for: alternate, provider: provider, scope: scope)
        XCTAssertEqual(other.libraryID, "other-tv")
    }

    private func season(_ id: String, number: Int) -> MediaItem {
        var item = MediaItem(id: id, title: "Season \(number)", kind: .season)
        item.seasonNumber = number
        return item
    }

    private func episode(
        _ id: String,
        season: Int,
        number: Int,
        played: Bool
    ) -> MediaItem {
        var item = MediaItem(id: id, title: "Episode \(number)", kind: .episode)
        item.seasonNumber = season
        item.episodeNumber = number
        item.isPlayed = played
        return item
    }
}
