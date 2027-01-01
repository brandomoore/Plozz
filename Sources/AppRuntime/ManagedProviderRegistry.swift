import CoreModels
#if canImport(UIKit)
import UIKit
#endif
import CoreNetworking
import ProviderJellyfin
import MetadataKit
import ProviderPlex
import ProviderSilo
import ProviderSubsonic
import ProviderIPTV
import FeatureLiveTVCore
import Foundation

public enum ManagedProviderRegistry {
    /// Jellyfin and Emby use the advertised device profile to choose transcoding, so omitting
    /// Matroska support can force a full re-encode even when the local engine can play it.
    public static var hybridEngineEnabled: Bool {
        #if canImport(UIKit)
        return true
        #else
        return false
        #endif
    }

    public static func make(
        hybridEngineEnabled: Bool = ManagedProviderRegistry.hybridEngineEnabled,
        siloCredentials: (any RotatingCredentialStoring)? = nil,
        durableStore: DurableLocalStateStore? = nil,
        cellularOnlyPath: @escaping @Sendable () -> Bool = { false }
    ) -> ProviderRegistry {
        let registry = ProviderRegistry()
        registerIPTV(into: registry, durableStore: durableStore)
        registry.register(.subsonic) { context in
            try SubsonicProvider(context: context)
        }
        registry.register(.silo) { context in
            guard let siloCredentials else { throw AppError.unauthorized }
            return try SiloProvider(context: context, credentials: siloCredentials)
        }
        registry.register(.jellyfin) { context in
            JellyfinProvider(
                session: context.session,
                accountID: context.accountID,
                credentialRevision: context.credentialRevision,
                localMediaContext: context.localMediaContext, trackerWatchHistory: context.trackerWatchHistory,
                durableStore: durableStore,
                interactiveHTTP: URLSessionHTTPClient(session: .plozzInteractive),
                hybridEngineEnabled: hybridEngineEnabled,
                catalogSchedule: SeriesScheduleResolver.catalogEpisodes
            )
        }
        registerEmby(into: registry, hybridEngineEnabled: hybridEngineEnabled)
        registry.register(.plex) { context in
            PlexProvider(
                session: context.session,
                accountID: context.accountID,
                credentialRevision: context.credentialRevision,
                cloudTokenResolver: context.cloudTokenResolver,
                localMediaContext: context.localMediaContext,
                trackerWatchHistory: context.trackerWatchHistory,
                durableStore: durableStore,
                interactiveHTTP: URLSessionHTTPClient(session: .plozzInteractive),
                hybridEngineEnabled: hybridEngineEnabled,
                connectionRefresh: PlexProvider.connectionRefresh(for: context.session),
                cellularOnlyPath: cellularOnlyPath
            )
        }
        return registry
    }

    public static func registerEmby(
        into registry: ProviderRegistry, hybridEngineEnabled: Bool,
        authenticatedStreamProber: (any AuthenticatedHTTPStreamProbing)? = nil
    ) {
        registry.register(.emby) { context in
            JellyfinProvider(
                session: context.session, accountID: context.accountID, credentialRevision: context.credentialRevision,
                trackerWatchHistory: context.trackerWatchHistory,
                interactiveHTTP: URLSessionHTTPClient(session: .plozzInteractive),
                embyConnectionToken: context.embyConnectionToken, hybridEngineEnabled: hybridEngineEnabled,
                authenticatedStreamProber: authenticatedStreamProber
            )
        }
    }

    public static func registerIPTV(
        into registry: ProviderRegistry, durableStore: DurableLocalStateStore?
    ) {
        registry.register(.iptv) { context in
            try IPTVProvider(
                context: context, durableStore: durableStore,
                guideIndex: IPTVAccountGuideIndex(context: context),
                titleMatcher: CurrentTMDbTitleMatcher()
            )
        }
    }

    static let iptvGuideLoader: IPTVProvider.IPTVGuideLoader = { data, url, channels, from, to in
        let source = channels.enumerated().map { index, channel in
            LiveTVChannel(
                id: channel.id, number: index + 1, name: channel.name, category: "Live TV",
                symbol: "tv", accent: 0, source: .iptv, tagline: "",
                guideID: channel.guideID, guideName: channel.guideName, country: channel.country
            )
        }
        let progress = ServerLiveTVGuideProgress.report
        let task = Task.detached(priority: .userInitiated) {
            try ServerLiveTVGuideProgress.$report.withValue(progress) {
                let parser = LiveTVXMLTVParser(provider: LiveTVGuideSource.provider(for: url))
                return try data.starts(with: [0x1f, 0x8b])
                    ? parser.parse(gzipData: data, channels: source, now: from)
                    : parser.parseXML(data: data, channels: source, now: from)
            }
        }
        let guide = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        return guide.programs.filter { $0.start < to && $0.end > from }.map {
            ServerLiveTVProgramme(
                id: $0.id, channelID: $0.channelID, title: $0.title, subtitle: $0.subtitle,
                overview: $0.details?.description, startDate: $0.start, endDate: $0.end,
                imageURL: $0.details?.artworkURL, categories: $0.details?.categories ?? []
            )
        }
    }
}

struct CurrentTMDbTitleMatcher: CatalogTitleMatching {
    func match(_ query: CatalogTitleQuery) async -> CatalogTitleMatch {
        await TMDbMetadataProvider(access: MetadataAccessRuntime.currentConfig().tmdb).strictMatch(query)
    }
}
