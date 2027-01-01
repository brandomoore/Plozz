import CoreModels
import CoreNetworking
import FeatureLiveTVCore
import Foundation
import XCTest
@testable import ProviderIPTV

final class IPTVDiscontinuedChannelTests: XCTestCase {
    private let providerGuide = URL(string: "https://provider.test/xmltv.xml")!
    private let extraGuide = URL(string: "https://extra.test/guide.xml")!
    private let now = Date(timeIntervalSince1970: 1_767_225_600)

    override func setUp() {
        IPTVFixture.state.reset()
    }

    func testCachedDiscontinuedChannelIDsReturnsProviderDeadChannelsAndRespectsExtraGuideRescue() async throws {
        let playlist = """
        #EXTM3U
        #EXTINF:-1 tvg-id="dead.ca" group-title="Canada",CA: Dead Channel
        https://provider.test/dead.ts
        #EXTINF:-1 tvg-id="rescued.ca" group-title="Canada",CA: Rescued Channel
        https://provider.test/rescued.ts
        #EXTINF:-1 tvg-id="live.ca" group-title="Canada",CA: Live Channel
        https://provider.test/live.ts
        """
        IPTVFixture.state.handler = { request in
            switch request.url?.absoluteString {
            case "https://provider.test/list.m3u":
                return (200, ["Content-Type": "audio/x-mpegurl"], Data(playlist.utf8))
            default:
                return (200, ["Content-Type": "application/xml"], Data("<tv/>".utf8))
            }
        }

        let index = StubDiscontinuedGuideIndex(
            discontinuedByURL: [
                providerGuide: ["dead.ca", "rescued.ca"],
                extraGuide: [],
            ],
            programmesByURL: [
                extraGuide: [
                    ServerLiveTVProgramme(
                        id: "extra-1", channelID: "rescued.ca", title: "Live Show",
                        startDate: now, endDate: now.addingTimeInterval(3_600)
                    ),
                ],
            ]
        )

        // Single provider guide: both dead.ca and rescued.ca are reported discontinued.
        let singleCredential = try IPTVCredential(
            mode: .playlist,
            address: XCTUnwrap(URL(string: "https://provider.test/list.m3u")),
            guideURL: providerGuide
        )
        let singleProvider = try await makeProvider(credential: singleCredential, guideIndex: index)
        let singleChannels = try await singleProvider.liveTVChannels()
        let singleDeadID = try XCTUnwrap(singleChannels.first { $0.guideID == "dead.ca" }?.id)
        let singleRescuedID = try XCTUnwrap(singleChannels.first { $0.guideID == "rescued.ca" }?.id)
        let singleDiscontinued = try await singleProvider.cachedDiscontinuedLiveTVChannelIDs(at: now)
        XCTAssertEqual(singleDiscontinued, [singleDeadID, singleRescuedID])

        // With an extra guide that supplies real programmes for rescued.ca: only dead.ca remains discontinued.
        let rescuedCredential = try singleCredential.replacingExtraGuideURLs([extraGuide])
        let rescuedProvider = try await makeProvider(credential: rescuedCredential, guideIndex: index)
        let rescuedChannels = try await rescuedProvider.liveTVChannels()
        let rescuedDeadID = try XCTUnwrap(rescuedChannels.first { $0.guideID == "dead.ca" }?.id)
        let rescuedDiscontinued = try await rescuedProvider.cachedDiscontinuedLiveTVChannelIDs(at: now)
        XCTAssertEqual(rescuedDiscontinued, [rescuedDeadID])
    }

    private func makeProvider(
        credential: IPTVCredential, guideIndex: any IPTVGuideIndexLoading
    ) async throws -> IPTVProvider {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("iptv-discontinued-\(UUID().uuidString)")
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        }
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Guide", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let provider = try IPTVProvider(
            context: .init(
                session: session, accountID: "guide", credentialRevision: .init(),
                localMediaContext: .init(accountID: "guide", profileID: "viewer", profileNamespace: nil)
            ),
            cacheDirectory: root, configuration: IPTVFixture.configuration(),
            guideIndex: guideIndex
        )
        addTeardownBlock { await provider.teardown() }
        return provider
    }
}

private struct StubDiscontinuedGuideIndex: IPTVGuideIndexLoading {
    let discontinuedByURL: [URL: Set<String>]
    let programmesByURL: [URL: [ServerLiveTVProgramme]]

    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme] { [] }

    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        guard let templates = programmesByURL[url] else { return nil }
        let byGuideID = Dictionary(uniqueKeysWithValues: channels.compactMap { ch in ch.guideID.map { ($0, ch.id) } })
        return templates.compactMap { template in
            guard let mappedID = byGuideID[template.channelID] else { return nil }
            return ServerLiveTVProgramme(
                id: template.id, channelID: mappedID, title: template.title,
                subtitle: template.subtitle, overview: template.overview,
                startDate: template.startDate, endDate: template.endDate
            )
        }
    }

    func cachedDiscontinuedChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String> {
        let guideIDs = discontinuedByURL[url] ?? []
        return Set(channels.compactMap { channel in
            guard let guideID = channel.guideID, guideIDs.contains(guideID) else { return nil }
            return channel.id
        })
    }

    func cachedAiringChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String>? {
        let airing = Set((programmesByURL[url] ?? []).map(\.channelID))
        return Set(channels.filter { $0.guideID.map(airing.contains) == true }.map(\.id))
    }

    func invalidate() async {}
    func cancel() async {}
}
