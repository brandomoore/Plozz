import Foundation
import CoreModels

public enum ContentType: String, Sendable, Hashable {
    case anime
    case movie
    case tvShow
    case music
    case unknown
}

public enum ContentClassifier {
    private static let animeIDKeys = ["anilist", "anidb", "myanimelist", "shoko", "kitsu"]

    private static let animeLabels = ["anime"]

    public static func classify(_ item: MediaItem) -> ContentType {
        if isAnime(item) { return .anime }
        switch item.kind {
        case .movie, .video:
            return .movie
        case .series, .season, .episode:
            return .tvShow
        case .mixedLibrary, .folder, .collection, .playlist, .unknown:
            return .unknown
        }
    }

    public static func subtitleCategory(for item: MediaItem) -> SubtitleContentCategory {
        classify(item).subtitleCategory
    }

    public static func audioCategory(for item: MediaItem) -> ContentCategory {
        classify(item).subtitleCategory
    }

    public static func videoUpscaling(
        _ preference: VideoUpscaling, for item: MediaItem, series: MediaItem? = nil
    ) -> PlaybackVideoUpscaling {
        guard preference == .automatic else { return PlaybackVideoUpscaling(preference) }
        if hasAnimationMetadata(item) { return .automatic(isAnimation: true) }
        if let series, item.kind == .episode, series.kind == .series,
           item.seriesID == series.id, item.sourceAccountID == series.sourceAccountID,
           hasAnimationMetadata(series) {
            return .automatic(isAnimation: true)
        }
        return .automatic(isAnimation: false)
    }

    private static func hasAnimationMetadata(_ item: MediaItem) -> Bool {
        if isAnime(item) || item.providerID(.seriesMal) != nil { return true }
        return (item.genres + item.tags).contains {
            switch $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "animation", "animated", "cartoon", "cartoons", "2d animation", "traditional animation":
                true
            default:
                false
            }
        }
    }

    public static func isAnimeProviderIDKey(_ key: String) -> Bool {
        let normalized = key.lowercased()
        if animeIDKeys.contains(where: { normalized.contains($0) }) { return true }
        return ["mal", "anilistid", "anidbid"].contains(normalized)
    }

    public static func isAnime(_ item: MediaItem) -> Bool {
        if item.providerID(.aniList) != nil
            || item.providerID(.myAnimeList) != nil
            || item.providerID(.aniDB) != nil {
            return true
        }
        let normalizedKeys = item.providerIDs.normalizedProviderIDs.keys
        for key in normalizedKeys {
            if animeIDKeys.contains(where: { key.contains($0) }) { return true }
        }
        let labels = (item.genres + item.tags).map { $0.lowercased() }
        return labels.contains { label in animeLabels.contains { label.contains($0) } }
    }

    public static func originalAudioLanguage(for item: MediaItem) -> String? {
        if let language = AudioLanguagePolicy.tag(item.originalLanguage), language != "und" { return language }
        return classify(item) == .anime ? "ja" : nil
    }
}

package extension SeriesTrackMemory {
    func resolvedOriginalAudioLanguage(for item: MediaItem, policy: AudioPolicy) async -> String? {
        guard rememberedAudioLanguage(for: item) == nil,
              policy.effectivePreference(for: ContentClassifier.audioCategory(for: item)) == .original else { return nil }
        guard item.allowsTitleBasedMetadataMatching, !item.isPersonalVideo, !item.isExtra, !item.isTrailer,
              item.kind == .episode || item.kind == .movie else {
            return ContentClassifier.originalAudioLanguage(for: item)
        }
        return await ArtworkRouter.shared.originalAudioLanguage(for: item)
    }

    func preferredAudioLanguages(for item: MediaItem, policy: AudioPolicy, originalLanguage: String?) -> [String] {
        AudioLanguagePolicy.preferredAudioLanguages(
            remembered: rememberedAudioLanguage(for: item),
            preference: policy.effectivePreference(for: ContentClassifier.audioCategory(for: item)),
            originalLanguage: originalLanguage, deviceLanguage: LanguageMatch.deviceLanguageCode
        )
    }
}

public extension ContentType {
    var subtitleCategory: SubtitleContentCategory {
        switch self {
        case .anime: return .anime
        case .movie: return .movie
        case .tvShow: return .tvShow
        case .music, .unknown: return .other
        }
    }
}

public struct AnimeIDs: Sendable, Equatable, Hashable {
    public var anilist: Int?
    public var mal: Int?
    public var anidb: Int?
    public var kitsu: String?

    public init(anilist: Int? = nil, mal: Int? = nil, anidb: Int? = nil, kitsu: String? = nil) {
        self.anilist = anilist
        self.mal = mal
        self.anidb = anidb
        self.kitsu = kitsu
    }

    public var isEmpty: Bool { anilist == nil && mal == nil && anidb == nil && kitsu == nil }

    public init(from item: MediaItem) {
        var ids = AnimeIDs()
        if let value = item.providerID(.aniList) { ids.anilist = Int(value) }
        if let value = item.providerID(.myAnimeList) { ids.mal = Int(value) }
        if let value = item.providerID(.aniDB) { ids.anidb = Int(value) }
        for (key, value) in item.providerIDs.normalizedProviderIDs where key.contains("kitsu") {
            ids.kitsu = value
            break
        }
        self = ids
    }
}
