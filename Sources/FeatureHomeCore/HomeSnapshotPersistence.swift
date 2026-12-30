import Foundation
import CoreModels
import CoreNetworking

actor HomeSnapshotPersistence {
    static let shared = HomeSnapshotPersistence()

    private var newestGenerationByScope: [String: UInt64] = [:]
    private var newestHeroGenerationByScope: [String: UInt64] = [:]
    private var newestHeroExposureGenerationByScope: [String: UInt64] = [:]

    func save(
        _ content: HomeViewModel.Content,
        generation: UInt64,
        to store: any HomeContentStoring,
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
        store.save(durable)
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
