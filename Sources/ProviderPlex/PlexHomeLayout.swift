import Foundation
import CryptoKit
import CoreModels
import CoreNetworking

extension PlexProvider: HomeLayoutInventoryProviding, HomeLibraryRecentInventoryProviding {
    private enum RecentShelf {
        case keyed(String)
        case inline([MediaItem], more: Bool)
    }

    package func libraryRecentInventory(in libraryID: String, kind: MediaItemKind) async throws -> HomeRowInventory {
        switch try await recentShelf(in: libraryID, kind: kind, count: PageRequest.defaultLimit + 1, completeInline: true) {
        case let .inline(items, more):
            guard !more else { throw AppError.invalidResponse }
            return HomeRowInventory(items)
        case let .keyed(key):
            return HomeRowInventory { start, limit in
                try await homeShelfPage(key: key, libraryID: libraryID, startIndex: start, limit: limit, pinned: true)
            }
        }
    }

    public func libraryRecentlyAddedPage(
        in libraryID: String, kind: MediaItemKind, startIndex: Int, limit: Int
    ) async throws -> HomeRowPage {
        guard kind == .movie || kind == .series else {
            return try await catalogRecentlyAddedPage(in: libraryID, kind: kind, startIndex: startIndex, limit: limit)
        }
        guard startIndex >= 0, limit > 0, startIndex < Int.max - limit else { throw AppError.invalidResponse }
        switch try await recentShelf(in: libraryID, kind: kind, count: min(100, startIndex + limit + 1)) {
        case let .keyed(key):
            return try await homeShelfPage(key: key, libraryID: libraryID, startIndex: startIndex, limit: min(limit, 100))
        case let .inline(items, more):
            guard !more || items.count > startIndex + limit else { throw AppError.invalidResponse }
            return .prefix(items, startIndex: startIndex, limit: limit)
        }
    }

    private func recentShelf(in libraryID: String, kind: MediaItemKind, count: Int, completeInline: Bool = false) async throws -> RecentShelf {
        // An explicitly added library row is available even when it isn't promoted to Home.
        func recentShelf(in hubs: [PlexHub]) -> PlexHub? {
            Self.serverHomeSections(hubs, libraryID: libraryID).first { $0.0.kind == .recentlyAdded }?.1
        }
        // PMS can omit the native mixed TV shelf from a one-item-per-hub index.
        if kind == .movie {
            let index = try await client.sectionHubIndex(sectionID: libraryID)
            try Task.checkCancellation()
            if let key = PlexClient.homeShelfKey(recentShelf(in: index)?.key) {
                return .keyed(key)
            }
        }
        var hub = recentShelf(in: try await client.sectionHubs(sectionID: libraryID, count: count))
        if let key = PlexClient.homeShelfKey(hub?.key) { return .keyed(key) }
        if completeInline && count < 100 {
            try Task.checkCancellation()
            guard HomeRecommendationScope.current?.isActive != false else { throw CancellationError() }
            hub = recentShelf(in: try await client.sectionHubs(sectionID: libraryID, count: 100))
            if let key = PlexClient.homeShelfKey(hub?.key) { return .keyed(key) }
        }
        guard let hub else { return .inline([], more: false) }
        guard Self.hasCompleteHomePayload(hub) else { throw AppError.invalidResponse }
        return .inline(try await mappedServerHomeItems(hub, libraryID: libraryID, limit: hub.Metadata?.count ?? 0),
                       more: try Self.inlineHasMore(hub))
    }

    public func homeRowPage(_ feed: HomeRowFeed, startIndex: Int, limit: Int) async throws -> HomeRowPage {
        guard startIndex >= 0, limit > 0, limit <= PageRequest.defaultLimit,
              startIndex < Int.max - limit else { throw AppError.invalidResponse }
        let key: String?
        let libraryID: String?
        switch feed {
        case .latest:
            // The account-wide shelf supplies section provenance. Advance by its raw
            // offset, not by the number remaining after Home's visibility filter.
            let page = try await client.homeShelfPage(
                key: "/library/recentlyAdded", startIndex: startIndex, limit: limit
            )
            return HomeRowPage(items: try await mapCards(page.items), nextOffset: page.nextOffset)
        case let .recommendation(library, _, browseID, _):
            libraryID = library
            if browseID.hasPrefix("hub:") {
                let rawID = String(browseID.dropFirst(4))
                let count = startIndex + limit + 1
                let promoted = try await client.promotedHubs(sectionID: library, count: count)
                let hubs: [PlexHub]
                if promoted.contains(where: { ($0.hubIdentifier ?? $0.context) == rawID }) {
                    hubs = promoted
                } else {
                    hubs = try await client.sectionHubs(sectionID: library, count: count)
                }
                guard let hub = hubs.first(where: { ($0.hubIdentifier ?? $0.context) == rawID }) else {
                    throw AppError.notFound
                }
                let items = try await mappedServerHomeItems(hub, libraryID: library, limit: count)
                let more = try Self.inlineHasMore(hub)
                guard items.count >= count || !more else { throw AppError.invalidResponse }
                return .prefix(items, startIndex: startIndex, limit: limit)
            }
            key = browseID
        case let .server(section, excluded, anchors, browseID):
            guard section.libraryID.map({ !excluded.contains($0) }) ?? true else {
                return .init(items: [], nextOffset: nil)
            }
            libraryID = section.libraryID
            guard let libraryID, section.id != "plex:continueWatching" else {
                return try await homeRowPrefixPage(feed, startIndex: startIndex, limit: limit)
            }
            if let browseID {
                guard let capturedKey = PlexClient.homeShelfKey(browseID) else { throw AppError.invalidResponse }
                key = capturedKey
                break
            }
            let hubs = try await client.serverHomeHubs(sectionID: libraryID, count: 100)
            let hub = Self.serverHomeSections(hubs, libraryID: libraryID).first(where: {
                $0.0.id == section.id
                    && Set(anchors).isSubset(of: Set(($0.1.Metadata ?? []).compactMap(\.ratingKey)))
            })?.1
            if let currentKey = PlexClient.homeShelfKey(hub?.key) {
                key = currentKey
            } else if let storedKey = PlexClient.homeShelfKey(section.contentKey) {
                if !anchors.isEmpty {
                    let preview = try await client.homeShelfPage(key: storedKey, startIndex: 0, limit: 100)
                    try Task.checkCancellation()
                    guard Set(anchors).isSubset(of: Set(preview.items.compactMap(\.ratingKey))) else {
                        throw AppError.notFound
                    }
                }
                key = storedKey
            } else {
                key = nil
            }
            if key == nil {
                guard let hub else { throw AppError.notFound }
                guard Self.hasCompleteHomePayload(hub) else { throw AppError.invalidResponse }
                guard try !Self.inlineHasMore(hub) else { throw AppError.invalidResponse }
                return .prefix(
                    try await mappedServerHomeItems(hub, libraryID: libraryID, limit: hub.Metadata?.count ?? 0),
                    startIndex: startIndex, limit: limit
                )
            }
        case .nextUp:
            return try await homeRowPrefixPage(feed, startIndex: startIndex, limit: limit)
        }
        guard let key else {
            return try await homeRowPrefixPage(feed, startIndex: startIndex, limit: limit)
        }
        return try await homeShelfPage(key: key, libraryID: libraryID, startIndex: startIndex, limit: limit)
    }

    private func homeShelfPage(key: String, libraryID: String?, startIndex: Int, limit: Int, pinned: Bool = false) async throws -> HomeRowPage {
        let page = try await client.homeShelfPage(key: key, startIndex: startIndex, limit: limit)
        var result = HomeRowPage(
            items: try await mapCards(page.items.filter {
                Self.isServerHomeVideo($0)
                    && (libraryID == nil || ($0.librarySectionID.map { String($0) == libraryID } ?? true))
            }, libraryID: libraryID),
            nextOffset: page.nextOffset, totalCountHint: pinned ? page.total : nil
        )
        result.allowsParallelShelfPages = pinned
        return result
    }

    public func serverHomeLayout() async throws -> ServerHomeLayout? {
        try await serverHomeLayout(from: client.sections())
    }

    package func serverHomeLayoutWithInventory(for source: ResolvedAccount) async throws
        -> (layout: ServerHomeLayout, inventory: LibraryInventoryStore.Publication?) {
        let read = try await LibraryInventoryStore.shared.refresh(for: source, inventory: { mediaLibraries($0) }) {
            try await client.sections()
        }
        // Even a cloud-confirmed no-grant clears an older publication. Don't hand that
        // empty answer on: aggregation must perform its own authorization check.
        return (try await serverHomeLayout(from: read.value), read.value.isEmpty ? nil : read.publication)
    }

    private func serverHomeLayout(from libraries: [PlexDirectory]) async throws -> ServerHomeLayout {
        var layout = ServerHomeLayout(
            sections: [], source: .promotedHubs,
            omitsMusic: libraries.contains { $0.type == "artist" }
        )
        var seen = Set<String>()
        // PMS exposes promotion order within a library, not another client's
        // sidebar pins. Keep the server's library order without fabricating pins.
        for library in libraries where ["movie", "show"].contains(library.type ?? "") {
            guard let libraryID = library.key else { continue }
            try Task.checkCancellation()
            let hubs = try await client.serverHomeHubs(sectionID: libraryID, count: 1)
            for (section, _) in Self.serverHomeSections(hubs, libraryID: libraryID) {
                guard seen.insert(section.id).inserted else { continue }
                layout.sections.append(section)
            }
        }
        return layout
    }

    public func serverHomeItems(
        section: ServerHomeSection, limit: Int, excludingLibraryIDs: Set<String>
    ) async throws -> [MediaItem] {
        guard limit > 0, section.kind != .libraries, section.kind != .liveTV,
              section.libraryID.map({ !excludingLibraryIDs.contains($0) }) ?? true else { return [] }
        let boundedLimit = min(limit, 100)
        if section.id == "plex:continueWatching" {
            let requestLimit = limit > 100 || !excludingLibraryIDs.isEmpty ? Int.max : limit
            let (metadata, _) = try await resumeFeed(limit: requestLimit)
            let visible = metadata.filter {
                guard Self.isServerHomeVideo($0) else { return false }
                return $0.librarySectionID.map { !excludingLibraryIDs.contains(String($0)) }
                    ?? excludingLibraryIDs.isEmpty
            }
            let items = try await historyItems(Array(visible.prefix(limit)), enrichAll: false)
            return items.filter(ContinueWatchingPolicy.admits)
        }
        guard section.libraryID != nil else { throw AppError.invalidResponse }
        let results = await serverHomeItems(
            sections: [section], limit: boundedLimit, excludingLibraryIDs: excludingLibraryIDs
        )
        guard let result = results[section.id] else { throw AppError.invalidResponse }
        return try result.get()
    }

    public func serverHomeItems(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<[MediaItem], AppError>] {
        await serverHomeContent(sections: sections, limit: limit, excludingLibraryIDs: excludingLibraryIDs)
            .mapValues { $0.map(\.items) }
    }

    public func serverHomeContent(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<ServerHomeRowContent, AppError>] {
        var results: [String: Result<ServerHomeRowContent, AppError>] = [:]
        var libraryOrder: [String] = []
        var librarySections: [String: [ServerHomeSection]] = [:]
        var seen = Set<String>()
        for section in sections where seen.insert(section.id).inserted {
            if limit > 0, section.kind != .libraries, section.kind != .liveTV,
               section.id != "plex:continueWatching",
               let libraryID = section.libraryID, !excludingLibraryIDs.contains(libraryID) {
                if librarySections[libraryID] == nil { libraryOrder.append(libraryID) }
                librarySections[libraryID, default: []].append(section)
            } else {
                do {
                    try Task.checkCancellation()
                    results[section.id] = .success(ServerHomeRowContent(items: try await serverHomeItems(
                        section: section, limit: limit, excludingLibraryIDs: excludingLibraryIDs
                    )))
                } catch {
                    results[section.id] = .failure(Self.homeRequestError(error))
                }
            }
        }
        let boundedLimit = min(limit, 100)
        // One payload at a time, shared only by rows in this batch. A later Home
        // load must observe watch mutations rather than a time-based item cache.
        for libraryID in libraryOrder {
            do {
                try Task.checkCancellation()
                let hubs = try await client.serverHomeHubs(sectionID: libraryID, count: boundedLimit)
                try Task.checkCancellation()
                let requested = librarySections[libraryID] ?? []
                var indexed = Self.matchedHomeHubs(hubs, libraryID: libraryID, requested: requested)
                let retry = requested.filter {
                    !Self.hasCompleteHomePayload(indexed[$0.id])
                        && Self.homeContentKey(section: $0, hub: indexed[$0.id]) == nil
                }
                if !retry.isEmpty {
                    do {
                        try Task.checkCancellation()
                        PlozzLog.networking.info("Retrying incomplete Plex Home rows without shelf locators")
                        let refreshed = try await client.serverHomeHubs(sectionID: libraryID, count: boundedLimit)
                        try Task.checkCancellation()
                        let retryIDs = Set(retry.map(\.id))
                        for (id, hub) in Self.matchedHomeHubs(
                            refreshed, libraryID: libraryID, requested: requested
                        ) where retryIDs.contains(id) {
                            indexed[id] = hub
                        }
                    } catch {
                        for section in retry {
                            results[section.id] = .failure(Self.homeRequestError(error))
                        }
                    }
                }
                let inline = requested.filter { results[$0.id] == nil && Self.hasCompleteHomePayload(indexed[$0.id]) }
                let counts = try await specialCounts(for: inline.flatMap {
                    Self.serverHomeRecords(indexed[$0.id], libraryID: libraryID, limit: boundedLimit)
                })
                for section in requested where results[section.id] == nil {
                    do {
                        try Task.checkCancellation()
                        let hub = indexed[section.id]
                        if Self.hasCompleteHomePayload(hub) {
                            results[section.id] = .success(ServerHomeRowContent(
                                items: Self.serverHomeRecords(hub, libraryID: libraryID, limit: boundedLimit).map {
                                    map(metadata: $0, libraryID: libraryID, specials: counts)
                                },
                                browseID: PlexClient.homeShelfKey(hub?.key)
                            ))
                        } else {
                            guard let key = Self.homeContentKey(section: section, hub: hub) else {
                                throw hub == nil ? AppError.notFound : AppError.invalidResponse
                            }
                            PlozzLog.networking.info("Recovering incomplete Plex Home row from its native shelf")
                            let page = try await client.homeShelfPage(key: key, startIndex: 0, limit: boundedLimit)
                            try Task.checkCancellation()
                            results[section.id] = .success(ServerHomeRowContent(items: try await mapCards(page.items.filter {
                                Self.isServerHomeVideo($0)
                                    && ($0.librarySectionID.map { String($0) == libraryID } ?? true)
                            }, libraryID: libraryID), browseID: key))
                        }
                    } catch {
                        results[section.id] = .failure(Self.homeRequestError(error))
                    }
                }
            } catch {
                let failure = Self.homeRequestError(error)
                for section in librarySections[libraryID] ?? [] {
                    results[section.id] = .failure(failure)
                }
            }
        }
        return results
    }

    private func mappedServerHomeItems(
        _ hub: PlexHub?, libraryID: String, limit: Int
    ) async throws -> [MediaItem] {
        try await mapCards(Self.serverHomeRecords(hub, libraryID: libraryID, limit: limit), libraryID: libraryID)
    }

    private static func serverHomeRecords(_ hub: PlexHub?, libraryID: String, limit: Int) -> [PlexMetadata] {
        Array((hub?.Metadata ?? []).filter {
            Self.isServerHomeVideo($0)
                && ($0.librarySectionID.map { String($0) == libraryID } ?? true)
        }.prefix(limit))
    }

    private static func homeRequestError(_ error: Error) -> AppError {
        (error as? AppError) ?? (error is CancellationError ? .cancelled : .invalidResponse)
    }

    private static func inlineHasMore(_ hub: PlexHub) throws -> Bool {
        let count = (hub.Metadata?.count ?? 0) + (hub.Directory?.count ?? 0)
        guard (hub.offset ?? 0) == 0, hub.totalSize.map({ $0 >= count }) ?? true else {
            throw AppError.invalidResponse
        }
        return hub.more == true || (hub.totalSize ?? count) > count
    }

    private static func hasCompleteHomePayload(_ hub: PlexHub?) -> Bool {
        guard let hub else { return false }
        // Genre folders are a valid non-playable payload, not a failed video shelf.
        if hub.Metadata?.isEmpty != false, let directories = hub.Directory, !directories.isEmpty {
            return true
        }
        if let items = hub.Metadata {
            return (hub.size.map { $0 == items.count } ?? true)
                && (!items.isEmpty || (hub.more != true && (hub.totalSize ?? 0) == 0))
        }
        return hub.size == 0 && hub.more != true && (hub.totalSize ?? 0) == 0
    }

    private static func homeContentKey(section: ServerHomeSection, hub: PlexHub?) -> String? {
        PlexClient.homeShelfKey(hub?.key) ?? PlexClient.homeShelfKey(section.contentKey)
    }

    private static func matchedHomeHubs(
        _ hubs: [PlexHub], libraryID: String, requested: [ServerHomeSection]
    ) -> [String: PlexHub] {
        let entries = serverHomeSections(hubs, libraryID: libraryID)
        var matches: [String: PlexHub] = [:]
        var reserved = Set<Int>()
        // A missing rotating shelf shifts positional IDs. Reserve surviving
        // exact shelves before allowing unmatched slots to adopt new subjects.
        for section in requested {
            guard let key = PlexClient.homeShelfKey(section.contentKey),
                  let index = entries.indices.first(where: {
                      !reserved.contains($0) && entries[$0].0.kind == section.kind
                          && entries[$0].0.contentKey == key
                  }) else { continue }
            matches[section.id] = entries[index].1
            reserved.insert(index)
        }
        for section in requested where matches[section.id] == nil {
            guard let index = entries.indices.first(where: {
                !reserved.contains($0) && entries[$0].0.id == section.id
            }) else { continue }
            matches[section.id] = entries[index].1
            reserved.insert(index)
        }
        return matches
    }

    private static func serverHomeSections(
        _ hubs: [PlexHub], libraryID: String
    ) -> [(ServerHomeSection, PlexHub)] {
        var slots: [String: Int] = [:]
        var seen = Set<String>()
        return hubs.compactMap { hub in
            guard !["artist", "album", "track", "photo"].contains(hub.type ?? "") else { return nil }
            let contentKey = PlexClient.homeShelfKey(hub.key)
            let rawID: String
            if let identifier = [hub.hubIdentifier, hub.context].compactMap({ $0 })
                .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                rawID = identifier
            } else if let contentKey {
                let digest = SHA256.hash(data: Data(contentKey.utf8)).map { String(format: "%02x", $0) }.joined()
                rawID = "shelf:\(digest)"
            } else {
                PlozzLog.networking.error("Plex Home row has no usable identity or native shelf")
                return nil
            }
            guard seen.insert(rawID).inserted else { return nil }
            let tokens = Set([rawID, hub.context ?? ""].joined(separator: ".")
                .lowercased().split(separator: ".").map(String.init))
            let kind: ServerHomeSection.Kind
            let identity: String
            if !tokens.isDisjoint(with: [
                "continuewatching", "continue", "ondeck", "inprogress", "resume", "keepwatching"
            ]) {
                kind = .continueWatching
                identity = "plex:continueWatching"
            } else {
                kind = tokens.contains("recentlyadded") ? .recentlyAdded : .recommendations
                let family = ["similar", "actor", "director", "writer", "producer", "cast", "crew"]
                    .first { tokens.contains($0) || tokens.contains("by\($0)") }
                if let family {
                    let slot = slots[family, default: 0]
                    slots[family] = slot + 1
                    identity = "plex:\(libraryID):recommendation:\(family):\(slot)"
                } else {
                    identity = "plex:\(libraryID):\(rawID)"
                }
            }
            let title = hub.title.flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
            }
            return (
                ServerHomeSection(
                    id: identity, kind: kind, title: title,
                    libraryID: kind == .continueWatching ? nil : libraryID,
                    includesNextUp: kind == .continueWatching,
                    contentKey: kind == .continueWatching ? nil : contentKey
                ),
                hub
            )
        }
    }

    private static func isServerHomeVideo(_ item: PlexMetadata) -> Bool {
        ["movie", "show", "season", "episode", "clip", "video"].contains(item.type ?? "")
    }
}
