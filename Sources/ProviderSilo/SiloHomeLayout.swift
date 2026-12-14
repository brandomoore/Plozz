import Foundation
import CoreModels

extension SiloProvider: CompleteWatchHistoryProviding {
    public func completeWatchHistory() async throws -> [MediaItem] {
        let response: SiloHomeResponse = try await client.request("/home/sections")
        try Self.validateHomeSections(response.sections)
        let rows = response.sections.filter { $0.definition.kind.isWatchHistory }
        guard rows.contains(where: { $0.definition.kind == .continueWatching }) else { throw AppError.invalidResponse }
        var scope = HomeItemScope(allowedLibraryIDs: nil)
        var items: [MediaItem] = []
        for row in rows {
            guard let cards = row.items, row.total_count == cards.count, row.has_more != true else {
                throw AppError.invalidResponse
            }
            let mapped = try await homeItems(row, limit: .max, scope: &scope)
            guard Set(mapped.map(\.id)) == Set(cards.map { $0.play_content_id ?? $0.content_id }) else {
                throw AppError.invalidResponse
            }
            items += mapped
        }
        return items
    }
}

extension SiloProvider {
    public func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem] {
        try await homeHistoryItems(
            kinds: separateNextUp ? [.continueWatching] : [.continueWatching, .nextUp],
            limit: limit, libraryIDs: libraryIDs
        )
    }

    public func homeNextUp(libraryID: String, limit: Int) async throws -> [MediaItem] {
        try await homeHistoryItems(kinds: [.nextUp], limit: limit, libraryIDs: [libraryID])
    }

    private func homeHistoryItems(
        kinds: Set<ServerHomeSection.Kind>, limit: Int, libraryIDs: [String]?
    ) async throws -> [MediaItem] {
        guard limit > 0, libraryIDs?.isEmpty != true else { return [] }
        // /progress retains dismissed cards so playback can still resume them.
        // Only Home sections are authoritative for membership.
        let response: SiloHomeResponse = try await client.request("/home/sections")
        try Self.validateHomeSections(response.sections)
        var scope = HomeItemScope(allowedLibraryIDs: libraryIDs)
        var seen = Set<String>()
        var items: [MediaItem] = []
        for row in response.sections where row.definition.kind.isWatchHistory {
            let cards = try await homeItems(row, limit: .max, scope: &scope, historyKinds: kinds)
            items += cards.filter {
                [.movie, .episode, .video].contains($0.kind) && seen.insert($0.id).inserted
            }
        }
        return Array(items.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }.prefix(limit))
    }

    public func libraryRecentlyAddedPage(
        in libraryID: String, kind: MediaItemKind, startIndex: Int, limit: Int
    ) async throws -> HomeRowPage {
        guard kind == .movie || kind == .series else {
            return try await catalogRecentlyAddedPage(in: libraryID, kind: kind, startIndex: startIndex, limit: limit)
        }
        guard startIndex >= 0, limit > 0, startIndex < Int.max - limit else { throw AppError.invalidResponse }
        let response: SiloHomeResponse = try await client.request("/library/\(try SiloAPI.pathComponent(libraryID))/sections")
        try Self.validateHomeSections(response.sections)
        guard let row = response.sections.first(where: { $0.definition.kind == .recentlyAdded }) else {
            return .init(items: [], nextOffset: nil)
        }
        var scope = HomeItemScope(allowedLibraryIDs: nil)
        let items = try await homeItems(row, limit: startIndex + limit + 1, scope: &scope)
        return .prefix(items.map { $0.taggingLibrary(libraryID) }, startIndex: startIndex, limit: limit)
    }

    public func serverHomeLayout() async throws -> ServerHomeLayout? {
        let sections: [SiloHomeSection]
        do {
            let layout: SiloHomeResponse = try await client.request("/home/layout")
            sections = layout.sections
        } catch AppError.notFound {
            do {
                let layout: SiloHomeResponse = try await client.request("/home/sections")
                sections = layout.sections
            } catch AppError.notFound {
                return nil
            }
        }
        try Self.validateHomeSections(sections)
        return ServerHomeLayout(sections: sections.map(\.definition), source: .server)
    }

    public func serverHomeItems(
        section: ServerHomeSection, limit: Int, excludingLibraryIDs: Set<String>
    ) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        let row: SiloHomeSection
        do {
            row = try await client.request("/home/sections/\(try SiloAPI.pathComponent(section.id))/items")
        } catch AppError.notFound {
            let response: SiloHomeResponse = try await client.request("/home/sections")
            try Self.validateHomeSections(response.sections)
            guard let found = response.sections.first(where: { $0.id == section.id }) else {
                throw AppError.notFound
            }
            row = found
        }
        guard row.id == section.id else { throw AppError.invalidResponse }
        var scope = try await homeScope(excludingLibraryIDs: excludingLibraryIDs)
        return try await homeItems(row, limit: limit, scope: &scope)
    }

    public func serverHomeItems(
        sections: [ServerHomeSection], limit: Int, excludingLibraryIDs: Set<String>
    ) async -> [String: Result<[MediaItem], AppError>] {
        var results: [String: Result<[MediaItem], AppError>] = [:]
        guard !sections.isEmpty else { return results }
        do {
            try Task.checkCancellation()
            guard limit > 0 else {
                for section in sections { results[section.id] = .success([]) }
                return results
            }
            // Share one fresh response across this refresh, never across logins or watch mutations.
            let response: SiloHomeResponse = try await client.request("/home/sections")
            try Self.validateHomeSections(response.sections)
            let rows = Dictionary(uniqueKeysWithValues: response.sections.map { ($0.id, $0) })
            var scope = try await homeScope(excludingLibraryIDs: excludingLibraryIDs)
            for section in sections where results[section.id] == nil {
                do {
                    try Task.checkCancellation()
                    let row: SiloHomeSection
                    if let included = rows[section.id] {
                        row = included
                    } else {
                        // Bulk Home can omit empty seasonal or hide-watched rows
                        // that still exist in the layout. Ask the row itself.
                        row = try await client.request(
                            "/home/sections/\(try SiloAPI.pathComponent(section.id))/items"
                        )
                    }
                    guard row.id == section.id else { throw AppError.invalidResponse }
                    results[section.id] = .success(try await homeItems(
                        row, limit: limit, scope: &scope
                    ))
                } catch {
                    let failure = Self.homeError(error)
                    results[section.id] = .failure(failure)
                    if failure.interruptsAccountReads { throw failure }
                }
            }
        } catch {
            for section in sections where results[section.id] == nil {
                results[section.id] = .failure(Self.homeError(error))
            }
        }
        return results
    }

    private struct HomeItemScope {
        let allowedLibraryIDs: [String]?
        var memberships: [String: String] = [:]
        var excludedItems = Set<String>()
        var playableItems: [String: MediaItem] = [:]
        var missingItems = Set<String>()
    }

    private func homeScope(excludingLibraryIDs: Set<String>) async throws -> HomeItemScope {
        let allowed = excludingLibraryIDs.isEmpty ? nil
            : try await libraries().filter { !excludingLibraryIDs.contains($0.id) }.map(\.id)
        return HomeItemScope(allowedLibraryIDs: allowed)
    }

    private func homeItems(
        _ row: SiloHomeSection, limit: Int, scope: inout HomeItemScope,
        historyKinds: Set<ServerHomeSection.Kind>? = nil
    ) async throws -> [MediaItem] {
        guard let cards = row.items else { throw AppError.invalidResponse }
        if scope.allowedLibraryIDs?.isEmpty == true { return [] }
        var items: [MediaItem] = []
        var seen = Set<String>()
        var requested = Set<String>()
        for card in cards {
            try Task.checkCancellation()
            guard ["movie", "series", "season", "episode", "video"].contains(card.type ?? "") else { continue }
            let kind = card.historyKind(in: row.definition.kind)
            if let historyKinds, !historyKinds.contains(kind) { continue }
            var candidate = map(card)
            if kind.isWatchHistory,
               let target = card.play_content_id, target != card.content_id {
                guard requested.insert(target).inserted, !scope.missingItems.contains(target) else { continue }
                let existing: MediaItem
                if let cached = scope.playableItems[target] {
                    existing = cached
                } else if let loaded = try await existingHomeItem(id: target) {
                    scope.playableItems[target] = loaded
                    existing = loaded
                } else {
                    scope.missingItems.insert(target)
                    continue
                }
                candidate = existing
                candidate = inheritingSeriesArtwork(candidate, from: map(card))
                Self.applyResume(position: card.position_seconds, duration: card.duration_seconds, to: &candidate)
                candidate.lastPlayedAt = card.progress_updated_at.flatMap(Self.date) ?? candidate.lastPlayedAt
            }
            if let allowed = scope.allowedLibraryIDs {
                guard !scope.excludedItems.contains(candidate.id) else { continue }
                let membership: String
                if let cached = scope.memberships[candidate.id] {
                    membership = cached
                } else if let found = try await homeLibraryID(for: candidate, in: allowed) {
                    scope.memberships[candidate.id] = found
                    membership = found
                } else {
                    scope.excludedItems.insert(candidate.id)
                    continue
                }
                candidate.libraryID = membership
            }
            if kind.isWatchHistory {
                candidate.isServerWatchHistoryMember = true
                guard ContinueWatchingPolicy.admits(candidate) else { continue }
            }
            guard seen.insert(candidate.id).inserted else { continue }
            items.append(candidate)
            if items.count == limit { break }
        }
        return items
    }

    func homeLibraryID(for item: MediaItem, in libraryIDs: [String]) async throws -> String? {
        for libraryID in libraryIDs {
            let matches = try await catalogDTOs([
                URLQueryItem(name: "library_id", value: libraryID),
                URLQueryItem(name: "q", value: item.title),
                URLQueryItem(name: "type", value: item.kind.rawValue)
            ], limit: Int.max, stoppingAtID: item.id)
            if matches.contains(where: { $0.content_id == item.id }) { return libraryID }
        }
        return nil
    }

    private static func validateHomeSections(_ sections: [SiloHomeSection]) throws {
        var seen = Set<String>()
        for section in sections {
            _ = try SiloAPI.pathComponent(section.id)
            guard seen.insert(section.id).inserted else { throw AppError.invalidResponse }
        }
    }

    private static func homeError(_ error: Error) -> AppError {
        (error as? AppError) ?? (error is CancellationError ? .cancelled : .invalidResponse)
    }
}

extension SiloItem {
    func historyKind(in section: ServerHomeSection.Kind) -> ServerHomeSection.Kind {
        // Silo also delivers untouched successors in its combined continue_watching section.
        if section == .continueWatching, progress_updated_at == nil,
           series_id != nil || type == "series" { return .nextUp }
        return section
    }
}

private struct SiloHomeResponse: Decodable, Sendable {
    let sections: [SiloHomeSection]
}

private struct SiloHomeSection: Decodable, Sendable {
    let id: String
    let section_type: String
    let title: String?
    let items: [SiloItem]?
    let total_count: Int?
    let has_more: Bool?

    var definition: ServerHomeSection {
        let kind: ServerHomeSection.Kind
        switch section_type {
        case "continue_watching": kind = .continueWatching
        case "next_up": kind = .nextUp
        case "recently_added": kind = .recentlyAdded
        default: kind = .recommendations
        }
        return ServerHomeSection(id: id, kind: kind, title: title)
    }
}
