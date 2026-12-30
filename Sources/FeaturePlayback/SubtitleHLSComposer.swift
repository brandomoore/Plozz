import Foundation

public struct InjectableSubtitle: Equatable, Sendable {
    public var index: Int
    public var name: String
    public var languageTag: String?
    public var isDefault: Bool
    public var isForced: Bool
    public var sourceURL: URL

    public init(
        index: Int,
        name: String,
        languageTag: String? = nil,
        isDefault: Bool = false,
        isForced: Bool = false,
        sourceURL: URL
    ) {
        self.index = index
        self.name = name
        self.languageTag = languageTag
        self.isDefault = isDefault
        self.isForced = isForced
        self.sourceURL = sourceURL
    }
}

public struct SubtitleHLSComposer: Equatable, Sendable {
    /// AVFoundation forwards only URL schemes it cannot handle itself to the resource loader
    /// delegate.
    public static let scheme = "plozzcc"

    public let videoURL: URL
    public let durationSeconds: Double
    public let subtitles: [InjectableSubtitle]

    public init(videoURL: URL, durationSeconds: Double, subtitles: [InjectableSubtitle]) {
        self.videoURL = videoURL
        self.durationSeconds = durationSeconds
        self.subtitles = subtitles
    }

    // MARK: Custom-scheme URLs (also the routing keys for the loader)

    public static func masterURL() -> URL { url(path: "master.m3u8") }
    public static func videoPlaylistURL() -> URL { url(path: "video.m3u8") }
    public static func subtitlePlaylistURL(index: Int) -> URL { url(path: "sub-\(index).m3u8") }
    public static func subtitlePayloadURL(index: Int) -> URL { url(path: "sub-\(index).vtt") }

    private static func url(path: String) -> URL {
        URL(string: "\(scheme)://cc/\(path)")!
    }

    // MARK: Playlists

    public func masterPlaylist() -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3"]
        for subtitle in subtitles {
            var attrs = [
                "TYPE=SUBTITLES",
                "GROUP-ID=\"subs\"",
                "NAME=\"\(escapeQuotes(subtitle.name))\"",
                "DEFAULT=\(subtitle.isDefault ? "YES" : "NO")",
                "AUTOSELECT=YES",
                "FORCED=\(subtitle.isForced ? "YES" : "NO")"
            ]
            if let tag = subtitle.languageTag, !tag.isEmpty {
                attrs.append("LANGUAGE=\"\(escapeQuotes(tag))\"")
            }
            attrs.append("URI=\"\(Self.subtitlePlaylistURL(index: subtitle.index).absoluteString)\"")
            lines.append("#EXT-X-MEDIA:" + attrs.joined(separator: ","))
        }
        let subtitlesAttr = subtitles.isEmpty ? "" : ",SUBTITLES=\"subs\""
        lines.append("#EXT-X-STREAM-INF:BANDWIDTH=8000000\(subtitlesAttr)")
        lines.append(Self.videoPlaylistURL().absoluteString)
        return lines.joined(separator: "\n") + "\n"
    }

    public func videoMediaPlaylist() -> String {
        mediaPlaylist(segmentURL: videoURL.absoluteString)
    }

    public func subtitleMediaPlaylist(index: Int) -> String {
        mediaPlaylist(segmentURL: Self.subtitlePayloadURL(index: index).absoluteString)
    }

    private func mediaPlaylist(segmentURL: String) -> String {
        let target = max(1, Int(durationSeconds.rounded(.up)))
        return [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-TARGETDURATION:\(target)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXTINF:\(formatDuration(durationSeconds)),",
            segmentURL,
            "#EXT-X-ENDLIST"
        ].joined(separator: "\n") + "\n"
    }

    private func escapeQuotes(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "'")
    }

    private func formatDuration(_ seconds: Double) -> String {
        String(format: "%.3f", max(0, seconds))
    }
}
