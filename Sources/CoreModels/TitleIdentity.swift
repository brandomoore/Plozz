import Foundation

// MARK: - Canonical ordering of identity evidence

public extension MediaIdentity {
    var canonicalRank: Int {
        switch self {
        case .external(let source, _):
            let base = source.split(separator: ":", maxSplits: 1).first.map(String.init) ?? source
            if let index = Self.strongNamespaceRank[base] { return index }
            if base == "plexguid" { return 50 }
            if base.hasPrefix("series-"),
               let index = Self.strongNamespaceRank[String(base.dropFirst("series-".count))] {
                return 100 + index
            }
            return 500
        case .title:
            return 900
        case .sameItemID:
            return 950
        }
    }

    static func isCanonicallyOrderedBefore(_ lhs: MediaIdentity, _ rhs: MediaIdentity) -> Bool {
        if lhs.canonicalRank != rhs.canonicalRank { return lhs.canonicalRank < rhs.canonicalRank }
        return lhs.canonicalSortKey < rhs.canonicalSortKey
    }

    /// Persisted watch outbox entries use these token spellings. Changing them prevents new
    /// mutations from coalescing with pending ones.
    var canonicalToken: String {
        switch self {
        case .external(let source, let value):
            return "\(source):\(value)"
        case .title(let normalizedTitle, let year, _):
            return year.map { "title:\(normalizedTitle):\($0)" } ?? "title:\(normalizedTitle)"
        case .sameItemID(let value):
            return "same:\(value)"
        }
    }

    private var canonicalSortKey: String {
        switch self {
        case .external(let source, let value): return "0\u{0}\(source)\u{0}\(value)"
        case .title(let title, let year, let kind):
            return "1\u{0}\(kind.rawValue)\u{0}\(title)\u{0}\(year.map(String.init) ?? "")"
        case .sameItemID(let value): return "2\u{0}\(value)"
        }
    }

    private static let strongNamespaceRank: [String: Int] = {
        var result: [String: Int] = [:]
        for (offset, entry) in MediaItemIdentity.strongExternalNamespaces.enumerated() {
            result[entry.canonical] = offset
        }
        return result
    }()
}


// MARK: - Cross-list overlap

public extension MediaItemIdentity {
    static func overlapKeys(for item: MediaItem) -> Set<String> {
        Set(identities(for: item).map { "\(item.kind.rawValue)|\($0.canonicalToken)" })
    }

    static func overlaps(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        !overlapKeys(for: lhs).isDisjoint(with: overlapKeys(for: rhs))
    }
}


/// Evidence keys can change as the index warms. Persisting them breaks durable identity, and using
/// them as SwiftUI IDs can reset tvOS focus mid-scroll.
public struct TitleIdentity: Hashable, Sendable {
    public enum Root: Hashable, Sendable {
        case alias(MediaAliasID)
        case evidence(MediaIdentity)
        case local(String)
    }

    public let kind: MediaItemKind
    public let root: Root

    public init(kind: MediaItemKind, root: Root) {
        self.kind = kind
        self.root = root
    }

    public var aliasID: MediaAliasID? {
        if case .alias(let id) = root { return id }
        return nil
    }

    public var isDurable: Bool { aliasID != nil }

    public var evidence: MediaIdentity? {
        if case .evidence(let identity) = root { return identity }
        return nil
    }

    public var debugToken: String {
        switch root {
        case .alias(let id): return "plozz:\(id.description)"
        case .evidence(let identity): return identity.canonicalToken
        case .local(let value): return "local:\(value)"
        }
    }
}

extension TitleIdentity: CustomStringConvertible {
    public var description: String { "\(kind.rawValue)|\(debugToken)" }
}

// MARK: - Resolver

public struct TitleIdentityResolver: Sendable, Equatable {
    public let index: IdentityIndexSnapshot
    public let aliases: MediaAliasSnapshot
    public let revision: UInt64

    public init(
        index: IdentityIndexSnapshot = .empty,
        aliases: MediaAliasSnapshot = .empty,
        revision: UInt64 = 0
    ) {
        self.index = index
        self.aliases = aliases
        self.revision = revision
    }

    public static let empty = TitleIdentityResolver()

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.revision == rhs.revision }

    public func identity(for item: MediaItem) -> TitleIdentity {
        if let preferred = item.watchlistAliasID,
           let resolved = aliases.resolvedAliasID(for: preferred) {
            return TitleIdentity(kind: item.kind, root: .alias(resolved))
        }
        let canonical = index.canonicalEvidence(for: item)
        if let aliasID = durableAliasID(for: item, canonical: canonical) {
            return TitleIdentity(kind: item.kind, root: .alias(aliasID))
        }
        if let canonical {
            return TitleIdentity(kind: item.kind, root: .evidence(canonical))
        }
        if let own = MediaItemIdentity.identities(for: item)
            .min(by: MediaIdentity.isCanonicallyOrderedBefore) {
            return TitleIdentity(kind: item.kind, root: .evidence(own))
        }
        return TitleIdentity(kind: item.kind, root: .local(localFallback(for: item)))
    }

    public func aliasID(for item: MediaItem) -> MediaAliasID? {
        identity(for: item).aliasID
    }

    public func grouped(_ items: [MediaItem]) -> [(identity: TitleIdentity, items: [MediaItem])] {
        var order: [TitleIdentity] = []
        var groups: [TitleIdentity: [MediaItem]] = [:]
        for item in items {
            let key = identity(for: item)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    public func deduplicated(_ items: [MediaItem]) -> [MediaItem] {
        var seen: Set<TitleIdentity> = []
        return items.filter { seen.insert(identity(for: $0)).inserted }
    }

    // MARK: - Internals

    private func durableAliasID(
        for item: MediaItem,
        canonical: MediaIdentity?
    ) -> MediaAliasID? {
        guard !aliases.recordsByID.isEmpty,
              let evidence = MediaAliasEvidence(item: item, canonicalEvidence: canonical) else {
            return nil
        }
        return MediaAliasResolver.lookup(evidence: evidence, in: aliases)
    }

    private func localFallback(for item: MediaItem) -> String {
        guard let accountID = item.sourceAccountID, !accountID.isEmpty else {
            return item.id
        }
        return "\(accountID):\(item.id)"
    }
}
