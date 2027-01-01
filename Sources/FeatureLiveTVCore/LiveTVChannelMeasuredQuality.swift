import CoreModels
import Foundation

extension LiveTVChannel {
    public var qualityKey: (sourceID: String, channelID: String) { (playlistSourceID ?? source.rawValue, id) }

    public func bufferAdaptationScope(namespace: String?) -> LiveBufferAdaptationScope {
        LiveBufferAdaptationScope(namespace: namespace, sourceID: qualityKey.sourceID)
    }

    public func measuredResolution(in store: LiveChannelMeasuredQualityStore = .shared) -> LiveChannelResolutionLabel? {
        store.label(sourceID: qualityKey.sourceID, channelID: qualityKey.channelID)
    }

    public func displayedTagTexts(in store: LiveChannelMeasuredQualityStore = .shared) -> [String] {
        IPTVChannelTag.displayTexts(for: tags, measured: measuredResolution(in: store))
    }

    public func isCertified4K(in store: LiveChannelMeasuredQualityStore = .shared) -> Bool {
        store.isCertified4K(sourceID: qualityKey.sourceID, channelID: qualityKey.channelID)
    }

    public func guideQualityBadgeText(in store: LiveChannelMeasuredQualityStore = .shared) -> String? {
        IPTVChannelTag.guideBadge(
            in: tags,
            measured: measuredResolution(in: store),
            isCertified4K: isCertified4K(in: store)
        )?.badgeText
    }
}
