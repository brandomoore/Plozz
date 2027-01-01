import CoreModels
import CoreNetworking
import Foundation

public actor DetailMetadataResolver {
    private let providerConfig: @Sendable () -> MetadataProviderConfig
    private let settingsStore: any MetadataProviderSettingsStoring
    private let runtime: MetadataProviderRuntime
    private let baseline: MetadataEnrichmentConfig

    public init(
        providerConfig: @escaping @Sendable () -> MetadataProviderConfig,
        settingsStore: any MetadataProviderSettingsStoring = MetadataProviderSettingsStore()
    ) {
        self.init(providerConfig: providerConfig, settingsStore: settingsStore,
                  runtime: .makeDefault(), baseline: .resolved())
    }

    package init(
        providerConfig: @escaping @Sendable () -> MetadataProviderConfig,
        settingsStore: any MetadataProviderSettingsStoring,
        runtime: MetadataProviderRuntime,
        baseline: MetadataEnrichmentConfig
    ) {
        self.providerConfig = providerConfig
        self.settingsStore = settingsStore
        self.runtime = runtime
        self.baseline = baseline
    }

    package static let creditFields: Set<MetadataField> = [.cast, .directors, .writers, .producers, .composers]

    public func resolve(
        _ item: MediaItem, language: String = Locale.current.identifier
    ) async -> MetadataEnrichment {
        await resolve(Self.missingFields(in: item).union(Self.refreshableTextFields(in: item)), for: item, language: language)
    }

    package func credits(for item: MediaItem, language: String) async -> MetadataEnrichment {
        await resolve(Self.missingFields(in: item).intersection(Self.creditFields), for: item, language: language)
    }

    package func facts(for item: MediaItem, language: String) async -> MetadataEnrichment {
        let missing = Self.missingFields(in: item).union(Self.refreshableTextFields(in: item))
        return await resolve(missing.subtracting(Self.creditFields), for: item, language: language)
    }

    private func resolve(_ missing: Set<MetadataField>, for item: MediaItem, language: String) async -> MetadataEnrichment {
        guard !missing.isEmpty, !Task.isCancelled else { return MetadataEnrichment() }
        let capabilities = Set(missing.compactMap(MetadataCapability.covering))
        let providers = ProductionMetadataProviders.make(
            providerConfig: providerConfig(),
            cache: runtime.resultCache,
            breakerRegistry: runtime.breakerRegistry
        ).filter { !$0.capabilities.isDisjoint(with: capabilities) }
        let pipeline = MetadataEnrichmentPipeline(
            providers: providers,
            config: baseline.merged(withUserOverrides: settingsStore.load())
        )
        return await pipeline.enrich(
            Self.metadataQuery(for: item).forMetadataLanguage(language),
            requesting: missing, tier: .foregroundFill
        )
    }

    public func promotedMovie(title: String, year: Int) async throws -> MediaItem? {
        guard MetadataEnrichmentConfig.resolved().merged(withUserOverrides: settingsStore.load()).isEnabled(.tmdb)
        else { return nil }
        return try await TMDbDiscoveryProvider(access: providerConfig().tmdb).promotedMovie(title: title, year: year)
    }

    public func promotedMovie(tmdbID: Int) async throws -> MediaItem? {
        guard MetadataEnrichmentConfig.resolved().merged(withUserOverrides: settingsStore.load()).isEnabled(.tmdb)
        else { return nil }
        return try await TMDbDiscoveryProvider(access: providerConfig().tmdb)
            .title(tmdbID: tmdbID, kind: .movie, language: Locale.current.identifier)
    }

    public func trailers(for item: MediaItem, limit: Int = 6) async -> [MediaItem] {
        guard item.allowsTitleBasedMetadataMatching,
              [.movie, .video, .series].contains(item.kind), !Task.isCancelled,
              baseline.merged(withUserOverrides: settingsStore.load()).isEnabled(.tmdb) else { return [] }
        do {
            let provider = TMDbMetadataProvider(access: providerConfig().tmdb)
            let ids = try await provider.trailerVideoIDs(for: MetadataQuery(item), limit: limit)
            return ids.map {
                MediaItem.youTubeTrailer(
                    videoID: $0, title: item.title,
                    parentTitle: item.title, posterURL: item.posterURL
                )
            }
        } catch is CancellationError {
            return []
        } catch {
            PlozzLog.networking.error("Trailer metadata lookup failed; retaining available server trailers.")
            return []
        }
    }

    public func seasonOverviews(
        for series: MediaItem, season: Int, missing: Set<Int>, language: String
    ) async -> [Int: SourcedValue<String>] {
        guard series.kind == .series, season >= 0, !missing.isEmpty, !OfflineMode.shared.isEnabled else { return [:] }
        let query = MetadataQuery(series).forMetadataLanguage(language)
        let config = baseline.merged(withUserOverrides: settingsStore.load())
        let sources = config.orderedSources(for: .overview, query: query).filter { $0 == .tmdb || $0 == .tvmaze }
        let tmdb = TMDbMetadataProvider(access: providerConfig().tmdb)
        let languages = LanguageMatch.matches(language, "en") ? [language] : [language, "en"]
        var result: [Int: SourcedValue<String>] = [:]
        for language in languages {
            for source in sources {
                guard !Task.isCancelled, !OfflineMode.shared.isEnabled else { return [:] }
                do {
                    let batch: [Int: SourcedValue<String>]
                    switch source {
                    case .tmdb:
                        guard let id = series.providerID(.tmdb).flatMap(Int.init) else { continue }
                        batch = try await tmdb.seasonOverviews(seriesID: id, season: season, language: language)
                    case .tvmaze where LanguageMatch.matches(language, "en"):
                        batch = try await TVmazeClient().seasonOverviews(for: query, season: season)
                    default: continue
                    }
                    result.merge(batch.filter { missing.contains($0.key) }) { first, _ in first }
                    if result.count == missing.count { return result }
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return [:] }
                    PlozzLog.networking.error("Season episode descriptions unavailable from \(source.rawValue); trying fallback.")
                }
            }
        }
        return result
    }

    static func metadataQuery(for item: MediaItem) -> MetadataQuery {
        let query = MetadataQuery(item)
        guard item.kind == .episode || item.kind == .season else { return query }
        let hasSeriesTitle = item.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return MetadataQuery(
            contentType: query.contentType, kind: query.kind,
            title: hasSeriesTitle ? query.title : "", alternateTitle: query.alternateTitle,
            year: query.year, seasonNumber: query.seasonNumber, episodeNumber: query.episodeNumber,
            animeIDs: query.animeIDs, providerIDs: query.seriesScoped.providerIDs
        )
    }

    public static func missingFields(in item: MediaItem) -> Set<MetadataField> {
        switch item.kind {
        case .movie, .series, .season, .episode: break
        default: return []
        }
        var missing = Set<MetadataField>()
        if item.overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            missing.insert(.overview)
        }
        if item.cast.isEmpty { missing.insert(.cast) }
        let roles = Set(item.people.compactMap { MediaCrewRole(kind: $0.kind) })
        if !roles.contains(.director) { missing.insert(.directors) }
        if !roles.contains(.writer) { missing.insert(.writers) }
        if roles.isDisjoint(with: [.producer, .executiveProducer]) { missing.insert(.producers) }
        if roles.isDisjoint(with: [.composer, .music]) { missing.insert(.composers) }
        if item.studios.isEmpty { missing.insert(.studios) }
        if item.genres.isEmpty { missing.insert(.genres) }
        if item.kind == .movie || item.kind == .series,
           item.originalLanguage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            missing.insert(.originalLanguage)
        }
        if item.kind == .series {
            if item.seriesStatus == nil { missing.insert(.seriesStatus) }
            if (item.catalogSeasonCount ?? 0) <= 0 { missing.insert(.catalogSeasonCount) }
            if (item.catalogEpisodeCount ?? 0) <= 0 { missing.insert(.catalogEpisodeCount) }
        }
        return missing
    }

    public static func refreshableTextFields(in item: MediaItem, isDiscoverySeed: Bool = false) -> Set<MetadataField> {
        let external: Set<MetadataSource> = [.tvdb, .tmdb, .tvmaze, .wikipedia, .wikidata, .anilist, .kitsu, .mal, .omdb, .trakt, .wetrakr]
        var fields: [MetadataField] = [.overview, .genres, .taglines]
        if item.kind == .movie || item.kind == .series || item.kind == .video { fields.append(.title) }
        return Set(fields.filter { field in
            if let source = item.metadataProvenance[field]?.source { return external.contains(source) }
            return isDiscoverySeed && item.sourceAccountID == nil && !item.locallyValidatedPlayableSource
        })
    }

    package static func awaitsText(for item: MediaItem) -> Bool {
        !refreshableTextFields(in: item).union(missingFields(in: item)).isDisjoint(with: [.title, .overview, .genres])
    }

    public static func applying(
        _ enrichment: MetadataEnrichment, to item: MediaItem,
        refreshExternalText: Bool = false, isDiscoverySeed: Bool = false
    ) -> MediaItem {
        var copy = item
        let missing = missingFields(in: item).union(
            refreshExternalText ? refreshableTextFields(in: item, isDiscoverySeed: isDiscoverySeed) : []
        )
        if missing.contains(.title), let title = enrichment.title,
           !title.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.title = title.value
            copy.metadataProvenance.set(title, for: .title)
        }
        if missing.contains(.taglines), let tagline = enrichment.tagline,
           !tagline.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.taglines = [tagline.value]
            copy.metadataProvenance.set(tagline, for: .taglines)
        }
        if missing.contains(.overview), let overview = enrichment.overview,
           !overview.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.overview = overview.value
            copy.metadataProvenance.set(overview, for: .overview)
        }
        for (field, people) in [
            (MetadataField.cast, enrichment.cast),
            (.directors, enrichment.directors),
            (.writers, enrichment.writers),
            (.producers, enrichment.producers),
            (.composers, enrichment.composers)
        ] {
            guard missing.contains(field), let people, !people.value.isEmpty else { continue }
            copy.people.append(contentsOf: people.value)
            copy.metadataProvenance.set(people, for: field)
        }
        if let references = enrichment.creditReferences, references.source == .tmdb {
            copy.people = reconcilingCredits(copy.people, references: references.value)
        }
        if missing.contains(.studios), let studios = enrichment.studios, !studios.value.isEmpty {
            copy.studios = studios.value
            copy.metadataProvenance.set(studios, for: .studios)
        }
        if missing.contains(.genres), let genres = enrichment.genres, !genres.value.isEmpty {
            copy.genres = genres.value
            copy.metadataProvenance.set(genres, for: .genres)
        }
        if missing.contains(.originalLanguage), let language = enrichment.originalLanguage,
           !language.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.originalLanguage = language.value
            copy.metadataProvenance.set(language, for: .originalLanguage)
        }
        if missing.contains(.seriesStatus), let status = enrichment.seriesStatus {
            copy.seriesStatus = status.value
            copy.metadataProvenance.set(status, for: .seriesStatus)
        }
        if missing.contains(.catalogSeasonCount), let count = enrichment.catalogSeasonCount, count.value > 0 {
            copy.catalogSeasonCount = count.value
            copy.metadataProvenance.set(count, for: .catalogSeasonCount)
        }
        if missing.contains(.catalogEpisodeCount), let count = enrichment.catalogEpisodeCount, count.value > 0 {
            copy.catalogEpisodeCount = count.value
            copy.metadataProvenance.set(count, for: .catalogEpisodeCount)
        }
        return copy
    }

    private static func reconcilingCredits(_ people: [MediaPerson], references: [MediaPerson]) -> [MediaPerson] {
        func name(_ person: MediaPerson) -> String {
            person.name.precomposedStringWithCanonicalMapping
                .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        func role(_ person: MediaPerson) -> String? {
            person.isCast ? "actor" : MediaCrewRole(kind: person.kind).map { "crew.\($0.rawValue)" }
        }
        let referenceGroups = Dictionary(grouping: references, by: name)
        let nativeGroups = Dictionary(grouping: people.indices.filter {
            !people[$0].id.hasPrefix("tmdb:person:")
        }, by: { name(people[$0]) })
        var result = people
        for (name, indices) in nativeGroups {
            guard !name.isEmpty, let candidates = referenceGroups[name],
                  let identity = candidates.first?.id, identity.hasPrefix("tmdb:person:"),
                  Set(candidates.map(\.id)).count == 1 else { continue }
            let nativeIdentities = Set(indices.map {
                let person = people[$0]
                let external = person.externalID?.trimmingCharacters(in: .whitespacesAndNewlines)
                return external.flatMap { $0.isEmpty ? nil : $0 } ?? person.id
            })
            guard nativeIdentities.count == 1,
                  indices.allSatisfy({ people[$0].creditIdentity == nil || people[$0].creditIdentity == identity }),
                  indices.contains(where: { index in
                      guard let nativeRole = role(people[index]) else { return false }
                      return candidates.contains { role($0) == nativeRole }
                  }) else { continue }
            for index in indices { result[index].creditIdentity = identity }
        }
        return result
    }
}
