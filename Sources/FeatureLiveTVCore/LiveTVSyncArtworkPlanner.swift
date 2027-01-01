import CoreModels
import Foundation

public struct LiveTVSyncArtworkCandidate: Hashable, Sendable {
    public let url: URL
    public let providerRequestsDarkBackground: Bool
    public let variants: [URL]?

    public init(url: URL, providerRequestsDarkBackground: Bool, variants: [URL]? = nil) {
        self.url = url
        self.providerRequestsDarkBackground = providerRequestsDarkBackground
        self.variants = variants
    }
}

public struct LiveTVSyncArtworkChannelPlan: Hashable, Sendable {
    public let channelID: String
    public let sourceID: String
    public let candidate: LiveTVSyncArtworkCandidate?
    public let regionLabel: String?
    public let sportsGlyphSymbol: String?
}

public enum LiveTVSyncArtworkPlanner {
    public static func affectedChannelIDs(
        in channels: [ServerLiveTVChannel], committed: SavedGuideCommittedInputs
    ) -> Set<String> {
        var ids = Set(committed.changedLineupChannelIDs)
        let stations = Set(committed.guideChanges.flatMap(\.changedStationIDs))
        if !stations.isEmpty {
            for channel in channels {
                if let guideID = channel.guideID, stations.contains(guideID) { ids.insert(channel.id) }
            }
        }
        return ids
    }

    public static func channelPlans(
        channels: [ServerLiveTVChannel], sources: [LiveTVServerSource], accountID: String,
        kind: LiveTVSource, logoService: LiveTVChannelLogoService
    ) -> [LiveTVSyncArtworkChannelPlan] {
        let enabled = logoService.isTMDbEnabled
        var drafts: [(id: String, sourceID: String, url: URL?, candidate: LiveTVSyncArtworkCandidate?, region: String?, glyph: String?)] = []
        var regionalCounts: [URL: Int] = [:]
        var splitter = IPTVChannelName.BatchSplitter()
        for source in sources where source.accountID == accountID && source.isEnabled {
            for (index, channel) in channels.enumerated() {
                if index.isMultiple(of: 500), Task.isCancelled { return [] }
                let prototype = displayChannel(channel, index: index, source: source, kind: kind, splitter: &splitter)
                guard !prototype.isSectionMarker else { continue }
                let url = logoService.displayedLogoURL(for: prototype, tmdbEnabled: enabled)
                let candidate = url.map {
                    LiveTVSyncArtworkCandidate(
                        url: $0, providerRequestsDarkBackground: prototype.logoNeedsDarkBackground,
                        variants: LiveTVNetworkLogoRegistry.shared.variants(for: $0))
                }
                let region = LiveTVChannelRegion.region(for: prototype)
                if let url, region != nil { regionalCounts[url, default: 0] += 1 }
                drafts.append((prototype.id, source.id, url, candidate, region, sportsGlyph(for: prototype, hasLogo: url != nil, logoService: logoService)))
            }
        }
        return drafts.map { draft in
            let label = draft.url.flatMap { (regionalCounts[$0] ?? 0) >= 2 ? draft.region : nil }
            return LiveTVSyncArtworkChannelPlan(
                channelID: draft.id, sourceID: draft.sourceID, candidate: draft.candidate,
                regionLabel: label, sportsGlyphSymbol: draft.glyph)
        }
    }

    private static func displayChannel(
        _ channel: ServerLiveTVChannel, index: Int, source: LiveTVServerSource, kind: LiveTVSource,
        splitter: inout IPTVChannelName.BatchSplitter
    ) -> LiveTVChannel {
        let category = channel.groups.first ?? (channel.isRadio ? "Radio" : "Live TV")
        let name = kind == .iptv
            ? splitter.split(channel.name, groups: channel.groups.isEmpty ? [category] : channel.groups).name : channel.name
        return LiveTVChannel(
            id: LiveTVServerCatalog.channelID(source: source, nativeID: channel.id),
            number: Int(channel.number ?? "") ?? index + 1,
            name: name, category: category,
            symbol: channel.isRadio ? "radio" : "tv", accent: index % 6, source: kind,
            tagline: "", guideID: channel.guideID, guideName: channel.guideName,
            configuredSourceID: source.id, country: channel.guideCountry, groups: channel.groups,
            guideLogoURL: channel.guideLogoURL, isAdult: channel.isAdult
        )
    }

    private static func sportsGlyph(
        for channel: LiveTVChannel, hasLogo: Bool, logoService: LiveTVChannelLogoService
    ) -> String? {
        let groups = channel.groups ?? []
        guard !logoService.store.hasOverride(LiveTVChannelLogoKey(channel: channel)),
              LiveTVChannelKind.isEvent(name: channel.name, groups: groups) else { return nil }
        switch LiveTVSportsComposition.compose(name: channel.name, groups: groups) {
        case .glyph(let glyph): return glyph.symbolName
        case .leagueBadge(let league) where !hasLogo: return league.glyphSymbolName
        default: return nil
        }
    }

    public static func candidates(
        channels: [ServerLiveTVChannel], onlyChannelIDs: Set<String>?, sources: [LiveTVServerSource], accountID: String,
        kind: LiveTVSource, logoService: LiveTVChannelLogoService, limit: Int
    ) -> [LiveTVSyncArtworkCandidate] {
        let enabled = logoService.isTMDbEnabled
        let ownSources = sources.filter { $0.accountID == accountID && $0.isEnabled }
        var seen = Set<LiveTVSyncArtworkCandidate>()
        var result: [LiveTVSyncArtworkCandidate] = []
        var splitter = IPTVChannelName.BatchSplitter()
        for source in ownSources {
            for (index, channel) in channels.enumerated() {
                if let only = onlyChannelIDs, !only.contains(channel.id) { continue }
                if index.isMultiple(of: 500), Task.isCancelled { return result }
                let prototype = displayChannel(channel, index: index, source: source, kind: kind, splitter: &splitter)
                guard !prototype.isSectionMarker,
                      let url = logoService.displayedLogoURL(for: prototype, tmdbEnabled: enabled) else { continue }
                let candidate = LiveTVSyncArtworkCandidate(
                    url: url, providerRequestsDarkBackground: prototype.logoNeedsDarkBackground,
                    variants: LiveTVNetworkLogoRegistry.shared.variants(for: url)
                )
                if seen.insert(candidate).inserted {
                    result.append(candidate)
                    if result.count >= limit { return result }
                }
            }
        }
        return result
    }
}
