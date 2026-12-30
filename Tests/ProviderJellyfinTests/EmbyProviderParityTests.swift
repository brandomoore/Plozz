import CoreModels
import CoreNetworking
import XCTest
@testable import ProviderJellyfin

private actor StubAuthenticatedStreamProber: AuthenticatedHTTPStreamProbing {
    let facts: ProbedStreamFacts?
    private(set) var locators: [AuthenticatedHTTPPlaybackLocator] = []
    private(set) var requirements: [SupplementalStreamProbeRequirements] = []

    init(facts: ProbedStreamFacts?) {
        self.facts = facts
    }

    func probe(locator: AuthenticatedHTTPPlaybackLocator) async -> ProbedStreamFacts? {
        locators.append(locator)
        return facts
    }
    func probe(
        locator: AuthenticatedHTTPPlaybackLocator, requirements: SupplementalStreamProbeRequirements
    ) async -> ProbedStreamFacts? {
        self.requirements.append(requirements)
        return await probe(locator: locator)
    }
}

final class EmbyProviderParityTests: XCTestCase {
    func testSeasonRailRequestsExactEpisodeIdentitiesForTrackerHistory() async throws {
        for kind in [ProviderKind.emby, .jellyfin] {
            let http = StubHTTPClient()
            let path = kind == .emby ? "/Users/u1/Items" : "/Shows/show/Episodes"
            http.stub(pathSuffix: path, json: """
            {"Items":[{"Id":"episode","Type":"Episode","SeriesId":"show","SeasonId":"season",
                       "ParentIndexNumber":1,"IndexNumber":1,"ProviderIds":{"Tvdb":"21"}}]}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: http)
            let episodes = try await provider.episodes(inSeason: "season", ofSeries: "show")
            let query = try XCTUnwrap(http.queryItems(forPathSuffix: path))
            let fields = try XCTUnwrap(query.first { $0.name == "Fields" }?.value)
            XCTAssertTrue(fields.split(separator: ",").contains("ProviderIds"))
            XCTAssertEqual(episodes.first?.providerID(.tvdb), "21")
        }
    }

    func testAccountPhotoReadsFreshBytesAtTheSameEndpointAndDistinguishesRemovalFromRefusal() async throws {
        let path = "/Users/u1/Images/Primary"
        for kind in [ProviderKind.emby, .jellyfin] {
            let http = StubHTTPClient()
            http.stubSequence(pathSuffix: path, jsons: ["first", "replacement"])
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: http)
            for expected in ["first", "replacement"] {
                guard case .bytes(let data) = try await provider.currentProfilePhoto() else {
                    return XCTFail("Expected the server's current image")
                }
                XCTAssertEqual(data, Data(expected.utf8))
            }
            XCTAssertEqual(http.sentPaths, [path, path])
            XCTAssertTrue(http.sentHeaders.allSatisfy { $0["Authorization"] != nil && $0["Cache-Control"] == "no-cache" })
            http.error = .notFound
            let removed = try await provider.currentProfilePhoto()
            XCTAssertNil(removed)
            http.error = .unauthorized
            do {
                _ = try await provider.currentProfilePhoto()
                XCTFail("Authentication failure is not deletion")
            } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        }
    }

    private func makeSession(provider: ProviderKind = .emby) -> UserSession {
        UserSession(
            server: MediaServer(
                id: "emby-server",
                name: "Emby Home",
                baseURL: URL(string: "http://host:8096")!,
                provider: provider
            ),
            userID: "u1",
            userName: "Alice",
            deviceID: "d1",
            accessToken: "TOKEN"
        )
    }

    func testProviderUsesEmbyIdentityWhileSharingMediaBrowserImplementation() {
        let provider = JellyfinProvider(session: makeSession(), http: StubHTTPClient())

        XCTAssertEqual(provider.kind, .emby)
        XCTAssertTrue(provider.kind.usesMediaBrowserAPI)
    }

    func testEmbyDetailReadsTagItemsWithoutFlatTags() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/u1/Items/movie", json: """
        {"Id":"movie","Name":"Dune","Type":"Movie","TagItems":[
          {"Name":"Based on a novel","Id":123},{"Name":"Space opera","Id":456},
          {"Name":"Oscar winner","Id":789}
        ]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: http)
        let movie = try await provider.item(id: "movie")
        XCTAssertEqual(movie.tags, ["Based on a novel", "Space opera", "Oscar winner"])
    }

    func testEmbyDetailKeepsFlatTagsAndAddsDistinctNamedReferences() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/u1/Items/show", json: """
        {"Id":"show","Type":"Series","Tags":["Drama","Requested by Sam"],"TagItems":[
          {"Name":" drama ","Id":"1"},{"Id":2},{"Name":"  "},{"Name":" Miniseries "},{"Name":"Miniseries"}
        ]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: http)
        let show = try await provider.item(id: "show")
        XCTAssertEqual(show.tags, ["Drama", "Requested by Sam", "Miniseries"])
    }

    func testTagPagesScopeNativeFilterAndVerifyExactNamesAcrossBothTagFormats() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/u1/Items", json: """
            {"TotalRecordCount":12,"Items":[
              {"Id":"1","Type":"Movie","Tags":["Space & Time"]},
              {"Id":"2","Type":"Series","TagItems":[{"Name":" space & TIME ","Id":123}]},
              {"Id":"3","Type":"Movie","Tags":["Space & Time travel"],"Genres":["Space & Time"]}
            ]}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: http)
            let page = try await provider.taggedPage("Space & Time", in: "mixed", kind: .mixedLibrary, start: 6, limit: 10)
            XCTAssertEqual(page.items.map(\.id), ["1", "2"])
            XCTAssertEqual(page.nextOffset, 9)
            let query = try XCTUnwrap(http.sentQueryItems.first)
            XCTAssertEqual(query.first { $0.name == "Tags" }?.value, "Space & Time")
            XCTAssertEqual(query.first { $0.name == "Limit" }?.value, "10")
            XCTAssertEqual(query.first { $0.name == "ParentId" }?.value, "mixed")
            XCTAssertEqual(query.first { $0.name == "IncludeItemTypes" }?.value, "Movie,Series")
            XCTAssertTrue(query.first { $0.name == "Fields" }?.value?.split(separator: ",").contains("Tags") == true)
            let literal = try await provider.taggedPage("Space|Time", in: "mixed", kind: .mixedLibrary, start: 0, limit: 10)
            XCTAssertTrue(literal.items.isEmpty)
            XCTAssertFalse(http.sentQueryItems.last?.contains { $0.name == "Tags" } == true)
        }
    }

    func testReportedSeriesStatusIsIndependentOfLocalEpisodeCountsOnBothServers() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/u1/Items", json: """
            {"Items":[
              {"Id":"show","Name":"Show","Type":"Series","Status":"Continuing","ChildCount":2},
              {"Id":"ended","Name":"Ended","Type":"Series","Status":"Ended","ChildCount":0},
              {"Id":"unknown","Name":"Unknown","Type":"Series"},
              {"Id":"episode","Name":"Episode","Type":"Episode","Status":"Ended"}
            ]}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: http)
            let items = try await provider.search(query: "show", limit: 10)
            XCTAssertEqual(items.map(\.seriesStatus), [.returning, .ended, nil, nil])
            XCTAssertTrue(items.allSatisfy { $0.catalogSeasonCount == nil && $0.catalogEpisodeCount == nil })
        }
    }

    func testContinueWatchingUsesTheSeriesArtworkRevisionsForBothJellyfinAndEmby() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/u1/Items/Resume", json: """
            {"Items":[{"Id":"episode","Name":"Episode","Type":"Episode","SeriesId":"show",
              "SeriesName":"The Show","ProviderIds":{"Tmdb":"episode-tmdb"},
              "SeriesPrimaryImageTag":"cover","ParentLogoItemId":"show","ParentLogoImageTag":"revision",
              "ParentBackdropItemId":"show","ParentBackdropImageTags":["wide","alternate"],
              "UserData":{"PlaybackPositionTicks":1200000000,"Played":false}}],"TotalRecordCount":1}
            """)
            http.stub(pathSuffix: "/Shows/NextUp", json: #"{"Items":[],"TotalRecordCount":0}"#)
            http.stubPresentation("show", kind: kind, json: """
            {"Id":"show","Name":"The Show","Type":"Series","ImageTags":{"Logo":"revision","Primary":"cover"},
             "BackdropImageTags":["wide","alternate"]}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: http)
            let items = try await provider.continueWatching(limit: 10, includeSeriesRecency: false)
            let episode = try XCTUnwrap(items.first)
            let detail = try await provider.item(id: "show")
            XCTAssertEqual(episode.logoURL, detail.logoURL)
            XCTAssertEqual(episode.seriesPosterURL, try XCTUnwrap(detail.posterURL))
            XCTAssertEqual(episode.fallbackArtworkURL, try XCTUnwrap(detail.backdropURL))
            XCTAssertTrue(episode.logoURL?.path.hasSuffix("/Items/show/Images/Logo") == true)
            XCTAssertEqual(episode.id, "episode")
            XCTAssertEqual(episode.providerID(.tmdb), "episode-tmdb")
            XCTAssertEqual(episode.resumePosition, 120)
            XCTAssertFalse(episode.isPlayed)
        }
    }

    func testNextUpDoesNotApplySeasonImageRevisionsToSeriesURLs() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/u1/Items/Resume", json: #"{"Items":[],"TotalRecordCount":0}"#)
            http.stub(pathSuffix: "/Shows/NextUp", json: """
            {"Items":[{"Id":"next","Type":"Episode","SeriesId":"show",
              "ParentBackdropItemId":"season","ParentBackdropImageTags":["wide"],
              "ParentLogoItemId":"season","ParentLogoImageTag":"logo"}],"TotalRecordCount":1}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: http)
            let items = try await provider.continueWatching(limit: 1, includeSeriesRecency: false)
            let episode = try XCTUnwrap(items.first)
            XCTAssertEqual(episode.fallbackArtworkURL, provider.imageURL(itemID: "show", kind: .backdrop, maxWidth: 1280))
            XCTAssertEqual(episode.logoURL, provider.imageURL(itemID: "show", kind: .logo, maxWidth: 720))
            XCTAssertEqual(episode.seriesPosterURL, provider.imageURL(itemID: "show", kind: .primary, maxWidth: 500))
        }
    }

    func testUndatedNextUpUsesLatestEpisodeActivityWhenSeriesHasNoDate() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Users/u1/Items/Resume", json: """
            {"Items":[{"Id":"old","Name":"Old movie","Type":"Movie","UserData":{
              "PlaybackPositionTicks":100000000,"LastPlayedDate":"2026-09-01T00:00:00Z"
            }}],"TotalRecordCount":1}
            """)
            stub.stub(pathSuffix: "/Shows/NextUp", json: """
            {"Items":[{"Id":"next","Name":"Next episode","Type":"Episode","SeriesId":"show",
              "UserData":{"PlaybackPositionTicks":0,"Played":false}}],"TotalRecordCount":1}
            """)
            stub.stub(pathSuffix: "/Users/u1/Items", requiring: [
                URLQueryItem(name: "Ids", value: "show")
            ], json: """
            {"Items":[{"Id":"show","Type":"Series","UserData":{"Played":false}}]}
            """)
            stub.stub(pathSuffix: "/Users/u1/Items", requiring: [
                URLQueryItem(name: "ParentId", value: "show")
            ], json: """
            {"Items":[{"Id":"completed","Type":"Episode","SeriesId":"show",
              "UserData":{"Played":true,"LastPlayedDate":"2026-09-08T21:00:00Z"}}]}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
            let items = try await provider.continueWatching(limit: 1)
            let next = try XCTUnwrap(items.first)
            XCTAssertEqual(next.id, "next", "\(kind): recent next-up must not sink behind old resumes")
            XCTAssertEqual(next.lastPlayedAt, JellyfinProvider.parseDate("2026-09-08T21:00:00Z"))
            XCTAssertFalse(next.isPlayed)
            XCTAssertEqual(next.resumePosition, 0)
            let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/Users/u1/Items"))
            XCTAssertEqual(query.first { $0.name == "ParentId" }?.value, "show")
            XCTAssertEqual(query.first { $0.name == "SortBy" }?.value, "DatePlayed")
            XCTAssertEqual(query.first { $0.name == "SortOrder" }?.value, "Descending")
            XCTAssertEqual(query.first { $0.name == "Limit" }?.value, "1")
            XCTAssertEqual(query.first { $0.name == "IncludeItemTypes" }?.value, "Episode")
        }
    }

    func testNextUpDateDoesNotComeFromAnUnrelatedSeries() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/Resume", json: #"{"Items":[]}"#)
        stub.stub(pathSuffix: "/Shows/NextUp", json: """
        {"Items":[{"Id":"next","Type":"Episode","SeriesId":"show","UserData":{"Played":false}}]}
        """)
        stub.stub(pathSuffix: "/Users/u1/Items", requiring: [
            URLQueryItem(name: "Ids", value: "show")
        ], json: #"{"Items":[{"Id":"show","Type":"Series","UserData":{}}]}"#)
        stub.stub(pathSuffix: "/Users/u1/Items", requiring: [
            URLQueryItem(name: "ParentId", value: "show")
        ], json: """
        {"Items":[{"Id":"other","Type":"Episode","SeriesId":"another-show",
          "UserData":{"LastPlayedDate":"2026-09-08T21:00:00Z"}}]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let items = try await provider.continueWatching(limit: 10)
        XCTAssertEqual(items.map(\.id), ["next"])
        XCTAssertNil(items.first?.lastPlayedAt)
    }

    func testSubtitleDeliveryPreservesSRTWithoutAddingWebVTTPositioning() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Users/u1/Items/episode1", json: """
            {"Id":"episode1","Name":"Episode","Type":"Episode","MediaSources":[
              {"Id":"source1","MediaStreams":[
                {"Index":2,"Type":"Subtitle","Codec":"SRT","IsExternal":true,"IsTextSubtitleStream":true},
                {"Index":3,"Type":"Subtitle","Codec":"subrip","IsTextSubtitleStream":true},
                {"Index":4,"Type":"Subtitle","Codec":"webvtt","IsTextSubtitleStream":true},
                {"Index":5,"Type":"Subtitle","Codec":"ass","IsTextSubtitleStream":true},
                {"Index":6,"Type":"Subtitle","Codec":"hdmv_pgs_subtitle","IsTextSubtitleStream":false}
              ]}
            ]}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
            let tracks = try await provider.subtitleTracks(forItemID: "episode1")
            XCTAssertEqual(tracks.count, 5)
            for (track, format) in zip(tracks.prefix(4), ["srt", "srt", "vtt", "vtt"]) {
                guard case .authenticatedHTTP(let locator)? = track.deliverySource else {
                    return XCTFail("Expected subtitle delivery source")
                }
                XCTAssertEqual(locator.provider, kind)
                XCTAssertEqual(locator.resource.path, "Videos/episode1/source1/Subtitles/\(track.id)/0/Stream.\(format)")
                XCTAssertEqual(locator.formatHint.container, format)
            }
            XCTAssertTrue(tracks[0].isExternal)
            XCTAssertFalse(tracks[1].isExternal)
            XCTAssertTrue(tracks[4].isImageBasedSubtitle)
            XCTAssertNil(tracks[4].deliverySource)
        }
    }

    func testEmbyUsesMediaBrowserExtrasRoutesAndMapping() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Items/movie1/LocalTrailers", json: "[]")
        stub.stub(pathSuffix: "/Items/movie1/SpecialFeatures", json: """
        [{"Id":"extra1","Name":"Deleted Scene","Type":"Video","ExtraType":"DeletedScene",
          "ImageTags":{"Primary":"extra-primary"},"BackdropImageTags":["extra-backdrop"]}]
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let extras = try await provider.extras(for: "movie1")

        XCTAssertEqual(extras.map(\.item.id), ["extra1"])
        XCTAssertEqual(extras.map(\.kind), [.deletedScene])
        let extra = try XCTUnwrap(extras.first)
        XCTAssertEqual(extra.item.kind, .video)
        for (url, kind, tag) in [
            (extra.item.posterURL, "Primary", "extra-primary"),
            (extra.item.backdropURL, "Backdrop", "extra-backdrop")
        ] {
            let components = try XCTUnwrap(url.flatMap {
                URLComponents(url: $0, resolvingAgainstBaseURL: false)
            })
            XCTAssertEqual(components.path, "/Items/extra1/Images/\(kind)")
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == "tag" })?.value, tag)
        }
        XCTAssertEqual(provider.kind, .emby)
        XCTAssertTrue(stub.sentPaths.contains { $0.hasSuffix("/Users/u1/Items/movie1/SpecialFeatures") })
    }

    func testEmbyMapsChapterMarkersToIntroAndCreditsSegments() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/episode1", json: """
        {
          "Id":"episode1",
          "Name":"Episode",
          "Type":"Episode",
          "RunTimeTicks":18000000000,
          "Chapters":[
            {"StartPositionTicks":600000000,"MarkerType":"IntroStart"},
            {"StartPositionTicks":1200000000,"MarkerType":"IntroEnd"},
            {"StartPositionTicks":16800000000,"MarkerType":"CreditsStart"}
          ]
        }
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let segments = try await provider.mediaSegments(for: "episode1")

        XCTAssertEqual(segments.map(\.kind), [.intro, .credits])
        XCTAssertEqual(segments[0].start, 60)
        XCTAssertEqual(segments[0].end, 120)
        XCTAssertEqual(segments[1].start, 1680)
        XCTAssertEqual(segments[1].end, 1800)
        XCTAssertFalse(stub.sentPaths.contains { $0.contains("MediaSegments") })
    }

    func testEmbyPlaybackUsesBIFTrickplayAndEmbyAuthenticatedResources() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/movie1", json: """
        {"Id":"movie1","Name":"Movie","Type":"Movie","RunTimeTicks":36000000000,
         "Studios":[{"Name":"Emby Studio","Id":1234}],
         "MediaStreams":[
           {"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,
            "VideoRange":"SDR","ExtendedVideoType":"DolbyVision",
            "ExtendedVideoSubType":"DoviProfile81"},
           {"Index":1,"Type":"Audio","Codec":"truehd","Channels":8,"IsDefault":true}
         ],
         "MediaSources":[
           {"Id":"src1","Name":"4K Remux","Container":"mkv",
            "MediaStreams":[
              {"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,
               "VideoRange":"SDR"},
              {"Index":1,"Type":"Audio","Codec":"truehd","Channels":8,"IsDefault":true}
            ]},
           {"Id":"src2","Name":"1080p","Container":"mp4",
            "MediaStreams":[
              {"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080,
               "VideoRange":"SDR"}
            ]}
         ]}
        """)
        stub.stub(pathSuffix: "/Items/movie1/PlaybackInfo", json: """
        {"MediaSources":[{"Id":"src1","Container":"mp4","SupportsDirectPlay":true}],
         "PlaySessionId":"ps1"}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(
            for: "movie1",
            mediaSourceID: "src1",
            forceTranscode: false
        )

        XCTAssertEqual(request.sourceProvider, .emby)
        XCTAssertEqual(request.item.studios, ["Emby Studio"])
        XCTAssertEqual(
            request.item.technicalBadges.map(\.label),
            ["4K", "Dolby Vision", "Dolby TrueHD"]
        )
        XCTAssertEqual(request.sourceMetadata?.video?.dolbyVisionProfile, 8)
        XCTAssertEqual(request.sourceMetadata?.video?.videoRangeType, "DOVIWithHDR10")
        XCTAssertEqual(
            request.item.versions.first?.technicalBadges.map(\.label),
            ["4K", "Dolby Vision", "Dolby TrueHD"]
        )
        XCTAssertEqual(request.item.technicalBadges[1].detail, "HDR10")
        XCTAssertEqual(request.item.versions.first?.technicalBadges[1].detail, "HDR10")
        XCTAssertEqual(
            request.item.versions.last?.technicalBadges.map(\.label),
            ["1080p", "SDR"]
        )
        guard case .some(.authenticatedHTTP(let locator)) = request.scrubPreview?.plexBIFResource else {
            return XCTFail("expected authenticated Emby BIF resource")
        }
        XCTAssertEqual(locator.provider, .emby)
        XCTAssertEqual(locator.resource.path, "Videos/movie1/index.bif")
        XCTAssertEqual(locator.resource.queryItems.first?.name, "Width")
        XCTAssertEqual(locator.resource.queryItems.first?.value, "320")

        let body = try XCTUnwrap(stub.sentBodies.first {
            $0.key.hasSuffix("/Items/movie1/PlaybackInfo")
        }?.value)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["MediaSourceId"] as? String, "src1")
        XCTAssertEqual(json["EnableTranscoding"] as? Bool, true)
    }

    func testEmbyExtendedHDRTypeOverridesCoarseSDRRange() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/air", json: """
        {"Id":"air","Name":"Air","Type":"Movie",
         "MediaStreams":[
           {"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,
            "VideoRange":"SDR","ExtendedVideoType":"Hdr10"}
         ]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "air")

        XCTAssertEqual(item.technicalBadges.map(\.label), ["4K", "HDR10"])
        XCTAssertFalse(item.technicalBadges.map(\.label).contains("SDR"))
    }

    func testHDR10PlusSurvivesEmbyAndJellyfinItemAndPlaybackMapping() async throws {
        for kind in [ProviderKind.emby, .jellyfin] {
            for container in ["mkv", "mp4"] {
                let hdrField = kind == .emby
                    ? "\"ExtendedVideoType\":\"Hdr10Plus\""
                    : "\"VideoRangeType\":\"HDR10Plus\""
                let streams = """
                [{"Index":0,"Type":"Video","Codec":"hevc","CodecTag":"hvc1",
                  "Width":3840,"Height":2160,"VideoRange":"HDR",\(hdrField)},
                 {"Index":1,"Type":"Audio","Codec":"aac","Channels":2,"IsDefault":true}]
                """
                let stub = StubHTTPClient()
                stub.stub(pathSuffix: "/Users/u1/Items/hdr", json: """
                {"Id":"hdr","Name":"HDR fixture","Type":"Movie","RunTimeTicks":1200000000,
                 "MediaStreams":\(streams),
                 "MediaSources":[{"Id":"hdr-source","Container":"\(container)","MediaStreams":\(streams)}]}
                """)
                stub.stub(pathSuffix: "/Items/hdr/PlaybackInfo", json: """
                {"MediaSources":[{"Id":"hdr-source","Container":"\(container)",
                  "SupportsDirectPlay":true,"MediaStreams":\(streams)}],"PlaySessionId":"session"}
                """)
                let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub,
                                                hybridEngineEnabled: true)
                let request = try await provider.playbackInfo(for: "hdr")
                XCTAssertFalse(request.isTranscoding)
                XCTAssertEqual(request.item.mediaInfo?.dynamicRangeBadges.map(\.label), ["HDR10+"])
                XCTAssertEqual(request.sourceMetadata?.video?.videoRangeType, "HDR10Plus")
                XCTAssertEqual(request.localRemuxSource?.sourceMetadata.video?.videoRangeType, "HDR10Plus")
                XCTAssertEqual(SourceDynamicRange.providerHint(from: request.sourceMetadata), .hdr10Plus)
            }
        }
    }

    func testConfirmedDolbyVisionCombinationsRemainOneBadgeOnBothProviders() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for (range, compatibility) in [
                ("DOVIWithHDR10Plus", "HDR10+"),
                ("DOVIWithHDR10", "HDR10"),
                ("DOVIWithHLG", "HLG")
            ] {
                let streams = """
                [{"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":1600,
                  "VideoRange":"HDR","VideoRangeType":"\(range)"},
                 {"Index":1,"Type":"Audio","Codec":"eac3","Channels":6,"Profile":"JOC","IsDefault":true},
                 {"Index":2,"Type":"Audio","Codec":"truehd","Channels":8,"Profile":"Atmos","IsDefault":false}]
                """
                let stub = StubHTTPClient()
                stub.stubPresentation("dv", kind: kind, json: """
                {"Id":"dv","Name":"DV","Type":"Movie","MediaStreams":\(streams),
                 "MediaSources":[{"Id":"dv-file","Container":"mkv","MediaStreams":\(streams)},
                                 {"Id":"sdr-file","Container":"mp4","MediaStreams":[
                   {"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080,"VideoRangeType":"SDR"}]}]}
                """)
                let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
                let item = try await provider.downloadVersionItem(id: "dv")
                XCTAssertEqual(item.technicalBadges.map(\.label),
                               ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"], range)
                XCTAssertEqual(item.technicalBadges[1].detail, compatibility, range)
                XCTAssertEqual(item.technicalBadges[2].detail, "5.1", "Do not borrow the other track's channels.")
                XCTAssertEqual(item.versions.first?.technicalBadges, item.technicalBadges)
                XCTAssertEqual(item.versions.last?.technicalBadges.map(\.label), ["1080p", "SDR"])
            }
        }
    }

    func testEmbyCompatibilityIDsAndJellyfinTrackTitlesKeepTheirOwnFacts() throws {
        for (subtype, expected) in [
            ("DoviProfile81", "HDR10"), ("DoviProfile84", "HLG"),
            ("DoviProfile82", nil), ("DoviProfile50", nil), ("DoviProfile8", nil)
        ] as [(String, String?)] {
            let streams = try JSONDecoder.plozz.decode([MediaStreamDto].self, from: Data("""
            [{"Index":0,"Type":"Video","Codec":"hevc","VideoRange":"SDR",
              "ExtendedVideoType":"DolbyVision","ExtendedVideoSubType":"\(subtype)"},
             {"Index":1,"Type":"Audio","Codec":"truehd","Channels":8,"IsDefault":true,"Title":"English Atmos"}]
            """.utf8))
            let metadata = try XCTUnwrap(JellyfinProvider.sourceMetadata(container: "mkv", streams: streams))
            XCTAssertEqual(metadata.technicalBadges.first?.label, "Dolby Vision")
            XCTAssertEqual(metadata.technicalBadges.first?.detail, expected, subtype)
            XCTAssertEqual(metadata.audioBadges.map(\.label), ["Dolby TrueHD", "Dolby Atmos"])
        }
    }

    func testEmbyWithoutHDR10PlusEvidenceKeepsGenericHDR10Badge() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/hdr", json: """
        {"Id":"hdr","Name":"HDR fixture","Type":"Movie","MediaStreams":[
          {"Index":0,"Type":"Video","Codec":"hevc","VideoRange":"HDR","ExtendedVideoType":"Hdr10"}
        ]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let item = try await provider.item(id: "hdr")
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["HDR10"])
    }

    func testEmbyBuildsSecretFreeDirectLocatorForAtmosProbe() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/atmos", json: """
        {"Id":"atmos","Name":"Atmos Movie","Type":"Movie",
         "MediaStreams":[
           {"Index":0,"Type":"Video","Codec":"hevc"},
           {"Index":1,"Type":"Audio","Codec":"eac3","Channels":6,"IsDefault":true}
         ],
         "MediaSources":[
           {"Id":"source-1","ETag":"etag-1","Container":"mkv","Size":123456,
            "MediaStreams":[
              {"Index":0,"Type":"Video","Codec":"hevc"},
              {"Index":1,"Type":"Audio","Codec":"eac3","Channels":6,"IsDefault":true}
            ]}
         ]}
        """)
        stub.stub(pathSuffix: "/Items/atmos/PlaybackInfo", json: """
        {"MediaSources":[
          {"Id":"source-1","ETag":"etag-1","Container":"mkv","Size":123456,
           "SupportsDirectPlay":true,
           "MediaStreams":[
             {"Index":0,"Type":"Video","Codec":"hevc"},
             {"Index":1,"Type":"Audio","Codec":"eac3","Channels":6,"IsDefault":true}
           ]}
        ],"PlaySessionId":"play-atmos"}
        """)
        let prober = StubAuthenticatedStreamProber(
            facts: ProbedStreamFacts(
                audioCodec: "eac3",
                audioChannels: 6,
                audioIsAtmos: true
            )
        )
        let provider = JellyfinProvider(
            session: makeSession(),
            http: stub,
            authenticatedStreamProber: prober
        )
        let item = try await provider.item(id: "atmos")

        let facts = await provider.supplementalStreamFacts(for: item)

        XCTAssertEqual(facts?.audioIsAtmos, true)
        let capturedLocators = await prober.locators
        let locator = try XCTUnwrap(capturedLocators.first)
        XCTAssertEqual(locator.provider, .emby)
        XCTAssertEqual(locator.deliveryMode, .directFile)
        XCTAssertEqual(locator.purpose, .originalFile)
        XCTAssertEqual(locator.resource.path, "Videos/atmos/stream.mkv")
        XCTAssertTrue(locator.resource.queryItems.contains {
            $0.name == "mediaSourceId" && $0.value == "source-1"
        })
        XCTAssertFalse(String(describing: locator).contains("TOKEN"))

        _ = await provider.supplementalStreamFacts(for: item)
        let cachedLocators = await prober.locators
        XCTAssertEqual(cachedLocators.count, 1, "same revision should reuse the cached probe")

        let request = try await provider.playbackInfo(
            for: "atmos",
            mediaSourceID: "source-1",
            forceTranscode: false
        )
        XCTAssertEqual(request.item.mediaInfo?.audio?.profile, "Dolby Atmos")
        XCTAssertEqual(request.sourceMetadata?.audio?.profile, "Dolby Atmos")
        XCTAssertTrue(request.audioTracks.first { $0.isDefault }?.isAtmos ?? false)
        XCTAssertTrue(request.item.technicalBadges.map(\.label).contains("Dolby Atmos"))
    }

    func testAtmosProbeCapabilityIsEmbyOnly() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("plain", json: """
        {"Id":"plain","Name":"Plain","Type":"Movie",
         "MediaStreams":[{"Index":0,"Type":"Audio","Codec":"eac3","Channels":6}],
         "MediaSources":[{"Id":"source","Container":"mkv",
          "MediaStreams":[{"Index":0,"Type":"Audio","Codec":"eac3","Channels":6}]}]}
        """)
        let prober = StubAuthenticatedStreamProber(
            facts: ProbedStreamFacts(audioIsAtmos: true)
        )
        let provider = JellyfinProvider(
            session: makeSession(provider: .jellyfin),
            http: stub,
            authenticatedStreamProber: prober
        )
        let item = try await provider.item(id: "plain")

        let facts = await provider.supplementalStreamFacts(for: item)
        let capturedLocators = await prober.locators

        XCTAssertNil(facts)
        XCTAssertTrue(capturedLocators.isEmpty)
    }

    func testEmbyHDRProbeDoesNotRequireEAC3AndCarriesConfirmationIntoPlayback() async throws {
        let stub = StubHTTPClient()
        let streams = """
        [{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"Hdr10","ColorTransfer":"smpte2084"},
         {"Index":1,"Type":"Audio","Codec":"aac","Channels":2,"IsDefault":true}]
        """
        let sources = """
        [{"Id":"hdr-source","ETag":"hdr-revision","Container":"mp4","Size":123456,
          "SupportsDirectPlay":true,"MediaStreams":\(streams)}]
        """
        stub.stub(pathSuffix: "/Users/u1/Items/hdr", json: """
        {"Id":"hdr","Name":"HDR movie","Type":"Movie","MediaStreams":\(streams),"MediaSources":\(sources)}
        """)
        stub.stub(pathSuffix: "/Items/hdr/PlaybackInfo", json: """
        {"MediaSources":\(sources),"PlaySessionId":"play-hdr"}
        """)
        let prober = StubAuthenticatedStreamProber(facts: .init(videoRangeType: "HDR10Plus"))
        let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
        let item = try await provider.item(id: "hdr")
        let facts = await provider.supplementalStreamFacts(for: item)
        XCTAssertEqual(facts?.videoRangeType, "HDR10Plus")
        let requested = await prober.requirements
        XCTAssertEqual(requested, [.hdr10Plus])
        _ = await provider.supplementalStreamFacts(for: item)
        let cached = await prober.locators
        XCTAssertEqual(cached.count, 1)
        XCTAssertEqual(cached.first?.resource.path, "Videos/hdr/stream.mp4")
        let playback = try await provider.playbackInfo(for: "hdr", mediaSourceID: "hdr-source", forceTranscode: false)
        XCTAssertEqual(playback.item.mediaInfo?.video?.videoRangeType, "HDR10Plus")
        XCTAssertEqual(playback.sourceMetadata?.video?.videoRangeType, "HDR10Plus")
    }

    func testDeclaredHDR10PlusAndDolbyVisionDoNotNeedASecondHDRProbe() async throws {
        for range in ["Hdr10Plus", "DolbyVision"] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Users/u1/Items/hdr", json: """
            {"Id":"hdr","Name":"HDR","Type":"Movie",
             "MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"\(range)"},
                             {"Index":1,"Type":"Audio","Codec":"aac"}],
             "MediaSources":[{"Id":"source","Container":"mkv","ETag":"r1"}]}
            """)
            let prober = StubAuthenticatedStreamProber(facts: .init(videoRangeType: "HDR10"))
            let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
            let item = try await provider.item(id: "hdr")
            let facts = await provider.supplementalStreamFacts(for: item)
            XCTAssertNil(facts)
            let calls = await prober.locators
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testDualFormatProbeIsReusedForExactRevisionAndSurvivesIncompletePlaybackMetadata() async throws {
        let stub = StubHTTPClient()
        let advertisedStreams = """
        [{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"Hdr10","ColorTransfer":"smpte2084"},
         {"Index":1,"Type":"Audio","Codec":"aac","Channels":2,"IsDefault":true}]
        """
        let incompleteStreams = """
        [{"Index":0,"Type":"Video","Codec":"hevc"},
         {"Index":1,"Type":"Audio","Codec":"aac","Channels":2,"IsDefault":true}]
        """
        func itemJSON(revision: String) -> String {
            """
            {"Id":"dual","Name":"Dual format","Type":"Movie","MediaStreams":\(advertisedStreams),
             "MediaSources":[{"Id":"dual-source","ETag":"\(revision)","Container":"mkv","Size":123456,
               "SupportsDirectPlay":true,"MediaStreams":\(advertisedStreams)}]}
            """
        }
        stub.stubSequence(pathSuffix: "/Users/u1/Items/dual", jsons: [
            itemJSON(revision: "r1"), itemJSON(revision: "r1"), itemJSON(revision: "r2")
        ])
        stub.stub(pathSuffix: "/Users/u1/Items/dual", json: itemJSON(revision: "r2"))
        stub.stubSequence(pathSuffix: "/Items/dual/PlaybackInfo", jsons: [
            """
            {"MediaSources":[{"Id":"dual-source","ETag":"r1","Size":123456,
              "SupportsDirectPlay":true,"MediaStreams":\(incompleteStreams)}],"PlaySessionId":"play-r1"}
            """,
            """
            {"MediaSources":[{"Id":"dual-source","ETag":"r2","Container":"mkv","Size":123456,
              "SupportsDirectPlay":true,"MediaStreams":\(incompleteStreams)}],"PlaySessionId":"play-r2"}
            """
        ])
        let prober = StubAuthenticatedStreamProber(
            facts: .init(videoRangeType: "DOVI", carriesHDR10PlusMetadata: true))
        let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
        let item = try await provider.item(id: "dual")
        XCTAssertEqual(item.mediaInfo?.video?.videoRangeType, "HDR10")
        let facts = await provider.supplementalStreamFacts(for: item)
        XCTAssertEqual(facts?.videoRangeType, "DOVI")
        XCTAssertEqual(facts?.carriesHDR10PlusMetadata, true)
        let reused = await provider.supplementalStreamFacts(for: item)
        XCTAssertEqual(reused, facts)
        let requested = await prober.requirements
        XCTAssertEqual(requested, [.hdr10Plus])

        let playback = try await provider.playbackInfo(for: "dual", mediaSourceID: "dual-source", forceTranscode: false)
        XCTAssertEqual(playback.item.mediaInfo?.video?.videoRangeType, "DOVI")
        XCTAssertTrue(playback.item.versions.isEmpty, "A lone source does not create a version picker")
        XCTAssertEqual(playback.item.mediaInfo?.sourceRevision, item.mediaInfo?.sourceRevision)
        XCTAssertEqual(playback.sourceMetadata?.video?.videoRangeType, "DOVI")
        XCTAssertEqual(playback.sourceMetadata?.sourceRevision, item.mediaInfo?.sourceRevision)
        XCTAssertNil(playback.item.mediaInfo?.video?.dolbyVisionProfile)
        XCTAssertNil(playback.sourceMetadata?.video?.dolbyVisionProfile)
        let remux = try XCTUnwrap(playback.localRemuxSource)
        XCTAssertNil(remux.sourceMetadata.video?.dolbyVisionProfile)
        XCTAssertNil(remux.normalizedDolbyVisionProfile, "Display-only DOVI cannot imply Profile 5 compatibility")
        let afterPlayback = await provider.supplementalStreamFacts(for: item)
        XCTAssertEqual(afterPlayback, facts, "Incomplete same-revision headers cannot discard dual-format proof")
        let sameRevisionCalls = await prober.locators
        XCTAssertEqual(sameRevisionCalls.count, 1)

        let replacement = try await provider.playbackInfo(for: "dual", mediaSourceID: "dual-source", forceTranscode: false)
        XCTAssertNotEqual(replacement.sourceMetadata?.sourceRevision, playback.sourceMetadata?.sourceRevision)
        XCTAssertNil(replacement.sourceMetadata?.video?.videoRangeType)
        XCTAssertEqual(replacement.item.mediaInfo?.video?.videoRangeType, "HDR10")
        let stale = await provider.supplementalStreamFacts(for: item)
        XCTAssertNil(stale, "An old item must not reuse the old revision after PlaybackInfo discovers replacement")
        let replacementItem = try await provider.item(id: "dual")
        let reprobed = await provider.supplementalStreamFacts(for: replacementItem)
        XCTAssertEqual(reprobed?.carriesHDR10PlusMetadata, true)
        let allCalls = await prober.locators
        XCTAssertEqual(allCalls.count, 2)
        XCTAssertTrue(allCalls.last?.resource.queryItems.contains { $0.name == "tag" && $0.value == "r2" } == true)
    }

    func testCachedDualFormatProofPreservesRevisionWithoutInventingSingleSourceVersion() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/sparse", json: """
        {"Id":"sparse","Name":"Sparse","Type":"Movie",
         "MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"Hdr10"}],
         "MediaSources":[{"Id":"sparse-source","Container":"mkv","ETag":"r1","Size":100}]}
        """)
        stub.stub(pathSuffix: "/Items/sparse/PlaybackInfo", json: """
        {"MediaSources":[{"Id":"sparse-source","ETag":"r1","Size":100,
          "SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"play-sparse"}
        """)
        let prober = StubAuthenticatedStreamProber(
            facts: .init(videoRangeType: "DOVI", carriesHDR10PlusMetadata: true))
        let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
        let item = try await provider.item(id: "sparse")
        let revision = try XCTUnwrap(item.mediaInfo?.sourceRevision)
        _ = await provider.supplementalStreamFacts(for: item)
        let playback = try await provider.playbackInfo(
            for: item.id, mediaSourceID: "sparse-source", forceTranscode: false)
        XCTAssertTrue(playback.item.versions.isEmpty)
        XCTAssertEqual(playback.item.mediaInfo?.video?.videoRangeType, "DOVI")
        XCTAssertEqual(playback.item.mediaInfo?.sourceRevision, revision)
        XCTAssertEqual(playback.sourceMetadata?.sourceRevision, revision)
        XCTAssertEqual(playback.sourceMetadata?.video?.videoRangeType, "DOVI")
        XCTAssertNil(playback.item.mediaInfo?.video?.dolbyVisionProfile)
        XCTAssertNil(playback.sourceMetadata?.video?.dolbyVisionProfile)
        XCTAssertNil(playback.localRemuxSource, "Missing provider headers cannot establish remux compatibility")
    }

    func testCachedProbeProjectionTargetsExplicitPlaybackVersionNotDefaultVersion() async throws {
        let stub = StubHTTPClient()
        let defaultStreams = """
        [{"Index":0,"Type":"Video","Codec":"hevc","VideoRangeType":"DOVI"},
         {"Index":1,"Type":"Audio","Codec":"aac"}]
        """
        let selectedStreams = """
        [{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"Hdr10"},
         {"Index":1,"Type":"Audio","Codec":"aac"}]
        """
        let selectedSource = """
        {"Id":"selected","Container":"mp4","ETag":"selected-r1","Size":200,
         "SupportsDirectPlay":true,"MediaStreams":\(selectedStreams)}
        """
        stub.stub(pathSuffix: "/Users/u1/Items/multiple", json: """
        {"Id":"multiple","Name":"Multiple","Type":"Movie","MediaStreams":\(defaultStreams),
         "MediaSources":[
           {"Id":"default","Container":"mp4","ETag":"default-r1","Size":100,"MediaStreams":\(defaultStreams)},
           \(selectedSource)]}
        """)
        stub.stub(pathSuffix: "/Items/multiple/PlaybackInfo", json: """
        {"MediaSources":[\(selectedSource)],"PlaySessionId":"selected-play"}
        """)
        let prober = StubAuthenticatedStreamProber(
            facts: .init(videoRangeType: "HDR10Plus", carriesHDR10PlusMetadata: true))
        let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
        let firstPlayback = try await provider.playbackInfo(
            for: "multiple", mediaSourceID: "selected", forceTranscode: false)
        var probeItem = firstPlayback.item.selectingVersion("selected")
        probeItem.mediaInfo = firstPlayback.sourceMetadata
        _ = await provider.supplementalStreamFacts(for: probeItem)

        let playback = try await provider.playbackInfo(
            for: "multiple", mediaSourceID: "selected", forceTranscode: false)
        let selected = try XCTUnwrap(playback.item.selectedVersion)
        XCTAssertEqual(selected.id, "selected")
        XCTAssertEqual(selected.videoRange, "HDR10Plus")
        XCTAssertEqual(selected.sourceMetadata?.sourceRevision, firstPlayback.sourceMetadata?.sourceRevision)
        XCTAssertEqual(playback.item.mediaInfo?.video?.videoRangeType, "HDR10Plus")
        XCTAssertEqual(playback.item.mediaInfo?.sourceRevision, firstPlayback.sourceMetadata?.sourceRevision)
        XCTAssertEqual(playback.item.versions.first { $0.id == "default" }?.videoRange, "DOVI")
        XCTAssertEqual(playback.sourceMetadata?.video?.videoRangeType, "HDR10Plus")
        XCTAssertNil(playback.sourceMetadata?.video?.dolbyVisionProfile)
        XCTAssertNil(selected.sourceMetadata?.video?.dolbyVisionProfile)
    }

    func testNewRevisionProbeCannotPromoteStaleVersionFactsFromDetail() async throws {
        for sparsePlaybackHeaders in [false, true] {
            let stub = StubHTTPClient()
            let oldStreams = """
            [{"Index":0,"Type":"Video","Codec":"hevc","VideoRangeType":"DOVI","Width":3840,"Height":2160},
             {"Index":1,"Type":"Audio","Codec":"eac3","Channels":8,"Profile":"Dolby Atmos"}]
            """
            let newStreams = """
            [{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"Hdr10","Width":1920,"Height":1080},
             {"Index":1,"Type":"Audio","Codec":"aac","Channels":2}]
            """
            stub.stub(pathSuffix: "/Users/u1/Items/replaced", json: """
            {"Id":"replaced","Name":"Replaced","Type":"Movie","MediaStreams":\(oldStreams),
             "MediaSources":[
               {"Id":"selected","Name":"Feature cut","Path":"/movies/feature.mkv","Container":"mkv",
                "ETag":"r1","Size":100,"Bitrate":9000,"RunTimeTicks":900000000,
                "MediaStreams":\(oldStreams)},
               {"Id":"other","Name":"Other cut","Container":"mp4","ETag":"other-r1","Size":50,
                "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","VideoRangeType":"SDR","Height":720}]}]}
            """)
            let newSource = """
            {"Id":"selected","Container":"mp4","ETag":"r2","Size":200,
             "SupportsDirectPlay":true,"MediaStreams":\(newStreams)}
            """
            let sparseSource = """
            {"Id":"selected","Container":"mp4","ETag":"r2","Size":200,"SupportsDirectPlay":true}
            """
            stub.stubSequence(pathSuffix: "/Items/replaced/PlaybackInfo", jsons: [
                """
                {"MediaSources":[\(newSource)],"PlaySessionId":"new-first"}
                """,
                """
                {"MediaSources":[\(sparsePlaybackHeaders ? sparseSource : newSource)],"PlaySessionId":"new-second"}
                """
            ])
            let prober = StubAuthenticatedStreamProber(
                facts: .init(videoRangeType: "HDR10Plus", carriesHDR10PlusMetadata: true))
            let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
            let firstPlayback = try await provider.playbackInfo(
                for: "replaced", mediaSourceID: "selected", forceTranscode: false)
            let oldSelected = try XCTUnwrap(firstPlayback.item.versions.first { $0.id == "selected" })
            let unrelated = try XCTUnwrap(firstPlayback.item.versions.first { $0.id == "other" })
            XCTAssertEqual(oldSelected.videoRange, "DOVI")
            let revision = try XCTUnwrap(firstPlayback.sourceMetadata?.sourceRevision)
            XCTAssertNotEqual(revision, firstPlayback.item.mediaInfo?.sourceRevision)
            var probeItem = firstPlayback.item.selectingVersion("selected")
            probeItem.mediaInfo = firstPlayback.sourceMetadata
            _ = await provider.supplementalStreamFacts(for: probeItem)

            let playback = try await provider.playbackInfo(
                for: "replaced", mediaSourceID: "selected", forceTranscode: false)
            let selected = try XCTUnwrap(playback.item.selectedVersion)
            XCTAssertEqual(playback.item.mediaInfo?.video?.videoRangeType, "HDR10Plus")
            XCTAssertEqual(playback.item.mediaInfo?.sourceRevision, revision)
            XCTAssertEqual(playback.sourceMetadata?.video?.videoRangeType, "HDR10Plus")
            XCTAssertEqual(playback.sourceMetadata?.sourceRevision, revision)
            XCTAssertEqual(selected.videoRange, "HDR10Plus")
            XCTAssertEqual(selected.sourceMetadata?.video?.videoRangeType, "HDR10Plus")
            XCTAssertEqual(selected.sourceMetadata?.sourceRevision, revision)
            XCTAssertEqual(selected.width, sparsePlaybackHeaders ? nil : 1920)
            XCTAssertEqual(selected.height, sparsePlaybackHeaders ? nil : 1080)
            XCTAssertEqual(selected.videoCodec, sparsePlaybackHeaders ? nil : "hevc")
            XCTAssertEqual(selected.audioCodec, sparsePlaybackHeaders ? nil : "aac")
            XCTAssertEqual(selected.audioChannels, sparsePlaybackHeaders ? nil : 2)
            XCTAssertNil(selected.audioProfile)
            XCTAssertNil(selected.bitrate)
            XCTAssertNil(selected.duration)
            XCTAssertEqual(selected.sizeBytes, 200)
            XCTAssertEqual(selected.container, "mp4")
            XCTAssertEqual(selected.id, oldSelected.id)
            XCTAssertEqual(selected.name, oldSelected.name)
            XCTAssertEqual(selected.fileName, oldSelected.fileName)
            XCTAssertEqual(selected.isDefault, oldSelected.isDefault)
            XCTAssertEqual(playback.item.versions.first { $0.id == "other" }, unrelated)
            XCTAssertNil(playback.item.mediaInfo?.video?.dolbyVisionProfile)
            XCTAssertNil(selected.sourceMetadata?.video?.dolbyVisionProfile)
            XCTAssertNil(playback.sourceMetadata?.video?.dolbyVisionProfile)
            XCTAssertNil(playback.localRemuxSource?.normalizedDolbyVisionProfile)
        }
    }

    func testKnownDolbyVisionDoesNotFilterOutCachedHDR10PlusCarriage() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/dual", json: """
        {"Id":"dual","Name":"Dual format","Type":"Movie",
         "MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"Hdr10"},
                         {"Index":1,"Type":"Audio","Codec":"eac3"}],
         "MediaSources":[{"Id":"source","Container":"mkv","ETag":"r1","Size":100}]}
        """)
        let prober = StubAuthenticatedStreamProber(
            facts: .init(videoRangeType: "HDR10Plus", carriesHDR10PlusMetadata: true))
        let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
        var item = try await provider.item(id: "dual")
        _ = await provider.supplementalStreamFacts(for: item)
        item.mediaInfo?.video?.videoRangeType = "DOVI"
        let cached = await provider.supplementalStreamFacts(for: item)
        XCTAssertNil(cached?.videoRangeType, "Do not replace the already-known primary Dolby Vision range")
        XCTAssertEqual(cached?.carriesHDR10PlusMetadata, true)
        let applied = item.applyingSupplementalStreamFacts(try XCTUnwrap(cached))
        XCTAssertEqual(applied.mediaInfo?.video?.videoRangeType, "DOVI")
        let calls = await prober.locators
        XCTAssertEqual(calls.count, 1)
    }

    func testProbeCacheRetainsDualFormatProofAcrossIndependentAndUnknownResults() async throws {
        let store = MediaBrowserProbeDescriptorStore()
        let sources = try JSONDecoder().decode([MediaSourceInfo].self, from: Data("""
        [{"Id":"source","Container":"mkv","ETag":"r1","Size":100}]
        """.utf8))
        await store.remember(itemID: "movie", sources: sources)
        let descriptor = await store.descriptor(for: "movie")
        let revision = try XCTUnwrap(descriptor).revision
        await store.store(
            .init(videoRangeType: "DOVI", carriesHDR10PlusMetadata: true),
            for: revision, requirements: .hdr10Plus)
        await store.store(.init(audioIsAtmos: true), for: revision, requirements: .atmos)
        await store.store(.init(videoRangeType: "HDR10Plus"), for: revision, requirements: .hdr10Plus)
        await store.store(nil, for: revision, requirements: .hdr10Plus)
        await store.store(
            .init(videoRangeType: "SDR", carriesHDR10PlusMetadata: false),
            for: revision, requirements: .hdr10Plus)
        let cached = await store.cachedResult(for: revision, requirements: [.atmos, .hdr10Plus])
        XCTAssertTrue(cached.completed)
        XCTAssertEqual(cached.facts?.videoRangeType, "DOVI")
        XCTAssertEqual(cached.facts?.carriesHDR10PlusMetadata, true)
        XCTAssertEqual(cached.facts?.audioIsAtmos, true)
    }

    func testUnconfirmedHDRProbeCannotDowngradeTheSource() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/hdr", json: """
        {"Id":"hdr","Name":"HDR","Type":"Movie",
         "MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","ExtendedVideoType":"Hdr10"}],
         "MediaSources":[{"Id":"source","Container":"mkv","ETag":"r1"}]}
        """)
        let prober = StubAuthenticatedStreamProber(facts: .init(videoRangeType: "SDR"))
        let provider = JellyfinProvider(session: makeSession(), http: stub, authenticatedStreamProber: prober)
        let item = try await provider.item(id: "hdr")
        let result = await provider.supplementalStreamFacts(for: item)
        XCTAssertNil(result)
        XCTAssertEqual(item.mediaInfo?.video?.videoRangeType, "HDR10")
    }

    func testProbeCacheTracksAudioAndVideoConfirmationIndependently() async throws {
        let store = MediaBrowserProbeDescriptorStore()
        let sources = try JSONDecoder().decode([MediaSourceInfo].self, from: Data("""
        [{"Id":"source","Container":"mkv","ETag":"r1","Size":100}]
        """.utf8))
        await store.remember(itemID: "movie", sources: sources)
        let descriptor = await store.descriptor(for: "movie")
        let revision = try XCTUnwrap(descriptor).revision
        await store.store(.init(audioIsAtmos: true), for: revision, requirements: .atmos)
        let needsVideo = await store.cachedResult(for: revision, requirements: .hdr10Plus)
        XCTAssertFalse(needsVideo.completed)
        await store.store(.init(videoRangeType: "HDR10Plus"), for: revision, requirements: .hdr10Plus)
        let combined = await store.cachedResult(for: revision, requirements: [.atmos, .hdr10Plus])
        XCTAssertTrue(combined.completed)
        XCTAssertEqual(combined.facts?.audioIsAtmos, true)
        XCTAssertEqual(combined.facts?.videoRangeType, "HDR10Plus")
        let changed = try JSONDecoder().decode([MediaSourceInfo].self, from: Data("""
        [{"Id":"source","Container":"mkv","ETag":"r2","Size":101}]
        """.utf8))
        await store.remember(itemID: "movie", sources: changed)
        await store.store(.init(videoRangeType: "HDR10Plus"), for: revision, requirements: .hdr10Plus)
        let old = await store.cachedResult(for: revision)
        XCTAssertFalse(old.completed)
        XCTAssertNil(old.facts)
    }

    func testProbeDescriptorStoreEvictsLeastRecentlyUsedItems() async throws {
        let store = MediaBrowserProbeDescriptorStore()
        for index in 0...256 {
            let data = Data("""
            [{"Id":"source-\(index)","ETag":"etag-\(index)","Container":"mkv","Size":\(index + 1)}]
            """.utf8)
            let sources = try JSONDecoder().decode([MediaSourceInfo].self, from: data)
            await store.remember(itemID: "item-\(index)", sources: sources)
        }

        let evicted = await store.descriptor(for: "item-0")
        let retained = await store.descriptor(for: "item-256")
        XCTAssertNil(evicted)
        XCTAssertNotNil(retained)
    }

    func testEmbyEpisodesAreNormalizedIntoNumericOrder() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items", json: """
        {"Items":[
          {"Id":"extra","Name":"Behind the Scenes","Type":"Video"},
          {"Id":"e10","Name":"Episode 10","Type":"Episode","ParentIndexNumber":1,"IndexNumber":10},
          {"Id":"e2","Name":"Episode 2","Type":"Episode","ParentIndexNumber":1,"IndexNumber":2},
          {"Id":"e1","Name":"Episode 1","Type":"Episode","ParentIndexNumber":1,"IndexNumber":1}
        ],"TotalRecordCount":4}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let children = try await provider.children(of: "season1")

        XCTAssertEqual(children.map(\.id), ["e1", "e2", "e10", "extra"])
        let query = try XCTUnwrap(
            stub.queryItems(forPathSuffix: "/Users/u1/Items")
        )
        XCTAssertEqual(
            query.first(where: { $0.name == "SortBy" })?.value,
            "ParentIndexNumber,IndexNumber,SortName"
        )
    }

    func testEmbyThemeMusicUsesCombinedThemeMediaEndpoint() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Items/show1/ThemeMedia", json: """
        {
          "ThemeSongsResult":{
            "Items":[{"Id":"song1","Name":"Main Theme","Type":"Audio"}],
            "TotalRecordCount":1
          }
        }
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let resolvedTheme = try await provider.themeMusic(for: "show1")
        let theme = try XCTUnwrap(resolvedTheme)

        XCTAssertEqual(theme.title, "Main Theme")
        guard case .authenticatedHTTP(let locator) = theme.playbackSource else {
            return XCTFail("expected authenticated theme resource")
        }
        XCTAssertEqual(locator.provider, .emby)
        XCTAssertEqual(locator.resource.path, "Audio/song1/universal")
    }
}
