import CoreModels
import FeatureLiveTVCore
import Foundation
import IPTVGuideRuntime
import XCTest
@testable import ProviderIPTV

/// A row one guide only has "no longer available" notices for stays listed while another saved guide has a real
/// programme on any feed of the same channel. Read through the real provider and saved guide index.
final class IPTVHiddenFeedTests: XCTestCase {
    private static let notices = URL(string: "https://cdn.test/notices.xml")!
    private static let feeds = URL(string: "https://cdn.test/feeds.xml")!
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    private static let rows = ["CA: EXAMPLE HD", "CA: EXAMPLE FHD", "CA: EXAMPLE JUNIOR", "CA: CLOSED"]

    override func setUp() {
        IPTVFixture.state.reset()
    }

    func testRegionalFeedsKeepRowsThatNameNoRegion() async throws {
        let result = try await closures(feeds: ["East", "West"])
        XCTAssertEqual(result.closed, ["CA: CLOSED", "CA: EXAMPLE JUNIOR"])
    }

    /// The listings rules give a plain row no `@West` schedule, but the channel exists.
    func testAShiftedFeedAloneKeepsRowsAndGivesThemNoListings() async throws {
        let result = try await closures(feeds: ["West"])
        XCTAssertEqual(result.closed, ["CA: CLOSED", "CA: EXAMPLE JUNIOR"])
        XCTAssertFalse(result.listed.contains { $0.hasPrefix("CA: EXAMPLE HD|West") })
        XCTAssertFalse(result.listed.contains { $0.hasPrefix("CA: EXAMPLE FHD|West") })
    }

    /// A guide saved days ago still says which channels exist.
    func testAnOlderSavedGuideStillKeepsItsChannels() async throws {
        let result = try await closures(feeds: ["East", "West"], savedDaysAgo: 6)
        XCTAssertEqual(result.closed, ["CA: CLOSED", "CA: EXAMPLE JUNIOR"])
    }

    func testAGuideThatCannotBeReadHidesNothing() async throws {
        let result = try await closures(feeds: nil)
        XCTAssertEqual(result.closed, [])
    }

    func testChannelsNoGuideAirsStayHidden() async throws {
        let result = try await closures(feeds: [])
        XCTAssertEqual(result.closed, Set(Self.rows))
    }

    /// Row names hidden, and `row|programme title` for every saved listing. `feeds` nil: that guide fails to download.
    private func closures(
        feeds: [String]?, savedDaysAgo: Double = 0
    ) async throws -> (closed: Set<String>, listed: [String]) {
        let playlist = """
        #EXTM3U
        #EXTINF:-1 tvg-id="Example.ca" group-title="Canada",CA: EXAMPLE HD
        https://provider.test/1.ts
        #EXTINF:-1 group-title="Canada",CA: EXAMPLE FHD
        https://provider.test/2.ts
        #EXTINF:-1 group-title="Canada",CA: EXAMPLE JUNIOR
        https://provider.test/3.ts
        #EXTINF:-1 tvg-id="Closed.ca" group-title="Canada",CA: CLOSED
        https://provider.test/4.ts
        #EXTINF:-1 group-title="Canada",CA: UNLISTED
        https://provider.test/5.ts
        """
        let built = now.addingTimeInterval(-savedDaysAgo * 86_400)
        let notices = xmltv(
            [("Example.ca", "Example"), ("ExampleJunior.ca", "Example Junior"), ("Closed.ca", "Closed")],
            title: { _ in "Channel No Longer Available" }, from: built
        )
        // Something else airs, so an empty list of feeds is still a readable guide.
        let real = feeds.map { feeds in
            xmltv(feeds.map { ("Example.ca@\($0)", "Example \($0)") } + [("Other.ca", "Other")],
                  title: { $0.split(separator: "@").last.map(String.init) ?? $0 }, from: built)
        }
        IPTVFixture.state.handler = { request in
            switch request.url {
            case Self.notices: return (200, ["Content-Type": "application/xml"], notices)
            case Self.feeds:
                return real.map { (200, ["Content-Type": "application/xml"], $0) } ?? (404, [:], Data())
            default: return (200, ["Content-Type": "audio/x-mpegurl"], Data(playlist.utf8))
            }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("iptv-feeds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .playlist, address: XCTUnwrap(URL(string: "https://provider.test/list.m3u"))
        ).replacingExtraGuideURLs([Self.notices, Self.feeds])
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Guide", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let clock = now
        let index = LiveTVGuideIndex(
            cache: LiveTVIndexedCache(
                url: root.appendingPathComponent("guide.sqlite"), namespace: "feeds",
                authorizationScope: "account-xmltv-v1", secureStore: FeedSecrets()
            ),
            preferredLanguage: nil, clock: { clock }, updateInterval: { nil }
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "guide", credentialRevision: .init(),
                localMediaContext: .init(accountID: "guide", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration(),
            guideIndex: IPTVAccountGuideIndex(index: index, settings: LiveTVViewSettingsStore(namespace: nil))
        )
        addTeardownBlock { await provider.teardown() }
        let channels = try await provider.liveTVChannels()
        let names = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0.name) })
        _ = try? await provider.liveTVGuide(
            channelIDs: channels.map(\.id), from: built, to: built.addingTimeInterval(3_600)
        )
        let listings = try await provider.cachedLiveTVGuide(
            channelIDs: channels.map(\.id), from: built, to: built.addingTimeInterval(3_600)
        ) ?? []
        XCTAssertFalse(listings.isEmpty, "The guides were saved.")
        let closed = try await provider.cachedDiscontinuedLiveTVChannelIDs(at: now)
        return (
            Set(closed.compactMap { names[$0] }),
            listings.map { "\(names[$0.channelID] ?? "")|\($0.title)" }
        )
    }

    private func xmltv(_ stations: [(String, String)], title: (String) -> String, from: Date) -> Data {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "yyyyMMddHHmmss '+0000'"
        // Six and a half days of programmes, as a week's guide holds.
        let start = stamp.string(from: from.addingTimeInterval(-600))
        let stop = stamp.string(from: from.addingTimeInterval(6.5 * 86_400))
        let channels = stations.map { "<channel id=\"\($0.0)\"><display-name>\($0.1)</display-name></channel>" }
        let programmes = stations.map {
            "<programme channel=\"\($0.0)\" start=\"\(start)\" stop=\"\(stop)\"><title>\(title($0.0))</title></programme>"
        }
        return Data("<tv>\((channels + programmes).joined())</tv>".utf8)
    }
}

private final class FeedSecrets: SecureStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func setString(_ value: String, for key: String) throws { lock.withLock { values[key] = value } }
    func string(for key: String) -> String? { lock.withLock { values[key] } }
    func readString(for key: String) throws -> String? { string(for: key) }
    func removeValue(for key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}
