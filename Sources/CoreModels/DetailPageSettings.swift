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

public enum HeaderRatingLimit: Int, Codable, CaseIterable, Sendable {
    case one = 1, two, three, four, five, six, seven, eight, nine, ten
    case unlimited = 0

    func applying(to ratings: [ExternalRating]) -> [ExternalRating] {
        self == .unlimited ? ratings : Array(ratings.prefix(rawValue))
    }
}

/// The compact detail header is a preview; complete ratings remain in title information.
public struct DetailPageSettings: Codable, Equatable, Sendable {
    public var logoSize: HeroLogoSize
    public var textSize: HeroTextSize
    public var seasonPickerStyle: SeasonPickerStyle
    public var showsHeaderRatings: Bool
    public var showsHeaderFamilyGuidance: Bool
    public var headerRatingLimit: HeaderRatingLimit
    // Sparse overrides inherit pre-existing profile choices, including an empty selection.
    fileprivate var ratingChoices: [String: [String: Bool]] = [:]
    fileprivate var providerOrder: [String] = []
    public var ratingSourceOrder: [RatingSource]
    public var enabledRatingSources: Set<RatingSource>

    private static let retiredAverage = RatingProviderID(.provider, service: RatingServiceSource.retiredAverageID)
    private static let previousRatingOrder: [RatingSource] = [
        .rottenTomatoesAudience, .rottenTomatoes, .imdb, .anilist, .tmdb,
        .metacritic, .letterboxd, .community, .critic, .provider
    ]
    private static let previousCuratedOrder: [RatingSource] = [
        .anilist, .rottenTomatoes, .rottenTomatoesAudience, .imdb, .tmdb,
        .letterboxd, .metacritic, .community, .critic, .provider
    ]
    public static let defaultRatingOrder: [RatingSource] = [
        .anilist, .rottenTomatoes, .rottenTomatoesAudience, .imdb, .letterboxd,
        .metacritic, .tmdb, .community, .critic, .provider
    ]
    public static let `default` = DetailPageSettings()

    public init(
        showsHeaderRatings: Bool = true,
        showsHeaderFamilyGuidance: Bool = true,
        headerRatingLimit: HeaderRatingLimit = .five,
        ratingSourceOrder: [RatingSource] = defaultRatingOrder,
        enabledRatingSources: Set<RatingSource>? = nil,
        logoSize: HeroLogoSize = .default,
        textSize: HeroTextSize = .default,
        seasonPickerStyle: SeasonPickerStyle = .tabs
    ) {
        self.showsHeaderRatings = showsHeaderRatings
        self.showsHeaderFamilyGuidance = showsHeaderFamilyGuidance
        self.headerRatingLimit = headerRatingLimit
        self.ratingSourceOrder = ratingSourceOrder
        self.enabledRatingSources = enabledRatingSources ?? [
            .rottenTomatoes, .rottenTomatoesAudience, .imdb, .letterboxd, .metacritic, .tmdb, .anilist
        ]
        self.logoSize = logoSize
        self.textSize = textSize
        self.seasonPickerStyle = seasonPickerStyle
        if enabledRatingSources == nil {
            ratingChoices[RatingCategory.anime.rawValue] = [
                RatingSource.rottenTomatoes.rawValue: false, RatingSource.rottenTomatoesAudience.rawValue: false,
                RatingSource.letterboxd.rawValue: false, RatingSource.metacritic.rawValue: false,
                RatingProviderID.myAnimeList.key: true
            ]
        }
    }

    private enum CodingKeys: String, CodingKey {
        case showsHeaderRatings, showsHeaderFamilyGuidance, ratingChoices, ratingSourceOrder, enabledRatingSources
        case logoSize, textSize, seasonPickerStyle, providerOrder, headerRatingLimit
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            showsHeaderRatings: try values.decodeIfPresent(Bool.self, forKey: .showsHeaderRatings) ?? true,
            showsHeaderFamilyGuidance: try values.decodeIfPresent(Bool.self, forKey: .showsHeaderFamilyGuidance) ?? true,
            headerRatingLimit: try values.decodeIfPresent(HeaderRatingLimit.self, forKey: .headerRatingLimit) ?? .five,
            ratingSourceOrder: try values.decodeIfPresent([RatingSource].self, forKey: .ratingSourceOrder)
                ?? Self.defaultRatingOrder,
            enabledRatingSources: try values.decodeIfPresent(Set<RatingSource>.self, forKey: .enabledRatingSources),
            logoSize: try values.decodeIfPresent(HeroLogoSize.self, forKey: .logoSize) ?? .default,
            textSize: try values.decodeIfPresent(HeroTextSize.self, forKey: .textSize) ?? .default,
            seasonPickerStyle: try values.decodeIfPresent(SeasonPickerStyle.self, forKey: .seasonPickerStyle) ?? .tabs
        )
        providerOrder = try values.decodeIfPresent([String].self, forKey: .providerOrder) ?? []
        restoreChoices(try values.decodeIfPresent([String: [String: Bool]].self, forKey: .ratingChoices) ?? [:],
                       legacy: !values.contains(.headerRatingLimit))
    }

    fileprivate mutating func restoreChoices(_ saved: [String: [String: Bool]], legacy: Bool) {
        providerOrder.removeAll { $0 == Self.retiredAverage.key }
        let stored = saved.compactMapValues { choices in
            guard choices[Self.retiredAverage.key] != nil else { return choices }
            return choices.count == 1 ? nil : choices.filter { $0.key != Self.retiredAverage.key }
        }
        // Earlier builds saved the baseline even when only an unrelated setting changed.
        let wasCurated = enabledRatingSources == Self.default.enabledRatingSources.subtracting([.metacritic])
        if legacy && (enabledRatingSources == Set(RatingSource.allCases) || wasCurated) {
            enabledRatingSources = Self.default.enabledRatingSources
            ratingChoices = Self.default.ratingChoices
            // Don't add Metacritic to a customized selection, including one with every switch off.
            if wasCurated {
                for category in [RatingCategory.movies, .shows] where stored[category.rawValue]?.isEmpty == false {
                    setEnabled(false, provider: .init(.metacritic), for: category)
                }
            }
            if providerOrder.isEmpty && [Self.previousRatingOrder, Self.previousCuratedOrder].contains(ratingSourceOrder) {
                ratingSourceOrder = Self.defaultRatingOrder
            }
        }
        for (category, choices) in stored {
            ratingChoices[category, default: [:]].merge(choices) { _, saved in saved }
        }
    }

    public var orderedSources: [RatingSource] {
        var seen: Set<RatingSource> = []
        return (ratingSourceOrder + Self.defaultRatingOrder).filter { seen.insert($0).inserted }
    }

    public func isEnabled(_ provider: RatingProviderID, for category: RatingCategory) -> Bool {
        guard !provider.isAnimeOnly || category == .anime else { return false }
        return ratingChoices[category.rawValue]?[provider.key] ?? enabledRatingSources.contains(provider.source)
    }

    public mutating func setEnabled(_ enabled: Bool, provider: RatingProviderID, for category: RatingCategory) {
        ratingChoices[category.rawValue, default: [:]][provider.key] = enabled
    }

    /// Shares rating selection, order and limit while keeping this surface's display switches.
    public func sharingRatingSources(of shared: DetailPageSettings) -> DetailPageSettings {
        var copy = self
        copy.headerRatingLimit = shared.headerRatingLimit
        copy.ratingChoices = shared.ratingChoices
        copy.providerOrder = shared.providerOrder
        copy.ratingSourceOrder = shared.ratingSourceOrder
        copy.enabledRatingSources = shared.enabledRatingSources
        return copy
    }

    package func hasEnabledNamedProvider(for category: RatingCategory) -> Bool {
        ratingChoices[category.rawValue]?.contains { $0.key.hasPrefix("provider:") && $0.value } == true
    }

    public func orderedProviders(_ providers: [RatingProviderID]) -> [RatingProviderID] {
        let defaults = orderedSources.flatMap {
            $0 == .anilist ? [$0.rawValue, RatingProviderID.myAnimeList.key] : [$0.rawValue]
        }
        func rank(_ id: RatingProviderID) -> Int {
            let key = id == .myAnimeList ? id.key : id.source.rawValue
            return providerOrder.firstIndex(of: id.key) ?? (providerOrder.count + (defaults.firstIndex(of: key) ?? defaults.count))
        }
        return providers.filter { $0 != Self.retiredAverage }.sorted { (rank($0), $0.key) < (rank($1), $1.key) }
    }

    public mutating func setProviderOrder(_ providers: [RatingProviderID]) {
        let keys = providers.map(\.key)
        // Keep positions for services that aren't available on this device.
        let visible = Set(keys)
        var remaining = keys.makeIterator()
        providerOrder = providerOrder.map { visible.contains($0) ? remaining.next() ?? $0 : $0 }
        providerOrder.append(contentsOf: remaining)
        ratingSourceOrder = providers.map(\.source).filter { $0 != .provider } + [.provider]
    }

    public func headerRatings(
        from available: [ExternalRating],
        kind: MediaItemKind = .movie,
        isAnime: Bool,
        hidesRatings: Bool
    ) -> [ExternalRating] {
        guard showsHeaderRatings, !hidesRatings else { return [] }
        let category = RatingCategory(kind: kind, isAnime: isAnime)
        let applicable = available.filter {
            (isAnime || !RatingProviderID($0).isAnimeOnly) && (0...$0.scale.maximum).contains($0.value)
        }
        var selected = applicable.filter { isEnabled(RatingProviderID($0), for: category) }
        if selected.isEmpty, enabledRatingSources == Self.default.enabledRatingSources,
           ratingChoices[category.rawValue] == Self.default.ratingChoices[category.rawValue] {
            selected = applicable
        }
        return orderedRatings(selected, limit: headerRatingLimit)
    }

    package func ratingPreview(_ providers: [RatingProviderID], for category: RatingCategory,
                               names: [RatingProviderID: String]) -> [ExternalRating] {
        let selected = providers.filter { isEnabled($0, for: category) }
        return headerRatingLimit.applying(to: RatingAvailability.preview(selected, names: names))
    }

    package func orderedRatings(_ ratings: [ExternalRating], limit: HeaderRatingLimit = .unlimited) -> [ExternalRating] {
        let scores = Dictionary(ratings.map { (RatingProviderID($0), $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = orderedProviders(Array(scores.keys)).compactMap { scores[$0] }
        // Priority decides which scores fit. A server may specify their presentation order.
        let visible = limit.applying(to: ranked)
        if visible.contains(where: { $0.providerDisplay?.order != nil }) {
            return visible.sorted { $0.sortRank < $1.sortRank }
        }
        return visible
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

/// The season picker belongs to this device; the rest of the profile's detail settings travel.
public final class DetailPageSettingsStore: DetailPageSettingsStoring, @unchecked Sendable {
    public static let baseKey = "com.plozz.detailPageSettings"
    private let defaults: UserDefaults
    private let key: String
    private let pickerKey: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.baseKey, namespace: namespace)
        self.pickerKey = SettingsKey.scoped("com.plozz.seasonPickerStyle", namespace: namespace)
    }

    func preserveLegacyPicker() {
        guard defaults.object(forKey: pickerKey) == nil,
              let raw = defaults.dictionary(forKey: key)?["seasonPickerStyle"] as? String,
              let style = SeasonPickerStyle(rawValue: raw) else { return }
        defaults.set(style.rawValue, forKey: pickerKey)
    }

    public func load() -> DetailPageSettings {
        preserveLegacyPicker()
        let picker = defaults.string(forKey: pickerKey).flatMap(SeasonPickerStyle.init(rawValue:)) ?? .tabs
        guard let values = defaults.dictionary(forKey: key) else { return DetailPageSettings(seasonPickerStyle: picker) }
        var settings = DetailPageSettings(
            showsHeaderRatings: values["showsHeaderRatings"] as? Bool ?? true,
            showsHeaderFamilyGuidance: values["showsHeaderFamilyGuidance"] as? Bool ?? true,
            headerRatingLimit: (values["headerRatingLimit"] as? Int).flatMap(HeaderRatingLimit.init(rawValue:)) ?? .five,
            ratingSourceOrder: (values["ratingSourceOrder"] as? [String])?
                .compactMap(RatingSource.init(rawValue:)) ?? DetailPageSettings.defaultRatingOrder,
            enabledRatingSources: (values["enabledRatingSources"] as? [String])
                .map { Set($0.compactMap(RatingSource.init(rawValue:))) },
            logoSize: HeroLogoSize(rawValue: values["logoSize"] as? Int ?? 0),
            textSize: HeroTextSize(rawValue: values["textSize"] as? Int ?? 0),
            seasonPickerStyle: picker
        )
        settings.providerOrder = values["providerOrder"] as? [String] ?? []
        settings.restoreChoices(values["ratingChoices"] as? [String: [String: Bool]] ?? [:],
                                legacy: values["headerRatingLimit"] == nil)
        return settings
    }

    public func save(_ settings: DetailPageSettings) {
        if defaults.string(forKey: pickerKey) != settings.seasonPickerStyle.rawValue {
            defaults.set(settings.seasonPickerStyle.rawValue, forKey: pickerKey)
            // A picker-only change must not publish a new record of default ratings.
            if load() == settings { return }
        }
        defaults.set([
            "showsHeaderRatings": settings.showsHeaderRatings,
            "showsHeaderFamilyGuidance": settings.showsHeaderFamilyGuidance,
            "headerRatingLimit": settings.headerRatingLimit.rawValue,
            "ratingChoices": settings.ratingChoices,
            "providerOrder": settings.providerOrder,
            "ratingSourceOrder": settings.orderedSources.map(\.rawValue),
            "enabledRatingSources": settings.enabledRatingSources.map(\.rawValue).sorted(),
            "logoSize": settings.logoSize.rawValue,
            "textSize": settings.textSize.rawValue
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
