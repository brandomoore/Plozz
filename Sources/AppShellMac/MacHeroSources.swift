#if os(macOS)
import CoreModels
import CoreNetworking
import HeroKit
import HomeBrowseKit
import SwiftUI

struct MacHeroSourceRequest: Equatable {
    let owner: ObjectIdentifier
    let configuration: HeroConfigurationKey
    let revision: UUID
    let freshness: Int
    let history: UInt64
    let disabled: Set<String>
    let libraries: [String]
    let random: HeroRandomRollStore.Key?

    func hasSameAccessAndContent(as other: Self) -> Bool {
        owner == other.owner && configuration == other.configuration && history == other.history
            && disabled == other.disabled && libraries == other.libraries && random == other.random
    }

    @MainActor init?(_ library: MacLibrary) {
        let settings = library.hero.effectiveSettings
        guard library.active, settings.isActive,
              settings.requiresDiscoveryVerification || (settings.isEnabled(.collection) && !settings.collections.isEmpty)
                || library.heroRandomKey != nil else { return nil }
        owner = ObjectIdentifier(library)
        configuration = HeroConfigurationKey(settings: settings, language: (library.viewer.appLanguage.locale ?? .current).identifier)
        revision = library.revision
        freshness = library.feeds.heroRefresh.revision
        history = library.playback.trackerWatchHistory.revision
        disabled = library.home.visibility.disabledKeys
        libraries = library.heroLibraries.map(\.key)
        random = library.heroRandomKey
    }
}

extension MacLibrary {
    var homeIdentitySources: @Sendable (MediaItem) -> [MediaSourceRef] {
        guard let trackers, trackers.authorized else { return { _ in [] } }
        return trackers.identityIndex.identitySourcesProvider
    }

    func heroSourceContent(_ request: MacHeroSourceRequest,
                           discovery: HeroDiscoveryContentProviding? = nil) async -> HeroCurationResult? {
        guard request == MacHeroSourceRequest(self), !Task.isCancelled else { return nil }
        let accounts = customRowAccounts
        let visibility = home.visibility
        let current: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, request == MacHeroSourceRequest(self) else { return false }
            return accounts.allSatisfy { self.source($0.account.id)?.authorized == true }
        }
        guard !accounts.isEmpty, current() else { return nil }
        let identity = homeIdentitySources
        let runtime = HeroDiscoveryRuntime(accounts: accounts, identitySources: identity, discovery: discovery,
                                           allowsDiscovery: { await current() && request.configuration.allowsDiscovery })
        feeds.heroRefresh.beganCuration()
        await feeds.prepareExposureHistory(in: self)
        guard current(), !Task.isCancelled, let freshness = feeds.heroFreshness else { return nil }
        var settings = hero.effectiveSettings
        settings.sources.removeAll { ![.featured, .collection, .randomFromLibrary].contains($0) }
        let config = request.configuration
        let providers = Dictionary(uniqueKeysWithValues: accounts.map { ($0.account.id, $0.provider) })
        @Sendable func enrich(_ items: [MediaItem]) async -> [MediaItem] {
            await HeroCandidateWatchStateEnricher.enrich(
                items, enabled: config.hideWatched,
                sourceRefs: { item in
                    identity(item).filter { ref in
                        providers[ref.accountID] != nil && (ref.accountID != item.sourceAccountID || ref.itemID != item.id)
                            && ref.libraryID.map { visibility.isEnabled("\(ref.accountID):\($0)") } != false
                    }
                },
                fetch: { ref in
                    guard !Task.isCancelled, let provider = providers[ref.accountID], await current() else { return nil }
                    do { return try await provider.item(id: ref.itemID).taggingSource(ref.accountID) }
                    catch {
                        if !Task.isCancelled { PlozzLog.app.debug("Alternate hero watch state unavailable") }
                        return nil
                    }
                }
            )
        }
        let mutations = await trackers?.pendingHomeMutations() ?? []
        guard current(), !Task.isCancelled else { return nil }
        let result = await HeroCurator().curateResult(
            settings: settings, continueWatching: [], watchlist: [], randomLibraries: request.random?.libraries ?? [],
            watchMutations: mutations.sorted { $0.capturedAt < $1.capturedAt }.compactMap(MediaItemMutation.init(watchMutation:)),
            freshness: freshness,
            featuredProvider: { limit in
                await runtime.candidates(
                    .init(limit: limit, language: config.metadataLanguage, region: Locale.current.region?.identifier ?? "US"),
                    sources: config.discoverySources, hideWatched: config.hideWatched, visibility: visibility
                )
            },
            randomProvider: { [weak self] _, _ in
                guard let self, let key = request.random, await current() else { return [] }
                return await enrich(self.randomTitles(for: key))
            },
            collectionProvider: { selection, limit in
                guard await current() else { throw CancellationError() }
                guard let account = accounts.first(where: selection.matches),
                      selection.libraryKey.map(request.libraries.contains) != false else {
                    return MediaPage(items: [], startIndex: 0, totalCount: 0)
                }
                var page = try await HeroCollectionLoader.load(
                    selection: selection, limit: limit, provider: account.provider, visibility: visibility,
                    seed: freshness.sessionSeed
                )
                guard await current(), !Task.isCancelled else { throw CancellationError() }
                page.items = await enrich(page.items)
                return page
            }
        )
        guard !Task.isCancelled, current() else { return nil }
        return result
    }
}

struct MacHeroSourceOptions: View {
    let library: MacLibrary
    @State private var choosing = false

    var body: some View {
        @Bindable var hero = library.hero
        let settings = hero.effectiveSettings
        if settings.isEnabled(.watchlist), library.hasWatchlist {
            Toggle("Prefer less recently shown Watchlist items", isOn: $hero.settings.watchlistDiscoveryEnabled)
                .macSetting("hero-watchlist-rotation")
        }
        if settings.isEnabled(.collection) {
            Button("Choose Collections…", systemImage: "rectangle.stack") { choosing = true }
                .macSetting("hero-choose-collections")
                .sheet(isPresented: $choosing) {
                    MacCustomRowSources(library: library, sources: Binding(
                        get: { hero.settings.collections.map(HomeContentSource.init(collection:)) },
                        set: { hero.settings.collections = HeroCollectionSelection.normalized($0.compactMap(\.collection)) }
                    ), collectionsOnly: true)
                }
            ForEach(settings.collections) { collection in
                Text(verbatim: collection.title).foregroundStyle(.secondary)
            }
        }
        if settings.isEnabled(.featured) && settings.allowsDiscovery {
            Toggle("Show provider labels", isOn: $hero.settings.showsDiscoverySources)
                .macSetting("hero-provider-labels")
            ForEach(HeroDiscoverySource.allCases) { provider in
                Toggle(isOn: Binding(
                    get: { hero.settings.discoverySources.contains(provider) },
                    set: { enabled in
                        guard hero.allowsDiscovery else { return }
                        var sources = Set(hero.settings.discoverySources)
                        if enabled { sources.insert(provider) } else { sources.remove(provider) }
                        hero.settings.discoverySources = HeroDiscoverySource.allCases.filter(sources.contains)
                    }
                )) { Text(verbatim: provider.displayName) }
                .help(Text(provider.detail))
                .macSetting("hero-discovery-\(provider.rawValue)")
            }
            if settings.discoverySources.isEmpty {
                Text("Select a provider to see Discovery recommendations.").foregroundStyle(.secondary)
            }
        }
    }
}
#endif
