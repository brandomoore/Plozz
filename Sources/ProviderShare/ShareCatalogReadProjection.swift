import Foundation
import SQLite3
import CoreModels
import MetadataKit

enum ShareCatalogReadProjection {
    struct LocalFieldRow {
        var source: MetadataSource
        var valueJSON: String
    }

    static func metadataValueMatches(
        field: MetadataField,
        valueJSON: String,
        record: EnrichmentRecord
    ) -> Bool {
        switch field {
        case .title:
            return CatalogJSON.decode(String.self, valueJSON) == record.title
        case .overview:
            return CatalogJSON.decode(String.self, valueJSON) == record.overview
        case .genres:
            return CatalogJSON.decode([String].self, valueJSON) == record.genres
        case .runtime:
            return CatalogJSON.decode(TimeInterval.self, valueJSON) == record.runtime
        case .posterURL:
            return CatalogJSON.decode(URL.self, valueJSON) == record.posterURL
        case .backdropURL:
            return CatalogJSON.decode(URL.self, valueJSON) == record.backdropURL
        case .logoURL:
            return CatalogJSON.decode(URL.self, valueJSON) == record.logoURL
        case .cast:
            return CatalogJSON.decode([MediaPerson].self, valueJSON) == record.cast
        default:
            let prefix = "providerID."
            guard field.rawValue.hasPrefix(prefix) else { return false }
            let namespace = String(field.rawValue.dropFirst(prefix.count))
            guard let value = record.providerIDs.first(where: {
                $0.key.lowercased() == namespace
            })?.value else { return false }
            return CatalogJSON.decode(String.self, valueJSON) == value
        }
    }

    static func enrichmentRecord(fromColumns stmt: OpaquePointer?, startingAt base: Int32) -> EnrichmentRecord? {
        let allNull = (0..<9).allSatisfy { sqlite3_column_type(stmt, base + $0) == SQLITE_NULL }
        if allNull { return nil }
        var rec = EnrichmentRecord()
        rec.providerIDs = CatalogJSON.decode([String: String].self, CatalogConnection.columnText(stmt, base + 0)) ?? [:]
        rec.overview = CatalogConnection.columnText(stmt, base + 1)
        rec.genres = CatalogJSON.decode([String].self, CatalogConnection.columnText(stmt, base + 2)) ?? []
        if sqlite3_column_type(stmt, base + 3) != SQLITE_NULL { rec.runtime = sqlite3_column_double(stmt, base + 3) }
        rec.posterURL = CatalogConnection.columnText(stmt, base + 4).flatMap(URL.init(string:))
        rec.backdropURL = CatalogConnection.columnText(stmt, base + 5).flatMap(URL.init(string:))
        rec.logoURL = CatalogConnection.columnText(stmt, base + 6).flatMap(URL.init(string:))
        rec.title = CatalogConnection.columnText(stmt, base + 7)
        rec.cast = CatalogJSON.decode([MediaPerson].self, CatalogConnection.columnText(stmt, base + 8)) ?? []
        return rec
    }

    static func recognizedRatingSource(_ raw: String) -> RatingSource? {
        switch raw.lowercased() {
        case "imdb": return .imdb
        case "tmdb", "themoviedb": return .tmdb
        default: return nil
        }
    }

    static func ratingScale(forMax max: Double) -> RatingScale {
        if abs(max - 100) < 0.001 { return .outOfHundred }
        if abs(max - 5) < 0.001 { return .outOfFive }
        return .outOfTen
    }

    static func applyLocalMetadata(_ item: MediaItem, _ fields: [MetadataField: LocalFieldRow]) -> MediaItem {
        var copy = item
        func attribution(for field: MetadataField) -> MetadataAttribution? {
            fields[field].map { MetadataAttribution(source: $0.source, sourceURL: nil) }
        }
        if let row = fields[.title], let value = CatalogJSON.decode(String.self, row.valueJSON), !value.isEmpty {
            copy.title = value
            copy.metadataProvenance[.title] = attribution(for: .title)
        }
        if let row = fields[.originalTitle], let value = CatalogJSON.decode(String.self, row.valueJSON), !value.isEmpty {
            copy.originalTitle = value
            copy.metadataProvenance[.originalTitle] = attribution(for: .originalTitle)
        }
        if let row = fields[.overview], let value = CatalogJSON.decode(String.self, row.valueJSON), !value.isEmpty {
            copy.overview = value
            copy.metadataProvenance[.overview] = attribution(for: .overview)
        }
        if let row = fields[.genres], let value = CatalogJSON.decode([String].self, row.valueJSON), !value.isEmpty {
            copy.genres = value
            copy.metadataProvenance[.genres] = attribution(for: .genres)
        }
        if let row = fields[.studios], let value = CatalogJSON.decode([String].self, row.valueJSON), !value.isEmpty {
            copy.studios = value
            copy.metadataProvenance[.studios] = attribution(for: .studios)
        }
        if let row = fields[.tags], let value = CatalogJSON.decode([String].self, row.valueJSON), !value.isEmpty {
            copy.tags = value
            copy.metadataProvenance[.tags] = attribution(for: .tags)
        }
        if let row = fields[.runtime], let value = CatalogJSON.decode(TimeInterval.self, row.valueJSON), value > 0 {
            copy.runtime = value
            copy.metadataProvenance[.runtime] = attribution(for: .runtime)
        }
        if let row = fields[.productionYear], let value = CatalogJSON.decode(Int.self, row.valueJSON) {
            copy.productionYear = value
            copy.metadataProvenance[.productionYear] = attribution(for: .productionYear)
        }
        if let row = fields[.premiereDate],
           let value = CatalogJSON.decode(String.self, row.valueJSON),
           let date = MediaItem.calendarDayReleaseDate(from: value) {
            copy.releaseDate = date
            copy.metadataProvenance[.premiereDate] = attribution(for: .premiereDate)
        }
        if item.kind == .episode {
            if let row = fields[.seasonNumber], let value = CatalogJSON.decode(Int.self, row.valueJSON) {
                copy.seasonNumber = value
                copy.metadataProvenance[.seasonNumber] = attribution(for: .seasonNumber)
            }
            if let row = fields[.episodeNumber], let value = CatalogJSON.decode(Int.self, row.valueJSON) {
                copy.episodeNumber = value
                copy.metadataProvenance[.episodeNumber] = attribution(for: .episodeNumber)
            }
        }
        if let row = fields[.ratings], let value = CatalogJSON.decode([ParsedNFORating].self, row.valueJSON), !value.isEmpty {
            let recognized: [ExternalRating] = value.compactMap { rating in
                guard let source = recognizedRatingSource(rating.source), rating.max > 0 else { return nil }
                return ExternalRating(
                    source: source,
                    value: rating.value,
                    scale: ratingScale(forMax: rating.max),
                    ratingCount: rating.votes
                )
            }
            if !recognized.isEmpty {
                copy.ratings = copy.ratings.mergedWithAuthoritative(recognized)
                copy.metadataProvenance[.ratings] = attribution(for: .ratings)
            }
        }
        for (field, row) in fields where field.rawValue.hasPrefix("providerID.") {
            guard let value = CatalogJSON.decode(String.self, row.valueJSON), !value.isEmpty else { continue }
            let namespace = String(field.rawValue.dropFirst("providerID.".count))
            copy.providerIDs = copy.providerIDs.filter {
                ShareExplicitIDPolicy.canonicalNamespace($0.key) != namespace
            }
            copy.providerIDs[ShareExplicitIDPolicy.projectedKey(namespace: namespace)] = value
            copy.metadataProvenance[field] = attribution(for: field)
        }
        return copy
    }

    /// Keep relative share paths out of portable artwork attribution, even when the local
    /// reference is credential-free.
    static func applyLocalArtwork(
        _ item: MediaItem,
        _ selections: [ArtworkSelection],
        metadataConfig: MetadataEnrichmentConfig = MetadataEnrichmentConfig()
    ) -> MediaItem {
        var copy = item
        func permitted(_ url: URL?) -> URL? {
            guard let url else { return nil }
            if let source = item.artworkMetadataSource(for: url),
               metadataConfig.disabledSources.contains(source) { return nil }
            return url
        }
        copy.posterURL = permitted(item.posterURL)
        copy.seriesPosterURL = permitted(item.seriesPosterURL)
        copy.backdropURL = permitted(item.backdropURL)
        copy.heroBackdropURL = permitted(item.heroBackdropURL)
        copy.fallbackArtworkURL = permitted(item.fallbackArtworkURL)
        copy.logoURL = permitted(item.logoURL)
        guard !selections.isEmpty else { return copy }
        var byPlacement = Dictionary(uniqueKeysWithValues: copy.artworkSelections.map { ($0.placement, $0) })
        for selection in selections where !selection.references.isEmpty {
            byPlacement[selection.placement] = selection
            let field: MetadataField
            switch selection.placement {
            case .homeHero: field = .homeHero
            case .detailBackdrop: field = .detailBackdrop
            case .episodeThumbnail: field = .episodeThumbnail
            case .poster, .seriesPoster, .seasonPoster: field = .posterURL
            case .logo: field = .logoURL
            case .banner, .seasonBanner: continue
            default: continue
            }
            let hasURL: Bool
            switch field {
            case .posterURL: hasURL = copy.posterURL != nil || copy.seriesPosterURL != nil
            case .logoURL: hasURL = copy.logoURL != nil
            default: hasURL = false
            }
            if !hasURL {
                copy.metadataProvenance[field] = MetadataAttribution(source: .localArtwork, sourceURL: nil)
            }
        }
        copy.artworkSelections = byPlacement.values.sorted { $0.placement.rawValue < $1.placement.rawValue }
        return copy
    }

    static func applyEnrichment(_ item: MediaItem, _ rec: EnrichmentRecord) -> MediaItem {
        var copy = item
        for url in [
            item.posterURL, item.seriesPosterURL, item.backdropURL,
            item.heroBackdropURL, item.fallbackArtworkURL, item.logoURL
        ].compactMap({ $0 }) {
            copy.recordArtworkMetadataSource(item.artworkMetadataSource(for: url) ?? .server, for: url)
        }
        if copy.metadataProvenance[.title] == nil {
            copy.metadataProvenance[.title] = MetadataAttribution(source: .filename)
        }
        func adopt(_ field: MetadataField, artworkURL: URL? = nil) {
            if let attribution = rec.provenance[field] {
                copy.metadataProvenance[field] = attribution
            } else if [.posterURL, .backdropURL, .logoURL].contains(field) {
                copy.metadataProvenance[field] = MetadataAttribution(source: .legacyUnknown)
            }
            if let artworkURL {
                copy.recordArtworkMetadataSource(
                    rec.provenance[field]?.source ?? .legacyUnknown, for: artworkURL
                )
            }
        }
        if !rec.providerIDs.isEmpty {
            var ids = copy.providerIDs
            for (k, v) in rec.providerIDs where ids[k] == nil {
                ids[k] = v
                adopt(.providerID(k))
            }
            if item.kind == .episode || item.kind == .season {
                ids.mergeSeriesProviderIDs(from: rec.providerIDs)
            }
            copy.providerIDs = ids
        }
        if (copy.overview?.isEmpty ?? true), item.kind != .episode, let overview = rec.overview {
            copy.overview = overview
            adopt(.overview)
        }
        if copy.genres.isEmpty, !rec.genres.isEmpty {
            copy.genres = rec.genres
            adopt(.genres)
        }
        if copy.people.isEmpty, !rec.cast.isEmpty {
            copy.people = rec.cast
            adopt(.cast)
        }
        if copy.runtime == nil, let rt = rec.runtime, item.kind == .movie {
            copy.runtime = rt
            adopt(.runtime)
        }
        if copy.posterURL == nil, let poster = rec.posterURL {
            copy.posterURL = poster
            adopt(.posterURL, artworkURL: poster)
        }
        if copy.backdropURL == nil, let backdrop = rec.backdropURL {
            copy.backdropURL = backdrop
            adopt(.backdropURL, artworkURL: backdrop)
        }
        if copy.heroBackdropURL == nil, let backdrop = rec.backdropURL {
            copy.heroBackdropURL = backdrop
            adopt(.backdropURL, artworkURL: backdrop)
        }
        if copy.logoURL == nil, let logo = rec.logoURL {
            copy.logoURL = logo
            adopt(.logoURL, artworkURL: logo)
        }
        if item.kind == .series || item.kind == .movie,
           let resolved = rec.title, !resolved.isEmpty, resolved != copy.title {
            let a = MediaItemIdentity.normalizedTitle(copy.title)
            let b = MediaItemIdentity.normalizedTitle(resolved)
            let moreSpecific = b.hasPrefix(a + " ") && !ShareTitleSimilarity.addsVariantWord(base: a, extended: b)
            if b == a || moreSpecific || ShareTitleSimilarity.titlesNearlyIdentical(copy.title, resolved) {
                copy.title = resolved
                adopt(.title)
            }
        }
        if item.kind == .episode {
            if copy.seriesPosterURL == nil, let poster = rec.posterURL {
                copy.seriesPosterURL = poster
                adopt(.posterURL, artworkURL: poster)
            }
            copy.posterURL = item.posterURL // keep episode's own (none yet) — series art via fallback field
            if copy.fallbackArtworkURL == nil, let backdrop = rec.backdropURL {
                copy.fallbackArtworkURL = backdrop
                adopt(.backdropURL, artworkURL: backdrop)
            }
        }
        return copy
    }

    static func seriesItem(key: String, title: String, library: CatalogLibrary, year: Int?) -> MediaItem {  // l10n:content — media title, feeds MediaItem.title
        MediaItem(
            id: ShareCatalogID.series(key),
            title: title,
            kind: .series,
            productionYear: year,
            seriesID: ShareCatalogID.series(key),
            libraryID: ShareCatalogID.library(library)
        )
    }

    static func episodeItem(from stmt: OpaquePointer?, seriesKey: String) -> MediaItem {
        let colCount = sqlite3_column_count(stmt)
        let relPath = CatalogConnection.columnText(stmt, 0) ?? ""
        let title = CatalogConnection.columnText(stmt, 1) ?? relPath
        var seriesTitle: String?
        var season: Int?
        var episode: Int?
        var library: CatalogLibrary = .tv
        if colCount <= 7 {
            seriesTitle = CatalogConnection.columnText(stmt, 2)
            season = CatalogConnection.columnOptInt(stmt, 3)
            episode = CatalogConnection.columnOptInt(stmt, 4)
            library = CatalogLibrary(rawValue: CatalogConnection.columnText(stmt, 5) ?? "tv") ?? .tv
        } else {
            library = CatalogLibrary(rawValue: CatalogConnection.columnText(stmt, 3) ?? "tv") ?? .tv
            seriesTitle = CatalogConnection.columnText(stmt, 5)
            season = CatalogConnection.columnOptInt(stmt, 7)
            episode = CatalogConnection.columnOptInt(stmt, 8)
        }
        return MediaItem(
            id: ShareCatalogID.file(relPath),
            title: title,
            kind: .episode,
            parentTitle: seriesTitle,
            seasonNumber: season,
            episodeNumber: episode,
            seriesID: ShareCatalogID.series(seriesKey),
            seasonID: season.map { ShareCatalogID.season(seriesKey, $0) },
            mediaInfo: colCount >= 11 ? MediaSourceMetadata(
                fileSizeBytes: sqlite3_column_int64(stmt, 10) > 0 ? sqlite3_column_int64(stmt, 10) : nil,
                fileName: CatalogConnection.columnText(stmt, 9)
            ) : nil,
            libraryID: ShareCatalogID.library(library),
            versions: ShareMediaParser.isExternalLinkFile(relPath)
                ? [MediaVersion(id: relPath, fileName: (relPath as NSString).lastPathComponent, container: "strmlnk")]
                : []
        )
    }
}
