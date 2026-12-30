import Foundation
import CoreModels
import CoreNetworking

public extension MetadataQuery {
    var enrichmentCacheKey: String {
        var ids: [String] = []
        if let anilist = animeIDs.anilist { ids.append("anime-anilist:\(anilist)") }
        if let mal = animeIDs.mal { ids.append("anime-mal:\(mal)") }
        if let anidb = animeIDs.anidb { ids.append("anime-anidb:\(anidb)") }
        if let kitsu = animeIDs.kitsu { ids.append("anime-kitsu:\(kitsu.utf8.count):\(kitsu)") }
        for namespace in ProviderIDNamespace.allCases {
            guard let raw = providerIDs.providerID(namespace) else { continue }
            let value = Self.normalizedIdentity(raw, namespace: namespace) ?? raw
            ids.append("\(namespace.rawValue):\(value.utf8.count):\(value)")
        }
        var parts = [contentType.rawValue, kind.rawValue, "text-language-v2:\(metadataLanguage)"]
        if let scheduleStartDate {
            parts.append("schedule-from:\(scheduleStartDate.timeIntervalSince1970)")
        }
        if ids.isEmpty {
            parts.append("t:\(title.lowercased())|y:\(year.map(String.init) ?? "")")
        } else {
            parts.append(contentsOf: ids)
        }
        switch kind {
        case .season:
            parts.append("s\(seasonNumber.map(String.init) ?? "?")")
        case .episode:
            parts.append("s\(seasonNumber.map(String.init) ?? "?")e\(episodeNumber.map(String.init) ?? "?")")
        default: break
        }
        return parts.joined(separator: "|")
    }

    func mergingProviderIDs(_ additionalIDs: [String: String]) -> MetadataQuery {
        guard !additionalIDs.isEmpty else { return self }
        var merged = providerIDs
        var additions = additionalIDs
        additions.removeProviderIDs(in: Set(ProviderIDNamespace.allCases.filter {
            providerIDs.providerID($0) != nil
        }))
        for (key, value) in additions where merged[key] == nil {
            merged[key] = value
        }
        guard merged.count != providerIDs.count else { return self }
        return MetadataQuery(
            contentType: contentType,
            kind: kind,
            title: title,
            alternateTitle: alternateTitle,
            year: year,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            animeIDs: animeIDs,
            providerIDs: merged,
            episodeHints: episodeHints,
            titleAlternates: titleAlternates,
            artworkLanguage: artworkLocale,
            metadataLanguage: metadataLanguage,
            scheduleStartDate: scheduleStartDate
        )
    }

    internal func hasConflictingIdentity(with candidate: [String: String]) -> Bool {
        var known = seriesScoped.providerIDs
        for (namespace, id): (ProviderIDNamespace, Int?) in [
            (.aniList, animeIDs.anilist), (.myAnimeList, animeIDs.mal), (.aniDB, animeIDs.anidb)
        ] where known.providerID(namespace) == nil {
            if let id { known[namespace.canonicalKey] = String(id) }
        }
        for namespace in ProviderIDNamespace.allCases {
            guard let mine = known.providerID(namespace).flatMap({ Self.normalizedIdentity($0, namespace: namespace) }),
                  let theirs = candidate.providerID(namespace).flatMap({ Self.normalizedIdentity($0, namespace: namespace) }) else {
                continue
            }
            if mine != theirs { return true }
        }
        return false
    }

    private static func normalizedIdentity(_ value: String, namespace: ProviderIDNamespace) -> String? {
        switch namespace {
        case .imdb, .seriesImdb:
            return TVmazeClient.isIMDbID(value) ? value.lowercased() : nil
        case .tmdb, .tvdb, .tvmaze, .aniList, .myAnimeList, .aniDB,
             .seriesTmdb, .seriesTvdb, .seriesTvmaze, .seriesAniList, .seriesMal, .seriesAniDB:
            guard let id = Int(value), id > 0 else { return nil }
            return String(id)
        default:
            return nil
        }
    }
}

public actor MetadataEnrichmentPipeline {
    private let providers: [MetadataSource: any MetadataEnrichmentProvider]
    private let config: MetadataEnrichmentConfig

    public init(
        providers: [any MetadataEnrichmentProvider],
        config: MetadataEnrichmentConfig = MetadataEnrichmentConfig()
    ) {
        self.providers = Dictionary(
            providers.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.config = config
    }

    public var registeredSources: Set<MetadataSource> { Set(providers.keys) }

    public func enrich(
        _ query: MetadataQuery,
        present: Set<MetadataField> = [],
        requesting requested: Set<MetadataField>,
        tier: MetadataWorkTier
    ) async -> MetadataEnrichment {
        var result = MetadataEnrichment()
        var remaining = requested.subtracting(present)
        guard !remaining.isEmpty else { return result }

        var triedForField: [MetadataField: Set<MetadataSource>] = [:]

        while !remaining.isEmpty, !Task.isCancelled {
            guard let round = nextRound(remaining: remaining, query: query, tier: tier, tried: triedForField) else {
                break
            }
            for field in round.fields { triedForField[field, default: []].insert(round.source) }
            guard let provider = providers[round.source] else { break }

            let threaded = query.mergingProviderIDs(result.externalIDs.mapValues(\.value))
            var enrichment: MetadataEnrichment
            if query.scheduleStartDate != nil, round.fields.contains(.nextAiringEpisode) {
                let response = await provider.enrichReporting(threaded, missing: round.fields)
                enrichment = response.enrichment
                if case .failure = response.health { enrichment.calendarScheduleAvailable = false }
            } else {
                enrichment = await provider.enrich(threaded, missing: round.fields)
            }
            if !Self.supportsTextLanguage(query, source: round.source) {
                enrichment.title = nil
                enrichment.overview = nil
                enrichment.genres = nil
                enrichment.tagline = nil
            }
            if !Self.supportsOverviewScope(query, source: round.source) {
                enrichment.overview = nil
            }
            guard !threaded.hasConflictingIdentity(with: enrichment.externalIDs.mapValues(\.value)) else {
                PlozzLog.networking.error("Metadata enrichment rejected conflicting identity from \(round.source.rawValue); trying the next source.")
                continue
            }
            result.fillMissing(from: enrichment, skipping: present)
            remaining = requested.subtracting(present).subtracting(result.filledFields)
        }
        let untranslated = remaining.intersection(Self.localizedTextFields)
        if !untranslated.isEmpty, !Task.isCancelled, !LanguageMatch.matches(query.metadataLanguage, "en") {
            let fallback = await enrich(
                query.mergingProviderIDs(result.externalIDs.mapValues(\.value)).forMetadataLanguage("en"),
                present: present.union(result.filledFields),
                requesting: untranslated,
                tier: tier
            )
            result.fillMissing(from: fallback, skipping: present.union(result.filledFields))
        }
        return result
    }

    private func nextRound(
        remaining: Set<MetadataField>,
        query: MetadataQuery,
        tier: MetadataWorkTier,
        tried: [MetadataField: Set<MetadataSource>]
    ) -> (source: MetadataSource, fields: Set<MetadataField>)? {
        struct Front { let source: MetadataSource; let rank: Int; let field: MetadataField }
        var fronts: [Front] = []
        for field in remaining {
            let chain = config.orderedSources(for: field, query: query)
            for (rank, source) in chain.enumerated() {
                guard let provider = providers[source],
                      provider.policy.eligibleTiers.contains(tier),
                      provider.supports(field, at: tier),
                      !Self.localizedTextFields.contains(field) || Self.supportsTextLanguage(query, source: source),
                      field != .overview || Self.supportsOverviewScope(query, source: source),
                      !(tried[field]?.contains(source) ?? false)
                else { continue }
                fronts.append(Front(source: source, rank: rank, field: field))
                break
            }
        }
        guard let chosen = fronts.min(by: { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.field.rawValue != rhs.field.rawValue { return lhs.field.rawValue < rhs.field.rawValue }
            return lhs.source.rawValue < rhs.source.rawValue
        }) else { return nil }

        let fields = Set(fronts.filter { $0.source == chosen.source }.map(\.field))
        return (chosen.source, fields)
    }

    private static let localizedTextFields: Set<MetadataField> = [.title, .overview, .genres, .taglines]

    private static func supportsTextLanguage(_ query: MetadataQuery, source: MetadataSource) -> Bool {
        Locale.Language(identifier: query.metadataLanguage).languageCode?.identifier == "en"
            || [.tmdb, .tvdb, .wikipedia, .server, .localNFO].contains(source)
    }

    private static func supportsOverviewScope(_ query: MetadataQuery, source: MetadataSource) -> Bool {
        guard query.kind == .episode || query.kind == .season else { return true }
        return [.tmdb, .server, .localNFO].contains(source)
            || (query.kind == .episode && source == .tvmaze)
    }
}
