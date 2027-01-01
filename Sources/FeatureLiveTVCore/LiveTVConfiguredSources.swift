import CoreModels
import CryptoKit
import Foundation

enum LiveTVConfiguredSources {
    static func guides(for source: LiveTVPlaylistSource) -> [LiveTVGuideSource] {
        source.guideURLs.enumerated().map { index, url in
            let preset = source.id == "free-us" ? LiveTVGuideSource.recognizedSources.first { $0.url == url } : nil
            return LiveTVGuideSource(
                id: preset?.id ?? (source.guideSourceIDs.indices.contains(index)
                    ? source.guideSourceIDs[index] : "\(source.id).guide.\(index)"),
                name: preset?.name ?? "\(source.name) · Guide \(index + 1)",
                url: url, provider: LiveTVGuideSource.provider(for: url)
            )
        }
    }

    static func scope(
        _ playlist: LiveTVPlaylistImport, to sourceID: String, preservesChannelIDs: Bool = false
    ) -> LiveTVPlaylistImport {
        playlist.replacingChannels(playlist.channels.map { channel in
            channel.replacingIdentity(
                id: preservesChannelIDs ? channel.id : scopedChannelID(sourceID: sourceID, channelID: channel.id),
                sourceID: sourceID)
        }, originalIDs: playlist.channels.map(\.id))
    }

    static func scope(_ guide: LiveTVGuideImport, to sourceID: String) -> LiveTVGuideImport {
        LiveTVGuideImport(
            programs: guide.programs.map {
                LiveTVProgram(
                    id: "iptv-program-\(digest(sourceID + "\u{1F}" + $0.id))",
                    channelID: $0.channelID, title: $0.title, subtitle: $0.subtitle,
                    start: $0.start, end: $0.end, details: $0.details
                )
            },
            matchedChannelCount: guide.matchedChannelCount, guideChannelCount: guide.guideChannelCount,
            programCount: guide.programCount, coverageStart: guide.coverageStart, coverageEnd: guide.coverageEnd,
            matches: guide.matches, guideChannels: guide.guideChannels,
            guideIcons: guide.guideIcons, discontinuedGuideChannelIDs: guide.discontinuedGuideChannelIDs,
            airingGuideChannelIDs: guide.airingGuideChannelIDs
        )
    }

    static func scopedChannelID(sourceID: String, channelID: String) -> String {
        "iptv-source-\(digest(sourceID + "\u{1F}" + channelID))"
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func digest(_ value: String) -> String {
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(value.utf8)) {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: hex, as: UTF8.self)
    }
}
