import XCTest
import Foundation
import CoreModels
@testable import CoreNetworking
@testable import ProviderSubsonic

final class SubsonicProviderTests: XCTestCase {
    func testAvatarUsesAuthenticatedUsernameAndDistinguishesMissingFromDenied() async throws {
        for (code, xml) in [(70, false), (50, false), (70, true), (50, true)] {
            let provider = try makeProvider(StubHTTP { endpoint in
                XCTAssertEqual(endpoint.path, "/rest/getAvatar.view")
                XCTAssertEqual(endpoint.queryItems.first { $0.name == "username" }?.value, "listener")
                XCTAssertEqual(endpoint.redirectPolicy, .sameOrigin)
                if xml { return #"<subsonic-response status="failed"><error code="\#(code)"/></subsonic-response>"# }
                return #"{"subsonic-response":{"status":"failed","error":{"code":\#(code)}}}"#
            })
            do {
                let result = try await provider.currentProfilePhoto()
                XCTAssertEqual(code, 70)
                XCTAssertNil(result)
            } catch {
                XCTAssertEqual(code, 50)
                XCTAssertEqual(error as? AppError, .accessRestricted)
            }
        }
    }

    func testAddressPreservesSubpathAndRejectsCredentialURLs() throws {
        XCTAssertEqual(try SubsonicClient.normalizeAddress("https://example.test/music/rest/").absoluteString,
                       "https://example.test/music")
        for value in ["https://user:secret@example.test", "https://example.test?apiKey=secret",
                      "file:///tmp/music", "https://example.test/#secret", ""] {
            XCTAssertThrowsError(try SubsonicClient.normalizeAddress(value))
        }
    }

    func testPasswordTokenMatchesProtocolAndDoesNotPersistPassword() throws {
        let credential = SubsonicCredential.password(username: "listener", password: "sesame", salt: "c19b2d")
        XCTAssertEqual(credential.token, "26719a1196d2a940705a59634eb18eab")
        XCTAssertFalse(try credential.encoded().contains("sesame"))
        XCTAssertNil(credential.apiKey)
    }

    func testSignInUsesValidatedIdentityAndSameOriginPolicy() async throws {
        let http = StubHTTP { endpoint in
            XCTAssertTrue(["/rest/ping.view", "/rest/getUser.view"].contains(endpoint.path))
            let request = try URLSessionHTTPClient.makeRequest(
                endpoint, baseURL: URL(string: "https://example.test/music")!
            )
            XCTAssertEqual(request.url?.path, "/music" + endpoint.path)
            XCTAssertEqual(endpoint.redirectPolicy, .sameOrigin)
            XCTAssertFalse(endpoint.allowsAutomaticAddressRetry)
            XCTAssertEqual(endpoint.queryItems.first { $0.name == "apiKey" }?.value, "fixture-key")
            XCTAssertFalse(endpoint.queryItems.contains { ["t", "p"].contains($0.name) })
            return #"{"subsonic-response":{"status":"ok","version":"1.16.1","user":{"username":"listener"}}}"#
        }
        let session = try await SubsonicProvider.signIn(
            address: "https://example.test/music", username: "listener", password: "fixture-key",
            usesAPIKey: true, deviceID: "test", http: http
        )
        XCTAssertEqual(session.server.provider, .subsonic)
        XCTAssertEqual(session.server.baseURL.path, "/music")
        XCTAssertEqual(session.userID, "listener")
        XCTAssertFalse(session.server.baseURL.absoluteString.contains("fixture-key"))
    }

    func testProtocolAuthenticationErrorIsNotSuccessfulHTTP() async throws {
        let provider = try makeProvider(StubHTTP { _ in
            #"{"subsonic-response":{"status":"failed","error":{"code":40,"message":"secret"}}}"#
        })
        do {
            _ = try await provider.musicLibraries()
            XCTFail("Expected authentication refusal")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
    }

    func testAPIKeyCannotBindAnUnverifiedUsername() async throws {
        let http = StubHTTP { _ in
            #"{"subsonic-response":{"status":"ok","user":{"username":"different"}}}"#
        }
        do {
            _ = try await SubsonicProvider.signIn(
                address: "https://example.test", username: "listener", password: "fixture-key",
                usesAPIKey: true, deviceID: "test", http: http
            )
            XCTFail("API-key sign-in requires a matching server user")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
    }

    func testArtistAlbumsAndSongAlbumNameDecodeIndependently() async throws {
        let provider = try makeProvider(StubHTTP { endpoint in
            if endpoint.path.contains("getArtist") {
                return #"{"subsonic-response":{"status":"ok","artist":{"id":"a","name":"Artist","album":[{"id":"b","name":"Album","coverArt":"cover"}]}}}"#
            }
            return #"{"subsonic-response":{"status":"ok","album":{"id":"b","name":"Album","song":[{"id":"s","title":"Song","album":"Album","suffix":"flac"}]}}}"#
        })
        let page = try await provider.musicItems(in: "a", kind: .album, page: PageRequest())
        XCTAssertEqual(page.albums.map(\.title), ["Album"])
        XCTAssertEqual(page.albums.first?.artworkURL?.scheme, AuthenticatedArtworkReference.scheme)
        let tracks = try await provider.tracks(in: "b")
        XCTAssertEqual(tracks.first?.albumTitle, "Album")
    }

    func testAlbumPaginationHasContinuationWithoutInventingExactTotal() async throws {
        let provider = try makeProvider(StubHTTP { endpoint in
            XCTAssertEqual(endpoint.queryItems.first { $0.name == "offset" }?.value, "5")
            return #"{"subsonic-response":{"status":"ok","albumList2":{"album":[{"id":"one","name":"One"},{"id":"two","name":"Two"}]}}}"#
        })
        let page = try await provider.musicItems(in: "", kind: .album, page: .init(startIndex: 5, limit: 2))
        XCTAssertEqual(page.startIndex, 5)
        XCTAssertEqual(page.totalCount, 8)
        XCTAssertTrue(page.hasMore)
    }

    func testRecentAlbumsUseServerHistoryAndRespectLibraryScope() async throws {
        let provider = try makeProvider(StubHTTP { endpoint in
            XCTAssertEqual(endpoint.path, "/rest/getAlbumList2.view")
            XCTAssertEqual(endpoint.queryItems.first { $0.name == "type" }?.value, "recent")
            XCTAssertEqual(endpoint.queryItems.first { $0.name == "size" }?.value, "2")
            return #"{"subsonic-response":{"status":"ok","albumList2":{"album":[{"id":"one","name":"One","played":"2026-06-01T12:00:00Z"},{"id":"two","name":"Two"}]}}}"#
        })
        let recent = try await provider.recentlyPlayed(limit: 2, libraryIDs: ["music"])
        XCTAssertEqual(recent.map(\.id), ["one", "two"])
        XCTAssertNotNil(recent.first?.lastPlayedAt)
        XCTAssertNil(recent.last?.lastPlayedAt)
    }

    func testDisabledLibraryDoesNotRequestServer() async throws {
        let provider = try makeProvider(StubHTTP { _ in
            XCTFail("Disabled library must not be queried")
            return ""
        })
        let page = try await provider.musicItems(in: "", kind: .album, page: .init(), libraryIDs: [])
        XCTAssertEqual(page.count, 0)
        let recent = try await provider.recentlyPlayed(limit: 2, libraryIDs: [])
        XCTAssertTrue(recent.isEmpty)
        for libraries: [String] in [[], ["different"]] {
            let result = try await provider.searchMusic(query: "song", limit: 2, libraryIDs: libraries)
            XCTAssertEqual(result, MusicPage())
        }
    }

    func testMusicSearchUsesBoundedSearch3WithNativeLinksAndPrivateArtwork() async throws {
        let provider = try makeProvider(StubHTTP { endpoint in
            XCTAssertEqual(endpoint.path, "/rest/search3.view")
            XCTAssertEqual(endpoint.redirectPolicy, .sameOrigin)
            XCTAssertEqual(endpoint.queryItems.first { $0.name == "query" }?.value, "A & B")
            for name in ["artistCount", "albumCount", "songCount"] {
                XCTAssertEqual(endpoint.queryItems.first { $0.name == name }?.value, "1")
            }
            return """
            {"subsonic-response":{"status":"ok","searchResult3":{
              "artist":[{"id":"artist","name":"A & B","coverArt":"cover"}],
              "album":[{"id":"album","name":"Album","artistId":"artist"}],
              "song":[{"id":"clip","isVideo":true},
                      {"id":"song","title":"Song","album":"Album","albumId":"album","artistId":"artist"},
                      {"id":"extra"}]
            }}}
            """
        })
        let result = try await provider.searchMusic(query: " A & B ", limit: 1, libraryIDs: ["music"])
        XCTAssertEqual(result.artists.map(\.name), ["A & B"])
        let artwork = try XCTUnwrap(result.artists.first?.artworkURL)
        XCTAssertEqual(AuthenticatedArtworkReference(url: artwork)?.resourceID, "cover")
        XCTAssertFalse(artwork.absoluteString.contains("fixture-token"))
        XCTAssertEqual(result.albums.first?.artistID, "artist")
        XCTAssertEqual(result.tracks.map(\.id), ["song"])
        XCTAssertEqual(result.tracks.first?.albumID, "album")
        XCTAssertEqual(result.totalCount, 3)
    }

    func testMusicSearchDistinguishesEmptyMissingAndCancelledResults() async throws {
        let provider = try makeProvider(StubHTTP { endpoint in
            switch endpoint.queryItems.first(where: { $0.name == "query" })?.value {
            case "empty": return #"{"subsonic-response":{"status":"ok","searchResult3":{}}}"#
            case "missing": return #"{"subsonic-response":{"status":"ok"}}"#
            default: throw AppError.cancelled
            }
        })
        let empty = try await provider.searchMusic(query: "empty", limit: 2, libraryIDs: nil)
        XCTAssertEqual(empty, MusicPage())
        for (query, expected) in [("missing", AppError.invalidResponse), ("cancelled", .cancelled)] {
            do {
                _ = try await provider.searchMusic(query: query, limit: 2, libraryIDs: nil)
                XCTFail("An incomplete search must not return a successful empty result")
            } catch { XCTAssertEqual(error as? AppError, expected) }
        }
    }

    func testTrackCatalogueUsesAlbumWalkAndRetainsDuplicatePlaylistEntries() async throws {
        let provider = try makeProvider(StubHTTP { endpoint in
            switch endpoint.path {
            case "/rest/getAlbumList2.view":
                if endpoint.queryItems.first(where: { $0.name == "offset" })?.value == "0" {
                    return #"{"subsonic-response":{"status":"ok","albumList2":{"album":[{"id":"album"}]}}}"#
                }
                return #"{"subsonic-response":{"status":"ok","albumList2":{}}}"#
            case "/rest/getAlbum.view":
                return #"{"subsonic-response":{"status":"ok","album":{"id":"album","song":[{"id":"s1"},{"id":"s2"},{"id":"s3"}]}}}"#
            case "/rest/getPlaylist.view":
                return #"{"subsonic-response":{"status":"ok","playlist":{"id":"p","entry":[{"id":"s1"},{"id":"s1"}]}}}"#
            default:
                XCTFail("Must not use an empty search")
                return ""
            }
        })
        let first = try await provider.musicItems(in: "", kind: .track, page: .init(limit: 2))
        let second = try await provider.musicItems(in: "", kind: .track, page: .init(startIndex: 2, limit: 2))
        XCTAssertEqual(first.tracks.map(\.id), ["s1", "s2"])
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(second.tracks.map(\.id), ["s3"])
        XCTAssertFalse(second.hasMore)
        let playlist = try await provider.tracks(in: "playlist:p")
        XCTAssertEqual(playlist.map(\.id), ["s1", "s1"])
    }

    func testRepeatedAlbumPageFailsRatherThanLoopsOrTruncates() async throws {
        let provider = try makeProvider(StubHTTP { endpoint in
            if endpoint.path == "/rest/getAlbum.view" {
                return #"{"subsonic-response":{"status":"ok","album":{"id":"album","song":[]}}}"#
            }
            return #"{"subsonic-response":{"status":"ok","albumList2":{"album":[{"id":"album"}]}}}"#
        })
        do {
            _ = try await provider.musicItems(in: "", kind: .track, page: .init())
            XCTFail("Repeated pages must be rejected")
        } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
    }

    func testScrobbleRequiresListeningNotSeekingAndDoesNotSubmitTwice() async {
        let session = SubsonicListeningSession()
        func progress(_ position: Double) -> PlaybackProgress {
            .init(itemID: "song", playSessionID: "session", positionSeconds: position,
                  isPaused: false, durationSeconds: 180)
        }
        _ = await session.shouldSubmit(progress(0), event: .start, now: 0)
        let sought = await session.shouldSubmit(progress(170), event: .stop, now: 2)
        XCTAssertFalse(sought)
        _ = await session.shouldSubmit(progress(0), event: .start, now: 10)
        let listened = await session.shouldSubmit(progress(100), event: .stop, now: 110)
        XCTAssertTrue(listened)
        let duplicate = await session.shouldSubmit(progress(100), event: .stop, now: 111)
        XCTAssertFalse(duplicate)
    }

    func testArtworkRefreshStaysWithinAccount() throws {
        let provider = try makeProvider(StubHTTP { _ in "" })
        let old = try XCTUnwrap(AuthenticatedArtworkReference(
            accountID: "account", credentialRevision: .init(), resourceID: "cover", size: 400
        ).url)
        let refreshed = try XCTUnwrap(provider.reauthenticatedImageURL(old, maxWidth: nil))
        XCTAssertNotEqual(old, refreshed)
        XCTAssertEqual(AuthenticatedArtworkReference(url: refreshed)?.resourceID, "cover")
        let other = try XCTUnwrap(AuthenticatedArtworkReference(
            accountID: "other", credentialRevision: .init(), resourceID: "cover", size: nil
        ).url)
        XCTAssertNil(provider.reauthenticatedImageURL(other, maxWidth: nil))
    }

    func testPlaybackLocatorHasNoCredentialsAndRejectsAnotherRevision() async throws {
        let provider = try makeProvider(StubHTTP { _ in
            #"{"subsonic-response":{"status":"ok","song":{"id":"track/one","title":"Song","suffix":"flac"}}}"#
        })
        let request = try await provider.audioPlaybackInfo(for: "track/one", queueContext: nil)
        guard case let .authenticatedHTTP(locator) = request.playbackSource else {
            return XCTFail("Expected authenticated source")
        }
        XCTAssertEqual(locator.resource.queryItems.map(\.name), ["id", "format"])
        XCTAssertFalse(request.isTranscoding)
        let url = try await provider.resolveHTTPResource(locator)
        XCTAssertEqual(url.path, "/music/rest/stream.view")
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.queryItems?.first { $0.name == "id" }?.value, "track/one")
        let wrong = try AuthenticatedHTTPPlaybackLocator(
            provider: .subsonic, accountID: locator.accountID, credentialRevision: .init(),
            itemID: locator.itemID, deliveryMode: .directFile, purpose: .audioStream,
            resource: locator.resource
        )
        do {
            _ = try await provider.resolveHTTPResource(wrong)
            XCTFail("Expected identity refusal")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
    }

    func testNativeMusicUsesOriginalMetadataNotTheServersTranscodedSuffix() async throws {
        for (metadata, codec) in [
            (#""suffix":"FLAC""#, "flac"), (#""contentType":"audio/x-flac""#, "flac"),
            (#""suffix":"ec3""#, "eac3"), (#""suffix":"eac3""#, "eac3"),
            (#""contentType":"audio/eac3""#, "eac3"), (#""suffix":"m4a""#, "m4a"),
            (#""suffix":"mka","contentType":"audio/eac3""#, nil), (#""suffix":"truehd""#, nil)
        ] {
            let provider = try makeProvider(StubHTTP { _ in
                """
                {"subsonic-response":{"status":"ok","song":{"id":"song","title":"Song",\(metadata),
                 "transcodedSuffix":"mp3","bitDepth":24,"samplingRate":96000,"channelCount":6}}}
                """
            })
            let request = try await provider.audioPlaybackInfo(for: "song", queueContext: nil)
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                return XCTFail("Expected authenticated audio")
            }
            XCTAssertEqual(locator.resource.queryItems.first { $0.name == "format" }?.value, codec == nil ? "mp3" : "raw")
            XCTAssertEqual(request.quality?.channels, codec == nil ? nil : 6)
            XCTAssertEqual(request.quality?.isLossless, codec == "flac")
            if let codec {
                XCTAssertEqual(request.quality?.codec, codec)
                XCTAssertEqual(request.quality?.sampleRate, 96_000)
                if codec == "flac" { XCTAssertEqual(request.quality?.bitDepth, 24) }
            } else {
                XCTAssertEqual(request.quality?.transcodeCodec, "mp3")
            }
        }
    }

    func testArtworkReferenceContainsNoCredentials() throws {
        let reference = AuthenticatedArtworkReference(
            accountID: "account", credentialRevision: .init(), resourceID: "cover/a?b", size: 600
        )
        let url = try XCTUnwrap(reference.url)
        XCTAssertEqual(AuthenticatedArtworkReference(url: url), reference)
        XCTAssertFalse(url.absoluteString.contains("fixture-token"))
        XCTAssertFalse(url.absoluteString.contains("example.test"))
    }

    func testMusicOnlyLibrariesAndNavigation() async throws {
        let provider = try makeProvider(StubHTTP { _ in #"{"subsonic-response":{"status":"ok"}}"# })
        let libraries = try await provider.libraries()
        XCTAssertTrue(libraries.allSatisfy(\.isMusic))
        XCTAssertEqual(provider.capabilities, [.music])
        let account = Account(from: provider.session)
        let availability = NavigationContentAvailability(
            accounts: [account], libraries: [], discoveredAccountIDs: [],
            disabledLibraryKeys: [], hasDiscoverySearch: false, hasWatchlistItems: false
        )
        XCTAssertFalse(availability.hasHomeContent)
        XCTAssertFalse(availability.hasSearchContent)
        XCTAssertFalse(availability.prefersLiveTV)
        XCTAssertTrue(availability.prefersMusic)
        var tvAccount = account
        tvAccount.server.provider = .iptv
        let mixed = NavigationContentAvailability(
            accounts: [account, tvAccount], libraries: [], discoveredAccountIDs: [],
            disabledLibraryKeys: [], hasDiscoverySearch: false, hasWatchlistItems: false
        )
        XCTAssertTrue(mixed.prefersLiveTV)
        XCTAssertFalse(mixed.prefersMusic)
    }

    private func makeProvider(_ http: StubHTTP) throws -> SubsonicProvider {
        let credential = SubsonicCredential(username: "listener", token: "fixture-token", salt: "salt", apiKey: nil)
        let session = UserSession(
            server: .init(id: "server", name: "Music", baseURL: URL(string: "https://example.test/music")!,
                          provider: .subsonic),
            userID: "listener", userName: "Listener", deviceID: "test", accessToken: try credential.encoded()
        )
        return try SubsonicProvider(context: .init(session: session, accountID: "account", credentialRevision: .init()),
                                    http: http)
    }
}

private struct StubHTTP: HTTPClient {
    let response: @Sendable (Endpoint) throws -> String
    init(_ response: @escaping @Sendable (Endpoint) throws -> String) { self.response = response }
    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let body = try response(endpoint)
        return (Data(body.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
