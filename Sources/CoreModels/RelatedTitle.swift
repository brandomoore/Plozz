import Foundation

public struct RelatedTitle: Codable, Sendable, Equatable, Identifiable, Hashable {
    public enum Relation: String, Codable, Sendable, Equatable, Hashable {
        case continuation
        case sideStory
        case recommendation
    }

    public let title: String
    public let year: Int?
    public let kind: MediaItemKind
    public let relation: Relation
    public let providerIDs: [String: String]
    public let posterURL: URL?
    public let source: MetadataSource

    public init(
        title: String,
        year: Int? = nil,
        kind: MediaItemKind,
        relation: Relation = .recommendation,
        providerIDs: [String: String] = [:],
        posterURL: URL? = nil,
        source: MetadataSource
    ) {
        self.title = title
        self.year = year
        self.kind = kind
        self.relation = relation
        self.providerIDs = providerIDs
        self.posterURL = posterURL
        self.source = source
    }

    public var id: String {
        for namespace in [ProviderIDNamespace.tmdb, .imdb, .tvdb, .aniList, .myAnimeList] {
            if let value = providerIDs.providerID(namespace) {
                return "\(kind.rawValue):\(namespace.canonicalKey.lowercased()):\(value)"
            }
        }
        return "\(kind.rawValue):title:\(title.lowercased()):\(year.map(String.init) ?? "?")"
    }

    public var isContinuation: Bool {
        relation == .continuation || relation == .sideStory
    }
}

extension RelatedTitle: TitleDedupeSubject {
    public var dedupeKind: MediaItemKind { kind }
    public var dedupeTitle: String { title }
    public var dedupeYear: Int? { year }
    public var dedupeProviderIDs: [String: String] { providerIDs }
    public var dedupeFallbackID: String { id }

    public static func collapsingDedupeGroup(_ group: [RelatedTitle]) -> RelatedTitle {
        let first = group[0]
        var providerIDs = first.providerIDs
        for title in group.dropFirst() {
            for (key, value) in title.providerIDs where providerIDs[key] == nil {
                providerIDs[key] = value
            }
        }
        let relation = group.map(\.relation).min {
            $0.relatedStrengthRank < $1.relatedStrengthRank
        } ?? first.relation
        return RelatedTitle(
            title: first.title,
            year: first.year ?? group.lazy.compactMap(\.year).first,
            kind: first.kind,
            relation: relation,
            providerIDs: providerIDs,
            posterURL: first.posterURL ?? group.lazy.compactMap(\.posterURL).first,
            source: first.source
        )
    }
}

public extension RelatedTitle.Relation {
    var relatedStrengthRank: Int {
        switch self {
        case .continuation: return 0
        case .sideStory: return 1
        case .recommendation: return 2
        }
    }
}
