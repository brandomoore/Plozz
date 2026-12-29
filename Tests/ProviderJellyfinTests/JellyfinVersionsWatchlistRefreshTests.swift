import XCTest
import CoreModels
import CoreNetworking
@testable import ProviderJellyfin

/// Tests for Feature A (version mapping), B (Favorites-backed watchlist) and
/// C (metadata refresh) on the Jellyfin provider.
final class JellyfinVersionsWatchlistRefreshTests: XCTestCase {
    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "s", name: "Home", baseURL: URL(string: "http://host:8096")!, provider: .jellyfin),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    // MARK: - Feature A: versions mapping

    func testRemoteDescriptionLanguagesReachEveryPickerWithoutInventingTracks() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            let sources = """
            [
              {"Id":"multi","IsRemote":true,"Container":"mkv",
               "Name":"🇫🇷 🇨🇦 🇬🇧 ✓ • 💾 87,8 Go • 🔎 Source\\n🎧 Atmos\\n📁 Film.MULTI.VF2.mkv",
               "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"},
                               {"Index":1,"Type":"Audio","Codec":"aac","Language":"eng","IsDefault":true},
                               {"Index":2,"Type":"Subtitle","Language":"jpn"}]},
              {"Id":"spanish","IsRemote":true,"Name":"🌍 Spanish",
               "MediaStreams":[{"Index":1,"Type":"Audio","Language":"spa"}]},
              {"Id":"multi-only","IsRemote":true,"Name":"🌍 Multi",
               "MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng"}]},
              {"Id":"local","IsRemote":false,"Name":"🌍 French | English",
               "MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng"}]},
              {"Id":"unknown-origin","Name":"🌍 French | English",
               "MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng"}]},
              {"Id":"unlabelled","IsRemote":true,"Name":"Film.MULTI.French.English.mkv"},
              {"Id":"compact-multi","IsRemote":true,"Name":"🌍 🇫🇷 🇨🇦 🇬🇧 • 💾 87,8 Go • 🔎 Source",
               "MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng"}]},
              {"Id":"compact-french","IsRemote":true,"Name":"🌍 🇫🇷 • 💾 26,2 Go • 🔎 Source",
               "MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng"}]},
              {"Id":"named-multi","IsRemote":true,"Name":"🌍 French | Multi | English",
               "MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng"}]}
            ]
            """
            stub.stub(pathSuffix: "/Users/u1/Items/i1", json: """
            {"Id":"i1","Name":"Title","Type":"Movie","MediaSources":\(sources)}
            """)
            stub.stubPresentation("i1", json: #"{"Id":"i1","Name":"Title","Type":"Movie","MediaSources":\#(sources)}"#)
            stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: #"{"MediaSources":\#(sources)}"#)
            var session = makeSession()
            session.server.provider = kind
            let provider = JellyfinProvider(session: session, http: stub)
            let files = try await provider.downloadVersionItems(ids: ["i1"])
            let item = try XCTUnwrap(files.first)
            let locale = Locale(identifier: "en_US")
            XCTAssertEqual(item.versions.map { $0.audioLanguageNames(in: locale) }, [
                ["English", "French"], ["Spanish"], ["English"], ["English"], ["English"], [],
                ["English", "French"], ["English", "French"], ["English", "French"]
            ])
            XCTAssertEqual(item.mediaInfo?.audioLanguages, ["eng", "fr"])
            let row = MediaVersion.PickerPresentation(item.versions[0], locale: locale)
            XCTAssertEqual(row.prioritizedAudioLanguages(preferredLanguage: "eng", locale: locale), ["English", "French"])
            XCTAssertEqual(row.prioritizedAudioLanguages(preferredLanguage: "fra", locale: locale), ["French", "English"])
            XCTAssertEqual(row.audioLanguages.count - 1, 1)
            XCTAssertEqual(item.versions[0].playbackMediaSourceID, "multi")

            let request = try await provider.playbackInfo(for: "i1", mediaSourceID: "multi", forceTranscode: false)
            XCTAssertEqual(request.sourceMetadata?.audioLanguages, ["eng", "fr"])
            XCTAssertEqual(request.item.versions[0].audioLanguageNames(in: locale), ["English", "French"])
            XCTAssertEqual(request.audioTracks.map(\.language), ["eng"], "Description facts must not create track IDs.")
            XCTAssertEqual(request.audioTracks.map(\.id), [1])
            XCTAssertEqual(request.sourceMetadata?.audio?.codec, "aac")
            XCTAssertTrue(request.preferredAudioLanguages.isEmpty)
        }
    }

    func testRemoteDescriptionSizesDriveLabelsWithoutReorderingSourcesOrChangingLocalFiles() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stubPresentation("i1", json: """
            {"Id":"i1","Name":"Title","Type":"Movie","MediaSources":[
              {"Id":"smaller","IsRemote":true,"Size":7812500,"Name":"🌍 MULTI | 3,8 Mb | 3,6 Go"},
              {"Id":"larger","IsRemote":true,"Size":4882813,"Name":"🌍 MULTI | 5,5 Mb | 5,2 Go"},
              {"Id":"largest","IsRemote":true,"Size":26367188,"Name":"🌍 MULTI | 27 Mb | 26,2 Go"},
              {"Id":"local","IsRemote":false,"Size":9000000000,"Name":"Old 99 GB label"},
              {"Id":"unknown-origin","Size":8000000000,"Name":"Old 99 GB label"},
              {"Id":"bitrate-only","IsRemote":true,"Size":7000000000,"Name":"27 Mbps"},
              {"Id":"missing-size","IsRemote":true,"Name":"📦 946 Mo"},
              {"Id":"ambiguous","IsRemote":true,"Size":6000000000,"Name":"26 GB | 12 GB"}]}
            """)
            var session = makeSession()
            session.server.provider = kind
            let files = try await JellyfinProvider(session: session, http: stub).downloadVersionItems(ids: ["i1"])
            let item = try XCTUnwrap(files.first)
            let sizes = item.versions.map(\.sizeBytes)
            XCTAssertEqual(sizes, [
                3_600_000_000, 5_200_000_000, 26_200_000_000, 9_000_000_000,
                8_000_000_000, 7_000_000_000, 946_000_000, 6_000_000_000
            ])
            XCTAssertEqual(item.versions.map { $0.sourceMetadata?.fileSizeBytes }, sizes)
            XCTAssertEqual(item.mediaInfo?.fileSizeBytes, 3_600_000_000)
            XCTAssertEqual(item.versions.map(\.id), [
                "smaller", "larger", "largest", "local", "unknown-origin", "bitrate-only", "missing-size", "ambiguous"
            ])
            XCTAssertEqual(item.versions[2].sizeLabel, "26.2 GB")
            XCTAssertNil(item.versions[2].bitrate, "An ambiguous Mb token must not become an invented bitrate.")
            XCTAssertEqual(item.versions[2].playbackMediaSourceID, "largest")
        }
    }

    func testExplicitPlaybackLoadsInventoryWithSourceLocalFacts() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for itemType in ["Movie", "Episode"] {
                let stub = StubHTTPClient()
                stub.stubPresentation("i1", kind: kind, json: """
                {"Id":"i1","Name":"Title","Type":"\(itemType)",
                 "MediaStreams":[{"Index":0,"Type":"Video","Height":1080},
                                 {"Index":1,"Type":"Audio","Language":"eng"}],
                 "MediaSources":[{"Id":"placeholder","IsRemote":true}]}
                """)
                stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
                {"PlaySessionId":"unused-metadata-id","MediaSources":[
                  {"Id":"real-4k","IsRemote":true,"Name":"4K\\n🌍 🇫🇷 🇨🇦 🇬🇧 • 💾 87,8 Go • 🔎 Source","Path":"https://media.example/opaque",
                   "MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc","Height":2160},
                                   {"Index":1,"Type":"Audio","Language":"fra"}]},
                  {"Id":"real-hd","IsRemote":true,"Name":"HD","Path":"/media/Film.mkv",
                   "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Height":1080},
                                   {"Index":1,"Type":"Audio","Language":"jpn"}]}
                ]}
                """)
                var session = makeSession()
                session.server.provider = kind
                let item = try await JellyfinProvider(session: session, http: stub).playbackItem(id: "i1")
                XCTAssertEqual(item.versions.map(\.playbackMediaSourceID), ["real-4k", "real-hd"])
                let first = try XCTUnwrap(item.versions.first)
                let last = try XCTUnwrap(item.versions.last)
                XCTAssertEqual(first.height, 2160)
                XCTAssertEqual(first.audioLanguageNames(in: Locale(identifier: "en")), ["French", "English"])
                XCTAssertEqual(last.audioLanguageNames(in: Locale(identifier: "en")), ["Japanese"])
                XCTAssertNil(first.fileName)
                XCTAssertTrue(first.isDefault)
                XCTAssertEqual(stub.sentMethods, [.get, kind == .emby ? .post : .get])
                if kind == .emby {
                    let body = try XCTUnwrap(stub.sentBodies["/Items/i1/PlaybackInfo"])
                    XCTAssertEqual(try JSONDecoder().decode([String: Bool].self, from: body),
                                   ["IsPlayback": false, "AutoOpenLiveStream": false])
                } else {
                    XCTAssertTrue(stub.sentBodies.isEmpty)
                }
                XCTAssertEqual(stub.sentPaths, [kind == .emby ? "/Users/u1/Items/i1" : "/Users/u1/Items", "/Items/i1/PlaybackInfo"])
                XCTAssertEqual(stub.playbackTimeoutPaths, kind == .jellyfin ? ["/Items/i1/PlaybackInfo"] : [])
                XCTAssertEqual(stub.queryItems(forPathSuffix: "/PlaybackInfo"), [.init(name: "UserId", value: "u1")])
                XCTAssertNotNil(stub.sentHeaders.last?["Authorization"])
            }
        }
    }

    func testAutomaticSelectionDoesNotPromoteSparseBitrateOverInspectedTracks() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("i1", json: #"{"Id":"i1","Type":"Movie","Etag":"r1"}"#)
        let inventory = """
        {"MediaSources":[
          {"Id":"estimate","Bitrate":110000000,"MediaStreams":[
            {"Index":0,"Type":"Video","Height":2160,"Codec":"hevc"},
            {"Index":1,"Type":"Audio","Codec":"aac"}]},
          {"Id":"inspected","Bitrate":80000000,"MediaStreams":[
            {"Index":0,"Type":"Video","Height":2160,"Codec":"hevc","RealFrameRate":24},
            {"Index":1,"Type":"Audio","Codec":"aac","SampleRate":48000}]}
        ]}
        """
        stub.stubSequence(pathSuffix: "/Items/i1/PlaybackInfo", jsons: [
            inventory,
            #"{"MediaSources":[{"Id":"estimate","SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc"}]}]}"#
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        try await provider.preparePlaybackInventory(id: "i1", kind: .movie)
        let item = try await provider.playbackItem(id: "i1")
        XCTAssertEqual(item.versions.map(\.id), ["estimate", "inspected"])
        XCTAssertEqual(item.versions.first?.bitrate, 110_000_000)
        XCTAssertEqual(item.versions.recommendedSelection(for: .default)?.id, "inspected")
        let explicit = try await provider.playbackInfo(for: "i1", mediaSourceID: "estimate", forceTranscode: false)
        XCTAssertEqual(explicit.audioSourceID, "estimate")
    }

    func testAllSparseVersionsKeepTheirBitrateRanking() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("i1", json: #"{"Id":"i1","Type":"Episode"}"#)
        stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
        {"MediaSources":[
          {"Id":"a","Bitrate":20000000,"MediaStreams":[{"Index":0,"Type":"Video","Height":1080,"Codec":"h264"}]},
          {"Id":"b","Bitrate":40000000,"MediaStreams":[{"Index":0,"Type":"Video","Height":1080,"Codec":"h264"}]}
        ]}
        """)
        let item = try await JellyfinProvider(session: makeSession(), http: stub).playbackItem(id: "i1")
        XCTAssertEqual(item.versions.recommendedSelection(for: .default)?.id, "b")
    }

    func testFullPlayAccessDoesNotProveAStreamPointerHasAFile() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("i1", json: """
        {"Id":"i1","Type":"Movie","Etag":"r1","Path":"/library/Film.STRM","LocationType":"FileSystem","PlayAccess":"Full"}
        """)
        stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: #"{"MediaSources":[{"Id":"actual"}]}"#)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let item = try await provider.item(id: "i1")
        guard case let .streamPointer(revision) = item.filePresentationEvidence else {
            return XCTFail("A catalog pointer must not count as a playable file.")
        }
        XCTAssertEqual(stub.sentPaths, ["/Users/u1/Items"])
        let confirmed = try await provider.playbackItem(id: "i1")
        XCTAssertEqual(confirmed.filePresentationEvidence, .resolved(try XCTUnwrap(revision)))
        XCTAssertTrue(confirmed.versions.isEmpty, "One playable source needs no version picker.")
        XCTAssertTrue(stub.sentPaths.contains("/Items/i1/PlaybackInfo"))
    }

    func testDetailPreparationSharesInventoryWithVersionsAndPlayButNotNegotiation() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("i1", json: #"{"Id":"i1","Type":"Episode","Etag":"r1"}"#)
        stub.stubSequence(pathSuffix: "/Items/i1/PlaybackInfo", jsons: [
            #"{"MediaSources":[{"Id":"a"},{"Id":"b"}]}"#,
            #"{"PlaySessionId":"fresh","MediaSources":[{"Id":"b","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"}]}]}"#
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        try await provider.preparePlaybackInventory(id: "i1", kind: .episode)
        XCTAssertEqual(stub.sentPaths, ["/Users/u1/Items", "/Items/i1/PlaybackInfo"])
        let picker = try await provider.playbackItem(id: "i1")
        let play = try await provider.playbackItem(id: "i1")
        XCTAssertEqual(picker.versions.map(\.id), ["a", "b"])
        XCTAssertEqual(play.versions, picker.versions)
        let decision = try await provider.playbackInfo(for: "i1", mediaSourceID: "b", forceTranscode: false)
        XCTAssertEqual(decision.playSessionID, "fresh")
        XCTAssertEqual(decision.audioSourceID, "b")
        XCTAssertEqual(stub.sentMethods, [.get, .get, .get, .get, .post])
    }

    func testPreparedFileMatchesTheOneNegotiatedForPlay() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("i1", json: #"{"Id":"i1","Type":"Movie","Etag":"r1"}"#)
        stub.stubSequence(pathSuffix: "/Items/i1/PlaybackInfo", jsons: [
            #"{"MediaSources":[{"Id":"a","Container":"mov,mp4"},{"Id":"b","Container":"mkv","ETag":"file"},{"Id":"c","Container":"iso"}]}"#,
            #"{"PlaySessionId":"fresh","MediaSources":[{"Id":"b","Container":"mkv","ETag":"file","SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"}]}]}"#
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let prepared = try await provider.preparePlaybackInventory(id: "i1", kind: .movie)
        let inventory = try XCTUnwrap(prepared)
        XCTAssertNil(inventory.originalFileLocator(for: "a"))
        XCTAssertNil(inventory.originalFileLocator(for: "c"))
        _ = try await provider.playbackItem(id: "i1")
        let request = try await provider.playbackInfo(for: "i1", mediaSourceID: "b", forceTranscode: false)
        guard case .authenticatedHTTP(let played) = request.playbackSource else { return XCTFail("Expected a server file") }
        let file = try XCTUnwrap(inventory.originalFileLocator(for: "b"))
        XCTAssertEqual(file.resource, played.resource)
        XCTAssertEqual(file.deliveryMode, played.deliveryMode)
        XCTAssertEqual(file.credentialRevision, played.credentialRevision)
        XCTAssertNil(file.playSessionID)
    }

    func testPreparationSkipsIneligibleCatalogRecordsAndNeverUsesAChangedRevision() async throws {
        let stub = StubHTTPClient()
        let movie = #"{"Items":[{"Id":"i1","Type":"Movie","Etag":"r1"}]}"#
        stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
            #"{"Items":[{"Id":"i1","Type":"Movie"}]}"#,
            #"{"Items":[{"Id":"i1","Type":"Movie","Etag":"r1","PlayAccess":"None"}]}"#,
            #"{"Items":[{"Id":"i1","Type":"Movie","Etag":"r1","Path":"/film.mkv","Container":"mkv","LocationType":"FileSystem","VideoType":"VideoFile","Width":1920,"Height":1080}]}"#,
            movie, movie.replacingOccurrences(of: "r1", with: "r2")
        ])
        stub.stubSequence(pathSuffix: "/Items/i1/PlaybackInfo", jsons: [
            #"{"MediaSources":[{"Id":"a"},{"Id":"b"}]}"#,
            #"{"MediaSources":[{"Id":"c"},{"Id":"d"}]}"#
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        try await provider.preparePlaybackInventory(id: "i1", kind: .series)
        XCTAssertTrue(stub.sentPaths.isEmpty)
        for _ in 0..<3 { try await provider.preparePlaybackInventory(id: "i1", kind: .movie) }
        XCTAssertTrue(stub.playbackTimeoutPaths.isEmpty)
        try await provider.preparePlaybackInventory(id: "i1", kind: .movie)
        let play = try await provider.playbackItem(id: "i1")
        XCTAssertEqual(play.versions.map(\.id), ["c", "d"])
        XCTAssertEqual(stub.playbackTimeoutPaths.count, 2)
    }

    func testVersionToPlayReusesOnlyFileFactsAndNegotiatesTheSelectedFile() async throws {
        let stub = StubHTTPClient()
        let catalog = #"{"Items":[{"Id":"i1","Type":"Movie","Etag":"r1","Name":"Film","Chapters":[{"Name":"First","StartPositionTicks":0}],"UserData":{"PlaybackPositionTicks":10000000}}]}"#
        stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
            catalog, catalog.replacingOccurrences(of: "10000000", with: "50000000"), catalog
        ])
        let inventory = #"{"MediaSources":[{"Id":"a"},{"Id":"b"}]}"#
        let decision = """
        {"PlaySessionId":"fresh","MediaSources":[{"Id":"b","Container":"mp4","SupportsDirectPlay":true,
          "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"},{"Index":1,"Type":"Audio","Codec":"aac"}]}]}
        """
        stub.stubSequence(pathSuffix: "/Items/i1/PlaybackInfo", jsons: [inventory, decision, inventory])
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let picker = try await provider.playbackItem(id: "i1")
        let play = try await provider.playbackItem(id: "i1")
        XCTAssertEqual(picker.versions.map(\.id), ["a", "b"])
        XCTAssertEqual(play.versions, picker.versions)
        let request = try await provider.playbackInfo(for: "i1", mediaSourceID: "b", forceTranscode: false)
        XCTAssertEqual(request.playSessionID, "fresh")
        XCTAssertEqual(request.audioSourceID, "b")
        XCTAssertEqual(request.startPosition, 5)
        XCTAssertEqual(request.item.versions, picker.versions)
        XCTAssertEqual(request.chapters.count, 1)
        XCTAssertEqual(stub.sentMethods, [.get, .get, .get, .post])
        XCTAssertEqual(stub.playbackTimeoutPaths, Array(repeating: "/Items/i1/PlaybackInfo", count: 2))
        let fields = try XCTUnwrap(stub.sentQueryItems.first?.first { $0.name == "Fields" }?.value)
        XCTAssertTrue(fields.contains("Chapters") && fields.contains("Trickplay"))
        XCTAssertFalse(fields.contains("MediaSources"))
        _ = try await provider.playbackItem(id: "i1")
        XCTAssertEqual(stub.playbackTimeoutPaths.count, 3)
    }

    func testChangedOrMissingRevisionRequiresNewInventory() async throws {
        for revision in [#""r2""#, "null"] {
            let stub = StubHTTPClient()
            let catalog = #"{"Items":[{"Id":"i1","Type":"Movie","Etag":\#(revision)}]}"#
            stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
                catalog.replacingOccurrences(of: "r2", with: "r1"), catalog
            ])
            stub.stubSequence(pathSuffix: "/Items/i1/PlaybackInfo", jsons: [
                #"{"MediaSources":[{"Id":"a"},{"Id":"b"}]}"#,
                #"{"MediaSources":[{"Id":"c"},{"Id":"d"}]}"#
            ])
            let provider = JellyfinProvider(session: makeSession(), http: stub)
            _ = try await provider.playbackItem(id: "i1")
            let refreshed = try await provider.playbackItem(id: "i1")
            XCTAssertEqual(refreshed.versions.map(\.id), ["c", "d"])
        }
    }

    func testInventoryFailurePreservesPlayableDetailWithoutInventingVersions() async throws {
        for json in [
            #"{"MediaSources":[]}"#, #"{"MediaSources":[{"Id":"same"},{"Id":"same"}]}"#,
            #"{"MediaSources":[{}]}"#, #"{"MediaSources":[{"Id":"  "}]}"#,
            #"{"MediaSources":[],"ErrorCode":"NoCompatibleStream"}"#
        ] {
            let stub = StubHTTPClient()
            stub.stubPresentation("i1", json: #"{"Id":"i1","Name":"Title","Type":"Movie"}"#)
            stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: json)
            let item = try await JellyfinProvider(session: makeSession(), http: stub).item(id: "i1")
            XCTAssertEqual(item.id, "i1")
            XCTAssertTrue(item.versions.isEmpty)
            XCTAssertEqual(stub.sentPaths, ["/Users/u1/Items"])
        }
    }

    func testPlaybackInventoryFailureNeverFallsBackToPlaceholderMetadata() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for json in [
                #"{"MediaSources":[]}"#, #"{"MediaSources":[{"Id":"same"},{"Id":"same"}]}"#,
                #"{"MediaSources":[{}]}"#, #"{"MediaSources":[{"Id":"  "}]}"#,
                #"{"MediaSources":[],"ErrorCode":"NoCompatibleStream"}"#
            ] {
                let stub = StubHTTPClient()
                stub.stubPresentation("i1", kind: kind, json:
                    #"{"Id":"i1","Name":"Title","Type":"Movie","MediaSources":[{"Id":"placeholder","IsRemote":true}]}"#)
                stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: json)
                var session = makeSession()
                session.server.provider = kind
                let provider: any MediaProvider = JellyfinProvider(session: session, http: stub)
                do {
                    _ = try await provider.playbackItem(id: "i1")
                    XCTFail("A failed or malformed inventory must block playback.")
                } catch let error as AppError {
                    XCTAssertEqual(error, .invalidResponse)
                } catch let error as StreamingQualityError {
                    XCTAssertEqual(error, .noCompatibleStream)
                }
                XCTAssertEqual(stub.sentMethods, [.get, kind == .emby ? .post : .get])
            }
        }
    }

    func testPlaybackResolvesInventoryRegardlessOfCachedCountOrRemoteFlag() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for sources in [
                "null", "[]", #"[{"Id":"placeholder","IsRemote":true}]"#,
                #"[{"Id":"placeholder"}]"#, #"[{"Id":"placeholder","IsRemote":false}]"#,
                #"[{"Id":"cached-hd"},{"Id":"cached-sd"}]"#
            ] {
                let stub = StubHTTPClient()
                stub.stubPresentation("i1", kind: kind, json:
                    #"{"Id":"i1","Name":"Title","Type":"Episode","MediaSources":\#(sources)}"#)
                stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json:
                    #"{"MediaSources":[{"Id":"4k"},{"Id":"hd"}]}"#)
                var session = makeSession()
                session.server.provider = kind
                let provider: any MediaProvider = JellyfinProvider(session: session, http: stub)
                let item = try await provider.playbackItem(id: "i1")
                XCTAssertEqual(item.versions.map(\.playbackMediaSourceID), ["4k", "hd"])
                XCTAssertEqual(stub.sentMethods, [.get, kind == .emby ? .post : .get])
                XCTAssertEqual(stub.queryItems(forPathSuffix: "/PlaybackInfo"), [.init(name: "UserId", value: "u1")])
            }
        }
    }

    func testUnavailableBridgePlaceholderCannotCountAsAConfirmedSingleFile() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for itemType in ["Movie", "Episode"] {
                let stub = StubHTTPClient()
                stub.stubPresentation("i1", kind: kind, json:
                    #"{"Id":"i1","Name":"Title","Type":"\#(itemType)"}"#)
                stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
                {"MediaSources":[{"Id":"i1","IsRemote":true,"Name":"No streams · Unavailable",
                "Container":"mkv","SupportsDirectPlay":true,
                "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"},{"Index":1,"Type":"Audio","Codec":"ac3"}]}]}
                """)
                var session = makeSession()
                session.server.provider = kind
                do {
                    _ = try await JellyfinProvider(session: session, http: stub).playbackItem(id: "i1")
                    XCTFail("An unavailable-source placeholder must not open a player.")
                } catch {
                    XCTAssertEqual(error as? StreamingQualityError, .noStreams)
                }
                XCTAssertEqual(stub.sentMethods, [.get, kind == .emby ? .post : .get])
            }
        }
    }

    func testHeroPreparationReportsUnavailableMoviePointersEvenWithoutARevision() async throws {
        for revision in ["null", #""r1""#] {
            let stub = StubHTTPClient()
            stub.stubPresentation("i1", json: #"{"Id":"i1","Type":"Movie","Path":"/movie.strm","Etag":\#(revision)}"#)
            stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
            {"MediaSources":[{"Id":"i1","Name":"No streams found","Path":"/videos/no-streams",
              "Protocol":"File","Container":"mp4","Bitrate":100,"SupportsDirectPlay":true,
              "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360}]}]}
            """)
            let provider = JellyfinProvider(session: makeSession(), http: stub)
            do {
                _ = try await provider.preparePlaybackInventory(id: "i1", kind: .movie)
                XCTFail("A placeholder must reach the hero as unavailable")
            } catch StreamingQualityError.noStreams {}
            XCTAssertEqual(stub.sentMethods, [.get, .get])
        }
    }

    func testNoStreamsClipIsNotOfferedAsAFile() async throws {
        for path in ["/videos/no-streams", "/remux/i1"] {
            let stub = StubHTTPClient()
            stub.stubPresentation("i1", json: #"{"Id":"i1","Name":"Title","Type":"Episode"}"#)
            stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
            {"PlaySessionId":"refused","MediaSources":[{"Id":"i1","Name":"No streams found","Path":"\(path)",
            "Protocol":"File","Container":"mp4","Bitrate":100,"SupportsDirectPlay":true,
            "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360}]}]}
            """)
            do {
                _ = try await JellyfinProvider(session: makeSession(), http: stub).playbackItem(id: "i1")
                XCTFail("A stand-in clip must not open a player.")
            } catch {
                XCTAssertEqual(error as? StreamingQualityError, .noStreams)
            }
        }
    }

    func testPlaceholderRecognitionDoesNotRejectRealFilesOrUnrelatedNames() async throws {
        for source in [
            #"{"Id":"i1","IsRemote":false,"Name":"No streams · Unavailable"}"#,
            #"{"Id":"file","IsRemote":true,"Name":"No streams · Unavailable"}"#,
            #"{"Id":"i1","IsRemote":true,"Name":"No streams documentary"}"#,
            #"{"Id":"i1","Name":"No streams found","Path":"/media/No streams found.mkv"}"#
        ] {
            let stub = StubHTTPClient()
            stub.stubPresentation("i1", json: #"{"Id":"i1","Name":"Title","Type":"Movie"}"#)
            stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: #"{"MediaSources":[\#(source)]}"#)
            let item = try await JellyfinProvider(session: makeSession(), http: stub).playbackItem(id: "i1")
            XCTAssertTrue(item.versions.isEmpty)
        }
    }

    func testPlaybackAcceptsConfirmedSingleFileWithoutKeepingCachedVersions() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stubPresentation("i1", kind: kind, json:
                #"{"Id":"i1","Name":"Title","Type":"Movie","MediaSources":[{"Id":"old-one"},{"Id":"old-two"}]}"#)
            stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json:
                #"{"MediaSources":[{"Id":"only-file","IsRemote":false,"MediaStreams":[{"Index":0,"Type":"Video","VideoRangeType":"HDR10"}]}]}"#)
            var session = makeSession()
            session.server.provider = kind
            let provider: any MediaProvider = JellyfinProvider(session: session, http: stub)
            let item = try await provider.playbackItem(id: "i1")
            XCTAssertTrue(item.versions.isEmpty, "A confirmed single file needs no version picker.")
            if kind == .jellyfin { XCTAssertEqual(item.technicalBadges.map(\.label), ["HDR10"]) }
            XCTAssertEqual(stub.sentMethods, [.get, kind == .emby ? .post : .get])
        }
    }

    func testUnsupportedPlaybackInventoryAndCancellationBothPropagate() async throws {
        for cancelled in [false, true] {
            let provider = JellyfinProvider(
                session: makeSession(), http: InventoryFailureHTTP(cancelled: cancelled), playbackRequests: .init()
            )
            do {
                _ = try await provider.playbackItem(id: "i1")
                XCTFail("Read-only discovery failure must not start playback.")
            } catch let error as AppError {
                XCTAssertEqual(error, cancelled ? .cancelled : .notFound)
            }
        }
    }

    func testPassiveDetailsNeverRequestPlaybackInventory() async throws {
        for type in ["Movie", "Episode"] {
            let stub = StubHTTPClient()
            stub.stubPresentation("i1", json:
                #"{"Id":"i1","Name":"Title","Type":"\#(type)","Width":3840,"Height":2160,"UserData":{"PlaybackPositionTicks":50000000}}"#)
            let item = try await JellyfinProvider(session: makeSession(), http: stub).item(id: "i1")
            XCTAssertEqual(stub.sentPaths, ["/Users/u1/Items"])
            let query = try XCTUnwrap(stub.sentQueryItems.first)
            let fields = Set(try XCTUnwrap(query.first { $0.name == "Fields" }?.value).components(separatedBy: ","))
            XCTAssertTrue(fields.isDisjoint(with: ["MediaStreams", "MediaSources", "Chapters", "Trickplay"]))
            XCTAssertTrue(Set(["ChildCount", "People", "ProviderIds", "Genres", "Width", "Height"]).isSubset(of: fields))
            XCTAssertTrue(query.contains(.init(name: "ImageTypeLimit", value: "4")))
            XCTAssertEqual(item.resumePosition, 5)
            XCTAssertEqual(item.technicalBadges.map(\.label), ["4K"])
            XCTAssertTrue(item.versions.isEmpty)
        }
    }

    func testMissingAndMismatchedProjectedItemNeverFallBackToFullDetail() async throws {
        for (rows, expected) in [("[]", AppError.notFound), (#"[{"Id":"other"}]"#, .invalidResponse),
                                 (#"[{"Id":"i1"},{"Id":"i1"}]"#, .invalidResponse)] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Users/u1/Items", json: #"{"Items":\#(rows)}"#)
            do {
                _ = try await JellyfinProvider(session: makeSession(), http: stub).item(id: "i1")
                XCTFail("Unverified detail should not be displayed.")
            } catch { XCTAssertEqual(error as? AppError, expected) }
            XCTAssertEqual(stub.sentPaths, ["/Users/u1/Items"])
        }
    }

    func testOnlyIndexedSingleLocalFileReadsItsPrimaryStreams() async throws {
        let streams = #"[{"Index":0,"Type":"Video","Width":3840,"Height":2160,"VideoRangeType":"HDR10"},{"Index":1,"Type":"Audio","Codec":"eac3","Profile":"JOC","Channels":6}]"#
        for (path, extra, native) in [
            ("/library/movie.mkv", "", true), ("/library/movie.STRM", "", false),
            ("https://example.invalid/movie.mkv", "", false), ("movie.mkv", "", false),
            ("/library/movie.mkv", #","MediaSourceCount":2"#, false),
            ("/library/movie.mkv", #","SourceType":"Channel""#, false)
        ] {
            let stub = StubHTTPClient()
            let fields = #""Id":"i1","Type":"Episode","Path":"\#(path)","LocationType":"FileSystem","VideoType":"VideoFile","Container":"mkv","Width":3840,"Height":2160,"Etag":"r"\#(extra)"#
            stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
                #"{"Items":[{\#(fields)}]}"#, #"{"Items":[{\#(fields),"MediaStreams":\#(streams)}]}"#
            ])
            let item = try await JellyfinProvider(session: makeSession(), http: stub).item(id: "i1")
            XCTAssertEqual(stub.sentPaths, Array(repeating: "/Users/u1/Items", count: native ? 2 : 1))
            let projections = stub.sentQueryItems.compactMap { $0.first { $0.name == "Fields" }?.value }
            XCTAssertFalse(projections.contains { $0.contains("MediaSources") })
            XCTAssertEqual(projections.filter { $0.contains("MediaStreams") }.count, native ? 1 : 0)
            XCTAssertEqual(item.technicalBadges.map(\.label), native ? ["4K", "HDR10", "Dolby Digital+", "Dolby Atmos"] : ["4K"])
        }
    }

    func testExplicitEpisodeFactsSurviveLightReadsOnlyForSameViewerAndRevision() async throws {
        let stub = StubHTTPClient()
        let catalog = #""Id":"i1","Type":"Episode","Etag":"r1""#
        let sparse = #"{"Items":[{\#(catalog),"UserData":{"PlaybackPositionTicks":50000000}}]}"#
        stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [sparse, sparse, sparse, sparse.replacingOccurrences(of: "r1", with: "r2")])
        stub.stub(pathSuffix: "/Items/i1/PlaybackInfo", json: """
        {"MediaSources":[{"Id":"hdr","MediaStreams":[{"Index":0,"Type":"Video","VideoRangeType":"HDR10"},
          {"Index":1,"Type":"Audio","Codec":"eac3","Profile":"JOC"}]},
          {"Id":"sdr","MediaStreams":[{"Index":0,"Type":"Video","VideoRangeType":"SDR"}]}]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        _ = try await provider.playbackItem(id: "i1")
        let revisit = try await provider.item(id: "i1")
        XCTAssertEqual(revisit.versions.map(\.id), ["hdr", "sdr"])
        XCTAssertTrue(try XCTUnwrap(revisit.versions.first { $0.id == "hdr" }).technicalBadges.map(\.label).contains("Dolby Atmos"))
        XCTAssertEqual(revisit.versions.first { $0.id == "sdr" }?.technicalBadges.map(\.label), ["SDR"])
        XCTAssertEqual(revisit.resumePosition, 5)
        let other = try await JellyfinProvider(session: makeSession(), accountID: "other", http: stub).item(id: "i1")
        XCTAssertTrue(other.versions.isEmpty)
        let replaced = try await provider.item(id: "i1")
        XCTAssertTrue(replaced.versions.isEmpty)
        XCTAssertEqual(Array(stub.sentPaths.suffix(3)), Array(repeating: "/Users/u1/Items", count: 3))
    }

    func testBrowsingDoesNotContactUnsupportedOrCancelledInventory() async throws {
        for cancelled in [false, true] {
            let provider = JellyfinProvider(session: makeSession(), http: InventoryFailureHTTP(cancelled: cancelled))
            let item = try await provider.item(id: "i1")
            XCTAssertTrue(item.versions.isEmpty)
            XCTAssertEqual(item.id, "i1")
        }
    }

    private struct InventoryFailureHTTP: HTTPClient {
        let cancelled: Bool
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            if endpoint.path.hasSuffix("/PlaybackInfo") {
                throw cancelled ? AppError.cancelled : AppError.notFound
            }
            return (
                Data((endpoint.path.hasSuffix("/Items")
                      ? #"{"Items":[{"Id":"i1","Name":"Title","Type":"Movie"}]}"#
                      : #"{"Id":"i1","Name":"Title","Type":"Movie","MediaSources":[{"Id":"placeholder","IsRemote":true}]}"#).utf8),
                HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path),
                                statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
    }

    func testDownloadMapsMultipleMediaSourcesToVersions() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("i1", json: """
        {"Id":"i1","Name":"Movie","Type":"Movie",
         "UserData":{"IsFavorite":true},
         "MediaSources":[
           {"Id":"src4k","Name":"4K Remux","Path":"/media/Movie.Extended.mkv",
            "Size":42000000000,"Bitrate":80000000,"RunTimeTicks":72000000000,
            "MediaStreams":[
              {"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,"BitDepth":10,"VideoRangeType":"DOVI"},
              {"Index":1,"Type":"Audio","Codec":"aac","Channels":2,"Language":"fra"},
              {"Index":2,"Type":"Audio","Codec":"truehd","Channels":8,"Profile":"Dolby Atmos","Language":"eng","IsDefault":true},
              {"Index":3,"Type":"Subtitle","Language":"jpn"}]},
           {"Id":"src1080","Name":"1080p","Size":9000000000,
            "MediaStreams":[
              {"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080,"VideoRangeType":"SDR"},
              {"Index":1,"Type":"Audio","Codec":"aac","Channels":2}]}
         ]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let files = try await provider.downloadVersionItems(ids: ["i1"])
        let item = try XCTUnwrap(files.first)
        let fields = try XCTUnwrap(stub.sentQueryItems.first?.first { $0.name == "Fields" }?.value)
        XCTAssertTrue(fields.contains("MediaSources"))
        XCTAssertTrue(fields.contains("MediaStreams"))
        XCTAssertTrue(item.hasMultipleVersions)
        XCTAssertEqual(item.versions.map(\.id), ["src4k", "src1080"])
        XCTAssertTrue(item.isFavorite)

        let uhd = item.versions[0]
        XCTAssertEqual(uhd.height, 2160)
        XCTAssertEqual(uhd.videoCodec, "hevc")
        XCTAssertEqual(uhd.hdrLabel, "Dolby Vision")
        XCTAssertEqual(uhd.audioLabel, "Dolby Atmos")
        XCTAssertEqual(uhd.audioFormatLabel, "Dolby TrueHD + Dolby Atmos + 7.1")
        XCTAssertEqual(uhd.audioLanguageNames(in: Locale(identifier: "en_US")), ["French", "English"])
        XCTAssertEqual(uhd.sourceMetadata?.video?.bitDepth, 10)
        XCTAssertEqual(uhd.fileName, "Movie.Extended.mkv")
        XCTAssertEqual(uhd.bitrateLabel, "80 Mbps")
        XCTAssertEqual(uhd.duration, 7200)
        XCTAssertTrue(uhd.isDefault)

        let hd = item.versions[1]
        XCTAssertEqual(hd.resolutionLabel, "1080p")
        XCTAssertEqual(hd.videoCodec, "h264")
        XCTAssertFalse(hd.isDefault)
        XCTAssertTrue(hd.audioLanguageNames().isEmpty, "Language facts must not leak between files.")
        XCTAssertEqual(hd.audioFormatLabel, "AAC Stereo")
    }

    func testSingleMediaSourceProducesNoVersionPicker() async throws {
        let stub = StubHTTPClient()
        stub.stubPresentation("i2", json: """
        {"Id":"i2","Name":"Solo","Type":"Movie",
         "MediaSources":[{"Id":"only","MediaStreams":[
           {"Index":0,"Type":"Video","Codec":"h264","Height":1080}]}]}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let files = try await provider.downloadVersionItems(ids: ["i2"])
        let item = try XCTUnwrap(files.first)
        XCTAssertFalse(item.hasMultipleVersions)
        XCTAssertEqual(item.versions, [])
        XCTAssertEqual(stub.sentPaths, ["/Users/u1/Items"], "A download must not negotiate playback.")
    }

    func testFilenameHintOnlyChangesTheDisplayFilename() throws {
        let path = "https://media.example/stream?file_name=Film%20%26%20Friends.Extended.REMUX.mkv&id=tt123&media_type=movie"
        let sources = try JSONDecoder.plozz.decode([MediaSourceInfo].self, from: Data("""
        [
          {"Id":"remote","Name":"4K Remux","Path":"\(path)"},
          {"Id":"local","Path":"/movies/Film.mkv"}
        ]
        """.utf8))
        let versions = JellyfinProvider.versions(from: sources)
        XCTAssertEqual(versions[0].fileName, "Film & Friends.Extended.REMUX.mkv")
        XCTAssertEqual(versions[0].sourceMetadata?.fileName, versions[0].fileName)
        XCTAssertEqual(MediaVersion.PickerPresentation(versions[0]).releaseName, versions[0].fileName)
        XCTAssertEqual(versions[0].playbackMediaSourceID, "remote")
        XCTAssertEqual(sources[0].Path, path)
        XCTAssertEqual(versions[1].fileName, "Film.mkv")
    }

    func testOpaqueSourcePathKeepsServerLabelAndIdentity() throws {
        let path = "https://media.example/stream?source_name=Hidden.Extended.mkv&token=fixture"
        let sources = try JSONDecoder.plozz.decode([MediaSourceInfo].self, from: Data("""
        [
          {"Id":"remote","Name":"Server copy","Path":"\(path)","MediaStreams":[
            {"Index":0,"Type":"Video","Codec":"hevc","Height":2160}
          ]},
          {"Id":"local","Path":"/movies/Film.mkv"}
        ]
        """.utf8))
        let versions = JellyfinProvider.versions(from: sources)
        XCTAssertNil(versions[0].fileName)
        XCTAssertNil(versions[0].sourceMetadata?.fileName)
        XCTAssertEqual(versions[0].resolutionLabel, "4K")
        XCTAssertEqual(MediaVersion.PickerPresentation(versions[0]).releaseName, "Server copy")
        XCTAssertNil(versions[0].editionLabel)
        XCTAssertEqual(versions[0].playbackMediaSourceID, "remote")
        XCTAssertEqual(sources[0].Path, path)
    }

    func testSignedPathComponentUsesReadableSourceDescriptionWithoutChangingPlaybackIdentity() throws {
        let token = String(repeating: "Ab7_xQ4-", count: 20) + "." + String(repeating: "Cd8_Rs5-", count: 6)
        let path = "https://media.example/stream/\(token)"
        let sources = try JSONDecoder.plozz.decode([MediaSourceInfo].self, from: Data("""
        [
          {"Id":"remote","IsRemote":true,"Name":"1080p\\n📁 Episode.S02E01.1080p.WEB-DL.mkv","Path":"\(path)",
           "Size":3700000000,"MediaStreams":[
             {"Index":0,"Type":"Video","Codec":"h264","Height":1080},
             {"Index":1,"Type":"Audio","Codec":"aac","Channels":2}
           ]},
          {"Id":"local","Path":"/movies/Film.mkv"}
        ]
        """.utf8))
        let versions = JellyfinProvider.versions(from: sources)
        XCTAssertNil(versions[0].fileName)
        XCTAssertNil(versions[0].sourceMetadata?.fileName)
        XCTAssertEqual(MediaVersion.PickerPresentation(versions[0]).releaseName, "Episode.S02E01.1080p.WEB-DL.mkv")
        XCTAssertEqual(versions[0].resolutionLabel, "1080p")
        XCTAssertEqual(versions[0].audioFormatLabel, "AAC Stereo")
        XCTAssertEqual(versions[0].sizeBytes, 3_700_000_000)
        XCTAssertEqual(versions[0].playbackMediaSourceID, "remote")
        XCTAssertEqual(sources[0].Path, path)
        XCTAssertEqual(versions[1].fileName, "Film.mkv")
    }

    func testPartialRatingDescriptionKeepsReleaseTitleAndReadableWebDAVFilename() throws {
        let paths = [
            "https://media.example/stream/" + String(repeating: "Ab7_xQ4-", count: 20),
            "https://media.example/dav/Example.S02E07.2160p.WEB-DL.mkv"
        ]
        let sources = try JSONDecoder.plozz.decode([MediaSourceInfo].self, from: Data("""
        [
          {"Id":"remote","IsRemote":true,"Name":"4K ●●◐\\n[SRC] ⚡ · Example S02 · E07\\nLanguages: English",
           "Path":"\(paths[0])","Size":10900000000,"MediaStreams":[
             {"Index":0,"Type":"Video","Codec":"hevc","Height":2160},
             {"Index":1,"Type":"Audio","Codec":"eac3","Channels":6,"Language":"eng"}]},
          {"Id":"webdav","IsRemote":true,"Name":"4K ●●◐\\n[SRC] ⚡ · Example S02 · E07\\nLanguages: French",
           "Path":"\(paths[1])","MediaStreams":[
             {"Index":0,"Type":"Video","Codec":"hevc","Height":2160},
             {"Index":1,"Type":"Audio","Language":"fra"}]}
        ]
        """.utf8))
        let versions = JellyfinProvider.versions(from: sources)
        let rows = versions.map { MediaVersion.PickerPresentation($0, locale: Locale(identifier: "en_US")) }
        XCTAssertEqual(rows.map(\.releaseName), ["Example S02 · E07", "Example.S02E07.2160p.WEB-DL.mkv"])
        XCTAssertEqual(rows.map(\.audioLanguages), [["English"], ["French"]])
        XCTAssertEqual(rows[0].summaryWithoutBadges, "10.9 GB")
        XCTAssertTrue(rows[1].summaryWithoutBadges?.contains("WEB-DL") == true)
        XCTAssertEqual(versions.map(\.playbackMediaSourceID), ["remote", "webdav"])
        XCTAssertEqual(sources.map(\.Path), paths)
    }

    // MARK: - Feature B: Favorites-backed watchlist

    func testSetWatchlistedPostsFavorite() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/FavoriteItems/i1", json: "{}")
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        try await provider.setWatchlisted(true, item: MediaItem(id: "i1", title: "M", kind: .movie))
        XCTAssertEqual(stub.method(forPathSuffix: "/Users/u1/FavoriteItems/i1"), .post)

        try await provider.setWatchlisted(false, item: MediaItem(id: "i1", title: "M", kind: .movie))
        XCTAssertEqual(stub.method(forPathSuffix: "/Users/u1/FavoriteItems/i1"), .delete)
    }

    func testWatchlistFetchesFavoriteItems() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items", json: """
        {"Items":[{"Id":"f1","Name":"Saved Movie","Type":"Movie","ProviderIds":{"Tmdb":"11"}}],"TotalRecordCount":1}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let saved = try await provider.watchlist()
        XCTAssertEqual(saved.map(\.title), ["Saved Movie"])
        XCTAssertEqual(saved.first?.providerIDs["Tmdb"], "11")
        let query = stub.queryItems(forPathSuffix: "/Users/u1/Items")
        XCTAssertEqual(query?.first { $0.name == "Filters" }?.value, "IsFavorite")
        XCTAssertEqual(
            query?.first { $0.name == "Limit" }?.value,
            "10000",
            "Limit is a page size, not a total watchlist cap"
        )
        XCTAssertEqual(query?.first { $0.name == "StartIndex" }?.value, "0")
        XCTAssertEqual(
            query?.first { $0.name == "EnableTotalRecordCount" }?.value,
            "true"
        )
        XCTAssertNil(
            query?.first { $0.name == "SortBy" },
            "Jellyfin/Emby expose no favorite-added timestamp; DateCreated is library chronology"
        )
        let fields = query?.first { $0.name == "Fields" }?.value ?? ""
        XCTAssertTrue(
            fields.split(separator: ",").contains(where: { $0.lowercased() == "providerids" }),
            "Favorites requests must include ProviderIds so Home watchlist de-dup can match across servers"
        )
    }

    func testWatchlistPagesPastTenThousandAndPreservesServerOrder() async throws {
        let stub = StubHTTPClient()
        let firstPage = (0..<10_000).map {
            #"{"Id":"f\#($0)","Name":"Film \#($0)","Type":"Movie"}"#
        }.joined(separator: ",")
        stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
            #"{"Items":[\#(firstPage)],"TotalRecordCount":10001}"#,
            #"{"Items":[{"Id":"f10000","Name":"Film 10000","Type":"Movie"}],"TotalRecordCount":10001}"#
        ])

        let items = try await JellyfinProvider(
            session: makeSession(),
            http: stub
        ).watchlist()

        XCTAssertEqual(items.count, 10_001)
        XCTAssertEqual(items.first?.title, "Film 0")
        XCTAssertEqual(items.last?.title, "Film 10000")
        XCTAssertEqual(
            stub.sentQueryItems.compactMap {
                $0.first { $0.name == "StartIndex" }?.value
            },
            ["0", "10000"]
        )
    }

    func testJellyfinAndEmbyWatchlistQueriesPreserveReleaseDatesAndUnknownFavoriteDates() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Users/u1/Items", json: """
            {"Items":[
              {"Id":"movie","Name":"Alpha","Type":"Movie","PremiereDate":"2024-01-01T00:00:00Z","DateCreated":"2026-01-01T00:00:00Z"},
              {"Id":"show","Name":"Zulu","Type":"Series","PremiereDate":"2023-01-01T00:00:00Z"},
              {"Id":"undated","Name":"Oscar","Type":"Movie"}
            ],"TotalRecordCount":3}
            """)
            let session = UserSession(
                server: .init(id: "s", name: "Fixture", baseURL: URL(string: "http://host:8096")!, provider: kind),
                userID: "u1", userName: "Viewer", deviceID: "fixture", accessToken: "TOKEN"
            )
            let provider = JellyfinProvider(session: session, accountID: kind.rawValue, http: stub)
            let destination = try XCTUnwrap(MediaBrowserWatchlistDestination(provider: provider))
            let entries = try await destination.fetchEntries()
            XCTAssertEqual(entries.map(\.kind), [.movie, .series, .movie])
            XCTAssertTrue(entries.allSatisfy { $0.addedAt == nil })
            XCTAssertEqual(entries.first?.presentation?.releaseDate, Date(timeIntervalSince1970: 1_704_067_200))
            let items = try entries.map { entry in
                let presentation = try XCTUnwrap(entry.presentation)
                return MediaItem(id: presentation.title, title: presentation.title, kind: entry.kind,
                                 watchlistAddedAt: entry.addedAt, releaseDate: presentation.releaseDate,
                                 sourceAccountID: provider.accountID)
            }
            XCTAssertEqual(WatchlistBrowsePreferences(filter: .shows).items(from: items).map(\.title), ["Zulu"])
            XCTAssertEqual(WatchlistBrowsePreferences(filter: .movies).items(from: items).map(\.title), ["Alpha", "Oscar"])
            XCTAssertEqual(WatchlistBrowsePreferences(sort: .init(field: .releaseDate, direction: .ascending))
                .items(from: items).map(\.title), ["Zulu", "Alpha", "Oscar"])
            XCTAssertEqual(WatchlistBrowsePreferences.default.items(from: items), items)
            for entry in entries {
                let owned = await destination.resolveLibraryCopy(for: entry)
                XCTAssertEqual(owned?.source.providerKind, kind)
                XCTAssertEqual(owned?.source.accountID, provider.accountID)
                XCTAssertEqual(owned?.presentation?.releaseDate, entry.presentation?.releaseDate)
            }
        }
    }

    func testWatchlistRejectsOverlappingPages() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
            """
            {"Items":[
              {"Id":"f1","Name":"First","Type":"Movie"},
              {"Id":"f2","Name":"Second","Type":"Movie"}
            ],"TotalRecordCount":3}
            """,
            """
            {"Items":[{"Id":"f2","Name":"Repeated","Type":"Movie"}],
             "TotalRecordCount":3}
            """
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        do {
            _ = try await provider.client.favorites(userID: "u1", limit: 2)
            XCTFail("Expected overlapping pages to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testWatchlistRejectsIncompletePages() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
            """
            {"Items":[{"Id":"f1","Name":"First","Type":"Movie"}],
             "TotalRecordCount":2}
            """,
            #"{"Items":[],"TotalRecordCount":2}"#
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        do {
            _ = try await provider.client.favorites(userID: "u1", limit: 1)
            XCTFail("Expected an incomplete read to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testWatchlistRejectsChangingTotalCount() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/Users/u1/Items", jsons: [
            """
            {"Items":[{"Id":"f1","Name":"First","Type":"Movie"}],
             "TotalRecordCount":2}
            """,
            """
            {"Items":[{"Id":"f2","Name":"Second","Type":"Movie"}],
             "TotalRecordCount":3}
            """
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        do {
            _ = try await provider.client.favorites(userID: "u1", limit: 1)
            XCTFail("Expected inconsistent totals to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testDestinationFailsClosedWhenFavoriteCannotMap() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items", json: """
        {"Items":[{"Id":"episode","Name":"Unexpected","Type":"Episode"}],
         "TotalRecordCount":1}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let destination = try XCTUnwrap(
            MediaBrowserWatchlistDestination(provider: provider)
        )

        do {
            _ = try await destination.fetchEntries()
            XCTFail("Expected malformed authoritative input to fail")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    func testUniversalDestinationRequiresValidatedLocalCopyForJellyfinAndEmby() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Users/u1/FavoriteItems/i1", json: "{}")
            stub.stub(pathSuffix: "/Users/u1/FavoriteItems/i2", json: "{}")
            let session = UserSession(
                server: MediaServer(
                    id: "s",
                    name: "Home",
                    baseURL: URL(string: "http://host:8096")!,
                    provider: kind
                ),
                userID: "u1",
                userName: "Alice",
                deviceID: "d1",
                accessToken: "TOKEN"
            )
            let provider = JellyfinProvider(
                session: session,
                accountID: "\(kind.rawValue)-account",
                http: stub
            )
            let destination = try XCTUnwrap(
                MediaBrowserWatchlistDestination(provider: provider)
            )
            let alias = MediaAliasID()
            let externalOnly = WatchlistMutationTarget(
                aliasID: alias,
                kind: .movie,
                externalIDs: [
                    WatchlistExternalID(namespace: .tmdb, value: "11")!
                ]
            )!
            let unvalidatedResolution = try await destination.resolve(externalOnly)
            XCTAssertNil(unvalidatedResolution)

            let bindingKey = try XCTUnwrap(
                MediaAliasProviderBindingKey(
                    providerKind: kind,
                    accountDescriptorID: provider.accountID,
                    providerItemID: "i1"
                )
            )
            let validated = WatchlistMutationTarget(
                aliasID: alias,
                kind: .movie,
                validatedBindings: [
                    bindingKey,
                    try XCTUnwrap(MediaAliasProviderBindingKey(
                        providerKind: kind,
                        accountDescriptorID: provider.accountID,
                        providerItemID: "i2"
                    ))
                ]
            )!
            let resolution = try await destination.resolve(validated)
            let binding = try XCTUnwrap(resolution)
            XCTAssertEqual(binding.opaqueValues, ["i1", "i2"])
            try await destination.apply(.present, to: binding)
            XCTAssertEqual(
                stub.method(forPathSuffix: "/Users/u1/FavoriteItems/i1"),
                .post
            )
            XCTAssertEqual(
                stub.method(forPathSuffix: "/Users/u1/FavoriteItems/i2"),
                .post
            )
        }
    }

    // MARK: - Feature C: metadata refresh

    func testRefreshMetadataPostsFullRefresh() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Items/i1/Refresh", json: "{}")
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        try await provider.refreshMetadata(itemID: "i1")
        XCTAssertEqual(stub.method(forPathSuffix: "/Items/i1/Refresh"), .post)
        let query = stub.queryItems(forPathSuffix: "/Items/i1/Refresh")
        XCTAssertEqual(query?.first { $0.name == "ReplaceAllMetadata" }?.value, "true")
    }
}
