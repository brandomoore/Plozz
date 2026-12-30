import Foundation

public struct AnimeIDMapping: Codable, Hashable, Sendable {
    public var aniDB: String?
    public var aniList: String?
    public var myAnimeList: String?
    public var tmdb: String?
    public var tvdb: String?
    public var imdb: String?

    public init(
        aniDB: String? = nil,
        aniList: String? = nil,
        myAnimeList: String? = nil,
        tmdb: String? = nil,
        tvdb: String? = nil,
        imdb: String? = nil
    ) {
        self.aniDB = aniDB
        self.aniList = aniList
        self.myAnimeList = myAnimeList
        self.tmdb = tmdb
        self.tvdb = tvdb
        self.imdb = imdb
    }

    public var identities: [(namespace: ProviderIDNamespace, value: String)] {
        var result: [(ProviderIDNamespace, String)] = []
        if let aniDB { result.append((.aniDB, aniDB)) }
        if let aniList { result.append((.aniList, aniList)) }
        if let myAnimeList { result.append((.myAnimeList, myAnimeList)) }
        if let tmdb { result.append((.tmdb, tmdb)) }
        if let tvdb { result.append((.tvdb, tvdb)) }
        if let imdb { result.append((.imdb, imdb)) }
        return result
    }

    public func matches(namespace: ProviderIDNamespace, value: String) -> Bool {
        switch namespace {
        case .aniDB, .seriesAniDB: return aniDB == value
        case .aniList, .seriesAniList: return aniList == value
        case .myAnimeList, .seriesMal: return myAnimeList == value
        case .tmdb, .seriesTmdb: return tmdb == value
        case .tvdb, .seriesTvdb: return tvdb == value
        case .imdb, .seriesImdb: return imdb == value
        default: return false
        }
    }
}

public struct AnimeIDBridge: Sendable, Equatable {
    private let byIdentity: [String: AnimeIDMapping]

    public static let empty = AnimeIDBridge(mappings: [])

    public init(mappings: [AnimeIDMapping]) {
        var index: [String: AnimeIDMapping] = [:]
        index.reserveCapacity(mappings.count * 4)
        for mapping in mappings {
            for (namespace, value) in mapping.identities {
                let key = Self.key(namespace: namespace, value: value)
                if index[key] == nil { index[key] = mapping }
            }
        }
        byIdentity = index
    }

    public var isEmpty: Bool { byIdentity.isEmpty }
    public var count: Int { byIdentity.count }

    public func mapping(
        namespace: ProviderIDNamespace,
        value: String
    ) -> AnimeIDMapping? {
        byIdentity[Self.key(namespace: namespace, value: value)]
    }

    public func bridgedIdentities(
        for known: [(namespace: ProviderIDNamespace, value: String)]
    ) -> [(namespace: ProviderIDNamespace, value: String)] {
        var seen = Set(known.map { Self.key(namespace: $0.namespace, value: $0.value) })
        var result: [(ProviderIDNamespace, String)] = []
        for identity in known {
            guard let mapping = mapping(
                namespace: identity.namespace,
                value: identity.value
            ) else { continue }
            for bridged in mapping.identities {
                let key = Self.key(namespace: bridged.namespace, value: bridged.value)
                guard seen.insert(key).inserted else { continue }
                result.append(bridged)
            }
        }
        return result
    }

    private static func key(
        namespace: ProviderIDNamespace,
        value: String
    ) -> String {
        let canonical: ProviderIDNamespace
        switch namespace {
        case .seriesAniDB: canonical = .aniDB
        case .seriesAniList: canonical = .aniList
        case .seriesMal: canonical = .myAnimeList
        case .seriesTmdb: canonical = .tmdb
        case .seriesTvdb: canonical = .tvdb
        case .seriesImdb: canonical = .imdb
        default: canonical = namespace
        }
        return "\(canonical.rawValue)|\(value)"
    }
}

public extension MediaAliasEvidence {
    func bridgingAnimeIdentities(using bridge: AnimeIDBridge) -> MediaAliasEvidence {
        guard !bridge.isEmpty, !strong.isEmpty else { return self }
        let known = strong.map {
            (namespace: $0.namespace, value: $0.value)
        }
        let bridged = bridge.bridgedIdentities(for: known)
        guard !bridged.isEmpty else { return self }
        var combined = strong
        for identity in bridged {
            guard let evidence = MediaAliasStrongEvidence(
                kind: kind,
                namespace: identity.namespace,
                value: identity.value
            ) else { continue }
            combined.append(evidence)
        }
        return MediaAliasEvidence(
            kind: kind,
            strong: combined,
            weak: weak,
            presentation: presentation,
            bindingHints: bindingHints,
            locallyValidatedBindings: locallyValidatedBindings
        ) ?? self
    }
}
