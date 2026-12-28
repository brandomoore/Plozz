import AppRuntime
import CoreModels
import Foundation
import XCTest

@MainActor
final class CinemaPreviewDiscoveryTests: XCTestCase {
    private let feature = MediaItem(
        id: "main", title: "Feature", kind: .movie, providerIDs: ["Tmdb": "90"],
        sourceAccountID: "primary", libraryID: "movies"
    )
    private let enabled = CinemaPreviewSettings(isEnabled: true, source: .server, trailerCount: 2)
    private let managed = CinemaPreviewSettings(isEnabled: true, source: .plozz)

    private func discovery(
        _ settings: CinemaPreviewSettings, _ accounts: [ResolvedAccount], kids: Bool = false,
        hidden: Set<String> = [], isCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> CinemaPreviewDiscovery {
        CinemaPreviewDiscovery(
            settings: settings, accounts: accounts, profileID: UUID().uuidString,
            isKids: kids, disabledLibraryKeys: hidden, isCurrent: isCurrent
        )
    }

    private func clip(_ id: String) -> MediaItem {
        MediaItem(id: id, title: id, kind: .video)
    }

    private func trailer(_ id: String, for movie: MediaItem? = nil) -> CinemaPreview {
        CinemaPreview(clip: clip(id), advertised: movie, isTrailer: true)
    }

    func testServerOnlyPlaysTheOriginServersMovieQueueWithoutLibraryFallback() async throws {
        let settings = CinemaPreviewSettings(source: .server)
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, sourceAccountID: "primary")
        let secondary = PreviewProvider(.plex, id: "other", native: [trailer("other-server")])
        for kind in [ProviderKind.plex, .emby, .jellyfin, .silo, .mediaShare] {
            let provider = PreviewProvider(kind, native: [trailer("promo"), .init(clip: clip("intro"))])
            let service = discovery(settings, [provider.resolved, secondary.resolved])
            let movieQueue = try await service.previews(for: feature, startPosition: 0)
            let expected = kind == .plex ? ["intro"] : kind.usesMediaBrowserAPI ? ["promo", "intro"] : []
            XCTAssertEqual(movieQueue.map(\.clip.id), expected, "\(kind)")
            let episodeQueue = try await service.previews(for: episode, startPosition: 0)
            XCTAssertTrue(episodeQueue.isEmpty)
            let reads = await provider.requests
            XCTAssertEqual(reads, expected.isEmpty ? [] : ["native:0"])

            let empty = PreviewProvider(kind)
            let noQueue = try await discovery(settings, [empty.resolved, secondary.resolved])
                .previews(for: feature, startPosition: 0)
            XCTAssertTrue(noQueue.isEmpty)
            let emptyReads = await empty.requests
            XCTAssertEqual(emptyReads, reads)
        }
        let otherReads = await secondary.requests
        XCTAssertTrue(otherReads.isEmpty)
    }

    func testDefaultRanksUpcomingPromotionsBeforeLimitingAndKeepsPreRoll() async throws {
        var future = MediaItem(id: "new", title: "New", kind: .movie, providerIDs: ["Tmdb": "123"],
                               locallyValidatedPlayableSource: false)
        future.releaseDate = .distantFuture
        let provider = PreviewProvider(.plex, native: [
            trailer("unknown"), trailer("upcoming", for: future), .init(clip: clip("intro"))
        ])
        let result = try await discovery(PlaybackSettings.default.cinemaPreviews, [provider.resolved])
            .previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["upcoming", "intro"])
    }

    func testDedicatedFolderRequiresOptInAndKeepsClipOwnershipWithoutInventingMovieActions() async throws {
        let origin = PreviewProvider(.plex)
        for kind in [ProviderKind.mediaShare, .jellyfin, .emby] {
            let folder = PreviewProvider(kind, id: "nas", latest: [
                clip("wrong").taggingSource("other"), clip("private").taggingLibrary("private"),
                MediaItem(id: "long", title: "Long", kind: .video, runtime: 7200),
                MediaItem(id: "movie", title: "Movie", kind: .movie), clip("teaser")
            ], libraryIDs: ["folder"])
            let accounts = [origin.resolved, folder.resolved]
            var settings = PlaybackSettings.default.cinemaPreviews
            let empty = try await discovery(settings, accounts).previews(for: feature, startPosition: 0)
            XCTAssertTrue(empty.isEmpty)
            settings.trailerFolder = .init(libraryKey: "nas:folder")
            let hidden = try await discovery(settings, accounts, hidden: ["nas:folder"]).previews(for: feature, startPosition: 0)
            XCTAssertTrue(hidden.isEmpty)
            let result = try await discovery(settings, accounts).previews(for: feature, startPosition: 0)
            XCTAssertEqual(result.map(\.clip.id), ["teaser"])
            XCTAssertEqual(result.first?.clip.sourceAccountID, "nas")
            XCTAssertEqual(result.first?.clip.libraryID, "folder")
            XCTAssertNil(result.first?.advertised)
        }
    }

    func testFolderRevalidatesAncestryAndOnlyRecursesWhenSelected() async throws {
        let origin = PreviewProvider(.plex)
        let folder = PreviewProvider(.mediaShare, id: "nas", libraryIDs: ["folder"], directories: [
            "folder": [.init(id: "media", title: "Media", kind: .folder), clip("unrelated")],
            "media": [.init(id: "trailers", title: "Trailers", kind: .folder)],
            "trailers": [clip("first"), .init(id: "soon", title: "Soon", kind: .folder),
                         MediaItem(id: "private", title: "Private", kind: .folder, libraryID: "other")],
            "soon": [.init(id: "media", title: "Loop", kind: .folder), clip("second")],
            "private": [clip("wrong")]
        ])
        let path = [CinemaTrailerFolder.Child(id: "media", title: "Media"), .init(id: "trailers", title: "Trailers")]
        var settings = CinemaPreviewSettings(source: .plozz, trailerCount: 5,
                                             trailerFolder: .init(libraryKey: "nas:folder", path: path))
        let accounts = [origin.resolved, folder.resolved]
        let direct = try await discovery(settings, accounts).previews(for: feature, startPosition: 0)
        XCTAssertEqual(direct.map(\.clip.id), ["first"])
        settings.trailerFolder?.includeSubfolders = true
        let nested = try await discovery(settings, accounts).previews(for: feature, startPosition: 0)
        XCTAssertEqual(nested.map(\.clip.id), ["first", "second"])
        settings.trailerFolder?.path.removeFirst()
        let stale = try await discovery(settings, accounts).previews(for: feature, startPosition: 0)
        XCTAssertTrue(stale.isEmpty)
        let reads = await folder.requests.filter { $0.hasPrefix("folder:") }
        XCTAssertEqual(reads, ["folder:folder", "folder:media", "folder:trailers",
                               "folder:folder", "folder:media", "folder:trailers", "folder:soon", "folder:folder"])
    }

    func testSavedPlaybackScopeAndCountSelectTheRightQueueForEachProvider() async throws {
        let suite = "CinemaQueueMatrix.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackSettingsStore(defaults: defaults, namespace: "viewer")
        let model = PlaybackSettingsModel(store: store)
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, sourceAccountID: "primary")
        let starts: [(CinemaPreviewSettings.PlayBefore, MediaItem, Bool)] = [
            (.movies, feature, true), (.movies, episode, false),
            (.episodes, feature, false), (.episodes, episode, true),
            (.both, feature, true), (.both, episode, true)
        ]
        let movies = (1...6).map { MediaItem(id: "m\($0)", title: "Movie \($0)", kind: .movie, libraryID: "movies") }
        let clips = Dictionary(uniqueKeysWithValues: movies.map { ($0.id, [clip("pick-\($0.id)")]) })
        let native = movies.map { trailer("native-\($0.id)", for: $0) }
        for kind in [ProviderKind.plex, .jellyfin, .emby, .silo, .mediaShare] {
            let provider = PreviewProvider(kind, native: native, latest: movies, clips: clips)
            for source in CinemaPreviewSettings.Source.allCases {
                for (scope, item, included) in starts {
                    let hasNative = kind == .jellyfin || kind == .emby || (kind == .plex && item.kind == .movie)
                    let usesNative = (source == .server || source == .automatic) && hasNative
                    let eligible = included && source != .discover && (source != .server || hasNative)
                    for count in (source == .server ? 0 : 1)...5 {
                        model.settings.cinemaPreviews = .init(
                            isEnabled: true, source: source, playBefore: scope, trailerCount: count,
                            libraries: .init(order: ["primary:movies"])
                        )
                        let service = discovery(store.load().cinemaPreviews, [provider.resolved])
                        let queue = try await service.previews(for: item, startPosition: 0)
                        let limit = source == .server && kind != .plex ? movies.count : count
                        let prefix = usesNative ? "native-" : "pick-"
                        let expected = eligible ? movies.prefix(limit).map { prefix + $0.id } : []
                        XCTAssertEqual(queue.map(\.clip.id), expected, "\(kind) \(source) \(scope) \(item.kind) \(count)")
                    }
                }
            }
        }
    }

    func testWatchedMovieAndTrailerFiltersAreIndependentAcrossNativeAndLibrarySources() async throws {
        let movies = [
            MediaItem(id: "seen", title: "Seen", kind: .movie, hasBeenPlayed: true, libraryID: "movies"),
            MediaItem(id: "new", title: "New", kind: .movie, libraryID: "movies"),
            MediaItem(id: "fresh", title: "Fresh", kind: .movie, libraryID: "movies")
        ]
        let clips = [
            clip("unseen"), MediaItem(id: "seen-clip", title: "Old", kind: .video, isPlayed: true), clip("fresh-clip")
        ]
        let pairs = zip(movies, clips)
        let native = pairs.map { CinemaPreview(clip: $1, advertised: $0, isTrailer: true) }
        let extras = Dictionary(uniqueKeysWithValues: pairs.map { ($0.id, [$1]) })
        for kind in [ProviderKind.plex, .jellyfin, .emby, .silo, .mediaShare] {
            let provider = PreviewProvider(kind, native: native, latest: movies, clips: extras)
            for source in CinemaPreviewSettings.Source.allCases {
                if source == .server && (kind == .silo || kind == .mediaShare) { continue }
                for (hideMovies, hideTrailers, expected) in [
                    (true, true, ["fresh-clip"]), (true, false, ["seen-clip", "fresh-clip"]),
                    (false, true, ["unseen", "fresh-clip"]), (false, false, ["unseen", "seen-clip", "fresh-clip"])
                ] {
                    let settings = CinemaPreviewSettings(
                        isEnabled: true, source: source, trailerCount: 3,
                        hideWatchedMovies: hideMovies, hideWatchedTrailers: hideTrailers,
                        libraries: .init(order: ["primary:movies"])
                    )
                    let result = try await discovery(settings, [provider.resolved]).previews(for: feature, startPosition: 0)
                    XCTAssertEqual(result.map(\.clip.id), source == .discover ? [] : expected,
                                   "\(kind) \(source) \(hideMovies) \(hideTrailers)")
                }
            }
        }
    }

    func testDiscoverUsesVerifiedPlexCopyAndExcludesOwnedMoviesAcrossServers() async throws {
        let copy = MediaItem(id: "42", title: "Feature", kind: .movie, providerIDs: ["Tmdb": "90"])
        let owned = MediaItem(id: "owned", title: "Owned", kind: .movie, providerIDs: ["Tmdb": "91"], libraryID: "movies")
        let missing = MediaItem(id: "new", title: "New", kind: .movie, providerIDs: ["Tmdb": "92"],
                                locallyValidatedPlayableSource: false)
        for kind in [ProviderKind.jellyfin, .emby, .silo, .mediaShare] {
            let origin = PreviewProvider(kind, latest: [owned], clips: ["owned": [clip("local")]], matches: [owned])
            let plex = PreviewProvider(.plex, id: "other", native: [
                trailer("unknown"), trailer("already", for: owned.removingDiscoveryOwnership()),
                trailer("promo", for: missing)
            ], matches: [copy])
            let accounts = [origin.resolved, plex.resolved]
            let service = discovery(.init(source: .discover), accounts)
            let result = try await service.previews(for: feature, startPosition: 0)
            XCTAssertEqual(result.map(\.clip.id), ["promo"])
            XCTAssertEqual(result.first?.clip.sourceAccountID, "other")
            XCTAssertEqual(result.first?.advertised?.requestTMDbID, 92)
            XCTAssertNil(result.first?.advertised?.sourceAccountID)
            let mixed = try await discovery(.init(source: .mixed), accounts).previews(for: feature, startPosition: 0)
            XCTAssertEqual(mixed.map(\.clip.id), ["promo", "local"], "\(kind)")
            let wrong = PreviewProvider(.plex, id: "other", native: [trailer("wrong", for: missing)], matches: [owned])
            let blocked = try await discovery(.init(source: .discover), [origin.resolved, wrong.resolved])
                .previews(for: feature, startPosition: 0)
            XCTAssertTrue(blocked.isEmpty)
        }
    }

    func testDiscoverChecksLaterAccountsAndUsesStablePromotionHistory() async throws {
        let movie = MediaItem(id: "owned", title: "Owned", kind: .movie, providerIDs: ["Tmdb": "91"])
        let preview = CinemaPreview(clip: clip("temporary"), advertised: movie.removingDiscoveryOwnership(),
                                    isTrailer: true, promotionalAssetID: "iva:123")
        let origin = PreviewProvider(.plex, native: [preview])
        let accounts = [origin.resolved] + (1...3).map { PreviewProvider(.jellyfin, id: "peer-\($0)").resolved }
        let fifth = PreviewProvider(.emby, id: "last", matches: [movie])
        let excluded = try await discovery(.init(source: .discover), accounts + [fifth.resolved])
            .previews(for: feature, startPosition: 0)
        XCTAssertTrue(excluded.isEmpty)
        let service = discovery(.init(source: .discover), accounts + [PreviewProvider(.emby, id: "empty").resolved])
        let queue = try await service.previews(for: feature, startPosition: 0)
        var completed = try XCTUnwrap(queue.first)
        completed.clip = clip("previous-key").taggingSource("primary")
        service.markWatched(completed)
        let repeatQueue = try await service.previews(for: feature, startPosition: 0)
        XCTAssertTrue(repeatQueue.isEmpty)
    }

    func testOnlyFreshAuthorizedFeatureStartsReadProviders() async throws {
        let server = PreviewProvider(.plex)
        let offline = PreviewProvider(.jellyfin, offline: true)
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, sourceAccountID: "primary")
        var external = feature
        external.externalPlayerOverride = .infuse
        var metadata = feature
        metadata.locallyValidatedPlayableSource = false
        var extra = feature
        extra.isExtra = true
        var personal = feature
        personal.isPersonalVideo = true
        let skipped = [
            discovery(.init(isEnabled: false), [server.resolved]),
            discovery(managed, [server.resolved], kids: true),
            discovery(enabled, [server.resolved], hidden: ["primary:movies"]),
            discovery(managed, [offline.resolved]),
            discovery(.init(isEnabled: true, playBefore: .episodes), [server.resolved])
        ]
        for service in skipped {
            let result = try await service.previews(for: feature, startPosition: 0)
            XCTAssertTrue(result.isEmpty)
        }
        for settings in [enabled, managed] {
            let service = discovery(settings, [server.resolved])
            for item in [episode, extra, personal, metadata, external, feature.taggingSource("inactive"),
                         feature.markingAsTrailer(), clip("live").taggingSource("primary")] {
                let result = try await service.previews(for: item, startPosition: 0)
                XCTAssertTrue(result.isEmpty)
            }
            let resumed = try await service.previews(for: feature, startPosition: 0.5)
            XCTAssertTrue(resumed.isEmpty)
        }
        let plex = discovery(.init(isEnabled: true, source: .server, playBefore: .both), [server.resolved])
        let unsupported = try await plex.previews(for: episode, startPosition: 0)
        XCTAssertTrue(unsupported.isEmpty)
        let serverReads = await server.requests
        let offlineReads = await offline.requests
        XCTAssertTrue(serverReads.isEmpty)
        XCTAssertTrue(offlineReads.isEmpty)
    }

    func testAutomaticKeepsThePlayingServersPreRollEvenWhenItsLibraryIsExcludedFromPicks() async throws {
        let origin = PreviewProvider(.emby, native: [.init(clip: clip("welcome"))])
        let other = PreviewProvider(.plex, id: "other", native: [trailer("other-server")])
        let settings = CinemaPreviewSettings(
            source: .automatic, libraries: .init(order: ["other:movies"], hidden: ["primary:movies"])
        )
        let result = try await discovery(settings, [origin.resolved, other.resolved]).previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["welcome"])
        let reads = await other.requests
        XCTAssertTrue(reads.isEmpty)
    }

    func testAutomaticFallsBackInLibraryOrderAcrossAccountsAndNeverProbesExcludedMovies() async throws {
        func movie(_ id: String, _ library: String) -> MediaItem {
            .init(id: id, title: id, kind: .movie, libraryID: library)
        }
        for kind in [ProviderKind.jellyfin, .mediaShare] {
            let origin = PreviewProvider(kind, latest: [movie("first", "movies")], clips: ["first": [clip("a")]])
            let other = PreviewProvider(
                .plex, id: "other", native: [trailer("wrong-queue")],
                latest: [movie("second", "movies"), movie("third", "archive"), movie("fourth", "private")],
                clips: ["second": [clip("b")], "third": [clip("c")], "fourth": [clip("d")]],
                libraryIDs: ["movies", "archive", "private"]
            )
            let accounts = [origin.resolved, other.resolved]
            var settings = CinemaPreviewSettings(
                source: .automatic, libraries: .init(
                    order: ["other:archive", "primary:movies", "other:movies"], hidden: ["other:movies"]
                )
            )
            let service = discovery(settings, accounts, hidden: ["other:private"])
            let result = try await service.previews(for: feature, startPosition: 0)
            XCTAssertEqual(result.map(\.clip.id), ["c", "a"])
            let reads = await other.requests
            XCTAssertEqual(reads, ["copies:private", "library:archive", "trailers:third"])
            let primaryReads = await origin.requests
            XCTAssertEqual(primaryReads.contains("native:2"), kind == .jellyfin)

            settings.source = .server
            let native = try await discovery(settings, accounts).previews(for: feature, startPosition: 0)
            XCTAssertTrue(native.isEmpty)
            settings.source = .plozz
            settings.libraries.order = ["primary:movies", "other:archive"]
            let reordered = try await discovery(settings, accounts, hidden: ["other:private"])
                .previews(for: feature, startPosition: 0)
            XCTAssertEqual(reordered.map(\.clip.id), ["a", "c"])
        }
    }

    func testOnlyAutomaticReplacesMissingOrFullyFilteredNativeQueues() async throws {
        let seen = MediaItem(id: "seen", title: "Seen", kind: .movie, isPlayed: true)
        let fresh = MediaItem(id: "fresh", title: "Fresh", kind: .movie, libraryID: "movies")
        let other = PreviewProvider(.silo, id: "other", latest: [fresh], clips: ["fresh": [clip("pick")]])
        for kind in [ProviderKind.plex, .jellyfin, .emby] {
            for origin in [
                PreviewProvider(kind, nativeError: .notFound),
                PreviewProvider(kind, native: [trailer("filtered", for: seen)])
            ] {
                let accounts = [origin.resolved, other.resolved]
                let settings = CinemaPreviewSettings(source: .automatic, libraries: .init(order: ["other:movies"]))
                let picks = try await discovery(settings, accounts).previews(for: feature, startPosition: 0)
                XCTAssertEqual(picks.map(\.clip.id), ["pick"])
                let server = discovery(enabled, accounts)
                do {
                    let native = try await server.previews(for: feature, startPosition: 0)
                    XCTAssertTrue(native.isEmpty)
                } catch AppError.notFound {}
            }
        }
    }

    func testAutomaticDoesNotFallBackAfterAccessDenial() async throws {
        let origin = PreviewProvider(.emby, nativeError: .unauthorized)
        let service = discovery(.init(source: .automatic), [origin.resolved])
        do {
            _ = try await service.previews(for: feature, startPosition: 0)
            XCTFail("Expected the server authorization error")
        } catch AppError.unauthorized {}
        let reads = await origin.requests
        XCTAssertEqual(reads, ["native:2"])
    }

    func testPlexKeepsOrderedBumpersOutsideTrailerCountAndRejectsUntrustedClips() async throws {
        let first = MediaItem(id: "first", title: "First", kind: .movie, providerIDs: ["Tmdb": "42"])
        var other = first
        other.id = "other"
        let intro = CinemaPreview(clip: clip("intro"))
        var outro = clip("outro")
        outro.isPersonalVideo = true
        let server = PreviewProvider(.plex, native: [
            intro, trailer("self", for: feature), trailer("main"),
            .init(clip: .youTubeTrailer(videoID: "abcdefghijk", title: "External"), isTrailer: true),
            .init(clip: clip("foreign").taggingSource("inactive"), isTrailer: true),
            trailer("first-clip", for: first), trailer("duplicate-movie", for: other),
            trailer("first-clip"), trailer("second-clip"), trailer("over-limit"), intro, .init(clip: outro)
        ])
        let service = discovery(enabled, [server.resolved])
        let result = try await service.previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["intro", "first-clip", "second-clip", "outro"])
        XCTAssertEqual(result.map(\.isTrailer), [false, true, true, false])
        XCTAssertTrue(result.allSatisfy { $0.clip.sourceAccountID == "primary" && $0.clip.isExtra })
        XCTAssertEqual(result.first(where: \.isTrailer)?.advertised?.sourceAccountID, "primary")
        let onlyIntros = discovery(.init(isEnabled: true, source: .server, trailerCount: 0), [server.resolved])
        let filtered = try await onlyIntros.previews(for: feature, startPosition: 0)
        XCTAssertEqual(filtered.map(\.clip.id), ["intro", "outro"])
        let requests = await server.requests
        XCTAssertEqual(requests, ["native:2", "native:0"])
    }

    func testMediaBrowserEpisodeQueuesUseNativeCountAndRespectLibraryBoundaries() async throws {
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, sourceAccountID: "primary", libraryID: "tv")
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie, libraryID: "movies")
        for kind in [ProviderKind.jellyfin, .emby] {
            let server = PreviewProvider(kind, native: [
                trailer("hidden", for: movie.taggingLibrary("hidden")), trailer("ambiguous"),
                trailer("allowed", for: movie), .init(clip: clip("bumper")),
                .init(clip: clip("other").taggingLibrary("movies"), isTrailer: true)
            ])
            let service = discovery(.init(isEnabled: true, source: .server, playBefore: .episodes, trailerCount: 0),
                                    [server.resolved], hidden: ["primary:hidden"])
            let result = try await service.previews(for: episode, startPosition: 0)
            XCTAssertEqual(result.map(\.clip.id), ["allowed", "bumper", "other"])
            XCTAssertEqual(result.map(\.clip.libraryID), ["movies", "tv", "movies"])
        }
    }

    func testVirtualParentSuppliesIdentityButNotOwnershipOrAHiddenLibraryGrant() async throws {
        let missing = MediaItem(
            id: "81", title: "Advertised", kind: .movie, providerIDs: ["Tmdb": "42"],
            locallyValidatedPlayableSource: false, libraryID: "movies"
        )
        let server = PreviewProvider(.emby, native: [
            trailer("visible", for: missing), trailer("restricted", for: missing.taggingLibrary("hidden"))
        ])
        let service = discovery(enabled, [server.resolved], hidden: ["primary:hidden"])
        let result = try await service.previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["visible"])
        XCTAssertEqual(result.first?.clip.libraryID, "movies")
        let subject = try XCTUnwrap(result.first?.advertised)
        XCTAssertEqual(subject.requestTMDbID, 42)
        XCTAssertNil(subject.sourceAccountID)
        XCTAssertEqual(subject.heroCTA(seerConnected: true), .request)
    }

    func testManagedInterleavesLocalCopiesAndIgnoresDisabledAndNonPlayableCandidates() async throws {
        let current = MediaItem(id: "alias", title: "Different language", kind: .movie, providerIDs: ["TMDb": "90"])
        let movie = MediaItem(id: "saved", title: "Saved", kind: .movie, libraryID: "movies", isFavorite: true)
        let other = MediaItem(id: "recent", title: "Recent", kind: .movie, libraryID: "movies")
        let primary = PreviewProvider(.plex, latest: [current, other, movie], clips: [
            "saved": [clip("local")], "recent": [clip("recent-clip")]
        ])
        let share = PreviewProvider(.mediaShare, id: "share", latest: [
            movie.taggingLibrary("hidden"), feature.taggingSource("inactive"), other
        ], clips: [
            "recent": [.youTubeTrailer(videoID: "abcdefghijk", title: "External"), clip("local")]
        ])
        let unavailable = PreviewProvider(.emby, id: "offline", unavailable: true)
        let service = discovery(managed, [primary.resolved, share.resolved, unavailable.resolved], hidden: ["share:hidden"])
        let result = try await service.previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["local", "local"], "Clip IDs are local to their server.")
        XCTAssertEqual(result.map(\.clip.sourceAccountID), ["primary", "share"])
        XCTAssertEqual(result.map { $0.advertised?.id }, ["saved", "recent"])
        XCTAssertTrue(result.allSatisfy { $0.clip.isTrailer && $0.isTrailer && $0.clip.libraryID == "movies" })
        let primaryReads = await primary.requests
        let shareReads = await share.requests
        XCTAssertTrue(primaryReads.contains("trailers:saved"))
        XCTAssertFalse(primaryReads.contains("trailers:alias"))
        XCTAssertEqual(shareReads, ["latest", "trailers:recent"])
    }

    func testSiloQueriesMoviesInVideoLibrariesAndOnlyUsesLocalTrailers() async throws {
        let external = MediaItem.youTubeTrailer(videoID: "abcdefghijk", title: "Online")
        let server = PreviewProvider(.silo, latest: [
            MediaItem(id: "remote", title: "Online only", kind: .movie, libraryID: "movies"),
            MediaItem(id: "local", title: "Local", kind: .movie, libraryID: "movies")
        ], clips: ["remote": [external], "local": [external, clip("extra")]])
        let result = try await discovery(managed, [server.resolved]).previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["extra"])
        XCTAssertEqual(result.first?.advertised?.id, "local")
        XCTAssertEqual(result.first?.clip.libraryID, "movies")
    }

    func testManagedEpisodeFillsFromRecommendationsWithoutRepeatingWatchedMoviesOrClips() async throws {
        let episode = MediaItem(id: "tv", title: "Episode", kind: .episode, sourceAccountID: "primary", libraryID: "tv")
        let watched = MediaItem(id: "watched", title: "Film", kind: .movie, hasBeenPlayed: true)
        let missing = MediaItem(id: "missing", title: "No trailer", kind: .movie)
        let suggested = MediaItem(id: "suggested", title: "Winter", kind: .movie, productionYear: 2025)
        let duplicate = MediaItem(id: "duplicate", title: "WINTER", kind: .movie, productionYear: 2025)
        let watchedClip = MediaItem(id: "old", title: "Old trailer", kind: .video, isPlayed: true)
        let provider = PreviewProvider(.emby, latest: [watched, missing], recommendations: [missing, suggested, duplicate], clips: [
            "watched": [clip("already-seen-film")], "suggested": [watchedClip, clip("new")], "duplicate": [clip("other")]
        ])
        let settings = CinemaPreviewSettings(isEnabled: true, source: .plozz, playBefore: .both)
        let result = try await discovery(settings, [provider.resolved]).previews(for: episode, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["new"])
        let requests = await provider.requests
        XCTAssertTrue(requests.contains("hubs:movies"))
        XCTAssertFalse(requests.contains("trailers:watched"))
        XCTAssertEqual(requests.filter { $0 == "trailers:missing" }.count, 1)

        var replay = settings
        replay.hideWatchedMovies = false
        replay.hideWatchedTrailers = false
        let repeated = try await discovery(replay, [provider.resolved]).previews(for: episode, startPosition: 0)
        XCTAssertEqual(repeated.map(\.clip.id), ["already-seen-film", "old"])
    }

    func testDeniedServerStopsFurtherProbesAndDiscardsItsConcurrentResults() async throws {
        let movies = (0..<5).map { MediaItem(id: "movie-\($0)", title: "Film \($0)", kind: .movie) }
        let denied = PreviewProvider(.jellyfin, latest: movies, clips: ["movie-0": [clip("blocked")]],
                                     denyTrailersFor: "movie-1")
        let healthy = PreviewProvider(.mediaShare, id: "share", latest: [movies[0]], clips: ["movie-0": [clip("available")]])
        let result = try await discovery(managed, [denied.resolved, healthy.resolved]).previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["available"])
        let reads = await denied.requests
        XCTAssertEqual(Set(reads), ["latest", "trailers:movie-0", "trailers:movie-1"])
    }

    func testWatchedFilterUsesOnlyFreshConsistentCrossServerEvidence() async throws {
        let advertised = MediaItem(id: "42", title: "Same", kind: .movie, providerIDs: ["Tmdb": "30", "Imdb": "tt123"])
        let other = MediaItem(id: "43", title: "Same", kind: .movie, providerIDs: ["Tmdb": "31", "Imdb": "tt234"])
        let origin = PreviewProvider(.emby, native: [trailer("a", for: advertised), trailer("b", for: other)])
        let peer = PreviewProvider(.jellyfin, id: "peer", matches: [
            MediaItem(id: "remote", title: "Localized", kind: .movie, resumePosition: 5, hasBeenPlayed: true,
                      providerIDs: ["TMDb": "30"], libraryID: "movies"),
            MediaItem(id: "43", title: "Same", kind: .movie, isPlayed: true,
                      providerIDs: ["Tmdb": "31", "IMDb": "tt999"], libraryID: "movies"),
            MediaItem(id: "hidden", title: "Same", kind: .movie, isPlayed: true,
                      providerIDs: ["Tmdb": "31"], libraryID: "hidden")
        ])
        let accounts = [origin.resolved, peer.resolved]
        let filtered = discovery(enabled, accounts, hidden: ["peer:hidden"])
        let result = try await filtered.previews(for: feature, startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["b"])
        let unfiltered = discovery(.init(isEnabled: true, hideWatchedMovies: false), accounts)
        let both = try await unfiltered.previews(for: feature, startPosition: 0)
        XCTAssertEqual(both.map(\.clip.id), ["a", "b"])
        let lookups = await peer.requests
        XCTAssertEqual(lookups, ["copies:hidden"])
    }

    func testManagedTrailersCanAdvertiseTheSameMovieAgainWhenANewClipArrives() async throws {
        let suite = "CinemaPreviewDiscoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let movie = MediaItem(id: "upcoming", title: "Upcoming", kind: .movie)
        func service(_ clips: [MediaItem]) -> CinemaPreviewDiscovery {
            let provider = PreviewProvider(.plex, latest: [movie], clips: [movie.id: clips])
            return CinemaPreviewDiscovery(
                settings: managed, accounts: [provider.resolved], profileID: "parent",
                isKids: false, disabledLibraryKeys: [], defaults: defaults
            )
        }
        let teaser = MediaItem(id: "teaser", title: "Preview", kind: .video, runtime: 20)
        let full = MediaItem(id: "full", title: "Preview", kind: .video, runtime: 120)
        let launch = service([teaser])
        let first = try await launch.previews(for: feature, startPosition: 0)
        launch.markWatched(try XCTUnwrap(first.first))

        let later = service([teaser, full])
        let next = try await later.previews(for: feature, startPosition: 0)
        XCTAssertEqual(next.map(\.clip.id), ["full"])
        let preview = try XCTUnwrap(next.first)
        XCTAssertEqual(preview.advertised?.id, movie.id)
        XCTAssertEqual(preview.advertised?.hasBeenPlayed, false)
        later.markWatched(preview)
        let exhausted = try await service([full, teaser]).previews(for: feature, startPosition: 0)
        XCTAssertTrue(exhausted.isEmpty)
    }

    func testTrailerCompletionIsIndependentOfTheMovieProfileAccountAndPlexViewer() async throws {
        let suite = "CinemaPreviewDiscoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let native = [CinemaPreview(clip: clip("intro")), trailer("clip-1", for: movie), trailer("clip-2", for: movie)]
        let origin = PreviewProvider(.plex, native: native)
        func service(
            _ profile: String = "parent", viewer: String = "one", provider: PreviewProvider? = nil, hide: Bool = true
        ) -> CinemaPreviewDiscovery {
            let provider = provider ?? origin
            return CinemaPreviewDiscovery(
                settings: .init(source: .automatic, hideWatchedTrailers: hide),
                accounts: [ResolvedAccount(account: provider.account, provider: provider, plexHomeUserID: viewer)],
                profileID: profile, isKids: false, disabledLibraryKeys: [], defaults: defaults
            )
        }
        let initial = service(hide: false)
        let first = try await initial.previews(for: feature, startPosition: 0)
        XCTAssertEqual(first.map(\.clip.id), ["intro", "clip-1"])
        for preview in first { initial.markWatched(preview) }
        let repeatPlay = try await service().previews(for: feature, startPosition: 0)
        XCTAssertEqual(repeatPlay.map(\.clip.id), ["intro", "clip-2"])
        for other in [service("different"), service(viewer: "two"), service(hide: false)] {
            let result = try await other.previews(for: feature, startPosition: 0)
            XCTAssertEqual(result.map(\.clip.id), ["intro", "clip-1"])
        }
        let secondary = PreviewProvider(.plex, id: "secondary", native: native)
        let result = try await service(provider: secondary).previews(for: feature.taggingSource("secondary"), startPosition: 0)
        XCTAssertEqual(result.map(\.clip.id), ["intro", "clip-1"])
    }

    func testRevokedProfileAfterReadCannotPublishOrMarkHistory() async throws {
        let suite = "CinemaPreviewDiscoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = PreviewScope()
        let preview = trailer("private")
        let server = PreviewProvider(.jellyfin, native: [preview], onNative: { scope.current = false })
        let service = CinemaPreviewDiscovery(
            settings: enabled, accounts: [server.resolved], profileID: "parent",
            isKids: false, disabledLibraryKeys: [], defaults: defaults, isCurrent: { scope.current }
        )
        do {
            _ = try await service.previews(for: feature, startPosition: 0)
            XCTFail("Must discard a response from the outgoing profile")
        } catch is CancellationError {}
        service.markWatched(.init(clip: preview.clip.taggingSource("primary"), isTrailer: true))
        XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty != false)
    }

    func testEmptyCatalogProbeStopsAfterABoundedNumberOfMovies() async throws {
        let movies = (0..<100).map { MediaItem(id: "movie-\($0)", title: "Film \($0)", kind: .movie) }
        let provider = PreviewProvider(.jellyfin, latest: movies)
        let result = try await discovery(managed, [provider.resolved]).previews(for: feature, startPosition: 0)
        XCTAssertTrue(result.isEmpty)
        let probes = await provider.requests.filter { $0.hasPrefix("trailers:") }
        XCTAssertFalse(probes.isEmpty)
        XCTAssertLessThanOrEqual(probes.count, 12)
    }
}

@MainActor
private final class PreviewScope {
    var current = true
}

private actor PreviewProvider: LibraryCatalogCandidateProviding {
    nonisolated let account: Account
    nonisolated let session: UserSession
    nonisolated var kind: ProviderKind { account.server.provider }
    nonisolated var resolved: ResolvedAccount { ResolvedAccount(account: account, provider: self) }
    nonisolated let sharesLibraryInventoryAcrossProfiles: Bool
    private let native: [CinemaPreview]
    private let nativeError: AppError?
    private let libraryIDs: [String]
    private let directories: [String: [MediaItem]]
    private let recent: [MediaItem]
    private let recommendations: [MediaItem]
    private let clips: [String: [MediaItem]]
    private let matches: [MediaItem]
    private let unavailable: Bool
    private let denyTrailersFor: String?
    private let onNative: @MainActor @Sendable () -> Void
    private(set) var requests: [String] = []

    init(
        _ kind: ProviderKind, id: String = "primary", native: [CinemaPreview] = [], latest: [MediaItem] = [],
        recommendations: [MediaItem] = [], clips: [String: [MediaItem]] = [:], matches: [MediaItem] = [],
        offline: Bool = false, unavailable: Bool = false, denyTrailersFor: String? = nil,
        libraryIDs: [String] = ["movies"], nativeError: AppError? = nil,
        directories: [String: [MediaItem]] = [:],
        onNative: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        let server = MediaServer(id: id, name: "Server", baseURL: URL(fileURLWithPath: "/fixture"), provider: kind)
        account = Account(id: id, server: server, userID: "user", userName: "User", deviceID: "device")
        session = account.session(token: "")
        self.native = native
        self.nativeError = nativeError
        self.libraryIDs = libraryIDs
        self.directories = directories
        recent = latest
        self.recommendations = recommendations
        self.clips = clips
        self.matches = matches
        self.unavailable = unavailable
        self.denyTrailersFor = denyTrailersFor
        self.onNative = onNative
        sharesLibraryInventoryAcrossProfiles = !offline
    }

    func cinemaPreviews(for item: MediaItem, trailerCount: Int, requiresLibraryID: Bool) async throws -> [CinemaPreview] {
        requests.append("native:\(trailerCount)")
        await onNative()
        if let nativeError { throw nativeError }
        return native
    }

    func latest(limit: Int) async throws -> [MediaItem] {
        requests.append("latest")
        if unavailable { throw AppError.serverUnreachable }
        return Array(recent.prefix(limit))
    }

    func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] {
        requests.append("hubs:\(libraryID)")
        return [.init(id: "suggested", title: "Suggested", items: Array(recommendations.prefix(limit)))]
    }

    func trailers(for itemID: String) async throws -> [MediaItem] {
        requests.append("trailers:\(itemID)")
        if itemID == denyTrailersFor { throw AppError.unauthorized }
        return clips[itemID] ?? []
    }

    func libraryCandidates(for items: [MediaItem], kind: MediaItemKind, excludingLibraries: [String]) async throws -> [MediaItem] {
        requests.append("copies:" + excludingLibraries.joined(separator: ","))
        return matches
    }

    func libraries() async throws -> [MediaLibrary] {
        libraryIDs.map { .init(id: $0, title: "Movies", kind: $0 == "folder" ? .folder : kind == .silo ? .video : .movie) }
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if kind == .folder, let entries = directories[containerID] {
            requests.append("folder:\(containerID)")
            return MediaPage(items: entries, startIndex: 0, totalCount: entries.count)
        }
        if kind == .folder, containerID == "folder", libraryIDs.contains(containerID) {
            return MediaPage(items: recent, startIndex: 0, totalCount: recent.count)
        }
        guard kind == .movie, libraryIDs.contains(containerID) else { throw AppError.notFound }
        requests.append("library:\(containerID)")
        let items = recent.filter { $0.libraryID == containerID }
        return MediaPage(items: Array(items.prefix(page.limit)), startIndex: 0, totalCount: items.count)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
