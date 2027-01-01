import CoreModels
import CoreNetworking
@testable import FeatureLiveTVCore
import Foundation
import IPTVGuideRuntime
@testable import ProviderIPTV
import Synchronization
import XCTest

/// Concurrency, refresh, suspension, and zero-write guarantees for saved XMLTV guide reads
/// through the real `IPTVProvider`, `IPTVClient`, `IPTVAccountGuideIndex`, `LiveTVGuideIndex`,
/// `LiveTVIndexedCache`, `LiveTVImportModel`, and `LiveTVModel`.
@MainActor
final class IPTVSavedGuideConcurrencyTests: XCTestCase {
    private static let interval: TimeInterval = 3_600
    private static let providerAddress = URL(string: "https://provider.test/prefix")!
    private static let extraGuideURL = URL(string: "https://cdn.test/extra.xml")!

    private static let providerValidator = "\"provider-v1\""
    private static let extraValidatorV1 = "\"extra-v1\""
    private static let extraValidatorV2 = "\"extra-v2\""

    override func tearDown() {
        IPTVFixture.state.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    private final class MemorySecrets: SecureStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func setString(_ value: String, for key: String) throws { lock.withLock { values[key] = value } }
        func string(for key: String) -> String? { lock.withLock { values[key] } }
        func readString(for key: String) throws -> String? { string(for: key) }
        func removeValue(for key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
    }

    private struct LineupStream: Sendable {
        let id: Int
        let name: String
        let guideID: String

        var json: String {
            #"{"stream_id":\#(id),"name":"\#(name)","epg_channel_id":"\#(guideID)","category_id":"1"}"#
        }
    }

    private final class FixtureControl: Sendable {
        let lineup: Mutex<[LineupStream]>
        let providerXML: Data
        let extraXML: Mutex<Data>
        let extraValidator: Mutex<String>
        let rejectXMLTV: Mutex<Bool>
        let lineupGate: Mutex<Gate?>

        struct Gate: Sendable {
            let entered: DispatchSemaphore
            let release: DispatchSemaphore
        }

        init(
            lineup: [LineupStream],
            providerXML: Data,
            extraXML: Data,
            extraValidator: String = IPTVSavedGuideConcurrencyTests.extraValidatorV1
        ) {
            self.lineup = Mutex(lineup)
            self.providerXML = providerXML
            self.extraXML = Mutex(extraXML)
            self.extraValidator = Mutex(extraValidator)
            self.rejectXMLTV = Mutex(false)
            self.lineupGate = Mutex(nil)
        }
    }

    private static let defaultLineup: [LineupStream] = [
        .init(id: 10, name: "News", guideID: "news"),
        .init(id: 11, name: "Sports", guideID: "sports"),
    ]

    private static func xmltvStamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMddHHmmss"
        return format.string(from: date) + " +0000"
    }

    private static func hourlyXMLTV(around base: Date, stations: [(guideID: String, title: String)]) -> Data {
        var document = #"<?xml version="1.0"?><tv>"#
        for station in stations {
            document += #"<channel id="\#(station.guideID)"><display-name>\#(station.title)</display-name></channel>"#
        }
        for station in stations {
            for hour in -1..<30 {
                let start = xmltvStamp(base.addingTimeInterval(TimeInterval(hour) * 3_600))
                let end = xmltvStamp(base.addingTimeInterval(TimeInterval(hour + 1) * 3_600))
                document += #"<programme start="\#(start)" stop="\#(end)" channel="\#(station.guideID)">"#
                document += "<title>\(station.title) \(hour)</title></programme>"
            }
        }
        return Data((document + "</tv>").utf8)
    }

    private static func minuteXMLTV(
        startingAt base: Date, guideID: String, titlePrefix: String, count: Int
    ) -> Data {
        var document = #"<?xml version="1.0"?><tv>"#
        document += #"<channel id="\#(guideID)"><display-name>\#(titlePrefix)</display-name></channel>"#
        for index in 0..<count {
            let start = xmltvStamp(base.addingTimeInterval(TimeInterval(index) * 60))
            let end = xmltvStamp(base.addingTimeInterval(TimeInterval(index + 1) * 60))
            document += #"<programme start="\#(start)" stop="\#(end)" channel="\#(guideID)">"#
            document += "<title>\(titlePrefix) \(index)</title></programme>"
        }
        return Data((document + "</tv>").utf8)
    }

    private static func installHandler(control: FixtureControl) {
        IPTVFixture.state.handler = { request in
            let url = request.url
            let query = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
            let action = query?.first { $0.name == "action" }?.value
            if url == Self.extraGuideURL {
                if control.rejectXMLTV.withLock({ $0 }) { return (500, [:], Data()) }
                let validator = control.extraValidator.withLock { $0 }
                let headers = ["ETag": validator, "Cache-Control": "max-age=3600"]
                if request.value(forHTTPHeaderField: "If-None-Match") == validator {
                    return (304, headers, Data())
                }
                return (200, headers, control.extraXML.withLock { $0 })
            }
            if url?.path == "/prefix/xmltv.php" {
                if control.rejectXMLTV.withLock({ $0 }) { return (500, [:], Data()) }
                let headers = ["ETag": Self.providerValidator, "Cache-Control": "max-age=3600"]
                if request.value(forHTTPHeaderField: "If-None-Match") == Self.providerValidator {
                    return (304, headers, Data())
                }
                return (200, headers, control.providerXML)
            }
            guard query?.first(where: { $0.name == "username" })?.value == "fixture-user",
                  query?.first(where: { $0.name == "password" })?.value == "fixture-password" else {
                return (401, [:], Data())
            }
            switch action {
            case nil:
                return (200, [:], Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8","ts"]}}"#.utf8))
            case "get_live_categories", "get_vod_categories", "get_series_categories":
                return (200, [:], Data(#"[{"category_id":"1","category_name":"General"}]"#.utf8))
            case "get_live_streams":
                if let gate = control.lineupGate.withLock({ $0 }) {
                    gate.entered.signal()
                    _ = gate.release.wait(timeout: .now() + 10)
                }
                let body = "[" + control.lineup.withLock { $0 }.map(\.json).joined(separator: ",") + "]"
                return (200, [:], Data(body.utf8))
            case "get_vod_streams":
                return (200, [:], Data("[]".utf8))
            case "get_series":
                return (200, [:], Data("[]".utf8))
            case "get_simple_data_table":
                return (200, [:], Data(#"{"epg_listings":[]}"#.utf8))
            default:
                return (404, [:], Data())
            }
        }
    }

    private struct Harness {
        let root: URL
        let cache: LiveTVIndexedCache
        let accountGuide: IPTVAccountGuideIndex
        let provider: IPTVProvider
        let defaultsSuite: String
    }

    private func makeHarness(
        base: Date,
        includeExtraGuide: Bool,
        control: FixtureControl
    ) async throws -> Harness {
        Self.installHandler(control: control)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let indexDirectory = root.appendingPathComponent("saved-index", isDirectory: true)
        try FileManager.default.createDirectory(at: indexDirectory, withIntermediateDirectories: true)
        let defaultsSuite = "com.plozz.tests.saved-guide.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        let settings = LiveTVViewSettingsStore(defaults: defaults, namespace: "viewer")
        let cache = LiveTVIndexedCache(
            url: indexDirectory.appendingPathComponent("guide.sqlite"),
            namespace: "saved-guide-concurrency",
            authorizationScope: "account-xmltv-v1",
            secureStore: MemorySecrets()
        )
        let index = LiveTVGuideIndex(
            cache: cache,
            preferredLanguage: nil,
            clock: { base },
            updateInterval: { Self.interval }
        )
        let accountGuide = IPTVAccountGuideIndex(index: index, settings: settings)
        let credential = try IPTVCredential(
            mode: .xtream,
            address: Self.providerAddress,
            username: "fixture-user",
            password: "fixture-password",
            extraGuideURLs: includeExtraGuide ? [Self.extraGuideURL] : []
        )
        let session = try await IPTVProvider.signIn(
            credential: credential,
            name: "Concurrency Fixture",
            deviceID: "fixture",
            cacheDirectory: root,
            configuration: IPTVFixture.configuration()
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session,
                accountID: "concurrency-account",
                credentialRevision: .init(),
                localMediaContext: .init(
                    accountID: "concurrency-account",
                    profileID: "viewer",
                    profileNamespace: nil
                )
            ),
            cacheDirectory: root,
            configuration: IPTVFixture.configuration(),
            guideIndex: accountGuide
        )
        addTeardownBlock { [defaultsSuite] in
            await cache.setGuideImportProgressForTesting(nil)
            await provider.setBeforeLiveLineupReadForTesting(nil)
            await provider.teardown()
            await accountGuide.cancel()
            UserDefaults(suiteName: defaultsSuite)?.removePersistentDomain(forName: defaultsSuite)
            try? FileManager.default.removeItem(at: root)
        }
        return Harness(
            root: root,
            cache: cache,
            accountGuide: accountGuide,
            provider: provider,
            defaultsSuite: defaultsSuite
        )
    }

    private func xmltvRequestCount(since index: Int = 0) -> Int {
        IPTVFixture.state.requests.dropFirst(index).filter {
            $0.url?.path == "/prefix/xmltv.php" || $0.url == Self.extraGuideURL
        }.count
    }

    /// Awaits `cachedLiveTVGuide` within `timeout` seconds while a gate is held so a blocked read
    /// fails promptly instead of hanging the test runner.
    private func readCachedGuideBeforeTimeout(
        provider: IPTVProvider,
        channelIDs: [String],
        from: Date,
        to: Date,
        timeout: TimeInterval = 3,
        description: String,
        releaseOnCleanup: @escaping @Sendable () -> Void
    ) async -> [ServerLiveTVProgramme]? {
        let finished = expectation(description: description)
        let box = Mutex<[ServerLiveTVProgramme]?>(nil)
        let task = Task {
            let rows = try? await provider.cachedLiveTVGuide(channelIDs: channelIDs, from: from, to: to)
            box.withLock { $0 = rows }
            finished.fulfill()
        }
        let result = await XCTWaiter.fulfillment(of: [finished], timeout: timeout)
        if result != .completed {
            releaseOnCleanup()
            task.cancel()
            XCTFail("\(description) did not complete within \(timeout)s while gate was held")
            _ = await task.value
            return nil
        }
        _ = await task.value
        return box.withLock { $0 }
    }

    private func waitForSemaphore(
        _ semaphore: DispatchSemaphore,
        timeout: TimeInterval = 5,
        description: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async -> Bool {
        let arrived = await Task.detached(priority: .userInitiated) {
            semaphore.wait(timeout: .now() + timeout) == .success
        }.value
        XCTAssertTrue(arrived, description, file: file, line: line)
        return arrived
    }

    // MARK: - Tests

    func testSavedListingsReturnWhileLineupReadIsHeldWarmAndAfterIdleSuspension() async throws {
        let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let window = (from: base, to: base.addingTimeInterval(3 * 3_600))
        let control = FixtureControl(
            lineup: Self.defaultLineup,
            providerXML: Self.hourlyXMLTV(around: base, stations: [("news", "News")]),
            extraXML: Self.hourlyXMLTV(around: base, stations: [("sports", "Sports")])
        )
        let harness = try await makeHarness(base: base, includeExtraGuide: true, control: control)
        let provider = harness.provider

        // Seed both the extra guide (live:11) and provider XMLTV guide (live:10).
        let seeded = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(seeded.map(\.channelID)), Set(["live:10", "live:11"]))

        // Warm path: hold liveTVChannels() inside committedLiveChannels() before releasing.
        let warmEntered = DispatchSemaphore(value: 0)
        let warmRelease = DispatchSemaphore(value: 0)
        defer { warmRelease.signal() }
        await provider.setBeforeLiveLineupReadForTesting {
            warmEntered.signal()
            _ = warmRelease.wait(timeout: .now() + 10)
        }
        let warmChannelsTask = Task { try await provider.liveTVChannels() }
        let warmDidEnter = await waitForSemaphore(warmEntered, description: "Warm lineup read entered gate")
        XCTAssertTrue(warmDidEnter)

        let warmRequestsBefore = IPTVFixture.state.requests.count
        let warmCached = await readCachedGuideBeforeTimeout(
            provider: provider,
            channelIDs: ["live:10", "live:11"],
            from: window.from,
            to: window.to,
            description: "Warm cachedLiveTVGuide returns while lineup read is held",
            releaseOnCleanup: { warmRelease.signal() }
        )
        XCTAssertEqual(Set(warmCached?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))
        XCTAssertEqual(IPTVFixture.state.requests.count, warmRequestsBefore, "Warm cached read makes zero HTTP requests")

        warmRelease.signal()
        _ = try await warmChannelsTask.value
        await provider.setBeforeLiveLineupReadForTesting(nil)

        // Idle suspension path: clear in-memory caches and close catalog, then repeat the held gate check.
        await provider.simulateIdleSuspensionForTesting()

        let suspendedEntered = DispatchSemaphore(value: 0)
        let suspendedRelease = DispatchSemaphore(value: 0)
        defer { suspendedRelease.signal() }
        await provider.setBeforeLiveLineupReadForTesting {
            suspendedEntered.signal()
            _ = suspendedRelease.wait(timeout: .now() + 10)
        }
        let suspendedChannelsTask = Task { try await provider.liveTVChannels() }
        let suspendedDidEnter = await waitForSemaphore(
            suspendedEntered, description: "Post-suspension lineup read entered gate"
        )
        XCTAssertTrue(suspendedDidEnter)

        let suspendedRequestsBefore = IPTVFixture.state.requests.count
        let suspendedCached = await readCachedGuideBeforeTimeout(
            provider: provider,
            channelIDs: ["live:10", "live:11"],
            from: window.from,
            to: window.to,
            description: "Post-suspension cachedLiveTVGuide returns while lineup read is held",
            releaseOnCleanup: { suspendedRelease.signal() }
        )
        XCTAssertEqual(Set(suspendedCached?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))
        XCTAssertEqual(
            IPTVFixture.state.requests.count, suspendedRequestsBefore,
            "Post-suspension cached read makes zero HTTP requests"
        )

        suspendedRelease.signal()
        _ = try await suspendedChannelsTask.value
    }

    func testSavedListingsReturnDuringAndAfterChangedListRefresh() async throws {
        let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let window = (from: base, to: base.addingTimeInterval(3 * 3_600))
        let control = FixtureControl(
            lineup: Self.defaultLineup,
            providerXML: Self.hourlyXMLTV(
                around: base,
                stations: [("news", "News"), ("sports", "Sports"), ("cinema", "Cinema")]
            ),
            extraXML: Data()
        )
        let harness = try await makeHarness(base: base, includeExtraGuide: false, control: control)
        let provider = harness.provider

        let seeded = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(seeded.map(\.channelID)), Set(["live:10", "live:11"]))

        // Mutate the server lineup to add live:12 and rename live:10, changing both live-revision and XMLTV projection.
        let gate = FixtureControl.Gate(entered: DispatchSemaphore(value: 0), release: DispatchSemaphore(value: 0))
        defer {
            control.lineupGate.withLock { $0 = nil }
            gate.release.signal()
        }
        control.lineup.withLock {
            $0 = [
                .init(id: 10, name: "News HD", guideID: "news"),
                .init(id: 11, name: "Sports", guideID: "sports"),
                .init(id: 12, name: "Cinema", guideID: "cinema"),
            ]
        }
        control.rejectXMLTV.withLock { $0 = true }
        control.lineupGate.withLock { $0 = gate }

        let refreshTask = Task { try await provider.refreshLiveTVAvailability() }
        let didEnter = await waitForSemaphore(gate.entered, description: "Lineup refresh entered get_live_streams gate")
        XCTAssertTrue(didEnter)

        let duringXMLTVBefore = xmltvRequestCount()
        let duringCached = await readCachedGuideBeforeTimeout(
            provider: provider,
            channelIDs: ["live:10", "live:11"],
            from: window.from,
            to: window.to,
            description: "cachedLiveTVGuide returns saved listings while changed-list refresh is held",
            releaseOnCleanup: { gate.release.signal() }
        )
        XCTAssertEqual(Set(duringCached?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))
        XCTAssertEqual(xmltvRequestCount(), duringXMLTVBefore, "No XMLTV request during held refresh")

        control.lineupGate.withLock { $0 = nil }
        gate.release.signal()
        _ = try await refreshTask.value

        let refreshedChannels = try await provider.liveTVChannels()
        XCTAssertEqual(refreshedChannels.count, 3)

        // Immediately after commit, saved listings for unchanged channels still answer with zero XMLTV HTTP requests.
        let afterCommitXMLTVBefore = xmltvRequestCount()
        let afterCommitCached = try await provider.cachedLiveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(afterCommitCached?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))
        XCTAssertEqual(xmltvRequestCount(), afterCommitXMLTVBefore, "Zero XMLTV requests for saved-listing read after commit")

        // The live guide path must still detect the changed projection and fetch/re-index XMLTV for the new channel.
        control.rejectXMLTV.withLock { $0 = false }
        let liveXMLTVBefore = xmltvRequestCount()
        let newChannelRows = try await provider.liveTVGuide(
            channelIDs: ["live:12"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(newChannelRows.map(\.channelID)), Set(["live:12"]))
        XCTAssertEqual(xmltvRequestCount(), liveXMLTVBefore + 1, "Changed projection still fetches and re-indexes XMLTV")
    }

    func testSavedListingsReturnDuringForcedRefreshWhileAuthRevocationStillBlocks() async throws {
        let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let window = (from: base, to: base.addingTimeInterval(3 * 3_600))
        let control = FixtureControl(
            lineup: Self.defaultLineup,
            providerXML: Self.hourlyXMLTV(around: base, stations: [("news", "News"), ("sports", "Sports")]),
            extraXML: Data()
        )
        let harness = try await makeHarness(base: base, includeExtraGuide: false, control: control)
        let provider = harness.provider

        // Seed the saved XMLTV index.
        let seeded = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(seeded.map(\.channelID)), Set(["live:10", "live:11"]))

        let server = LiveTVServerSource(id: "iptv-source", name: "Concurrency Fixture", accountID: "concurrency-account")
        let imports = LiveTVImportModel(
            configuration: .init(servers: [server]),
            serverProviderResolver: { _ in
                LiveTVAuthorizedServerProvider(
                    accountID: "concurrency-account",
                    authorizationID: "auth-1",
                    kind: .iptv,
                    provider: provider,
                    viewerScopeID: "viewer"
                )
            }
        )
        let model = LiveTVModel(now: base, channels: [])
        await imports.reload(into: model, forceServerRefresh: false, warmServerGuides: false)

        let newsChannelID = try XCTUnwrap(model.channels.first { $0.name == "News" }?.id)
        let sportsChannelID = try XCTUnwrap(model.channels.first { $0.name == "Sports" }?.id)

        // Load only live:10 into the model so live:11 exercises an unloaded channel during forced refresh.
        await imports.preloadCachedServerGuides(channelIDs: [newsChannelID], from: window.from, to: window.to, into: model)
        XCTAssertFalse(model.programs(for: newsChannelID, from: window.from, hours: 3).isEmpty)
        XCTAssertTrue(model.programs(for: sportsChannelID, from: window.from, hours: 3).isEmpty)

        let gate = FixtureControl.Gate(entered: DispatchSemaphore(value: 0), release: DispatchSemaphore(value: 0))
        defer {
            control.lineupGate.withLock { $0 = nil }
            gate.release.signal()
        }
        control.lineupGate.withLock { $0 = gate }

        let reloadTask = Task {
            await imports.reload(into: model, forceServerRefresh: true, warmServerGuides: false)
        }
        let didEnter = await waitForSemaphore(gate.entered, description: "Forced reload entered get_live_streams gate")
        XCTAssertTrue(didEnter)

        XCTAssertFalse(
            model.programs(for: newsChannelID, from: window.from, hours: 3).isEmpty,
            "Already-shown rows must remain populated while a forced refresh is in flight"
        )
        let duringSports = await readCachedGuideBeforeTimeout(
            provider: provider,
            channelIDs: ["live:11"],
            from: window.from,
            to: window.to,
            description: "Unloaded channel returns saved listings while forced refresh is held",
            releaseOnCleanup: { gate.release.signal() }
        )
        XCTAssertEqual(Set(duringSports?.map(\.channelID) ?? []), Set(["live:11"]))

        control.lineupGate.withLock { $0 = nil }
        gate.release.signal()
        _ = await reloadTask.value

        // Auth revocation must still block saved guide reads immediately.
        await provider.invalidateLiveTVGuideCache()
        let afterRevocation = try await provider.cachedLiveTVGuide(
            channelIDs: ["live:10"], from: window.from, to: window.to
        )
        XCTAssertNil(afterRevocation, "Auth revocation must continue to block cachedLiveTVGuide")
    }

    func testSavedListingsReturnWhileGuideImportRunsAndRevalidatingOneGuideKeepsOtherWarm() async throws {
        let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let window = (from: base, to: base.addingTimeInterval(3 * 3_600))
        let control = FixtureControl(
            lineup: Self.defaultLineup,
            providerXML: Self.hourlyXMLTV(around: base, stations: [("news", "News")]),
            extraXML: Self.hourlyXMLTV(around: base, stations: [("sports", "Sports")]),
            extraValidator: Self.extraValidatorV1
        )
        let harness = try await makeHarness(base: base, includeExtraGuide: true, control: control)
        let provider = harness.provider
        let cache = harness.cache
        let index = harness.accountGuide.index

        // Seed and warm both guides.
        let seeded = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(seeded.map(\.channelID)), Set(["live:10", "live:11"]))

        let warmed = try await provider.cachedLiveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(warmed?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))
        let decodesBeforeWarmRepeat = await cache.guideDocumentDecodesForTesting
        let warmedAgain = try await provider.cachedLiveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(warmedAgain?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))
        let decodesAfterWarmRepeat = await cache.guideDocumentDecodesForTesting
        XCTAssertEqual(decodesAfterWarmRepeat, decodesBeforeWarmRepeat, "Both guides should already be warm")

        let newsGuideChannel = LiveTVChannel(
            id: "live:10", number: 0, name: "News", category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", guideID: "news", guideName: nil, country: nil, groups: ["General"]
        )
        let sportsGuideChannel = LiveTVChannel(
            id: "live:11", number: 0, name: "Sports", category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", guideID: "sports", guideName: nil, country: nil, groups: ["General"]
        )
        let fullCatalog = [newsGuideChannel, sportsGuideChannel]

        // Part 1: 304 Not Modified manual revalidation of the extra guide must keep the provider guide warm.
        _ = try await index.refreshSaved(
            from: Self.extraGuideURL,
            catalog: { fullCatalog },
            trigger: .manual,
            revalidate: { previous in
                let response = try XCTUnwrap(HTTPURLResponse(
                    url: Self.extraGuideURL,
                    statusCode: 304,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["ETag": Self.extraValidatorV1, "Cache-Control": "max-age=3600"]
                ))
                return .notModified(try XMLTVGuideCacheMetadata(response: response, previous: previous, now: base))
            }
        )
        let decodesAfterRevalidate = await cache.guideDocumentDecodesForTesting
        let providerReadAfterRevalidate = try await provider.cachedLiveTVGuide(
            channelIDs: ["live:10"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(providerReadAfterRevalidate?.map(\.channelID) ?? []), Set(["live:10"]))
        let decodesAfterProviderRead = await cache.guideDocumentDecodesForTesting
        XCTAssertEqual(
            decodesAfterProviderRead, decodesAfterRevalidate,
            "Revalidating the extra guide must not force re-decoding the untouched provider guide"
        )

        // Part 2: saved listings must remain readable while a >= 1,000-programme guide import is held mid-transaction.
        let importEntered = DispatchSemaphore(value: 0)
        let importRelease = DispatchSemaphore(value: 0)
        defer { importRelease.signal() }
        await cache.setGuideImportProgressForTesting { count in
            if count == 1_000 {
                importEntered.signal()
                _ = importRelease.wait(timeout: .now() + 10)
            }
        }
        let replacementExtra = Self.minuteXMLTV(startingAt: base, guideID: "sports", titlePrefix: "Live Match", count: 1_050)
        let importTask = Task {
            try await index.refreshSaved(
                from: Self.extraGuideURL,
                catalog: { fullCatalog },
                trigger: .manual,
                revalidate: { previous in
                    let response = try XCTUnwrap(HTTPURLResponse(
                        url: Self.extraGuideURL,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["ETag": Self.extraValidatorV2, "Cache-Control": "max-age=3600"]
                    ))
                    let metadata = try XMLTVGuideCacheMetadata(response: response, previous: previous, now: base)
                    return .document(XMLTVDownloadedDocument(
                        data: replacementExtra, expiresAt: metadata.expiresAt, permitsPersistence: true,
                        cacheMetadata: metadata
                    ))
                }
            )
        }
        let importDidEnter = await waitForSemaphore(
            importEntered, description: "Guide import staged 1,000 programmes and reached progress gate"
        )
        XCTAssertTrue(importDidEnter)

        let duringImport = await readCachedGuideBeforeTimeout(
            provider: provider,
            channelIDs: ["live:10", "live:11"],
            from: window.from,
            to: window.to,
            description: "cachedLiveTVGuide returns saved listings while guide import is held",
            releaseOnCleanup: { importRelease.signal() }
        )
        XCTAssertEqual(Set(duringImport?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))

        importRelease.signal()
        _ = try await importTask.value
        await cache.setGuideImportProgressForTesting(nil)
    }

    func testSavedListingsReadWritesZeroStorageBytesAndMakesZeroProviderRequests() async throws {
        let base = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let window = (from: base, to: base.addingTimeInterval(3 * 3_600))
        let control = FixtureControl(
            lineup: Self.defaultLineup,
            providerXML: Self.hourlyXMLTV(around: base, stations: [("news", "News")]),
            extraXML: Self.hourlyXMLTV(around: base, stations: [("sports", "Sports")])
        )
        let harness = try await makeHarness(base: base, includeExtraGuide: true, control: control)
        let provider = harness.provider
        let cache = harness.cache

        let seeded = try await provider.liveTVGuide(
            channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
        )
        XCTAssertEqual(Set(seeded.map(\.channelID)), Set(["live:10", "live:11"]))

        let requestsBefore = IPTVFixture.state.requests.count
        _ = try await cache.takeBytesWrittenForTesting()

        for _ in 0..<3 {
            let rows = try await provider.cachedLiveTVGuide(
                channelIDs: ["live:10", "live:11"], from: window.from, to: window.to
            )
            XCTAssertEqual(Set(rows?.map(\.channelID) ?? []), Set(["live:10", "live:11"]))
        }

        XCTAssertEqual(IPTVFixture.state.requests.count, requestsBefore, "Saved guide reads must make zero HTTP requests")
        let bytesWritten = try await cache.takeBytesWrittenForTesting()
        XCTAssertEqual(bytesWritten, 0, "Saved guide reads must write zero storage bytes")
    }
}
