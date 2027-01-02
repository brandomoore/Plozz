import Foundation
import CoreModels
import CryptoKit

public actor ProviderResultCache {
    struct Entry: Sendable {
        let enrichment: MetadataEnrichment?
        let expires: Date
        let isNegative: Bool
    }

    private var entries: [String: Entry] = [:]
    private let positiveTTL: TimeInterval
    private let negativeTTL: TimeInterval
    private let maxEntries: Int
    private let now: @Sendable () -> Date

    public init(
        positiveTTL: TimeInterval = 60 * 60 * 24 * 30,
        negativeTTL: TimeInterval = 60 * 60 * 24 * 3,
        maxEntries: Int = 4096,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.positiveTTL = positiveTTL
        self.negativeTTL = negativeTTL
        self.maxEntries = max(1, maxEntries)
        self.now = now
    }

    static func key(source: MetadataSource, version: Int, requestKey: String, credential: String? = nil) -> String {
        "\(namespacePrefix(source: source, version: version, credential: credential))\(requestKey)"
    }

    static func namespacePrefix(source: MetadataSource, version: Int, credential: String? = nil) -> String {
        if let credential {
            return "\(source.rawValue)#\(version)@\(credential)|"
        }
        return "\(source.rawValue)#\(version)|"
    }

    public func cached(source: MetadataSource, version: Int, requestKey: String, credential: String? = nil) -> MetadataEnrichment?? {
        let key = Self.key(source: source, version: version, requestKey: requestKey, credential: credential)
        guard let entry = entries[key], entry.expires > now() else { return nil }
        return .some(entry.enrichment)
    }

    public func store(
        _ enrichment: MetadataEnrichment?,
        source: MetadataSource,
        version: Int,
        requestKey: String,
        credential: String? = nil,
        maximumAge: TimeInterval? = nil
    ) {
        let key = Self.key(source: source, version: version, requestKey: requestKey, credential: credential)
        let isNegative = enrichment == nil
        let defaultTTL = isNegative ? negativeTTL : positiveTTL
        let ttl = min(defaultTTL, maximumAge ?? defaultTTL)
        entries[key] = Entry(
            enrichment: enrichment,
            expires: now().addingTimeInterval(ttl),
            isNegative: isNegative
        )
        evictIfNeeded()
    }

    public func invalidate(source: MetadataSource, version: Int, credential: String? = nil) {
        let prefix = Self.namespacePrefix(source: source, version: version, credential: credential)
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
    }

    public func invalidateNegatives(source: MetadataSource, version: Int, credential: String? = nil) {
        let prefix = Self.namespacePrefix(source: source, version: version, credential: credential)
        entries = entries.filter { !($0.key.hasPrefix(prefix) && $0.value.isNegative) }
    }

    public func invalidate(credential: String) {
        let marker = "@\(credential)"
        entries = entries.filter { key, _ in
            guard let bar = key.firstIndex(of: "|") else { return true }
            return !key[key.startIndex..<bar].hasSuffix(marker)
        }
    }

    public var count: Int { entries.count }

    package func clear() {
        entries.removeAll()
    }

    private func evictIfNeeded() {
        guard entries.count > maxEntries else { return }
        let overflow = entries.count - maxEntries
        let oldest = entries.sorted {
            $0.value.expires != $1.value.expires
                ? $0.value.expires < $1.value.expires
                : $0.key < $1.key
        }.prefix(overflow).map(\.key)
        for key in oldest { entries[key] = nil }
    }
}

public struct CachedEnrichmentProvider: MetadataEnrichmentProvider {
    private let base: any MetadataEnrichmentProvider
    private let cache: ProviderResultCache
    private let credentialID: String?

    public init(base: any MetadataEnrichmentProvider, cache: ProviderResultCache, credentialID: String? = nil) {
        self.base = base
        self.cache = cache
        self.credentialID = credentialID
    }

    public var id: MetadataSource { base.id }
    public var capabilities: Set<MetadataCapability> { base.capabilities }
    public var policy: ProviderPolicy { base.policy }
    public func supports(_ field: MetadataField, at tier: MetadataWorkTier) -> Bool {
        base.supports(field, at: tier)
    }

    public func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        let requestKey = Self.requestKey(query: query, missing: missing, source: base.id)
        if let hit = await cache.cached(source: base.id, version: base.policy.version, requestKey: requestKey, credential: credentialID) {
            return hit ?? MetadataEnrichment()
        }
        let result = await base.enrich(query, missing: missing)
        await cache.store(
            result.isEmpty ? nil : result,
            source: base.id,
            version: base.policy.version,
            requestKey: requestKey,
            credential: credentialID,
            maximumAge: Self.maximumAge(for: query)
        )
        return result
    }

    static func maximumAge(for query: MetadataQuery) -> TimeInterval? {
        query.scheduleStartDate == nil ? nil : 6 * 60 * 60
    }

    static func requestKey(query: MetadataQuery, missing: Set<MetadataField>, source: MetadataSource) -> String {
        let fields = missing.map(\.rawValue).sorted().joined(separator: ",")
        let key = "\(query.enrichmentCacheKey)#\(fields)"
        let evidence: String
        if source == .anilist, query.scheduleStartDate != nil {
            evidence = "\(query.year ?? 0)#" + query.searchTitles.map { "t\($0.utf8.count):\($0)" }.joined()
        } else if source == .tvdb, query.isTV, query.providerIDs.providerID(.tvdb) == nil,
                  !query.episodeHints.isEmpty || !query.titleAlternates.isEmpty {
            let titles = (query.titleAlternates + [query.title]).map { "t\($0.utf8.count):\($0)" }
            let episodes = query.episodeHints.map { "e\($0.season):\($0.episode):\($0.title.utf8.count):\($0.title)" }
            evidence = (titles + episodes).joined()
        } else {
            return key
        }
        return "\(key)#\(Data(SHA256.hash(data: Data(evidence.utf8))).base64EncodedString())"
    }
}
