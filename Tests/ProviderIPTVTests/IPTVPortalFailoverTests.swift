import CoreModels
import CoreNetworking
import Foundation
import os
@testable import ProviderIPTV
import XCTest

private final class PortalFailoverURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Response = (Int, [String: String], Data)
    private static let state = OSAllocatedUnfairLock<(@Sendable (URLRequest) throws -> Response)?>(initialState: nil)

    static func configuration(handler: @escaping @Sendable (URLRequest) throws -> Response) -> URLSessionConfiguration {
        state.withLock { $0 = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PortalFailoverURLProtocol.self]
        return configuration
    }

    static func reset() {
        state.withLock { $0 = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".test") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    override func startLoading() {
        let request = self.request
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, !self.cancelled.withLock({ $0 }) else { return }
            do {
                guard let handler = Self.state.withLock({ $0 }) else { throw URLError(.unsupportedURL) }
                let (status, headers, data) = try handler(request)
                guard !self.cancelled.withLock({ $0 }) else { return }
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: XCTUnwrap(request.url), statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers
                ))
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty { self.client?.urlProtocol(self, didLoad: data) }
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                guard !self.cancelled.withLock({ $0 }) else { return }
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {
        cancelled.withLock { $0 = true }
    }
}

final class IPTVPortalFailoverTests: XCTestCase {
    override func tearDown() {
        PortalFailoverURLProtocol.reset()
        super.tearDown()
    }

    func testCredentialNormalizesDeduplicatesAndPreservesIdentityForAlternateAddresses() throws {
        let primary = try XCTUnwrap(URL(string: "http://primary.test/player_api.php?foo=bar"))
        let backup1 = try XCTUnwrap(URL(string: "http://backup-1.test/"))
        let backup1Dup = try XCTUnwrap(URL(string: "http://BACKUP-1.test:80/player_api.php"))
        let primaryDup = try XCTUnwrap(URL(string: "http://primary.test:80/"))
        let backup2 = try XCTUnwrap(URL(string: "https://backup-2.test:8443/panel/"))

        let credential = try IPTVCredential(
            mode: .xtream,
            address: primary,
            username: "u",
            password: "p",
            headers: ["X-Custom": "secret"],
            alternateAddresses: [primaryDup, backup1, backup1Dup, backup2]
        )

        XCTAssertEqual(credential.address.absoluteString, "http://primary.test")
        XCTAssertEqual(
            credential.alternateAddresses.map(\.absoluteString),
            ["http://backup-1.test", "https://backup-2.test:8443/panel"]
        )
        XCTAssertEqual(
            credential.portalAddresses.map(\.absoluteString),
            ["http://primary.test", "http://backup-1.test", "https://backup-2.test:8443/panel"]
        )

        // Custom headers apply to all configured portals, never to unrelated hosts.
        XCTAssertEqual(credential.headers(for: try XCTUnwrap(URL(string: "http://backup-1.test/live/u/p/1.ts"))), ["X-Custom": "secret"])
        XCTAssertEqual(credential.headers(for: try XCTUnwrap(URL(string: "https://backup-2.test:8443/panel/live/u/p/1.ts"))), ["X-Custom": "secret"])
        XCTAssertEqual(credential.headers(for: try XCTUnwrap(URL(string: "http://other.test/live/u/p/1.ts"))), [:])

        // Encode/decode round-trip preserves alternate addresses, identity, and catalogKey.
        let decoded = try IPTVCredential.decode(try credential.encoded())
        XCTAssertEqual(decoded, credential)

        // Replacing alternates preserves identity and catalogKey.
        let replaced = try credential.replacingAlternateAddresses([backup2])
        XCTAssertEqual(replaced.identity, credential.identity)
        XCTAssertEqual(replaced.catalogKey, credential.catalogKey)
        XCTAssertEqual(replaced.alternateAddresses.map(\.absoluteString), ["https://backup-2.test:8443/panel"])
    }

    func testPortalPoolRanksFastestHealthyAndDemotesDegradedUntilCooldownExpires() async throws {
        let p0 = try XCTUnwrap(URL(string: "http://p0.test"))
        let p1 = try XCTUnwrap(URL(string: "http://p1.test"))
        let p2 = try XCTUnwrap(URL(string: "http://p2.test"))

        let now = OSAllocatedUnfairLock(initialState: TimeInterval(100))
        let pool = IPTVPortalPool(portals: [p0, p1, p2], cooldownSeconds: 60) {
            now.withLock { $0 }
        }

        _ = await pool.applyProbeResults([
            .init(portal: p0, rtt: 0.320, allowedOutputFormats: ["ts"], failed: false),
            .init(portal: p1, rtt: 0.095, allowedOutputFormats: ["ts"], failed: false),
            .init(portal: p2, rtt: nil, allowedOutputFormats: nil, failed: true)
        ])

        var ordered = await pool.orderedPortals()
        XCTAssertEqual(ordered, [p1, p0, p2])
        let activeAfterProbe = await pool.activePortal()
        XCTAssertEqual(activeAfterProbe, p1)

        now.withLock { $0 = 110 }
        await pool.recordFailure(p1)
        ordered = await pool.orderedPortals()
        XCTAssertEqual(ordered.first, p0)
        XCTAssertEqual(ordered.last, p1)

        now.withLock { $0 = 200 }
        await pool.recordSuccess(p2, rtt: 0.050, promote: true)
        let activeAfterRecovery = await pool.activePortal()
        XCTAssertEqual(activeAfterRecovery, p2)
    }

    func testPortalRewritingAndShouldFailOverPolicy() throws {
        let p0 = try XCTUnwrap(URL(string: "http://p0.test/sub"))
        let p1 = try XCTUnwrap(URL(string: "https://p1.test:8443"))
        let stream = try XCTUnwrap(URL(string: "http://p0.test/sub/live/u/p/42.ts?token=abc"))
        let rewritten = IPTVPortalPool.rewriting(stream, from: p0, to: p1)
        XCTAssertEqual(rewritten?.absoluteString, "https://p1.test:8443/live/u/p/42.ts?token=abc")

        let cdn = try XCTUnwrap(URL(string: "http://cdn-edge.other.test/live/42.ts"))
        XCTAssertNil(IPTVPortalPool.rewriting(cdn, from: p0, to: p1))

        XCTAssertTrue(IPTVPortalPool.shouldFailOver(after: IPTVError.httpStatus(502)))
        XCTAssertTrue(IPTVPortalPool.shouldFailOver(after: IPTVError.httpStatus(522)))
        XCTAssertTrue(IPTVPortalPool.shouldFailOver(after: URLError(.cannotFindHost)))
        XCTAssertTrue(IPTVPortalPool.shouldFailOver(after: URLError(.timedOut)))

        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: IPTVError.authentication))
        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: IPTVError.expired))
        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: AppError.conflict))
        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: AppError.rateLimited(retryAfter: 5)))
        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: IPTVError.httpStatus(509)))
        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: AppError.notFound))
        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: AppError.accessRestricted))
        XCTAssertFalse(IPTVPortalPool.shouldFailOver(after: CancellationError()))
    }

    func testWarmConnectionSelectsFastestPortalAndOpensNextLiveStreamThere() async throws {
        let authJSON = Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8)
        let channelsJSON = Data(#"[{"stream_id":101,"name":"News One","category_id":"1"}]"#.utf8)
        let categoriesJSON = Data(#"[{"category_id":"1","category_name":"News"}]"#.utf8)
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)

        let liveHostsSeen = OSAllocatedUnfairLock(initialState: [String]())
        let authHostsSeen = OSAllocatedUnfairLock(initialState: [String]())

        let config = PortalFailoverURLProtocol.configuration { request in
            let url = try XCTUnwrap(request.url)
            let host = url.host ?? ""
            if url.path.hasPrefix("/live/") {
                liveHostsSeen.withLock { $0.append(host) }
                return (200, ["Content-Type": "video/mp2t"], tsPayload)
            }
            let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "action" })?.value
            if url.lastPathComponent == "player_api.php", action == nil {
                authHostsSeen.withLock { $0.append(host) }
            }
            if action == "get_live_categories" { return (200, [:], categoriesJSON) }
            if action == "get_live_streams" { return (200, [:], channelsJSON) }
            if action == "get_vod_categories" || action == "get_vod_streams"
                || action == "get_series_categories" || action == "get_series" {
                return (200, [:], Data("[]".utf8))
            }
            if host == "slow-primary.test" {
                Thread.sleep(forTimeInterval: 0.18)
                return (200, [:], authJSON)
            }
            if host == "down-backup.test" {
                return (502, [:], Data("Bad Gateway".utf8))
            }
            return (200, [:], authJSON)
        }

        let root = temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .xtream,
            address: XCTUnwrap(URL(string: "http://slow-primary.test")),
            username: "u",
            password: "p",
            alternateAddresses: [
                XCTUnwrap(URL(string: "http://down-backup.test")),
                XCTUnwrap(URL(string: "http://fast-backup.test"))
            ]
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: config
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "account", profileID: "fixture", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: config
        )
        addTeardownBlock { await provider.teardown() }

        authHostsSeen.withLock { $0.removeAll() }
        await provider.warmLiveTVConnection()
        XCTAssertEqual(authHostsSeen.withLock { $0 }, ["fast-backup.test"])

        let lease = try await provider.openLiveTVChannel(id: "live:101")
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else {
            return XCTFail("Expected authenticated HTTP playback locator")
        }
        let localURL = try await provider.resolveHTTPResource(locator)
        let (data, response) = try await URLSession.shared.data(from: localURL)
        await lease.close()

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, tsPayload)
        XCTAssertEqual(liveHostsSeen.withLock { $0 }, ["fast-backup.test"])
    }

    func testLivePlaybackProxyFailsOverSequentiallyWithoutRacingStreamsAndSkipsFailoverOnConnectionLimit() async throws {
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)
        let activeStreams = OSAllocatedUnfairLock(initialState: 0)
        let maxConcurrentStreams = OSAllocatedUnfairLock(initialState: 0)
        let attemptedHosts = OSAllocatedUnfairLock(initialState: [String]())

        let config = PortalFailoverURLProtocol.configuration { request in
            let host = request.url?.host ?? ""
            attemptedHosts.withLock { $0.append(host) }
            let concurrent = activeStreams.withLock { value -> Int in
                value += 1
                return value
            }
            maxConcurrentStreams.withLock { $0 = max($0, concurrent) }
            defer { activeStreams.withLock { $0 -= 1 } }

            if host == "dead-primary.test" {
                return (502, ["Content-Type": "text/html"], Data("Bad Gateway".utf8))
            }
            if host == "limit-primary.test" {
                return (503, ["Content-Type": "application/json"], Data(#"{"error":"maximum connection limits reached"}"#.utf8))
            }
            return (200, ["Content-Type": "video/mp2t"], tsPayload)
        }

        let p0 = try XCTUnwrap(URL(string: "http://dead-primary.test"))
        let p1 = try XCTUnwrap(URL(string: "http://healthy-backup.test"))
        let pool = IPTVPortalPool(portals: [p0, p1])
        let proxy = try IPTVPlaybackProxy(
            origin: try XCTUnwrap(URL(string: "http://dead-primary.test/live/u/p/101.ts")),
            headers: [:],
            configuration: config,
            originPortal: p0,
            alternateOrigins: [
                .init(portal: p1, url: try XCTUnwrap(URL(string: "http://healthy-backup.test/live/u/p/101.ts")))
            ],
            portalPool: pool
        )
        let localURL = try await proxy.start()
        let (data, response) = try await URLSession.shared.data(from: localURL)
        await proxy.stop()

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, tsPayload)
        XCTAssertEqual(attemptedHosts.withLock { $0 }, ["dead-primary.test", "healthy-backup.test"])
        XCTAssertEqual(maxConcurrentStreams.withLock { $0 }, 1)
        let promotedPortal = await pool.activePortal()
        XCTAssertEqual(promotedPortal, p1)

        attemptedHosts.withLock { $0.removeAll() }
        let limitPortal = try XCTUnwrap(URL(string: "http://limit-primary.test"))
        let limitPool = IPTVPortalPool(portals: [limitPortal, p1])
        let limitProxy = try IPTVPlaybackProxy(
            origin: try XCTUnwrap(URL(string: "http://limit-primary.test/live/u/p/101.ts")),
            headers: [:],
            configuration: config,
            originPortal: limitPortal,
            alternateOrigins: [
                .init(portal: p1, url: try XCTUnwrap(URL(string: "http://healthy-backup.test/live/u/p/101.ts")))
            ],
            portalPool: limitPool
        )
        let limitLocalURL = try await limitProxy.start()
        let (_, limitResponse) = try await URLSession.shared.data(from: limitLocalURL)
        await limitProxy.stop()

        XCTAssertEqual((limitResponse as? HTTPURLResponse)?.statusCode, 503)
        XCTAssertEqual(attemptedHosts.withLock { $0 }, ["limit-primary.test"])
        let remainingPortal = await limitPool.activePortal()
        XCTAssertEqual(remainingPortal, limitPortal)
    }

    func testDirectLiveManifestRefusalDoesNotTryAnAlternate() async throws {
        let primary = try XCTUnwrap(URL(string: "https://primary.test"))
        let alternate = try XCTUnwrap(URL(string: "https://alternate.test"))
        let attempts = OSAllocatedUnfairLock(initialState: [String]())
        let config = PortalFailoverURLProtocol.configuration { request in
            let host = try XCTUnwrap(request.url?.host)
            let count = attempts.withLock { $0.append(host); return $0.count }
            if count > 1 { return (403, [:], Data()) }
            let manifest = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nsegment.ts\n"
            return (200, ["Content-Type": "application/vnd.apple.mpegurl"], Data(manifest.utf8))
        }
        let proxy = try IPTVPlaybackProxy(
            origin: primary.appendingPathComponent("channel.m3u8"), headers: [:], configuration: config,
            originPortal: primary,
            alternateOrigins: [.init(portal: alternate, url: alternate.appendingPathComponent("channel.m3u8"))]
        )
        addTeardownBlock { await proxy.stop() }
        let request = URLRequest(url: try await proxy.start(), cachePolicy: .reloadIgnoringLocalCacheData)
        let (_, initial) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((initial as? HTTPURLResponse)?.statusCode, 200)
        let (_, refresh) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((refresh as? HTTPURLResponse)?.statusCode, 403)
        XCTAssertEqual(attempts.withLock { $0 }, ["primary.test", "primary.test"])
    }

    func testAlternateGuideUsesTheOriginalGuidesHeaderOverride() async throws {
        let primary = try XCTUnwrap(URL(string: "https://primary.test"))
        let alternate = try XCTUnwrap(URL(string: "https://alternate.test"))
        let guide = primary.appendingPathComponent("guide.xml")
        let config = PortalFailoverURLProtocol.configuration { request in
            guard request.url?.host == alternate.host else { return (502, [:], Data()) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Fixture-Key"), "guide")
            return (200, [:], Data("<tv/>".utf8))
        }
        let credential = try IPTVCredential(
            mode: .playlist, address: primary.appendingPathComponent("list.m3u"),
            headers: ["X-Fixture-Key": "playlist"], guideURL: guide,
            guideHeaders: ["X-Fixture-Key": "guide"], alternateAddresses: [alternate]
        )
        let client = try IPTVClient(credential: credential, directory: temporaryDirectory(), configuration: config)
        addTeardownBlock { await client.cancel() }
        let data = try await client.guideData(from: guide)
        XCTAssertEqual(data, Data("<tv/>".utf8))
    }

    func testLiveProxyReturnsToOriginalServerWhenBackupFails() async throws {
        let primary = try XCTUnwrap(URL(string: "https://primary.test"))
        let backup = try XCTUnwrap(URL(string: "https://backup.test"))
        let primaryRecovered = OSAllocatedUnfairLock(initialState: false)
        let attempts = OSAllocatedUnfairLock(initialState: [String]())
        let payload = Data(repeating: 0x47, count: 188 * 4)
        let config = PortalFailoverURLProtocol.configuration { request in
            let host = try XCTUnwrap(request.url?.host)
            attempts.withLock { $0.append(host) }
            let healthyHost = primaryRecovered.withLock { $0 } ? primary.host : backup.host
            guard host == healthyHost else { return (502, [:], Data()) }
            return (200, ["Content-Type": "video/mp2t"], payload)
        }
        let proxy = try IPTVPlaybackProxy(
            origin: primary.appendingPathComponent("channel.ts"), headers: [:], configuration: config,
            originPortal: primary,
            alternateOrigins: [.init(portal: backup, url: backup.appendingPathComponent("channel.ts"))]
        )
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        let (first, _) = try await URLSession.shared.data(for: request)
        XCTAssertEqual(first, payload)

        primaryRecovered.withLock { $0 = true }
        let (second, _) = try await URLSession.shared.data(for: request)
        XCTAssertEqual(second, payload)
        XCTAssertEqual(attempts.withLock { $0 }, ["primary.test", "backup.test", "backup.test", "primary.test"])
    }

    func testPlaylistProviderFailsOverAcrossBackupServerAddressesForImportAndStream() async throws {
        let m3u = Data("""
        #EXTM3U
        #EXTINF:-1 tvg-id="news.1",News One
        http://dead-playlist.test/live/stream-1.ts
        """.utf8)
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)
        let hostsSeen = OSAllocatedUnfairLock(initialState: [String]())

        let config = PortalFailoverURLProtocol.configuration { request in
            let url = try XCTUnwrap(request.url)
            let host = url.host ?? ""
            hostsSeen.withLock { $0.append("\(request.httpMethod ?? "GET"):\(host)\(url.path)") }
            if host == "dead-playlist.test" {
                throw URLError(.cannotFindHost)
            }
            if url.path == "/lineup.m3u" {
                return (200, ["Content-Type": "audio/x-mpegurl"], m3u)
            }
            if url.path == "/live/stream-1.ts" {
                return (200, ["Content-Type": "video/mp2t"], tsPayload)
            }
            return (200, [:], Data())
        }

        let root = temporaryDirectory()
        let credential = try IPTVCredential(
            mode: .playlist,
            address: XCTUnwrap(URL(string: "http://dead-playlist.test/lineup.m3u?token=abc")),
            headers: ["Authorization": "Bearer secret-token"],
            alternateAddresses: [
                XCTUnwrap(URL(string: "http://backup-playlist.test"))
            ]
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Playlist", deviceID: "fixture",
            cacheDirectory: root, configuration: config
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "playlist-account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "playlist-account", profileID: "fixture", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: config
        )
        addTeardownBlock { await provider.teardown() }

        let channels = try await provider.liveTVChannels()
        XCTAssertEqual(channels.count, 1)

        hostsSeen.withLock { $0.removeAll() }
        await provider.warmLiveTVConnection()

        let lease = try await provider.openLiveTVChannel(id: channels[0].id)
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else {
            return XCTFail("Expected authenticated HTTP playback locator")
        }
        let localURL = try await provider.resolveHTTPResource(locator)
        let (data, response) = try await URLSession.shared.data(from: localURL)
        await lease.close()

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, tsPayload)
        XCTAssertTrue(hostsSeen.withLock { $0 }.contains("GET:backup-playlist.test/live/stream-1.ts"))
    }

    func testSameHostAccountsUseTheirOwnBackupListsAndHeaders() async throws {
        let primary = try XCTUnwrap(URL(string: "https://shared.test/list.m3u"))
        let playlist = Data("""
        #EXTM3U
        #EXTINF:-1 tvg-id="news",News
        https://shared.test/live/news.ts
        """.utf8)
        let payload = Data(repeating: 0x47, count: 188 * 4)
        let attempts = OSAllocatedUnfairLock(initialState: [String]())
        let config = PortalFailoverURLProtocol.configuration { request in
            let url = try XCTUnwrap(request.url)
            if url == primary { return (200, [:], playlist) }
            guard url.path == "/live/news.ts" else { throw URLError(.unsupportedURL) }
            let host = try XCTUnwrap(url.host)
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? "missing"
            attempts.withLock { $0.append("\(host) \(auth)") }
            switch (host, auth) {
            case ("a.test", "Bearer fixture-a"), ("b3.test", "Bearer fixture-b"):
                return (200, ["Content-Type": "video/mp2t"], payload)
            default:
                return (502, [:], Data())
            }
        }
        let root = temporaryDirectory()
        func account(_ id: String, backups: [String]) async throws -> IPTVProvider {
            let credential = try IPTVCredential(
                mode: .playlist, address: primary, headers: ["Authorization": "Bearer fixture-\(id)"],
                alternateAddresses: try backups.map { try XCTUnwrap(URL(string: "https://\($0).test")) }
            )
            let session = try await IPTVProvider.signIn(
                credential: credential, name: id, deviceID: "fixture", cacheDirectory: root, configuration: config
            )
            let provider = try IPTVProvider(context: .init(
                session: session, accountID: id, credentialRevision: .init(),
                localMediaContext: .init(accountID: id, profileID: "shared-viewer", profileNamespace: nil)
            ), cacheDirectory: root, configuration: config)
            addTeardownBlock { await provider.teardown() }
            return provider
        }
        func play(_ provider: IPTVProvider) async throws {
            let channels = try await provider.liveTVChannels()
            let channel = try XCTUnwrap(channels.first)
            let lease = try await provider.openLiveTVChannel(id: channel.id)
            guard case .authenticatedHTTP(let locator) = lease.playbackSource else {
                await lease.close()
                return XCTFail("Expected authenticated playback")
            }
            let url = try await provider.resolveHTTPResource(locator)
            let (body, response) = try await URLSession.shared.data(from: url)
            await lease.close()
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(body, payload)
        }

        let a = try await account("a", backups: ["a"])
        let b = try await account("b", backups: ["b1", "b2", "b3"])
        try await play(a)
        try await play(b)
        try await play(a) // B's promotion must not replace A's preferred server.
        XCTAssertEqual(attempts.withLock { $0 }, [
            "shared.test Bearer fixture-a", "a.test Bearer fixture-a",
            "shared.test Bearer fixture-b", "b1.test Bearer fixture-b", "b2.test Bearer fixture-b", "b3.test Bearer fixture-b",
            "a.test Bearer fixture-a"
        ])
    }

    func testStoppingBufferingProxyDoesNotDegradePrimaryPortalForNextChannel() async throws {
        let p0 = try XCTUnwrap(URL(string: "http://primary-live.test"))
        let p1 = try XCTUnwrap(URL(string: "http://backup-live.test"))
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)
        let enteredPrimary = expectation(description: "Channel A entered slow primary attempt")
        let releaseSemaphore = DispatchSemaphore(value: 0)
        let attemptedHosts = OSAllocatedUnfairLock(initialState: [String]())

        let config = PortalFailoverURLProtocol.configuration { request in
            let url = try XCTUnwrap(request.url)
            let host = try XCTUnwrap(url.host)
            attemptedHosts.withLock { $0.append(host) }
            if url.path.hasSuffix("/channel-a.ts") {
                enteredPrimary.fulfill()
                _ = releaseSemaphore.wait(timeout: .now() + .seconds(5))
                return (502, [:], Data())
            }
            if url.path.hasSuffix("/disney.ts"), host == "primary-live.test" {
                return (200, ["Content-Type": "video/mp2t"], tsPayload)
            }
            return (502, [:], Data())
        }

        let pool = IPTVPortalPool(portals: [p0, p1])
        let bufferingProxy = try IPTVPlaybackProxy(
            origin: p0.appendingPathComponent("channel-a.ts"),
            headers: [:],
            configuration: config,
            originPortal: p0,
            alternateOrigins: [.init(portal: p1, url: p1.appendingPathComponent("channel-a.ts"))],
            portalPool: pool
        )
        let bufferingURL = try await bufferingProxy.start()
        let session = URLSession(configuration: .ephemeral)
        defer {
            releaseSemaphore.signal()
            session.invalidateAndCancel()
        }
        let bufferingFetch = Task { try await session.data(from: bufferingURL) }
        await fulfillment(of: [enteredPrimary], timeout: 2)

        await bufferingProxy.stop()
        releaseSemaphore.signal()
        _ = await bufferingFetch.result

        let activeAfterStop = await pool.activePortal()
        XCTAssertEqual(activeAfterStop, p0, "Stopping an aborted buffering channel must not cool down the healthy primary portal.")

        let disneyProxy = try IPTVPlaybackProxy(
            origin: p0.appendingPathComponent("disney.ts"),
            headers: [:],
            configuration: config,
            originPortal: p0,
            alternateOrigins: [.init(portal: p1, url: p1.appendingPathComponent("disney.ts"))],
            portalPool: pool
        )
        let disneyURL = try await disneyProxy.start()
        let (data, response) = try await session.data(from: disneyURL)
        await disneyProxy.stop()

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, tsPayload)
        XCTAssertEqual(attemptedHosts.withLock { $0 }, ["primary-live.test", "primary-live.test"])
    }

    func testStoppingProxyDuringFallbackOrResponseCompletionThrowsCancellationErrorWithoutMutatingPoolOrRedirectCache() async throws {
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)

        // 1. Multi-portal failover: primary fails (502), backup completes (200) right as proxy stops.
        let p0 = try XCTUnwrap(URL(string: "http://race-primary.test"))
        let p1 = try XCTUnwrap(URL(string: "http://race-backup.test"))
        let p2 = try XCTUnwrap(URL(string: "http://race-tertiary.test"))
        let now = OSAllocatedUnfairLock(initialState: TimeInterval(100))
        let pool = IPTVPortalPool(portals: [p0, p1, p2], cooldownSeconds: 60) { now.withLock { $0 } }

        let failoverConfig = PortalFailoverURLProtocol.configuration { request in
            let host = request.url?.host ?? ""
            if host == "race-primary.test" {
                return (502, [:], Data())
            }
            return (200, ["Content-Type": "video/mp2t"], tsPayload)
        }
        let failoverOrigin = p0.appendingPathComponent("live/101.ts")
        let failoverProxy = try IPTVPlaybackProxy(
            origin: failoverOrigin,
            headers: [:],
            configuration: failoverConfig,
            originPortal: p0,
            alternateOrigins: [
                .init(portal: p1, url: p1.appendingPathComponent("live/101.ts")),
                .init(portal: p2, url: p2.appendingPathComponent("live/101.ts"))
            ],
            portalPool: pool
        )
        await failoverProxy.setAfterUpstreamFetchForTesting {
            await failoverProxy.stop()
        }
        do {
            _ = try await failoverProxy.openUpstreamForTesting(url: failoverOrigin)
            XCTFail("Expected CancellationError when proxy stops as failover response completes")
        } catch {
            XCTAssertTrue(error is CancellationError, "Expected CancellationError, got \(error)")
        }
        let orderedImmediately = await pool.orderedPortals()
        XCTAssertEqual(orderedImmediately, [p1, p2, p0], "Aborted backup completion must not degrade the backup portal.")
        now.withLock { $0 += 61 }
        let orderedAfterCooldown = await pool.orderedPortals()
        XCTAssertEqual(orderedAfterCooldown, [p0, p1, p2], "Aborted failover completion must not promote the backup portal.")

        // 2a. Single-portal cached-redirect fallback aborted in-flight must throw CancellationError, not URLError(.cancelled).
        let redirectCache = IPTVLiveRedirectCache()
        let cachedOrigin = try XCTUnwrap(URL(string: "http://cached-origin.test/live/101.ts"))
        let staleTarget = try XCTUnwrap(URL(string: "http://stale-edge.test/live/101.ts"))
        XCTAssertTrue(redirectCache.record(origin: cachedOrigin, target: staleTarget))

        let enteredFallback = expectation(description: "Entered single-portal cached-redirect fallback")
        let releaseFallback = DispatchSemaphore(value: 0)
        let abortConfig = PortalFailoverURLProtocol.configuration { request in
            if request.url?.host == "stale-edge.test" {
                return (502, [:], Data())
            }
            enteredFallback.fulfill()
            _ = releaseFallback.wait(timeout: .now() + .seconds(5))
            return (200, ["Content-Type": "video/mp2t"], tsPayload)
        }
        let abortProxy = try IPTVPlaybackProxy(
            origin: cachedOrigin,
            headers: [:],
            configuration: abortConfig,
            redirectCache: redirectCache
        )
        defer { releaseFallback.signal() }
        let abortTask = Task { try await abortProxy.openUpstreamForTesting(url: cachedOrigin) }
        await fulfillment(of: [enteredFallback], timeout: 2)
        await abortProxy.stop()
        releaseFallback.signal()
        do {
            _ = try await abortTask.value
            XCTFail("Expected CancellationError when proxy stops during cached-redirect fallback")
        } catch {
            XCTAssertTrue(error is CancellationError, "Expected CancellationError, got \(error)")
        }
        XCTAssertNil(redirectCache.target(for: cachedOrigin))

        // 2b. Single-portal cached-redirect fallback whose 302->200 response completes right as proxy stops must not record redirect.
        let staleServer = try IPTVTestHTTPServer { _ in .init(status: 502) }
        addTeardownBlock { await staleServer.stop() }
        let newEdgeServer = try IPTVTestHTTPServer { _ in
            .init(data: tsPayload, headers: ["Content-Type": "video/mp2t"])
        }
        addTeardownBlock { await newEdgeServer.stop() }
        let newEdgeURL = try await newEdgeServer.start().appendingPathComponent("edge.ts")
        let originServer = try IPTVTestHTTPServer { _ in
            .init(status: 302, headers: ["Location": newEdgeURL.absoluteString])
        }
        addTeardownBlock { await originServer.stop() }

        let realOrigin = try await originServer.start().appendingPathComponent("live.ts")
        let realStale = try await staleServer.start().appendingPathComponent("stale.ts")
        let realRedirectCache = IPTVLiveRedirectCache()
        XCTAssertTrue(realRedirectCache.record(origin: realOrigin, target: realStale))

        let completionProxy = try IPTVPlaybackProxy(
            origin: realOrigin,
            headers: [:],
            redirectCache: realRedirectCache
        )
        await completionProxy.setAfterUpstreamFetchForTesting {
            await completionProxy.stop()
        }
        do {
            _ = try await completionProxy.openUpstreamForTesting(url: realOrigin)
            XCTFail("Expected CancellationError when proxy stops as cached-redirect fallback completes")
        } catch {
            XCTAssertTrue(error is CancellationError, "Expected CancellationError, got \(error)")
        }
        XCTAssertNil(
            realRedirectCache.target(for: realOrigin),
            "Aborted fallback response must not record a new redirect target."
        )
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-iptv-portal-failover-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}
