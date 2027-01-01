import CoreModels
import CoreNetworking
import CoreSecureStore
import CryptoKit
import FeatureLiveTVCore
import Foundation
import ProviderIPTV

public struct IPTVAccountGuideIndex: IPTVGuideIndexLoading {
    public let index: LiveTVGuideIndex
    private let settings: LiveTVViewSettingsStore
    public var updateInterval: TimeInterval? { settings.load().guideUpdateInterval.seconds }

    public init(context: ProviderResolutionContext) throws {
        guard let local = context.localMediaContext else {
            throw ProviderResolutionError.localMediaContextRequired(.iptv)
        }
        let identity = try JSONEncoder().encode([
            "account-xmltv-v1", context.accountID, context.credentialRevision.rawValue.uuidString,
            local.profileID, local.profileNamespace
        ])
        let scope = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        let settings = LiveTVViewSettingsStore(namespace: local.profileNamespace)
        self.settings = settings
        index = LiveTVGuideIndex(
            cache: LiveTVIndexedCache(
                url: try LiveTVIndexedCache.defaultURL(namespace: scope, authorizationScope: "account-xmltv-v1"),
                namespace: scope, authorizationScope: "account-xmltv-v1",
                secureStore: LiveTVSourceStorage.catalogSecrets()
            ),
            updateInterval: { settings.load().guideUpdateInterval.seconds }
        )
    }

    #if DEBUG
    public init(index: LiveTVGuideIndex, settings: LiveTVViewSettingsStore) {
        self.index = index
        self.settings = settings
    }
    #endif

    public func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme] {
        let lineup = try await catalog()
        return try await programmes(url: url, channels: channels, from: from, to: to, trustsGuideIDs: trustsGuideIDs,
                                    catalogRevision: nil, pinnedCatalog: { lineup }, download: download)
    }

    public func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme] {
        let programs = try await index.programs(
            from: url, channels: channels.map(Self.channel), range: DateInterval(start: from, end: to),
            trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
            pinnedCatalog: { try Self.catalogChannels(pinnedCatalog()) }, revalidate: download
        )
        return programs.map(Self.programme)
    }

    public func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        try await index.cachedPrograms(
            from: url, channels: channels.map(Self.channel), range: DateInterval(start: from, end: to),
            trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
            catalog: { try await Self.catalogChannels(catalog()) }
        )?.map(Self.programme)
    }

    public func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        try await index.cachedPrograms(
            from: url, channels: channels.map(Self.channel), range: DateInterval(start: from, end: to),
            trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
            pinnedCatalog: { try Self.catalogChannels(pinnedCatalog()) }
        )?.map(Self.programme)
    }

    public func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        allowingOlderProjection: Bool
    ) async throws -> [ServerLiveTVProgramme]? {
        try await index.cachedPrograms(
            from: url, channels: channels.map(Self.channel), range: DateInterval(start: from, end: to),
            trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
            pinnedCatalog: { try Self.catalogChannels(pinnedCatalog()) },
            allowingOlderProjection: allowingOlderProjection
        )?.map(Self.programme)
    }

    public func cachedGuideIcons(
        url: URL, channels: [ServerLiveTVChannel], trustsGuideIDs: Bool
    ) async throws -> [String: URL] {
        try await index.cachedChannelIcons(from: url, trustsGuideIDs: trustsGuideIDs) {
            try channels.map { row in
                try Task.checkCancellation()
                return LiveTVChannel(
                    id: row.id, number: 0, name: row.name, category: "Live TV", symbol: row.isRadio ? "radio" : "tv",
                    accent: 0, source: .iptv, tagline: "", guideID: row.guideID, guideName: row.guideName,
                    country: row.guideCountry, groups: row.groups.isEmpty ? nil : row.groups
                )
            }
        }
    }

    public func savedIconRevision(url: URL) async throws -> String? {
        try await index.savedIconRevision(from: url)
    }

    public func cachedDiscontinuedChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String> {
        try await index.cachedDiscontinuedChannelIDs(from: url, trustsGuideIDs: trustsGuideIDs) {
            try Self.catalogChannels(channels)
        }
    }

    public func cachedAiringChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String>? {
        try await index.cachedAiringChannelIDs(
            from: url, trustsGuideIDs: trustsGuideIDs, channels: Self.catalogChannels(channels)
        )
    }

    public func searchProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], query: String, from: Date, to: Date, limit: Int,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        try await index.searchPrograms(
            from: url, channels: channels.map(Self.channel), query: query, range: DateInterval(start: from, end: to),
            limit: limit, trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
            pinnedCatalog: { try Self.catalogChannels(pinnedCatalog()) }
        )?.map(Self.programme)
    }

    public func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date? {
        try await index.updateSaved(
            from: url, catalog: { try await Self.catalogChannels(catalog()) }, revalidate: download
        )
    }

    public func refreshSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse,
        trigger: SavedGuideRefreshTrigger
    ) async throws -> SavedGuideRefreshReport? {
        try await index.refreshSaved(
            from: url, catalog: { try await catalog().map(Self.channel) }, trigger: trigger, revalidate: download
        )
    }

    private static func programme(_ program: LiveTVProgram) -> ServerLiveTVProgramme {
        ServerLiveTVProgramme(
            id: program.id, channelID: program.channelID, title: program.title, subtitle: program.subtitle,
            overview: program.details?.description, startDate: program.start, endDate: program.end,
            imageURL: program.details?.artworkURL, categories: program.details?.categories ?? []
        )
    }

    public func snapshotRecords(url: URL, from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? {
        try await index.snapshotRecords(from: url, range: DateInterval(start: from, end: to))
    }

    public func markNeedsRevalidation() async { await index.markNeedsRevalidation() }
    public func invalidate() async { await index.invalidate() }
    public func cancel() async { await index.cancel() }

    private static func catalogChannels(_ lineup: [IPTVProvider.IPTVGuideChannel]) throws -> [LiveTVChannel] {
        #if DEBUG
        IPTVLineupProbe.record?(.adapterMaps)
        #endif
        return try lineup.map { channel in
            try Task.checkCancellation()
            return Self.channel(channel)
        }
    }

    private static func channel(_ channel: IPTVProvider.IPTVGuideChannel) -> LiveTVChannel {
        LiveTVChannel(
            id: channel.id, number: 0, name: channel.name, category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", guideID: channel.guideID,
            guideName: channel.guideName, country: channel.country, groups: channel.groups.isEmpty ? nil : channel.groups
        )
    }
}
