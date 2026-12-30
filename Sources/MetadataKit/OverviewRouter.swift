import Foundation
import CoreModels

public actor OverviewRouter {
    public static let shared = OverviewRouter()

    private var cache: [String: SourcedValue<String>?] = [:]

    public init() {}

    public func overview(for item: MediaItem) async -> String? {
        await overview(for: MetadataQuery(item))
    }

    public func sourcedOverview(for item: MediaItem) async -> SourcedValue<String>? {
        await sourcedOverview(for: MetadataQuery(item))
    }

    public func overview(for query: MetadataQuery) async -> String? {
        await sourcedOverview(for: query)?.value
    }

    public func sourcedOverview(for query: MetadataQuery) async -> SourcedValue<String>? {
        let key = cacheKey(for: query)
        if let hit = cache[key] { return hit }
        let text = await resolve(query)
        cache[key] = text
        return text
    }

    // MARK: - Routing

    private func resolve(_ query: MetadataQuery) async -> SourcedValue<String>? {
        let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        for source in CurrentMetadataPriority.overviewSources(for: query.contentType) {
            switch source {
            case .tvmaze:
                if let value = await Self.tvmazeOverview(for: query) { return value }
            case .wikipedia:
                if let value = await Self.wikipediaOverview(for: query) {
                    return SourcedValue(value: value, source: .wikipedia)
                }
            default:
                continue
            }
        }
        return nil
    }

    private func cacheKey(for query: MetadataQuery) -> String {
        var parts: [String] = ["overview", query.contentType.rawValue]
        if let tmdb = query.providerIDs.providerID(.tmdb) ?? query.providerIDs.providerID(.seriesTmdb) {
            parts.append("tmdb:\(tmdb)")
        } else if let imdb = query.providerIDs.providerID(.imdb) {
            parts.append("imdb:\(imdb)")
        } else {
            parts.append("t:\(query.title.lowercased())|y:\(query.year.map(String.init) ?? "")")
        }
        if query.contentType == .tvShow, let s = query.seasonNumber, let e = query.episodeNumber {
            parts.append("s\(s)e\(e)")
        }
        return parts.joined(separator: "|")
    }

    // MARK: - TVmaze (western TV)

    private static func tvmazeOverview(
        for query: MetadataQuery
    ) async -> SourcedValue<String>? {
        guard let show = await tvmazeShow(for: query) else { return nil }
        if let season = query.seasonNumber, let episode = query.episodeNumber,
           let url = URL(string: "https://api.tvmaze.com/shows/\(show.id)/episodebynumber?season=\(season)&number=\(episode)"),
           let ep = await MetadataHTTP.get(TVmazeEpisode.self, url: url),
           let text = strippedHTML(ep.summary) {
            return SourcedValue(value: text, source: .tvmaze, sourceURL: url)
        }
        guard let text = strippedHTML(show.summary) else { return nil }
        return SourcedValue(
            value: text,
            source: .tvmaze,
            sourceURL: URL(string: "https://api.tvmaze.com/shows/\(show.id)")
        )
    }

    private static func tvmazeShow(for query: MetadataQuery) async -> TVmazeShow? {
        if let imdb = query.providerIDs.providerID(.imdb), !imdb.isEmpty,
           let url = URL(string: "https://api.tvmaze.com/lookup/shows?imdb=\(imdb)"),
           let show = await MetadataHTTP.get(TVmazeShow.self, url: url) {
            return show
        }
        guard let escaped = metadataEscaped(query.title),
              let url = URL(string: "https://api.tvmaze.com/singlesearch/shows?q=\(escaped)")
        else { return nil }
        return await MetadataHTTP.get(TVmazeShow.self, url: url)
    }

    private struct TVmazeShow: Decodable {
        let id: Int
        let summary: String?
    }

    private struct TVmazeEpisode: Decodable {
        let summary: String?
    }

    // MARK: - Wikipedia (movies / anime / unknown)

    private static func wikipediaOverview(for query: MetadataQuery) async -> String? {  // l10n:content — plot/overview text sourced from Wikipedia, rendered verbatim like MediaItem.overview
        await WikipediaEnrichmentProvider().enrich(query, missing: [.overview]).overview?.value
    }

    // MARK: - Helpers

    static func strippedHTML(_ html: String?) -> String? {
        guard let html else { return nil }
        var text = html.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression
        )
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
                        "&#39;": "'", "&apos;": "'", "&nbsp;": " "]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
