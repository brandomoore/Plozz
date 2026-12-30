import Foundation
import CryptoKit

/// Stream indices belong to one file, and even a remux can reuse an index for a different dub.
/// Check track metadata too.
public struct RememberedMovieAudio: Codable, Hashable, Sendable {
    private let copy: Data
    private let id: Int
    private let signature: Data
    private let decoderLocal: Bool?

    public init?(track: MediaTrack, copyID: String?, decoderLocal: Bool = false) {
        guard let copyID, !copyID.isEmpty, track.kind == .audio else { return nil }
        copy = Self.digest(copyID)
        id = track.id
        self.decoderLocal = decoderLocal ? true : nil
        signature = Self.signature(track)
    }

    public func match(in tracks: [MediaTrack], copyID: String?, decoderLocal: Bool = false) -> MediaTrack? {
        guard let copyID, Self.digest(copyID) == copy else { return nil }
        let matches = tracks.filter { $0.kind == .audio && Self.signature($0) == signature }
        if (self.decoderLocal == true) == decoderLocal, let exact = matches.first(where: { $0.id == id }) { return exact }
        return matches.count == 1 ? matches.first : nil
    }

    private static func signature(_ track: MediaTrack) -> Data {
        let fields = [AudioLanguagePolicy.trackLanguage(track) ?? "", track.sourceTitle ?? track.displayTitle,
                      track.codec ?? "", track.channels.map(String.init) ?? "",
                      String(track.isCommentary), String(track.isVisualImpaired)]
        return digest(fields.map { "\($0.utf8.count):\($0)" }.joined())
    }

    private static func digest(_ value: String) -> Data { Data(SHA256.hash(data: Data(value.utf8))) }
}

public struct RememberedSeriesAudio: Codable, Hashable, Sendable {
    public let language: String?
    private let mix: Mix?
    public var hasMix: Bool { mix != nil }

    public init(language: String) {
        self.language = AudioLanguagePolicy.tag(language)
        mix = nil
    }

    public init?(track: MediaTrack) {
        guard track.kind == .audio else { return nil }
        let tag = AudioLanguagePolicy.trackLanguage(track)
        language = tag == "und" ? nil : tag
        let mix = Mix(track)
        guard language != nil || mix.title != nil || mix.commentary || mix.described || mix.channels != nil else { return nil }
        self.mix = mix
    }

    private struct Mix: Codable, Hashable, Sendable {
        let title: String?
        let commentary: Bool
        let described: Bool
        let channels: Int?
        let codec: String?

        init(_ track: MediaTrack) {
            let names = [track.sourceTitle, track.displayTitle].compactMap(Self.normalized)
            title = names.first {
                !TrackLabeling.isGenericTitle($0) && TrackLabeling.isDistinctiveAudioTitle(
                    $0, language: track.language, codec: track.codec, channels: track.channels,
                    profile: track.profile, isAtmos: track.isAtmos, isDTSX: track.isDTSX)
            }
            let words = names.joined(separator: " ")
            commentary = track.isCommentary || words.split { !$0.isLetter }.contains("commentary")
            described = track.isVisualImpaired || words.contains("audio description") || words.contains("descriptive audio")
            channels = track.channels.flatMap { $0 > 0 ? $0 : nil }
            codec = Self.normalized(track.codec)
        }

        private static func normalized(_ value: String?) -> String? {
            guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text.lowercased()
        }
    }

    public func match(in tracks: [MediaTrack]) -> MediaTrack? {
        guard let mix else { return nil }
        let dub = mix.title.flatMap {
            TrackLabeling.isDistinctiveAudioTitle($0, language: language, codec: mix.codec, channels: mix.channels) ? $0 : nil
        }
        var best: MediaTrack?
        var bestRank: [Int]?
        for track in tracks where track.kind == .audio {
            let languageRank: Int
            if let language {
                guard let rank = AudioLanguagePolicy.rank(track, for: language) else { continue }
                languageRank = rank
            } else {
                let tag = AudioLanguagePolicy.trackLanguage(track)
                guard tag == nil || tag == "und" else { continue }
                languageRank = 0
            }
            let candidate = Mix(track)
            guard candidate.commentary == mix.commentary, candidate.described == mix.described else { continue }
            if let dub, candidate.title != dub { continue }
            let layout = mix.channels != nil && mix.channels == candidate.channels
            guard language != nil || dub != nil || layout || mix.commentary || mix.described else { continue }
            let rank = [languageRank, layout ? 0 : 1,
                        mix.codec != nil && mix.codec == candidate.codec ? 0 : 1]
            if bestRank == rank {
                best = nil
            } else if bestRank.map({ rank.lexicographicallyPrecedes($0) }) ?? true {
                bestRank = rank
                best = track
            }
        }
        return best
    }
}

public enum RememberedSubtitleSelection: Codable, Equatable, Sendable {
    case off
    // Profiles can store a language without a forced flag, so the language-only payload must
    // round-trip.
    case language(String, forced: Bool? = nil)

    public init?(track: MediaTrack) {
        guard let language = track.language, !language.isEmpty else { return nil }
        self = .language(language, forced: track.isForced ? true : nil)
    }

    public func mode(over configuredMode: SubtitleMode) -> SubtitleMode {
        switch self {
        case .off: .off
        case .language(_, let forced): forced == true || configuredMode == .forcedOnly ? .forcedOnly : .all
        }
    }
}

public struct SeriesTrackPreference: Codable, Equatable, Sendable {
    public var audioLanguage: String?
    public var seriesAudio: RememberedSeriesAudio?
    public var movieAudio: RememberedMovieAudio?
    public var subtitle: RememberedSubtitleSelection?
    public var videoZoom: VideoZoomPreference?

    public init(audioLanguage: String? = nil, subtitle: RememberedSubtitleSelection? = nil,
                videoZoom: VideoZoomPreference? = nil) {
        self.audioLanguage = audioLanguage
        self.subtitle = subtitle
        self.videoZoom = videoZoom
    }

    public var isEmpty: Bool { audioLanguage == nil && seriesAudio == nil && movieAudio == nil && subtitle == nil && videoZoom == nil }
}

public enum SeriesTrackPreferenceKey {
    public static func make(sourceAccountID: String?, seriesID: String) -> String {
        "\(sourceAccountID ?? "_"):\(seriesID)"
    }

    public static func crossServerKeys(providerIDs: [String: String]) -> [String] {
        let namespaces: [(ProviderIDNamespace, String)] = [
            (.seriesTvdb, "tvdb"),
            (.seriesTmdb, "tmdb"),
            (.seriesImdb, "imdb"),
            (.seriesAniList, "anilist"),
            (.seriesMal, "mal"),
            (.seriesAniDB, "anidb")
        ]
        return namespaces.compactMap { namespace, label in
            guard let value = providerIDs.providerID(namespace) else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed.isEmpty ? nil : "show:\(label):\(trimmed)"
        }
    }
}
