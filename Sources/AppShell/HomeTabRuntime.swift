#if canImport(SwiftUI)
import AppRuntime
import CoreUI
import CoreModels
import CoreNetworking
import FeatureHomeCore
import Foundation
import MetadataKit
import TopShelfKit

/// TabView can recreate tabs and discard their state during a load, so the Home model must outlive
/// the tab.
struct HomeTabRuntime {
    let homeViewModel: LazyViewState<HomeViewModel>
    let scopeKey: String
    let updateHomeCatalog: @MainActor (HomeViewModel) -> Void
    let allowsHomeAccess: @MainActor (String) -> Bool
    let topShelf: TopShelfPublication
    var trackerWatchHistory: TrackerWatchHistory? = nil
    @MainActor var continueWatchingRow: [MediaItem] {
        homeViewModel.existingValue(forKey: scopeKey)?.state.value?.continueWatching ?? []
    }

    @MainActor var continueWatchingForDetail: [MediaItem] {
        homeViewModel.existingValue(forKey: scopeKey)?.continueWatchingForDetail ?? []
    }
    let pendingPlay: PendingPlayRequest
    let screenshotDirector: ScreenshotDirector
    var mediaLinkPresentationReady = true
    var resolveMediaLink: @MainActor (MediaDeepLink, [ResolvedAccount], LibraryMatchScope) async throws -> [MediaItem] = { _, _, _ in
        throw AppError.notFound
    }
    var startupWorkGate: StartupBackgroundWorkGate = .immediatelyReleased

    @MainActor
    func waitForBackgroundWork() async throws {
        await startupWorkGate.waitUntilReleased()
        try Task.checkCancellation()
        if HardwarePerformanceTier.resolve().isLegacy, let home = homeViewModel.existingValue(forKey: scopeKey) {
            try await home.waitForHomeNavigationToSettle()
        }
    }

    @MainActor
    static func resolveHomeViewModel(
        box: LazyViewState<HomeViewModel>,
        scopeKey: String,
        updateHomeCatalog: @MainActor (HomeViewModel) -> Void,
        accounts: [ResolvedAccount],
        profileNamespace: String?,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        homeVisibility: HomeLibraryVisibilityModel,
        homeLayoutStore: HomeLayoutStoring,
        homeContentStore: HomeContentStoring,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation],
        appliedWatchRecency: @escaping @Sendable () async -> [String: AppliedResumeRecord],
        mediaItemActionHandler: (any MediaItemActionHandling)?,
        allowsHomeAccess: @escaping @MainActor (String) -> Bool,
        topShelf: TopShelfPublication,
        startupWorkGate: StartupBackgroundWorkGate,
        locale: Locale
    ) -> HomeViewModel {
        box.value(forKey: scopeKey, onDiscard: { $0.invalidate() }) {
            if allowsHomeAccess(scopeKey) {
                homeVisibility.restoreServerDefaults(accounts: accounts)
                let visibility = homeVisibility.visibility
                if visibility.collectionSections.contains(where: \.scansLibrary),
                   HomeCollectionRow.plannedDefinitions(accounts: accounts, visibility: visibility).contains(where: \.scansLibrary) {
                    startupWorkGate.deferIndexForLibraryInventory()
                }
            }
            let model = HomeViewModel(
                accounts: accounts,
                profileNamespace: profileNamespace,
                trackerWatchHistory: trackerWatchHistory,
                layoutStore: homeLayoutStore,
                contentStore: homeContentStore,
                identitySources: identitySources,
                currentVisibility: { homeVisibility.visibility },
                prepareHomeVisibility: { [weak box] homeLoad in
                    await homeVisibility.prepareServerDefaults(
                        accounts: accounts,
                        homeLoad: homeLoad,
                        refreshCachedInBackground: true,
                        onBackgroundUpdate: {
                            guard let existing = box?.existingValue(forKey: scopeKey) else { return }
                            Task { await existing.load(showLoadingState: false) }
                        }
                    )
                },
                isLoadingAllowed: { allowsHomeAccess(scopeKey) },
                sectionDiagnostics: homeVisibility.sectionDiagnostics,
                pendingWatchMutations: pendingWatchMutations,
                recentlyAppliedRecency: appliedWatchRecency,
                mediaItemActionHandler: mediaItemActionHandler,
                contentPublisher: { continueWatching, latest in
                    do { try await startupWorkGate.waitForLaunchWindow() }
                    catch is CancellationError { return }
                    catch { PlozzLog.app.error("Top Shelf scheduling failed"); return }
                    let policy = ArtworkPresentationPolicy(
                        area: .topShelf,
                        settings: ArtworkSettingsStore(namespace: profileNamespace).load(),
                        providers: MetadataProviderSettingsStore().load(),
                        logoLanguage: locale.identifier
                    )
                    await TopShelfPublisher.publish(
                        for: scopeKey, publication: topShelf,
                        continueWatching: continueWatching,
                        latest: latest,
                        locale: locale,
                        spoilerSettings: SpoilerSettingsStore(namespace: profileNamespace).load(),
                        showsContentRatings: ContentRatingSettingsStore(namespace: profileNamespace).load(),
                        resolveMetadata: { item in
                            guard let accountID = item.sourceAccountID else { return item }
                            return try await TopShelfItemResolver.resolve(
                                .init(id: item.id, accountID: accountID), accounts: accounts
                            )
                        },
                        resolveArtwork: { item in
                            let source = MediaArtworkSource(
                                item: item, placement: item.kind == .episode ? .seriesPoster : .poster,
                                policy: policy
                            )
                            guard let artwork = await source.resolve(variant: .posterCard, maxAspectRatio: 1)
                            else { return nil }
                            return await TopShelfArtworkEncoder.shared.data(for: artwork.image, format: .png)
                        },
                        resolveBackdrop: { item in
                            let subject = item.kind == .episode ? ArtworkRouter.seriesArtworkItem(for: item) : item
                            let source = MediaArtworkSource(
                                item: subject, placements: [.detailBackdrop, .poster], policy: policy
                            )
                            guard let artwork = await source.resolve(variant: .heroBackdrop) else { return nil }
                            return await TopShelfArtworkEncoder.shared.data(for: artwork.image, format: .jpeg)
                        }
                    )
                },
                onInitialLiveLoadSettled: { startupWorkGate.homeLoadSettled() },
                droppedShows: .shared
            )
            if HardwarePerformanceTier.resolve().isLegacy {
                startupWorkGate.homeNavigation = model.navigationActivity
            }
            updateHomeCatalog(model)
            return model
        }
    }

    @MainActor
    @discardableResult
    static func preloadHomeIfAuthorized(
        appState: AppState,
        homeViewModelBox: LazyViewState<HomeViewModel>
    ) -> Task<Void, Never>? {
        guard appState.isActiveProfileAuthorized else { return nil }
        let namespace = appState.profilesModel.activeNamespace
        let visibilityModel = appState.profileSettings.homeLibraryVisibilityModel
        let viewModel = resolveHomeViewModel(
            box: homeViewModelBox,
            scopeKey: appState.currentHomeScopeKey,
            updateHomeCatalog: appState.updateHomeCatalog,
            accounts: appState.accountsProviders.homeAccounts,
            profileNamespace: namespace,
            trackerWatchHistory: appState.accountsProviders.trackerWatchHistory,
            homeVisibility: visibilityModel,
            homeLayoutStore: HomeLayoutStore(namespace: namespace),
            homeContentStore: HomeContentStore(namespace: namespace),
            identitySources: appState.identityIndex.identitySourcesProvider,
            pendingWatchMutations: { [weak appState] in await appState?.pendingWatchMutations() ?? [] },
            appliedWatchRecency: { [weak appState] in await appState?.appliedWatchRecency() ?? [:] },
            mediaItemActionHandler: appState.mediaItemActionHandler,
            allowsHomeAccess: { [weak appState] key in
                appState?.allowsHomeAccess(to: key) == true
            },
            topShelf: appState.topShelfPublication,
            startupWorkGate: appState.homeWorkGate,
            locale: appState.profileSettings.appLanguageModel.locale ?? .autoupdatingCurrent
        )
        let initialVisibility = visibilityModel.visibility
        return Task { await viewModel.loadIfNeeded(for: initialVisibility) }
    }
}
#endif
