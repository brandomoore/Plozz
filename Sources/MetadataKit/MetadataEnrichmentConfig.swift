import Foundation
import CoreModels

public struct MetadataEnrichmentConfig: Sendable {
    public var disabledSources: Set<MetadataSource>
    public var order: [MetadataSource]
    public var usesGlobalOrder: Bool
    public var preferOnlineArtwork: Bool
    public var priority: MetadataPriorityPolicy

    public init(
        disabledSources: Set<MetadataSource> = [],
        order: [MetadataSource] = MetadataEnrichmentConfig.defaultBaseOrder,
        usesGlobalOrder: Bool = false,
        preferOnlineArtwork: Bool = true,
        priority: MetadataPriorityPolicy = MetadataEnrichmentConfig.defaultPriority
    ) {
        self.disabledSources = disabledSources
        self.order = order
        self.usesGlobalOrder = usesGlobalOrder
        self.preferOnlineArtwork = preferOnlineArtwork
        self.priority = priority
    }

    public static let defaultPriority: MetadataPriorityPolicy = CurrentMetadataPriority.policy

    public static let defaultBaseOrder: [MetadataSource] = [
        .tvdb, .tmdb, .anilist, .tvmaze, .kitsu, .wikidata, .wikipedia, .omdb, .deezer, .musicbrainz, .fanart,
    ]

    public func isEnabled(_ source: MetadataSource) -> Bool {
        !disabledSources.contains(source)
    }

    public func orderedSources(for field: MetadataField, query: MetadataQuery) -> [MetadataSource] {
        if usesGlobalOrder {
            return order.filter { !disabledSources.contains($0) }
        }
        let context = MetadataPriorityContext(rawValue: Self.contextRawValue(for: field, query: query))
        let ruled = priority.sources(for: Self.ruleField(for: field), context: context)
        var ordered: [MetadataSource] = []
        var seen: Set<MetadataSource> = []
        for source in ruled + order where seen.insert(source).inserted {
            ordered.append(source)
        }
        return ordered.filter { !disabledSources.contains($0) }
    }

    public func precedenceSources(for field: MetadataField, query: MetadataQuery) -> [MetadataSource] {
        let online = orderedSources(for: field, query: query)
        let local: [MetadataSource] = [.localNFO, .server, .localArtwork, .embedded]
        guard Self.isArtwork(field), preferOnlineArtwork else {
            return local + online
        }
        return online + local
    }

    public static func isArtwork(_ field: MetadataField) -> Bool {
        field == .posterURL
            || field == .backdropURL
            || field == .homeHero
            || field == .detailBackdrop
            || field == .logoURL
            || field == .episodeThumbnail
            || field == .seasonPoster
            || field == .banner
    }

    static func contextRawValue(for field: MetadataField, query: MetadataQuery) -> String {
        let type = query.contentType.rawValue
        if let kind = artworkKind(for: field) {
            return "artwork.\(type).\(kind.rawValue)"
        }
        if field == .overview {
            return "overview.\(type)"
        }
        return "\(field.rawValue).\(type)"
    }

    static func artworkKind(for field: MetadataField) -> ArtworkKind? {
        switch field {
        case .posterURL, .seasonPoster: return .poster
        case .backdropURL, .homeHero, .detailBackdrop, .banner: return .hero
        case .logoURL: return .logo
        case .episodeThumbnail: return .thumbnail
        default: return nil
        }
    }

    static func ruleField(for field: MetadataField) -> MetadataField {
        switch artworkKind(for: field) {
        case .hero: return .backdropURL
        case .poster: return .posterURL
        case .thumbnail: return .episodeThumbnail
        case .logo: return .logoURL
        case .none: return field
        }
    }

    // MARK: - User overrides

    public func merged(withUserOverrides overrides: MetadataProviderSettings) -> MetadataEnrichmentConfig {
        guard overrides.orderMode == .custom else {
            var recommended = self
            recommended.preferOnlineArtwork = overrides.preferOnlineArtwork
            return recommended
        }

        let known = Set(order)
        let userEnabled = overrides.enabledOrder.map { MetadataSource(rawValue: $0) }.filter { known.contains($0) }
        let userDisabled = overrides.disabledOrder.map { MetadataSource(rawValue: $0) }.filter { known.contains($0) }
        let userEnabledSet = Set(userEnabled)

        var effectiveDisabled = disabledSources
        for source in userDisabled { effectiveDisabled.insert(source) }
        for source in userEnabledSet { effectiveDisabled.remove(source) }

        var seen: Set<MetadataSource> = []
        var enabledEffective: [MetadataSource] = []
        for source in userEnabled where !effectiveDisabled.contains(source) && seen.insert(source).inserted {
            enabledEffective.append(source)
        }
        for source in order where !effectiveDisabled.contains(source) && seen.insert(source).inserted {
            enabledEffective.append(source)
        }
        var disabledTrail: [MetadataSource] = []
        for source in userDisabled where effectiveDisabled.contains(source) && seen.insert(source).inserted {
            disabledTrail.append(source)
        }
        for source in order where effectiveDisabled.contains(source) && seen.insert(source).inserted {
            disabledTrail.append(source)
        }
        let effectiveOrder = enabledEffective + disabledTrail

        return MetadataEnrichmentConfig(
            disabledSources: effectiveDisabled,
            order: effectiveOrder,
            usesGlobalOrder: true,
            preferOnlineArtwork: overrides.preferOnlineArtwork,
            priority: priority
        )
    }

    // MARK: - Bundle resolution

    public static func resolved(bundle: Bundle = .main) -> MetadataEnrichmentConfig {
        var disabled: Set<MetadataSource> = []
        if let raw = bundle.object(forInfoDictionaryKey: "MetadataProviderRoles") as? String {
            disabled = parseDisabledSources(raw)
        }
        return MetadataEnrichmentConfig(disabledSources: disabled)
    }

    static func parseDisabledSources(_ raw: String) -> Set<MetadataSource> {
        var disabled: Set<MetadataSource> = []
        for pair in raw.split(separator: ",") {
            let parts = pair.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count == 2, !parts[0].isEmpty else { continue }
            if parts[1].lowercased() == "disabled" {
                disabled.insert(MetadataSource(rawValue: parts[0]))
            }
        }
        return disabled
    }
}
