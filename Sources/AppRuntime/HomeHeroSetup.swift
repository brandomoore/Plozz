#if canImport(UIKit)
import CoreModels
import CoreUI
import FeatureHomeCore

/// Setup can prepare a picture, not a playable lineup. Home still reads live
/// history after admission, even if setup stayed open for a long time.
package struct HomeHeroSetup: Equatable {
    let scope: String
    let selection: Int
    let credentials: [String: CredentialRevision]
    let visibility: HomeLibraryVisibility
    let settings: HeroSettings

    @MainActor
    package init?(
        scope: String, selection: Int, accounts: AccountsProvidersModel,
        visibility: HomeLibraryVisibilityModel, settings: HeroSettings
    ) {
        guard settings.hasFeaturedHero, settings.sources.first == .continueWatching || settings.sources.first == .recentlyAdded,
              accounts.hasResolvedAccounts,
              !accounts.activeProfileAwaitsIdentity, !accounts.activeAccountIDs.isEmpty,
              accounts.navigationAccounts.contains(where: {
                  $0.server.provider != .iptv && $0.server.provider != .subsonic
              }) else { return nil }
        self.scope = scope
        self.selection = selection
        credentials = Dictionary(uniqueKeysWithValues: accounts.navigationAccounts.map {
            ($0.id, accounts.credentialRevision($0))
        })
        self.visibility = visibility.visibility.intent
        self.settings = settings
    }

    @MainActor
    package func prepare(
        accounts: AccountsProvidersModel, layout: HomeLibraryVisibilityModel,
        artwork: ArtworkSettings, style: HeroArtworkStyle,
        isCurrent: @escaping @MainActor () -> Bool,
        warm: @escaping @MainActor (ArtworkReference) async -> Void = { reference in
            _ = await ArtworkImageCache.shared.image(for: reference, variant: .heroPreview, background: true)
        }
    ) async {
        guard !Task.isCancelled, isCurrent() else { return }
        let sources = accounts.homeAccounts
        guard Set(sources.map(\.account.id)) == accounts.activeAccountIDs,
              !sources.contains(where: { $0.provider.trackerWatchHistory?.enabled == true }) else { return }
        await layout.prepareServerDefaults(accounts: sources, isCurrent: isCurrent)
        guard !Task.isCancelled, isCurrent() else { return }

        // Never start discovery, tracker refresh, or a household watchlist import
        // from setup. Only sample the leading server feeds, using Home's limiter.
        var rows = Set<HomeRowKind>()
        for source in settings.sources {
            if source == .continueWatching { rows.insert(.continueWatching) }
            else if source == .recentlyAdded { rows.insert(.recentlyAdded) }
            else { break }
        }
        let current = layout.visibility
        var started = false
        @MainActor @Sendable func prepareFirstPreview(_ progress: HomeAggregator.Progress) async {
            guard !started, !Task.isCancelled, isCurrent(), layout.visibility == current else { return }
            let content = HomeContent(continueWatching: progress.content.continueWatching, latest: progress.content.latest)
            guard let source = HomeHeroLaunchPolicy.openingSource(
                for: settings, content: content, pending: progress.loadingRows
            ) else { return }
            let items = HeroCurator().curateSync(
                settings: HomeHeroLaunchPolicy.openingSettings(settings, source: source),
                continueWatching: content.continueWatching, watchlist: [], recentlyAdded: content.latest
            )
            guard let item = items.first, item.isVisibleOnHome(isLibraryVisible: current.isEnabled),
                  let reference = HeroPresentation.artworkReferences(
                      for: item, style: style, surface: .home, settings: artwork
                  ).first else { return }
            started = true
            await warm(reference)
        }
        await HomeRecommendationScope.$isPreparingHero.withValue(true) {
            _ = await HomeAggregator(globalRows: rows).content(
                from: sources, continueWatchingLimit: 4, latestLimit: 4, visibility: current,
                onProgress: prepareFirstPreview
            )
        }
    }
}
#endif
