import CoreModels
import CoreNetworking
import Foundation
import os
@testable import ProviderIPTV
import XCTest

final class IPTVPlaybackRedirectTests: XCTestCase {
    func testLiveRefreshesKeepTheRedirectedSessionWithoutForwardingAccountHeaders() async throws {
        let delivery = try IPTVTestHTTPServer { request in
            for name in ["authorization:", "cookie:", "x-provider-key:"] {
                XCTAssertFalse(request.lowercased().contains(name))
            }
            return .init(data: Data("""
            #EXTM3U
            #EXT-X-TARGETDURATION:6
            #EXT-X-MEDIA-SEQUENCE:100
            #EXTINF:6,
            100.ts
            #EXTINF:6,
            101.ts
            """.utf8), headers: ["Content-Type": "application/vnd.apple.mpegurl"])
        }
        let deliveryURL = try await delivery.start()
        addTeardownBlock { await delivery.stop() }
        let source = try IPTVTestHTTPServer { request in
            XCTAssertTrue(request.lowercased().contains("x-provider-key: fixture-key"))
            return .init(status: 302, headers: [
                "Location": deliveryURL.appendingPathComponent("\(UUID())/live.m3u8").absoluteString
            ])
        }
        let origin = try await source.start().appendingPathComponent("live.m3u8")
        addTeardownBlock { await source.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        for content in [PlaybackFailureDiagnostic.Content.live, .onDemand] {
            let proxy = try IPTVPlaybackProxy(
                origin: origin,
                headers: ["Authorization": "fixture-auth", "Cookie": "session=fixture",
                          "X-Provider-Key": "fixture-key"], content: content
            )
            addTeardownBlock { await proxy.stop() }
            let url = try await proxy.start()
            let before = await source.requestCount
            let (first, _) = try await session.data(from: url)
            for _ in 0..<3 {
                let (next, response) = try await session.data(from: url)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                if content == .live {
                    XCTAssertEqual(first, next, "A refresh must not open a new provider session.")
                } else {
                    XCTAssertNotEqual(first, next, "This live-session policy must not change VOD requests.")
                }
            }
            var head = URLRequest(url: url)
            head.httpMethod = "HEAD"
            let (body, response) = try await session.data(for: head)
            XCTAssertTrue(body.isEmpty)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let after = await source.requestCount
            XCTAssertEqual(after - before, content == .live ? 1 : 5)
            await proxy.stop()
        }
    }

    func testExpiredLiveRedirectRenewsOnceAndDoesNotHideAnActualRefusal() async throws {
        for status in [401, 403, 404, 410, 503] {
            for allowsRenewal in [true, false] {
                let expired = OSAllocatedUnfairLock(initialState: false)
                let opens = OSAllocatedUnfairLock(initialState: 0)
                let delivery = try IPTVTestHTTPServer { request in
                    XCTAssertFalse(request.lowercased().contains("x-provider-key:"))
                    if request.contains("/session-1/"), expired.withLock({ $0 }) {
                        return .init(status: status)
                    }
                    return .init(data: Data("""
                    #EXTM3U
                    #EXT-X-TARGETDURATION:6
                    #EXTINF:6,
                    segment.ts
                    """.utf8), headers: ["Content-Type": "application/vnd.apple.mpegurl"])
                }
                let deliveryURL = try await delivery.start()
                addTeardownBlock { await delivery.stop() }
                let source = try IPTVTestHTTPServer { request in
                    XCTAssertTrue(request.lowercased().contains("x-provider-key: fixture-key"))
                    let number = opens.withLock { $0 += 1; return $0 }
                    if number > 1, !allowsRenewal { return .init(status: 403) }
                    return .init(status: 302, headers: [
                        "Location": deliveryURL.appendingPathComponent("session-\(number)/live.m3u8").absoluteString
                    ])
                }
                let origin = try await source.start().appendingPathComponent("live.m3u8")
                addTeardownBlock { await source.stop() }
                let proxy = try IPTVPlaybackProxy(origin: origin, headers: ["X-Provider-Key": "fixture-key"])
                addTeardownBlock { await proxy.stop() }
                let url = try await proxy.start()
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                _ = try await session.data(from: url)
                expired.withLock { $0 = true }
                let (_, response) = try await session.data(from: url)
                let shouldRenew = status != 503
                XCTAssertEqual(
                    (response as? HTTPURLResponse)?.statusCode,
                    shouldRenew ? (allowsRenewal ? 200 : 403) : 503
                )
                XCTAssertEqual(opens.withLock { $0 }, shouldRenew ? 2 : 1)
                let failure = PlaybackDeliveryFailure.state(for: url)
                if shouldRenew, !allowsRenewal {
                    XCTAssertEqual(failure?.error, .unauthorized)
                    XCTAssertEqual(failure?.diagnostic?.httpStatus, 403)
                    _ = try await session.data(from: url)
                    XCTAssertEqual(opens.withLock { $0 }, 2, "A genuine refusal must not cause a renewal loop.")
                } else {
                    XCTAssertNil(failure?.error)
                    XCTAssertNil(failure?.diagnostic)
                }
                await proxy.stop()
                await source.stop()
                await delivery.stop()
            }
        }
    }

    func testPlaybackRedirectsPreserveProviderURLsButNeverCrossOriginAccountHeaders() throws {
        let source = try XCTUnwrap(URL(string: "https://provider.example/live/viewer/fixture-password/10.m3u8"))
        var original = URLRequest(url: source)
        original.setValue("Bearer fixture-token", forHTTPHeaderField: "Authorization")
        original.setValue("session=fixture-cookie", forHTTPHeaderField: "Cookie")
        original.setValue("private-header", forHTTPHeaderField: "X-Provider-Key")
        var previous = source
        for destination in [
            "http://delivery.example:8080/live/viewer/fixture-password/10.m3u8",
            "https://other-delivery.example/video?password=fixture-password&token=fixture-token",
            "https://provider.example/return/fixture-password"
        ] {
            var redirect = original
            redirect.url = try XCTUnwrap(URL(string: destination))
            redirect.setValue("bytes=10-", forHTTPHeaderField: "Range")
            redirect.setValue("etag", forHTTPHeaderField: "If-Range")
            let allowed = try XCTUnwrap(IPTVRedirectPolicy.request(
                redirect, previous: previous, original: original,
                sensitiveValues: ["fixture-password"], scope: .playback
            ))
            XCTAssertEqual(allowed.url, redirect.url)
            for name in ["Authorization", "Cookie", "X-Provider-Key"] {
                XCTAssertNil(allowed.value(forHTTPHeaderField: name))
            }
            XCTAssertEqual(allowed.value(forHTTPHeaderField: "Range"), "bytes=10-")
            XCTAssertEqual(allowed.value(forHTTPHeaderField: "If-Range"), "etag")
            previous = try XCTUnwrap(allowed.url)
        }
        for destination in ["file:///tmp/video", "ftp://delivery.example/video", "https://viewer:fixture@delivery.example/video"] {
            let url = try XCTUnwrap(URL(string: destination))
            XCTAssertNil(IPTVRedirectPolicy.request(
                URLRequest(url: url),
                previous: source, original: original, scope: .playback
            ))
        }
        var sameOrigin = original
        sameOrigin.url = URL(string: "https://provider.example/live/viewer/fixture-password/next.m3u8")
        XCTAssertEqual(IPTVRedirectPolicy.request(
            sameOrigin, previous: source, original: original, scope: .playback
        )?.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
    }

    func testXtreamAndPlaylistAccountsFollowChangingDeliveryServersForHLSAndFiles() async throws {
        for mode in [IPTVCredential.Mode.xtream, .playlist] {
            for format in ["m3u8", "ts", "mp4", "mkv"] {
                try await checkPlayback(mode: mode, format: format)
            }
        }
    }

    private func checkPlayback(mode: IPTVCredential.Mode, format: String) async throws {
        let group = format == "mkv" ? "series" : format == "mp4" ? "movie" : "live"
        let path = "\(group)/viewer/fixture-password/10.\(format)"
        let media = Data("fixture-media".utf8)
        let segmentServer = try IPTVTestHTTPServer { request in
            for name in ["authorization:", "cookie:", "x-provider-key:"] {
                XCTAssertFalse(request.lowercased().contains(name))
            }
            XCTAssertTrue(request.hasPrefix("GET /fixture-password/media "))
            return .init(data: media, headers: ["Content-Type": "video/mp2t"])
        }
        let segmentURL = try await segmentServer.start()
        addTeardownBlock { await segmentServer.stop() }
        let delivery = try IPTVTestHTTPServer { request in
            for name in ["authorization:", "cookie:", "x-provider-key:"] {
                XCTAssertFalse(request.lowercased().contains(name))
            }
            if format == "m3u8", request.hasPrefix("GET /\(path) ") {
                return .init(data: Data("""
                #EXTM3U
                #EXT-X-TARGETDURATION:6
                #EXT-X-KEY:METHOD=AES-128,URI="key"
                #EXTINF:6,
                segment.ts
                #EXT-X-ENDLIST
                """.utf8), headers: ["Content-Type": "application/vnd.apple.mpegurl"])
            }
            if format == "m3u8" {
                XCTAssertTrue(request.hasPrefix("GET /live/viewer/fixture-password/segment.ts ")
                    || request.hasPrefix("GET /live/viewer/fixture-password/key "))
                return .init(status: 302, headers: [
                    "Location": segmentURL.appendingPathComponent("fixture-password/media").absoluteString
                ])
            } else {
                XCTAssertTrue(request.hasPrefix("GET /\(path) ") || request.hasPrefix("HEAD /\(path) "))
                XCTAssertTrue(request.lowercased().contains("range: bytes=10-22"))
            }
            return .init(data: media, headers: ["Content-Type": format == "mp4" ? "video/mp4" : "video/mp2t"])
        }
        let deliveryURL = try await delivery.start()
        addTeardownBlock { await delivery.stop() }
        let relay = try IPTVTestHTTPServer { _ in
            .init(status: 307, headers: ["Location": deliveryURL.appendingPathComponent(path).absoluteString])
        }
        let relayURL = try await relay.start()
        addTeardownBlock { await relay.stop() }
        let source = try IPTVTestHTTPServer { request in
            if request.hasPrefix("GET /\(group)/") || request.hasPrefix("HEAD /\(group)/") {
                return .init(status: 302, headers: ["Location": relayURL.appendingPathComponent(path).absoluteString])
            }
            if request.hasPrefix("GET /get.php") {
                let name = format == "mkv" ? "Series S01E01" : "Fixture"
                return .init(data: Data("#EXTM3U\n#EXTINF:\(format == "mp4" ? "60" : "-1"),\(name)\n\(path)\n".utf8))
            }
            let body: String
            if request.contains("action=get_live_streams") {
                body = #"[{"stream_id":10,"name":"News","category_id":"1"}]"#
            } else if request.contains("action=get_vod_streams") {
                body = #"[{"stream_id":10,"name":"Film","container_extension":"mp4"}]"#
            } else if request.contains("action=get_vod_info") {
                body = #"{"info":{},"movie_data":{"container_extension":"mp4"}}"#
            } else if request.contains("action=get_series_info") {
                body = #"{"info":{},"episodes":{"1":[{"id":"10","episode_num":1,"title":"Pilot","container_extension":"mkv"}]}}"#
            } else if request.contains("action=get_series ") {
                body = #"[{"series_id":30,"name":"Series"}]"#
            } else if request.contains("action=") { body = "[]" }
            else {
                body = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["\#(format)"]}}"#
            }
            return .init(data: Data(body.utf8), headers: ["Content-Type": "application/json"])
        }
        let sourceURL = try await source.start()
        addTeardownBlock { await source.stop() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let address = mode == .xtream ? sourceURL
            : try XCTUnwrap(URL(string: "get.php?username=viewer&password=fixture-password", relativeTo: sourceURL)?.absoluteURL)
        let credential = try IPTVCredential(
            mode: mode, address: address,
            username: mode == .xtream ? "viewer" : "", password: mode == .xtream ? "fixture-password" : "",
            headers: ["Authorization": "Bearer fixture-token", "Cookie": "session=fixture-cookie",
                      "X-Provider-Key": "private-header"]
        )
        let login = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture", cacheDirectory: root
        )
        let provider = try IPTVProvider(
            context: .init(
                session: login, accountID: "account", credentialRevision: .init(),
                localMediaContext: .init(accountID: "account", profileID: "viewer", profileNamespace: nil)
            ), cacheDirectory: root
        )
        addTeardownBlock { await provider.teardown() }
        let itemID: String
        if format == "mkv" {
            let series = try await provider.items(in: "series", kind: .series, page: .init(limit: 1))
            let seasons = try await provider.children(of: XCTUnwrap(series.items.first?.id))
            let episodes = try await provider.children(of: XCTUnwrap(seasons.first?.id))
            itemID = try XCTUnwrap(episodes.first?.id)
        } else if format == "mp4" {
            let items = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 1))
            itemID = try XCTUnwrap(items.items.first?.id)
        } else {
            let channels = try await provider.liveTVChannels()
            itemID = try XCTUnwrap(channels.first?.id)
        }
        let request = try await provider.playbackInfo(for: itemID)
        guard case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("Playback must remain behind the authenticated proxy.")
        }
        let url = try await provider.resolveHTTPResource(locator)
        XCTAssertFalse(url.absoluteString.contains("fixture-password"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var download = URLRequest(url: url)
        if format != "m3u8" { download.setValue("bytes=10-22", forHTTPHeaderField: "Range") }
        let (data, response) = try await session.data(for: download)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        if format == "m3u8" {
            let manifest = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(manifest.contains("fixture-password"))
            XCTAssertFalse(manifest.contains(deliveryURL.absoluteString))
            let segment = try XCTUnwrap(manifest.split(separator: "\n").first { !$0.hasPrefix("#") })
            let key = try XCTUnwrap(manifest.split(separator: "\"").dropFirst().first)
            for resource in [segment, key] {
                let resourceURL = try XCTUnwrap(URL(string: String(resource)))
                XCTAssertEqual(resourceURL.host, "127.0.0.1")
                let (bytes, response) = try await session.data(from: resourceURL)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                XCTAssertEqual(bytes, media)
            }
        } else {
            XCTAssertEqual(data, media)
            download.httpMethod = "HEAD"
            let (head, response) = try await session.data(for: download)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertTrue(head.isEmpty)
        }
        await provider.teardown()
        await source.stop()
        await relay.stop()
        await delivery.stop()
        await segmentServer.stop()
    }

    func testPlaybackPermissionDoesNotAuthorizeLoginCatalogOrGuideRedirects() async throws {
        let delivery = try IPTVTestHTTPServer { _ in
            XCTFail("Account requests must not forward credentials to delivery servers.")
            return .init(status: 500)
        }
        let deliveryURL = try await delivery.start()
        addTeardownBlock { await delivery.stop() }
        let source = try IPTVTestHTTPServer { _ in
            .init(status: 302, headers: ["Location": deliveryURL.appendingPathComponent("fixture-password/data").absoluteString])
        }
        let sourceURL = try await source.start()
        addTeardownBlock { await source.stop() }
        let credential = try IPTVCredential(
            mode: .xtream, address: sourceURL, username: "viewer", password: "fixture-password"
        )
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let client = try IPTVClient(credential: credential, directory: root)
        addTeardownBlock { await client.cancel() }
        do {
            try await client.authenticate()
            XCTFail("Login redirects must remain protected.")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .redirectBlocked) }
        do {
            _ = try await client.guideData(from: sourceURL.appendingPathComponent("xmltv.php"))
            XCTFail("Guide redirects must remain protected.")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .redirectBlocked) }
        let http = IPTVHTTP(sensitiveValues: ["fixture-password"])
        defer { http.cancel() }
        do {
            _ = try await http.bytes(url: sourceURL.appendingPathComponent("catalog"), headers: [:])
            XCTFail("Catalogue HTTP requests must remain protected by default.")
        } catch { XCTAssertEqual(error as? LiveTVSourceImportError, .redirectBlocked) }
        let received = await delivery.requestCount
        XCTAssertEqual(received, 0)
    }

    func testLiveRedirectCacheExpiresAndDisablesSingleUseOrNetNegativeHosts() throws {
        let now = OSAllocatedUnfairLock(initialState: TimeInterval(1_000))
        let cache = IPTVLiveRedirectCache(ttl: 60, singleUseWindow: 30, uptime: { now.withLock { $0 } })
        let originA = try XCTUnwrap(URL(string: "http://panel.example/live/u/p/1.ts"))
        let targetA = try XCTUnwrap(URL(string: "http://edge1.example/stream/token-a"))
        let originB = try XCTUnwrap(URL(string: "http://panel.example/live/u/p/2.ts"))
        let targetB = try XCTUnwrap(URL(string: "http://edge2.example/stream/token-b"))

        // Records and hits before TTL, expires at TTL.
        XCTAssertTrue(cache.record(origin: originA, target: targetA))
        XCTAssertEqual(cache.target(for: originA), targetA)
        now.withLock { $0 += 61 }
        XCTAssertNil(cache.target(for: originA))

        // Hard single-use rejection (e.g. 403) within window disables the origin host immediately.
        XCTAssertTrue(cache.record(origin: originA, target: targetA))
        XCTAssertTrue(cache.record(origin: originB, target: targetB))
        now.withLock { $0 += 5 }
        XCTAssertTrue(cache.recordFailure(origin: originA, target: targetA, isAuthOrExpiredStatus: true))
        XCTAssertNil(cache.target(for: originA))
        XCTAssertNil(cache.target(for: originB))
        XCTAssertFalse(cache.record(origin: originB, target: targetB))

        // Transient 509 does not disable on the first probe, but disables once failures exceed hits (>= 2).
        cache.clear()
        XCTAssertTrue(cache.record(origin: originA, target: targetA))
        XCTAssertFalse(cache.recordFailure(origin: originA, target: targetA, isAuthOrExpiredStatus: false))
        XCTAssertTrue(cache.record(origin: originB, target: targetB))
        XCTAssertTrue(cache.recordFailure(origin: originB, target: targetB, isAuthOrExpiredStatus: false))
        XCTAssertFalse(cache.record(origin: originA, target: targetA))

        // Reusable host with successful hits stays enabled across an isolated transient failure.
        cache.clear()
        XCTAssertTrue(cache.record(origin: originA, target: targetA))
        cache.recordSuccess(origin: originA)
        cache.recordSuccess(origin: originA)
        XCTAssertFalse(cache.recordFailure(origin: originA, target: targetA, isAuthOrExpiredStatus: false))
        XCTAssertTrue(cache.record(origin: originB, target: targetB))
        XCTAssertEqual(cache.target(for: originB), targetB)
    }

    func testLiveRedirectCacheRecordsOnFirstTuneAndBypassesOriginOnSecondTune() async throws {
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)
        let delivery = try IPTVTestHTTPServer { _ in
            .init(data: tsPayload, headers: ["Content-Type": "video/mp2t"])
        }
        let deliveryURL = try await delivery.start().appendingPathComponent("edge/live.ts")
        addTeardownBlock { await delivery.stop() }

        let originServer = try IPTVTestHTTPServer { _ in
            .init(status: 302, headers: ["Location": deliveryURL.absoluteString])
        }
        let origin = try await originServer.start().appendingPathComponent("live/1.ts")
        addTeardownBlock { await originServer.stop() }

        let cache = IPTVLiveRedirectCache()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        // Tune 1: cache miss hits origin, follows 302, validates body, and records redirect.
        let proxy1 = try IPTVPlaybackProxy(origin: origin, headers: [:], redirectCache: cache)
        addTeardownBlock { await proxy1.stop() }
        let url1 = try await proxy1.start()
        let (data1, response1) = try await session.data(from: url1)
        XCTAssertEqual((response1 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data1, tsPayload)
        XCTAssertEqual(cache.target(for: origin), deliveryURL)
        await proxy1.stop()

        let originHitsAfterTune1 = await originServer.requestCount
        let deliveryHitsAfterTune1 = await delivery.requestCount
        XCTAssertEqual(originHitsAfterTune1, 1)
        XCTAssertEqual(deliveryHitsAfterTune1, 1)

        // Tune 2: cache hit goes directly to delivery without hitting origin.
        let proxy2 = try IPTVPlaybackProxy(origin: origin, headers: [:], redirectCache: cache)
        addTeardownBlock { await proxy2.stop() }
        let url2 = try await proxy2.start()
        let (data2, response2) = try await session.data(from: url2)
        XCTAssertEqual((response2 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data2, tsPayload)
        await proxy2.stop()

        let originHitsAfterTune2 = await originServer.requestCount
        let deliveryHitsAfterTune2 = await delivery.requestCount
        XCTAssertEqual(originHitsAfterTune2, 1, "Second tune should bypass origin via cached redirect.")
        XCTAssertEqual(deliveryHitsAfterTune2, 2)
    }

    func testFreshMissReturning200ErrorBodyDoesNotBanOriginHost() async throws {
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)
        let delivery = try IPTVTestHTTPServer { request in
            if request.contains("/offline.ts") {
                return .init(data: Data(#"{"error":"channel_offline"}"#.utf8), headers: ["Content-Type": "application/json"])
            }
            return .init(data: tsPayload, headers: ["Content-Type": "video/mp2t"])
        }
        let deliveryBase = try await delivery.start()
        addTeardownBlock { await delivery.stop() }

        let originServer = try IPTVTestHTTPServer { request in
            if request.contains("/offline.ts") {
                return .init(status: 302, headers: [
                    "Location": deliveryBase.appendingPathComponent("offline.ts").absoluteString
                ])
            }
            return .init(status: 302, headers: [
                "Location": deliveryBase.appendingPathComponent("healthy.ts").absoluteString
            ])
        }
        let originBase = try await originServer.start()
        addTeardownBlock { await originServer.stop() }

        let cache = IPTVLiveRedirectCache()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        // Channel 1 (fresh miss): 302 -> 200 JSON error body fails playback, does NOT record, and does NOT ban host.
        let offlineOrigin = originBase.appendingPathComponent("offline.ts")
        let offlineProxy = try IPTVPlaybackProxy(origin: offlineOrigin, headers: [:], redirectCache: cache)
        addTeardownBlock { await offlineProxy.stop() }
        let offlineURL = try await offlineProxy.start()
        let (_, offlineResponse) = try await session.data(from: offlineURL)
        XCTAssertEqual((offlineResponse as? HTTPURLResponse)?.statusCode, 502)
        XCTAssertNil(cache.target(for: offlineOrigin))
        await offlineProxy.stop()

        // Channel 2 on the same origin host still records and uses redirect cache.
        let healthyOrigin = originBase.appendingPathComponent("healthy.ts")
        let healthyProxy = try IPTVPlaybackProxy(origin: healthyOrigin, headers: [:], redirectCache: cache)
        addTeardownBlock { await healthyProxy.stop() }
        let healthyURL = try await healthyProxy.start()
        let (healthyData, healthyResponse) = try await session.data(from: healthyURL)
        XCTAssertEqual((healthyResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(healthyData, tsPayload)
        XCTAssertEqual(
            cache.target(for: healthyOrigin),
            deliveryBase.appendingPathComponent("healthy.ts"),
            "An offline channel returning 200 JSON on a fresh miss must not disable caching for the origin host."
        )
        await healthyProxy.stop()
    }

    func testCachedRedirectReturning200ErrorBodyDisablesSingleUseHostAndFallsBackToOrigin() async throws {
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)
        let delivery = try IPTVTestHTTPServer { request in
            if request.contains("/stale-token") {
                return .init(status: 302, headers: ["Location": "/expired-json"])
            }
            if request.contains("/expired-json") {
                return .init(data: Data(#"{"error":"token_expired"}"#.utf8), headers: ["Content-Type": "application/json"])
            }
            return .init(data: tsPayload, headers: ["Content-Type": "video/mp2t"])
        }
        let deliveryBase = try await delivery.start()
        addTeardownBlock { await delivery.stop() }

        let freshTarget = deliveryBase.appendingPathComponent("fresh-token.ts")
        let originServer = try IPTVTestHTTPServer { _ in
            .init(status: 302, headers: ["Location": freshTarget.absoluteString])
        }
        let origin = try await originServer.start().appendingPathComponent("live/10.ts")
        addTeardownBlock { await originServer.stop() }

        let staleTarget = deliveryBase.appendingPathComponent("stale-token.ts")
        let cache = IPTVLiveRedirectCache()
        XCTAssertTrue(cache.record(origin: origin, target: staleTarget))

        let proxy = try IPTVPlaybackProxy(origin: origin, headers: [:], redirectCache: cache)
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let (data, response) = try await session.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, tsPayload)
        await proxy.stop()

        let originHits = await originServer.requestCount
        XCTAssertEqual(originHits, 1, "Proxy must fall back to origin after cached target returns 200 JSON error body.")
        XCTAssertNil(cache.target(for: origin))
        XCTAssertFalse(
            cache.record(origin: origin, target: freshTarget),
            "Single-use host must be disabled after cached target returned a rejected error body."
        )
    }

    func testFailoverToSecondaryPortalDoesNotPrependPrimaryCachedRedirect() async throws {
        let tsPayload = Data(repeating: 0x47, count: 188 * 4)
        let stalePrimaryEdgeHits = OSAllocatedUnfairLock(initialState: 0)
        let stalePrimaryEdge = try IPTVTestHTTPServer { _ in
            stalePrimaryEdgeHits.withLock { $0 += 1 }
            return .init(status: 502)
        }
        let stalePrimaryEdgeURL = try await stalePrimaryEdge.start().appendingPathComponent("stale.ts")
        addTeardownBlock { await stalePrimaryEdge.stop() }

        let primaryServer = try IPTVTestHTTPServer { _ in .init(status: 502) }
        let primaryBase = try await primaryServer.start()
        addTeardownBlock { await primaryServer.stop() }

        let secondaryServer = try IPTVTestHTTPServer { _ in
            .init(data: tsPayload, headers: ["Content-Type": "video/mp2t"])
        }
        let secondaryBase = try await secondaryServer.start()
        addTeardownBlock { await secondaryServer.stop() }

        let primaryOrigin = primaryBase.appendingPathComponent("live/99.ts")
        let secondaryOrigin = secondaryBase.appendingPathComponent("live/99.ts")
        let cache = IPTVLiveRedirectCache()
        // Pre-populate a cached redirect for the primary origin.
        XCTAssertTrue(cache.record(origin: primaryOrigin, target: stalePrimaryEdgeURL))

        let proxy = try IPTVPlaybackProxy(
            origin: primaryOrigin,
            headers: [:],
            originPortal: primaryBase,
            alternateOrigins: [.init(portal: secondaryBase, url: secondaryOrigin)],
            redirectCache: cache
        )
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        // Request 1: fails over from primary to secondary (activeOrigin becomes secondaryOrigin).
        let (data1, response1) = try await session.data(from: url)
        XCTAssertEqual((response1 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data1, tsPayload)
        XCTAssertEqual(stalePrimaryEdgeHits.withLock { $0 }, 1)

        // Re-populate a cached redirect for primaryOrigin to simulate another channel or external entry.
        cache.clear()
        XCTAssertTrue(cache.record(origin: primaryOrigin, target: stalePrimaryEdgeURL))

        // Request 2 on the failed-over proxy must hit healthy activeOrigin (secondary) without trying primary's cached redirect.
        let (data2, response2) = try await session.data(from: url)
        XCTAssertEqual((response2 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data2, tsPayload)
        XCTAssertEqual(
            stalePrimaryEdgeHits.withLock { $0 },
            1,
            "After failing over to secondary portal, proxy must not prepend primary origin's cached redirect."
        )
        await proxy.stop()
    }
}
