import Foundation
import OSLog

/// A playback origin is evidence about which feed to display, never permission to
/// write to another server. Keep it separate from the watch mutation outbox.
public struct ContinueWatchingOrigin: Sendable {
    fileprivate struct Entry: Codable, Hashable, Sendable {
        let accountID: String
        let itemID: String
        let kind: MediaItemKind
        let title: String // l10n:content - identity evidence from the provider
        let year: Int?
        let identities: [MediaIdentity]
        let playedAt: Date
        var wasListed: Bool?
        var missingSince: Date?
    }

    private enum Key: Hashable, Sendable {
        case local(MediaItemKind, String, String)
        case catalog(MediaItemKind, MediaIdentity)
    }

    private var entries: [Key: [Entry]] = [:]
    public var isEmpty: Bool { entries.isEmpty }
    public init() {}

    package static func anchor(_ item: MediaItem) -> MediaItem {
        guard item.kind == .episode, let parent = item.seriesID else { return item }
        let ids = MediaItemIdentity.seriesIdentities(for: item).reduce(into: [String: String]()) { ids, identity in
            if case let .external(source, value) = identity { ids[source] = value }
        }
        return MediaItem(id: parent, title: item.parentTitle ?? "", kind: .series,
                         providerIDs: ids, sourceAccountID: item.sourceAccountID)
    }

    public func account(for item: MediaItem, identitySources: (MediaItem) -> [MediaSourceRef]) -> String? {
        entry(for: item, identitySources: identitySources)?.accountID
    }

    private func entry(for item: MediaItem, identitySources: (MediaItem) -> [MediaSourceRef]) -> Entry? {
        guard !entries.isEmpty, let account = item.sourceAccountID else { return nil }
        let anchor = Self.anchor(item)
        let ids = MediaItemIdentity.identities(for: anchor)
        var candidates = entries[.local(anchor.kind, account, anchor.id)] ?? []
        for id in ids { candidates += entries[.catalog(anchor.kind, id)] ?? [] }
        for ref in identitySources(anchor) + anchor.sources
        where ref.kind == anchor.kind && !anchor.rejectedSourceIDs.contains(ref.id) {
            candidates += entries[.local(anchor.kind, ref.accountID, ref.itemID)] ?? []
        }
        return candidates.filter {
            !anchor.rejectedSourceIDs.contains("\($0.accountID):\($0.itemID)")
                && !MediaItemIdentity.externalIdentitiesConflict(ids, $0.identities)
                && !MediaItemIdentity.titlesPlausiblyContradict(
                    titleA: anchor.title, yearA: anchor.productionYear, kindA: anchor.kind,
                    titleB: $0.title, yearB: $0.year, kindB: $0.kind)
        }.max { $0.playedAt < $1.playedAt }
    }

    /// A native episode can lack parent catalog IDs at playback start, while
    /// Home resolves those IDs for the very same physical series before merging.
    package func corroborating(_ items: [MediaItem]) -> Self {
        guard !isEmpty else { return self }
        var result = self
        for item in items {
            guard let account = item.sourceAccountID else { continue }
            let anchor = Self.anchor(item)
            guard let local = entries[.local(anchor.kind, account, anchor.id)]?.first else { continue }
            let ids = MediaItemIdentity.identities(for: anchor)
            guard !MediaItemIdentity.externalIdentitiesConflict(local.identities, ids),
                  !MediaItemIdentity.titlesPlausiblyContradict(
                    titleA: local.title, yearA: local.year, kindA: local.kind,
                    titleB: anchor.title, yearB: anchor.productionYear, kindB: anchor.kind) else { continue }
            let observed = Entry(accountID: account, itemID: anchor.id, kind: anchor.kind, title: anchor.title,
                                 year: anchor.productionYear, identities: ids, playedAt: local.playedAt)
            for id in ids where !local.identities.contains(id) {
                let key = Key.catalog(anchor.kind, id)
                if result.entries[key]?.contains(observed) != true { result.entries[key, default: []].append(observed) }
            }
        }
        return result
    }

    private static func key(namespace: String?, viewer: WatchMutationServerScope.AccountIdentity) -> String {
        SettingsKey.scoped("com.plozz.continueWatching.origin", namespace: namespace)
            + ".\(viewer.accountID.utf8.count):\(viewer.accountID).\(viewer.downloadUserID)"
    }

    public static func record(_ item: MediaItem, viewer: WatchMutationServerScope.AccountIdentity,
                              namespace: String?, defaults: UserDefaults = .standard, now: Date = Date()) {
        guard item.sourceAccountID == viewer.accountID, !item.isTrailer, !item.isYouTubeTrailer,
              [.movie, .episode, .video].contains(item.kind) else { return }
        let anchor = anchor(item)
        var entry = Entry(accountID: viewer.accountID, itemID: anchor.id, kind: anchor.kind,
                          title: anchor.title, year: anchor.productionYear,
                          identities: MediaItemIdentity.identities(for: anchor), playedAt: now)
        let key = key(namespace: namespace, viewer: viewer)
        do {
            try lock.withLock {
                var records = defaults.dictionary(forKey: key) ?? [:]
                let address = "\(entry.kind.rawValue):\(entry.itemID)"
                if let previous = records[address] as? Data,
                   let saved = try? PropertyListDecoder().decode(Entry.self, from: previous) {
                    guard saved.playedAt <= now else { return }
                    // Continuing the same listed title doesn't invalidate its positive
                    // observation. Playback after a disappearance starts a new epoch.
                    if saved.missingSince == nil, saved.wasListed == true,
                       !MediaItemIdentity.externalIdentitiesConflict(saved.identities, entry.identities),
                       !MediaItemIdentity.titlesPlausiblyContradict(titleA: saved.title, yearA: saved.year, kindA: saved.kind,
                                                                  titleB: entry.title, yearB: entry.year, kindB: entry.kind) {
                        entry.wasListed = true
                    }
                }
                records[address] = try PropertyListEncoder().encode(entry)
                defaults.set(records, forKey: key)
            }
        } catch {
            Self.log.error("Could not save Continue Watching playback origin")
        }
    }

    private static let lock = NSLock()
    private static let log = Logger(subsystem: "com.plozz.app", category: "watch-history")

    package struct Listing: Sendable {
        fileprivate let entry: Entry
        fileprivate let storageKey: String
        package var accountID: String { entry.accountID }
        package var titleID: String { entry.itemID }
        package var kind: MediaItemKind { entry.kind }
        package var wasListed: Bool { entry.wasListed == true }
        package var missingSince: Date? { entry.missingSince }

        package struct CompetingOrigin: Hashable, Sendable {
            package let accountID: String
            package let itemID: String
            let playedAt: Date
        }

        /// Playback may initially identify a series only by its server-local ID.
        /// Resolve newer ambiguous origins before allowing an older one to write.
        package func possibleNewerOrigins(for anchor: MediaItem, in origin: ContinueWatchingOrigin) -> Set<CompetingOrigin> {
            let ids = MediaItemIdentity.identities(for: anchor)
            return Set(origin.entries.compactMap { key, records in
                guard case .local(let otherKind, _, _) = key, otherKind == kind, let other = records.first,
                      other.accountID != accountID, other.playedAt >= entry.playedAt,
                      !MediaItemIdentity.externalIdentitiesConflict(ids, other.identities),
                      !MediaItemIdentity.titlesPlausiblyContradict(
                        titleA: anchor.title, yearA: anchor.productionYear, kindA: kind,
                        titleB: other.title, yearB: other.year, kindB: other.kind) else { return nil }
                return CompetingOrigin(accountID: other.accountID, itemID: other.itemID, playedAt: other.playedAt)
            })
        }

        package func owns(_ item: MediaItem, in origin: ContinueWatchingOrigin,
                          identitySources: (MediaItem) -> [MediaSourceRef]) -> Bool {
            let latest = origin.entry(for: item, identitySources: identitySources)
            return latest?.accountID == accountID && latest?.itemID == titleID && latest?.playedAt == entry.playedAt
        }

        package func isMissing(_ item: MediaItem, since date: Date, in origin: ContinueWatchingOrigin,
                               identitySources: (MediaItem) -> [MediaSourceRef]) -> Bool {
            owns(item, in: origin, identitySources: identitySources)
                && origin.entry(for: item, identitySources: identitySources)?.missingSince == date
        }

        /// Playback, a later positive listing, or another refresh can supersede an observation.
        @discardableResult
        package func update(listed: Bool, missingSince: Date?, defaults: UserDefaults) throws -> Bool {
            try ContinueWatchingOrigin.lock.withLock {
                var records = defaults.dictionary(forKey: storageKey) ?? [:]
                let address = "\(kind.rawValue):\(titleID)"
                guard let data = records[address] as? Data else { return false }
                var current = try PropertyListDecoder().decode(Entry.self, from: data)
                guard current == entry else { return false }
                current.wasListed = listed
                current.missingSince = missingSince
                records[address] = try PropertyListEncoder().encode(current)
                defaults.set(records, forKey: storageKey)
                return true
            }
        }
    }

    /// Previews only schedule verification. Neither their cap nor a fallback
    /// provider endpoint is evidence for changing watch state.
    package func listingsToVerify(previews: [String: [MediaItem]], namespace: String?,
                                  accounts: [ResolvedAccount]) -> [Listing] {
        var candidates: [Listing] = []
        for account in accounts {
            let id = account.account.id
            guard let preview = previews[id] else { continue }
            let viewer = WatchMutationServerScope.AccountIdentity(account: account.account, plexHomeUserID: account.plexHomeUserID)
            let key = Self.key(namespace: namespace, viewer: viewer)
            let present = Set(preview.map { Self.anchor($0) }.map { Key.local($0.kind, id, $0.id) })
            for (address, records) in entries {
                guard case .local(_, let owner, _) = address, owner == id, let entry = records.first else { continue }
                let listing = Listing(entry: entry, storageKey: key)
                if entry.missingSince != nil || present.contains(address) != listing.wasListed {
                    candidates.append(listing)
                }
            }
        }
        return candidates
    }

    public init(namespace: String?, accounts: [ResolvedAccount], defaults: UserDefaults = .standard) {
        for account in accounts {
            let viewer = WatchMutationServerScope.AccountIdentity(account: account.account, plexHomeUserID: account.plexHomeUserID)
            let records = defaults.dictionary(forKey: Self.key(namespace: namespace, viewer: viewer)) ?? [:]
            for value in records.values {
                guard let data = value as? Data,
                      let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
                      entry.accountID == viewer.accountID else {
                    Self.log.error("Invalid Continue Watching playback origin")
                    continue
                }
                entries[.local(entry.kind, entry.accountID, entry.itemID), default: []].append(entry)
                for id in entry.identities { entries[.catalog(entry.kind, id), default: []].append(entry) }
            }
        }
    }
}
