import XCTest
import CoreModels
import CoreNetworking
@testable import FeatureDiscoveryCore

final class JellyfinDiscoveryParserTests: XCTestCase {
    func testParsesValidAnnouncement() {
        let json = """
        {"Address":"http://192.168.1.20:8096","Id":"abc123","Name":"Living Room","EndpointAddress":null}
        """
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8))
        XCTAssertEqual(announcement?.id, "abc123")
        XCTAssertEqual(announcement?.name, "Living Room")
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://192.168.1.20:8096")
        XCTAssertEqual(announcement?.primaryServer?.provider, .jellyfin)
    }

    func testStripsTrailingSlash() {
        let json = #"{"Address":"http://10.0.0.5:8096/","Id":"x","Name":"S"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8))
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://10.0.0.5:8096")
    }

    func testNormalizesBareIPAddress() {
        // Some Jellyfin builds announce a scheme-less host in `Address`; with no
        // source IP the advertised address is all we have to surface.
        let json = #"{"Address":"192.168.1.50","Id":"x","Name":"Den"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8))
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://192.168.1.50:8096")
    }

    func testFallsBackToEndpointAddress() {
        // When `Address` is empty/missing, use `EndpointAddress`.
        let json = #"{"Address":"","Id":"x","Name":"S","EndpointAddress":"http://10.0.0.9:8096"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8))
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://10.0.0.9:8096")
    }

    func testParsesReverseProxyHTTPSAddress() {
        let json = #"{"Address":"https://jelly.example.com","Id":"x","Name":"S"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8))
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "https://jelly.example.com")
    }

    func testParsesBasePathAddress() {
        let json = #"{"Address":"http://10.0.0.5:8096/jellyfin/","Id":"x","Name":"S"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8))
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://10.0.0.5:8096/jellyfin")
    }

    func testRejectsGarbage() {
        XCTAssertNil(JellyfinDiscoveryParser.parse(Data("not json".utf8)))
    }

    func testRejectsMissingAddressWithoutSource() {
        // No payload address and no source IP → nothing reachable to surface.
        let json = #"{"Id":"x","Name":"S"}"#
        XCTAssertNil(JellyfinDiscoveryParser.parse(Data(json.utf8)))
    }

    func testPrefersSourceIPOverReportedAddress() {
        // Real-world misconfig: the reply arrives from a reachable LAN address
        // but the server advertises an address on a foreign subnet with no
        // scheme. We must prefer (and list first) the source IP.
        let json = #"{"Address":"192.168.0.5","Id":"srv","Name":"Brandon's Jellyfin"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8), sourceIP: "192.168.68.71")
        XCTAssertEqual(announcement?.id, "srv")
        XCTAssertEqual(announcement?.name, "Brandon's Jellyfin")
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://192.168.68.71:8096")
        XCTAssertEqual(announcement?.primaryServer?.baseURL.absoluteString, "http://192.168.68.71:8096")
        // The reported (foreign) address is still kept as a lower-priority fallback.
        XCTAssertTrue(announcement?.candidateURLs.contains(where: { $0.absoluteString == "http://192.168.0.5:8096" }) ?? false)
    }

    func testNormalizesSchemelessSourceIP() {
        let json = #"{"Id":"y","Name":"Den"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8), sourceIP: "10.0.0.42")
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://10.0.0.42:8096")
    }

    func testHostSwapsReportedSchemeAndPortOntoSourceIP() {
        // Server advertises https on a custom port at a foreign address. The best
        // candidate aims that scheme/port at the reachable source IP, so reverse
        // proxies / non-default ports / TLS all keep working over the LAN.
        let json = #"{"Address":"https://10.0.0.5:8920","Id":"srv","Name":"Proxy"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8), sourceIP: "192.168.68.71")
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "https://192.168.68.71:8920")
        // Default-port http on the reachable host is kept as a fallback…
        XCTAssertTrue(announcement?.candidateURLs.contains { $0.absoluteString == "http://192.168.68.71:8096" } ?? false)
        // …and the server's own advertised URL remains a last resort.
        XCTAssertTrue(announcement?.candidateURLs.contains { $0.absoluteString == "https://10.0.0.5:8920" } ?? false)
    }

    func testHostSwapsReportedPathOntoSourceIP() {
        // Reverse-proxy style published path is preserved on the reachable host.
        let json = #"{"Address":"http://media.example.com:443/jellyfin","Id":"rp","Name":"RP"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8), sourceIP: "192.168.1.50")
        XCTAssertEqual(announcement?.candidateURLs.first?.absoluteString, "http://192.168.1.50:443/jellyfin")
    }

    func testProbeConstants() {
        XCTAssertEqual(JellyfinDiscoveryParser.probeMessage, "Who is JellyfinServer?")
        XCTAssertEqual(JellyfinDiscoveryParser.probeMessage(for: .emby), "Who is EmbyServer?")
        XCTAssertEqual(JellyfinDiscoveryParser.discoveryPort, 7359)
    }

    func testParsesEmbyAnnouncementWithEmbyIdentity() {
        let json = #"{"Address":"http://192.168.1.30:8096","Id":"emby1","Name":"Emby Home"}"#
        let announcement = JellyfinDiscoveryParser.parse(Data(json.utf8), provider: .emby)

        XCTAssertEqual(announcement?.provider, .emby)
        XCTAssertEqual(announcement?.primaryServer?.provider, .emby)
    }
}

final class ServerValidatorTests: XCTestCase {
    func testValidationUsesTheHTTPSResponseAddressBeforeSignIn() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let server = try await ServerValidator(provider: kind, http: RedirectedValidationHTTP())
                .validate(rawURL: "http://media.example/old")
            XCTAssertEqual(server.baseURL.absoluteString, "https://media.example/secure")
            XCTAssertEqual(server.provider, kind)
            XCTAssertEqual(server.id, "server")
        }
    }

    func testValidatesJellyfinServer() async throws {
        let stub = StubHTTPClient()
        stub.stub(path: "/System/Info/Public", json: #"{"Id":"srv1","ServerName":"My Server","Version":"10.9.0"}"#)
        let validator = ServerValidator(http: stub)

        let server = try await validator.validate(rawURL: "192.168.1.10")
        XCTAssertEqual(server.id, "srv1")
        XCTAssertEqual(server.name, "My Server")
        XCTAssertEqual(server.version, "10.9.0")
        XCTAssertEqual(server.baseURL.absoluteString, "http://192.168.1.10:8096")
    }

    private struct RedirectedValidationHTTP: HTTPClient {
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            XCTAssertTrue(endpoint.headers.isEmpty)
            return (
                Data(#"{"Id":"server","ServerName":"Home"}"#.utf8),
                HTTPURLResponse(
                    url: URL(string: "https://media.example/secure/System/Info/Public")!,
                    statusCode: 200, httpVersion: nil, headerFields: nil
                )!
            )
        }
    }

    func testValidatesEmbyServerWithEmbyIdentity() async throws {
        let stub = StubHTTPClient()
        stub.stub(path: "/System/Info/Public", json: #"{"Id":"emby1","ServerName":"Emby Home","ProductName":"Emby Server"}"#)
        let validator = ServerValidator(provider: .emby, http: stub)

        let server = try await validator.validate(rawURL: "192.168.1.30")

        XCTAssertEqual(server.provider, .emby)
        XCTAssertEqual(server.name, "Emby Home")
    }

    func testRejectsNonJellyfinResponse() async {
        let stub = StubHTTPClient()
        stub.stub(path: "/System/Info/Public", json: #"{"unrelated":"json"}"#)
        let validator = ServerValidator(http: stub)

        await assertThrows(AppError.invalidResponse) {
            _ = try await validator.validate(rawURL: "example.com")
        }
    }

    func testInvalidURLThrows() async {
        let validator = ServerValidator(http: StubHTTPClient())
        await assertThrows(AppError.invalidResponse) {
            _ = try await validator.validate(rawURL: "   ")
        }
    }

    private func assertThrows(_ expected: AppError, _ block: () async throws -> Void) async {
        do {
            try await block()
            XCTFail("Expected to throw \(expected)")
        } catch let error as AppError {
            XCTAssertEqual(error, expected)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }
}

// MARK: - View-model behavior

#if canImport(Darwin)
private actor StandardPortHTTP: HTTPClient {
    let responses: [String: String]
    private(set) var requests: [URL] = []

    init(_ responses: [String: String]) {
        self.responses = responses
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        requests.append(baseURL)
        XCTAssertEqual(endpoint.path, "/System/Info/Public")
        XCTAssertEqual(endpoint.redirectPolicy, .doNotFollow)
        XCTAssertTrue(endpoint.headers.isEmpty)
        XCTAssertEqual(endpoint.maximumResponseBytes, 32 * 1024)
        guard let json = responses[baseURL.absoluteString] else { throw AppError.notFound }
        let response = try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(json.utf8), response)
    }
}

final class JellyfinCompatibleDiscoveryTests: XCTestCase {
    private static let oneNeighbor = LANIPv4Interface(
        address: UInt32(0x0A00_0006).bigEndian, netmask: UInt32(0xFFFF_FFFC).bigEndian
    )

    func testUDPAndHTTPOnlyServersOnOneHostMergeDuplicateBonjourResult() async throws {
        let native = MediaServer(id: "primary", name: "Den", baseURL: URL(string: "http://10.0.0.5:8096")!, provider: .jellyfin)
        let direct = try XCTUnwrap(URL(string: "http://10.0.0.5:3000"))
        let advertised = try XCTUnwrap(JellyfinCompatibleDiscovery.endpoint(host: "media.local.", port: 3000))
        let response = #"{"Id":"other","ServerName":"Den","ProductName":"Jellyfin Server","Version":"12.4.0"}"#
        for includeBonjour in [false, true] {
            let http = StandardPortHTTP([direct.absoluteString: response])
            let compatible = JellyfinCompatibleDiscovery.standardPorts(
                for: .jellyfin, interfaces: { [Self.oneNeighbor] }, http: http
            )
            let bonjour = StubHTTPClient()
            bonjour.stub(path: "/System/Info/Public", json: response)
            let scan = JellyfinCompatibleDiscovery(
                sources: [StubDiscovery(servers: [native]), compatible],
                browse: { _ in
                    AsyncStream {
                        if includeBonjour { $0.yield(advertised) }
                        $0.finish()
                    }
                },
                validator: ServerValidator(provider: .jellyfin, http: bonjour)
            )
            var servers: [MediaServer] = []
            for await server in scan.discover(timeout: 2) { servers.append(server) }
            XCTAssertEqual(servers.map(\.id).sorted(), ["other", "primary"])
            let other = try XCTUnwrap(servers.first { $0.id == "other" })
            XCTAssertEqual(other.provider, .jellyfin)
            XCTAssertEqual(other.baseURL.port, 3000)
            if !includeBonjour { XCTAssertEqual(other.baseURL, direct) }
            XCTAssertEqual(bonjour.sentPaths, includeBonjour ? ["/System/Info/Public"] : [])
        }
    }

    func testUnadvertisedNativeAndComposeServersShareAHostAndPreferVerifiedTLS() async throws {
        let jellyfin = #"{"Id":"native","ServerName":"Den","ProductName":"Jellyfin Server"}"#
        let http = StandardPortHTTP([
            "https://10.0.0.5:8920": jellyfin,
            "http://10.0.0.5:8096": jellyfin,
            "http://10.0.0.5:3000": #"{"Id":"unrelated","ServerName":"Den","ProductName":"Emby Server"}"#,
            "http://10.0.0.5:3001": #"{"Id":"compose","ServerName":"Den","ProductName":"Jellyfin Server"}"#
        ])
        let ports = JellyfinCompatibleDiscovery.standardPorts(
            for: .jellyfin, interfaces: { [Self.oneNeighbor, Self.oneNeighbor] }, http: http
        )
        let discovery = JellyfinCompatibleDiscovery(
            sources: [ports], browse: { _ in AsyncStream { $0.finish() } }, validator: ServerValidator()
        )
        var servers: [MediaServer] = []
        for await server in discovery.discover(timeout: 2) { servers.append(server) }
        XCTAssertEqual(servers.map(\.id).sorted(), ["compose", "native"])
        XCTAssertEqual(servers.first { $0.id == "native" }?.baseURL.absoluteString, "https://10.0.0.5:8920")
        XCTAssertEqual(servers.first { $0.id == "compose" }?.baseURL.port, 3001)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 4)
    }

    func testEmbyChecksOnlyItsOwnPortsAndKeepsDistinctServers() async {
        let http = StandardPortHTTP([
            "http://10.0.0.5:8096": #"{"Id":"first","ServerName":"Den","ProductName":"Emby Server"}"#,
            "https://10.0.0.5:8920": #"{"Id":"second","ServerName":"Den","ProductName":"Emby Server"}"#
        ])
        let discovery = JellyfinCompatibleDiscovery.standardPorts(
            for: .emby, interfaces: { [Self.oneNeighbor] }, http: http
        )
        var servers: [MediaServer] = []
        for await server in discovery.discover(timeout: 2) { servers.append(server) }
        XCTAssertEqual(servers.map(\.id).sorted(), ["first", "second"])
        XCTAssertTrue(servers.allSatisfy { $0.provider == .emby })
        let requests = await http.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testJellyfinDiscoveryIgnoresOtherServicesWithoutPingingThem() async {
        for body in [#"{"Id":"other","ServerName":"Den","ProductName":"Emby Server"}"#,
                     #"{"Id":"other","ServerName":"Den"}"#,
                     #"{"Id":" ","ServerName":"Den","ProductName":"Jellyfin Server"}"#,
                     #"{"Id":"other","ProductName":"Jellyfin Server"}"#] {
            let http = StubHTTPClient()
            http.stub(path: "/System/Info/Public", json: body)
            let validator = ServerValidator(provider: .jellyfin, http: http)
            do {
                _ = try await validator.validateDiscoveredServer(URL(string: "http://media.local:3000")!)
                XCTFail("Unverified service accepted")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
            XCTAssertEqual(http.sentPaths, ["/System/Info/Public"])
        }
    }

    func testBonjourOnlyAndDualAdvertisementsYieldOneVerifiedServer() async throws {
        let url = try XCTUnwrap(JellyfinCompatibleDiscovery.endpoint(host: "media.local.", port: 18096))
        let native = MediaServer(id: "srv1", name: "Den", baseURL: URL(string: "http://10.0.0.5:18096")!, provider: .emby)
        for nativeServers in [[], [native]] {
            let http = StubHTTPClient()
            http.stub(path: "/System/Info/Public", json: #"{"Id":"srv1","ServerName":"Den","LocalAddresses":[],"Version":"4.10.2.0"}"#)
            http.stub(path: "/System/Ping", json: "Emby Server")
            let scan = JellyfinCompatibleDiscovery(sources: [StubDiscovery(servers: nativeServers)], browse: { _ in
                AsyncStream { $0.yield(url); $0.yield(url); $0.finish() }
            }, validator: ServerValidator(provider: .emby, http: http))
            var found: [MediaServer] = []
            for await server in scan.discover(timeout: 6) { found.append(server) }
            XCTAssertEqual(found.map(\.id), ["srv1"])
            XCTAssertEqual(found.first?.provider, .emby)
            XCTAssertEqual(found.first?.baseURL.port, 18096)
            if nativeServers.isEmpty { XCTAssertEqual(found.first?.baseURL.absoluteString, "http://media.local:18096") }
            XCTAssertEqual(http.sentPaths, ["/System/Info/Public", "/System/Ping"])
        }
    }

    func testRejectsForeignOrUnidentifiedAdvertiser() async {
        for body in [#"{"Id":"srv1","ServerName":"Den","ProductName":"Jellyfin Server"}"#,
                     #"{"Id":"srv1","ServerName":"Den"}"#, #"{"ServerName":"Den"}"#] {
            let http = StubHTTPClient()
            http.stub(path: "/System/Info/Public", json: body)
            http.stub(path: "/System/Ping", json: "Jellyfin Server")
            let validator = ServerValidator(provider: .emby, http: http)
            do {
                _ = try await validator.validateDiscoveredServer(URL(string: "http://media.local:8096")!)
                XCTFail("Unverified advertiser accepted")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
        }
    }

    func testOnlyLocalSRVTargetsAndKnownSchemesAreProbed() {
        for host in ["media.example.", "localhost", "remote.example/path.local.", "user@media.local.", ".local."] {
            XCTAssertNil(JellyfinCompatibleDiscovery.endpoint(host: host, port: 80))
        }
        XCTAssertNil(JellyfinCompatibleDiscovery.endpoint(host: "media.local.", port: 0))
        func endpoint(advertising field: String) -> URL? {
            let record = Data([UInt8(field.utf8.count)]) + Data(field.utf8)
            return JellyfinCompatibleDiscovery.endpoint(host: "media.local.", port: 8443, txtRecord: record)
        }
        XCTAssertEqual(endpoint(advertising: "Scheme=HTTPS")?.absoluteString, "https://media.local:8443")
        XCTAssertEqual(endpoint(advertising: "other=value")?.scheme, "http")
        for field in ["SCHEME=ftp", "Scheme=", "sChEmE"] {
            XCTAssertNil(endpoint(advertising: field), "A declared but unusable scheme must not fall back to HTTP")
        }
    }

    func testDeadlineStopsPendingBrowseWithoutSuppressingNativeResult() async {
        let stopped = expectation(description: "Browse cancelled")
        let native = MediaServer(id: "srv1", name: "Den", baseURL: URL(string: "http://10.0.0.5:8096")!, provider: .emby)
        let scan = JellyfinCompatibleDiscovery(sources: [StubDiscovery(servers: [native])], browse: { _ in
            AsyncStream { output in output.onTermination = { _ in stopped.fulfill() } }
        }, validator: ServerValidator(provider: .emby))
        var ids = [String]()
        for await server in scan.discover(timeout: 0.2) { ids.append(server.id) }
        XCTAssertEqual(ids, ["srv1"])
        await fulfillment(of: [stopped], timeout: 1)
    }
}
#endif

private final class StubDiscovery: ServerDiscovering, @unchecked Sendable {
    let servers: [MediaServer]
    init(servers: [MediaServer]) { self.servers = servers }
    func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
        AsyncStream { continuation in
            for server in servers { continuation.yield(server) }
            continuation.finish()
        }
    }
}

private final class StubLastServerStore: LastServerStoring, @unchecked Sendable {
    var recentServers: [MediaServer]
    init(lastServer: MediaServer?) { self.recentServers = lastServer.map { [$0] } ?? [] }
}

final class ServerPickerViewModelTests: XCTestCase {
    #if canImport(Darwin)
    @MainActor
    func testLiveJellyfinBonjourPicker() async throws {
        guard let expectedID = ProcessInfo.processInfo.environment["PLOZZ_LIVE_JELLYFIN_DISCOVERY_ID"],
              !expectedID.isEmpty else {
            throw XCTSkip("Requires a local Jellyfin Bonjour service and its expected public ID.")
        }
        let live = JellyfinCompatibleDiscovery.jellyfin()
        let bonjour = JellyfinCompatibleDiscovery(sources: [], browse: live.browse, validator: live.validator)
        let picker = ServerPickerViewModel(discovery: bonjour, store: DiscoveryOnlyServerStore())
        picker.startScan()
        defer { picker.stopScan() }
        await waitUntil({ picker.discoveredServers.contains { $0.id == expectedID } }, timeout: 7)
        let server = try XCTUnwrap(picker.discoveredServers.first { $0.id == expectedID })
        picker.manualURLText = server.baseURL.absoluteString
        let selected = await picker.submitManualURL()
        XCTAssertTrue(selected?.id == expectedID)
    }

    @MainActor
    func testJellyfinPickerKeepsCustomBonjourPortAlongsideNativeServer() async throws {
        let native = server("native", "http://media.local:8096")
        let custom = try XCTUnwrap(JellyfinCompatibleDiscovery.endpoint(host: "media.local.", port: 18096))
        let http = StubHTTPClient()
        http.stub(path: "/System/Info/Public", json: #"{"Id":"second","ServerName":"S","ProductName":"Jellyfin Server"}"#)
        let discovery = JellyfinCompatibleDiscovery(
            sources: [StubDiscovery(servers: [native])],
            browse: { _ in AsyncStream { $0.yield(custom); $0.finish() } },
            validator: ServerValidator(provider: .jellyfin, http: http)
        )
        let vm = ServerPickerViewModel(discovery: discovery, store: DiscoveryOnlyServerStore())
        vm.startScan()
        await waitUntil { vm.phase == .idle }
        XCTAssertEqual(vm.discoveredServers.compactMap(\.baseURL.port).sorted(), [8096, 18096])
        XCTAssertEqual(vm.discoveredServers.first { $0.id == "second" }?.baseURL, custom)
    }
    #endif

    private func server(_ id: String, _ urlString: String, _ name: String = "S") -> MediaServer {
        MediaServer(id: id, name: name, baseURL: URL(string: urlString)!, provider: .jellyfin)
    }

    @MainActor
    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 2) async {
        let start = Date()
        while !condition() && Date().timeIntervalSince(start) < timeout {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @MainActor
    func testDeduplicatesDiscoveredLastServerAndMarksReachable() async {
        let last = server("srv1", "http://10.0.0.5:8096", "Den")
        let store = StubLastServerStore(lastServer: last)
        let discovery = StubDiscovery(servers: [
            server("srv1", "http://10.0.0.5:8096", "Den"),
            server("srv2", "http://10.0.0.6:8096", "Attic"),
        ])
        let stub = StubHTTPClient()
        stub.stub(path: "/System/Info/Public", json: #"{"Id":"srv1","ServerName":"Den"}"#)
        let vm = ServerPickerViewModel(
            discovery: discovery,
            validator: ServerValidator(http: stub),
            store: store
        )

        vm.startScan(timeout: 1)
        await waitUntil { vm.phase == .idle }

        XCTAssertEqual(vm.discoveredServers.map(\.id), ["srv2"], "Saved server must not be listed twice")
        XCTAssertEqual(vm.lastServerReachable, true)
    }

    @MainActor
    func testMarksSavedServerOfflineWhenUnreachableAndUndiscovered() async {
        let last = server("srv1", "http://10.0.0.5:8096", "Den")
        let store = StubLastServerStore(lastServer: last)
        let discovery = StubDiscovery(servers: [])
        let stub = StubHTTPClient()
        stub.error = .serverUnreachable
        let vm = ServerPickerViewModel(
            discovery: discovery,
            validator: ServerValidator(http: stub),
            store: store
        )

        vm.startScan(timeout: 1)
        await waitUntil { vm.lastServerReachable != nil && vm.phase == .idle }

        XCTAssertEqual(vm.lastServerReachable, false)
        XCTAssertTrue(vm.discoveredServers.isEmpty)
    }

    @MainActor
    func testDedupesServersSharingAHostWithoutIds() async {
        let store = StubLastServerStore(lastServer: nil)
        let discovery = StubDiscovery(servers: [
            server("", "http://10.0.0.7:8096"),
            server("", "http://10.0.0.7:8096"),
        ])
        let vm = ServerPickerViewModel(
            discovery: discovery,
            validator: ServerValidator(http: StubHTTPClient()),
            store: store
        )

        vm.startScan(timeout: 1)
        await waitUntil { vm.phase == .idle }

        XCTAssertEqual(vm.discoveredServers.count, 1)
    }

    @MainActor
    func testSignedInServersAreExcludedFromDiscoveredAndRecents() async {
        // A server we already have an account on should surface only in the
        // signed-in group — never duplicated under recents or discovered.
        let known = server("srv1", "http://10.0.0.5:8096", "Den")
        let store = StubLastServerStore(lastServer: known)
        let discovery = StubDiscovery(servers: [
            server("srv1", "http://10.0.0.5:8096", "Den"),
            server("srv2", "http://10.0.0.6:8096", "Attic"),
        ])
        let vm = ServerPickerViewModel(
            discovery: discovery,
            validator: ServerValidator(http: StubHTTPClient()),
            store: store
        )
        vm.setSignedInServers([SignedInServer(server: known, userNames: ["Alice", "Bob"])])

        vm.startScan(timeout: 1)
        await waitUntil { vm.phase == .idle }

        XCTAssertEqual(vm.discoveredServers.map(\.id), ["srv2"], "Signed-in server must not be listed under discovered")
        XCTAssertTrue(vm.recentServers.isEmpty, "Signed-in server must be filtered out of recents")
        XCTAssertEqual(vm.signedInServers.map(\.server.id), ["srv1"])
        XCTAssertEqual(vm.signedInServers.first?.userNames, ["Alice", "Bob"])
    }
}
