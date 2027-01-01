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
        for status in [401, 403, 404, 407, 410, 503] {
            for allowsRenewal in [true, false] {
                let expired = OSAllocatedUnfairLock(initialState: false)
                let opens = OSAllocatedUnfairLock(initialState: 0)
                let delivery = try IPTVTestHTTPServer { request in
                    XCTAssertFalse(request.lowercased().contains("x-provider-key:"))
                    if (request.contains("/session-1/") || (status == 407 && !allowsRenewal)), expired.withLock({ $0 }) {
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
                    if number > 1, !allowsRenewal, status != 407 { return .init(status: 403) }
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
                    shouldRenew ? (allowsRenewal ? 200 : status == 407 ? 407 : 403) : 503
                )
                XCTAssertEqual(opens.withLock { $0 }, shouldRenew ? 2 : 1)
                let failure = PlaybackDeliveryFailure.state(for: url)
                if shouldRenew, !allowsRenewal, status != 407 {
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

    func testEpisodeFileSeeksReuseTheRedirectedDeliveryInsteadOfReenteringThePanel() async throws {
        let leaseCount = OSAllocatedUnfairLock(initialState: 0)
        let staleLease = OSAllocatedUnfairLock(initialState: false)
        let media = Data(repeating: 7, count: 4_096)
        let delivery = try IPTVTestHTTPServer { request in
            if request.contains("/lease-1/"), staleLease.withLock({ $0 }) { return .init(status: 500) }
            XCTAssertFalse(request.lowercased().contains("x-provider-key:"))
            return .init(data: media, headers: ["Content-Type": "video/x-matroska"])
        }
        let deliveryURL = try await delivery.start()
        addTeardownBlock { await delivery.stop() }
        let panel = try IPTVTestHTTPServer { _ in
            let lease = leaseCount.withLock { $0 += 1; return $0 }
            return .init(status: 302, headers: [
                "Location": deliveryURL.appendingPathComponent("lease-\(lease)/10.mkv").absoluteString
            ])
        }
        let origin = try await panel.start().appendingPathComponent("series/viewer/fixture-password/10.mkv")
        addTeardownBlock { await panel.stop() }
        let proxy = try IPTVPlaybackProxy(
            origin: origin, headers: ["X-Provider-Key": "fixture-key"], content: .onDemand
        )
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func get(_ range: String) async throws -> Int {
            var request = URLRequest(url: url)
            request.setValue(range, forHTTPHeaderField: "Range")
            let (_, response) = try await session.data(for: request)
            return try XCTUnwrap(response as? HTTPURLResponse).statusCode
        }
        let s0 = try await get("bytes=0-")
        XCTAssertEqual(s0, 200)
        let s1024 = try await get("bytes=1024-")
        XCTAssertEqual(s1024, 200)
        let s2048 = try await get("bytes=2048-")
        XCTAssertEqual(s2048, 200)
        let reentries = await panel.requestCount
        XCTAssertEqual(reentries, 1, "Only the first request may enter the panel; seeks must use the delivery URL.")
        // An expired/failed delivery lease is renewed once through the panel.
        staleLease.withLock { $0 = true }
        let s3072 = try await get("bytes=3072-")
        XCTAssertEqual(s3072, 200)
        let renewed = await panel.requestCount
        XCTAssertEqual(renewed, 2)
    }

    func testMultiPortalVODSeeksReuseRedirectedEdgeRenewOnExpiryAndClearOnFailover() async throws {
        let lease1 = OSAllocatedUnfairLock(initialState: 0)
        let expireLease1 = OSAllocatedUnfairLock(initialState: false)
        let portal1Down = OSAllocatedUnfairLock(initialState: false)
        let media1 = Data(repeating: 7, count: 4_096)
        let media2 = Data(repeating: 9, count: 4_096)

        let edge1 = try IPTVTestHTTPServer { request in
            if portal1Down.withLock({ $0 }) { return .init(status: 500) }
            if request.contains("/lease-1/"), expireLease1.withLock({ $0 }) { return .init(status: 500) }
            XCTAssertFalse(request.lowercased().contains("x-provider-key:"))
            return .init(data: media1, headers: ["Content-Type": "video/x-matroska"])
        }
        let edge1URL = try await edge1.start()
        addTeardownBlock { await edge1.stop() }

        let edge2 = try IPTVTestHTTPServer { request in
            XCTAssertFalse(request.lowercased().contains("x-provider-key:"))
            return .init(data: media2, headers: ["Content-Type": "video/x-matroska"])
        }
        let edge2URL = try await edge2.start()
        addTeardownBlock { await edge2.stop() }

        let portal1 = try IPTVTestHTTPServer { _ in
            if portal1Down.withLock({ $0 }) { return .init(status: 502) }
            let n = lease1.withLock { $0 += 1; return $0 }
            return .init(status: 302, headers: [
                "Location": edge1URL.appendingPathComponent("lease-\(n)/10.mkv").absoluteString
            ])
        }
        let portal1Base = try await portal1.start()
        addTeardownBlock { await portal1.stop() }

        let portal2 = try IPTVTestHTTPServer { _ in
            .init(status: 302, headers: [
                "Location": edge2URL.appendingPathComponent("lease-b/10.mkv").absoluteString
            ])
        }
        let portal2Base = try await portal2.start()
        addTeardownBlock { await portal2.stop() }

        let pool = IPTVPortalPool(portals: [portal1Base, portal2Base])
        let proxy = try IPTVPlaybackProxy(
            origin: portal1Base.appendingPathComponent("movie/u/p/10.mkv"),
            headers: ["X-Provider-Key": "fixture-key"],
            originPortal: portal1Base,
            alternateOrigins: [.init(portal: portal2Base, url: portal2Base.appendingPathComponent("movie/u/p/10.mkv"))],
            portalPool: pool,
            content: .onDemand
        )
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        func get(_ range: String) async throws -> (Int, Data) {
            var request = URLRequest(url: url)
            request.setValue(range, forHTTPHeaderField: "Range")
            let (data, response) = try await session.data(for: request)
            return (try XCTUnwrap(response as? HTTPURLResponse).statusCode, data)
        }

        let (s0, d0) = try await get("bytes=0-")
        XCTAssertEqual(s0, 200)
        XCTAssertEqual(d0, media1)
        let (s1, _) = try await get("bytes=1024-")
        XCTAssertEqual(s1, 200)
        let (s2, _) = try await get("bytes=2048-")
        XCTAssertEqual(s2, 200)
        let p1CountAfterSeeks = await portal1.requestCount
        let p2CountAfterSeeks = await portal2.requestCount
        XCTAssertEqual(p1CountAfterSeeks, 1, "Multi-portal VOD seeks must reuse resolvedFileURL instead of re-entering the panel.")
        XCTAssertEqual(p2CountAfterSeeks, 0)

        // Expiring edge1 renews once through portal1 without failing over to portal2.
        expireLease1.withLock { $0 = true }
        let (s3, d3) = try await get("bytes=3072-")
        XCTAssertEqual(s3, 200)
        XCTAssertEqual(d3, media1)
        let p1AfterRenew = await portal1.requestCount
        let p2AfterRenew = await portal2.requestCount
        let activeAfterRenew = await pool.activePortal()
        XCTAssertEqual(p1AfterRenew, 2)
        XCTAssertEqual(p2AfterRenew, 0)
        XCTAssertEqual(activeAfterRenew, portal1Base)

        // When both edge1 and portal1 fail, proxy fails over to portal2, clears old resolvedFileURL, and caches edge2.
        portal1Down.withLock { $0 = true }
        let (s4, d4) = try await get("bytes=4096-")
        XCTAssertEqual(s4, 200)
        XCTAssertEqual(d4, media2)
        let activeAfterFailover = await pool.activePortal()
        XCTAssertEqual(activeAfterFailover, portal2Base)

        let (s5, d5) = try await get("bytes=8192-")
        XCTAssertEqual(s5, 200)
        XCTAssertEqual(d5, media2)
        let p2AfterFailoverSeeks = await portal2.requestCount
        XCTAssertEqual(p2AfterFailoverSeeks, 1, "After portal promotion, subsequent seeks must reuse portal2's redirected edge.")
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

    func testCorruptScalingListIsRejectedInsteadOfOverflowing() {
        // High profile, then a delta_scale of Int32.max: 31 zeros, a one, and the suffix of ue(v) 4294967293.
        let parts: [String] = [
            "01100100", "00000000", "00101000", "1", "010", "1", "1", "0", "1", "1",
            String(repeating: "0", count: 31), "1", String(repeating: "1", count: 29), "10",
            String(repeating: "1", count: 64),
        ]
        let bits = parts.joined()
        var payload: [UInt8] = []
        var zeros = 0
        for start in stride(from: 0, to: bits.count - 7, by: 8) {
            let from = bits.index(bits.startIndex, offsetBy: start)
            let byte = UInt8(bits[from..<bits.index(from, offsetBy: 8)], radix: 2)!
            if zeros == 2, byte <= 3 { payload.append(3); zeros = 0 }
            payload.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        XCTAssertNil(IPTVStreamResolutionParser.parseH264SPS(payload))
    }

    func testIPTVStreamResolutionParserDecodesH264HEVCMPEG2AndHLS() throws {
        // H.264 1920x1080 (with 1088 -> 1080 crop) inside 188-byte MPEG-TS.
        let h2641080 = Self.makeMPEGTS(nalUnits: [Self.makeH264SPS(width: 1920, height: 1080)], streamType: 0x1B)
        XCTAssertEqual(
            IPTVStreamResolutionParser.parseTransportStream(h2641080),
            .init(width: 1920, height: 1080)
        )

        // H.264 3840x2160 (4K) inside 188-byte MPEG-TS.
        let h2644K = Self.makeMPEGTS(nalUnits: [Self.makeH264SPS(width: 3840, height: 2160)], streamType: 0x1B)
        XCTAssertEqual(
            IPTVStreamResolutionParser.parseTransportStream(h2644K),
            .init(width: 3840, height: 2160)
        )

        // HEVC 3840x2160 Main10 inside 188-byte MPEG-TS.
        let hevc4K = Self.makeMPEGTS(nalUnits: [Self.makeHEVCSPS(width: 3840, height: 2160)], streamType: 0x24)
        XCTAssertEqual(
            IPTVStreamResolutionParser.parseTransportStream(hevc4K),
            .init(width: 3840, height: 2160)
        )

        // MPEG-2 1280x720 sequence header inside 188-byte MPEG-TS.
        let mpeg2720 = Self.makeMPEGTS(nalUnits: [Self.makeMPEG2SequenceHeader(width: 1280, height: 720)], streamType: 0x02)
        XCTAssertEqual(
            IPTVStreamResolutionParser.parseTransportStream(mpeg2720),
            .init(width: 1280, height: 720)
        )

        // HLS master playlist picks highest RESOLUTION variant, BANDWIDTH kbps, and resolves target URL.
        let baseURL = try XCTUnwrap(URL(string: "http://edge.example/live/master.m3u8"))
        let master = try XCTUnwrap(IPTVStreamResolutionParser.parseHLSPlaylist("""
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
        720p/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=12000000,RESOLUTION=3840x2160
        4k/index.m3u8
        """, baseURL: baseURL))
        XCTAssertTrue(master.isMaster)
        XCTAssertFalse(master.hasEndList)
        XCTAssertEqual(master.declaredResolution, .init(width: 3840, height: 2160))
        XCTAssertEqual(master.declaredBitrateKbps, 12_000)
        XCTAssertEqual(master.targetURL?.absoluteString, "http://edge.example/live/4k/index.m3u8")

        // MPEG-TS PCR bitrate calculation (~8.0 Mbps over 0.5 s = 500_000 bytes -> ~2660 packets).
        let pcrTS = Self.makePCRTransportStream(packetCount: 2660, durationSeconds: 0.5)
        let measuredKbps = try XCTUnwrap(IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(pcrTS))
        XCTAssertEqual(measuredKbps, 8_000, accuracy: 80)

        // Ended HLS media playlist flags hasEndList.
        let ended = try XCTUnwrap(IPTVStreamResolutionParser.parseHLSPlaylist("""
        #EXTM3U
        #EXT-X-TARGETDURATION:4
        #EXTINF:4,
        offline.ts
        #EXT-X-ENDLIST
        """, baseURL: baseURL))
        XCTAssertFalse(ended.isMaster)
        XCTAssertTrue(ended.hasEndList)
    }

    func testIPTVProviderProbeLiveChannelRecordsScanRedirectResolutionAndRejectsOfflineSlates() async throws {
        let ts4K = Self.makeMPEGTS(nalUnits: [Self.makeH264SPS(width: 3840, height: 2160)], streamType: 0x1B)
        let ts1080 = Self.makeMPEGTS(nalUnits: [Self.makeH264SPS(width: 1920, height: 1080)], streamType: 0x1B)

        let edge = try IPTVTestHTTPServer { request in
            if request.contains("/live-4k.ts") {
                return .init(
                    data: ts4K,
                    headers: ["Content-Type": "video/mp2t"],
                    omitContentLength: true,
                    holdOpenAfterBody: .seconds(5)
                )
            }
            if request.contains("/offline-slate.ts") {
                return .init(
                    data: ts1080,
                    headers: ["Content-Type": "video/mp2t"],
                    omitContentLength: false
                )
            }
            return .init(status: 404)
        }
        let edgeURL = try await edge.start()
        addTeardownBlock { await edge.stop() }

        let playlistBody = OSAllocatedUnfairLock(initialState: "")
        let origin = try IPTVTestHTTPServer { request in
            if request.contains("/channels.m3u") {
                return .init(data: Data(playlistBody.withLock { $0 }.utf8), headers: ["Content-Type": "audio/x-mpegurl"])
            }
            if request.contains("/ch-live.ts") {
                return .init(status: 302, headers: ["Location": edgeURL.appendingPathComponent("live-4k.ts").absoluteString])
            }
            if request.contains("/ch-offline.ts") {
                return .init(status: 302, headers: ["Location": edgeURL.appendingPathComponent("offline-slate.ts").absoluteString])
            }
            if request.contains("/ch-dead.ts") {
                return .init(status: 404)
            }
            return .init(status: 404)
        }
        let originURL = try await origin.start()
        addTeardownBlock { await origin.stop() }

        playlistBody.withLock {
            $0 = """
            #EXTM3U
            #EXTINF:-1 tvg-id="live1" group-title="Canada",CA: Sports SD
            \(originURL.appendingPathComponent("ch-live.ts").absoluteString)
            #EXTINF:-1 tvg-id="off1" group-title="Canada",CA: BBC Canada
            \(originURL.appendingPathComponent("ch-offline.ts").absoluteString)
            #EXTINF:-1 tvg-id="dead1" group-title="Canada",CA: Dead Channel
            \(originURL.appendingPathComponent("ch-dead.ts").absoluteString)
            """
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iptv-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let credential = try IPTVCredential(mode: .playlist, address: originURL.appendingPathComponent("channels.m3u"))
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Probe Fixture", deviceID: "fixture", cacheDirectory: dir
        )
        let context = ProviderResolutionContext(
            session: try JSONDecoder().decode(UserSession.self, from: JSONEncoder().encode(session)),
            accountID: "probe-account", credentialRevision: .init(),
            localMediaContext: .init(accountID: "probe-account", profileID: "fixture", profileNamespace: nil)
        )
        let provider = try IPTVProvider(context: context, cacheDirectory: dir)
        addTeardownBlock { await provider.teardown() }

        XCTAssertTrue(provider.supportsLiveTVChannelScanning)
        XCTAssertEqual(provider.maxConcurrentLiveTVChannelProbes, 1)

        let channels = try await provider.liveTVChannels()
        let liveID = try XCTUnwrap(channels.first(where: { $0.name.contains("Sports") })?.id)
        let offlineID = try XCTUnwrap(channels.first(where: { $0.name.contains("BBC Canada") })?.id)
        let deadID = try XCTUnwrap(channels.first(where: { $0.name.contains("Dead Channel") })?.id)

        // 1. Live channel titled "SD" actually streaming 4K measures 3840x2160 from bitstream (not title).
        let liveResult = try await provider.probeLiveTVChannel(id: liveID)
        XCTAssertEqual(liveResult.status, .reachable)
        XCTAssertEqual(liveResult.reason, .mediaObserved)
        XCTAssertEqual(liveResult.measuredWidth, 3840)
        XCTAssertEqual(liveResult.measuredHeight, 2160)

        // 2. Offline placeholder slate (finite Content-Length 1080p clip) is marked unavailable/.offlinePlaceholder
        //    and does NOT report placeholder resolution.
        let offlineResult = try await provider.probeLiveTVChannel(id: offlineID)
        XCTAssertEqual(offlineResult.status, .unavailable)
        XCTAssertEqual(offlineResult.reason, .offlinePlaceholder)
        XCTAssertNil(offlineResult.measuredHeight)

        // 3. Repeated 404 is marked unavailable/.repeatedlyMissing.
        let deadResult = try await provider.probeLiveTVChannel(id: deadID)
        XCTAssertEqual(deadResult.status, .unavailable)
        XCTAssertEqual(deadResult.reason, .repeatedlyMissing)
        XCTAssertNil(deadResult.measuredHeight)
    }

    /// Two channels: `busy.ts` answers with a plain-text refusal, `slow.ts` sends its headers after six seconds.
    private func makeProbeProvider() async throws -> (IPTVProvider, IPTVTestHTTPServer) {
        let address = OSAllocatedUnfairLock<URL?>(initialState: nil)
        let server = try IPTVTestHTTPServer { request in
            if request.contains("/channels.m3u"), let base = address.withLock({ $0 }) {
                let playlist = """
                #EXTM3U
                #EXTINF:-1 tvg-id="slow",Slow
                \(base.appendingPathComponent("slow.ts").absoluteString)
                #EXTINF:-1 tvg-id="busy",Busy
                \(base.appendingPathComponent("busy.ts").absoluteString)
                """
                return .init(data: Data(playlist.utf8), headers: ["Content-Type": "audio/x-mpegurl"])
            }
            if request.contains("/busy.ts") {
                return .init(data: Data("Max connections reached".utf8), headers: ["Content-Type": "video/mp2t"])
            }
            return .init(status: 200, headers: ["Content-Type": "video/mp2t"], headerDelay: .seconds(6))
        }
        let url = try await server.start()
        address.withLock { $0 = url }
        addTeardownBlock { await server.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("iptv-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let session = try await IPTVProvider.signIn(
            credential: try IPTVCredential(mode: .playlist, address: url.appendingPathComponent("channels.m3u")),
            name: "Probe Fixture", deviceID: "fixture", cacheDirectory: directory
        )
        let provider = try IPTVProvider(context: ProviderResolutionContext(
            session: session, accountID: "probe-account", credentialRevision: .init(),
            localMediaContext: .init(accountID: "probe-account", profileID: "fixture", profileNamespace: nil)
        ), cacheDirectory: directory)
        addTeardownBlock { await provider.teardown() }
        return (provider, server)
    }

    private func startSlowProbe(
        _ provider: IPTVProvider, _ server: IPTVTestHTTPServer
    ) async throws -> (id: String, probe: Task<ServerLiveTVChannelProbeResult, Error>) {
        let channels = try await provider.liveTVChannels()
        let id = try XCTUnwrap(channels.first { $0.name == "Slow" }?.id)
        let before = await server.requestCount
        let probe = Task { try await provider.probeLiveTVChannel(id: id) }
        let deadline = ContinuousClock.now + .seconds(5)
        while await server.requestCount == before, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return (id, probe)
    }

    func testPlainTextRefusalIsNotAnOfflineChannel() async throws {
        let (provider, _) = try await makeProbeProvider()
        let channels = try await provider.liveTVChannels()
        let id = try XCTUnwrap(channels.first { $0.name == "Busy" }?.id)
        let result = try await provider.probeLiveTVChannel(id: id)
        XCTAssertEqual(result.status, .uncertain)
        XCTAssertFalse(result.reason.allowsScanHiding)
    }

    func testPlaybackStopsARunningChannelProbe() async throws {
        let (provider, server) = try await makeProbeProvider()
        let (id, probe) = try await startSlowProbe(provider, server)
        let started = ContinuousClock.now
        let lease = try await provider.openLiveTVChannel(id: id)
        guard case .authenticatedHTTP(let locator) = lease.playbackSource else { return XCTFail("Expected private delivery.") }
        _ = try await provider.resolveHTTPResource(locator)
        let result = try await probe.value
        XCTAssertEqual(result.status, .uncertain)
        XCTAssertEqual(result.reason, .rateLimited)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(4))
        await lease.close()
    }

    func testTeardownStopsARunningChannelProbe() async throws {
        let (provider, server) = try await makeProbeProvider()
        let (_, probe) = try await startSlowProbe(provider, server)
        let started = ContinuousClock.now
        await provider.teardown()
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(4))
        if case .success = await probe.result { XCTFail("A torn-down provider has no probe result.") }
    }

    func testRedirectedEdge407RetriesOriginOnceWithoutRetryingDirectOrigin407() async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let badEdge = try IPTVTestHTTPServer { _ in .init(status: 407) }
        let badEdgeURL = try await badEdge.start()
        addTeardownBlock { await badEdge.stop() }
        let goodEdge = try IPTVTestHTTPServer { _ in
            .init(data: Data([0x47, 0x40, 0x00, 0x10]), headers: ["Content-Type": "video/mp2t"])
        }
        let goodEdgeURL = try await goodEdge.start()
        addTeardownBlock { await goodEdge.stop() }
        let sourceOpens = OSAllocatedUnfairLock(initialState: 0)
        let source = try IPTVTestHTTPServer { _ in
            let count = sourceOpens.withLock { $0 += 1; return $0 }
            let target = count == 1 ? badEdgeURL : goodEdgeURL
            return .init(status: 302, headers: ["Location": target.appendingPathComponent("live.ts").absoluteString])
        }
        let origin = try await source.start().appendingPathComponent("live.ts")
        addTeardownBlock { await source.stop() }
        let proxy = try IPTVPlaybackProxy(origin: origin, headers: [:], content: .live)
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let (data, response) = try await session.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, Data([0x47, 0x40, 0x00, 0x10]))
        XCTAssertEqual(sourceOpens.withLock { $0 }, 2)
        await proxy.stop()

        let directOpens = OSAllocatedUnfairLock(initialState: 0)
        let direct407 = try IPTVTestHTTPServer { _ in
            directOpens.withLock { $0 += 1 }
            return .init(status: 407)
        }
        let directOrigin = try await direct407.start().appendingPathComponent("live.ts")
        addTeardownBlock { await direct407.stop() }
        let directProxy = try IPTVPlaybackProxy(origin: directOrigin, headers: [:], content: .live)
        addTeardownBlock { await directProxy.stop() }
        let directURL = try await directProxy.start()
        let (_, directResponse) = try await session.data(from: directURL)
        XCTAssertEqual((directResponse as? HTTPURLResponse)?.statusCode, 407)
        XCTAssertEqual(directOpens.withLock { $0 }, 1)
        await directProxy.stop()

        let repeatedOpens = OSAllocatedUnfairLock(initialState: 0)
        let repeatedSource = try IPTVTestHTTPServer { _ in
            repeatedOpens.withLock { $0 += 1 }
            return .init(status: 302, headers: ["Location": badEdgeURL.appendingPathComponent("live.ts").absoluteString])
        }
        let repeatedOrigin = try await repeatedSource.start().appendingPathComponent("live.ts")
        addTeardownBlock { await repeatedSource.stop() }
        let repeatedProxy = try IPTVPlaybackProxy(origin: repeatedOrigin, headers: [:], content: .live)
        addTeardownBlock { await repeatedProxy.stop() }
        let repeatedURL = try await repeatedProxy.start()
        let (_, repeatedResponse) = try await session.data(from: repeatedURL)
        XCTAssertEqual((repeatedResponse as? HTTPURLResponse)?.statusCode, 407)
        XCTAssertEqual(repeatedOpens.withLock { $0 }, 2)
        await repeatedProxy.stop()

        let vodOpens = OSAllocatedUnfairLock(initialState: 0)
        let vodSource = try IPTVTestHTTPServer { _ in
            vodOpens.withLock { $0 += 1 }
            return .init(status: 302, headers: ["Location": badEdgeURL.appendingPathComponent("movie.mp4").absoluteString])
        }
        let vodOrigin = try await vodSource.start().appendingPathComponent("movie.mp4")
        addTeardownBlock { await vodSource.stop() }
        let vodProxy = try IPTVPlaybackProxy(origin: vodOrigin, headers: [:], content: .onDemand)
        addTeardownBlock { await vodProxy.stop() }
        let vodURL = try await vodProxy.start()
        let (_, vodResponse) = try await session.data(from: vodURL)
        XCTAssertEqual((vodResponse as? HTTPURLResponse)?.statusCode, 407)
        XCTAssertEqual(vodOpens.withLock { $0 }, 1)
        await vodProxy.stop()
    }

    // MARK: - Bitstream fixture builders (PAT + PMT + PES + SPS)

    private struct BitWriter {
        var bytes: [UInt8] = []
        private var current: UInt8 = 0
        private var bitCount = 0

        mutating func writeBits(_ value: UInt32, count: Int) {
            for shift in stride(from: count - 1, through: 0, by: -1) {
                let bit = UInt8((value >> shift) & 1)
                current = (current << 1) | bit
                bitCount += 1
                if bitCount == 8 {
                    bytes.append(current)
                    current = 0
                    bitCount = 0
                }
            }
        }

        mutating func writeUE(_ value: UInt32) {
            let codeNum = value + 1
            let bits = 32 - codeNum.leadingZeroBitCount
            for _ in 0..<(bits - 1) { writeBits(0, count: 1) }
            writeBits(codeNum, count: bits)
        }

        mutating func finish() -> [UInt8] {
            if bitCount > 0 {
                bytes.append(current << (8 - bitCount))
                current = 0
                bitCount = 0
            }
            return bytes
        }
    }

    private static func makeH264SPS(width: Int, height: Int) -> [UInt8] {
        let mbWidth = (width + 15) / 16
        let mbHeight = (height + 15) / 16
        let cropBottom = (mbHeight * 16 - height) / 2
        let cropRight = (mbWidth * 16 - width) / 2
        var w = BitWriter()
        w.writeBits(100, count: 8) // profile_idc = High
        w.writeBits(0, count: 8)   // constraint flags
        w.writeBits(41, count: 8)  // level_idc = 4.1
        w.writeUE(0)               // seq_parameter_set_id
        w.writeUE(1)               // chroma_format_idc = 4:2:0
        w.writeUE(0)               // bit_depth_luma_minus8
        w.writeUE(0)               // bit_depth_chroma_minus8
        w.writeBits(0, count: 1)   // qpprime_y_zero_transform_bypass_flag
        w.writeBits(0, count: 1)   // seq_scaling_matrix_present_flag
        w.writeUE(0)               // log2_max_frame_num_minus4
        w.writeUE(0)               // pic_order_cnt_type
        w.writeUE(0)               // log2_max_pic_order_cnt_lsb_minus4
        w.writeUE(2)               // max_num_ref_frames
        w.writeBits(0, count: 1)   // gaps_in_frame_num_value_allowed_flag
        w.writeUE(UInt32(mbWidth - 1))
        w.writeUE(UInt32(mbHeight - 1))
        w.writeBits(1, count: 1)   // frame_mbs_only_flag = 1
        w.writeBits(1, count: 1)   // direct_8x8_inference_flag
        if cropRight > 0 || cropBottom > 0 {
            w.writeBits(1, count: 1) // frame_cropping_flag
            w.writeUE(0)
            w.writeUE(UInt32(cropRight))
            w.writeUE(0)
            w.writeUE(UInt32(cropBottom))
        } else {
            w.writeBits(0, count: 1)
        }
        w.writeBits(0, count: 1) // vui_parameters_present_flag
        return [0x00, 0x00, 0x00, 0x01, 0x67] + w.finish()
    }

    private static func makeHEVCSPS(width: Int, height: Int) -> [UInt8] {
        var w = BitWriter()
        w.writeBits(0, count: 4) // sps_video_parameter_set_id
        w.writeBits(0, count: 3) // sps_max_sub_layers_minus1 = 0
        w.writeBits(1, count: 1) // sps_temporal_id_nesting_flag
        // profile_tier_level (1 + 2 + 1 + 4 + 4 + 1 = 13 bytes = 104 bits? No: 1 + 4 + 6 + 1 = 12 bytes = 96 bits)
        // general_profile_space(2) + tier(1) + profile_idc(5) = 8 bits
        w.writeBits(2, count: 8) // Main10
        w.writeBits(0, count: 32) // general_profile_compatibility_flag
        w.writeBits(0, count: 32) // constraint_indicator_flags high 32
        w.writeBits(0, count: 16) // constraint_indicator_flags low 16
        w.writeBits(153, count: 8) // general_level_idc
        w.writeUE(0) // sps_seq_parameter_set_id
        w.writeUE(1) // chroma_format_idc = 4:2:0
        w.writeUE(UInt32(width))
        w.writeUE(UInt32(height))
        w.writeBits(0, count: 1) // conformance_window_flag = 0
        return [0x00, 0x00, 0x00, 0x01, 0x42, 0x01] + w.finish()
    }

    private static func makeMPEG2SequenceHeader(width: Int, height: Int) -> [UInt8] {
        let w = UInt16(width) & 0x0FFF
        let h = UInt16(height) & 0x0FFF
        return [
            0x00, 0x00, 0x01, 0xB3,
            UInt8(w >> 4),
            UInt8(((w & 0x0F) << 4) | ((h >> 8) & 0x0F)),
            UInt8(h & 0xFF),
            0x23
        ]
    }

    private static func makeMPEGTS(nalUnits: [[UInt8]], streamType: UInt8) -> Data {
        func packet(pid: UInt16, pusi: Bool, cc: UInt8, payload: [UInt8]) -> [UInt8] {
            var p = [UInt8](repeating: 0xFF, count: 188)
            p[0] = 0x47
            p[1] = (pusi ? 0x40 : 0x00) | UInt8((pid >> 8) & 0x1F)
            p[2] = UInt8(pid & 0xFF)
            p[3] = 0x10 | (cc & 0x0F)
            for (i, byte) in payload.prefix(184).enumerated() {
                p[4 + i] = byte
            }
            return p
        }
        // PAT (PID 0x0000) -> program 1 -> PMT PID 0x0100
        let patPayload: [UInt8] = [
            0x00, // pointer field
            0x00, // table_id PAT
            0xB0, 0x0D, // section_length = 13
            0x00, 0x01, // transport_stream_id
            0xC1, 0x00, 0x00, // version/section/last
            0x00, 0x01, // program_number = 1
            0xE1, 0x00, // PMT PID = 0x0100
            0x00, 0x00, 0x00, 0x00 // CRC placeholder
        ]
        // PMT (PID 0x0100) -> video ES PID 0x0101 with streamType
        let pmtPayload: [UInt8] = [
            0x00, // pointer field
            0x02, // table_id PMT
            0xB0, 0x12, // section_length = 18
            0x00, 0x01, // program_number
            0xC1, 0x00, 0x00,
            0xE1, 0x01, // PCR PID
            0xF0, 0x00, // program_info_length = 0
            streamType,
            0xE1, 0x01, // elementary_PID = 0x0101
            0xF0, 0x00, // ES_info_length = 0
            0x00, 0x00, 0x00, 0x00
        ]
        var pes: [UInt8] = [0x00, 0x00, 0x01, 0xE0, 0x00, 0x00, 0x80, 0x00, 0x00]
        for nal in nalUnits { pes.append(contentsOf: nal) }

        var output = Data()
        output.append(contentsOf: packet(pid: 0x0000, pusi: true, cc: 0, payload: patPayload))
        output.append(contentsOf: packet(pid: 0x0100, pusi: true, cc: 0, payload: pmtPayload))
        output.append(contentsOf: packet(pid: 0x0101, pusi: true, cc: 0, payload: pes))
        // Add one more TS packet so hasTransportStreamSync (>= 3 sync bytes at stride 188) succeeds.
        output.append(contentsOf: packet(pid: 0x0101, pusi: false, cc: 1, payload: [0x00]))
        return output
    }

    private static func makePCRTransportStream(packetCount: Int, durationSeconds: Double) -> Data {
        func pcrPacket(pcr90k: UInt64, cc: UInt8) -> [UInt8] {
            var p = [UInt8](repeating: 0xFF, count: 188)
            p[0] = 0x47
            p[1] = 0x01
            p[2] = 0x01
            p[3] = 0x20 | (cc & 0x0F) // adaptation field only
            p[4] = 183                // adaptation_field_length
            p[5] = 0x10               // PCR_flag
            p[6] = UInt8((pcr90k >> 25) & 0xFF)
            p[7] = UInt8((pcr90k >> 17) & 0xFF)
            p[8] = UInt8((pcr90k >> 9) & 0xFF)
            p[9] = UInt8((pcr90k >> 1) & 0xFF)
            p[10] = UInt8(((pcr90k & 0x01) << 7) | 0x7E)
            p[11] = 0x00
            return p
        }
        let startPCR: UInt64 = 90_000
        let endPCR = startPCR + UInt64((durationSeconds * 90_000.0).rounded())
        var data = Data(capacity: packetCount * 188)
        data.append(contentsOf: pcrPacket(pcr90k: startPCR, cc: 0))
        var filler = [UInt8](repeating: 0xFF, count: 188)
        filler[0] = 0x47
        filler[1] = 0x1F
        filler[2] = 0xFF
        filler[3] = 0x10
        for _ in 1..<(packetCount - 1) {
            data.append(contentsOf: filler)
        }
        data.append(contentsOf: pcrPacket(pcr90k: endPCR, cc: 1))
        return data
    }
}
