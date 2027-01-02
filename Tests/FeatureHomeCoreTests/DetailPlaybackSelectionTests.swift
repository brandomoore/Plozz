import XCTest
import CoreModels
@testable import FeatureHomeCore

final class DetailPlaybackSelectionTests: XCTestCase {
    func testSyncedSeriesChoiceSelectsMatchingFormatOnAnotherDeviceAndClears() throws {
        let suite = "SeriesChoiceSync.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sender = VersionPreferenceStore(defaults: defaults, namespace: "sender")
        let receiver = VersionPreferenceStore(defaults: defaults, namespace: "receiver")
        let episode = MediaItem(id: "next", title: "Episode", kind: .episode, seriesID: "series", sourceAccountID: "server")
        let key = DetailPlaybackSelection.versionPreferenceKey(for: episode)
        let versions = [
            MediaVersion(id: "next-hd", height: 1080, isDefault: true, videoCodec: "h264"),
            MediaVersion(id: "next-sd", height: 480, videoCodec: "h264")
        ]
        func transferAndSelect() throws -> String? {
            var records: [SyncRecordID: Data] = [:]
            ProfileSettingsTransfer.captureCloud(profileID: "viewer", namespace: "sender", defaults: defaults,
                                                 device: .appleTV, fallback: [:], into: &records)
            for (name, data) in records {
                let record = try XCTUnwrap(SyncRecordKey.parse(name))
                _ = ProfileSettingsTransfer.applyCloud(record, value: data, namespace: "receiver",
                                                        defaults: defaults, device: .iPad)
            }
            return DetailPlaybackSelection.preferredVersionID(
                for: episode, versions: versions, versionOverride: nil, preferences: receiver, capabilities: .default
            )
        }
        XCTAssertEqual(try transferAndSelect(), "next-hd")
        sender.rememberVersion(.init(id: "previous-sd", height: 480, videoCodec: "h264"), forTitle: key)
        XCTAssertEqual(try transferAndSelect(), "next-sd")
        sender.setPreferredVersionID(nil, forTitle: key)
        sender.setPreferredVersionDescriptor(nil, forTitle: key)
        XCTAssertEqual(try transferAndSelect(), "next-hd")
    }

    func testAutomaticRecognizesNumberedTitleAndPrefersInspectedFileOverPackEstimate() {
        var item = MediaItem(id: "episode", title: "The Hero's Melancholy", kind: .episode,
                             parentTitle: "Show", seasonNumber: 1, episodeNumber: 9)
        let inspected = MediaVersion(
            id: "inspected", fileName: "09. The Hero's Melancholy", height: 1080, sizeBytes: 4_700_000_000,
            duration: 1_431, videoCodec: "h264",
            sourceMetadata: .init(video: .init(frameRate: 24), audio: .init(sampleRate: 48_000))
        )
        let sparse = MediaVersion(id: "estimate", fileName: "Show.S01E09.mkv", height: 1080,
                                  bitrate: 80_000_000, duration: 1_440, isDefault: true, videoCodec: "h264")
        var pack = sparse
        pack.id = "pack"
        pack.height = 2160
        pack.sizeBytes = 90_000_000_000
        let store = VersionPreferenceStore(namespace: UUID().uuidString)
        item.versions = [pack, sparse, inspected]
        XCTAssertEqual(DetailPlaybackSelection.playbackReady(item, preferences: store, capabilities: .default).selectedVersionID, "inspected")
        item.versions = [pack, sparse]
        XCTAssertEqual(DetailPlaybackSelection.playbackReady(item, preferences: store, capabilities: .default).selectedVersionID, "estimate")
    }

    func testAutomaticMatchesTheSeriesAndEpisodeBeforeStoredChoicesAndQuality() {
        var item = MediaItem(id: "ep", title: "Arrival", kind: .episode, parentTitle: "Example Show",
                             seasonNumber: 2, episodeNumber: 62)
        item.seriesID = "series"
        item.versions = [
            MediaVersion(id: "other", fileName: "Other.Show.S05E02.mkv", height: 2160, isDefault: true, videoCodec: "hevc"),
            MediaVersion(id: "arc", name: "Example Show Movie Arc S02 E62", height: 2160, videoCodec: "hevc"),
            MediaVersion(id: "pack", fileName: "Example.Show.S02E62-77.mkv", height: 2160, videoCodec: "hevc"),
            MediaVersion(id: "small", fileName: "Example.Show.s02e62.mkv", height: 720, videoCodec: "h264"),
            MediaVersion(id: "large", fileName: "[Group] Example.Show.S002E062.mkv", height: 1080, videoCodec: "h264")
        ]
        let store = VersionPreferenceStore(namespace: UUID().uuidString)
        store.setPreferredVersionDescriptor(MediaVersionDescriptor(version: item.versions[0]), forTitle: "series")
        item.selectedVersionID = "other"
        let ready = DetailPlaybackSelection.playbackReady(item, preferences: store, capabilities: .default)
        XCTAssertEqual(ready.selectedVersionID, "large")
        XCTAssertEqual(ready.versions, item.versions)
        XCTAssertEqual(DetailPlaybackSelection.preferredVersionID(
            for: item, versions: item.versions, versionOverride: nil, preferences: store,
            capabilities: .default, mode: .serverOrder
        ), "other")
        item.explicitVersionSelection = true
        XCTAssertEqual(DetailPlaybackSelection.preferredVersionID(
            for: item, versions: item.versions, versionOverride: nil, preferences: store,
            capabilities: .default, mode: .automatic
        ), "other")
    }

    func testAutomaticUsesProviderLabelsButNotOverContradictoryFilenames() {
        var item = MediaItem(id: "ep", title: "Pilot", kind: .episode, parentTitle: "Example",
                             seasonNumber: 1, episodeNumber: 1)
        let label = "HD\nExample 🍂 S01 🎞️ E01"
        item.versions = [
            MediaVersion(id: "wrong", name: label, fileName: "Example.S01E10.mkv", isDefault: true),
            MediaVersion(id: "right", name: label)
        ]
        let store = VersionPreferenceStore(namespace: UUID().uuidString)
        XCTAssertEqual(DetailPlaybackSelection.playbackReady(item, preferences: store, capabilities: .default).selectedVersionID, "right")
        item.versions[1].name = "HD"
        item.versions[0].fileName = nil
        item.versions[0].name = "Original"
        XCTAssertEqual(DetailPlaybackSelection.playbackReady(item, preferences: store, capabilities: .default).selectedVersionID, "wrong")
    }

    func testResolvedPickerAndPlayKeepCollidingFilesScopedToAccountAndEdition() throws {
        let item = selectionItem()
        let sources = [
            selectionSource(item, account: "plex", id: "10"),
            selectionSource(item, account: "jellyfin", id: "10"),
            selectionSource(item, account: "jellyfin", id: "20")
        ]
        let chosen = sources[2].selectableVersions[0]
        let result = resolve(item, sources: sources, source: "jellyfin", version: chosen.id)

        XCTAssertEqual(result.serverChoices.map(\.accountID), ["plex", "jellyfin"])
        XCTAssertEqual(result.source?.accountID, "jellyfin")
        XCTAssertEqual(Set(result.versions.compactMap(\.sourceItemID)), ["10", "20"])
        XCTAssertTrue(result.versions.allSatisfy { $0.sourceAccountID == "jellyfin" })
        XCTAssertEqual(result.selectedVersionID, chosen.id)
        XCTAssertEqual(result.playItem.id, "20")
        XCTAssertEqual(result.playItem.sourceAccountID, "jellyfin")
        XCTAssertEqual(result.playItem.selectedVersionID, "file-small")
        XCTAssertTrue(result.playItem.explicitSourceSelection)
        XCTAssertTrue(result.playItem.explicitVersionSelection)
    }

    func testResolutionPreservesOpeningEditionUntilAnExplicitVersionChoice() {
        var item = selectionItem()
        item.editionOpeningSource = .init(accountID: "plex", itemID: "10")
        let sources = [
            selectionSource(item, account: "plex", id: "20"),
            selectionSource(item, account: "plex", id: "10")
        ]
        let opened = resolve(item, sources: sources)
        XCTAssertEqual(opened.source?.itemID, "10")
        XCTAssertEqual(opened.versions.map(\.id), (sources[1].selectableVersions + sources[0].selectableVersions).map(\.id))
        XCTAssertEqual(opened.playItem.id, "10")
        XCTAssertTrue(opened.playItem.explicitSourceSelection)
        XCTAssertFalse(opened.playItem.explicitVersionSelection)

        let alternate = sources[0].selectableVersions[0]
        let picked = resolve(item, sources: sources, version: alternate.id)
        XCTAssertEqual(picked.playItem.id, "20")
        XCTAssertEqual(picked.playItem.selectedVersionID, "file-small")
    }

    func testResolutionRecomputesAfterAnUnavailableSourceIsRemoved() {
        let item = selectionItem()
        let primary = selectionSource(item, account: "plex", id: "10")
        let alternate = selectionSource(item, account: "jellyfin", id: "20")
        let selected = resolve(item, sources: [primary, alternate], source: "jellyfin")
        XCTAssertEqual(selected.playItem.sourceAccountID, "jellyfin")
        XCTAssertEqual(selected.playItem.id, "20")

        let remaining = resolve(item, sources: [primary], source: "jellyfin")
        XCTAssertEqual(remaining.serverChoices.map(\.accountID), ["plex"])
        XCTAssertNil(remaining.source, "One source retains the version-only path.")
        XCTAssertEqual(remaining.playItem.sourceAccountID, "plex")
        XCTAssertEqual(remaining.playItem.id, "10")
    }

    func testGroupedUnknownDefaultsKeepTheirAutomaticTiebreakWithoutMovingRows() {
        let item = selectionItem()
        let sources = [("10", Int64(100)), ("20", Int64(500))].map { id, size in
            MediaSourceRef(accountID: "plex", itemID: id, kind: .movie,
                           versions: [MediaVersion(id: "file", sizeBytes: size, isDefault: true)])
        }
        let result = resolve(item, sources: sources)
        XCTAssertEqual(result.versions.compactMap(\.sourceItemID), ["10", "20"])
        XCTAssertEqual(result.selectedVersionID, sources[1].selectableVersions[0].id)
    }

    func testEpisodeResolutionDoesNotUseSeriesVersionsOrWatchState() {
        var episode = selectionItem()
        episode.kind = .episode
        episode.seriesID = "series"
        episode.resumePosition = 180
        let containers = ["plex", "jellyfin"].map {
            MediaSourceRef(accountID: $0, itemID: "series", kind: .series,
                           versions: [MediaVersion(id: "container-file")], resumePosition: 900)
        }
        let result = resolve(episode, sources: containers)
        XCTAssertEqual(result.playItem.id, episode.id)
        XCTAssertEqual(result.playItem.kind, .episode)
        XCTAssertEqual(result.playItem.resumePosition, 180)
        XCTAssertEqual(result.versions.map(\.id), episode.versions.map(\.id))
        XCTAssertNotEqual(result.playItem.selectedVersionID, "container-file")
    }

    func testResolutionMatchesExistingCompositionAcrossModesAndExplicitChoices() {
        let item = selectionItem()
        let sources = [
            selectionSource(item, account: "plex", id: "10"),
            selectionSource(item, account: "jellyfin", id: "20")
        ]
        for mode in [PlaybackVersionSelectionMode.automatic, .serverOrder] {
            let preferences = SelectionPreferences(selectionMode: mode)
            for available in [[], [sources[0]], sources] {
                for sourceOverride in [String?.none, "jellyfin", "removed"] {
                    for versionOverride in [String?.none, "file-small", "missing"] {
                        for pinned in [false, true] {
                            let source = DetailPlaybackSelection.preferredSource(
                                sourceOverride: sourceOverride, libraryOrigin: "plex",
                                itemSourceAccountID: item.sourceAccountID, sources: available,
                                capabilities: .detected(), openingSource: item.editionOpeningSource
                            )
                            let versions = DetailPlaybackSelection.versions(
                                for: item, sources: available, activeAccountID: source?.accountID
                            )
                            let versionID = DetailPlaybackSelection.preferredVersionID(
                                for: item, versions: versions, versionOverride: versionOverride,
                                preferences: preferences, capabilities: .detected(), sources: available
                            )
                            let expected = DetailPlaybackSelection.playItem(
                                for: item, sources: available, activeAccountID: source?.accountID,
                                versionID: versionID,
                                explicit: pinned || sourceOverride != nil || versionOverride != nil,
                                explicitVersion: versionOverride != nil || item.explicitVersionSelection
                            )
                            let actual = DetailPlaybackSelection.resolve(
                                for: item, sources: available, sourceOverride: sourceOverride,
                                versionOverride: versionOverride, libraryOrigin: "plex",
                                isLibraryOriginPinned: pinned, preferences: preferences,
                                capabilities: .detected()
                            )
                            XCTAssertEqual(actual.source, source)
                            XCTAssertEqual(actual.versions, versions)
                            XCTAssertEqual(actual.selectedVersionID, versionID)
                            XCTAssertEqual(actual.playItem, expected)
                        }
                    }
                }
            }
        }
    }

    private func selectionItem() -> MediaItem {
        MediaItem(
            id: "10", title: "Movie", kind: .movie, sourceAccountID: "plex",
            versions: [
                MediaVersion(id: "file-small", height: 720, videoCodec: "h264"),
                MediaVersion(id: "file-large", height: 1080, videoCodec: "h264")
            ]
        )
    }

    private func selectionSource(_ item: MediaItem, account: String, id: String) -> MediaSourceRef {
        MediaSourceRef(accountID: account, itemID: id, kind: item.kind, versions: item.versions)
    }

    private struct SelectionPreferences: VersionPreferenceStoring {
        var selectionMode: PlaybackVersionSelectionMode = .automatic
        func preferredVersionID(forTitle titleID: String) -> String? { nil }
        func setPreferredVersionID(_ versionID: String?, forTitle titleID: String) {}
    }

    private func resolve(
        _ item: MediaItem,
        sources: [MediaSourceRef],
        source: String? = nil,
        version: String? = nil
    ) -> DetailPlaybackSelection.Resolution {
        DetailPlaybackSelection.resolve(
            for: item, sources: sources, sourceOverride: source, versionOverride: version,
            libraryOrigin: nil, isLibraryOriginPinned: false,
            preferences: SelectionPreferences(), capabilities: .detected()
        )
    }

    func testPlayPlaceholderIsOnlyForAnUnresolvedOwnedContainer() {
        let show = MediaItem(id: "show", title: "Show", kind: .series)
        XCTAssertTrue(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: false, childrenLoaded: false, seasonLoadState: nil
        ))
        XCTAssertTrue(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: false, childrenLoaded: true, seasonLoadState: .notLoaded
        ))
        XCTAssertFalse(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: true, childrenLoaded: false, seasonLoadState: .notLoaded
        ))
        for state in [SeasonLoadState?.none, .some(.loaded([])), .some(.failed)] {
            XCTAssertFalse(DetailPlaybackSelection.showsPlayPlaceholder(
                for: show, hasPlayTarget: false, childrenLoaded: true, seasonLoadState: state
            ))
        }

        var external = show
        external.locallyValidatedPlayableSource = false
        XCTAssertFalse(DetailPlaybackSelection.showsPlayPlaceholder(
            for: external, hasPlayTarget: false, childrenLoaded: false, seasonLoadState: nil
        ))
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        XCTAssertFalse(DetailPlaybackSelection.showsPlayPlaceholder(
            for: movie, hasPlayTarget: true, childrenLoaded: false, seasonLoadState: nil
        ))
    }

    func testPlayPlaceholderFollowsSeriesPlayResolution() {
        let show = MediaItem(id: "show", title: "Show", kind: .series)
        let episode = MediaItem(id: "e1", title: "Pilot", kind: .episode, seriesID: "show")

        XCTAssertTrue(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: false, childrenLoaded: false, seriesResolution: .pending
        ))
        XCTAssertTrue(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: false, childrenLoaded: true, seriesResolution: .pending
        ))
        XCTAssertFalse(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: true, childrenLoaded: true, seriesResolution: .resolved(episode)
        ))
        XCTAssertFalse(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: false, childrenLoaded: true, seriesResolution: .empty
        ))
        XCTAssertFalse(DetailPlaybackSelection.showsPlayPlaceholder(
            for: show, hasPlayTarget: false, childrenLoaded: true, seriesResolution: .failed(seasonID: "s1")
        ))
    }

    func testEpisodeMetadataEnrichmentKeepsTheContinueWatchingProgress() {
        let resume = MediaItem(
            id: "episode", title: "Episode", kind: .episode,
            runtime: 3_000, resumePosition: 867, playedPercentage: 0.289,
            sourceAccountID: "plex"
        )
        var loaded = resume
        loaded.resumePosition = nil
        loaded.playedPercentage = nil
        loaded.overview = "Full episode overview"
        let enriched = DetailPlaybackSelection.applyingResumeItem(resume, to: loaded)
        XCTAssertEqual(enriched.overview, "Full episode overview")
        XCTAssertEqual(enriched.resumePosition, 867)
        XCTAssertEqual(enriched.resumeProgressFraction, 0.289)
    }

    func testContinueWatchingLookupIsScopedToTheSelectedSourceAndTitle() {
        let show = MediaItem(id: "show", title: "Show", kind: .series, sourceAccountID: "plex")
        let episode = MediaItem(
            id: "episode", title: "Episode", kind: .episode,
            seriesID: show.id, sourceAccountID: "plex"
        )
        var otherAccount = episode
        otherAccount.sourceAccountID = "other"
        var otherSeries = episode
        otherSeries.seriesID = "other-show"
        var external = episode
        external.locallyValidatedPlayableSource = false
        XCTAssertNil(DetailPlaybackSelection.resumeItem(for: show, in: [otherAccount, otherSeries, external]))
        XCTAssertEqual(DetailPlaybackSelection.resumeItem(for: show, in: [episode])?.id, episode.id)
    }

    func testAnEpisodeIgnoresAStoredFileIDAndUsesTheRememberedKind() {
        var hevc = MediaVersion(id: "ep3-hevc", height: 1080)
        hevc.videoCodec = "hevc"
        var av1 = MediaVersion(id: "ep3-av1", height: 1080)
        av1.videoCodec = "av1"

        let store = VersionPreferenceStore(
            defaults: UserDefaults(suiteName: "plozz.tests.episode-id-\(UUID().uuidString)")!
        )
        store.setPreferredVersionID("ep3-hevc", forTitle: "series-1")
        store.setPreferredVersionDescriptor(
            MediaVersionDescriptor(version: av1),
            forTitle: "series-1"
        )

        var episode = MediaItem(id: "ep3", title: "Episode 3", kind: .episode)
        episode.seriesID = "series-1"

        XCTAssertEqual(
            DetailPlaybackSelection.preferredVersionID(
                for: episode,
                versions: [hevc, av1],
                versionOverride: nil,
                preferences: store,
                capabilities: .detected()
            ),
            "ep3-av1"
        )
    }

    func testAMovieStillHonoursItsExactFile() {
        var small = MediaVersion(id: "movie-1080", height: 1080)
        small.videoCodec = "h264"
        var large = MediaVersion(id: "movie-2160", height: 2160)
        large.videoCodec = "hevc"

        let store = VersionPreferenceStore(
            defaults: UserDefaults(suiteName: "plozz.tests.movie-id-\(UUID().uuidString)")!
        )
        store.setPreferredVersionID("movie-1080", forTitle: "movie-1")

        let movie = MediaItem(id: "movie-1", title: "A Film", kind: .movie)

        XCTAssertEqual(
            DetailPlaybackSelection.preferredVersionID(
                for: movie,
                versions: [small, large],
                versionOverride: nil,
                preferences: store,
                capabilities: .detected()
            ),
            "movie-1080"
        )
    }
}
