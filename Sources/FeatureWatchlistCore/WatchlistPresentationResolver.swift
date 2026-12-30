import CoreModels
import Foundation

public struct WatchlistPresentationEntry: Identifiable, Sendable, Equatable {
    public let id: MediaAliasID
    public let item: MediaItem

    public init(aliasID: MediaAliasID, item: MediaItem) {
        id = aliasID
        self.item = item
    }
}

public enum WatchlistPresentationResolver {
    public static func resolve(
        union: WatchlistUnion,
        aliasSnapshot: MediaAliasSnapshot,
        currentItemsByAliasID: [MediaAliasID: MediaItem],
        indexedSources: ((MediaItem) -> [MediaSourceRef])? = nil,
        capabilities: MediaCapabilities? = nil
    ) -> [WatchlistPresentationEntry] {
        union.orderedEntries.compactMap { entry in
            let aliasID = entry.aliasID
            if let item = currentItemsByAliasID[aliasID] {
                var candidate = item
                if candidate.hasLibraryPrimary, candidate.watchlistAliasID == nil {
                    if candidate.metadataProvenance[.title] == nil {
                        candidate.metadataProvenance[.title] = .init(source: .server)
                    }
                    for url in [candidate.posterURL, candidate.backdropURL, candidate.heroBackdropURL].compactMap({ $0 })
                        where candidate.artworkMetadataSource(for: url) == nil {
                        candidate.recordArtworkMetadataSource(.server, for: url)
                    }
                }
                if candidate.artworkSourceAccountIDsByURL.isEmpty,
                   let accountID = candidate.sourceAccountID ?? entry.artworkSourceAccountID {
                    candidate = candidate.taggingArtworkSource(accountID)
                }
                if !candidate.locallyValidatedPlayableSource,
                   candidate.availability == nil {
                    candidate.availability = .unknown
                }
                if let owned = entry.ownedSource,
                   !candidate.locallyValidatedPlayableSource {
                    var resolved = candidate.selectingSource(owned)
                    resolved = applyingOwnedPresentation(entry, to: resolved)
                    resolved.availability = nil
                    resolved.watchlistAliasID = aliasID
                    return WatchlistPresentationEntry(
                        aliasID: aliasID,
                        item: attributing(resolved, entry: entry)
                    )
                }
                if let owned = entry.ownedSource, entry.ownedPresentation != nil,
                   candidate.canAdoptWatchlistArtwork(from: owned.accountID, itemID: owned.itemID, kind: owned.kind) {
                    if candidate.metadataProvenance[.title]?.source != .server {
                        applyOwnedTitle(entry, to: &candidate)
                    }
                    applyOwnedArtwork(entry, to: &candidate)
                }
                // Plex Discover rows can omit availability, which the UI treats as
                // a library item. Keep the unknown marker when no owned copy
                // resolves.
                var item = indexedSources.flatMap {
                    candidate.retargetedToOwnedLibraryCopy(
                        indexedSources: $0,
                        capabilities: capabilities
                    )
                } ?? candidate
                item.watchlistAliasID = aliasID
                return WatchlistPresentationEntry(aliasID: aliasID, item: attributing(item, entry: entry))
            }
            let record = aliasSnapshot.record(for: aliasID)
            let presentation = record?.presentation ?? entry.presentation
            guard let presentation else { return nil }
            var providerIDs: [String: String] = [:]
            for evidence in record?.strongEvidence ?? [] where evidence.kind == entry.kind {
                providerIDs[evidence.namespace.canonicalKey] = evidence.value
            }
            let placeholder = MediaItem(
                id: aliasID.description,
                title: presentation.title,
                kind: entry.kind,
                watchlistAliasID: aliasID,
                productionYear: presentation.year,
                releaseDate: presentation.releaseDate,
                posterURL: presentation.artworkURL.flatMap(URL.init(string:)),
                backdropURL: presentation.backdropURL.flatMap(URL.init(string:)),
                providerIDs: providerIDs,
                availability: .unknown,
                locallyValidatedPlayableSource: false,
                artworkSourceAccountID: entry.artworkSourceAccountID
            )
            let resolved = indexedSources.flatMap {
                placeholder.retargetedToOwnedLibraryCopy(
                    indexedSources: $0,
                    capabilities: capabilities
                )
            }
            var item = entry.ownedSource.map {
                var owned = placeholder.selectingSource($0)
                owned = applyingOwnedPresentation(entry, to: owned)
                owned.availability = nil
                return owned
            } ?? resolved ?? placeholder
            item.watchlistAliasID = aliasID
            return WatchlistPresentationEntry(aliasID: aliasID, item: attributing(item, entry: entry))
        }
    }

    private static func attributing(_ item: MediaItem, entry: WatchlistUnionEntry) -> MediaItem {
        var item = item
        item.watchlistAddedAt = entry.addedAt
        if item.releaseDate == nil { item.releaseDate = entry.presentation?.releaseDate }
        item.metadataProvenance[MetadataField(rawValue: "watchlist.wetrakr")] = nil
        item.metadataProvenance[MetadataField(rawValue: "watchlist.mdblist")] = nil
        for attribution in entry.attributions {
            item.metadataProvenance[MetadataField(rawValue: "watchlist.\(attribution.source.rawValue)")] = attribution
        }
        return item
    }

    private static func applyingOwnedPresentation(
        _ entry: WatchlistUnionEntry,
        to item: MediaItem
    ) -> MediaItem {
        guard let presentation = entry.presentation else { return item }
        var item = item
        applyOwnedTitle(entry, to: &item)
        if let releaseDate = presentation.releaseDate { item.releaseDate = releaseDate }
        applyOwnedArtwork(entry, to: &item)
        return item
    }

    private static func applyOwnedArtwork(_ entry: WatchlistUnionEntry, to item: inout MediaItem) {
        guard let presentation = entry.ownedPresentation, let owned = entry.ownedSource else { return }
        let isFavorite = owned.providerKind?.usesMediaBrowserAPI == true || owned.providerKind == .silo
        func replacement(_ raw: String?, for current: URL?) -> URL? {
            guard let raw else { return nil }
            if current?.absoluteString == raw, item.artworkMetadataSourcesByURL[raw] == .server { return nil }
            guard let replacement = URL(string: raw) else { return nil }
            if let current, item.artworkMetadataSource(for: current) == .server {
                guard isFavorite, item.watchlistAliasID != nil,
                      item.artworkSourceAccountID(for: current) == owned.accountID,
                      SyncURLSanitizer.sanitize(current) != replacement else { return nil }
            }
            return replacement
        }
        let poster = replacement(presentation.artworkURL, for: item.posterURL)
        let currentBackdrop = isFavorite
            ? item.backdropURL ?? item.heroBackdropURL
            : item.heroBackdropURL ?? item.backdropURL
        let backdrop = replacement(presentation.backdropURL, for: currentBackdrop)
        item.preferWatchlistArtwork(poster: poster, backdrop: backdrop, accountID: owned.accountID)
    }

    private static func applyOwnedTitle(_ entry: WatchlistUnionEntry, to item: inout MediaItem) {
        guard let title = entry.ownedPresentation?.title, !title.isEmpty else { return }
        item.title = title
        item.metadataProvenance[.title] = .init(source: .server)
    }

    public static func indexCurrentItems(
        _ items: [MediaItem],
        in aliasSnapshot: MediaAliasSnapshot
    ) -> [MediaAliasID: MediaItem] {
        var result: [MediaAliasID: MediaItem] = [:]
        for item in items {
            guard let evidence = MediaAliasEvidence(item: item),
                  let aliasID = MediaAliasResolver.lookup(
                    evidence: evidence,
                    preferredAliasID: item.watchlistAliasID,
                    in: aliasSnapshot
                  ) else { continue }
            var candidate = item
            if let existing = result[aliasID] {
                if existing.locallyValidatedPlayableSource && !item.locallyValidatedPlayableSource { continue }
                if existing.locallyValidatedPlayableSource, existing.watchlistAliasID == nil,
                   item.watchlistAliasID != nil { continue }
                if existing.hasLibraryPrimary, existing.watchlistAliasID == nil,
                   let accountID = existing.sourceAccountID,
                   item.canAdoptWatchlistArtwork(from: accountID, itemID: existing.id, kind: existing.kind) {
                    candidate.preferWatchlistArtwork(from: existing)
                }
            }
            result[aliasID] = candidate
        }
        return result
    }
}
