import CoreModels
import Foundation

public struct TMDbRelatedProvider: RelatedTitlesProviding {
    public let id: MetadataSource = .tmdb
    private let provider: TMDbMetadataProvider

    public init(provider: TMDbMetadataProvider) {
        self.provider = provider
    }

    public var isEnabled: Bool { provider.isEnabled }

    public func relatedTitles(for query: MetadataQuery, limit: Int) async -> [RelatedTitle] {
        await provider.relatedTitles(for: query, limit: limit)
    }
}

public struct RelatedTitlesResolver: Sendable {
    private let providers: [any RelatedTitlesProviding]

    public init(providers: [any RelatedTitlesProviding]) {
        self.providers = providers
    }

    public func relatedTitles(for query: MetadataQuery, limit: Int = 24) async -> [RelatedTitle] {
        guard limit > 0 else { return [] }
        let active = providers.filter(\.isEnabled)
        guard !active.isEmpty else { return [] }

        // A full AniList row can have no IDs in common with a Shoko or Jellyfin library.
        // Other providers may supply the IDs needed to verify ownership.
        let perProvider: [[RelatedTitle]] = await withTaskGroup(
            of: (Int, [RelatedTitle]).self
        ) { group in
            for (index, provider) in active.enumerated() {
                group.addTask { (index, await provider.relatedTitles(for: query, limit: limit)) }
            }
            var byIndex: [Int: [RelatedTitle]] = [:]
            for await (index, titles) in group { byIndex[index] = titles }
            return active.indices.map { byIndex[$0] ?? [] }
        }

        let seedIDs = Self.identityTokens(for: query)
        var seen = Set<String>()
        var continuations: [RelatedTitle] = []
        var recommendations: [RelatedTitle] = []

        let depth = perProvider.map(\.count).max() ?? 0
        for offset in 0..<depth {
            for titles in perProvider where offset < titles.count {
                let candidate = titles[offset]
                guard !seedIDs.contains(where: Self.tokens(for: candidate).contains) else { continue }
                guard seen.insert(candidate.id).inserted else { continue }
                if candidate.isContinuation {
                    continuations.append(candidate)
                } else {
                    recommendations.append(candidate)
                }
            }
        }

        return Array((continuations + recommendations).prefix(limit))
    }

    static func tokens(for title: RelatedTitle) -> Set<String> {
        var tokens: Set<String> = []
        for namespace in Self.comparableNamespaces {
            if let value = title.providerIDs.providerID(namespace) {
                tokens.insert("\(namespace.canonicalKey.lowercased()):\(value)")
            }
        }
        return tokens
    }

    static func identityTokens(for query: MetadataQuery) -> Set<String> {
        var tokens: Set<String> = []
        for namespace in Self.comparableNamespaces {
            if let value = query.providerIDs.providerID(namespace) {
                tokens.insert("\(namespace.canonicalKey.lowercased()):\(value)")
            }
        }
        if let anilist = query.animeIDs.anilist {
            tokens.insert("\(ProviderIDNamespace.aniList.canonicalKey.lowercased()):\(anilist)")
        }
        if let mal = query.animeIDs.mal {
            tokens.insert("\(ProviderIDNamespace.myAnimeList.canonicalKey.lowercased()):\(mal)")
        }
        return tokens
    }

    static let comparableNamespaces: [ProviderIDNamespace] = [
        .tmdb, .imdb, .tvdb, .aniList, .myAnimeList,
    ]
}

public extension RelatedTitlesResolver {
    static func production(
        providerConfig: MetadataProviderConfig = .resolved(),
        traktClientID: String? = nil
    ) -> RelatedTitlesResolver {
        RelatedTitlesResolver(providers: [
            AniListRelatedProvider(),
            TMDbRelatedProvider(provider: TMDbMetadataProvider(access: providerConfig.tmdb)),
            TraktRelatedProvider(clientID: traktClientID),
        ])
    }
}
