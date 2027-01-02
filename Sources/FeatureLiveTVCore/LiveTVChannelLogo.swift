import Foundation
import MetadataKit

public struct LiveTVChannelLogo: Hashable, Sendable {
    private let channelID: String
    private let name: String
    private let country: String?
    private let automatic: Bool
    private let candidates: [URL]

    public init(_ channel: LiveTVChannel) {
        channelID = channel.id
        name = channel.name
        country = channel.country
        automatic = channel.source == .iptv
        candidates = [channel.customLogoURL, channel.logoURL, channel.guideLogoURL].compactMap { $0 }
    }

    @MainActor
    public func resolve(
        lookup: (String, String?) async -> URL? = { await ChannelLogoDirectory.shared.logo(name: $0, country: $1) },
        accepts: (URL) async -> Bool
    ) async -> URL? {
        var tried = Set<URL>()
        for url in candidates where tried.insert(url).inserted {
            guard !Task.isCancelled else { return nil }
            if await accepts(url) { return Task.isCancelled ? nil : url }
        }
        guard automatic, !Task.isCancelled, let url = await lookup(name, country),
              !Task.isCancelled, !tried.contains(url), await accepts(url), !Task.isCancelled else { return nil }
        return url
    }
}
