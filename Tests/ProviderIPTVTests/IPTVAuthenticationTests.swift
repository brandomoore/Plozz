import CoreModels
import CoreNetworking
import Foundation
@testable import ProviderIPTV
import XCTest

final class IPTVAuthenticationTests: XCTestCase {
    func testLateHLSDirectiveRollsBackLocallyImportedChannels() async throws {
        let root = temporaryDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("channels.m3u")
        let credential = try IPTVCredential(
            mode: .file, address: XCTUnwrap(URL(string: "https://imported-playlist.invalid"))
        )
        try Data("#EXTM3U\n#EXTINF:-1,Original\nhttps://provider.test/original.ts\n".utf8).write(to: file)
        let session = try await IPTVProvider.importFile(
            file, credential: credential, name: "Fixture", deviceID: "fixture", cacheDirectory: root
        )
        let replacement = "#EXTM3U\n#EXT-X-SESSION-DATA:DATA-ID=\"fixture\"\n" + (0..<2_000).map {
            "#EXTINF:6,Segment \($0)\nhttps://provider.test/segment/\($0).ts\n"
        }.joined() + "#EXT-X-TARGETDURATION:6\n"
        XCTAssertGreaterThan(replacement.utf8.count, 65_536)
        try Data(replacement.utf8).write(to: file)
        do {
            _ = try await IPTVProvider.importFile(
                file, credential: credential, name: "Fixture", deviceID: "fixture", cacheDirectory: root
            )
            XCTFail("HLS segments must not replace the committed channel catalogue.")
        } catch { XCTAssertEqual(error as? IPTVError, .unsupported) }
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "account", profileID: "fixture", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await provider.teardown() }
        let channels = try await provider.liveTVChannels()
        XCTAssertEqual(channels.map(\.name), ["Original"])
        XCTAssertTrue(IPTVFixture.state.requests.isEmpty)
    }

    func testHLSURLWithSessionMetadataStillImportsOnlyTheOriginalStream() async throws {
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("""
            #EXTM3U
            #EXT-X-SESSION-DATA:DATA-ID="fixture"
            #EXT-X-STREAM-INF:BANDWIDTH=800000
            https://provider.test/low.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=4000000
            https://provider.test/high.m3u8
            """.utf8))
        }
        let root = temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/stream"))
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "account", profileID: "fixture", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await provider.teardown() }
        let channels = try await provider.liveTVChannels()
        XCTAssertEqual(channels.map(\.id), ["live:direct"])
        XCTAssertEqual(channels.map(\.name), ["provider.test"])
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
    }

    func testUnexpectedHTTPStatusIsPreservedInsteadOfBecomingAFieldValidationError() async throws {
        for status in [451, 500, 503] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { _ in (status, ["Content-Type": "text/html"], Data("Provider error".utf8)) }
            let credential = try IPTVCredential(
                mode: .playlist,
                address: XCTUnwrap(URL(string: "https://provider.test/get.php?username=fixture&password=fixture&type=m3u_plus&output=ts"))
            )
            do {
                _ = try await IPTVProvider.signIn(
                    credential: credential, name: "Fixture", deviceID: "fixture",
                    cacheDirectory: temporaryDirectory(), configuration: IPTVFixture.configuration()
                )
                XCTFail("An HTTP failure cannot create an account.")
            } catch {
                XCTAssertEqual(error as? IPTVError, .httpStatus(status))
                XCTAssertEqual((error as? IPTVError)?.setupFailure.reason, .invalidResponse)
            }
            XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        }
    }

    func testSigningInWithACachedPlaylistStillValidatesTheCurrentCredentials() async throws {
        let root = temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
        )
        IPTVFixture.state.handler = { _ in (200, [:], Data("#EXTM3U\n".utf8)) }
        _ = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        IPTVFixture.state.handler = { _ in (401, [:], Data()) }
        do {
            _ = try await IPTVProvider.signIn(
                credential: credential, name: "Fixture", deviceID: "fixture",
                cacheDirectory: root, configuration: IPTVFixture.configuration()
            )
            XCTFail("A cached catalogue must not bypass sign-in validation.")
        } catch { XCTAssertEqual(error as? IPTVError, .authentication) }
        XCTAssertEqual(IPTVFixture.state.requests.count, 2)
    }

    override func tearDown() {
        IPTVFixture.state.reset()
        super.tearDown()
    }

    func testPlaylistGuideAvailabilityUsesConfiguredSourcesWithoutFetchingGuideData() async throws {
        let address = try XCTUnwrap(URL(string: "https://provider.test/list"))
        let guide = try XCTUnwrap(URL(string: "https://provider.test/guide.xml"))
        let cases: [(header: String, explicit: Bool, discovers: Bool, expected: Bool)] = [
            ("#EXTM3U", false, true, false),
            ("#EXTM3U", true, true, true),
            ("#EXTM3U", true, false, true),
            ("#EXTM3U x-tvg-url=\"https://provider.test/guide.xml\"", false, true, true),
            ("#EXTM3U x-tvg-url=\"https://provider.test/guide.xml\"", false, false, true),
            ("#EXTM3U x-tvg-url=\"https://other.test/guide.xml\"", false, true, true)
        ]
        for mode in [IPTVCredential.Mode.playlist, .file] {
            for entry in cases {
                IPTVFixture.state.reset()
                let body = Data("\(entry.header)\n#EXTINF:-1,News\nhttps://provider.test/live/1.ts\n".utf8)
                IPTVFixture.state.handler = { request in
                    XCTAssertEqual(request.url, address, "Guide capability must not fetch a guide or open a stream.")
                    return (200, [:], body)
                }
                let root = temporaryDirectory()
                let credential = try IPTVCredential(
                    mode: mode, address: address, guideURL: entry.explicit ? guide : nil,
                    discoversPlaylistGuides: entry.discovers
                )
                let session: UserSession
                if mode == .file {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    let file = root.appendingPathComponent("channels.m3u")
                    try body.write(to: file)
                    session = try await IPTVProvider.importFile(
                        file, credential: credential, name: "Fixture", deviceID: "fixture", cacheDirectory: root
                    )
                } else {
                    session = try await IPTVProvider.signIn(
                        credential: credential, name: "Fixture", deviceID: "fixture",
                        cacheDirectory: root, configuration: IPTVFixture.configuration()
                    )
                }
                let provider = try IPTVProvider(
                    context: .init(
                        session: session, accountID: "account", credentialRevision: .init(),
                        localMediaContext: .init(accountID: "account", profileID: "guide", profileNamespace: nil)
                    ),
                    cacheDirectory: root, configuration: IPTVFixture.configuration()
                )
                addTeardownBlock { await provider.teardown() }
                for _ in 0..<2 {
                    let availability = try await provider.liveTVAvailability()
                    XCTAssertEqual(availability.supportsGuide, entry.expected, "\(mode): \(entry)")
                    XCTAssertTrue(availability.supportsPlayback)
                    XCTAssertEqual(availability.channelCount, 1)
                }
                XCTAssertEqual(IPTVFixture.state.requests.count, mode == .file ? 0 : 1)
            }
        }
    }

    func testExplicitPlaylistRefreshUpdatesGuideCapabilityWhenFeedIsAddedOrRemoved() async throws {
        let root = temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
        )
        let channel = "\n#EXTINF:-1,News\nhttps://provider.test/live/1.ts\n"
        IPTVFixture.state.handler = { _ in (200, [:], Data(("#EXTM3U" + channel).utf8)) }
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "account", profileID: "guide", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await provider.teardown() }
        for hasGuide in [false, true, false] {
            let header = hasGuide ? "#EXTM3U url-tvg=\"https://provider.test/guide.xml\"" : "#EXTM3U"
            IPTVFixture.state.handler = { _ in (200, [:], Data((header + channel).utf8)) }
            let availability = try await provider.refreshLiveTVAvailability()
            XCTAssertEqual(availability.supportsGuide, hasGuide)
            XCTAssertTrue(availability.supportsPlayback)
        }
        XCTAssertEqual(IPTVFixture.state.requests.count, 4)
    }

    func testValidEmptyRemoteAndLocalPlaylistsCanCreateAnAccount() async throws {
        let body = Data("# Playlist name: Fixture\n# Last update: today\n\n#EXTM3U\n".utf8)
        IPTVFixture.state.handler = { _ in (200, ["Content-Type": "text/plain"], body) }
        let root = temporaryDirectory()
        let address = try XCTUnwrap(URL(string: "https://provider.test/list"))
        let credential = try IPTVCredential(mode: .playlist, address: address)
        let remote = try await IPTVProvider.signIn(
            credential: credential, name: "Empty", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        XCTAssertEqual(try IPTVCredential.decode(remote.accessToken).identity, credential.identity)
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        let file = root.appendingPathComponent("empty.m3u")
        try body.write(to: file)
        let local = try await IPTVProvider.importFile(
            file, credential: IPTVCredential(mode: .file, address: address),
            name: "Empty", deviceID: "fixture", cacheDirectory: root
        )
        for session in [remote, local] {
            let provider = try IPTVProvider(
                context: .init(session: session, accountID: "account", credentialRevision: .init(),
                               localMediaContext: .init(accountID: "account", profileID: "empty", profileNamespace: nil)),
                cacheDirectory: root, configuration: IPTVFixture.configuration()
            )
            let availability = try await provider.liveTVAvailability()
            let libraries = try await provider.libraries()
            XCTAssertEqual(availability.status, .noChannels)
            XCTAssertEqual(availability.channelCount, 0)
            XCTAssertTrue(libraries.isEmpty)
            await provider.teardown()
        }
    }

    func testEventPlaylistRefreshBypassesCacheAndKeepsTheAccountAcrossEmptyLiveEmpty() async throws {
        let empty = Data("# Playlist awaiting events\n#EXTM3U\n".utf8)
        IPTVFixture.state.handler = { _ in (200, [:], empty) }
        let root = temporaryDirectory()
        let credential = try IPTVCredential(mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")))
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Events", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let context = ProviderResolutionContext(
            session: session, accountID: "account", credentialRevision: .init(),
            localMediaContext: .init(accountID: "account", profileID: "events", profileNamespace: nil)
        )
        let provider = try IPTVProvider(
            context: context, cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let live: any ServerLiveTVProviding = provider
        let initial = try await live.liveTVAvailability()
        XCTAssertEqual(initial.status, .noChannels)
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("#EXTM3U\n#EXTINF:-1,Live event\nhttps://provider.test/event.ts\n".utf8))
        }
        let cached = try await live.liveTVAvailability()
        XCTAssertEqual(cached.status, .noChannels)
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        let active = try await live.refreshLiveTVAvailability()
        let channels = try await live.liveTVChannels()
        XCTAssertEqual(active.status, .available)
        XCTAssertEqual(channels.map(\.name), ["Live event"])
        XCTAssertEqual(IPTVFixture.state.requests.count, 2)

        for (status, body) in [(200, Data()), (200, Data("<html>Sign in</html>".utf8)), (401, Data())] {
            IPTVFixture.state.handler = { _ in (status, [:], body) }
            do {
                _ = try await live.refreshLiveTVAvailability()
                XCTFail("An unsuccessful refresh must not clear an existing catalog.")
            } catch {
                XCTAssertTrue(error is LiveTVSourceImportError || error is IPTVError)
            }
            let retained = try await live.liveTVChannels()
            XCTAssertEqual(retained, channels)
        }
        IPTVFixture.state.handler = { _ in (200, [:], empty) }
        let ended = try await live.refreshLiveTVAvailability()
        let afterEvent = try await live.liveTVChannels()
        XCTAssertEqual(ended.status, .noChannels)
        XCTAssertTrue(afterEvent.isEmpty)
        XCTAssertEqual(provider.session, session)
        await provider.teardown()

        let restored = try IPTVProvider(
            context: context, cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let requests = IPTVFixture.state.requests.count
        let restoredAvailability = try await restored.liveTVAvailability()
        XCTAssertEqual(restoredAvailability.status, .noChannels)
        XCTAssertEqual(IPTVFixture.state.requests.count, requests)
        await restored.teardown()
    }

    func testBlankAndUnusablePlaylistsStillCannotCreateAccounts() async throws {
        for input in ["", "# Only a comment\n", "#EXTM3U\n#EXTINF:-1,Missing URL\n",
                      "#EXTM3U\n#EXTINF:-1,Unsupported URL\nftp://provider.test/event"] {
            IPTVFixture.state.handler = { _ in (200, [:], Data(input.utf8)) }
            let credential = try IPTVCredential(
                mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
            )
            do {
                _ = try await IPTVProvider.signIn(
                    credential: credential, name: "Rejected", deviceID: "fixture",
                    cacheDirectory: temporaryDirectory(), configuration: IPTVFixture.configuration()
                )
                XCTFail("Missing playlist syntax or unusable entries must not create an account.")
            } catch {
                if input.contains("#EXTINF") { XCTAssertEqual(error as? IPTVError, .empty) }
                else { XCTAssertEqual(error as? LiveTVSourceImportError, .emptyPlaylist) }
            }
        }
    }

    func testPlaylistAuthenticationReachesImportAndActualProxiedMediaRequests() async throws {
        let basic = "Basic " + Data("viewer:fixture-password".utf8).base64EncodedString()
        let cases: [(String, [String: String], Bool)] = [
            ("https://viewer:fixture-password@provider.test/list", ["Authorization": basic], false),
            ("https://provider.test/list", ["Authorization": "Bearer fixture-bearer"], false),
            ("https://provider.test/list", ["Cookie": "session=fixture-cookie"], false),
            ("https://provider.test/list", ["X-Provider-Key": "fixture-key"], false),
            ("https://provider.test/list?token=playlist-fixture", [:], true)
        ]
        for (address, requiredHeaders, signedQuery) in cases {
            IPTVFixture.state.reset()
            let credential = try IPTVCredential(
                mode: .playlist, address: XCTUnwrap(URL(string: address)),
                headers: address.contains("@") ? [:] : requiredHeaders
            )
            IPTVFixture.state.handler = { request in
                let isPlaylist = request.url?.path == "/list"
                let token = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                    .queryItems?.first { $0.name == "token" }?.value
                guard requiredHeaders.allSatisfy({ request.value(forHTTPHeaderField: $0.key) == $0.value }),
                      !signedQuery || token == (isPlaylist ? "playlist-fixture" : "media-fixture") else {
                    return (401, [:], Data())
                }
                if isPlaylist {
                    let media = "https://provider.test/channel.ts" + (signedQuery ? "?token=media-fixture" : "")
                    return (200, [:], Data("#EXTM3U\n#EXTINF:-1,Private channel\n\(media)\n".utf8))
                }
                return (200, ["Content-Type": "video/mp2t"], Data("authorized-media".utf8))
            }
            try await checkPlayback(credential)
            XCTAssertTrue(IPTVFixture.state.requests.contains { $0.url?.path == "/channel.ts" })
        }
    }

    func testInvalidHTTPAuthenticationAndLoginPagesCannotCreateAnAccount() async throws {
        for status in [401, 403, 200] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { _ in (status, [:], Data("<html>Sign in</html>".utf8)) }
            let root = temporaryDirectory()
            let credential = try IPTVCredential(
                mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list")),
                headers: ["Authorization": "Bearer incorrect-fixture"]
            )
            do {
                _ = try await IPTVProvider.signIn(
                    credential: credential, name: "Rejected", deviceID: "fixture",
                    cacheDirectory: root, configuration: IPTVFixture.configuration()
                )
                XCTFail("HTTP \(status) must not create a saved session")
            } catch {
                if status == 200 {
                    XCTAssertEqual(error as? LiveTVSourceImportError, .invalidPlaylist)
                } else {
                    XCTAssertEqual(error as? IPTVError, .authentication)
                }
            }
            XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        }
    }

    func testPlaylistHeaderVariantsReachTheActualMediaRequestWithoutLeakingIntoImport() async throws {
        for entry in [
            "#EXTINF:-1 user-agent=\"Fixture Player\" referrer=\"https://provider.test/watch\",Private channel\nhttps://cdn.test/channel.ts",
            "#EXTINF:-1,Private channel\n#EXTVLCOPT:http-user-agent=Fixture Player\n#EXTVLCOPT:http-referrer=https://provider.test/watch\nhttps://cdn.test/channel.ts",
            "#EXTINF:-1,Private channel\nhttps://cdn.test/channel.ts|User-Agent=Fixture%20Player&Referer=https%3A%2F%2Fprovider.test%2Fwatch"
        ] {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { request in
                if request.url?.path == "/list" {
                    XCTAssertNotEqual(request.value(forHTTPHeaderField: "User-Agent"), "Fixture Player")
                    XCTAssertNil(request.value(forHTTPHeaderField: "Referer"))
                    return (200, [:], Data("#EXTM3U\n\(entry)\n".utf8))
                }
                guard request.value(forHTTPHeaderField: "User-Agent") == "Fixture Player",
                      request.value(forHTTPHeaderField: "Referer") == "https://provider.test/watch" else {
                    return (403, [:], Data())
                }
                return (200, ["Content-Type": "video/mp2t"], Data("authorized-media".utf8))
            }
            try await checkPlayback(IPTVCredential(
                mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list"))
            ))
            XCTAssertTrue(IPTVFixture.state.requests.contains { $0.url?.host == "cdn.test" })
        }
    }

    func testXtreamRejectsWrongDisabledAndExpiredAccountsBeforeCatalogRequests() async throws {
        let cases: [(String, IPTVError)] = [
            (#"{"auth":0,"status":"Active"}"#, .authentication),
            (#"{"auth":1,"status":"Expired"}"#, .expired),
            (#"{"auth":1,"status":"Disabled"}"#, .expired),
            (#"{"auth":1,"status":"Banned"}"#, .expired),
            (#"{"auth":1,"status":"Active","exp_date":"1"}"#, .expired)
        ]
        for (user, expected) in cases {
            IPTVFixture.state.reset()
            IPTVFixture.state.handler = { _ in
                (200, ["Content-Type": "application/json"], Data("{\"user_info\":\(user)}".utf8))
            }
            let credential = try IPTVCredential(
                mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix/player_api.php")),
                username: "viewer", password: "fixture-password"
            )
            do {
                _ = try await IPTVProvider.signIn(
                    credential: credential, name: "Rejected", deviceID: "fixture",
                    cacheDirectory: temporaryDirectory(), configuration: IPTVFixture.configuration()
                )
                XCTFail("Invalid Xtream account must not import a catalogue")
            } catch { XCTAssertEqual(error as? IPTVError, expected) }
            XCTAssertEqual(IPTVFixture.state.requests.count, 1)
        }
    }

    func testXtreamEscapesCredentialsAndReauthenticatesBeforeRestoredPlayback() async throws {
        let username = "viewer@example.test"
        let password = "fixture/p a&?+#"
        IPTVFixture.state.handler = { request in
            let components = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            guard query["username"] == username, query["password"] == password else { return (401, [:], Data()) }
            let payload: String
            switch query["action"] {
            case nil: payload = #"{"user_info":{"auth":"1","status":"Active","allowed_output_formats":["m3u8"]}}"#
            case "get_live_categories": payload = "[]"
            case "get_live_streams": payload = #"[{"stream_id":10,"name":"Private channel"}]"#
            default: throw URLError(.unsupportedURL)
            }
            return (200, [:], Data(payload.utf8))
        }
        let root = temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/prefix/get.php?ignored=yes")),
            username: username, password: password
        )
        let first = try IPTVClient(credential: credential, directory: root, configuration: IPTVFixture.configuration())
        let channels = try await first.liveChannels()
        XCTAssertEqual(channels.map(\.id), ["live:10"])
        let restored = try IPTVClient(credential: credential, directory: root, configuration: IPTVFixture.configuration())
        let url = try await restored.delivery("live:10").url
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.percentEncodedPath, "/prefix/live/viewer%40example.test/fixture%2Fp%20a%26%3F%2B%23/10.m3u8")
        XCTAssertNil(components.query)
        XCTAssertEqual(IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=") == false }.count, 2)
    }

    func testLiveDeliveryUsesOnlyThisProfilesXtreamPreferenceAndHonorsServerFormats() async throws {
        let accountID = UUID().uuidString
        let owner = XtreamLiveFormatPreference(accountID: accountID, profileID: "owner")
        let guest = XtreamLiveFormatPreference(accountID: accountID, profileID: "guest")
        let credential = try IPTVCredential(mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
                                            username: "viewer", password: "fixture")
        func serve(_ formats: [String]) {
            IPTVFixture.state.handler = { request in
                let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
                let data: Data
                switch query?.first(where: { $0.name == "action" })?.value {
                case nil: data = try JSONSerialization.data(withJSONObject: [
                    "user_info": ["auth": "1", "status": "Active", "allowed_output_formats": formats] as [String: Any]
                ])
                case "get_live_categories": data = Data("[]".utf8)
                case "get_live_streams": data = Data(#"[{"stream_id":10,"name":"Fixture"}]"#.utf8)
                default: throw URLError(.unsupportedURL)
                }
                return (200, [:], data)
            }
        }
        let directory = temporaryDirectory()
        func client(_ preference: XtreamLiveFormatPreference) throws -> IPTVClient {
            try IPTVClient(credential: credential, directory: directory, configuration: IPTVFixture.configuration(),
                           liveFormatPreference: preference)
        }
        serve(["m3u8", "ts"])
        let first = try client(owner)
        _ = try await first.liveChannels()
        let defaultURL = try await first.delivery("live:10").url
        XCTAssertEqual(defaultURL.pathExtension, "ts")
        try owner.save(.hls)
        let changedURL = try await first.delivery("live:10").url
        XCTAssertEqual(changedURL.pathExtension, "m3u8")
        let otherURL = try await client(guest).delivery("live:10").url
        XCTAssertEqual(otherURL.pathExtension, "ts")
        serve(["ts"])
        let tsOnlyFallbackURL = try await client(owner).delivery("live:10").url
        XCTAssertEqual(tsOnlyFallbackURL.pathExtension, "ts")
        serve(["m3u8"])
        let hlsOnlyFallbackURL = try await client(guest).delivery("live:10").url
        XCTAssertEqual(hlsOnlyFallbackURL.pathExtension, "m3u8")
    }

    func testWarmLiveTVConnectionWarmsXtreamOriginOnlyAndSkipsPlaylistAndFileModes() async throws {
        let root = temporaryDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let playlistURL = try XCTUnwrap(URL(string: "https://provider.test/get.php?token=playlist-secret"))
        IPTVFixture.state.handler = { _ in
            (200, [:], Data("#EXTM3U\n#EXTINF:-1,One\nhttps://cdn.test/one.ts\n".utf8))
        }
        let playlistCred = try IPTVCredential(
            mode: .playlist, address: playlistURL, headers: ["Authorization": "Bearer playlist-bearer"]
        )
        let playlistSession = try await IPTVProvider.signIn(
            credential: playlistCred, name: "Playlist", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        IPTVFixture.state.reset()
        let playlistProvider = try IPTVProvider(
            context: .init(
                session: playlistSession, accountID: "playlist", credentialRevision: .init(),
                localMediaContext: .init(accountID: "playlist", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await playlistProvider.teardown() }
        await playlistProvider.warmLiveTVConnection()
        XCTAssertTrue(IPTVFixture.state.requests.isEmpty, "Playlist mode must not probe credential.address under playback redirect rules.")

        let file = root.appendingPathComponent("local.m3u")
        try Data("#EXTM3U\n#EXTINF:-1,Local\nhttps://cdn.test/local.ts\n".utf8).write(to: file)
        let fileCred = try IPTVCredential(
            mode: .file, address: XCTUnwrap(URL(string: "https://imported-playlist.invalid"))
        )
        let fileSession = try await IPTVProvider.importFile(
            file, credential: fileCred, name: "File", deviceID: "fixture", cacheDirectory: root
        )
        let fileProvider = try IPTVProvider(
            context: .init(
                session: fileSession, accountID: "file", credentialRevision: .init(),
                localMediaContext: .init(accountID: "file", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await fileProvider.teardown() }
        await fileProvider.warmLiveTVConnection()
        XCTAssertTrue(IPTVFixture.state.requests.isEmpty, "File mode must not issue network warmup requests.")

        let xtreamHandler: @Sendable (URLRequest) throws -> IPTVFixture.Response = { request in
            if request.httpMethod == "HEAD" { return (200, [:], Data()) }
            let query = Dictionary(uniqueKeysWithValues: (
                URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            ).map { ($0.name, $0.value ?? "") })
            switch query["action"] {
            case nil:
                return (200, [:], Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8))
            case "get_live_categories", "get_vod_categories", "get_series_categories",
                 "get_vod_streams", "get_series":
                return (200, [:], Data("[]".utf8))
            case "get_live_streams":
                return (200, [:], Data(#"[{"stream_id":42,"name":"Fast Channel"}]"#.utf8))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        IPTVFixture.state.handler = xtreamHandler
        let xtreamCred = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/panel/player_api.php")),
            username: "viewer", password: "xtream-password",
            headers: ["X-Custom-Auth": "custom-secret"]
        )
        let xtreamSession = try await IPTVProvider.signIn(
            credential: xtreamCred, name: "Xtream", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        IPTVFixture.state.reset()
        IPTVFixture.state.handler = xtreamHandler
        let xtreamProvider = try IPTVProvider(
            context: .init(
                session: xtreamSession, accountID: "xtream", credentialRevision: .init(),
                localMediaContext: .init(accountID: "xtream", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await xtreamProvider.teardown() }

        async let warmOne: Void = xtreamProvider.warmLiveTVConnection()
        async let warmTwo: Void = xtreamProvider.warmLiveTVConnection()
        _ = await (warmOne, warmTwo)

        let warmRequests = IPTVFixture.state.requests
        XCTAssertEqual(warmRequests.count, 2, "Concurrent warmups must coalesce to 1 Xtream auth + 1 origin HEAD.")
        let headRequest = try XCTUnwrap(warmRequests.first { $0.httpMethod == "HEAD" })
        XCTAssertEqual(headRequest.url?.absoluteString, "https://provider.test/")
        XCTAssertNil(headRequest.value(forHTTPHeaderField: "X-Custom-Auth"))

        IPTVFixture.state.reset()
        IPTVFixture.state.handler = xtreamHandler
        let lease = try await xtreamProvider.openLiveTVChannel(id: "live:42")
        addTeardownBlock { await lease.close() }
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else {
            return XCTFail("Expected authenticated HTTP locator.")
        }
        _ = try await xtreamProvider.resolveHTTPResource(locator)
        XCTAssertTrue(
            IPTVFixture.state.requests.isEmpty,
            "First channel open after warmup must reuse pre-authenticated Xtream state with zero synchronous API calls."
        )
    }

    func testBackgroundXtreamReauthenticationRevokesExpiredAccountWithoutFakingFreshnessOnOutage() async throws {
        let stateLock = NSLock()
        var authMode = "active"
        let handler: @Sendable (URLRequest) throws -> IPTVFixture.Response = { request in
            let query = Dictionary(uniqueKeysWithValues: (
                URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            ).map { ($0.name, $0.value ?? "") })
            switch query["action"] {
            case nil:
                let current = stateLock.withLock { authMode }
                if current == "timeout" { throw URLError(.timedOut) }
                if current == "expired" {
                    return (200, [:], Data(#"{"user_info":{"auth":1,"status":"Expired"}}"#.utf8))
                }
                return (200, [:], Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8))
            case "get_live_categories":
                return (200, [:], Data("[]".utf8))
            case "get_live_streams":
                return (200, [:], Data(#"[{"stream_id":7,"name":"Channel Seven"}]"#.utf8))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        IPTVFixture.state.handler = handler
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "viewer", password: "secret"
        )
        let client = try IPTVClient(
            credential: credential, directory: temporaryDirectory(), configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await client.cancel() }
        _ = try await client.liveChannels()
        let record = try await client.record("live:7")

        IPTVFixture.state.reset()
        IPTVFixture.state.handler = handler
        stateLock.withLock { authMode = "timeout" }
        await client.backdateAuthenticationForTesting(by: 305)
        _ = try await client.delivery(for: record)
        await client.awaitBackgroundAuthenticationForTesting()
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)

        // Within the 15s transient-error cooldown, rapid zaps do not spam player_api.php.
        _ = try await client.delivery(for: record)
        XCTAssertEqual(IPTVFixture.state.requests.count, 1)

        // Once the cooldown is cleared, authentication is still older than 300s (not faked as fresh)
        // and an Expired response revokes cached auth so the next delivery surfaces IPTVError.expired.
        stateLock.withLock { authMode = "expired" }
        await client.backdateAuthenticationForTesting(by: 1)
        _ = try await client.delivery(for: record)
        await client.awaitBackgroundAuthenticationForTesting()
        XCTAssertEqual(IPTVFixture.state.requests.count, 2)

        do {
            _ = try await client.delivery(for: record)
            XCTFail("Revoked background auth must force synchronous validation on the next delivery.")
        } catch {
            XCTAssertEqual(error as? IPTVError, .expired)
        }
    }

    func testTeardownPreventsLateWarmupFromResurrectingSharedPlaybackHTTP() async throws {
        let root = temporaryDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let handler: @Sendable (URLRequest) throws -> IPTVFixture.Response = { request in
            if request.httpMethod == "HEAD" { return (200, [:], Data()) }
            let query = Dictionary(uniqueKeysWithValues: (
                URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            ).map { ($0.name, $0.value ?? "") })
            switch query["action"] {
            case nil:
                return (200, [:], Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8))
            case "get_live_categories", "get_vod_categories", "get_series_categories",
                 "get_vod_streams", "get_series":
                return (200, [:], Data("[]".utf8))
            case "get_live_streams":
                return (200, [:], Data(#"[{"stream_id":42,"name":"Fast Channel"}]"#.utf8))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        IPTVFixture.state.handler = handler
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test/player_api.php")),
            username: "viewer", password: "secret"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Provider", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        IPTVFixture.state.reset()
        IPTVFixture.state.handler = handler
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "provider", credentialRevision: .init(),
                localMediaContext: .init(accountID: "provider", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )

        await provider.teardown()
        await provider.warmLiveTVConnection()

        let hasHTTP = await provider.hasSharedPlaybackHTTPForTesting
        XCTAssertFalse(hasHTTP, "Late warmup after teardown must not allocate a new sharedPlaybackHTTP.")
        XCTAssertTrue(IPTVFixture.state.requests.isEmpty, "Late warmup after teardown must not hit the network.")
    }

    func testColdStartConcurrentAuthenticateAndDeliveryCoalesceSingleAuthRequest() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let server = try IPTVTestHTTPServer { request in
            if request.contains("action=get_live_categories") {
                return .init(data: Data("[]".utf8), headers: ["Content-Type": "application/json"])
            }
            if request.contains("action=get_live_streams") {
                return .init(
                    data: Data(#"[{"stream_id":9,"name":"Channel Nine"}]"#.utf8),
                    headers: ["Content-Type": "application/json"]
                )
            }
            return .init(
                data: Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8),
                headers: ["Content-Type": "application/json"],
                headerDelay: .milliseconds(150)
            )
        }
        let origin = try await server.start()
        addTeardownBlock { await server.stop() }
        let credential = try IPTVCredential(
            mode: .xtream, address: origin, username: "viewer", password: "secret"
        )
        let seeder = try IPTVClient(credential: credential, directory: directory)
        addTeardownBlock { await seeder.cancel() }
        _ = try await seeder.liveChannels()
        let record = try await seeder.record("live:9")
        await seeder.cancel()

        let before = await server.requestCount
        let coldClient = try IPTVClient(credential: credential, directory: directory)
        addTeardownBlock { await coldClient.cancel() }

        async let warmupAuth: Void = coldClient.authenticate()
        async let delivery = coldClient.delivery(for: record)
        _ = try await (warmupAuth, delivery)

        let authRequests = await server.requestCount - before
        XCTAssertEqual(authRequests, 1, "Cold-start warmup and concurrent delivery must share one authentication request.")
    }

    func testBackgroundAuthCancellationAfterSuspensionDoesNotClobberReplacementTask() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let authCountLock = NSLock()
        var authCount = 0
        let firstAuthStarted = expectation(description: "first background auth started")
        let secondAuthStarted = expectation(description: "second background auth started")
        let releaseGate = IPTVAuthReleaseGate()
        let server = try IPTVTestHTTPServer(
            beforeBodyChunk: {
                await releaseGate.wait()
            },
            respond: { request in
                if request.contains("action=get_live_categories") {
                    return .init(data: Data("[]".utf8), headers: ["Content-Type": "application/json"])
                }
                if request.contains("action=get_live_streams") {
                    return .init(
                        data: Data(#"[{"stream_id":11,"name":"Channel Eleven"}]"#.utf8),
                        headers: ["Content-Type": "application/json"]
                    )
                }
                let index = authCountLock.withLock {
                    authCount += 1
                    return authCount
                }
                if index == 2 { firstAuthStarted.fulfill() }
                if index == 3 { secondAuthStarted.fulfill() }
                return .init(
                    data: Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8),
                    headers: ["Content-Type": "application/json"],
                    chunkSize: 16
                )
            }
        )
        let origin = try await server.start()
        addTeardownBlock {
            await releaseGate.releaseAll()
            await server.stop()
        }
        let lifecycle = ApplicationStorageLifecycle()
        let credential = try IPTVCredential(
            mode: .xtream, address: origin, username: "viewer", password: "secret"
        )
        let client = try IPTVClient(
            credential: credential, directory: directory, storageLifecycle: lifecycle
        )
        addTeardownBlock { await client.cancel() }

        // Allow initial catalog load and initial auth (#1) through immediately.
        await releaseGate.setBlocked(false)
        _ = try await client.liveChannels()
        let record = try await client.record("live:11")

        // Block body delivery for background auth #1 (#2 overall) so it is suspended in-flight.
        await releaseGate.setBlocked(true)
        await client.backdateAuthenticationForTesting(by: 305)
        _ = try await client.delivery(for: record)
        await fulfillment(of: [firstAuthStarted], timeout: 5)

        // Suspend then resume before the cancelled task #1 unwinds, starting replacement task #2 (#3 overall).
        await lifecycle.setApplicationActive(false, revision: 1)
        await lifecycle.setApplicationActive(true, revision: 2)
        _ = try await client.delivery(for: record)
        await fulfillment(of: [secondAuthStarted], timeout: 5)

        // Give cancelled task #1 a chance to unwind its defer block while task #2 is still blocked in flight.
        try await Task.sleep(for: .milliseconds(100))

        // A subsequent zap while task #2 is still in flight must NOT spawn a third background auth.
        _ = try await client.delivery(for: record)
        try await Task.sleep(for: .milliseconds(100))
        let countWhileSecondInFlight = authCountLock.withLock { authCount }
        XCTAssertEqual(
            countWhileSecondInFlight, 3,
            "Cancelled pre-suspension background auth must not clobber the replacement backgroundAuthTask."
        )
        await releaseGate.releaseAll()
        await client.awaitBackgroundAuthenticationForTesting()
    }

    func testStaleBackgroundAuthFailureAfterSuspensionDoesNotOverwriteReplacementAuth() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let authCountLock = NSLock()
        var authCount = 0
        let server = try IPTVTestHTTPServer { request in
            if request.contains("action=get_live_categories") {
                return .init(data: Data("[]".utf8), headers: ["Content-Type": "application/json"])
            }
            if request.contains("action=get_live_streams") {
                return .init(
                    data: Data(#"[{"stream_id":12,"name":"Channel Twelve"}]"#.utf8),
                    headers: ["Content-Type": "application/json"]
                )
            }
            let index = authCountLock.withLock {
                authCount += 1
                return authCount
            }
            if index == 2 {
                return .init(data: Data(), status: 401, headers: ["Content-Type": "text/plain"])
            }
            if index == 4 {
                return .init(data: Data(), status: 500, headers: ["Content-Type": "text/plain"])
            }
            return .init(
                data: Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8),
                headers: ["Content-Type": "application/json"]
            )
        }
        let origin = try await server.start()
        addTeardownBlock { await server.stop() }
        let lifecycle = ApplicationStorageLifecycle()
        let credential = try IPTVCredential(
            mode: .xtream, address: origin, username: "viewer", password: "secret"
        )
        let client = try IPTVClient(
            credential: credential, directory: directory, storageLifecycle: lifecycle
        )
        addTeardownBlock { await client.cancel() }

        _ = try await client.liveChannels()
        let record = try await client.record("live:12")

        // Phase 1: stale 401 must not wipe out a replacement background auth's authenticatedAt.
        let authErrorParked = expectation(description: "stale 401 parked before committing failure")
        let releaseAuthError = IPTVAuthReleaseGate()
        await releaseAuthError.setBlocked(true)
        addTeardownBlock { await releaseAuthError.releaseAll() }
        await client.setBeforeBackgroundAuthFailureCommitForTesting {
            authErrorParked.fulfill()
            await releaseAuthError.wait()
        }
        await client.backdateAuthenticationForTesting(by: 305)
        _ = try await client.delivery(for: record)
        await fulfillment(of: [authErrorParked], timeout: 5)
        await client.setBeforeBackgroundAuthFailureCommitForTesting(nil)

        await lifecycle.setApplicationActive(false, revision: 1)
        await lifecycle.setApplicationActive(true, revision: 2)
        _ = try await client.delivery(for: record)
        await client.awaitBackgroundAuthenticationForTesting()
        await releaseAuthError.releaseAll()
        try await Task.sleep(for: .milliseconds(50))

        let authenticatedAfterStale401 = await client.isAuthenticatedForTesting
        XCTAssertTrue(
            authenticatedAfterStale401,
            "Stale pre-suspension 401 must not clear authenticatedAt after replacement auth succeeded."
        )

        // Phase 2: stale 500 must not set backgroundAuthRetryAfter on a replacement session.
        let transientErrorParked = expectation(description: "stale 500 parked before committing backoff")
        let releaseTransientError = IPTVAuthReleaseGate()
        await releaseTransientError.setBlocked(true)
        addTeardownBlock { await releaseTransientError.releaseAll() }
        await client.setBeforeBackgroundAuthFailureCommitForTesting {
            transientErrorParked.fulfill()
            await releaseTransientError.wait()
        }
        await client.backdateAuthenticationForTesting(by: 305)
        _ = try await client.delivery(for: record)
        await fulfillment(of: [transientErrorParked], timeout: 5)
        await client.setBeforeBackgroundAuthFailureCommitForTesting(nil)

        await lifecycle.setApplicationActive(false, revision: 3)
        await lifecycle.setApplicationActive(true, revision: 4)
        _ = try await client.delivery(for: record)
        await client.awaitBackgroundAuthenticationForTesting()
        await releaseTransientError.releaseAll()
        try await Task.sleep(for: .milliseconds(50))

        let hasRetryAfterStale500 = await client.hasBackgroundAuthRetryAfterForTesting
        XCTAssertFalse(
            hasRetryAfterStale500,
            "Stale pre-suspension 500 must not poison replacement auth with backgroundAuthRetryAfter."
        )
    }

    func testCancelledWarmConnectionCancelsInFlightAuthAndSkipsOriginWarmup() async throws {
        let root = temporaryDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lock = NSLock()
        var authCount = 0
        var headCount = 0
        let warmupAuthStarted = expectation(description: "warmup auth request reached server")
        let releaseGate = IPTVAuthReleaseGate()
        let server = try IPTVTestHTTPServer(
            beforeBodyChunk: {
                await releaseGate.wait()
            },
            respond: { request in
                if request.hasPrefix("HEAD ") {
                    lock.withLock { headCount += 1 }
                    return .init(data: Data(), headers: ["Content-Type": "text/plain"])
                }
                if request.contains("action=get_live_categories")
                    || request.contains("action=get_vod_categories")
                    || request.contains("action=get_series_categories")
                    || request.contains("action=get_vod_streams")
                    || request.contains("action=get_series") {
                    return .init(data: Data("[]".utf8), headers: ["Content-Type": "application/json"])
                }
                if request.contains("action=get_live_streams") {
                    return .init(
                        data: Data(#"[{"stream_id":42,"name":"Fast Channel"}]"#.utf8),
                        headers: ["Content-Type": "application/json"]
                    )
                }
                let index = lock.withLock {
                    authCount += 1
                    return authCount
                }
                if index == 2 { warmupAuthStarted.fulfill() }
                return .init(
                    data: Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8),
                    headers: ["Content-Type": "application/json"],
                    chunkSize: 16
                )
            }
        )
        let origin = try await server.start()
        addTeardownBlock {
            await releaseGate.releaseAll()
            await server.stop()
        }
        let credential = try IPTVCredential(
            mode: .xtream, address: origin, username: "viewer", password: "secret"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Provider", deviceID: "fixture",
            cacheDirectory: root
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "provider", credentialRevision: .init(),
                localMediaContext: .init(accountID: "provider", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root
        )
        addTeardownBlock { await provider.teardown() }

        await releaseGate.setBlocked(true)
        let cancelledWarmup = Task { await provider.warmLiveTVConnection() }
        await fulfillment(of: [warmupAuthStarted], timeout: 5)
        cancelledWarmup.cancel()
        await cancelledWarmup.value
        await releaseGate.releaseAll()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(
            lock.withLock { headCount }, 0,
            "Cancelling the warmup caller must cancel in-flight warmup before sending HEAD origin warmup."
        )

        // A cancelled warmup must not trigger the 30-second throttle; the next warmup should run immediately.
        await provider.warmLiveTVConnection()
        XCTAssertEqual(
            lock.withLock { headCount }, 1,
            "Subsequent uncancelled warmup must proceed immediately and send HEAD origin warmup."
        )
    }

    private func checkPlayback(_ credential: IPTVCredential) async throws {
        let root = temporaryDirectory()
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Private", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let metadata = String(decoding: try JSONEncoder().encode(Account(id: "account", from: session)), as: UTF8.self)
        for secret in ["fixture-password", "fixture-bearer", "fixture-cookie", "fixture-key", "playlist-fixture"] {
            XCTAssertFalse(metadata.contains(secret))
        }
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "account", profileID: "auth", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        do {
            let channels = try await provider.liveTVChannels()
            let channel = try XCTUnwrap(channels.first)
            let lease = try await provider.openLiveTVChannel(id: channel.id)
            do {
                guard case .authenticatedHTTP(let locator) = lease.playbackSource else {
                    throw XCTUnwrapError.missingLocator
                }
                let url = try await provider.resolveHTTPResource(locator)
                XCTAssertEqual(url.host, "127.0.0.1")
                let network = URLSession(configuration: .ephemeral)
                defer { network.invalidateAndCancel() }
                var request = URLRequest(url: url)
                request.timeoutInterval = 10
                let (data, response) = try await network.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                XCTAssertEqual(String(decoding: data, as: UTF8.self), "authorized-media")
            } catch {
                await lease.close()
                throw error
            }
            await lease.close()
        } catch {
            await provider.teardown()
            throw error
        }
        await provider.teardown()
    }

    private func temporaryDirectory() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        }
        return root
    }

    private enum XCTUnwrapError: Error { case missingLocator }
}

private actor IPTVAuthReleaseGate {
    private var blocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func setBlocked(_ value: Bool) {
        blocked = value
        if !value { releaseAll() }
    }

    func wait() async {
        guard blocked else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func releaseAll() {
        blocked = false
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}
