import XCTest
import CoreModels
import CoreNetworking
@testable import ProviderPlex

// MARK: - Pure logic

final class PlexScalarDecodingTests: XCTestCase {
    private struct Scalars: Decodable {
        let bool: Bool?
        let int: Int?
        let double: Double?
        let string: String?

        private enum CodingKeys: String, CodingKey { case value }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            bool = container.flexibleBool(.value)
            int = container.flexibleInt(.value)
            double = container.flexibleDouble(.value)
            string = container.flexibleString(.value)
        }
    }

    func testMissingNullAndUnsupportedValuesRemainAbsent() throws {
        for json in ["{}", #"{"value":null}"#, #"{"value":[]}"#, #"{"value":{}}"#] {
            let value = try JSONDecoder.plozz.decode(Scalars.self, from: Data(json.utf8))
            XCTAssertNil(value.bool, json)
            XCTAssertNil(value.int, json)
            XCTAssertNil(value.double, json)
            XCTAssertNil(value.string, json)
        }
    }

    func testNativeAndStringRepresentationsKeepExistingConversions() throws {
        let cases: [(String, Bool?, Int?, Double?, String?)] = [
            ("true", true, nil, nil, nil),
            ("false", false, nil, nil, nil),
            ("0", false, 0, 0, "0"),
            ("8", true, 8, 8, "8"),
            ("8.75", nil, 8, 8.75, "8.75"),
            (#""8""#, nil, 8, 8, "8"),
            (#""8.75""#, nil, nil, 8.75, "8.75"),
            (#""1""#, true, 1, 1, "1"),
            (#""0""#, false, 0, 0, "0"),
            (#""TRUE""#, true, nil, nil, "TRUE"),
            (#""false""#, false, nil, nil, "false"),
            (#""yes""#, true, nil, nil, "yes"),
            (#""NO""#, false, nil, nil, "NO"),
            (#""unknown""#, nil, nil, nil, "unknown"),
            (#""""#, nil, nil, nil, "")
        ]
        for (json, bool, int, double, string) in cases {
            let value = try JSONDecoder.plozz.decode(
                Scalars.self, from: Data("{\"value\":\(json)}".utf8)
            )
            XCTAssertEqual(value.bool, bool, json)
            XCTAssertEqual(value.int, int, json)
            XCTAssertEqual(value.double, double, json)
            XCTAssertEqual(value.string, string, json)
        }
    }

    func testSparseSubtitleDoesNotLoseAvailableFacts() throws {
        let stream = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(
            #"{"id":"42","streamType":3,"codec":"srt","languageCode":"eng","forced":0,"hearingImpaired":"1","key":"/library/streams/42"}"#.utf8
        ))
        XCTAssertEqual(stream.id, 42)
        XCTAssertEqual(stream.streamType, 3)
        XCTAssertEqual(stream.codec, "srt")
        XCTAssertEqual(stream.languageCode, "eng")
        XCTAssertEqual(stream.forced, false)
        XCTAssertEqual(stream.hearingImpaired, true)
        XCTAssertEqual(stream.key, "/library/streams/42")
        XCTAssertNil(stream.width)
        XCTAssertNil(stream.frameRate)
        XCTAssertNil(stream.channels)
        XCTAssertNil(stream.DOVIPresent)
    }
}

final class PlexPinFlowTests: XCTestCase {
    func testPendingWhenAuthTokenNil() {
        let pin = decodePin(#"{"id":1,"code":"abcd","authToken":null}"#)
        XCTAssertEqual(PlexPinFlow.evaluate(pin: pin), .pending)
    }

    func testPendingWhenAuthTokenEmptyOrWhitespace() {
        XCTAssertEqual(PlexPinFlow.evaluate(pin: decodePin(#"{"id":1,"code":"a","authToken":""}"#)), .pending)
        XCTAssertEqual(PlexPinFlow.evaluate(pin: decodePin(#"{"id":1,"code":"a","authToken":"   "}"#)), .pending)
    }

    func testClaimedWhenAuthTokenPresent() {
        let pin = decodePin(#"{"id":1,"code":"abcd","authToken":"TOKEN123"}"#)
        XCTAssertEqual(PlexPinFlow.evaluate(pin: pin), .claimed(authToken: "TOKEN123"))
    }

    private func decodePin(_ json: String) -> PlexPinDTO {
        try! JSONDecoder.plozz.decode(PlexPinDTO.self, from: Data(json.utf8))
    }
}

final class PlexConnectionSelectorTests: XCTestCase {
    private func connections(_ json: String) -> [PlexConnectionDTO] {
        try! JSONDecoder.plozz.decode([PlexConnectionDTO].self, from: Data(json.utf8))
    }

    func testPrefersLocalNonRelayOverRemoteAndRelay() {
        let conns = connections("""
        [
          {"protocol":"https","uri":"https://relay.plex.direct:443","local":false,"relay":true},
          {"protocol":"https","uri":"https://remote.plex.direct:32400","local":false,"relay":false},
          {"protocol":"https","uri":"https://local.plex.direct:32400","local":true,"relay":false}
        ]
        """)
        XCTAssertEqual(PlexConnectionSelector.best(from: conns)?.absoluteString, "https://local.plex.direct:32400")
    }

    func testPrefersRemoteDirectOverRelay() {
        let conns = connections("""
        [
          {"protocol":"https","uri":"https://relay.plex.direct:443","local":false,"relay":true},
          {"protocol":"https","uri":"https://remote.plex.direct:32400","local":false,"relay":false}
        ]
        """)
        XCTAssertEqual(PlexConnectionSelector.best(from: conns)?.absoluteString, "https://remote.plex.direct:32400")
    }

    func testRelayUsedAsLastResort() {
        let conns = connections(#"[{"protocol":"https","uri":"https://relay.plex.direct:443","local":false,"relay":true}]"#)
        XCTAssertEqual(PlexConnectionSelector.best(from: conns)?.absoluteString, "https://relay.plex.direct:443")
    }

    func testPrefersSecureWithinSameTier() {
        let conns = connections("""
        [
          {"protocol":"http","uri":"http://local.example:32400","local":true,"relay":false},
          {"protocol":"https","uri":"https://local.plex.direct:32400","local":true,"relay":false}
        ]
        """)
        XCTAssertEqual(PlexConnectionSelector.best(from: conns)?.absoluteString, "https://local.plex.direct:32400")
    }

    func testNilWhenNoUsableConnections() {
        XCTAssertNil(PlexConnectionSelector.best(from: connections("[]")))
    }

    func testRankedReturnsAllInPreferenceOrderDeduped() {
        let conns = connections("""
        [
          {"protocol":"https","uri":"https://relay.plex.direct:443","local":false,"relay":true},
          {"protocol":"https","uri":"https://remote.plex.direct:32400","local":false,"relay":false},
          {"protocol":"https","uri":"https://local.plex.direct:32400","local":true,"relay":false},
          {"protocol":"https","uri":"https://local.plex.direct:32400","local":true,"relay":false}
        ]
        """)
        XCTAssertEqual(PlexConnectionSelector.ranked(from: conns).map(\.absoluteString), [
            "https://local.plex.direct:32400",
            "https://remote.plex.direct:32400",
            "https://relay.plex.direct:443"
        ])
    }

    func testTailscaleConnectionFlaggedLocalIsDemotedBelowRealLAN() {
        // Plex marks EVERY bound interface local=1, including a Tailscale tunnel.
        // A positive .remote classification (CGNAT 100.64/10, *.ts.net) must
        // override the flag so the real LAN address wins even when the tunnel is
        // listed first. This is the user's sister-over-Tailscale complaint.
        let conns = connections("""
        [
          {"protocol":"https","uri":"https://100-72-0-9.abcdef.plex.direct:32400","local":true,"relay":false},
          {"protocol":"https","uri":"https://192-168-1-5.abcdef.plex.direct:32400","local":true,"relay":false}
        ]
        """)
        XCTAssertEqual(
            PlexConnectionSelector.ranked(from: conns).map(\.absoluteString),
            [
                "https://192-168-1-5.abcdef.plex.direct:32400",
                "https://100-72-0-9.abcdef.plex.direct:32400"
            ]
        )
    }

    func testTailscaleMagicDNSFlaggedLocalIsDemoted() {
        let conns = connections("""
        [
          {"protocol":"https","uri":"https://server.tail1234.ts.net:32400","local":true,"relay":false},
          {"protocol":"https","uri":"https://192-168-1-5.abcdef.plex.direct:32400","local":true,"relay":false}
        ]
        """)
        XCTAssertEqual(
            PlexConnectionSelector.best(from: conns)?.absoluteString,
            "https://192-168-1-5.abcdef.plex.direct:32400"
        )
    }
}

// MARK: - Reachability-aware server resolution

final class PlexServerReachabilityTests: XCTestCase {
    /// Probe double that answers only for hosts NOT containing `unreachableHostFragment`.
    private final class HostAwareProbe: HTTPClient {
        let unreachableHostFragment: String
        init(unreachableHostFragment: String) { self.unreachableHostFragment = unreachableHostFragment }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let host = baseURL.host ?? ""
            if host.contains(unreachableHostFragment) {
                throw AppError.serverUnreachable
            }
            return (Data("{}".utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private let resourcesJSON = """
    [
      {
        "name":"Brandoland","clientIdentifier":"srv-1","provides":"server","owned":true,"accessToken":"SRVTOKEN",
        "connections":[
          {"protocol":"https","uri":"https://172-18-0-1.hash.plex.direct:32400","local":true,"relay":false},
          {"protocol":"https","uri":"https://remote.hash.plex.direct:32400","local":false,"relay":false},
          {"protocol":"https","uri":"https://relay.plex.direct:443","local":false,"relay":true}
        ]
      }
    ]
    """

    func testProbeHandlesConcurrentRequestsWithoutSharedMutableState() async throws {
        let probe = HostAwareProbe(unreachableHostFragment: "unreachable")
        let url = try XCTUnwrap(URL(string: "https://remote.plex.direct"))
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<256 {
                group.addTask {
                    let (_, response) = try await probe.send(Endpoint(path: "/identity"), baseURL: url)
                    return response.statusCode
                }
            }
            var completed = 0
            for try await status in group {
                XCTAssertEqual(status, 200)
                completed += 1
            }
            XCTAssertEqual(completed, 256)
        }
    }

    func testSkipsUnreachableLocalDockerConnection() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/resources", json: resourcesJSON)
        let probe = HostAwareProbe(unreachableHostFragment: "172-18-0-1")
        let client = PlexAuthClient(
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev"),
            http: http,
            probeHTTP: probe
        )

        let servers = try await client.servers(authToken: "ACCT")
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers.first?.baseURL.absoluteString, "https://remote.hash.plex.direct:32400")
        XCTAssertEqual(servers.first?.accessToken, "SRVTOKEN")
    }

    func testFallsBackToTopRankedWhenNothingReachable() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/resources", json: resourcesJSON)
        // Nothing answers: every probe fails.
        let probe = HostAwareProbe(unreachableHostFragment: ".plex.direct")
        let client = PlexAuthClient(
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev"),
            http: http,
            probeHTTP: probe
        )

        let servers = try await client.servers(authToken: "ACCT")
        // Server still surfaces (so the UI can show "unreachable"), pinned to the
        // most-preferred candidate.
        XCTAssertEqual(servers.first?.baseURL.absoluteString, "https://172-18-0-1.hash.plex.direct:32400")
    }
}

// MARK: - Connection resolver (runtime self-heal)

final class PlexConnectionResolverTests: XCTestCase {
    /// Probe whose reachable host set can change between calls, so tests can
    /// simulate a connection going down or a server moving networks.
    private final class MutableProbe: HTTPClient, @unchecked Sendable {
        private let lock = NSLock()
        private var reachableHosts: Set<String>
        private(set) var probeCount = 0
        init(reachable: Set<String>) { self.reachableHosts = reachable }

        func setReachable(_ hosts: Set<String>) {
            lock.lock(); reachableHosts = hosts; lock.unlock()
        }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            lock.lock(); probeCount += 1; let ok = reachableHosts.contains(baseURL.host ?? ""); lock.unlock()
            guard ok else { throw AppError.serverUnreachable }
            return (Data("{}".utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func url(_ s: String) -> URL { URL(string: s)! }
    private let profile = PlexDeviceProfile(clientIdentifier: "dev")

    func testSingleCandidateNoRefreshSkipsProbe() async {
        let probe = MutableProbe(reachable: [])
        let resolver = PlexConnectionResolver(
            candidates: [url("https://only.host:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: nil
        )
        let resolved = await resolver.resolved()
        XCTAssertEqual(resolved.absoluteString, "https://only.host:32400")
        XCTAssertEqual(probe.probeCount, 0, "A fixed URL must not be probed")
    }

    func testPicksReachableAndSkipsDeadDockerCandidate() async {
        let probe = MutableProbe(reachable: ["remote.host"])
        let resolver = PlexConnectionResolver(
            candidates: [url("https://172-18-0-1.host:32400"), url("https://remote.host:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: nil
        )
        let resolved = await resolver.resolved()
        XCTAssertEqual(resolved.absoluteString, "https://remote.host:32400")
        XCTAssertEqual(resolver.current.absoluteString, "https://remote.host:32400")
    }

    func testRefreshesFromPlexTVWhenAllKnownCandidatesDead() async {
        let probe = MutableProbe(reachable: ["moved.host"])
        let resolver = PlexConnectionResolver(
            candidates: [url("https://old-dead.host:32400")],
            deviceProfile: profile, token: "T", probe: probe,
            refresh: { [self] in [url("https://moved.host:32400")] }
        )
        let resolved = await resolver.resolved()
        XCTAssertEqual(resolved.absoluteString, "https://moved.host:32400")
        XCTAssertEqual(
            Set(resolver.knownBaseURLs.map(\.host)),
            ["old-dead.host", "moved.host"]
        )
    }

    func testReportFailureReProbesAndHeals() async {
        let probe = MutableProbe(reachable: ["a.host"])
        let resolver = PlexConnectionResolver(
            candidates: [url("https://a.host:32400"), url("https://b.host:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: nil
        )
        let first = await resolver.resolved()
        XCTAssertEqual(first.absoluteString, "https://a.host:32400")

        // a.host goes down, b.host comes up; report the failure and re-resolve.
        probe.setReachable(["b.host"])
        resolver.reportFailure(first)
        let healed = await resolver.resolved()
        XCTAssertEqual(healed.absoluteString, "https://b.host:32400")
    }

    func testReportFailureInvalidatesConfirmedReachabilityUntilReProbe() async {
        // r8-stale-reachability-locality: a confirmed connection that later fails
        // must revert `hasConfirmedReachableConnection` to false, so locality reads
        // as `.unknown` (not a stale `.local`) until a fresh probe re-confirms —
        // otherwise a dead LAN box keeps winning best-source selection over a
        // genuinely reachable remote twin.
        let probe = MutableProbe(reachable: ["lan.host"])
        let resolver = PlexConnectionResolver(
            candidates: [url("https://lan.host:32400"), url("https://remote.host:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: nil
        )
        let first = await resolver.resolved()
        XCTAssertEqual(first.absoluteString, "https://lan.host:32400")
        XCTAssertTrue(resolver.hasConfirmedReachableConnection, "A probed connection is confirmed")

        // The LAN box dies. Reporting the failure clears the cache AND the
        // confidence flag — no probe has re-confirmed anything yet.
        probe.setReachable([])
        resolver.reportFailure(first)
        XCTAssertFalse(
            resolver.hasConfirmedReachableConnection,
            "A reported failure must drop confirmed reachability until a fresh probe re-confirms"
        )

        // Remote comes up; a successful re-resolve re-confirms.
        probe.setReachable(["remote.host"])
        let healed = await resolver.resolved()
        XCTAssertEqual(healed.absoluteString, "https://remote.host:32400")
        XCTAssertTrue(resolver.hasConfirmedReachableConnection, "A fresh successful probe re-confirms")
    }

    func testFailedProbeSweepInvalidatesPersistedSeedConfidence() async {
        // A persisted last-known-good seed makes `hasConfirmedReachableConnection`
        // true up front (it worked last launch). But once a full probe sweep runs
        // and even the seed does not answer, confidence must drop to false so the
        // seed's locality is no longer trusted — the server is demonstrably down.
        let probe = MutableProbe(reachable: [])   // nothing answers this session
        let resolver = PlexConnectionResolver(
            candidates: [url("https://lan.host:32400"), url("https://remote.host:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: { [] },
            reachableSeed: url("https://lan.host:32400")
        )
        XCTAssertTrue(
            resolver.hasConfirmedReachableConnection,
            "A persisted seed is trusted before any probe disproves it"
        )
        _ = await resolver.resolved()   // full sweep finds nothing reachable
        XCTAssertFalse(
            resolver.hasConfirmedReachableConnection,
            "Once the seed itself fails its probe, its locality is no longer trusted"
        )
    }

    func testFallsBackToFirstCandidateWhenNothingReachable() async {
        let probe = MutableProbe(reachable: [])
        let resolver = PlexConnectionResolver(
            candidates: [url("https://primary.host:32400"), url("https://other.host:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: { [] }
        )
        let resolved = await resolver.resolved()
        XCTAssertEqual(resolved.absoluteString, "https://primary.host:32400")
        // Not cached (unreachable), so a later reachable state re-resolves.
        probe.setReachable(["other.host"])
        // primary still dead; resolver should now find the reachable other.host.
        // (No reportFailure needed because an unreachable result is never cached.)
        let retry = await resolver.resolved()
        XCTAssertEqual(retry.absoluteString, "https://other.host:32400")
    }

    func testReturnsImmediatelyOnFirstSuccessWithoutWaitingForDeadProbes() async throws {
        // One reachable LAN address plus several candidates that "hang" until
        // cancelled. The resolver must return as soon as the LAN host answers,
        // never blocking on the slow ones.
        let probe = SlowProbe(fastReachable: "lan.host", slowHosts: ["dead-a.host", "dead-b.host", "dead-c.host"])
        let resolver = PlexConnectionResolver(
            candidates: [
                url("https://dead-a.host:32400"),
                url("https://lan.host:32400"),
                url("https://dead-b.host:32400"),
                url("https://dead-c.host:32400")
            ],
            deviceProfile: profile, token: "T", probe: probe, refresh: nil
        )
        let start = Date()
        let resolved = await resolver.resolved()
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(resolved.absoluteString, "https://lan.host:32400")
        XCTAssertLessThan(elapsed, 1.0, "Resolution must not wait on the slow/dead probes")
    }

    func testCellularSkipsStaleLANSeedAndBridgeUntilRemoteFails() async {
        let home = url("https://192-168-1-42.test.plex.direct:32400")
        let bridge = url("https://172.18.0.1:32400")
        let remote = url("https://203-0-113-42.test.plex.direct:32400")
        let probe = MutableProbe(reachable: [remote.host!])
        let resolver = PlexConnectionResolver(
            candidates: [home, bridge, remote], deviceProfile: profile, token: "fixture",
            probe: probe, cellularOnlyPath: { true }, reachableSeed: home
        )
        let result = await resolver.resolved()
        XCTAssertEqual(result, remote)
        XCTAssertEqual(probe.probeCount, 1)

        probe.setReachable([home.host!])
        resolver.reportFailure(remote)
        let fallback = await resolver.resolved()
        XCTAssertEqual(fallback, home)
    }

    func testLANStillWinsOverPreviouslyReachableRemoteOnDefaultPath() async {
        let home = url("https://192.168.1.42:32400")
        let remote = url("https://203.0.113.42:32400")
        let probe = MutableProbe(reachable: [home.host!, remote.host!])
        let resolver = PlexConnectionResolver(
            candidates: [remote, home], deviceProfile: profile, token: "fixture",
            probe: probe, reachableSeed: remote
        )
        let result = await resolver.resolved()
        XCTAssertEqual(result, home)
        XCTAssertEqual(probe.probeCount, 1)
    }

    func testPrivateLANProbedAndPreferredOverDockerBridge() async {
        // Both reachable; the resolver must prefer the 192.168 LAN address over
        // the 172.x Docker-bridge candidate listed first.
        let probe = MutableProbe(reachable: ["192-168-68-71.h", "172-18-0-1.h"])
        let resolver = PlexConnectionResolver(
            candidates: [url("https://172-18-0-1.h:32400"), url("https://192-168-68-71.h:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: nil
        )
        let resolved = await resolver.resolved()
        XCTAssertEqual(resolved.absoluteString, "https://192-168-68-71.h:32400")
    }

    func testReachableSeedAndCallbackPersistChosenConnection() async {
        let probe = MutableProbe(reachable: ["good.host", "seed.host"])
        var persisted: String?
        let resolver = PlexConnectionResolver(
            candidates: [url("https://good.host:32400")],
            deviceProfile: profile, token: "T", probe: probe, refresh: nil,
            reachableSeed: url("https://seed.host:32400"),
            onReachable: { persisted = $0.absoluteString }
        )
        // Seed is prepended, so it becomes a candidate and (being reachable) wins.
        let resolved = await resolver.resolved()
        XCTAssertEqual(resolved.absoluteString, "https://seed.host:32400")
        XCTAssertEqual(persisted, "https://seed.host:32400", "Resolved connection must be persisted via onReachable")
    }

    func testPrioritizedDedupesAndOrdersLANFirst() {
        let ordered = PlexConnectionResolver.prioritized([
            url("https://45-56-108-77.h:32400"),   // public
            url("https://172-18-0-1.h:32400"),     // docker bridge
            url("https://192-168-68-71.h:32400"),  // LAN
            url("https://192-168-68-71.h:32400"),  // duplicate LAN
            url("https://relay.plex.direct:443")   // hostname
        ]).map(\.absoluteString)
        XCTAssertEqual(ordered, [
            "https://192-168-68-71.h:32400",
            "https://relay.plex.direct:443",
            "https://172-18-0-1.h:32400",
            "https://45-56-108-77.h:32400"
        ])
    }

    /// Probe where some hosts answer instantly and others suspend until the
    /// task is cancelled (simulating a dead address stuck in connect).
    private final class SlowProbe: HTTPClient, @unchecked Sendable {
        let fastReachable: String
        let slowHosts: Set<String>
        init(fastReachable: String, slowHosts: Set<String>) {
            self.fastReachable = fastReachable
            self.slowHosts = slowHosts
        }
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let host = baseURL.host ?? ""
            if host == fastReachable {
                return (Data("{}".utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if slowHosts.contains(host) {
                try await Task.sleep(nanoseconds: 30 * 1_000_000_000) // 30s unless cancelled
                throw AppError.serverUnreachable
            }
            throw AppError.serverUnreachable
        }
    }
}

// MARK: - Provider mapping

final class PlexProviderMappingTests: XCTestCase {
    func testSeriesOrderingAndExactEpisodeGUIDs() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/show", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"show","type":"show","Guid":[{"id":"tvdb://81189"}],
        "Preferences":{"Setting":[{"id":"useOriginalTitle","value":true},{"id":"episodeOrdering","value":"tvdbDvd"}]}}]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/episode", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"episode","type":"episode","grandparentRatingKey":"show",
        "parentIndex":0,"index":1,"Guid":[{"id":"tvdb://349232"}]}]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let series = try await provider.item(id: "show")
        let episode = try await provider.item(id: "episode")
        XCTAssertEqual(series.episodeOrdering, .dvd)
        XCTAssertEqual(series.providerID(.tvdb), "81189")
        XCTAssertEqual(episode.providerID(.tvdb), "349232")
        XCTAssertNil(episode.providerID(.seriesTvdb))
        XCTAssertEqual(episode.seriesID, "show")
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/metadata/show"))
        XCTAssertTrue(query.contains(URLQueryItem(name: "includePreferences", value: "1")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "includeGuids", value: "1")))
        XCTAssertEqual(PlexProvider.episodeOrdering("tvdbAiring"), .aired)
        XCTAssertEqual(PlexProvider.episodeOrdering("tvdbAbsolute"), .absolute)
        XCTAssertEqual(PlexProvider.episodeOrdering("tmdbAiring"), .tmdb)
        XCTAssertEqual(PlexProvider.episodeOrdering("futureOrder"), .unknown)
        XCTAssertNil(PlexProvider.episodeOrdering(""))
    }

    func testSubtitleAccessibilitySurvivesFlagsAndContainerTitles() throws {
        let provider = PlexProvider(session: makeSession(), http: StubHTTPClient())
        for metadata in [
            #""hearingImpaired":true"#,
            #""hearingImpaired":1"#,
            #""hearingImpaired":"1""#,
            #""title":"English [SDH]""#,
            #""extendedDisplayTitle":"English (CC)""#
        ] {
            let json = #"{"index":2,"streamType":3,"codec":"srt","languageTag":"en","# + metadata + "}"
            let dto = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(json.utf8))
            XCTAssertTrue(try provider.map(stream: dto, itemID: "movie", mediaSourceID: "file").isHearingImpaired)
        }
        let plain = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(
            #"{"index":1,"streamType":3,"codec":"srt","languageTag":"hi","title":"Hindi"}"#.utf8))
        XCTAssertFalse(try provider.map(stream: plain, itemID: "movie", mediaSourceID: "file").isHearingImpaired)
    }

    func testAudioTrackMappingRetainsItsOwnProfileAndSpatialEvidence() throws {
        let provider = PlexProvider(session: makeSession(), http: StubHTTPClient())
        for (fields, expected) in [
            (#""codec":"dca","profile":"MA + DTS:X IMAX""#, "MA + DTS:X IMAX"),
            (#""codec":"truehd","extendedDisplayTitle":"English TrueHD Atmos""#, "Atmos"),
            (#""codec":"eac3","profile":"JOC""#, "JOC")
        ] {
            let dto = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(
                (#"{"index":3,"streamType":2,"channels":8,"# + fields + "}").utf8
            ))
            let track = try provider.map(stream: dto, itemID: "movie", mediaSourceID: "file")
            XCTAssertEqual(track.id, 3)
            XCTAssertEqual(track.profile, expected)
        }
    }

    func testExplicitPlexAudioDescriptionFlagSurvivesMappingAndEnrichment() throws {
        let provider = PlexProvider(session: makeSession(), http: StubHTTPClient())
        for value in ["true", "1", #""1""#] {
            let dto = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(
                (#"{"index":3,"streamType":2,"codec":"aac","languageTag":"en","visualImpaired":"# + value + "}").utf8
            ))
            let mapped = try provider.map(stream: dto, itemID: "movie", mediaSourceID: "file")
            XCTAssertTrue(mapped.isVisualImpaired)
            XCTAssertTrue(MediaTrack(id: 3, kind: .audio, displayTitle: "English", language: "en")
                .enriched(withProvider: mapped).isVisualImpaired)
            XCTAssertFalse(mapped.isCommentary)
        }
        for fields in [#""title":"Audio Description""#, #""visualImpaired":false"#] {
            let dto = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(
                (#"{"index":3,"streamType":2,"# + fields + "}").utf8
            ))
            XCTAssertFalse(try provider.map(stream: dto, itemID: "movie", mediaSourceID: "file").isVisualImpaired)
        }
    }

    func testAudioMappingPreservesRawVersionTitle() throws {
        let provider = PlexProvider(session: makeSession(), http: StubHTTPClient())
        let dto = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(
            #"{"index":3,"streamType":2,"codec":"dca","channels":6,"languageTag":"fr","language":"French","extendedDisplayTitle":"French DTS 5.1","title":"VFQ"}"#.utf8
        ))
        let track = try provider.map(stream: dto, itemID: "movie", mediaSourceID: "file")
        XCTAssertEqual(track.id, 3)
        XCTAssertEqual(track.language, "fr")
        XCTAssertEqual(track.displayTitle, "French DTS 5.1 VFQ")
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: track.displayTitle, sourceTitle: track.sourceTitle, language: track.language,
                                    codec: track.codec, channels: track.channels, trackID: track.id,
                                    locale: Locale(identifier: "fr")),
            TrackLabel(base: .content("Français"), qualifiers: [.version("VFQ"), .format("DTS 5.1")])
        )
        let legacy = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(
            #"{"index":3,"streamType":2,"languageCode":"fra","language":"French","title":"VFQ"}"#.utf8
        ))
        let mapped = try provider.map(stream: legacy, itemID: "movie", mediaSourceID: "file")
        XCTAssertEqual(AudioLanguagePolicy.trackLanguage(mapped), "fr-CA")
    }

    func testContainerNamesSurvivePlexGeneratedTitlesAndEngineEnrichment() throws {
        let provider = PlexProvider(session: makeSession(), http: StubHTTPClient())
        for (streamType, title, expected) in [
            (2, "Director Commentary", TrackLabel(base: .content("English"),
                qualifiers: [.title("Director Commentary"), .format("AAC Stereo")])),
            (3, "Signs & Songs", TrackLabel(base: .content("English"), qualifiers: [.title("Signs & Songs")])),
            (3, "Full subs", TrackLabel(base: .content("English"), qualifiers: [.title("Full subs")]))
        ] {
            let json = """
            {"index":3,"streamType":\(streamType),"codec":"\(streamType == 2 ? "aac" : "srt")",
             "channels":2,"languageTag":"en","displayTitle":"English",
             "extendedDisplayTitle":"English","title":"\(title)"}
            """
            let dto = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(json.utf8))
            let track = try provider.map(stream: dto, itemID: "movie", mediaSourceID: "file")
            let engine = MediaTrack(id: track.id, kind: track.kind, displayTitle: "English", language: "en")
            let enriched = engine.enriched(withProvider: track)
            XCTAssertEqual(enriched.sourceTitle, title)
            let label = streamType == 2
                ? TrackLabeling.audioLabel(
                    displayTitle: enriched.displayTitle, sourceTitle: enriched.sourceTitle, language: enriched.language,
                    codec: enriched.codec, channels: enriched.channels, trackID: enriched.id, locale: Locale(identifier: "en"))
                : TrackLabeling.subtitleLabel(
                    displayTitle: enriched.displayTitle, sourceTitle: enriched.sourceTitle, language: enriched.language,
                    codec: enriched.codec, isForced: false, isImageBased: false, trackID: enriched.id,
                    locale: Locale(identifier: "en"))
            XCTAssertEqual(label, expected)
        }
    }

    func testSubtitleMappingPreservesRawVersionsAlongsideForcedAndRegionalMetadata() throws {
        let provider = PlexProvider(session: makeSession(), http: StubHTTPClient())
        for (metadata, qualifiers) in [
            (#""extendedDisplayTitle":"French (Forced)","title":"French (VFF)""#, [.version("VFF"), .forced]),
            (#""extendedDisplayTitle":"French (Forced)","title":"French (VFQ)""#, [.version("VFQ"), .forced]),
            (#""extendedDisplayTitle":"French (Forced)","displayTitle":"French (VFQ)""#, [.version("VFQ"), .forced]),
            (#""extendedDisplayTitle":"French (VFF)","title":"French (VFQ)""#,
             [.title("French (VFQ)"), .version("VFF"), .forced])
        ] as [(String, [TrackLabel.Qualifier])] {
            let json = #"{"index":3,"streamType":3,"codec":"srt","languageTag":"fr-CA","forced":true,"# + metadata + "}"
            let dto = try JSONDecoder.plozz.decode(PlexStream.self, from: Data(json.utf8))
            let track = try provider.map(stream: dto, itemID: "movie", mediaSourceID: "file")
            XCTAssertEqual(track.id, 3)
            XCTAssertEqual(track.language, "fr-CA")
            XCTAssertTrue(track.isForced)
            XCTAssertNil(track.channels)
            XCTAssertEqual(
                TrackLabeling.subtitleLabel(
                    displayTitle: track.displayTitle, sourceTitle: track.sourceTitle, language: track.language, codec: track.codec,
                    isForced: track.isForced, isImageBased: track.isImageBasedSubtitle,
                    trackID: track.id, locale: Locale(identifier: "en")
                ),
                TrackLabel(base: .content("French (Canada)"), qualifiers: qualifiers)
            )
        }
    }

    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "srv", name: "Home", baseURL: URL(string: "https://plex.host:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    private func makeClient(_ stub: StubHTTPClient) -> PlexClient {
        PlexClient(
            baseURL: URL(string: "https://plex.host:32400")!,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"),
            token: "TOKEN",
            http: stub
        )
    }

    func testLibrariesMapSectionType() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections", json: """
        {"MediaContainer":{"size":2,"Directory":[
          {"key":"1","title":"Movies","type":"movie","thumb":"/m.png"},
          {"key":"2","title":"Shows","type":"show"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let libs = try await provider.libraries().filter { $0.kind != .collection }
        XCTAssertEqual(libs.map(\.title), ["Movies", "Shows"])
        XCTAssertEqual(libs.map(\.id), ["1", "2"])
        XCTAssertEqual(libs[0].kind, .movie)
        XCTAssertEqual(libs[1].kind, .series)
    }

    func testTrailersFilterToTrailerSubtype() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/101/extras", json: """
        {"MediaContainer":{"size":2,"Metadata":[
          {"ratingKey":"e1","type":"clip","subtype":"trailer","title":"Trailer"},
          {"ratingKey":"e2","type":"clip","subtype":"behindTheScenes","title":"Making Of"}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/101", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"101","type":"movie","title":"Movie","primaryExtraKey":"e1"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let trailers = try await provider.trailers(for: "101")

        XCTAssertEqual(trailers.map(\.id), ["e1"])
        XCTAssertEqual(trailers.first?.title, "Trailer")
        XCTAssertEqual(trailers.first?.isTrailer, true)
        XCTAssertEqual(trailers.first?.kind, .video)
    }

    func testExtrasMapTypesAndExcludeHostedClips() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/101/extras", json: """
        {"MediaContainer":{"size":3,"Metadata":[
          {"ratingKey":"e1","type":"clip","subtype":"behindTheScenes","title":"Making Of",
           "thumb":"/library/metadata/e1/thumb/1","art":"/library/metadata/101/art/1",
           "Media":[{"Part":[{"key":"/library/parts/1/file.mkv","file":"/movies/Making Of.mkv"}]}]},
          {"ratingKey":"e2","type":"clip","extraType":2,"title":"Alternate Ending",
           "thumb":"/library/metadata/e2/thumb/1","art":"/library/metadata/101/art/1",
           "Media":[{"Part":[{"key":"/library/parts/2/file.mkv","file":"/movies/Alternate Ending.mkv"}]}]},
          {"ratingKey":"e3","guid":"iva://provider/123","type":"clip","subtype":"trailer","title":"Hosted Trailer"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let extras = try await provider.extras(for: "101")

        XCTAssertEqual(extras.map(\.item.id), ["e1", "e2"])
        XCTAssertEqual(extras.map(\.kind), [.behindTheScenes, .deletedScene])
        XCTAssertEqual(extras.map(\.rawProviderType), ["behindTheScenes", "2"])
        XCTAssertEqual(extras.map(\.item.kind), [.video, .video])
        XCTAssertTrue(extras[0].item.backdropURL == extras[1].item.backdropURL)
        for extra in extras {
            for (url, path, width) in [
                (extra.item.posterURL, "/library/metadata/\(extra.item.id)/thumb/1", "500"),
                (extra.item.backdropURL, "/library/metadata/101/art/1", "1280")
            ] {
                let components = try XCTUnwrap(url.flatMap {
                    URLComponents(url: $0, resolvingAgainstBaseURL: false)
                })
                XCTAssertEqual(components.path, "/photo/:/transcode")
                let query = components.queryItems ?? []
                XCTAssertEqual(query.first(where: { $0.name == "width" })?.value, width)
                XCTAssertTrue(query.first(where: { $0.name == "X-Plex-Token" })?.value == "TOKEN")
                let inner = try XCTUnwrap(
                    query.first(where: { $0.name == "url" })?.value.flatMap(URLComponents.init(string:))
                )
                XCTAssertEqual(inner.path, path)
                XCTAssertTrue(inner.queryItems?.first(where: { $0.name == "X-Plex-Token" })?.value == "TOKEN")
            }
        }
        XCTAssertEqual(
            stub.queryItems(forPathSuffix: "/library/metadata/101/extras")?
                .first(where: { $0.name == "includeExternalMedia" })?.value,
            "0"
        )
    }

    func testTrailersKeepHostedFallbackAndHonorPrimaryExtraPath() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/101/extras", json: """
        {"MediaContainer":{"size":2,"Metadata":[
          {"ratingKey":"local","type":"clip","subtype":"trailer","title":"Local Trailer",
           "Media":[{"Part":[{"key":"/library/parts/1/file.mkv","file":"/movies/Trailer.mkv"}]}]},
          {"ratingKey":"hosted","guid":"iva://provider/123","type":"clip","subtype":"trailer","title":"Hosted Trailer"}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/101", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"101","type":"movie","title":"Movie",
           "primaryExtraKey":"/library/metadata/hosted"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let trailers = try await provider.trailers(for: "101")

        XCTAssertEqual(trailers.map(\.id), ["hosted", "local"])
        XCTAssertFalse(
            stub.queryItems(forPathSuffix: "/library/metadata/101/extras")?
                .contains(where: { $0.name == "includeExternalMedia" }) ?? true
        )
    }

    func testTrailersEmptyWhenNoExtras() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/101/extras", json: """
        {"MediaContainer":{"size":0}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let trailers = try await provider.trailers(for: "101")
        XCTAssertTrue(trailers.isEmpty)
    }

    func testContinueWatchingMapsResumeFields() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/onDeck", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"101","type":"movie","title":"Blade Runner","year":1982,
           "duration":7200000,"viewOffset":1800000}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let items = try await provider.continueWatching(limit: 10)
        XCTAssertEqual(items.count, 1)
        let item = items[0]
        XCTAssertEqual(item.id, "101")
        XCTAssertEqual(item.title, "Blade Runner")
        XCTAssertEqual(item.kind, .movie)
        XCTAssertEqual(item.productionYear, 1982)
        XCTAssertEqual(item.runtime, 7200)
        XCTAssertEqual(item.resumePosition, 1800)
        XCTAssertEqual(item.playedPercentage ?? 0, 0.25, accuracy: 0.001)

        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/onDeck"))
        XCTAssertEqual(query.first(where: { $0.name == "includeGuids" })?.value, "1")
    }

    /// r6-plex-cw-recency regression: an onDeck *next* episode has no
    /// `lastViewedAt` of its own (it's unwatched), so without stamping it sorts to
    /// the bottom of a merged Continue Watching row. The provider must stamp it with
    /// its exact series' last-viewed date, keyed by `grandparentRatingKey`.
    func testContinueWatchingStampsNextEpisodeWithSeriesRecency() async throws {
        let stub = StubHTTPClient()
        // onDeck: an unwatched next episode (no viewOffset, no lastViewedAt) whose
        // grandparent (series) ratingKey is 900.
        stub.stub(pathSuffix: "/library/onDeck", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"e2","type":"episode","title":"Episode 2","index":2,"parentIndex":1,
           "grandparentRatingKey":"900","grandparentTitle":"The Series","duration":1800000}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/900", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"900","type":"show","title":"The Series","lastViewedAt":1700000000}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let items = try await provider.continueWatching(limit: 10)
        XCTAssertEqual(items.count, 1)
        let item = items[0]
        XCTAssertEqual(item.id, "e2")
        XCTAssertEqual(item.seriesID, "900")
        XCTAssertEqual(item.lastPlayedAt, Date(timeIntervalSince1970: 1_700_000_000),
                       "A next-up episode with no lastViewedAt must inherit its series' recency")

        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/metadata/900"))
        XCTAssertEqual(query.first(where: { $0.name == "includeGuids" })?.value, "1")
        XCTAssertFalse(stub.sentPaths.contains { $0.hasSuffix("/library/all") })
    }

    func testServerHistoryKeepsBriefEpisodeRegardlessOfCompletedSeriesHistory() async throws {
        for watched in [0, 1] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/hubs/continueWatching/items", json: """
            {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"ep","type":"episode",
             "index":8,"grandparentRatingKey":"900","viewOffset":2000,"duration":1800000}]}}
            """)
            stub.stub(pathSuffix: "/library/metadata/900", json: """
            {"MediaContainer":{"Metadata":[{"ratingKey":"900","type":"show","viewedLeafCount":\(watched)}]}}
            """)
            let provider = PlexProvider(session: makeSession(), http: stub)
            let items = try await provider.homeContinueWatching(limit: 10, inLibraries: nil, separateNextUp: false)
            let native = try await provider.serverHomeItems(
                section: .init(id: "plex:continueWatching", kind: .continueWatching), limit: 10, excludingLibraryIDs: []
            )
            let history = try await provider.continueWatching(limit: 10)
            for result in [items, native, history] {
                let curated = ContinueWatchingPolicy.default.curated(result)
                XCTAssertEqual(curated.map(\.id), ["ep"])
                XCTAssertEqual(curated.first?.resumePosition, 2)
                XCTAssertEqual(curated.first?.playedPercentage ?? 0, 2.0 / 1800, accuracy: 0.00001)
            }
        }
    }

    func testContinueWatchingUsesNewerSeriesActivityWithoutDiscardingNextEpisodeResume() async throws {
        for endpoint in ["/hubs/continueWatching/items", "/library/onDeck"] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: endpoint, json: """
            {"MediaContainer":{"size":1,"Metadata":[
              {"ratingKey":"e5","type":"episode","title":"Episode 5","index":5,"parentIndex":1,
               "grandparentRatingKey":"900","duration":1800000,"viewOffset":600000,
               "lastViewedAt":1650000000}
            ]}}
            """)
            stub.stub(pathSuffix: "/library/metadata/900", json: """
            {"MediaContainer":{"size":1,"Metadata":[
              {"ratingKey":"900","type":"show","lastViewedAt":1700000000}
            ]}}
            """)
            let items = try await PlexProvider(session: makeSession(), http: stub).continueWatching(limit: 10)
            let item = try XCTUnwrap(items.first)
            XCTAssertEqual(item.lastPlayedAt, Date(timeIntervalSince1970: 1_700_000_000),
                           "Finishing episode 4 today must not bury episode 5 under its old resume date")
            XCTAssertEqual(item.id, "e5")
            XCTAssertEqual(item.resumePosition, 600)
            XCTAssertEqual(item.playedPercentage ?? 0, 1.0 / 3, accuracy: 0.001)
            XCTAssertFalse(item.isPlayed)
            XCTAssertTrue(stub.sentPaths.contains("/library/metadata/900"))
        }
    }

    func testContinueWatchingNeverBackdatesEpisodeForOlderOrMissingSeriesActivity() async throws {
        for seriesDate in ["1600000000", "null"] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/hubs/continueWatching/items", json: """
            {"MediaContainer":{"size":1,"Metadata":[
              {"ratingKey":"e5","type":"episode","title":"Episode 5",
               "grandparentRatingKey":"900","viewOffset":600000,"lastViewedAt":1650000000}
            ]}}
            """)
            stub.stub(pathSuffix: "/library/metadata/900", json: """
            {"MediaContainer":{"size":1,"Metadata":[
              {"ratingKey":"900","type":"show","lastViewedAt":\(seriesDate)}
            ]}}
            """)
            let items = try await PlexProvider(session: makeSession(), http: stub).continueWatching(limit: 10)
            XCTAssertEqual(items.first?.lastPlayedAt, Date(timeIntervalSince1970: 1_650_000_000))
            XCTAssertEqual(items.first?.resumePosition, 600)
        }
    }

    func testContinueWatchingUnlimitedReadsPastSixtyAcrossShortPages() async throws {
        let stub = StubHTTPClient()
        let first = (0..<40).map {
            #"{"ratingKey":"m\#($0)","type":"movie","title":"Movie \#($0)"}"#
        }.joined(separator: ",")
        let second = (40..<65).map {
            #"{"ratingKey":"m\#($0)","type":"movie","title":"Movie \#($0)"}"#
        }.joined(separator: ",")
        stub.stubSequence(pathSuffix: "/hubs/continueWatching/items", jsons: [
            """
            {"MediaContainer":{"size":1,"Hub":[{
              "size":40,"totalSize":65,"offset":0,"more":true,
              "Metadata":[\(first)]
            }]}}
            """,
            """
            {"MediaContainer":{
              "size":25,"totalSize":65,"offset":40,"Metadata":[\(second)]
            }}
            """
        ])

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).continueWatching(limit: Int.max)

        XCTAssertEqual(items.count, 65)
        XCTAssertEqual(items.first?.id, "m0")
        XCTAssertEqual(items.last?.id, "m64")
        let hubRequests = zip(stub.sentPaths, stub.sentQueryItems).filter {
            $0.0.hasSuffix("/hubs/continueWatching/items")
        }
        XCTAssertEqual(
            hubRequests.compactMap {
                $0.1.first { $0.name == "X-Plex-Container-Start" }?.value
            },
            ["0", "40"]
        )
        let sizes = hubRequests.compactMap {
            $0.1.first { $0.name == "X-Plex-Container-Size" }?.value
                .flatMap { Int($0) }
        }
        XCTAssertEqual(sizes, [100, 100])
        XCTAssertTrue(sizes.allSatisfy { $0 <= 100 })
    }

    func testContinueWatchingUnlimitedHandlesServerPageCapWithoutTotal() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/hubs/continueWatching/items", jsons: [
            """
            {"MediaContainer":{"size":2,"offset":0,"Metadata":[
              {"ratingKey":"m0","type":"movie","title":"Zero"},
              {"ratingKey":"m1","type":"movie","title":"One"}
            ]}}
            """,
            """
            {"MediaContainer":{"size":1,"offset":2,"Metadata":[
              {"ratingKey":"m2","type":"movie","title":"Two"}
            ]}}
            """,
            """
            {"MediaContainer":{"size":0,"offset":3,"Metadata":[]}}
            """
        ])

        let items = try await makeClient(stub).continueWatchingHub(limit: Int.max)

        XCTAssertEqual(items.map(\.ratingKey), ["m0", "m1", "m2"])
        XCTAssertEqual(
            stub.sentQueryItems.compactMap {
                $0.first { $0.name == "X-Plex-Container-Start" }?.value
            },
            ["0", "2", "3"]
        )
    }

    func testContinueWatchingUsesItemsEndpointWhenHomeRouteOmitsUntouchedNextEpisode() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/home/continueWatching", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"movie","type":"movie","title":"In progress","viewOffset":600000}
        ]}}
        """)
        stub.stub(pathSuffix: "/hubs/continueWatching/items", json: """
        {"MediaContainer":{"size":2,"totalSize":2,"offset":0,"Metadata":[
          {"ratingKey":"e6","type":"episode","title":"Episode 6","grandparentRatingKey":"900",
           "index":6,"parentIndex":1,"lastViewedAt":1700000000},
          {"ratingKey":"movie","type":"movie","title":"In progress","viewOffset":600000}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/900", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"900","type":"show","lastViewedAt":1700000000}
        ]}}
        """)
        let items = try await PlexProvider(session: makeSession(), http: stub).continueWatching(limit: Int.max)
        XCTAssertEqual(items.map(\.id), ["e6", "movie"])
        XCTAssertEqual(items.first?.episodeNumber, 6)
        XCTAssertEqual(items.first?.lastPlayedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(stub.sentPaths, ["/hubs/continueWatching/items", "/library/metadata/900"])
    }

    func testContinueWatchingEmptyItemsFeedIsAuthoritative() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/continueWatching/items", json: """
        {"MediaContainer":{"size":1,"Hub":[{
          "size":0,"totalSize":0,"offset":0,"more":false,"Metadata":[]
        }]}}
        """)
        stub.stub(pathSuffix: "/hubs/continueWatching", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"dismissed","type":"movie","title":"Dismissed"}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/onDeck", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"dismissed","type":"movie","title":"Dismissed"}
        ]}}
        """)

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).continueWatching(limit: Int.max)

        XCTAssertTrue(items.isEmpty)
        XCTAssertEqual(stub.sentPaths, ["/hubs/continueWatching/items"])
    }

    func testContinueWatchingUnlimitedKeepsNextUpWithoutViewOffset() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/continueWatching/items", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
          {"ratingKey":"e2","type":"episode","title":"Episode 2",
           "grandparentRatingKey":"900","grandparentTitle":"The Series",
           "duration":1800000}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/900", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"900","type":"show","title":"The Series","lastViewedAt":1700000000}
        ]}}
        """)

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).continueWatching(limit: Int.max)

        XCTAssertEqual(items.map(\.id), ["e2"])
        XCTAssertNil(items[0].resumePosition)
        XCTAssertEqual(
            items[0].lastPlayedAt,
            Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    func testContinueWatchingRecencyUsesOnlyReferencedSeriesInBoundedBatches() async throws {
        let stub = StubHTTPClient()
        let episodes = (0..<51).map {
            """
            {"ratingKey":"e\($0)","type":"episode","title":"Episode \($0)",
             "grandparentRatingKey":"s\($0)","grandparentTitle":"Series \($0)",
             "lastViewedAt":\($0.isMultiple(of: 2) ? "1650000000" : "null")}
            """
        }.joined(separator: ",")
        stub.stub(pathSuffix: "/hubs/continueWatching/items", json: """
        {"MediaContainer":{"size":51,"totalSize":51,"offset":0,"Metadata":[\(episodes)]}}
        """)

        let seriesIDs = (0..<51).map { "s\($0)" }.sorted()
        for start in stride(from: 0, to: seriesIDs.count, by: 50) {
            let batch = Array(seriesIDs[start..<min(start + 50, seriesIDs.count)])
            let shows = batch.map {
                #"{"ratingKey":"\#($0)","type":"show","title":"\#($0)","lastViewedAt":1700000000}"#
            }.joined(separator: ",")
            stub.stub(
                pathSuffix: "/library/metadata/\(batch.joined(separator: ","))",
                json: """
                {"MediaContainer":{"size":\(batch.count),"Metadata":[\(shows)]}}
                """
            )
        }

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).continueWatching(limit: Int.max)

        XCTAssertEqual(items.count, 51)
        XCTAssertTrue(items.allSatisfy { $0.lastPlayedAt == Date(timeIntervalSince1970: 1_700_000_000) })
        let metadataPaths = stub.sentPaths.filter {
            $0.hasPrefix("/library/metadata/")
        }
        XCTAssertEqual(metadataPaths.count, 2)
        XCTAssertTrue(metadataPaths.allSatisfy {
            $0.dropFirst("/library/metadata/".count).split(separator: ",").count <= 50
        })
        XCTAssertFalse(stub.sentPaths.contains { $0.hasSuffix("/library/all") })
        let requestedSizes = stub.sentQueryItems.compactMap {
            $0.first { $0.name == "X-Plex-Container-Size" }?.value
                .flatMap { Int($0) }
        }
        XCTAssertTrue(requestedSizes.allSatisfy { $0 <= 100 })
    }

    func testContinueWatchingRecencyFailureKeepsFeedItemUnstamped() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/continueWatching/items", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"e2","type":"episode","title":"Episode 2",
           "grandparentRatingKey":"900","grandparentTitle":"The Series"}
        ]}}
        """)

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).continueWatching(limit: 10)

        XCTAssertEqual(items.map(\.id), ["e2"])
        XCTAssertNil(items[0].lastPlayedAt)
        XCTAssertTrue(stub.sentPaths.contains("/library/metadata/900"))
        XCTAssertFalse(stub.sentPaths.contains("/hubs/continueWatching"))
        XCTAssertFalse(stub.sentPaths.contains("/library/onDeck"))
    }

    func testContinueWatchingFiniteLimitFallsBackOnlyAfterEndpointFailure() async throws {
        let stub = StubHTTPClient()
        stub.stub(
            pathSuffix: "/hubs/continueWatching/items",
            json: #"{"error":"unsupported"}"#,
            status: 404
        )
        stub.stub(pathSuffix: "/hubs/continueWatching", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"plain","type":"movie","title":"Plain Hub"}
        ]}}
        """)

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).continueWatching(limit: 7)

        XCTAssertEqual(items.map(\.id), ["plain"])
        XCTAssertEqual(
            stub.sentPaths,
            ["/hubs/continueWatching/items", "/hubs/continueWatching"]
        )
        XCTAssertEqual(
            stub.sentQueryItems.compactMap {
                $0.first { $0.name == "X-Plex-Container-Size" }?.value
            },
            ["7", "7"]
        )
    }

    func testContinueWatchingUnlimitedFallsBackWhenInitialEndpointIsUnavailable() async throws {
        let stub = StubHTTPClient()
        stub.stub(
            pathSuffix: "/hubs/continueWatching/items",
            json: #"{"error":"unsupported"}"#,
            status: 404
        )
        stub.stub(pathSuffix: "/hubs/continueWatching", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
          {"ratingKey":"plain","type":"movie","title":"Plain Hub"}
        ]}}
        """)

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).continueWatching(limit: Int.max)

        XCTAssertEqual(items.map(\.id), ["plain"])
        XCTAssertEqual(
            stub.sentPaths,
            ["/hubs/continueWatching/items", "/hubs/continueWatching"]
        )
        XCTAssertEqual(
            stub.sentQueryItems.compactMap {
                $0.first { $0.name == "X-Plex-Container-Size" }?.value
            },
            ["100", "100"]
        )
    }

    func testContinueWatchingUnlimitedRejectsRepeatedPage() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/hubs/continueWatching/items", jsons: [
            """
            {"MediaContainer":{"size":2,"offset":0,"Metadata":[
              {"ratingKey":"m0","type":"movie","title":"Zero"},
              {"ratingKey":"m1","type":"movie","title":"One"}
            ]}}
            """,
            """
            {"MediaContainer":{"size":2,"offset":2,"Metadata":[
              {"ratingKey":"m0","type":"movie","title":"Zero Again"},
              {"ratingKey":"m1","type":"movie","title":"One Again"}
            ]}}
            """
        ])
        stub.stub(pathSuffix: "/hubs/continueWatching", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
          {"ratingKey":"dismissed","type":"movie","title":"Dismissed"}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/onDeck", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
          {"ratingKey":"dismissed","type":"movie","title":"Dismissed"}
        ]}}
        """)

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).continueWatching(limit: Int.max)
            XCTFail("Expected a repeated page to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
        XCTAssertEqual(stub.sentPaths.count, 2)
        XCTAssertFalse(stub.sentPaths.contains("/hubs/continueWatching"))
        XCTAssertFalse(stub.sentPaths.contains("/library/onDeck"))
    }

    func testContinueWatchingUnlimitedRejectsNonAdvancingOffset() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/hubs/continueWatching/items", jsons: [
            """
            {"MediaContainer":{"size":1,"offset":0,"Metadata":[
              {"ratingKey":"m0","type":"movie","title":"Zero"}
            ]}}
            """,
            """
            {"MediaContainer":{"size":1,"offset":0,"Metadata":[
              {"ratingKey":"m1","type":"movie","title":"One"}
            ]}}
            """
        ])
        stub.stub(pathSuffix: "/hubs/continueWatching", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
          {"ratingKey":"dismissed","type":"movie","title":"Dismissed"}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/onDeck", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
          {"ratingKey":"dismissed","type":"movie","title":"Dismissed"}
        ]}}
        """)

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).continueWatching(limit: Int.max)
            XCTFail("Expected a non-advancing offset to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
        XCTAssertFalse(stub.sentPaths.contains("/hubs/continueWatching"))
        XCTAssertFalse(stub.sentPaths.contains("/library/onDeck"))
    }

    func testContinueWatchingUnlimitedPlainHubMidstreamFailureDoesNotUseOnDeck() async throws {
        let stub = StubHTTPClient()
        stub.stub(
            pathSuffix: "/hubs/continueWatching/items",
            json: #"{"error":"unsupported"}"#,
            status: 404
        )
        stub.stubSequence(
            pathSuffix: "/hubs/continueWatching",
            responses: [
                (
                    json: """
                    {"MediaContainer":{"size":1,"offset":0,"Metadata":[
                      {"ratingKey":"kept","type":"movie","title":"Kept"}
                    ]}}
                    """,
                    status: 200
                ),
                (
                    json: #"{"error":"paging failed"}"#,
                    status: 404
                )
            ]
        )
        stub.stub(pathSuffix: "/library/onDeck", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"offset":0,"Metadata":[
          {"ratingKey":"dismissed","type":"movie","title":"Dismissed"}
        ]}}
        """)

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).continueWatching(limit: Int.max)
            XCTFail("Expected the midstream failure to propagate")
        } catch {
            XCTAssertEqual(error as? AppError, .notFound)
        }
        XCTAssertEqual(
            stub.sentPaths,
            [
                "/hubs/continueWatching/items",
                "/hubs/continueWatching",
                "/hubs/continueWatching"
            ]
        )
        XCTAssertFalse(stub.sentPaths.contains("/library/onDeck"))
    }

    func testContinueWatchingThrowsWhenEveryEndpointFails() async throws {
        let stub = StubHTTPClient()
        for path in [
            "/hubs/continueWatching/items",
            "/hubs/continueWatching",
            "/library/onDeck"
        ] {
            stub.stub(
                pathSuffix: path,
                json: #"{"error":"failed"}"#,
                status: 500
            )
        }

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).continueWatching(limit: Int.max)
            XCTFail("Expected all endpoint failures to propagate")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
        XCTAssertTrue(stub.sentPaths.contains("/hubs/continueWatching/items"))
        XCTAssertTrue(stub.sentPaths.contains("/hubs/continueWatching"))
        XCTAssertTrue(stub.sentPaths.contains("/library/onDeck"))
    }

    func testContinueWatchingCancellationDoesNotFallThroughToLegacyFeeds() async {
        let stub = StubHTTPClient()
        stub.error = .cancelled

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).continueWatching(limit: Int.max)
            XCTFail("Expected cancellation to propagate")
        } catch {
            XCTAssertEqual(error as? AppError, .cancelled)
        }
        XCTAssertEqual(stub.sentPaths, ["/hubs/continueWatching/items"])
    }

    func testConnectionLocalityUnknownUntilReachableConfirmed() async {
        // r6-plex-unreachable-local: a Plex server advertises its own LAN address
        // even to remote clients, so an unproven most-preferred candidate can be a
        // local-LOOKING URL that is actually dead. Reporting it as `.local` would
        // wrongly win best-source selection over a genuinely reachable remote twin.
        // Locality must stay `.unknown` until reachability is confirmed.
        let key = "plex.reachable.lan-srv"
        UserDefaults.standard.removeObject(forKey: key)
        let session = UserSession(
            server: MediaServer(id: "lan-srv", name: "Home",
                                baseURL: URL(string: "https://192.168.1.50:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
        let unconfirmed = PlexProvider(session: session, http: StubHTTPClient())
        XCTAssertEqual(unconfirmed.connectionLocality, .unknown,
                       "An unproven LAN-shaped candidate must not be trusted as .local")

        // A persisted last-known-good seed IS a confirmed-reachable address, so the
        // LAN classification becomes trustworthy again.
        UserDefaults.standard.set("https://192.168.1.50:32400", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let confirmed = PlexProvider(session: session, http: StubHTTPClient())
        XCTAssertEqual(confirmed.connectionLocality, .local,
                       "A persisted reachable seed makes the LAN classification trustworthy")
    }

    func testLatestRequestsIncludeGuidsForHomeDedup() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/recentlyAdded", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"r1","type":"movie","title":"Dune","Guid":[{"id":"imdb://tt1160419"}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let latest = try await provider.latest(limit: 10)
        XCTAssertEqual(latest.map(\.id), ["r1"])
        XCTAssertEqual(latest.first?.providerIDs["Imdb"], "tt1160419")

        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/recentlyAdded"))
        XCTAssertEqual(query.first(where: { $0.name == "includeGuids" })?.value, "1")
    }

    func testEpisodeMapsSeriesTitleAndNumbers() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/55", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"55","type":"episode","title":"Pilot",
           "grandparentTitle":"The Show","parentTitle":"Season 1",
           "index":3,"parentIndex":1,"duration":1500000,
           "grandparentThumb":"/show.png","art":"/art.png","summary":"First episode"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "55")
        XCTAssertEqual(item.kind, .episode)
        XCTAssertEqual(item.parentTitle, "The Show")
        XCTAssertEqual(item.seasonNumber, 1)
        XCTAssertEqual(item.episodeNumber, 3)
        XCTAssertEqual(item.overview, "First episode")
        XCTAssertEqual(item.subtitle, "S1 · E3")
        XCTAssertEqual(item.posterURL?.absoluteString, "https://plex.host:32400/photo/:/transcode?width=500&height=750&minSize=0&upscale=0&url=%2Fshow.png%3FX-Plex-Token%3DTOKEN&X-Plex-Token=TOKEN")
    }

    func testRewatchPreservesResumeWhileRecordingHistoricalWatch() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/56", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"56","type":"movie","title":"Rewatch",
           "duration":7200000,"viewOffset":1800000,"viewCount":1}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "56")

        XCTAssertFalse(item.isPlayed)
        XCTAssertTrue(item.hasBeenPlayed)
        XCTAssertEqual(item.resumePosition, 1800)
    }

    func testSeriesRollupMapsHistoricalAndCompletedState() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/57", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"57","type":"show","title":"Started Show",
           "leafCount":10,"viewedLeafCount":2}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/58", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"58","type":"show","title":"Finished Show",
           "leafCount":10,"viewedLeafCount":10}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let started = try await provider.item(id: "57")
        let finished = try await provider.item(id: "58")

        XCTAssertTrue(started.hasBeenPlayed)
        XCTAssertFalse(started.isPlayed)
        XCTAssertTrue(finished.hasBeenPlayed)
        XCTAssertTrue(finished.isPlayed)
    }

    func testItemMapsTechBadgesRatingGenresAndRatings() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/77", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"77","type":"movie","title":"Dune","year":2021,
           "contentRating":"PG-13","summary":"Spice.",
           "rating":8.3,"ratingImage":"rottentomatoes://image.rating.ripe",
           "audienceRating":9.0,"audienceRatingImage":"imdb://image.rating",
           "Genre":[{"tag":"Sci-Fi"},{"tag":"Adventure"}],
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "Part":[{"id":2,"key":"/p","container":"mkv","Stream":[
               {"streamType":1,"codec":"hevc","width":3840,"height":2160,"colorTrc":"smpte2084","scanType":"interlaced"},
               {"streamType":2,"codec":"eac3","channels":8,"audioChannelLayout":"7.1","extendedDisplayTitle":"Dolby Digital+ Atmos 7.1"}
             ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "77")
        XCTAssertEqual(item.officialRating, "PG-13")
        XCTAssertEqual(item.genres, ["Sci-Fi", "Adventure"])
        XCTAssertEqual(item.technicalBadges.map(\.label), ["4K", "HDR10", "Dolby Digital+", "Dolby Atmos"])
        XCTAssertEqual(item.mediaInfo?.video?.isInterlaced, true)
        // RT critic rendered as a percentage; IMDb audience stays 0–10 (one decimal).
        XCTAssertEqual(item.ratings.first(where: { $0.source == .rottenTomatoes })?.displayValue, "83%")
        XCTAssertEqual(item.ratings.first(where: { $0.source == .rottenTomatoes })?.verdict, .fresh)
        XCTAssertEqual(item.ratings.first(where: { $0.source == .imdb })?.displayValue, "9.0")
    }

    func testItemMapsFullRatingArrayImdbRottenTomatoesAndTMDB() async throws {
        let stub = StubHTTPClient()
        // Mirrors the Plex Movie agent's `Rating` array for "The Accountant":
        // IMDb 7.3, RT critic 5.3, RT audience 7.7, TMDB 7.1. The scalar
        // `rating`/`audienceRating` fields carry only the primary RT pair and
        // must be superseded by the richer array.
        stub.stub(pathSuffix: "/library/metadata/88", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"88","type":"movie","title":"The Accountant","year":2016,
           "rating":5.3,"ratingImage":"rottentomatoes://image.rating.rotten",
           "audienceRating":7.7,"audienceRatingImage":"rottentomatoes://image.rating.upright",
           "Rating":[
             {"image":"imdb://image.rating","value":7.3,"type":"audience"},
             {"image":"rottentomatoes://image.rating.rotten","value":5.3,"type":"critic"},
             {"image":"rottentomatoes://image.rating.upright","value":7.7,"type":"audience"},
             {"image":"themoviedb://image.rating","value":7.1,"type":"audience"}
           ],
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "Part":[{"id":2,"key":"/p","container":"mkv"}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "88")
        // All four sources surface, ordered by sortRank (RT critic, RT audience,
        // IMDb, TMDB), each with no duplicate entries.
        XCTAssertEqual(item.ratings.map(\.source), [.rottenTomatoes, .rottenTomatoesAudience, .imdb, .tmdb])
        XCTAssertEqual(item.ratings.first(where: { $0.source == .imdb })?.displayValue, "7.3")
        XCTAssertEqual(item.ratings.first(where: { $0.source == .rottenTomatoes })?.displayValue, "53%")
        XCTAssertEqual(item.ratings.first(where: { $0.source == .rottenTomatoesAudience })?.displayValue, "77%")
        XCTAssertEqual(item.ratings.first(where: { $0.source == .rottenTomatoes })?.verdict, .rotten)
        XCTAssertEqual(item.ratings.first(where: { $0.source == .rottenTomatoesAudience })?.verdict, .positive)
        // TMDB kept in its native 0–10 decimal.
        XCTAssertEqual(item.ratings.first(where: { $0.source == .tmdb })?.displayValue, "7.1")
    }

    func testItemMapsDolbyVisionFromStreamDisplayTitleWhenFlagsMissing() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/78", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"78","type":"movie","title":"DoVi Title",
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "Part":[{"id":2,"key":"/p","container":"mkv","Stream":[
               {"streamType":1,"codec":"hevc","width":3840,"height":2160,"displayTitle":"4K DoVi/HDR10 (HEVC Main 10)"},
               {"streamType":2,"codec":"eac3","channels":6,"audioChannelLayout":"5.1"}
             ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "78")
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["Dolby Vision", "HDR10"])
        XCTAssertFalse(item.technicalBadges.map(\.label).contains("SDR"))
    }

    func testItemMapsHDR10PlusFromTransferCharacteristics() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/79", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"79","type":"movie","title":"HDR10 Plus",
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "Part":[{"id":2,"key":"/p","container":"mkv","Stream":[
               {"streamType":1,"codec":"hevc","width":3840,"height":2160,"colorTrc":"smpte2094-40"},
               {"streamType":2,"codec":"eac3","channels":6,"audioChannelLayout":"5.1"}
             ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "79")
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["HDR10+"])
    }

    func testPlexDolbyVisionCompatibilityAndFalseFlagsRemainAccurate() throws {
        let cases: [(String, [String], String?)] = [
            (#""DOVIPresent":true,"DOVIProfile":8,"DOVIBLCompatID":1,"displayTitle":"4K DoVi/HDR10+""#,
             ["Dolby Vision"], "HDR10+"),
            (#""DOVIPresent":true,"DOVIProfile":8,"DOVIBLCompatID":1"#, ["Dolby Vision"], "HDR10"),
            (#""DOVIPresent":true,"DOVIProfile":8,"DOVIBLCompatID":4"#, ["Dolby Vision"], "HLG"),
            (#""DOVIPresent":true,"DOVIProfile":8,"displayTitle":"DoVi/HLG""#, ["Dolby Vision"], "HLG"),
            (#""DOVIPresent":true,"DOVIProfile":8"#, ["Dolby Vision"], nil),
            (#""DOVIPresent":true,"DOVIProfile":5,"DOVIBLCompatID":0,"colorTrc":"smpte2084""#,
             ["Dolby Vision"], nil),
            (#""DOVIPresent":false,"DOVIBLPresent":false,"DOVIProfile":0,"DOVILevel":0"#, ["SDR"], nil),
            (#""colorTrc":"smpte2094-40""#, ["HDR10+"], nil),
            (#""colorTrc":"arib-std-b67""#, ["HLG"], nil)
        ]
        for (fields, expected, detail) in cases {
            let streams = try JSONDecoder.plozz.decode([PlexStream].self, from: Data("""
            [{"streamType":1,"codec":"hevc",\(fields)},
             {"streamType":2,"codec":"eac3","channels":6,"profile":"JOC","selected":true},
             {"streamType":2,"codec":"truehd","channels":8,"profile":"Atmos","selected":false}]
            """.utf8))
            let metadata = try XCTUnwrap(PlexProvider.sourceMetadata(container: "mkv", streams: streams))
            XCTAssertEqual(metadata.technicalBadges.filter { !$0.isAudio }.map(\.label), expected, fields)
            XCTAssertEqual(metadata.technicalBadges.first?.detail, detail, fields)
            XCTAssertEqual(metadata.audioBadges.map(\.label), ["Dolby Digital+", "Dolby Atmos"])
            XCTAssertEqual(metadata.audioBadges.first?.detail, "5.1")
        }
    }

    func testPlex8KSummaryAndPerVersionFactsRetainCombinedBadges() throws {
        let media = try JSONDecoder.plozz.decode([PlexMedia].self, from: Data("""
        [{"id":1,"videoResolution":"8k","videoCodec":"hevc","videoStreamDisplayTitle":"DoVi/HDR10+",
          "audioCodec":"truehd","audioChannels":8,"audioProfile":"Atmos"},
         {"id":2,"videoResolution":"1080","videoCodec":"h264","audioCodec":"aac","audioChannels":2}]
        """.utf8))
        let versions = PlexProvider.versions(from: media)
        XCTAssertEqual(versions[0].technicalBadges.map(\.label), ["8K", "Dolby Vision", "Dolby TrueHD", "Dolby Atmos"])
        XCTAssertEqual(versions[0].technicalBadges[1].detail, "HDR10+")
        XCTAssertEqual(versions[1].technicalBadges.map(\.label), ["1080p"])
    }

    func testItemMapsDolbyVisionFromMediaLevelDisplayTitleWithoutStreams() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/80", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"80","type":"movie","title":"DoVi Media Level",
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "videoResolution":"4k","width":3840,"height":2160,"audioChannels":6,
             "videoStreamDisplayTitle":"4K Dolby Vision/HDR10 (HEVC Main 10)",
             "Part":[{"id":2,"key":"/p","container":"mkv"}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "80")
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["Dolby Vision", "HDR10"])
    }

    func testHeroBadgesPickBestMediaOverFirstLowerQualityVersion() async throws {
        // Mirrors a real title that carries a 1080p SDR companion listed FIRST and
        // the 4K Dolby Vision Atmos original second (ultrawide 3840×1600). Badging
        // Plex's `.first` would advertise "1080p · SDR" while playback selects the
        // 4K DoVi version — so the hero must badge the best Media, not the first.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/91", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"91","type":"movie","title":"Dual Version",
           "Media":[
             {"id":10,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3","videoResolution":"1080",
               "Part":[{"id":11,"key":"/p","container":"mkv","Stream":[
                 {"streamType":1,"codec":"hevc","width":1920,"height":1080},
                 {"streamType":2,"codec":"eac3","channels":6,"audioChannelLayout":"5.1","displayTitle":"Dolby Digital Plus 5.1"}
               ]}]},
             {"id":20,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3","videoResolution":"4k",
               "Part":[{"id":21,"key":"/p","container":"mkv","Stream":[
                 {"streamType":1,"codec":"hevc","width":3840,"height":1600,"DOVIPresent":true,"DOVIProfile":8},
                 {"streamType":2,"codec":"eac3","channels":6,"audioChannelLayout":"5.1","extendedDisplayTitle":"Dolby Digital Plus + Dolby Atmos 5.1"}
               ]}]}
           ]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "91")
        let labels = item.technicalBadges.map(\.label)
        XCTAssertEqual(item.mediaInfo?.resolutionBadge?.label, "4K")
        XCTAssertTrue(item.mediaInfo?.dynamicRangeBadges.map(\.label).contains("Dolby Vision") ?? false)
        XCTAssertFalse(labels.contains("1080p"))
        XCTAssertFalse(labels.contains("SDR"))
    }

    func testItemDecodesRealPlexDolbyVisionStreamWithIntegerAndStringFlags() async throws {
        // Mirrors a REAL Plex JSON video stream for a single 4K Dolby Vision file:
        // Plex serialises the boolean-ish flags as integers (`"DOVIPresent": 1`,
        // `"selected": 1`) and the DoVi profile/level can arrive as strings. A
        // synthesised `Bool?`/`Int?` decode throws on these, discarding the whole
        // stream so the hero fell back to "1080p · SDR". With lenient scalar
        // decoding the stream survives and badges 4K · Dolby Vision · HDR10 · Atmos.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/92", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"92","type":"movie","title":"Turbulence",
           "Media":[{"id":60392,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "videoResolution":"4k","width":3840,"height":2160,"audioChannels":6,
             "Part":[{"id":2,"key":"/p","container":"mkv","Stream":[
               {"id":242139,"streamType":1,"default":1,"selected":1,"codec":"hevc",
                "width":3840,"height":2160,"colorTrc":"smpte2084","bitDepth":10,
                "DOVIPresent":1,"DOVIBLPresent":1,"DOVIProfile":"8","DOVILevel":"6",
                "displayTitle":"4K DoVi/HDR10","extendedDisplayTitle":"4K DoVi/HDR10 (HEVC Main 10)"},
               {"id":2,"streamType":2,"selected":1,"codec":"eac3","channels":6,
                "audioChannelLayout":"5.1","extendedDisplayTitle":"Dolby Digital Plus + Dolby Atmos 5.1 (English)"}
             ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "92")
        let labels = item.technicalBadges.map(\.label)
        XCTAssertEqual(item.mediaInfo?.resolutionBadge?.label, "4K")
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["Dolby Vision", "HDR10"])
        XCTAssertTrue(labels.contains("Dolby Atmos"))
        XCTAssertFalse(labels.contains("1080p"))
        XCTAssertFalse(labels.contains("SDR"))
    }

    func testDolbyVisionProfile5ShowsNoHDR10Badge() async throws {
        // DoVi Profile 5 is single-layer with NO HDR10 base (DOVIBLCompatID=0). It
        // is PQ-encoded and has a base layer present, but neither implies an HDR10
        // fallback — the compat ID is the authoritative signal. Regression for the
        // bug where every P5 file showed a bogus "HDR10" badge alongside DoVi.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/7043", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"7043","type":"movie","title":"The Batman",
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "videoResolution":"4k","width":3840,"height":2160,"audioChannels":8,
             "Part":[{"id":2,"key":"/p","container":"mkv","Stream":[
               {"id":10,"streamType":1,"default":1,"selected":1,"codec":"hevc",
                "width":3840,"height":2160,"colorTrc":"smpte2084","bitDepth":10,
                "DOVIPresent":1,"DOVIBLPresent":1,"DOVIBLCompatID":0,"DOVIProfile":5,
                "DOVIRPUPresent":1,"DOVILevel":6},
               {"id":11,"streamType":2,"selected":1,"codec":"eac3","channels":8,"audioChannelLayout":"7.1"}
             ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let item = try await provider.item(id: "7043")
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["Dolby Vision"])
        XCTAssertFalse(item.technicalBadges.map(\.label).contains("HDR10"))
    }

    func testEpisodeAtmosDetectedFromMediaLevelAudioProfile() async throws {
        // Real-world Plex Fallout-episode shape: Atmos is signalled ONLY at the
        // Media level (`audioProfile="dolby digital plus + dolby atmos"`). The
        // per-stream audio profile/displayTitle are absent, so the previous
        // mapping dropped Atmos and badged "Dolby Digital+ 5.1". Threading the
        // Media-level audioProfile into the stream mapping must restore the
        // Dolby Atmos badge, and DoVi/HDR10 should still come from the video
        // stream's DOVI flags + smpte2084 transfer.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/93", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"93","type":"episode","title":"The End","index":1,"parentIndex":1,
           "Media":[{"id":60393,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "videoResolution":"4k","audioChannels":6,
             "audioProfile":"dolby digital plus + dolby atmos","videoProfile":"main 10",
             "Part":[{"id":2,"key":"/p","container":"mkv","Stream":[
               {"id":1,"streamType":1,"codec":"hevc","width":3840,"height":2160,
                "DOVIBLCompatID":1,"DOVIBLPresent":1,"DOVILevel":6,"DOVIPresent":1,
                "DOVIProfile":8,"DOVIRPUPresent":1,"bitDepth":10,
                "colorPrimaries":"bt2020","colorSpace":"bt2020nc","colorTrc":"smpte2084",
                "profile":"main 10","displayTitle":"4K DoVi/HDR10",
                "extendedDisplayTitle":"4K DoVi/HDR10 (HEVC Main 10)"},
               {"id":2,"streamType":2,"codec":"eac3","channels":6,"audioChannelLayout":"5.1"}
             ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "93")
        let labels = item.technicalBadges.map(\.label)
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["Dolby Vision", "HDR10"])
        XCTAssertTrue(labels.contains("Dolby Atmos"),
                      "Atmos must be picked up from Media-level audioProfile, got \(labels)")
        XCTAssertTrue(labels.contains("Dolby Digital+"),
                      "The codec and spatial capability describe the same stream, got \(labels)")
        XCTAssertNil(item.technicalBadges.first(where: { $0.label == "Dolby Digital+" })?.detail,
                     "The hero row hides the channel layout.")
        XCTAssertEqual(item.mediaInfo?.audioBadges.first(where: { $0.label == "Dolby Digital+" })?.detail, "5.1",
                       "The Media-level layout is still mapped for the source lists.")
        XCTAssertEqual(labels, ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"])
        XCTAssertEqual(item.technicalBadges[1].detail, "HDR10")
    }

    func testMediaLevelFallbackDetectsAtmosFromAudioProfile() async throws {
        // When the per-stream array is omitted (list/children endpoints), Atmos
        // must still be recovered from the Media-level audioProfile and DoVi/HDR
        // from videoStreamDisplayTitle so episode rails badge correctly.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/94", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"94","type":"episode","title":"Ep","index":1,"parentIndex":1,
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "videoResolution":"4k","width":3840,"height":2160,"audioChannels":6,
             "audioProfile":"dolby digital plus + dolby atmos",
             "videoStreamDisplayTitle":"4K Dolby Vision/HDR10 (HEVC Main 10)",
             "Part":[{"id":2,"key":"/p","container":"mkv"}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "94")
        let labels = item.technicalBadges.map(\.label)
        XCTAssertEqual(item.mediaInfo?.dynamicRangeBadges.map(\.label), ["Dolby Vision", "HDR10"])
        XCTAssertTrue(labels.contains("Dolby Atmos"))
        XCTAssertEqual(labels, ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"])
        XCTAssertEqual(item.technicalBadges[1].detail, "HDR10")
    }

    func testItemFallsBackToMediaLevelFactsWithoutStreams() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/88", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"88","type":"episode","title":"Ep","index":1,"parentIndex":1,
           "Media":[{"id":1,"container":"mkv","videoCodec":"h264","audioCodec":"eac3",
             "videoResolution":"4k","width":3840,"height":2160,"audioChannels":6,
             "Part":[{"id":2,"key":"/p","container":"mkv"}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "88")
        // No Stream array: resolution + codec + surround come from Media-level
        // facts. We deliberately do NOT assert SDR from the coarse fallback
        // because Plex's trimmed children responses often strip HDR display-
        // title hints — a wrong "SDR" pill on a real DoVi episode is worse
        // than no range pill at all. The 5.1 layout rides Dolby Digital+ as its
        // detail on the source badges; the hero row leaves it out.
        XCTAssertEqual(item.technicalBadges.map(\.label), ["4K", "Dolby Digital+"])
        XCTAssertNil(item.technicalBadges.first(where: { $0.label == "Dolby Digital+" })?.detail)
        XCTAssertEqual(item.mediaInfo?.audioBadges.first(where: { $0.label == "Dolby Digital+" })?.detail, "5.1")
        XCTAssertFalse(item.technicalBadges.map(\.label).contains("SDR"))
    }

    func testMediaLevelFallbackOmitsSDRWhenHDRSignalAbsent() async throws {
        // The user-reported Fallout-on-Plex shape from a listing endpoint that
        // omits BOTH the per-Stream array AND `videoStreamDisplayTitle` — Plex
        // only emits the coarse `videoProfile="main 10"` plus the Media-level
        // `audioProfile`. We can't prove HDR from "main 10" alone, but we also
        // must not lie and say SDR; Atmos must still come through. Result:
        // Resolution and audio with no range badge at all.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/95", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"95","type":"episode","title":"Ep","index":1,"parentIndex":1,
           "Media":[{"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "videoResolution":"4k","width":3840,"height":2160,"audioChannels":6,
             "videoProfile":"main 10",
             "audioProfile":"dolby digital plus + dolby atmos",
             "Part":[{"id":2,"key":"/p","container":"mkv"}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "95")
        let labels = item.technicalBadges.map(\.label)
        XCTAssertTrue(labels.contains("Dolby Atmos"),
                      "Atmos must come through media-level audioProfile, got \(labels)")
        XCTAssertFalse(labels.contains("SDR"),
                       "Coarse fallback must not assert SDR with no HDR evidence, got \(labels)")
        XCTAssertEqual(labels, ["4K", "Dolby Digital+", "Dolby Atmos"])
    }

    func testItemsPagePassesContainerParamsAndType() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"size":2,"totalSize":250,"offset":60,"Metadata":[
          {"ratingKey":"m1","type":"movie","title":"Alien"},
          {"ratingKey":"m2","type":"movie","title":"Aliens"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let page = try await provider.items(in: "1", kind: .movie, page: PageRequest(startIndex: 60, limit: 60))
        XCTAssertEqual(page.items.map(\.title), ["Alien", "Aliens"])
        XCTAssertEqual(page.items.first?.kind, .movie)
        XCTAssertEqual(page.startIndex, 60)
        XCTAssertEqual(page.totalCount, 250)
        XCTAssertTrue(page.hasMore)

        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/sections/1/all"))
        XCTAssertEqual(query.first(where: { $0.name == "X-Plex-Container-Start" })?.value, "60")
        XCTAssertEqual(query.first(where: { $0.name == "X-Plex-Container-Size" })?.value, "60")
        XCTAssertEqual(query.first(where: { $0.name == "type" })?.value, "1")
        XCTAssertEqual(query.first(where: { $0.name == "includeGuids" })?.value, "1")
        // List endpoints must inline streams so movie rail cards can badge
        // DoVi/HDR/Atmos from real stream facts; the bare media-level fallback
        // can't recover HDR signal on its own. `includeElements=Stream` is the
        // verified-correct flag (`includeStreams=1` is a Plex no-op).
        XCTAssertEqual(query.first(where: { $0.name == "includeElements" })?.value, "Stream")
    }

    func testSeriesLibraryUsesShowType() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/2/all", json: #"{"MediaContainer":{"size":0,"totalSize":0,"Metadata":[]}}"#)
        let provider = PlexProvider(session: makeSession(), http: stub)

        _ = try await provider.items(in: "2", kind: .series, page: PageRequest())
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/sections/2/all"))
        XCTAssertEqual(query.first(where: { $0.name == "type" })?.value, "2")
        XCTAssertEqual(query.first(where: { $0.name == "includeGuids" })?.value, "1")
    }

    func testMusicSearchEnforcesSectionProvenanceAndAudioPlaylistType() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[
          {"type":"artist","Directory":[
            {"type":"artist","ratingKey":"artist","title":"A & B","librarySectionID":2,"thumb":"/library/metadata/1/thumb/42"}
          ]},
          {"type":"album","Metadata":[
            {"type":"album","ratingKey":"hidden","librarySectionID":3},
            {"type":"album","ratingKey":"unknown"},
            {"type":"album","ratingKey":"album","librarySectionID":2,"parentRatingKey":"artist"}
          ]},
          {"type":"track","Metadata":[
            {"type":"track","ratingKey":"song","librarySectionID":2,"parentRatingKey":"album","duration":63000},
            {"type":"track","ratingKey":"overflow","librarySectionID":2}
          ]},
          {"type":"playlist","Metadata":[
            {"type":"playlist","ratingKey":"movie-list","playlistType":"video"},
            {"type":"playlist","ratingKey":"unknown-list"},
            {"type":"playlist","ratingKey":"list","playlistType":"audio","leafCount":4}
          ]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let page = try await provider.searchMusic(query: " A & B ", limit: 1, libraryIDs: ["2"])
        XCTAssertEqual(page.artists.map(\.id), ["artist"])
        XCTAssertEqual(page.albums.map(\.id), ["album"])
        XCTAssertEqual(page.albums.first?.artistID, "artist")
        XCTAssertEqual(page.tracks.map(\.id), ["song"])
        XCTAssertEqual(page.tracks.first?.albumID, "album")
        XCTAssertEqual(page.playlists.map(\.id), ["list"])
        XCTAssertEqual(page.totalCount, 4)
        let art = try XCTUnwrap(page.artists.first?.artworkURL)
        XCTAssertFalse(SyncURLSanitizer.containsCredential(art))
        XCTAssertNotNil(provider.reauthenticatedImageURL(art, maxWidth: nil))
        XCTAssertEqual(stub.sentPaths, ["/hubs/search"])
        XCTAssertEqual(stub.sentHeaders.first?["X-Plex-Token"], makeSession().accessToken)
        let query = try XCTUnwrap(stub.sentQueryItems.first)
        XCTAssertTrue(query.contains(.init(name: "query", value: "A & B")))
        XCTAssertTrue(query.contains(.init(name: "limit", value: "1")))
    }

    func testMusicSearchRecoversOnlyVisibleExactTitlesAfterPunctuationFailure() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/hubs/search", responses: [("", 500), ("", 500), ("""
        {"MediaContainer":{"Hub":[{"type":"track","Metadata":[
          {"type":"track","ratingKey":"hit","title":"Blue (Sky)","librarySectionID":2},
          {"type":"track","ratingKey":"other","title":"Blue Sky Tonight","librarySectionID":2},
          {"type":"track","ratingKey":"hidden","title":"Blue (Sky)","librarySectionID":3}
        ]}]}}
        """, 200)])
        stub.stub(pathSuffix: "/search", json: #"{"MediaContainer":{"Metadata":[]}}"#)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let page = try await provider.searchMusic(query: "Blue (Sky)", limit: 5, libraryIDs: ["2"])
        XCTAssertEqual(page.tracks.map(\.id), ["hit"])
        XCTAssertEqual(stub.sentPaths, ["/hubs/search", "/hubs/search", "/search", "/hubs/search"])
        XCTAssertEqual(stub.sentQueryItems.last?.first { $0.name == "query" }?.value, "Blue Sky")
    }

    func testMusicSearchUsesLegacyPageOnlyWhenHubsAreUnavailable() async throws {
        let stub = StubHTTPClient()
        let provider = PlexProvider(session: makeSession(), http: stub)
        let disabled = try await provider.searchMusic(query: "song", limit: 1, libraryIDs: [])
        XCTAssertEqual(disabled, MusicPage())
        XCTAssertTrue(stub.sentPaths.isEmpty)
        stub.stubSequence(pathSuffix: "/hubs/search", responses: [("", 404), ("", 403)])
        stub.stub(pathSuffix: "/search", json: """
        {"MediaContainer":{"Metadata":[{"type":"movie","ratingKey":"movie"},{"type":"track","ratingKey":"song"}]}}
        """)
        let page = try await provider.searchMusic(query: "song", limit: 1, libraryIDs: nil)
        XCTAssertEqual(page.tracks.map(\.id), ["song"])
        XCTAssertEqual(page.totalCount, 1)
        do {
            _ = try await provider.searchMusic(query: "song", limit: 1, libraryIDs: nil)
            XCTFail("A denied search must not retry on the legacy endpoint")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        XCTAssertEqual(stub.sentPaths, ["/hubs/search", "/search", "/hubs/search"])
    }

    func testSearchIncludesGuidsAndMapsProviderIDs() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/search", json: """
        {"MediaContainer":{"size":2,"Metadata":[
          {"ratingKey":"m1","type":"movie","title":"Dune","Guid":[{"id":"imdb://tt1160419"}]},
          {"ratingKey":"s1","type":"show","title":"Dune: Prophecy","Guid":[{"id":"tmdb://225634"}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let results = try await provider.search(query: " dune ", limit: 25)

        XCTAssertEqual(results.map(\.id), ["m1", "s1"])
        XCTAssertEqual(results.map(\.kind), [.movie, .series])
        XCTAssertEqual(results[0].providerIDs["Imdb"], "tt1160419")
        XCTAssertEqual(results[1].providerIDs["Tmdb"], "225634")

        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/search"))
        XCTAssertEqual(query.first(where: { $0.name == "query" })?.value, "dune")
        XCTAssertEqual(query.first(where: { $0.name == "includeGuids" })?.value, "1")
    }

    func testSearchMapsOriginalTitle() async throws {
        // Plex stores the foreign film under its English title with the original
        // recorded in `originalTitle`; the mapping must surface it for cross-server
        // discovery queries.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/search", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"m1","type":"movie","title":"Office Turbulence","originalTitle":"Turbulencia en la oficina","Guid":[{"id":"tmdb://55555"}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let results = try await provider.search(query: "office turbulence", limit: 25)

        XCTAssertEqual(results.first?.title, "Office Turbulence")
        XCTAssertEqual(results.first?.originalTitle, "Turbulencia en la oficina",
                       "Plex originalTitle must map to MediaItem.originalTitle")
    }

    func testSearchAdmitsAuthorizedShowDespiteCrowdedMovieAndEpisodeHubs() async throws {
        let stub = StubHTTPClient()
        func crowded(_ type: String) -> String {
            (0..<20).map {
                #"{"ratingKey":"\#(type)-\#($0)","type":"\#(type)","title":"About Time \#($0)","librarySectionID":1}"#
            }.joined(separator: ",")
        }
        let movies = crowded("movie"), episodes = crowded("episode")
        let shows = (0..<17).map {
            #"{"ratingKey":"show-\#($0)","type":"show","title":"A Time Story \#($0)","librarySectionID":2}"#
        }.joined(separator: ",")
        stub.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[
          {"type":"actor","Metadata":[{"ratingKey":"actor","type":"actor","title":"Time"}]},
          {"type":"episode","Metadata":[\(episodes)]},
          {"type":"movie","Metadata":[\(movies)]},
          {"type":"show","Directory":[
            \(shows),
            {"ratingKey":"hidden","type":"show","title":"Time","librarySectionID":9},
            {"ratingKey":"unknown","type":"show","title":"Time"},
            {"ratingKey":"show","type":"show","title":"Time","year":2021,"librarySectionID":2}
          ]}
        ]}}
        """)
        stub.stub(pathSuffix: "/search", json: #"{"MediaContainer":{"Metadata":[\#(episodes),\#(movies)]}}"#)
        stub.stub(pathSuffix: "/library/all", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"reserved","type":"movie","title":"Time","librarySectionID":1},
          {"ratingKey":"hidden-movie","type":"movie","title":"Time","librarySectionID":9},
          {"ratingKey":"unknown-movie","type":"movie","title":"Time"},
          {"ratingKey":"wrong-type","type":"show","title":"Time","librarySectionID":2},
          {"ratingKey":"wrong-title","type":"movie","title":"Time Off","librarySectionID":1}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let hits = try await provider.search(query: " Time ", limit: 40, excludingLibraries: ["9"])
        XCTAssertEqual(hits.count, 40)
        XCTAssertEqual(Set(hits.prefix(2).map(\.id)), ["show", "reserved"])
        XCTAssertFalse(hits.contains { ["hidden", "unknown", "hidden-movie", "unknown-movie", "wrong-type", "wrong-title"].contains($0.id) })
        XCTAssertTrue(hits.contains { $0.kind == .episode })
        XCTAssertEqual(stub.sentPaths, ["/hubs/search", "/library/all"])
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/hubs/search"))
        XCTAssertEqual(query.first { $0.name == "query" }?.value, "Time")
        XCTAssertLessThan(try XCTUnwrap(query.first { $0.name == "limit" }?.value.flatMap(Int.init)), 40)
        let reserveQuery = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/all"))
        XCTAssertEqual(reserveQuery.first { $0.name == "type" }?.value, "1")
        XCTAssertEqual(reserveQuery.first { $0.name == "title" }?.value, "Time")
    }

    func testSparseSearchRecoversFranchiseMoviesBeforeTheSeriesAndEpisodes() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[
          {"type":"show","Metadata":[{"ratingKey":"series","type":"show","title":"Dune : Prophecy","librarySectionID":2}]},
          {"type":"episode","Metadata":[{"ratingKey":"episode","type":"episode","title":"La main","librarySectionID":2}]},
          {"type":"movie","Metadata":[{"ratingKey":"other","type":"movie","title":"Avatar","librarySectionID":1}]}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/all", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"series","type":"show","title":"Dune : Prophecy","librarySectionID":2},
          {"ratingKey":"sequel","type":"movie","title":"Dune : Deuxième partie","librarySectionID":1},
          {"ratingKey":"film","type":"movie","title":"Dune","librarySectionID":1},
          {"ratingKey":"hidden","type":"movie","title":"Dune","librarySectionID":9},
          {"ratingKey":"unknown","type":"movie","title":"Dune"},
          {"ratingKey":"substring","type":"movie","title":"Dunedin","librarySectionID":1},
          {"ratingKey":"wrong","type":"episode","title":"Dune","librarySectionID":2}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let page = try await provider.searchIncludingCredits(query: "dune", limit: 40, excludingLibraries: ["9"])
        XCTAssertEqual(page.items.prefix(3).map(\.id), ["film", "sequel", "series"])
        XCTAssertEqual(Set(page.items.map(\.id)), ["film", "sequel", "series", "episode", "other"])
        XCTAssertEqual(stub.sentPaths, ["/hubs/search", "/library/all"])
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/all"))
        XCTAssertEqual(query.first { $0.name == "type" }?.value, "1,2")
        XCTAssertEqual(query.first { $0.name == "title" }?.value, "dune")
    }

    func testSearchUsesLibraryTitleOrderWithoutReplacingRicherHubRecords() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[
          {"type":"show","Metadata":[{"ratingKey":"3","type":"show","title":"Dune: Prophecy"}]},
          {"type":"movie","Metadata":[
            {"ratingKey":"2","type":"movie","title":"Dune: Part Two"},
            {"ratingKey":"1","type":"movie","title":"Dune: Part One","Guid":[{"id":"imdb://tt1160419"}]}
          ]}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/all", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"1","type":"movie","title":"Dune: Part One"},
          {"ratingKey":"2","type":"movie","title":"Dune: Part Two"},
          {"ratingKey":"3","type":"show","title":"Dune: Prophecy"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let hits = try await provider.search(query: "dune", limit: 3)
        XCTAssertEqual(hits.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(hits.first?.providerIDs["Imdb"], "tt1160419")
    }

    func testPersonHubUsesRoleSpecificCreditsAndRejectsHiddenAndUnattributedTitles() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/hubs/search", json: """
        {"MediaContainer":{"Hub":[
          {"type":"director","Directory":[{"type":"tag","id":42,"tag":"Alex Rivera","thumb":"/photo","tagKey":"global-person"}]},
          {"type":"movie","Metadata":[{"type":"movie","ratingKey":"1","title":"Alex Rivera","librarySectionID":1}]}
        ]}}
        """)
        stub.stub(pathSuffix: "/library/all", json: """
        {"MediaContainer":{"Metadata":[
          {"type":"movie","ratingKey":"2","title":"Sleep Dealer","librarySectionID":1,"Director":[{"tag":"Alex Rivera"}]},
          {"type":"movie","ratingKey":"3","title":"Hidden","librarySectionID":9},
          {"type":"movie","ratingKey":"4","title":"Unattributed"}]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let items = try await provider.searchIncludingCredits(query: "Alex Rivera", limit: 10, excludingLibraries: ["9"])
        XCTAssertEqual(items.items.map(\.id), ["2", "1"])
        XCTAssertEqual(items.people.map(\.id), ["director:42"], "A name-only title credit must not duplicate the routable hub person")
        XCTAssertEqual(items.people.first?.externalID, "global-person")
        XCTAssertEqual(stub.queryItems(forPathSuffix: "/library/all")?.first { $0.name == "includeGuids" }?.value, "1")
        XCTAssertEqual(stub.queryItems(forPathSuffix: "/library/all")?.first { $0.name == "director" }?.value, "42")
    }

    func testSearchFallsBackToScopedFlatResultsOnOldPMSButNotOnDeniedAccess() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/hubs/search", responses: [("", 404), ("", 403)])
        stub.stub(pathSuffix: "/search", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"disabled","type":"movie","title":"Time","librarySectionID":3},
          {"ratingKey":"unknown","type":"show","title":"Time"},
          {"ratingKey":"enabled","type":"episode","title":"Time","librarySectionID":1}
        ]}}
        """)
        // A missing movie reserve must not cancel the independently eligible TV lookup.
        stub.stubSequence(pathSuffix: "/library/all", responses: [
            ("", 404),
            (#"{"MediaContainer":{"Metadata":[{"ratingKey":"old-show","type":"show","title":"Time","librarySectionID":2}]}}"#, 200)
        ])
        let provider = PlexProvider(session: makeSession(), http: stub)
        let hits = try await provider.search(query: "time", limit: 2, excludingLibraries: ["3"])
        XCTAssertEqual(Set(hits.map(\.id)), ["enabled", "old-show"])
        do {
            _ = try await provider.search(query: "time", limit: 2, excludingLibraries: ["3"])
            XCTFail("Denied access is not an unsupported search capability")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        XCTAssertEqual(stub.sentPaths, ["/hubs/search", "/search", "/library/all", "/library/all", "/hubs/search"])
    }

    func testSearchDoesNotMaskNativeFailureAfterIncompatibleHubResponse() async throws {
        for (body, status, expected) in [("malformed", 200, AppError.decoding), ("", 500, .invalidResponse)] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/hubs/search", json: #"{"MediaContainer":{"Hub":"unsupported"}}"#)
            stub.stub(pathSuffix: "/search", json: body, status: status)
            let provider = PlexProvider(session: makeSession(), http: stub)
            do {
                _ = try await provider.search(query: "Time", limit: 40)
                XCTFail("An unavailable primary feed must not become an empty successful result")
            } catch { XCTAssertEqual(error as? AppError, expected) }
            XCTAssertTrue(stub.sentPaths.contains("/search"))
            XCTAssertFalse(stub.sentPaths.contains("/library/all"))
        }
    }

    func testTrackerSeriesRosterUsesPagedShowLeavesNotSectionHistory() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/9/allLeaves", json: """
        {"MediaContainer":{"size":1,"totalSize":301,"offset":300,"Metadata":[
          {"ratingKey":"305","type":"episode","title":"A","index":5,"parentIndex":3,"grandparentRatingKey":"9"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let page = try await provider.trackerEpisodes(seriesID: "9", page: .init(startIndex: 300, limit: 50))
        XCTAssertEqual(page.items.first?.seriesID, "9")
        XCTAssertEqual(page.startIndex, 300)
        XCTAssertEqual(page.totalCount, 301)
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/metadata/9/allLeaves"))
        XCTAssertEqual(query.first { $0.name == "X-Plex-Container-Start" }?.value, "300")
        XCTAssertEqual(query.first { $0.name == "X-Plex-Container-Size" }?.value, "50")
        XCTAssertEqual(query.first { $0.name == "includeGuids" }?.value, "1")
    }

    func testChildrenMapSeasons() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/9/children", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"s1","type":"season","title":"Season 1","index":1}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let children = try await provider.children(of: "9")
        XCTAssertEqual(children.count, 1)
        XCTAssertEqual(children[0].kind, .season)
        XCTAssertEqual(children[0].id, "s1")
        // A season item must carry its own ordinal so cross-server season matching
        // (by NUMBER) works instead of collapsing to the first season.
        XCTAssertEqual(children[0].seasonNumber, 1)
        // The /children endpoint must ask Plex to inline the per-Stream array;
        // without `includeElements=Stream` Plex returns zero <Stream> elements
        // and DoVi/HDR badges silently disappear from season/episode rails.
        // (`includeStreams=1` is the common-but-wrong incantation — verified
        // no-op against a live PMS.)
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/library/metadata/9/children"))
        XCTAssertEqual(query.first(where: { $0.name == "includeElements" })?.value, "Stream")
        // /children must also inline the external Guid array so episodes/seasons
        // walked for cross-server twin resolution carry imdb/tmdb/tvdb ids.
        XCTAssertEqual(query.first(where: { $0.name == "includeGuids" })?.value, "1")
    }

    func testChildrenStreamsYieldFullDoViBadges() async throws {
        // Regression: the Fallout-on-Plex episode badge bug. Even when an
        // episode is fetched via /library/metadata/{key}/children, Plex returns
        // the per-Stream array (because we send `includeStreams=1`) so DoVi +
        // HDR10 + Atmos must all render — not just "4K · Dolby Atmos".
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/s1/children", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"e1","type":"episode","title":"The End","index":1,"parentIndex":1,
           "Media":[{"id":60393,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
             "videoResolution":"4k","audioChannels":6,
             "audioProfile":"dolby digital plus + dolby atmos","videoProfile":"main 10",
             "Part":[{"id":2,"key":"/p","container":"mkv","Stream":[
               {"id":1,"streamType":1,"codec":"hevc","width":3840,"height":2160,
                "DOVIBLCompatID":1,"DOVIBLPresent":1,"DOVILevel":6,"DOVIPresent":1,
                "DOVIProfile":8,"DOVIRPUPresent":1,"bitDepth":10,
                "colorPrimaries":"bt2020","colorSpace":"bt2020nc","colorTrc":"smpte2084",
                "profile":"main 10","displayTitle":"4K DoVi/HDR10",
                "extendedDisplayTitle":"4K DoVi/HDR10 (HEVC Main 10)"},
               {"id":2,"streamType":2,"codec":"eac3","channels":6,"audioChannelLayout":"5.1"}
             ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let children = try await provider.children(of: "s1")
        XCTAssertEqual(children.count, 1)
        let labels = children[0].technicalBadges.map(\.label)
        XCTAssertEqual(labels, ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"],
                       "DoVi/HDR10/Atmos must all survive the /children path; got \(labels)")
    }

    func testPlaybackInfoTranscodesUnsupportedContainer() async throws {
        // An MKV part cannot be demuxed by AVFoundation, so the provider must
        // resolve a server-side HLS transcode URL rather than the raw file —
        // this is the fix for "Plex doesn't play while Jellyfin does".
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/77", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"77","type":"movie","title":"Movie","duration":3600000,"viewOffset":600000,
           "Media":[{"id":1,"container":"mkv","videoCodec":"h264","audioCodec":"ac3","Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
             {"id":10,"streamType":1,"index":0,"codec":"h264"},
             {"id":11,"streamType":2,"index":1,"codec":"ac3","language":"English","languageTag":"en","displayTitle":"English (AC3)","selected":true},
             {"id":12,"streamType":3,"index":2,"codec":"srt","language":"English",
              "displayTitle":"English (SRT)","forced":false,
              "key":"/library/streams/12/subtitle.srt"}
           ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(for: "77")
        XCTAssertNotEqual(request.playSessionID, "77")
        XCTAssertEqual(request.startPosition, 600)
        XCTAssertEqual(request.audioTracks.count, 1)
        XCTAssertEqual(request.subtitleTracks.count, 1)
        guard case .some(.authenticatedHTTP(let subtitleLocator)) =
            request.subtitleTracks.first?.deliverySource else {
            return XCTFail("expected authenticated subtitle source")
        }
        XCTAssertEqual(subtitleLocator.purpose, .subtitle)
        XCTAssertEqual(
            subtitleLocator.resource.path,
            "library/streams/12/subtitle.srt"
        )
        XCTAssertEqual(
            subtitleLocator.resource.pathBase,
            .configuredBaseURL
        )
        XCTAssertFalse(String(describing: subtitleLocator).contains("TOKEN"))
        XCTAssertEqual(request.audioTracks.first?.language, "en")
        XCTAssertTrue(request.audioTracks.first?.isDefault == true)
        XCTAssertTrue(request.isTranscoding)

        guard case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("expected authenticated HTTP locator")
        }
        XCTAssertEqual(locator.provider, .plex)
        XCTAssertEqual(locator.resource.pathBase, .configuredBaseURL)
        XCTAssertEqual(
            locator.resource.path,
            "video/:/transcode/universal/start.m3u8"
        )
        XCTAssertEqual(locator.deliveryMode, .serverTranscode)
        XCTAssertTrue(locator.playSessionID?.hasPrefix("plozz-d1-77-") == true)
        XCTAssertEqual(request.playSessionID, locator.playSessionID)
        XCTAssertEqual(
            locator.resource.queryItems.first { $0.name == "protocol" }?.value,
            "hls"
        )
        XCTAssertEqual(
            locator.resource.queryItems.first { $0.name == "path" }?.value,
            "/library/metadata/77"
        )
        XCTAssertFalse(
            locator.resource.queryItems.contains {
                $0.name.localizedCaseInsensitiveContains("token")
            }
        )
        guard case .some(.authenticatedHTTP(let downloadableOriginal)) =
            request.originalFileSource else {
            return XCTFail("expected a downloadable Plex original")
        }
        XCTAssertEqual(downloadableOriginal.deliveryMode, .directFile)
        XCTAssertEqual(downloadableOriginal.purpose, .originalFile)
        XCTAssertEqual(
            downloadableOriginal.resource.path,
            "library/parts/2/16000/file.mkv"
        )
        XCTAssertEqual(
            downloadableOriginal.resource.queryItems.first {
                $0.name == "download"
            }?.value,
            "1"
        )
        XCTAssertEqual(
            request.downloadableOriginalSource,
            request.originalFileSource
        )
        let localRemux = try XCTUnwrap(request.localRemuxSource)
        guard case .authenticatedHTTP(let original) = localRemux.originalSource,
              case .authenticatedHTTP(let reference) = localRemux.referencePlaybackSource else {
            return XCTFail("expected typed local remux sources")
        }
        XCTAssertEqual(original.resource.pathBase, .configuredBaseURL)
        XCTAssertEqual(original.resource.path, "library/parts/2/16000/file.mkv")
        XCTAssertEqual(original.purpose, .mediaStream)
        XCTAssertNil(original.resource.queryItems.first { $0.name == "download" })
        XCTAssertEqual(request.scrubStillSource, localRemux.originalSource)
        XCTAssertNotEqual(request.scrubStillSource, request.originalFileSource)
        XCTAssertTrue(localRemux.byteRangeSupported)
        XCTAssertEqual(
            reference.resource.path,
            "video/:/transcode/universal/start.m3u8"
        )
        XCTAssertEqual(
            reference.resource.queryItems.first { $0.name == "directStream" }?.value,
            "1"
        )
    }

    func testOfflineTranscodeURLUsesProgressiveMP4AndPreservesBasePath() throws {
        let hlsURL = try XCTUnwrap(
            URL(
                string:
                    "https://example.test/plex/video/:/transcode/universal/start.m3u8?protocol=hls&session=s1&X-Plex-Token=secret"
            )
        )
        let url = try XCTUnwrap(
            PlexOfflineTranscodeURLBuilder.makeURL(
                from: hlsURL,
                maximumVideoBitrateBps: 4_000_000,
                maximumHeight: 480,
                audioStreamID: 11,
                textSubtitleStreamID: 12,
                includesTextSubtitle: true
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map {
                ($0.name, $0.value)
            }
        )

        XCTAssertEqual(
            components.path,
            "/plex/video/:/transcode/universal/start.mp4"
        )
        XCTAssertEqual(query["protocol"]!, "http")
        XCTAssertEqual(query["offlineTranscode"]!, "1")
        XCTAssertEqual(query["hasMDE"]!, "1")
        XCTAssertEqual(query["context"]!, "static")
        XCTAssertEqual(query["directPlay"]!, "0")
        XCTAssertEqual(query["directStream"]!, "1")
        XCTAssertEqual(query["directStreamAudio"]!, "1")
        XCTAssertEqual(query["transcodeSessionId"]!, "s1")
        XCTAssertEqual(query["videoQuality"]!, "100")
        XCTAssertEqual(query["videoBitrate"]!, "4000")
        XCTAssertEqual(query["transcodeType"]!, "video")
        XCTAssertEqual(query["offset"]!, "0")
        XCTAssertEqual(query["fastSeek"]!, "1")
        XCTAssertEqual(query["maxVideoBitrate"]!, "4000")
        XCTAssertEqual(query["videoResolution"]!, "854x480")
        XCTAssertEqual(query["audioStreamID"]!, "11")
        XCTAssertEqual(query["subtitleStreamID"]!, "12")
        XCTAssertEqual(query["subtitles"]!, "auto")
        XCTAssertEqual(query["session"]!, "s1")
        XCTAssertEqual(query["X-Plex-Session-Identifier"]!, "s1")
        XCTAssertEqual(query["X-Plex-Token"]!, "secret")
        XCTAssertEqual(query["X-Plex-Client-Profile-Name"]!, "Generic")
        XCTAssertTrue(
            try XCTUnwrap(
                query["X-Plex-Client-Profile-Extra"] ?? nil
            ).contains(
                "context=static&protocol=http&container=mp4&videoCodec=h264&audioCodec=aac&subtitleCodec=mov_text"
            )
        )
    }

    func testOfflineTranscodeAllAudioRemovesInheritedSelectionWithoutChangingSourceOrQuality() throws {
        let hls = try XCTUnwrap(URL(string:
            "https://example.test/plex/video/:/transcode/universal/start.m3u8?path=%2Flibrary%2Fmetadata%2F7&mediaIndex=2&partIndex=1&AudioStreamID=99&X-Plex-Token=secret"))
        let url = try XCTUnwrap(PlexOfflineTranscodeURLBuilder.makeURL(
            from: hls, maximumVideoBitrateBps: 1_000_000, maximumHeight: 360,
            audioStreamID: 11, textSubtitleStreamID: nil, includesTextSubtitle: false,
            includesAllAudioTracks: true))
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        XCTAssertFalse(query.contains { $0.name.lowercased() == "audiostreamid" })
        XCTAssertEqual(value("path"), "/library/metadata/7")
        XCTAssertEqual(value("mediaIndex"), "2")
        XCTAssertEqual(value("partIndex"), "1")
        XCTAssertEqual(value("X-Plex-Token"), "secret")
        XCTAssertEqual(value("maxVideoBitrate"), "1000")
        XCTAssertEqual(value("videoResolution"), "640x360")
        XCTAssertTrue(try XCTUnwrap(value("X-Plex-Client-Profile-Extra"))
            .hasSuffix("+add-settings(DirectPlayStreamSelection=true)"))
        XCTAssertEqual(
            PlexOfflineTranscodeURLBuilder.downloadQueueProfile(includesAllAudioTracks: true),
            "add-transcode-target(type=videoProfile&context=all&protocol=http&container=mp4&videoCodec=h264&audioCodec=aac&subtitleCodec=mov_text&replace=true)+add-settings(DirectPlayStreamSelection=true)"
        )
        XCTAssertFalse(PlexOfflineTranscodeURLBuilder.downloadQueueProfile(includesAllAudioTracks: false)
            .contains("DirectPlayStreamSelection"))
    }

    func testOfflineTranscodeDownloadQueueURLPreservesProxyAndAuth() throws {
        let progressiveURL = try XCTUnwrap(
            URL(
                string:
                    "https://example.test/plex/video/:/transcode/universal/start.mp4?path=%2Flibrary%2Fmetadata%2F7&session=s1&X-Plex-Token=secret&X-Plex-Client-Identifier=client&X-Plex-Client-Profile-Name=Generic"
            )
        )
        let queueURL = try XCTUnwrap(
            PlexOfflineTranscodeURLBuilder.makeDownloadQueueURL(
                from: progressiveURL
            )
        )
        let components = try XCTUnwrap(
            URLComponents(
                url: queueURL,
                resolvingAgainstBaseURL: false
            )
        )
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map {
                ($0.name, $0.value)
            }
        )

        XCTAssertEqual(components.path, "/plex/downloadQueue")
        XCTAssertEqual(query["X-Plex-Token"]!, "secret")
        XCTAssertEqual(query["X-Plex-Client-Identifier"]!, "client")
        XCTAssertNil(query["path"] ?? nil)
        XCTAssertNil(query["session"] ?? nil)
        XCTAssertNil(query["X-Plex-Client-Profile-Name"] ?? nil)
    }

    func testOfflineTranscodeURLCanDisableSubtitles() throws {
        let hlsURL = try XCTUnwrap(
            URL(
                string:
                    "https://example.test/video/:/transcode/universal/start.m3u8?protocol=hls&subtitleStreamID=12"
            )
        )
        let url = try XCTUnwrap(
            PlexOfflineTranscodeURLBuilder.makeURL(
                from: hlsURL,
                maximumVideoBitrateBps: 8_000_000,
                maximumHeight: 720,
                audioStreamID: nil,
                textSubtitleStreamID: nil,
                includesTextSubtitle: false
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )

        XCTAssertNil(
            components.queryItems?.first {
                $0.name == "subtitleStreamID"
            }
        )
        XCTAssertEqual(
            components.queryItems?.first { $0.name == "subtitles" }?.value,
            "none"
        )
    }

    func testTrackerHistoryReplacesPlexDetailAndPlaybackResume() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/88", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"88","type":"movie","title":"Movie",
         "Guid":[{"id":"tmdb://123"}],"viewCount":4,"viewOffset":80000,"duration":600000,
         "Media":[{"id":1,"duration":600000,"container":"mp4","videoCodec":"h264","audioCodec":"aac",
          "Part":[{"id":2,"key":"/library/parts/2/movie.mp4","container":"mp4"}]}]}]}}
        """)
        let history = TrackerWatchHistory(enabled: true)
        let provider = PlexProvider(session: makeSession(), trackerWatchHistory: history, http: stub)
        let empty = try await provider.item(id: "88")
        XCTAssertFalse(empty.hasBeenPlayed)
        XCTAssertNil(empty.resumePosition)
        XCTAssertEqual(empty.librarySortValues?.playCount, 0)
        let snapshot = try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer", observations: [
            TrackerHistoryObservation(recordID: "pause", kind: .movie, identities: [.external(source: "tmdb", value: "123")],
                                      fact: .resume(seconds: 45, runtime: 600, updatedAt: nil))
        ], expectedCount: 1)
        await history.replace(snapshots: [snapshot])
        let request = try await provider.playbackInfo(for: "88", mediaSourceID: "1", forceTranscode: false)
        XCTAssertEqual(request.startPosition, 45, accuracy: 0.001)
        XCTAssertEqual(request.item.resumePosition, request.startPosition)
        XCTAssertNotNil(request.playbackSource)
        await history.setEnabled(false)
        let server = try await provider.item(id: "88")
        XCTAssertEqual(server.resumePosition, 80)
        XCTAssertEqual(server.librarySortValues?.playCount, 4)
    }

    func testPlaybackInfoDirectPlaysSupportedContainer() async throws {
        // An MP4/h264/aac file is natively playable, so the provider should hand
        // AVPlayer the original part URL (direct play, no transcode).
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/88", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"88","type":"movie","title":"Movie","duration":3600000,
           "Media":[{"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac","Part":[{"id":2,"key":"/library/parts/2/16000/file name.mp4","container":"mp4","Stream":[
             {"id":10,"streamType":1,"index":0,"codec":"h264"},
             {"id":11,"streamType":2,"index":1,"codec":"aac","language":"English","languageTag":"en","selected":true}
           ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(for: "88")
        XCTAssertFalse(request.isTranscoding)
        guard case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("expected authenticated HTTP locator")
        }
        XCTAssertEqual(
            locator.resource.path,
            "library/parts/2/16000/file%20name.mp4"
        )
        XCTAssertEqual(locator.deliveryMode, .directFile)
        XCTAssertNil(locator.playSessionID)
        XCTAssertNil(locator.resource.queryItems.first { $0.name == "download" })
        let localRemux = try XCTUnwrap(request.localRemuxSource)
        guard case .authenticatedHTTP(let original) = localRemux.originalSource,
              case .some(.authenticatedHTTP(let download)) = request.originalFileSource else {
            return XCTFail("expected separate playback and download locators")
        }
        XCTAssertEqual(original.resource.path, locator.resource.path)
        XCTAssertEqual(original.purpose, .mediaStream)
        XCTAssertNil(original.resource.queryItems.first { $0.name == "download" })
        XCTAssertEqual(request.scrubStillSource, localRemux.originalSource)
        XCTAssertEqual(download.resource.path, locator.resource.path)
        XCTAssertEqual(download.purpose, .originalFile)
        XCTAssertEqual(download.resource.queryItems.first { $0.name == "download" }?.value, "1")
        XCTAssertEqual(request.downloadableOriginalSource, request.originalFileSource)
        XCTAssertFalse(
            locator.resource.queryItems.contains {
                $0.name.localizedCaseInsensitiveContains("token")
            }
        )

        let forced = try await provider.playbackInfo(
            for: "88",
            forceTranscode: true
        )
        XCTAssertTrue(forced.isTranscoding)
        guard case .authenticatedHTTP(let forcedLocator) = forced.playbackSource else {
            return XCTFail("expected authenticated HTTP locator")
        }
        XCTAssertEqual(
            forcedLocator.resource.path,
            "video/:/transcode/universal/start.m3u8"
        )
        XCTAssertEqual(forcedLocator.deliveryMode, .serverTranscode)
    }

    func testPlaybackInfoUsesSelectedPlexMediaIndex() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/89", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"89","type":"movie","title":"Movie","duration":3600000,
           "Media":[
             {"id":11,"container":"mkv","videoCodec":"h264","audioCodec":"aac",
              "Part":[{"id":1,"key":"/library/parts/1/first.mkv","container":"mkv"}]},
             {"id":22,"container":"mkv","videoCodec":"hevc","audioCodec":"eac3",
              "Part":[{"id":2,"key":"/library/parts/2/selected.mkv","container":"mkv"}]}
           ]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(
            for: "89",
            mediaSourceID: "22",
            forceTranscode: true
        )
        guard case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("expected authenticated HTTP locator")
        }
        XCTAssertEqual(locator.mediaSourceID, "22")
        XCTAssertEqual(
            locator.resource.queryItems.first { $0.name == "mediaIndex" }?.value,
            "1"
        )
        XCTAssertEqual(
            locator.resource.queryItems.first { $0.name == "partIndex" }?.value,
            "0"
        )
        let localRemux = try XCTUnwrap(request.localRemuxSource)
        guard case .authenticatedHTTP(let original) = localRemux.originalSource else {
            return XCTFail("expected authenticated original source")
        }
        XCTAssertEqual(
            original.resource.path,
            "library/parts/2/selected.mkv"
        )
        XCTAssertEqual(original.mediaSourceID, "22")
        XCTAssertEqual(original.purpose, .mediaStream)
        XCTAssertNil(original.resource.queryItems.first { $0.name == "download" })
        XCTAssertEqual(request.scrubStillSource, localRemux.originalSource)
        guard case .some(.authenticatedHTTP(let downloadableOriginal)) =
            request.originalFileSource else {
            return XCTFail("expected selected version's downloadable original")
        }
        XCTAssertEqual(downloadableOriginal.mediaSourceID, "22")
        XCTAssertEqual(
            downloadableOriginal.resource.path,
            "library/parts/2/selected.mkv"
        )
        XCTAssertEqual(downloadableOriginal.resource.queryItems.first { $0.name == "download" }?.value, "1")
    }

    func testPlaybackInfoBuildsPlexBIFScrubPreviewWhenIndexed() async throws {
        // A part the server has generated BIF preview thumbnails for advertises
        // `indexes:"sd"`, so the provider should expose a Plex BIF scrub source
        // pointing at /library/parts/{id}/indexes/sd without storing the token.
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/99", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"99","type":"movie","title":"Movie","duration":3600000,
           "Media":[{"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac","Part":[{"id":42,"key":"/library/parts/42/16000/file.mp4","container":"mp4","indexes":"sd","Stream":[
             {"id":10,"streamType":1,"index":0,"codec":"h264"},
             {"id":11,"streamType":2,"index":1,"codec":"aac","selected":true}
           ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(for: "99")
        guard case .some(.authenticatedHTTP(let locator)) =
            request.scrubPreview?.plexBIFResource else {
            return XCTFail("expected authenticated BIF resource")
        }
        XCTAssertEqual(locator.resource.path, "library/parts/42/indexes/sd")
        XCTAssertEqual(locator.purpose, .scrubPreview)
        XCTAssertFalse(String(describing: locator).contains("TOKEN"))
    }

    func testRecentMusicKeepsHealthySectionsButDoesNotReportAnOutageAsEmpty() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections", json: """
        {"MediaContainer":{"Directory":[{"key":"1","type":"artist","title":"First"},
        {"key":"2","type":"artist","title":"Second"}]}}
        """)
        stub.stub(pathSuffix: "/library/sections/1/all", json: "{}", status: 503)
        stub.stub(pathSuffix: "/library/sections/2/all", json: """
        {"MediaContainer":{"Metadata":[{"type":"album","ratingKey":"album","title":"Coast","lastViewedAt":100,"viewCount":1}]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let albums = try await provider.recentlyPlayed(limit: 18)
        XCTAssertEqual(albums.map(\.id), ["album"])
        do {
            _ = try await provider.recentlyPlayedTracks(limit: 18, libraryIDs: ["1"])
            XCTFail("An unavailable music section is not empty history")
        } catch let error as AppError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testAudioPlaybackInfoReturnsCredentialFreeSource() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/song1", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"song1","type":"track","title":"Song",
           "Media":[{"id":7,"container":"m4a","audioCodec":"aac",
             "Part":[{"id":8,"key":"/library/parts/8/song name.m4a","container":"m4a"}]}]}
        ]}}
        """)
        let provider = PlexProvider(
            session: makeSession(),
            accountID: "account",
            http: stub
        )

        let request = try await provider.audioPlaybackInfo(
            for: "song1",
            queueContext: nil
        )
        guard case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("expected authenticated HTTP audio locator")
        }
        XCTAssertEqual(locator.accountID, "account")
        XCTAssertEqual(locator.purpose, .audioStream)
        XCTAssertEqual(locator.deliveryMode, .directFile)
        XCTAssertEqual(
            locator.resource.path,
            "library/parts/8/song%20name.m4a"
        )
        XCTAssertFalse(
            locator.resource.queryItems.contains {
                $0.name.localizedCaseInsensitiveContains("token")
            }
        )
        XCTAssertNil(request.streamURL)
    }

    func testFLACMusicUsesOriginalAuthenticatedFileAtItsNativeSampleRate() async throws {
        for (sampleRate, bitDepth, channels) in [(44_100, 16, 2), (96_000, 24, 2), (96_000, 24, 6)] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/library/metadata/flac", json: """
            {"MediaContainer":{"Metadata":[
              {"ratingKey":"flac","type":"track","title":"FLAC fixture",
               "Media":[{"id":7,"container":"flac","audioCodec":"flac",
                 "Part":[{"id":8,"key":"/library/parts/8/music.flac","container":"flac",
                   "Stream":[{"id":9,"streamType":2,"codec":"flac",
                     "samplingRate":\(sampleRate),"bitDepth":\(bitDepth),"channels":\(channels),"bitrate":1200}]}]}]}
            ]}}
            """)
            let provider = PlexProvider(session: makeSession(), accountID: "account", http: stub)
            let request = try await provider.audioPlaybackInfo(for: "flac", queueContext: nil)
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                return XCTFail("Expected an authenticated FLAC source")
            }
            XCTAssertEqual(locator.accountID, "account")
            XCTAssertEqual(locator.resource.path, "library/parts/8/music.flac")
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

    func testMusicPreservesEnhancedAC3OnlyInNativeCarriers() async throws {
        for (container, codec, direct) in [
            ("m4a", "eac3", true), ("mp4", "ec-3", true), ("ec3", "ec3", true), ("eac3", "eac3", true),
            ("mka", "eac3", false), ("wav", "eac3", false), ("m4a", "truehd", false)
        ] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/library/metadata/music", json: """
            {"MediaContainer":{"Metadata":[{"ratingKey":"music","type":"track","title":"Track",
             "Media":[{"id":7,"audioCodec":"\(codec)","Part":[{"id":8,"key":"/library/parts/8/file.\(container)",
              "Stream":[{"id":9,"streamType":2,"codec":"\(codec)","profile":"Atmos","channels":6,"samplingRate":48000}]}]}]}]}}
            """)
            let provider = PlexProvider(session: makeSession(), accountID: "account", http: stub)
            let request = try await provider.audioPlaybackInfo(for: "music", queueContext: nil)
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                return XCTFail("Expected authenticated music source")
            }
            XCTAssertEqual(locator.deliveryMode, direct ? .directFile : .serverTranscode)
            XCTAssertEqual(locator.formatHint.container, direct ? container : "mp3")
            XCTAssertEqual(request.quality?.isLossless, false)
            if direct {
                XCTAssertEqual(locator.resource.path, "library/parts/8/file.\(container)")
                XCTAssertEqual(request.quality?.codec, "eac3")
                XCTAssertEqual(request.quality?.channels, 6)
            } else {
                XCTAssertEqual(request.quality?.transcodeCodec, "mp3")
                XCTAssertNil(request.quality?.channels)
            }
        }
    }

    func testPlaybackInfoPrefersHDBIFWhenAvailable() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/101", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"101","type":"movie","title":"Movie","duration":3600000,
           "Media":[{"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac","Part":[{"id":55,"key":"/library/parts/55/16000/file.mp4","container":"mp4","indexes":"sd,hd","Stream":[
             {"id":10,"streamType":1,"index":0,"codec":"h264"},
             {"id":11,"streamType":2,"index":1,"codec":"aac","selected":true}
           ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(for: "101")
        guard case .some(.authenticatedHTTP(let locator)) =
            request.scrubPreview?.plexBIFResource else {
            return XCTFail("expected authenticated BIF resource")
        }
        XCTAssertEqual(locator.resource.path, "library/parts/55/indexes/hd")
    }

    func testPlaybackInfoBuildsBIFScrubPreviewForEpisode() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/102", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"102","type":"episode","title":"Episode 1","duration":1800000,
           "Media":[{"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac","Part":[{"id":99,"key":"/library/parts/99/16000/file.mp4","container":"mp4","indexes":"hd","Stream":[
             {"id":10,"streamType":1,"index":0,"codec":"h264"},
             {"id":11,"streamType":2,"index":1,"codec":"aac","selected":true}
           ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(for: "102")
        guard case .some(.authenticatedHTTP(let locator)) =
            request.scrubPreview?.plexBIFResource else {
            return XCTFail("expected authenticated BIF resource")
        }
        XCTAssertEqual(locator.resource.path, "library/parts/99/indexes/hd")
        XCTAssertFalse(String(describing: locator).contains("TOKEN"))
    }

    func testPlaybackInfoHasNoScrubPreviewWhenPartNotIndexed() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/100", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"100","type":"movie","title":"Movie","duration":3600000,
           "Media":[{"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac","Part":[{"id":42,"key":"/library/parts/42/16000/file.mp4","container":"mp4","Stream":[
             {"id":10,"streamType":1,"index":0,"codec":"h264"},
             {"id":11,"streamType":2,"index":1,"codec":"aac","selected":true}
           ]}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let request = try await provider.playbackInfo(for: "100")
        XCTAssertNil(request.scrubPreview)
    }

    func testReportPlaybackSendsTimelineState() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/timeline", json: "")
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.reportPlayback(
            PlaybackProgress(itemID: "77", playSessionID: "play-77", positionSeconds: 120, isPaused: true),
            event: .pause
        )

        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/:/timeline"))
        XCTAssertEqual(query.first(where: { $0.name == "ratingKey" })?.value, "77")
        XCTAssertEqual(query.first(where: { $0.name == "key" })?.value, "/library/metadata/77")
        XCTAssertEqual(query.first(where: { $0.name == "state" })?.value, "paused")
        XCTAssertEqual(query.first(where: { $0.name == "time" })?.value, "120000")
        XCTAssertEqual(stub.sentHeaders.last?["X-Plex-Session-Identifier"], "play-77")
    }

    func testReportPlaybackStopMapsToStopped() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/timeline", json: "")
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.reportPlayback(
            PlaybackProgress(itemID: "77", playSessionID: "play-77", positionSeconds: 0, isPaused: false),
            event: .stop
        )
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/:/timeline"))
        XCTAssertEqual(query.first(where: { $0.name == "state" })?.value, "stopped")
        XCTAssertEqual(stub.sentHeaders.last?["X-Plex-Session-Identifier"], "play-77")
    }

    func testTimelineForwardsKnownDurationForEveryPlaybackEvent() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/timeline", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        for event in [PlaybackEvent.start, .progress, .pause, .unpause, .stop] {
            try await provider.reportPlayback(.init(
                itemID: "77", playSessionID: "play-77", positionSeconds: 950.25,
                isPaused: event == .pause || event == .stop, durationSeconds: 1_000.5
            ), event: event)
            let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/:/timeline"))
            XCTAssertEqual(query.first { $0.name == "duration" }?.value, "1000500")
            XCTAssertEqual(query.first { $0.name == "time" }?.value, "950250")
            XCTAssertEqual(stub.sentHeaders.last?["X-Plex-Session-Identifier"], "play-77")
        }
    }

    func testTimelineOmitsUnknownOrInvalidDuration() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/timeline", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        for duration: TimeInterval? in [nil, 0, -1, .nan, .infinity, .greatestFiniteMagnitude, 0.0001] {
            try await provider.reportPlayback(.init(
                itemID: "77", playSessionID: "play-77", positionSeconds: 30,
                isPaused: true, durationSeconds: duration
            ), event: .stop)
            let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/:/timeline"))
            XCTAssertNil(query.first { $0.name == "duration" })
        }
    }

    func testTimelineWithoutSessionDoesNotBorrowPreviouslyReportedIdentity() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/timeline", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        try await provider.reportPlayback(.init(
            itemID: "77", playSessionID: "video-session",
            positionSeconds: 30, isPaused: false
        ), event: .start)
        XCTAssertEqual(stub.sentHeaders.last?["X-Plex-Session-Identifier"], "video-session")

        let absentIDs: [String?] = [nil, ""]
        for sessionID in absentIDs {
            try await provider.reportPlayback(.init(
                itemID: "song1", playSessionID: sessionID,
                positionSeconds: 60, isPaused: false
            ), event: .progress)
            XCTAssertNil(stub.sentHeaders.last?["X-Plex-Session-Identifier"])
            XCTAssertEqual(stub.sentHeaders.last?["X-Plex-Client-Identifier"], "d1")
            let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/:/timeline"))
            XCTAssertEqual(query.first { $0.name == "ratingKey" }?.value, "song1")
            XCTAssertEqual(query.first { $0.name == "key" }?.value, "/library/metadata/song1")
            XCTAssertEqual(query.first { $0.name == "time" }?.value, "60000")
        }
    }
}

// MARK: - Auth client

final class PlexAuthClientTests: XCTestCase {
    /// Probe double that reports everything unreachable, so `servers()` resolves
    /// deterministically via ranked preference order without touching the network.
    private final class UnreachableProbe: HTTPClient, @unchecked Sendable {
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            throw AppError.serverUnreachable
        }
    }

    private func client(_ stub: StubHTTPClient) -> PlexAuthClient {
        PlexAuthClient(deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"), http: stub, probeHTTP: UnreachableProbe())
    }

    func testDefaultDeviceProfileReportsRuntimeIdentity() {
        let profile = PlexDeviceProfile(clientIdentifier: "device")
        let headers = profile.headers()
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let expectedVersion = version.patchVersion == 0
            ? "\(version.majorVersion).\(version.minorVersion)"
            : "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        XCTAssertEqual(headers["X-Plex-Platform-Version"], expectedVersion)
        XCTAssertEqual(headers["X-Plex-Version"], AppVersionIdentity.current.marketingVersion)
        XCTAssertEqual(headers["X-Plex-Client-Identifier"], "device")
        XCTAssertEqual(headers["X-Plex-Device-Name"], DeviceDisplayName.current(fallback: profile.device))
        #if os(tvOS)
        XCTAssertEqual(headers["X-Plex-Platform"], "tvOS")
        XCTAssertEqual(headers["X-Plex-Device"], "Apple TV")
        #elseif os(macOS) || targetEnvironment(macCatalyst)
        XCTAssertEqual(headers["X-Plex-Platform"], "macOS")
        XCTAssertEqual(headers["X-Plex-Device"], "Mac")
        #elseif os(iOS)
        if ProcessInfo.processInfo.isiOSAppOnMac {
            XCTAssertEqual(headers["X-Plex-Platform"], "macOS")
            XCTAssertEqual(headers["X-Plex-Device"], "Mac")
        } else {
            XCTAssertEqual(headers["X-Plex-Platform"], "iOS")
            XCTAssertTrue(["iPhone", "iPad"].contains(profile.device))
        }
        #endif
    }

    func testExplicitDeviceIdentityReachesAuthAndTimelineRequests() async throws {
        let profile = PlexDeviceProfile(
            product: "Plozz",
            version: "2026.11.2",
            device: "iPad",
            platform: "iOS",
            platformVersion: "27.1",
            deviceName: "Living Room iPad",
            clientIdentifier: "existing-install"
        )
        let expected = [
            "Accept": "application/json",
            "X-Plex-Product": "Plozz",
            "X-Plex-Version": "2026.11.2",
            "X-Plex-Device": "iPad",
            "X-Plex-Platform": "iOS",
            "X-Plex-Platform-Version": "27.1",
            "X-Plex-Device-Name": "Living Room iPad",
            "X-Plex-Client-Identifier": "existing-install"
        ]
        XCTAssertEqual(profile.headers(), expected)
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/pins", json: #"{"id":42,"code":"CODE","authToken":null}"#)
        _ = try await PlexAuthClient(deviceProfile: profile, http: stub).createPin()
        XCTAssertEqual(stub.sentHeaders.last, expected)

        stub.stub(pathSuffix: "/:/timeline", json: "{}")
        let client = PlexClient(
            baseURL: URL(string: "https://plex.example")!,
            deviceProfile: profile,
            token: "TOKEN",
            http: stub
        )
        try await client.reportTimeline(
            ratingKey: "1", playSessionID: nil, state: "playing", timeMs: 1000, durationMs: 10000
        )
        XCTAssertEqual(stub.sentHeaders.last, expected.merging(["X-Plex-Token": "TOKEN"]) { _, new in new })
    }

    func testAuthorizationURLCarriesPinAndDeviceIdentity() {
        let profile = PlexDeviceProfile(product: "Plozz Player", clientIdentifier: "device/id")
        let client = PlexAuthClient(deviceProfile: profile)
        let url = client.authorizationURL(for: PlexPinChallenge(id: 42, code: "A&B"))

        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "app.plex.tv")
        XCTAssertEqual(url.path, "/auth")

        let encodedFragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedFragment
        let query = encodedFragment.map { String($0.dropFirst()) }
        let queryItems = query.flatMap { URLComponents(string: "https://example.com/?\($0)")?.queryItems }
        let values = Dictionary(uniqueKeysWithValues: (queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })

        XCTAssertEqual(values["clientID"], "device/id")
        XCTAssertEqual(values["code"], "A&B")
        XCTAssertEqual(values["context[device][product]"], "Plozz Player")
    }

    func testCreatePinParsesChallenge() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/pins", json: #"{"id":424242,"code":"WXYZ","authToken":null}"#)
        let pin = try await client(stub).createPin()
        XCTAssertEqual(pin.id, 424242)
        XCTAssertEqual(pin.code, "WXYZ")

        // We must NOT request a strong PIN: strong codes are long and not
        // usable for the plex.tv/link manual-entry flow.
        let query = stub.queryItems(forPathSuffix: "/api/v2/pins")
        XCTAssertNil(query?.first(where: { $0.name == "strong" }))
    }

    func testCreateStrongPinRequestsHostedAuthChallenge() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/pins", json: #"{"id":424242,"code":"long-code","authToken":null}"#)

        let pin = try await client(stub).createPin(strong: true)

        XCTAssertEqual(pin.code, "long-code")
        let query = stub.queryItems(forPathSuffix: "/api/v2/pins")
        XCTAssertEqual(query?.first(where: { $0.name == "strong" })?.value, "true")
    }

    func testPollPinPendingThenClaimed() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/api/v2/pins/1", jsons: [
            #"{"id":1,"code":"WXYZ","authToken":null}"#,
            #"{"id":1,"code":"WXYZ","authToken":"ACCOUNT_TOKEN"}"#
        ])
        let c = client(stub)
        let first = try await c.pollPin(id: 1)
        XCTAssertEqual(first, .pending)
        let second = try await c.pollPin(id: 1)
        XCTAssertEqual(second, .claimed(authToken: "ACCOUNT_TOKEN"))
    }

    func testPollPinSurfacesRateLimitAndRetryDelay() async {
        let stub = StubHTTPClient()
        stub.stub(
            pathSuffix: "/api/v2/pins/1",
            json: "",
            status: 429,
            headers: ["Retry-After": "12"]
        )

        do {
            _ = try await client(stub).pollPin(id: 1)
            XCTFail("Expected rate limit")
        } catch let error as PlexPinError {
            XCTAssertEqual(error, .rateLimited(retryAfter: 12))
        } catch {
            XCTFail("Unexpected \(error)")
        }
    }

    func testServersFilterToServerProvidesAndPickConnection() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/resources", json: """
        [
          {"name":"Player","provides":"client","clientIdentifier":"c1","connections":[]},
          {"name":"My Server","provides":"server","clientIdentifier":"srv1","accessToken":"SRVTOKEN","owned":true,
           "connections":[
             {"protocol":"https","uri":"https://remote.plex.direct:32400","local":false,"relay":false},
             {"protocol":"https","uri":"https://local.plex.direct:32400","local":true,"relay":false}
           ]}
        ]
        """)
        let servers = try await client(stub).servers(authToken: "ACCOUNT_TOKEN")
        XCTAssertEqual(servers.count, 1)
        XCTAssertEqual(servers[0].id, "srv1")
        XCTAssertEqual(servers[0].name, "My Server")
        XCTAssertEqual(servers[0].accessToken, "SRVTOKEN")
        XCTAssertTrue(servers[0].isOwned)
        XCTAssertEqual(servers[0].baseURL.absoluteString, "https://local.plex.direct:32400")
    }

    func testUserParsesIdentity() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/user", json: #"{"id":9,"uuid":"uuid-9","username":"alice","title":"Alice T"}"#)
        let user = try await client(stub).user(authToken: "ACCOUNT_TOKEN")
        XCTAssertEqual(user.id, "uuid-9")
        XCTAssertEqual(user.userName, "Alice T")
    }

    func testHomeUsersParsesAndMapsFlags() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/home/users", json: """
        {"users":[
          {"id":1,"uuid":"owner-uuid","title":"Brandon","admin":true,"protected":false,"restricted":false},
          {"id":2,"uuid":"kid-uuid","title":"Kiddo","admin":false,"protected":true,"restricted":true}
        ]}
        """)
        let users = try await client(stub).homeUsers(authToken: "ADMIN_TOKEN")
        XCTAssertEqual(users.count, 2)
        XCTAssertEqual(users[0].id, "owner-uuid")
        XCTAssertEqual(users[0].name, "Brandon")
        XCTAssertTrue(users[0].isAdmin)
        XCTAssertFalse(users[0].requiresPIN)
        XCTAssertEqual(users[1].id, "kid-uuid")
        XCTAssertTrue(users[1].requiresPIN)
        XCTAssertTrue(users[1].isRestricted)
        XCTAssertEqual(stub.method(forPathSuffix: "/api/v2/home/users"), .get)
    }

    func testHomeUsersNeverTreatsAccountPasswordAsHomePINProtection() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/home/users", json: """
        {"users":[{"uuid":"u","title":"Guest","hasPassword":true}]}
        """)
        let users = try await client(stub).homeUsers(authToken: "ADMIN_TOKEN")
        XCTAssertEqual(users.count, 1)
        XCTAssertFalse(users[0].requiresPIN)
        XCTAssertEqual(users[0].pinRequirementVerified, false)
    }

    func testHomeRosterWithMissingViewerIdentityIsNotAnEmptyHome() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/home/users", json: #"{"users":[{"title":"Guest"}]}"#)
        do {
            _ = try await client(stub).homeUsers(authToken: "fixture")
            XCTFail("An unidentified member is not proof of an owner-only account")
        } catch let error as AppError { XCTAssertEqual(error, .invalidResponse) }
    }

    func testHomeUsersNeverTreatMissingProtectionMetadataAsPINRemoval() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/api/v2/home/users", json: """
        {"users":[
          {"uuid":"unknown","title":"Unknown"},
          {"uuid":"null","title":"Null","protected":null,"hasPassword":null},
          {"uuid":"passwordless","title":"Passwordless","hasPassword":false},
          {"uuid":"unprotected","title":"Unprotected","protected":false,"hasPassword":true}
        ]}
        """)
        let users = try await client(stub).homeUsers(authToken: "ADMIN_TOKEN")
        XCTAssertEqual(users.map(\.requiresPIN), [false, false, false, false])
        XCTAssertEqual(users.map(\.pinRequirementVerified), [false, false, false, true])
    }

    func testSwitchHomeUserPassesPinAndReturnsToken() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/kid-uuid/switch", json: #"{"authToken":"KID_TOKEN"}"#)
        let token = try await client(stub).switchHomeUser(uuid: "kid-uuid", pin: "1234", authToken: "ADMIN_TOKEN")
        XCTAssertEqual(token, "KID_TOKEN")
        XCTAssertEqual(stub.method(forPathSuffix: "/kid-uuid/switch"), .post)
        let pin = stub.queryItems(forPathSuffix: "/kid-uuid/switch")?.first { $0.name == "pin" }
        XCTAssertEqual(pin?.value, "1234")
    }

    func testSwitchDoesNotExposePINInRecentActivityOrTransportErrors() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HomeSwitchProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = PlexAuthClient(deviceProfile: PlexDeviceProfile(clientIdentifier: "fixture"),
                                    http: URLSessionHTTPClient(session: session), probeHTTP: UnreachableProbe())
        let pin = UUID().uuidString
        _ = try await client.switchHomeUser(uuid: "accept", pin: pin, authToken: "fixture")
        for id in ["reject", "offline"] {
            do {
                _ = try await client.switchHomeUser(uuid: id, pin: pin, authToken: "fixture")
                XCTFail("Expected request failure")
            } catch {
                if id == "reject" { XCTAssertEqual(error as? AppError, .unauthorized) }
                else {
                    XCTAssertEqual((error as? URLError)?.code, .timedOut)
                    XCTAssertNil((error as? URLError)?.failingURL)
                }
            }
        }
        let entries = PlozzLog.recentEntries().map(\.message)
        XCTAssertTrue(entries.contains { $0.contains("401 POST <private>") })
        XCTAssertFalse(entries.contains { $0.contains(pin) })
    }

    private final class HomeSwitchProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!
            if url.pathComponents.contains("offline") {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url]))
                return
            }
            let status = url.pathComponents.contains("reject") ? 401 : 200
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
                                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"authToken":"fixture"}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    func testSwitchHomeUserOmitsPinWhenNil() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/owner-uuid/switch", json: #"{"authenticationToken":"OWNER_TOKEN"}"#)
        let token = try await client(stub).switchHomeUser(uuid: "owner-uuid", pin: nil, authToken: "ADMIN_TOKEN")
        XCTAssertEqual(token, "OWNER_TOKEN")
        let query = stub.queryItems(forPathSuffix: "/owner-uuid/switch")
        XCTAssertNil(query?.first { $0.name == "pin" })
    }

    func testSwitchHomeUserUnauthorizedWhenNoToken() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/kid-uuid/switch", json: #"{"authToken":null}"#)
        do {
            _ = try await client(stub).switchHomeUser(uuid: "kid-uuid", pin: "0000", authToken: "ADMIN_TOKEN")
            XCTFail("Expected unauthorized")
        } catch let error as AppError {
            XCTAssertEqual(error, .unauthorized)
        }
    }
}

// MARK: - Capability-driven direct play

final class PlexDirectPlayCapabilityTests: XCTestCase {

    private func makeClient(_ caps: MediaCapabilities) -> PlexClient {
        PlexClient(
            baseURL: URL(string: "https://plex.host:32400")!,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"),
            token: "TOKEN",
            http: StubHTTPClient(),
            capabilities: caps
        )
    }

    /// Decodes a single `Media`/`Part` pair from a Plex metadata JSON fragment.
    private func decodeMedia(_ json: String) throws -> (PlexMedia, PlexPart) {
        let wrapper = "{\"MediaContainer\":{\"Metadata\":[{\"ratingKey\":\"1\",\"Media\":[\(json)]}]}}"
        let response = try JSONDecoder().decode(PlexMediaContainerResponse.self, from: Data(wrapper.utf8))
        let media = try XCTUnwrap(response.MediaContainer.Metadata?.first?.Media?.first)
        let part = try XCTUnwrap(media.Part?.first)
        return (media, part)
    }

    private func canDirectPlay(_ json: String, caps: MediaCapabilities) throws -> Bool {
        let (media, part) = try decodeMedia(json)
        return makeClient(caps).canDirectPlay(media: media, part: part)
    }

    // The bread-and-butter case must be unaffected by the rework: an MP4 with
    // h264 video + AAC audio direct-plays under the conservative default profile.
    func testCommonH264AacMp4DirectPlaysUnderDefault() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        XCTAssertTrue(try canDirectPlay(json, caps: .default))
    }

    func testHevcGatedOnSupport() throws {
        // Plex labels HEVC as "h265" here; it must fold onto .hevc.
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h265","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        let hevcYes = MediaCapabilities(supportsHEVC: true)
        let hevcNo = MediaCapabilities(supportsHEVC: false)
        XCTAssertTrue(try canDirectPlay(json, caps: hevcYes))
        XCTAssertFalse(try canDirectPlay(json, caps: hevcNo))
    }

    func testAV1GatedOnSupport() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"av1","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"av1"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        let av1Yes = MediaCapabilities(supportsAV1: true)
        XCTAssertFalse(try canDirectPlay(json, caps: .default), "AV1 must transcode without support")
        XCTAssertTrue(try canDirectPlay(json, caps: av1Yes))
    }

    func testAV01AliasGatedOnSupport() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"av01","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"av01"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        let av1Yes = MediaCapabilities(supportsAV1: true)
        XCTAssertFalse(try canDirectPlay(json, caps: .default))
        XCTAssertTrue(try canDirectPlay(json, caps: av1Yes))
    }

    func testDTSDirectPlayOnlyWhenPassthroughSupported() throws {
        // Plex commonly labels DTS as "dca"; it must fold onto .dts.
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"dca",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"dca"}
         ]}]}
        """
        let dtsYes = MediaCapabilities(maxOutputChannels: 8, supportsDTSPassthrough: true)
        XCTAssertFalse(try canDirectPlay(json, caps: .default), "stereo output must not claim DTS passthrough")
        XCTAssertTrue(try canDirectPlay(json, caps: dtsYes))
    }

    func testEAC3AlwaysPassthroughEligible() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"eac3",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"eac3"}
         ]}]}
        """
        XCTAssertTrue(try canDirectPlay(json, caps: .default))
    }

    func testDolbyVisionProfile7TranscodesEvenWithDoViDisplay() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"hevc","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","DOVIPresent":true,"DOVIProfile":7},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        let doviDisplay = MediaCapabilities(supportsHEVC: true, supportsDolbyVision: true)
        XCTAssertFalse(try canDirectPlay(json, caps: doviDisplay))
    }

    func testDolbyVisionProfile8DirectPlaysOnDoViDisplayOnly() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"hevc","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","DOVIPresent":true,"DOVIProfile":8},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        let doviDisplay = MediaCapabilities(supportsHEVC: true, supportsDolbyVision: true)
        XCTAssertTrue(try canDirectPlay(json, caps: doviDisplay))
        XCTAssertFalse(try canDirectPlay(json, caps: .default), "non-DoVi display must transcode DoVi")
    }

    func testUnknownDolbyVisionProfileIsConservative() throws {
        // DOVIPresent but no profile reported → don't assume P5/P8.
        let json = """
        {"id":1,"container":"mp4","videoCodec":"hevc","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","DOVIPresent":true},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        let doviDisplay = MediaCapabilities(supportsHEVC: true, supportsDolbyVision: true)
        XCTAssertFalse(try canDirectPlay(json, caps: doviDisplay))
    }

    func testHDR10GatedOnDisplay() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"hevc","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","colorTrc":"smpte2084"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        let hdrDisplay = MediaCapabilities(supportsHEVC: true, supportsHDR10: true)
        let sdrOnly = MediaCapabilities(supportsHEVC: true, supportsHDR10: false, supportsHLG: false)
        XCTAssertTrue(try canDirectPlay(json, caps: hdrDisplay))
        XCTAssertFalse(try canDirectPlay(json, caps: sdrOnly))
    }

    func testUnsupportedContainerStillTranscodes() throws {
        let json = """
        {"id":1,"container":"mkv","videoCodec":"h264","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        XCTAssertFalse(try canDirectPlay(json, caps: .default))
    }
}

final class PlexWatchStateTests: XCTestCase {
    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "srv", name: "Home", baseURL: URL(string: "https://plex.host:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    func testSetPlayedTrueScrobbles() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/42", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"42","type":"movie","title":"Movie"}]}}
        """)
        stub.stub(pathSuffix: "/:/scrobble", json: "")
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.setPlayed(true, itemID: "42")

        XCTAssertTrue(stub.sentPaths.contains { $0.hasSuffix("/:/scrobble") })
        let query = stub.queryItems(forPathSuffix: "/:/scrobble")
        XCTAssertEqual(query?.first(where: { $0.name == "key" })?.value, "42")
        XCTAssertEqual(
            query?.first(where: { $0.name == "identifier" })?.value,
            "com.plexapp.plugins.library"
        )
        XCTAssertEqual(stub.sentPaths, ["/library/metadata/42", "/:/scrobble"])
    }

    func testSetPlayedDoesNotCountCompletedTimelineAgain() async throws {
        for type in ["movie", "episode"] {
            for offset in ["null", "0"] {
                let stub = StubHTTPClient()
                stub.stub(pathSuffix: "/library/metadata/42", json: """
                {"MediaContainer":{"Metadata":[
                  {"ratingKey":"42","type":"\(type)","title":"Completed","viewCount":2,"viewOffset":\(offset)}
                ]}}
                """)
                let provider = PlexProvider(session: makeSession(), http: stub)

                try await provider.setPlayed(true, itemID: "42")
                try await provider.setPlayed(true, itemID: "42")

                XCTAssertEqual(stub.sentPaths, ["/library/metadata/42", "/library/metadata/42"])
            }
        }
    }

    func testSetPlayedStillCompletesInProgressRewatch() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/42", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"42","type":"episode","title":"Rewatch","viewCount":2,"viewOffset":120000}
        ]}}
        """)
        stub.stub(pathSuffix: "/:/scrobble", json: "")
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.setPlayed(true, itemID: "42")

        XCTAssertEqual(stub.sentPaths, ["/library/metadata/42", "/:/scrobble"])
    }

    func testSetPlayedPreservesContainerCascade() async throws {
        for type in ["season", "show"] {
            let stub = StubHTTPClient()
            stub.stub(pathSuffix: "/library/metadata/42", json: """
            {"MediaContainer":{"Metadata":[
              {"ratingKey":"42","type":"\(type)","title":"Container","viewCount":1,"viewOffset":0}
            ]}}
            """)
            stub.stub(pathSuffix: "/:/scrobble", json: "")
            let provider = PlexProvider(session: makeSession(), http: stub)

            try await provider.setPlayed(true, itemID: "42")

            XCTAssertEqual(stub.sentPaths, ["/library/metadata/42", "/:/scrobble"])
        }
    }

    func testSetPlayedRejectsUnrelatedMetadataWithoutWriting() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/42", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"99","type":"movie","title":"Different"}]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        do {
            try await provider.setPlayed(true, itemID: "42")
            XCTFail("Unrelated metadata must not authorize a watched write")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
        XCTAssertEqual(stub.sentPaths, ["/library/metadata/42"])
    }

    func testSetPlayedReadFailureDoesNotBlindlyScrobble() async throws {
        for failure in [AppError.unauthorized, .serverUnreachable, .cancelled, .invalidResponse] {
            let stub = StubHTTPClient()
            stub.error = failure
            let provider = PlexProvider(session: makeSession(), http: stub)

            do {
                try await provider.setPlayed(true, itemID: "42")
                XCTFail("A failed read must not authorize a watched write")
            } catch {
                XCTAssertEqual(error as? AppError, failure)
            }
            XCTAssertEqual(stub.sentPaths, ["/library/metadata/42"])
        }
    }

    func testSetPlayedFalseUnscrobbles() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/unscrobble", json: "")
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.setPlayed(false, itemID: "42")

        XCTAssertTrue(stub.sentPaths.contains { $0.hasSuffix("/:/unscrobble") })
        XCTAssertEqual(
            stub.queryItems(forPathSuffix: "/:/unscrobble")?.first(where: { $0.name == "key" })?.value,
            "42"
        )
    }

    /// The out-of-band resume write must set `viewOffset` via `/:/progress` and
    /// must NOT report `/:/timeline` (a `state=stopped` timeline ends the live
    /// session and zeroes the server's now-playing dashboard — the reproduced
    /// bug).
    func testSetResumePositionUsesProgressNotTimeline() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/progress", json: "")
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.setResumePosition(120, itemID: "42")

        XCTAssertTrue(stub.sentPaths.contains { $0.hasSuffix("/:/progress") })
        XCTAssertFalse(stub.sentPaths.contains { $0.hasSuffix("/:/timeline") })
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/:/progress"))
        XCTAssertEqual(query.first(where: { $0.name == "key" })?.value, "42")
        XCTAssertEqual(query.first(where: { $0.name == "identifier" })?.value, "com.plexapp.plugins.library")
        XCTAssertEqual(query.first(where: { $0.name == "time" })?.value, "120000")
        XCTAssertEqual(query.first(where: { $0.name == "state" })?.value, "stopped")
    }

    /// Clearing the resume point (position 0) still goes through `/:/progress`,
    /// never a timeline report.
    func testSetResumePositionZeroUsesProgressNotTimeline() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/:/progress", json: "")
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.setResumePosition(0, itemID: "42")

        XCTAssertTrue(stub.sentPaths.contains { $0.hasSuffix("/:/progress") })
        XCTAssertFalse(stub.sentPaths.contains { $0.hasSuffix("/:/timeline") })
        XCTAssertEqual(
            stub.queryItems(forPathSuffix: "/:/progress")?.first(where: { $0.name == "time" })?.value,
            "0"
        )
    }
}
