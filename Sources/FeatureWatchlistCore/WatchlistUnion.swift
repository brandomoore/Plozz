import CoreModels
import Foundation

public struct WatchlistUnionEntry: Identifiable, Hashable, Sendable {
    public var id: MediaAliasID { aliasID }
    public let aliasID: MediaAliasID
    public let kind: MediaItemKind
    public let presentation: MediaAliasPresentation?
    public let artworkSourceAccountID: String?
    public let isExplicit: Bool
    public let ownedSource: MediaSourceRef?
    public let ownedPresentation: MediaAliasPresentation?
    public let attributions: [MetadataAttribution]
    public let addedAt: Date?

    public init(
        aliasID: MediaAliasID,
        kind: MediaItemKind,
        presentation: MediaAliasPresentation?,
        isExplicit: Bool,
        ownedSource: MediaSourceRef? = nil,
        ownedPresentation: MediaAliasPresentation? = nil,
        artworkSourceAccountID: String? = nil,
        attributions: [MetadataAttribution] = [],
        addedAt: Date? = nil
    ) {
        self.aliasID = aliasID
        self.kind = kind
        self.presentation = presentation
        self.artworkSourceAccountID = artworkSourceAccountID
        self.isExplicit = isExplicit
        self.ownedSource = ownedSource
        self.ownedPresentation = ownedPresentation
        self.attributions = attributions
        self.addedAt = addedAt
    }
}

public struct WatchlistUnion: Sendable, Equatable {
    public let orderedEntries: [WatchlistUnionEntry]
    public let activeAliasIDs: Set<MediaAliasID>
    public let hasStaleDestinations: Bool
    public let revision: UInt64

    public static let empty = WatchlistUnion(
        snapshot: .empty,
        nativeView: .empty,
        aliasSnapshot: .empty,
        enabledDestinationIDs: []
    )

    /// The intent snapshot lacks redirects for native-only titles. Use the durable alias graph
    /// or a title may not match its own library copy.
    public init(
        snapshot: WatchlistSnapshot,
        nativeView: NativeWatchlistView,
        aliasSnapshot: MediaAliasSnapshot,
        enabledDestinationIDs: Set<WatchlistDestinationID>
    ) {
        var entries: [WatchlistUnionEntry] = []
        var seen: Set<MediaAliasID> = []

        var stale = false
        var native: [(WatchlistDestinationID, NativeWatchlistEntry)] = []
        for (rawID, bucket) in nativeView.bucketsByDestinationID {
            guard let destinationID = WatchlistDestinationID(rawValue: rawID),
                  enabledDestinationIDs.contains(destinationID) else { continue }
            if bucket.isStale { stale = true }
            for entry in bucket.entries { native.append((destinationID, entry)) }
        }
        native.sort {
            if $0.0.rawValue != $1.0.rawValue {
                return $0.0.rawValue < $1.0.rawValue
            }
            if $0.1.index != $1.1.index { return $0.1.index < $1.1.index }
            return $0.1.aliasID < $1.1.aliasID
        }

        var ownedByAlias: [MediaAliasID: NativeWatchlistEntry] = [:]
        var addedAtByAlias: [MediaAliasID: Date] = [:]
        var releaseDateByAlias: [MediaAliasID: Date] = [:]
        var attributionsByAlias: [MediaAliasID: [MetadataAttribution]] = [:]
        for (_, entry) in native {
            let aliasID = aliasSnapshot.resolvedAliasID(for: entry.aliasID)
                ?? snapshot.resolvedAliasID(for: entry.aliasID)
            if let addedAt = entry.addedAt {
                addedAtByAlias[aliasID] = min(addedAtByAlias[aliasID] ?? addedAt, addedAt)
            }
            if releaseDateByAlias[aliasID] == nil {
                releaseDateByAlias[aliasID] = entry.presentation?.releaseDate
            }
            guard let attribution = entry.attribution else { continue }
            if !attributionsByAlias[aliasID, default: []].contains(attribution) {
                attributionsByAlias[aliasID, default: []].append(attribution)
            }
        }
        for (_, entry) in native where entry.ownedSource != nil {
            let aliasID = aliasSnapshot.resolvedAliasID(for: entry.aliasID)
                ?? snapshot.resolvedAliasID(for: entry.aliasID)
            if ownedByAlias[aliasID] == nil {
                ownedByAlias[aliasID] = entry
            }
        }

        for intent in snapshot.orderedEntries where intent.origin != .nativeImport {
            let aliasID = aliasSnapshot.resolvedAliasID(for: intent.aliasID)
                ?? snapshot.resolvedAliasID(for: intent.aliasID)
            guard seen.insert(aliasID).inserted else { continue }
            let owned = ownedByAlias[aliasID]
            entries.append(WatchlistUnionEntry(
                aliasID: aliasID,
                kind: intent.kind,
                presentation: Self.presentation(
                    owned?.ownedPresentation, fallback: intent.presentation,
                    releaseDate: releaseDateByAlias[aliasID]
                ),
                isExplicit: true,
                ownedSource: owned?.ownedSource,
                ownedPresentation: owned?.ownedPresentation,
                artworkSourceAccountID: owned?.ownedPresentation != nil
                    ? owned?.ownedSource?.accountID : nil,
                attributions: attributionsByAlias[aliasID, default: []],
                addedAt: intent.origin == .legacyHomeSeed
                    ? addedAtByAlias[aliasID] : intent.changedAt
            ))
        }

        for (destinationID, entry) in native {
            let aliasID = aliasSnapshot.resolvedAliasID(for: entry.aliasID)
                ?? snapshot.resolvedAliasID(for: entry.aliasID)
            guard seen.insert(aliasID).inserted else { continue }
            if let intent = snapshot.intent(for: aliasID),
               intent.desiredState == .absent,
               intent.metadata.suppressesNativePresence {
                continue
            }
            let owned = ownedByAlias[aliasID]
            entries.append(WatchlistUnionEntry(
                aliasID: aliasID,
                kind: entry.kind,
                presentation: Self.presentation(
                    owned?.ownedPresentation, fallback: entry.presentation,
                    releaseDate: releaseDateByAlias[aliasID]
                ),
                isExplicit: false,
                ownedSource: owned?.ownedSource,
                ownedPresentation: owned?.ownedPresentation,
                artworkSourceAccountID: owned?.ownedPresentation != nil
                    ? owned?.ownedSource?.accountID
                    : entry.presentationAccountID
                        ?? Self.presentationAccountID(
                            from: destinationID
                        ),
                attributions: attributionsByAlias[aliasID, default: []],
                addedAt: addedAtByAlias[aliasID]
            ))
        }

        orderedEntries = entries
        activeAliasIDs = Set(entries.map(\.aliasID))
        hasStaleDestinations = stale
        var hasher = Hasher()
        hasher.combine(entries)
        hasher.combine(stale)
        revision = UInt64(bitPattern: Int64(hasher.finalize()))
    }

    private static func presentationAccountID(
        from destinationID: WatchlistDestinationID
    ) -> String? {
        for prefix in ["plex.", "mediabrowser."]
        where destinationID.rawValue.hasPrefix(prefix) {
            let accountID = String(destinationID.rawValue.dropFirst(prefix.count))
            return accountID.isEmpty ? nil : accountID
        }
        return nil
    }

    private static func presentation(
        _ owned: MediaAliasPresentation?,
        fallback: MediaAliasPresentation?,
        releaseDate: Date?
    ) -> MediaAliasPresentation? {
        var result = owned ?? fallback
        if result?.title.isEmpty == true, let title = fallback?.title { result?.title = title }
        if result?.releaseDate == nil { result?.releaseDate = fallback?.releaseDate ?? releaseDate }
        return result
    }

    public func contains(aliasID: MediaAliasID) -> Bool {
        activeAliasIDs.contains(aliasID)
    }

}
