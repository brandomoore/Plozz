import CoreModels
import Foundation

extension JellyfinProvider: TrackerEpisodeWindowProviding {
    // Match the default session's per-host limit without increasing its connection pool.
    package var trackerWindowConcurrency: Int? { client.isRemuxCatalog ? 8 : nil }

    package func trackerWindow(
        seriesID: String, at position: EpisodePresenceIndex.SeasonEpisode
    ) async throws -> [MediaItem] {
        // Episode numbers are usually one-based offsets. Sparse and absolute-numbered
        // seasons need a binary search, not a walk from the first episode.
        guard position.season >= 0, position.episode > 0 else { throw AppError.invalidResponse }
        var lower = 0
        var upper = Int.max
        var offset = position.episode - 1
        while lower < upper {
            try Task.checkCancellation()
            let page = try await client.episodeWindow(userID: session.userID, seriesID: seriesID,
                                                      .season(position.season, offset: offset))
            guard let total = page.TotalRecordCount, total >= 0,
                  page.Items.count <= max(0, total - offset),
                  page.Items.allSatisfy({ $0.ParentIndexNumber == position.season })
            else { throw AppError.invalidResponse }
            upper = min(upper, total)
            if let index = page.Items.firstIndex(where: { $0.IndexNumber == position.episode }) {
                return page.Items[index...].map(map(item:))
            }
            if offset >= total || (page.Items.first?.IndexNumber ?? 0) > position.episode {
                upper = min(upper, offset)
            } else {
                guard let last = page.Items.last?.IndexNumber else { throw AppError.invalidResponse }
                if last > position.episode { return [] }
                lower = offset + page.Items.count
            }
            if lower >= upper { return [] }
            offset = lower + (upper - lower) / 2
        }
        return []
    }

    package func trackerWindow(seriesID: String, startingAt episodeID: String, extended: Bool) async throws -> [MediaItem] {
        let page = try await client.episodeWindow(userID: session.userID, seriesID: seriesID,
                                                 .startingAt(episodeID, extended: extended))
        guard let first = page.Items.first else { throw AppError.notFound }
        guard first.Id == episodeID else { throw AppError.invalidResponse }
        return page.Items.map(map(item:))
    }
}

extension JellyfinProvider: TrackerLibraryTitlesProviding, TrackerSeriesRosterProviding {
    package var trackerRosterConcurrency: Int { client.isRemuxCatalog ? 4 : 1 }

    package func trackerTitles(ids: [String], in libraryID: String) async throws -> [MediaItem] {
        // Remux intersects Ids with the recursive view. Its virtual views aren't
        // physical ancestors, so an ancestor lookup cannot prove membership.
        if client.isRemuxCatalog {
            let scoped = try await client.libraryItems(userID: session.userID, ids: ids, parentID: libraryID)
            return scoped.map { map(item: $0).taggingLibrary(libraryID) }
        }
        let records = try await client.libraryItems(userID: session.userID, ids: ids)
        // Jellyfin's explicit Ids route can bypass ParentId filtering, and a physical
        // folder id can differ from its user-view id. Prove one lineage per parent.
        let groups = Dictionary(grouping: records) { record in
            record.ParentId.flatMap { $0.isEmpty ? nil : "parent:\($0)" } ?? "item:\(record.Id)"
        }
        var verified = Set(records.filter { $0.ParentId == libraryID }.map(\.Id))
        let unverified = groups.values.filter { $0.first?.ParentId != libraryID }
        for start in stride(from: 0, to: unverified.count, by: 4) {
            try Task.checkCancellation()
            let slice = unverified[start..<min(start + 4, unverified.count)]
            try await withThrowingTaskGroup(of: [String].self) { group in
                for siblings in slice {
                    guard let id = siblings.first?.Id else { continue }
                    let ids = siblings.map(\.Id)
                    group.addTask {
                        do {
                            return try await client.item(id, belongsTo: libraryID, userID: session.userID) ? ids : []
                        } catch AppError.notFound { return [] }
                    }
                }
                for try await ids in group { verified.formUnion(ids) }
            }
        }
        try Task.checkCancellation()
        return records.filter { verified.contains($0.Id) }.map { map(item: $0).taggingLibrary(libraryID) }
    }

    package func trackerEpisodes(seriesID: String, page: PageRequest) async throws -> MediaPage {
        let response = try await client.items(
            userID: session.userID, parentID: seriesID, includeItemTypes: ["Episode"], recursive: true,
            startIndex: page.startIndex, limit: page.limit, sort: .default, fields: "Overview,ProviderIds,ParentId,LocationType"
        )
        guard let total = response.TotalRecordCount else { throw AppError.invalidResponse }
        return MediaPage(items: response.Items.map(map(item:)), startIndex: page.startIndex, totalCount: total)
    }
}

extension JellyfinProvider: MediaLibraryQueryProviding {
    public func supportedSortFields(in containerID: String, kind: MediaItemKind) -> [SortField] {
        if containerID == collectionDirectoryID { return [.name, .dateAdded, .random] }
        return [.name, .year, .releaseDate, .criticRating, .communityRating, .contentRating,
         .runtime, .progress, .plays, .lastPlayed, .dateAdded] + (kind == .series ? [.lastEpisodeDateAdded] : []) + [.random]
    }

    public func libraryQueryCapabilities(in containerID: String, kind: MediaItemKind) -> LibraryQueryCapabilities {
        if containerID == collectionDirectoryID {
            return LibraryQueryCapabilities(nativeSortFields: [.name, .dateAdded, .random])
        }
        var nativeFilters: Set<LibraryFilter> = [.all, .unwatched, .inProgress]
        var fields = Set(supportedSortFields(in: containerID, kind: kind))
        fields.remove(.progress)
        if kind == .series || kind == .mixedLibrary {
            nativeFilters.remove(.inProgress)
            fields.remove(.plays)
            if self.kind == .emby { fields.remove(.lastPlayed) }
        }
        return LibraryQueryCapabilities(
            filters: LibraryFilter.allCases, nativeFilters: nativeFilters, nativeSortFields: fields,
            supportsGenres: true, supportsYears: true, nativeFacets: true
        ).projected(
            using: trackerWatchHistory,
            regularEpisodeCounts: self.kind == .jellyfin && (kind == .series || kind == .mixedLibrary)
        )
    }

    public func libraryQueryFacets(in containerID: String, kind: MediaItemKind) async throws -> LibraryQueryFacets {
        if containerID == collectionDirectoryID { return LibraryQueryFacets() }
        let query = Self.query(forContainerKind: kind)
        return try await client.libraryFacets(
            userID: session.userID, parentID: containerID,
            includeItemTypes: query.includeItemTypes, recursive: query.recursive
        )
    }

    public func libraryQueryInventory(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if containerID == collectionDirectoryID {
            return try await items(in: containerID, kind: kind, page: page)
        }
        let query = Self.query(forContainerKind: kind)
        let fields = libraryQueryCapabilities(in: containerID, kind: kind).nativeSortFields
        let response = try await client.items(
            userID: session.userID, parentID: containerID,
            includeItemTypes: query.includeItemTypes, recursive: query.recursive,
            startIndex: page.startIndex, limit: page.limit,
            sort: page.sort.field != .random && fields.contains(page.sort.field) ? page.sort : .default,
            fields: "PrimaryImageAspectRatio,ProviderIds,SortName,DateCreated,Genres"
                + (page.filters.filter.needsFileMetadata ? ",MediaSources,MediaStreams" : "")
        )
        guard let total = response.TotalRecordCount, total >= 0 else { throw AppError.invalidResponse }
        let cards = try await mapCards(response.Items)
        return MediaPage(items: zip(response.Items, cards).map { dto, card in
            var item = card
            if page.filters.filter.needsFileMetadata {
                let streams = (dto.MediaStreams ?? []) + (dto.MediaSources ?? []).flatMap { $0.MediaStreams ?? [] }
                item.librarySortValues?.hasAtmos = streams.contains { stream in
                    stream.Type == "Audio" && [stream.Profile, stream.DisplayTitle].compactMap { $0 }.contains {
                        $0.localizedCaseInsensitiveContains("atmos") || $0.localizedCaseInsensitiveContains("joc")
                    }
                }
            }
            return item
        }, startIndex: page.startIndex, totalCount: total)
    }

    public func libraryQueryEpisodeInventory(in containerID: String, page: PageRequest) async throws -> MediaPage {
        try await libraryQueryInventory(in: containerID, kind: .episode, page: page)
    }

    public func libraryQueryLetterIndex(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> [LibraryLetterIndexEntry] {
        if needsWatchProjection(in: containerID, kind: kind, page: page) { return [] }
        if page.usesServerCollections(for: kind) {
            // Released servers can apply name predicates before collapsing into differently named box sets.
            return LibraryLetterIndex.deferredEntries(direction: page.sort.direction)
        }
        return try await filteredLetterIndex(in: containerID, kind: kind, sort: page.sort, filters: page.filters)
    }
}
