import CoreModels
import Foundation

package struct HomeSectionPreviews: Codable, Sendable {
    package struct Scope: Codable, Equatable, Sendable {
        fileprivate let viewers: [String]
        private let disabled: Set<String>
        let hideWatched: Bool

        package init(accounts: [ResolvedAccount], visibility: HomeLibraryVisibility) {
            viewers = accounts.map(LibraryInventoryStore.shared.scope)
            disabled = visibility.disabledKeys
            hideWatched = visibility.hideWatchedRecentlyAdded
        }
    }

    private struct Preview<Definition: Codable & Sendable>: Codable, Sendable {
        let definition: Definition
        let items: [MediaItem]
        let hasMore: Bool
        var browseID: String?
        var savedAt = Date()
    }

    let scope: Scope
    private var recent: [Preview<String>]
    private var servers: [Preview<HomeServerRowDefinition>]
    private var custom: [Preview<CollectionSection>]

    mutating func remove(_ rows: Set<HomeRowID>) {
        recent.removeAll { rows.contains(.library($0.definition, kind: .recentlyAdded)) }
        servers.removeAll { rows.contains($0.definition.id) }
        custom.removeAll { rows.contains($0.definition.rowID) }
    }

    init(_ content: HomeContent, scope: Scope, previous: Self?) {
        self.scope = scope
        let prior = previous?.scope == scope ? previous : nil
        recent = content.librarySections.compactMap { group in
            guard !group.loadingRows.contains(.recentlyAdded),
                  let row = group.sections.first(where: { $0.id == LibraryHomeRowKind.recentlyAdded.rawValue }),
                  !row.items.isEmpty else { return nil }
            if group.failures[.recentlyAdded] != nil { return prior?.recent.first { $0.definition == group.id } }
            return Preview(definition: group.id, items: row.items, hasMore: row.hasMore)
        }
        servers = content.serverRows.compactMap { row in
            guard !row.isLoading, !row.items.isEmpty,
                  !row.definition.section.kind.isWatchHistory else { return nil }
            if row.failure != nil { return prior?.servers.first { $0.definition == row.definition } }
            return Preview(definition: row.definition, items: row.items, hasMore: row.hasMore, browseID: row.browseID)
        }
        custom = content.collectionRows.compactMap { row in
            guard !row.isLoading, !row.items.isEmpty,
                  !row.definition.sources.contains(where: { $0.home != nil || $0.isHistoryFeed || $0.isMDBList })
            else { return nil }
            if row.failure != nil || !row.sourceFailures.isEmpty {
                guard row.sourceFailures.count == row.definition.sources.count || row.definition.sources.count == 1 else { return nil }
                return prior?.custom.first { $0.definition == row.definition }
            }
            return Preview(definition: row.definition, items: row.items, hasMore: row.hasMore)
        }
    }

    func restore(into content: inout HomeContent, accounts: [ResolvedAccount], visibility: HomeLibraryVisibility, since cutoff: Date) {
        let current = Scope(accounts: accounts, visibility: visibility)
        guard !accounts.isEmpty, scope == current else {
            content.latest = []
            content.recentlyAddedCandidates = nil
            if scope.viewers != current.viewers { content.libraries = [] }
            return
        }
        content.librarySections = recent.compactMap { row in
            guard row.savedAt > cutoff, let library = content.libraries.first(where: { $0.key == row.definition }) else { return nil }
            return HomeLibrarySectionGroup(library: library, sections: [
                .recentlyAdded(in: library.library, items: row.items, hasMore: row.hasMore)
            ])
        }
        content.serverRows = servers.filter { $0.savedAt > cutoff }.map {
            HomeServerRow(definition: $0.definition, items: $0.items, hasMore: $0.hasMore, browseID: $0.browseID)
        }
        content.collectionRows = custom.compactMap { row in
            guard row.savedAt > cutoff, row.definition.sources.allSatisfy({ $0.isAvailable(accounts: accounts, visibility: visibility) })
            else { return nil }
            return HomeCollectionRow(definition: row.definition, items: row.items, hasMore: row.hasMore)
        }
    }
}
