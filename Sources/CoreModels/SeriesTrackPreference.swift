import Foundation
import CryptoKit

/// File-local stream indices are never shared through a movie's external IDs.
/// Check the track's metadata too: a remux can reuse an index for another dub.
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

/// A remembered subtitle decision for a series: either a concrete language to
/// re-match on each episode, or an explicit **Off** (the viewer turned subtitles
/// off and wants that to stick for the show). `nil` at the call sites means "no
/// memory yet", distinct from a remembered `.off`.
public enum RememberedSubtitleSelection: Codable, Equatable, Sendable {
    case off
    // Older profiles only stored the language. Keep that payload readable in both directions.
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

/// Remembered title choices for one profile; the legacy series type/key is retained.
/// Audio and subtitles are stored by
/// **language** (not track id, which differs per episode/file) so it re-resolves
/// to a concrete track on each episode.
public struct SeriesTrackPreference: Codable, Equatable, Sendable {
    /// Remembered audio language (ISO-639), or `nil` if the viewer never set one.
    public var audioLanguage: String?
    public var movieAudio: RememberedMovieAudio?
    /// Remembered subtitle decision, or `nil` if never set.
    public var subtitle: RememberedSubtitleSelection?
    public var videoZoom: VideoZoomPreference?

    public init(audioLanguage: String? = nil, subtitle: RememberedSubtitleSelection? = nil,
                videoZoom: VideoZoomPreference? = nil) {
        self.audioLanguage = audioLanguage
        self.subtitle = subtitle
        self.videoZoom = videoZoom
    }

    /// `true` when nothing is remembered, so the store can drop the entry instead
    /// of persisting empties.
    public var isEmpty: Bool { audioLanguage == nil && movieAudio == nil && subtitle == nil && videoZoom == nil }
}

/// Builds the per-series store keys. A profile can hold several servers (Plex +
/// Jellyfin + …) and the user expects a remembered audio/subtitle choice to stick
/// for a show **regardless of which server** an episode happens to come from. So
/// the memory is keyed first by a **cross-server show identity** (the series'
/// external ids — TVDB/TMDB/IMDB/anime dbs), which is the same on every server,
/// and only falls back to a per-server key for shows that carry no external id.
public enum SeriesTrackPreferenceKey {
    /// Per-server fallback key. Account-scoped so two servers' identically
    /// numbered series (e.g. Plex per-server `ratingKey`s) don't collide within a
    /// profile when neither exposes a cross-server external id. The store is
    /// already per-profile namespaced, so this only separates series in one
    /// profile.
    public static func make(sourceAccountID: String?, seriesID: String) -> String {
        "\(sourceAccountID ?? "_"):\(seriesID)"
    }

    /// Stable cross-server show identity keys from the series' external ids, in
    /// match-priority order. Returns **one key per available external id** (a
    /// list, not a single value): two servers may each expose a different subset
    /// of ids (server A has TVDB, server B has TMDB), so writing/reading under
    /// *all* of them lets a match succeed on *any* shared id — mirroring how
    /// `MediaItemIdentity` collapses the same title across servers. Empty when the
    /// item carries no series-level external id (callers then use ``make``).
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
