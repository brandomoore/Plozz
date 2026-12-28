import CoreModels
import CoreNetworking

/// One library, not a household merge. Preserve the diagnostics for each
/// independent rail so an unavailable endpoint need not hide the others.
package struct LibraryRecommendationSnapshot: Sendable {
    package let recent: HTTPResponseDiagnostics.CapturedResult<HomeRowPage>
    package let watching: HTTPResponseDiagnostics.CapturedResult<[MediaItem]>
    package let hubs: HTTPResponseDiagnostics.CapturedResult<[LibrarySection]>

    package static func load(provider: any MediaProvider, libraryID: String, kind: MediaItemKind,
                             accountID: String?, aggregateHistory: (@Sendable (Int) async throws -> [MediaItem])? = nil) async -> Self {
        let limit = 20
        async let latest = HTTPResponseDiagnostics.capture {
            try await provider.libraryRecentlyAddedPage(in: libraryID, kind: kind, startIndex: 0, limit: limit)
        }
        async let watching = HTTPResponseDiagnostics.capture {
            if let aggregateHistory { return try await aggregateHistory(limit) }
            return try await provider.viewerContinueWatching(accountID: accountID, limit: limit,
                                                             inLibraries: [libraryID], separateNextUp: false)
        }
        async let hubs = HTTPResponseDiagnostics.capture {
            try await provider.libraryHubs(libraryID: libraryID, kind: kind, limit: limit)
        }
        return await Self(recent: latest, watching: watching, hubs: hubs)
    }

    package var cancelled: Bool { recent.isCancelled || watching.isCancelled || hubs.isCancelled }

    package func sections(provider: any MediaProvider, libraryID: String, accountID: String?,
                          retaining previous: [LibrarySection], retainHistory: Bool) -> [LibrarySection] {
        var rows: [LibrarySection] = []
        switch watching.result {
        case .success(let items):
            let scoped = items.filter { provider.contains($0, inLibrary: libraryID) && ContinueWatchingPolicy.admits($0) }
            if !scoped.isEmpty {
                rows.append(LibrarySection(id: "continueWatching", title: "Continue Watching", localizedTitle: "Continue Watching",
                                           style: .landscape, items: scoped.map { item in
                                               accountID.map { item.taggingSource($0) } ?? item
                                           }))
            }
        case .failure:
            if retainHistory { rows += previous.filter { $0.id == "continueWatching" } }
        }
        switch hubs.result {
        case .success(let hubs):
            var occurrences: [String: Int] = [:]
            rows += hubs.compactMap { section -> LibrarySection? in
                guard !section.items.isEmpty else { return nil }
                let key = "\(section.id.utf8.count):\(section.id)\(section.title)"
                let occurrence = occurrences[key, default: 0]
                occurrences[key] = occurrence + 1
                return LibrarySection(
                    id: "hub:\(key):\(occurrence)", title: section.title,
                    localizedTitle: section.localizedTitle, localizedTitleSuffix: section.localizedTitleSuffix,
                    style: section.style,
                    items: section.items.map {
                        let item = $0.libraryID == nil ? $0.taggingLibrary(libraryID) : $0
                        return accountID.map { item.taggingSource($0) } ?? item
                    }
                )
            }
        case .failure: rows += previous.filter { $0.id.hasPrefix("hub:") }
        }
        switch recent.result {
        case .success(let page):
            if !page.items.isEmpty {
                rows.append(LibrarySection(id: "recentlyAdded", title: "Recently Added", localizedTitle: "Recently Added",
                                           items: page.items.map { item in accountID.map { item.taggingSource($0) } ?? item }))
            }
        case .failure: rows += previous.filter { $0.id == "recentlyAdded" }
        }
        return rows
    }
}
