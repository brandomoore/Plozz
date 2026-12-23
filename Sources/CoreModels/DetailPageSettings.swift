import Foundation
import Observation

public enum SeasonPickerStyle: String, Codable, CaseIterable, Sendable {
    case tabs, menu, adaptive

    public var title: LocalizedStringResource {
        switch self {
        case .tabs: "Tabs"
        case .menu: "Menu"
        case .adaptive: "Adaptive"
        }
    }
}

/// The compact detail header is a preview; complete ratings remain in title information.
public struct DetailPageSettings: Codable, Equatable, Sendable {
    public var logoSize: HeroLogoSize
    public var textSize: HeroTextSize
    public var seasonPickerStyle: SeasonPickerStyle
    public var showsHeaderRatings: Bool
    public var showsHeaderFamilyGuidance: Bool
    // Sparse overrides inherit pre-existing profile choices, including an empty selection.
    fileprivate var ratingChoices: [String: [String: Bool]] = [:]
    public var ratingSourceOrder: [RatingSource]
    public var enabledRatingSources: Set<RatingSource>

    public static let defaultRatingOrder: [RatingSource] = [
        .rottenTomatoesAudience, .rottenTomatoes, .imdb, .anilist, .tmdb,
        .metacritic, .letterboxd, .community, .critic, .provider
    ]
    public static let `default` = DetailPageSettings()

    public init(
        showsHeaderRatings: Bool = true,
        showsHeaderFamilyGuidance: Bool = true,
        ratingSourceOrder: [RatingSource] = defaultRatingOrder,
        enabledRatingSources: Set<RatingSource> = Set(RatingSource.allCases),
        logoSize: HeroLogoSize = .default,
        textSize: HeroTextSize = .default,
        seasonPickerStyle: SeasonPickerStyle = .tabs
    ) {
        self.showsHeaderRatings = showsHeaderRatings
        self.showsHeaderFamilyGuidance = showsHeaderFamilyGuidance
        self.ratingSourceOrder = ratingSourceOrder
        self.enabledRatingSources = enabledRatingSources
        self.logoSize = logoSize
        self.textSize = textSize
        self.seasonPickerStyle = seasonPickerStyle
    }

    private enum CodingKeys: String, CodingKey {
        case showsHeaderRatings, showsHeaderFamilyGuidance, ratingChoices, ratingSourceOrder, enabledRatingSources
        case logoSize, textSize, seasonPickerStyle
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            showsHeaderRatings: try values.decodeIfPresent(Bool.self, forKey: .showsHeaderRatings) ?? true,
            showsHeaderFamilyGuidance: try values.decodeIfPresent(Bool.self, forKey: .showsHeaderFamilyGuidance) ?? true,
            ratingSourceOrder: try values.decodeIfPresent([RatingSource].self, forKey: .ratingSourceOrder)
                ?? Self.defaultRatingOrder,
            enabledRatingSources: try values.decodeIfPresent(Set<RatingSource>.self, forKey: .enabledRatingSources)
                ?? Set(RatingSource.allCases),
            logoSize: try values.decodeIfPresent(HeroLogoSize.self, forKey: .logoSize) ?? .default,
            textSize: try values.decodeIfPresent(HeroTextSize.self, forKey: .textSize) ?? .default,
            seasonPickerStyle: try values.decodeIfPresent(SeasonPickerStyle.self, forKey: .seasonPickerStyle) ?? .tabs
        )
        ratingChoices = try values.decodeIfPresent([String: [String: Bool]].self, forKey: .ratingChoices) ?? [:]
    }

    public var orderedSources: [RatingSource] {
        var seen: Set<RatingSource> = []
        return (ratingSourceOrder + Self.defaultRatingOrder).filter { seen.insert($0).inserted }
    }

    public func isEnabled(_ provider: RatingProviderID, for category: RatingCategory) -> Bool {
        ratingChoices[category.rawValue]?[provider.key] ?? enabledRatingSources.contains(provider.source)
    }

    public mutating func setEnabled(_ enabled: Bool, provider: RatingProviderID, for category: RatingCategory) {
        ratingChoices[category.rawValue, default: [:]][provider.key] = enabled
    }

    /// Adopts the shared source choices and order while keeping this surface's display switches.
    public func sharingRatingSources(of shared: DetailPageSettings) -> DetailPageSettings {
        var copy = self
        copy.ratingChoices = shared.ratingChoices
        copy.ratingSourceOrder = shared.ratingSourceOrder
        copy.enabledRatingSources = shared.enabledRatingSources
        return copy
    }

    public func headerRatings(
        from available: [ExternalRating],
        kind: MediaItemKind = .movie,
        isAnime: Bool,
        hidesRatings: Bool
    ) -> [ExternalRating] {
        guard showsHeaderRatings, !hidesRatings else { return [] }
        let category = RatingCategory(kind: kind, isAnime: isAnime)
        let selected = available.filter {
            (!$0.source.isAnimeOnly || isAnime) && isEnabled(RatingProviderID($0), for: category)
        }
        if available.contains(where: { $0.providerDisplay != nil }) {
            return selected.sorted { $0.sortRank < $1.sortRank }
        }
        return orderedSources.compactMap { source in selected.first { $0.source == source } }
    }

    public func headerFamilyGuidanceAge(from age: Double?, hidesRatings: Bool) -> Double? {
        guard showsHeaderFamilyGuidance, !hidesRatings else { return nil }
        return age
    }
}

public protocol DetailPageSettingsStoring: Sendable {
    func load() -> DetailPageSettings
    func save(_ settings: DetailPageSettings)
}

/// Property-list values use the same per-profile key and transfer path as other settings.
public final class DetailPageSettingsStore: DetailPageSettingsStoring, @unchecked Sendable {
    public static let baseKey = "com.plozz.detailPageSettings"
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.baseKey, namespace: namespace)
    }

    public func load() -> DetailPageSettings {
        guard let values = defaults.dictionary(forKey: key) else { return .default }
        var settings = DetailPageSettings(
            showsHeaderRatings: values["showsHeaderRatings"] as? Bool ?? true,
            showsHeaderFamilyGuidance: values["showsHeaderFamilyGuidance"] as? Bool ?? true,
            ratingSourceOrder: (values["ratingSourceOrder"] as? [String])?
                .compactMap(RatingSource.init(rawValue:)) ?? DetailPageSettings.defaultRatingOrder,
            enabledRatingSources: (values["enabledRatingSources"] as? [String])
                .map { Set($0.compactMap(RatingSource.init(rawValue:))) }
                ?? Set(RatingSource.allCases),
            logoSize: HeroLogoSize(rawValue: values["logoSize"] as? Int ?? 0),
            textSize: HeroTextSize(rawValue: values["textSize"] as? Int ?? 0),
            seasonPickerStyle: (values["seasonPickerStyle"] as? String).flatMap(SeasonPickerStyle.init(rawValue:)) ?? .tabs
        )
        settings.ratingChoices = values["ratingChoices"] as? [String: [String: Bool]] ?? [:]
        return settings
    }

    public func save(_ settings: DetailPageSettings) {
        defaults.set([
            "showsHeaderRatings": settings.showsHeaderRatings,
            "showsHeaderFamilyGuidance": settings.showsHeaderFamilyGuidance,
            "ratingChoices": settings.ratingChoices,
            "ratingSourceOrder": settings.orderedSources.map(\.rawValue),
            "enabledRatingSources": settings.enabledRatingSources.map(\.rawValue).sorted(),
            "logoSize": settings.logoSize.rawValue,
            "textSize": settings.textSize.rawValue,
            "seasonPickerStyle": settings.seasonPickerStyle.rawValue
        ], forKey: key)
    }
}

@MainActor
@Observable
public final class DetailPageSettingsModel {
    public var settings: DetailPageSettings {
        didSet { store.save(settings) }
    }
    private let store: any DetailPageSettingsStoring

    public init(store: any DetailPageSettingsStoring = DetailPageSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }
}
