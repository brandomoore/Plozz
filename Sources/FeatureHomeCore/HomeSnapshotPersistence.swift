import Foundation
import CoreModels
import CoreNetworking

extension HomeContent {
    var populatedPreviewRows: Set<HomeRowID> {
        var rows = Set<HomeRowID>()
        if !latest.isEmpty || recentlyAddedCandidates?.isEmpty == false { rows.insert(.global(.recentlyAdded)) }
        for group in librarySections where group.sections.contains(where: {
            $0.id == LibraryHomeRowKind.recentlyAdded.rawValue && !$0.items.isEmpty
        }) {
            rows.insert(.library(group.id, kind: .recentlyAdded))
        }
        for row in serverRows where !row.items.isEmpty { rows.insert(row.definition.id) }
        for row in collectionRows where !row.items.isEmpty { rows.insert(row.definition.rowID) }
        return rows
    }

    @MainActor
    mutating func restorePreviewArtwork(using handler: any MediaItemActionHandling) {
        // One batch shares provider lookups and URL signing across overlapping rows.
        var items: [MediaItem] = []
        var positions: [Int] = []
        var firstIndex: [String: Int] = [:]
        visitPreviewRows { row in
            for item in row {
                let id = item.stablePresentationID
                if let index = firstIndex[id], items[index] == item {
                    positions.append(index)
                } else {
                    firstIndex[id] = items.count
                    positions.append(items.count)
                    items.append(item)
                }
            }
        }
        guard !items.isEmpty else { return }
        let restored = handler.rehydratePersistedArtwork(items)
        guard restored.count == items.count else {
            // Offline resolution can remove unavailable items. Keep each row's boundaries.
            visitPreviewRows { $0 = handler.rehydratePersistedArtwork($0) }
            return
        }
        var remaining = positions[...]
        visitPreviewRows { row in
            let count = row.count
            row = remaining.prefix(count).map { restored[$0] }
            remaining = remaining.dropFirst(count)
        }
    }

    private mutating func visitPreviewRows(_ visit: (inout [MediaItem]) -> Void) {
        visit(&continueWatching)
        visit(&latest)
        if var candidates = recentlyAddedCandidates {
            visit(&candidates)
            recentlyAddedCandidates = candidates
        }
        for group in librarySections.indices {
            for section in librarySections[group].sections.indices {
                visit(&librarySections[group].sections[section].items)
            }
        }
        for index in serverRows.indices { visit(&serverRows[index].items) }
        for index in collectionRows.indices { visit(&collectionRows[index].items) }
    }
}

actor HomeSnapshotPersistence {
    static let shared = HomeSnapshotPersistence()

    private var newestGenerationByScope: [String: UInt64] = [:]
    private var newestHeroGenerationByScope: [String: UInt64] = [:]
    private var newestHeroExposureGenerationByScope: [String: UInt64] = [:]

    func retirePreviews(
        _ rows: Set<HomeRowID>, libraries: Set<String>, generation: UInt64,
        in store: HomeContentStore, scope: HomeSectionPreviews.Scope
    ) {
        guard generation > newestGenerationByScope[store.persistenceScope, default: 0] else { return }
        newestGenerationByScope[store.persistenceScope] = generation
        store.retirePreviews(rows, libraries: libraries, scope: scope)
    }

    func save(
        _ content: HomeViewModel.Content,
        generation: UInt64,
        to store: any HomeContentStoring,
        previewScope: HomeSectionPreviews.Scope? = nil,
        preserveRecentAge: Bool = false,
        preservePreviousWatchlist: Bool,
        preservePreviousContinueWatching: Bool = false,
        excludingUnconfirmedContinueWatchingIDs unconfirmedIDs: Set<String>
    ) {
        let scope = store.persistenceScope
        guard generation > newestGenerationByScope[scope, default: 0] else {
            return
        }
        newestGenerationByScope[scope] = generation
        var durable = content
        if preservePreviousWatchlist {
            durable.watchlist = overlay(
                content.watchlist,
                on: store.load()?.watchlist ?? []
            )
        }
        if preservePreviousContinueWatching, durable.continueWatching.isEmpty {
            // Success on other rows does not prove an empty Continue Watching result.
            // Preserve the saved row until its absence is confirmed.
            durable.continueWatching = store.load()?.continueWatching ?? []
        }
        if !unconfirmedIDs.isEmpty {
            durable.continueWatching.removeAll {
                unconfirmedIDs.contains($0.id)
            }
        }
        if let store = store as? HomeContentStore {
            store.save(durable, previewScope: previewScope, preserveRecentAge: preserveRecentAge,
                       preserveDiscovery: previewScope == nil)
        } else {
            store.save(durable)
        }
    }

    func clear(
        generation: UInt64,
        store: any HomeContentStoring
    ) {
        let scope = store.persistenceScope
        let clearRows = generation > newestGenerationByScope[scope, default: 0]
        let clearHero = generation > newestHeroGenerationByScope[scope, default: 0]
        if clearRows { newestGenerationByScope[scope] = generation }
        if clearHero { newestHeroGenerationByScope[scope] = generation }
        if clearRows && clearHero {
            store.clear()
        } else if clearRows {
            store.clearRows()
        } else if clearHero {
            store.clearHero()
        }
    }

    func saveHero(
        _ items: [MediaItem],
        for key: HeroConfigurationKey,
        generation: UInt64,
        to store: any HomeContentStoring
    ) {
        let scope = store.persistenceScope
        guard generation > newestHeroGenerationByScope[scope, default: 0] else { return }
        newestHeroGenerationByScope[scope] = generation
        IOTimingDiagnostics.measure(
            .homeModelSaveHero, metrics: { _ in .init(items: items.count) }
        ) {
            store.saveHero(items, for: key)
        }
    }

    func clearHero(generation: UInt64, store: any HomeContentStoring) {
        let scope = store.persistenceScope
        guard generation > newestHeroGenerationByScope[scope, default: 0] else { return }
        newestHeroGenerationByScope[scope] = generation
        store.clearHero()
    }

    func saveHeroCandidatePool(
        _ pool: HeroFreshnessCandidatePool,
        for key: HeroConfigurationKey,
        generation: UInt64,
        to store: any HomeContentStoring,
        preservingUnseenWith history: HeroExposureHistory? = nil
    ) {
        let scope = store.persistenceScope
        guard generation > newestHeroGenerationByScope[scope, default: 0] else { return }
        newestHeroGenerationByScope[scope] = generation
        let prepared: HeroFreshnessCandidatePool
        if let history, let previous = store.loadHeroCandidatePool(for: key) {
            prepared = pool.preservingUnseen(from: previous, history: history)
        } else {
            prepared = pool
        }
        store.saveHeroCandidatePool(prepared, for: key)
    }

    func saveHeroExposureHistory(
        _ history: HeroExposureHistory,
        generation: UInt64,
        to store: any HomeContentStoring
    ) {
        let scope = store.persistenceScope
        guard generation > newestHeroExposureGenerationByScope[scope, default: 0] else { return }
        newestHeroExposureGenerationByScope[scope] = generation
        store.saveHeroExposureHistory(history)
    }

    private func overlay(
        _ updates: [MediaItem],
        on previous: [MediaItem]
    ) -> [MediaItem] {
        var updatesByID = Dictionary(
            updates.map { ($0.stablePresentationID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var result = previous.map { item in
            updatesByID.removeValue(forKey: item.stablePresentationID) ?? item
        }
        result.append(contentsOf: updates.filter {
            updatesByID.removeValue(forKey: $0.stablePresentationID) != nil
        })
        return result
    }
}
