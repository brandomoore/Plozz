import CoreModels
import CoreNetworking
import Foundation

public protocol IPTVGuideIndexLoading: Sendable {
    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme]
    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme]
    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]?
    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]?
    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        allowingOlderProjection: Bool
    ) async throws -> [ServerLiveTVProgramme]?
    func searchProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], query: String, from: Date, to: Date, limit: Int,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]?
    func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date?
    func refreshSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse,
        trigger: SavedGuideRefreshTrigger
    ) async throws -> SavedGuideRefreshReport?
    func snapshotRecords(url: URL, from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]?
    func cachedGuideIcons(
        url: URL, channels: [ServerLiveTVChannel], trustsGuideIDs: Bool
    ) async throws -> [String: URL]
    func savedIconRevision(url: URL) async throws -> String?
    func cachedDiscontinuedChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String>
    func cachedAiringChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String>?
    var updateInterval: TimeInterval? { get }
    func markNeedsRevalidation() async
    func invalidate() async
    func cancel() async
}

public extension IPTVGuideIndexLoading {
    var updateInterval: TimeInterval? { nil }

    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme] {
        try await programmes(url: url, channels: channels, from: from, to: to,
                             trustsGuideIDs: trustsGuideIDs, catalog: pinnedCatalog, download: download)
    }

    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        try await cachedProgrammes(url: url, channels: channels, from: from, to: to,
                                   trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
                                   catalog: pinnedCatalog)
    }

    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        allowingOlderProjection: Bool
    ) async throws -> [ServerLiveTVProgramme]? {
        try await cachedProgrammes(url: url, channels: channels, from: from, to: to,
                                   trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision,
                                   pinnedCatalog: pinnedCatalog)
    }

    func markNeedsRevalidation() async { await invalidate() }

    func refreshSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse,
        trigger: SavedGuideRefreshTrigger
    ) async throws -> SavedGuideRefreshReport? {
        guard trigger == .scheduled else { return nil }
        return SavedGuideRefreshReport(
            nextDue: try await updateSaved(url: url, catalog: catalog, download: download), transferredGuides: 0
        )
    }

    func snapshotRecords(url: URL, from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? { nil }

    func cachedGuideIcons(
        url: URL, channels: [ServerLiveTVChannel], trustsGuideIDs: Bool
    ) async throws -> [String: URL] { [:] }

    func savedIconRevision(url: URL) async throws -> String? { nil }

    func cachedDiscontinuedChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String> { [] }

    func cachedAiringChannelIDs(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], trustsGuideIDs: Bool
    ) async throws -> Set<String>? { nil }

    func searchProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], query: String, from: Date, to: Date, limit: Int,
        trustsGuideIDs: Bool, catalogRevision: String?,
        pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? { nil }

    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date,
        trustsGuideIDs: Bool, catalogRevision: String?,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? { nil }

    func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date? { nil }
}
