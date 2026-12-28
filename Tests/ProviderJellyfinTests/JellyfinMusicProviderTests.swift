import XCTest
import CoreModels
import CoreNetworking
@testable import ProviderJellyfin

final class JellyfinMusicProviderTests: XCTestCase {
    func testMusicFavoriteIsScopedToCurrentServerUserForJellyfinAndEmby() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/u1/Items/song", json: #"{"Id":"song","Type":"Audio","UserData":{"IsFavorite":true}}"#)
            http.stub(pathSuffix: "/Users/u1/FavoriteItems/song", json: "{}")
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: http)
            let favorite = try await provider.musicFeedback(for: "song")
            XCTAssertEqual(favorite, .favorite(true))
            try await provider.setMusicFeedback(.favorite(false), for: "song")
            XCTAssertEqual(http.method(forPathSuffix: "/Users/u1/FavoriteItems/song"), .delete)
            try await provider.setMusicFeedback(.favorite(true), for: "song")
            XCTAssertEqual(http.method(forPathSuffix: "/Users/u1/FavoriteItems/song"), .post)
        }
    }

    private func makeSession(provider: ProviderKind = .jellyfin) -> UserSession {
        UserSession(
            server: MediaServer(id: "s", name: "Home", baseURL: URL(string: "http://host:8096")!, provider: provider),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    func testMusicLibrariesFilterCollectionType() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Views", json: """
        {"Items":[
          {"Id":"v1","Name":"Movies","Type":"CollectionFolder","CollectionType":"movies"},
          {"Id":"v2","Name":"Tunes","Type":"CollectionFolder","CollectionType":"music"}
        ],"TotalRecordCount":2}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let libraries = try await provider.musicLibraries()
        XCTAssertEqual(libraries.count, 1)
        XCTAssertEqual(libraries[0].id, "v2")
        XCTAssertEqual(libraries[0].title, "Tunes")
    }

    func testMusicSearchScopesEveryKindButSearchesUserAudioPlaylistsOnce() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            for root in ["one", "two"] {
                let parent = URLQueryItem(name: "ParentId", value: root)
                stub.stub(pathSuffix: "/Artists", requiring: [parent, .init(name: "UserId", value: "u1")], json: """
                {"Items":[{"Id":"artist-\(root)","Type":"MusicArtist","Name":"A & B","ChildCount":3}]}
                """)
                stub.stub(pathSuffix: "/Users/u1/Items", requiring: [parent, .init(name: "IncludeItemTypes", value: "MusicAlbum")], json: """
                {"Items":[{"Id":"album-\(root)","Type":"MusicAlbum","AlbumArtist":"A & B"},
                          {"Id":"extra-\(root)","Type":"MusicAlbum"}]}
                """)
                stub.stub(pathSuffix: "/Users/u1/Items", requiring: [parent, .init(name: "IncludeItemTypes", value: "Audio")], json: """
                {"Items":[{"Id":"clip","Type":"MusicVideo"},
                          {"Id":"track-\(root)","Type":"Audio","AlbumId":"album-\(root)","Artists":["A & B"]}]}
                """)
            }
            stub.stub(pathSuffix: "/Users/u1/Items", requiring: [
                .init(name: "IncludeItemTypes", value: "Playlist"), .init(name: "MediaTypes", value: "Audio")
            ], json: """
            {"Items":[{"Id":"video","Type":"Playlist","MediaType":"Video"},
                      {"Id":"unknown","Type":"Playlist"},
                      {"Id":"list","Type":"Playlist","MediaType":"Audio","ChildCount":8}]}
            """)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
            let page = try await provider.searchMusic(query: " A & B ", limit: 2, libraryIDs: ["one", "", "one", "two"])
            XCTAssertEqual(page.artists.map(\.id), ["artist-one", "artist-two"])
            XCTAssertEqual(page.albums.map(\.id), ["album-one", "album-two"])
            XCTAssertEqual(page.tracks.map(\.albumID), ["album-one", "album-two"])
            XCTAssertEqual(page.playlists.map(\.id), ["list"])
            XCTAssertEqual(page.totalCount, 7)
            XCTAssertEqual(stub.sentPaths.count, 7)
            for query in stub.sentQueryItems {
                XCTAssertEqual(query.filter { $0.name == "SearchTerm" }.map(\.value), ["A & B"])
                XCTAssertTrue(query.contains(.init(name: "EnableTotalRecordCount", value: "false")))
                XCTAssertTrue(query.contains(.init(name: "Limit", value: "2")))
                if query.contains(.init(name: "IncludeItemTypes", value: "Playlist")) {
                    XCTAssertFalse(query.contains { $0.name == "ParentId" })
                }
            }
        }
    }

    func testPagedArtistLookupStillRequestsTotalsForFurtherPages() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Artists", requiring: [.init(name: "EnableTotalRecordCount", value: "true")],
                  json: #"{"Items":[{"Id":"a","Name":"Blue","Type":"MusicArtist"}],"TotalRecordCount":2}"#)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let page = try await provider.searchMusic("Blue", in: "library", kind: .artist, page: .init(limit: 1))
        XCTAssertTrue(page.hasMore)
    }

    func testMusicSearchDoesNotWidenEmptyScopeOrSwallowFailedLane() async throws {
        let stub = StubHTTPClient()
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let disabled = try await provider.searchMusic(query: "music", limit: 3, libraryIDs: [])
        XCTAssertEqual(disabled, MusicPage())
        XCTAssertTrue(stub.sentPaths.isEmpty)

        stub.stub(pathSuffix: "/Artists", json: #"{"Items":[]}"#)
        stub.stub(pathSuffix: "/Users/u1/Items", requiring: [.init(name: "IncludeItemTypes", value: "Audio")],
                  json: "", status: 403)
        stub.stub(pathSuffix: "/Users/u1/Items", json: #"{"Items":[]}"#)
        do {
            _ = try await provider.searchMusic(query: "music", limit: 3, libraryIDs: nil)
            XCTFail("A failed track search is not a successful empty result")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        XCTAssertFalse(stub.sentQueryItems.flatMap { $0 }.contains { $0.name == "ParentId" })
    }

    func testMusicSearchPrioritizesDenialOverConcurrentArtistFailure() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for denied in ["Audio", "Playlist"] {
                let stub = StubHTTPClient()
                stub.stub(pathSuffix: "/Artists", json: "", status: 500)
                stub.stub(pathSuffix: "/Users/u1/Items", requiring: [.init(name: "IncludeItemTypes", value: denied)],
                          json: "", status: 403)
                stub.stub(pathSuffix: "/Users/u1/Items", json: #"{"Items":[]}"#)
                let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
                do {
                    _ = try await provider.searchMusic(query: "Blue", limit: 10, libraryIDs: ["first", "second"])
                    XCTFail("A concurrent denial must revoke this account's other results")
                } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
                XCTAssertFalse(stub.sentQueryItems.flatMap { $0 }.contains(.init(name: "ParentId", value: "second")))
            }
        }
    }

    func testAlbumBrowseMapsFields() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items", json: """
        {"Items":[{"Id":"al1","Name":"Greatest Hits","Type":"MusicAlbum",
          "AlbumArtist":"The Band","ProductionYear":1999,"ChildCount":12,
          "RunTimeTicks":36000000000,"Genres":["Rock"]}],"TotalRecordCount":1}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let page = try await provider.musicItems(in: "", kind: .album, page: PageRequest(startIndex: 0, limit: 50))
        XCTAssertEqual(page.totalCount, 1)
        let album = try XCTUnwrap(page.albums.first)
        XCTAssertEqual(album.id, "al1")
        XCTAssertEqual(album.title, "Greatest Hits")
        XCTAssertEqual(album.artistName, "The Band")
        XCTAssertEqual(album.year, 1999)
        XCTAssertEqual(album.trackCount, 12)
        XCTAssertEqual(album.totalDuration ?? 0, 3600, accuracy: 0.001)
        XCTAssertEqual(album.genres, ["Rock"])
    }

    func testArtistBrowseMapsFields() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Artists", json: """
        {"Items":[{"Id":"ar1","Name":"The Band","Type":"MusicArtist",
          "ChildCount":4,"Genres":["Rock","Folk"]}],"TotalRecordCount":1}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let page = try await provider.musicItems(in: "", kind: .artist, page: PageRequest(startIndex: 0, limit: 50))
        let artist = try XCTUnwrap(page.artists.first)
        XCTAssertEqual(artist.id, "ar1")
        XCTAssertEqual(artist.name, "The Band")
        XCTAssertEqual(artist.albumCount, 4)
        XCTAssertEqual(artist.genres, ["Rock", "Folk"])
    }

    func testTrackMappingFromAlbumChildren() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/al1", json: #"{"Id":"al1","Type":"MusicAlbum"}"#)
        stub.stub(pathSuffix: "/Users/u1/Items", json: """
        {"Items":[{"Id":"t1","Name":"Opening","Type":"Audio","Album":"Greatest Hits",
          "AlbumId":"al1","Artists":["The Band"],"ArtistItems":[{"Id":"artist","Name":"The Band"}],"IndexNumber":1,"ParentIndexNumber":1,
          "RunTimeTicks":1870000000}],"TotalRecordCount":1}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let tracks = try await provider.tracks(in: "al1")
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.id, "t1")
        XCTAssertEqual(track.title, "Opening")
        XCTAssertEqual(track.albumTitle, "Greatest Hits")
        XCTAssertEqual(track.albumID, "al1")
        XCTAssertEqual(track.artistName, "The Band")
        XCTAssertEqual(track.artistID, "artist")
        XCTAssertEqual(track.trackNumber, 1)
        XCTAssertEqual(track.discNumber, 1)
        XCTAssertEqual(track.duration ?? 0, 187, accuracy: 0.001)
    }

    func testArtistAlbumsUsePerformingArtistRelationForCompilations() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Artists", json: #"{"Items":[{"Id":"singer","Name":"Singer","Type":"MusicArtist"}],"TotalRecordCount":1}"#)
            stub.stub(pathSuffix: "/Users/u1/Items",
                      requiring: [URLQueryItem(name: "ArtistIds", value: "singer")],
                      json: #"{"Items":[{"Id":"compilation","Name":"Compilation","AlbumArtist":"Various Artists","Type":"MusicAlbum"}],"TotalRecordCount":1}"#)
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
            let artists = try await provider.musicItems(in: "", kind: .artist, page: PageRequest())
            let artist = try XCTUnwrap(artists.artists.first)
            let albums = try await provider.musicItems(in: artist.id, kind: .album, page: PageRequest())
            XCTAssertEqual(albums.albums.first?.id, "compilation")
            XCTAssertEqual(albums.albums.first?.artistName, "Various Artists")
            let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/Users/u1/Items"))
            XCTAssertFalse(query.contains { $0.name == "AlbumArtistIds" || $0.name == "ParentId" })
        }
    }

    func testPlaylistPaginatesInAuthoredOrderIncludingRepeatedTracks() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/Users/u1/Items/list", json: #"{"Id":"list","Type":"Playlist"}"#)
            let firstIDs = (0..<500).map { "track-\(499 - $0)" }
            let lastIDs = ["track-499", "track-0", "last"]
            for (start, ids) in [(0, firstIDs), (500, lastIDs)] {
                let entries = ids.map { #"{"Id":"\#($0)","Name":"Song","Type":"Audio"}"# }.joined(separator: ",")
                stub.stub(pathSuffix: "/Playlists/list/Items",
                          requiring: [URLQueryItem(name: "StartIndex", value: "\(start)"),
                                      URLQueryItem(name: "Limit", value: "500")],
                          json: #"{"Items":[\#(entries)],"TotalRecordCount":503}"#)
            }
            let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
            let tracks = try await provider.tracks(in: "list")
            XCTAssertEqual(tracks.map(\.id), firstIDs + lastIDs)
            XCTAssertFalse(stub.sentPaths.contains("/Users/u1/Items"))
            XCTAssertFalse(stub.sentQueryItems.flatMap { $0 }.contains { $0.name == "SortBy" })
            XCTAssertEqual(stub.sentPaths.count, 3)
        }
    }

    func testEmptyAlbumDoesNotFallBackToPlaylist() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/empty", json: #"{"Id":"empty","Type":"MusicAlbum"}"#)
        stub.stub(pathSuffix: "/Users/u1/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        let tracks = try await provider.tracks(in: "empty")
        XCTAssertTrue(tracks.isEmpty)
        XCTAssertEqual(stub.sentPaths, ["/Users/u1/Items/empty", "/Users/u1/Items"])
    }

    func testPlaylistPageFailureDoesNotReturnPartialSuccess() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/list", json: #"{"Id":"list","Type":"Playlist"}"#)
        stub.stub(pathSuffix: "/Playlists/list/Items",
                  requiring: [URLQueryItem(name: "StartIndex", value: "0")],
                  json: #"{"Items":[{"Id":"first","Type":"Audio"}],"TotalRecordCount":2}"#)
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        do {
            _ = try await provider.tracks(in: "list")
            XCTFail("The missing second page must fail the load")
        } catch {
            XCTAssertEqual(error as? AppError, .notFound)
        }
    }

    func testTruncatedPlaylistDoesNotReturnPartialSuccess() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/list", json: #"{"Id":"list","Type":"Playlist"}"#)
        stub.stubSequence(pathSuffix: "/Playlists/list/Items", jsons: [
            #"{"Items":[{"Id":"first","Type":"Audio"}],"TotalRecordCount":2}"#,
            #"{"Items":[]}"#
        ])
        let provider = JellyfinProvider(session: makeSession(), http: stub)
        do {
            _ = try await provider.tracks(in: "list")
            XCTFail("Premature empty pages must fail the load")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testUniversalAudioConstrainsCodecsAndPredictsTheSameProfile() async throws {
        let cases: [(String, String, Bool)] = [
            ("mp3", "mp3", true), ("aac", "aac", true),
            ("m4a", "alac", true), ("m4b", "aac", true),
            ("flac", "flac", true), ("wav", "pcm_s24le", true),
            ("m4a", "eac3", true), ("mp4", "ec-3", true),
            ("mp4", "flac", true), ("ec3", "ec3", true), ("eac3", "eac3", true),
            ("m4a", "truehd", false), ("mka", "eac3", false), ("wav", "eac3", false),
            ("wav", "dts", false), ("m4a", "dts", false),
            ("ogg", "vorbis", false), ("m4a", "unknown", false),
            ("mov,mp4,m4a,3gp,3g2,mj2", "aac", true)
        ]
        for kind in [ProviderKind.jellyfin, .emby] {
            for (container, codec, expectedDirect) in cases {
                let stub = StubHTTPClient()
                stub.stub(pathSuffix: "/Users/u1/Items/track", json: """
                {"Id":"track","Type":"Audio","MediaSources":[{"Id":"source","Container":"\(container)",
                 "MediaStreams":[{"Index":0,"Type":"Audio","Codec":"\(codec)","BitRate":256000}]}]}
                """)
                let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
                let request = try await provider.audioPlaybackInfo(for: "track", queueContext: nil)
                XCTAssertEqual(request.quality?.isDirectPlay, expectedDirect, "\(kind) \(container)/\(codec)")
                guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                    return XCTFail("Expected authenticated audio")
                }
                let advertised = try XCTUnwrap(locator.resource.queryItems.first { $0.name == "Container" }?.value)
                // Reproduce the server's per-container pipe-codec parsing, not the client's helper.
                let profiles = advertised.split(separator: ",").map { $0.split(separator: "|").map(String.init) }
                XCTAssertTrue(profiles.allSatisfy { $0.count > 1 }, "No wildcard codec profiles")
                let serverDirect = profiles.contains {
                    container.split(separator: ",").map(String.init).contains($0[0])
                        && $0.dropFirst().contains(codec)
                }
                XCTAssertEqual(serverDirect, expectedDirect)
                XCTAssertEqual(locator.deliveryMode, expectedDirect ? .directFile : .serverTranscode)
                if !expectedDirect {
                    XCTAssertEqual(request.quality?.transcodeCodec, "aac")
                }
            }
        }
    }

    func testFLACMusicPreservesNativeQualityForJellyfinAndEmby() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for (sampleRate, bitDepth, channels) in [(44_100, 16, 2), (96_000, 24, 2), (96_000, 24, 6)] {
                let stub = StubHTTPClient()
                stub.stub(pathSuffix: "/Users/u1/Items/flac", json: """
                {"Id":"flac","Type":"Audio","MediaSources":[{"Id":"source","Container":"flac",
                 "MediaStreams":[{"Index":0,"Type":"Audio","Codec":"flac","BitRate":1200000,
                   "SampleRate":\(sampleRate),"BitDepth":\(bitDepth),"Channels":\(channels)}]}]}
                """)
                let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
                let request = try await provider.audioPlaybackInfo(for: "flac", queueContext: nil)
                guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                    return XCTFail("Expected an authenticated FLAC source")
                }
                XCTAssertEqual(locator.resource.path, "Audio/flac/universal")
                XCTAssertEqual(locator.formatHint.container, "flac")
                XCTAssertEqual(locator.deliveryMode, .directFile)
                XCTAssertEqual(locator.purpose, .audioStream)
                XCTAssertFalse(request.isTranscoding)
                XCTAssertEqual(request.quality?.isDirectPlay, true)
                XCTAssertEqual(request.quality?.codec, "flac")
                XCTAssertEqual(request.quality?.sampleRate, sampleRate)
                XCTAssertEqual(request.quality?.bitDepth, bitDepth)
                XCTAssertEqual(request.quality?.channels, channels)
                XCTAssertFalse(locator.resource.queryItems.contains {
                    $0.name.localizedCaseInsensitiveContains("token")
                })
            }
        }
    }

    func testMusicUsesItemLevelFactsAndKeepsBitrateLimitForMultichannelOriginals() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            for (container, codec) in [("flac", "flac"), ("m4a", "eac3")] {
                let stub = StubHTTPClient()
                stub.stub(pathSuffix: "/Users/u1/Items/music", json: """
                {"Id":"music","Type":"Audio","Container":"\(container)","MediaStreams":[
                  {"Index":0,"Type":"Audio","Codec":"\(codec)","Channels":6,"SampleRate":48000}]}
                """)
                let provider = JellyfinProvider(session: makeSession(provider: kind), http: stub)
                let original = try await provider.audioPlaybackInfo(for: "music", queueContext: nil)
                XCTAssertTrue(original.quality?.isDirectPlay == true)
                XCTAssertEqual(original.quality?.codec, codec)
                XCTAssertEqual(original.quality?.channels, 6)
                guard case .authenticatedHTTP(let locator) = original.playbackSource else {
                    return XCTFail("Expected authenticated audio")
                }
                let query = locator.resource.queryItems
                XCTAssertFalse(query.contains { $0.name == "MaxAudioChannels" })
                let limit = try XCTUnwrap(query.first { $0.name == "MaxStreamingBitrate" }?.value.flatMap(Int.init))
                stub.stub(pathSuffix: "/Users/u1/Items/limited", json: """
                {"Id":"limited","Type":"Audio","MediaSources":[{"Id":"source","Container":"\(container)",
                  "Bitrate":\(limit + 1),"MediaStreams":[{"Index":0,"Type":"Audio","Codec":"\(codec)","Channels":6}]}]}
                """)
                let limited = try await provider.audioPlaybackInfo(for: "limited", queueContext: nil)
                XCTAssertTrue(limited.isTranscoding)
                XCTAssertEqual(limited.quality?.transcodeCodec, "aac")
                XCTAssertNil(limited.quality?.channels)
            }
        }
    }

    func testGenreBrowseMapsFields() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/MusicGenres", json: """
        {"Items":[{"Id":"g1","Name":"Jazz","Type":"MusicGenre"}],"TotalRecordCount":1}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let page = try await provider.musicItems(in: "", kind: .genre, page: PageRequest(startIndex: 0, limit: 50))
        XCTAssertEqual(page.genres.first?.name, "Jazz")
    }

    func testAudioPlaybackInfoBuildsUniversalStreamURL() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/Users/u1/Items/t1", json: """
        {"Id":"t1","Name":"Opening","Type":"Audio","Album":"Greatest Hits","AlbumId":"al1",
         "Artists":["The Band"],"RunTimeTicks":1870000000}
        """)
        let provider = JellyfinProvider(session: makeSession(), http: stub)

        let request = try await provider.audioPlaybackInfo(for: "t1", queueContext: nil)
        guard case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("expected authenticated HTTP audio locator")
        }
        XCTAssertEqual(locator.resource.path, "Audio/t1/universal")
        XCTAssertEqual(locator.purpose, .audioStream)
        XCTAssertEqual(locator.playSessionID, request.playSessionID)
        XCTAssertFalse(
            locator.resource.queryItems.contains {
                $0.name.localizedCaseInsensitiveContains("token")
                    || $0.name.localizedCaseInsensitiveContains("session")
            }
        )
        XCTAssertNil(request.streamURL)
        XCTAssertNotNil(request.playSessionID)
        XCTAssertEqual(request.track.title, "Opening")
        XCTAssertEqual(request.queue.count, 1)
    }
}
