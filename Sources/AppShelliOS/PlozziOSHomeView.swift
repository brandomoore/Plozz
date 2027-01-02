#if os(iOS)
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import FeatureSettings
import HeroUI
import MetadataKit
import Observation
import RatingsService
import SwiftUI
import UIKit

@MainActor
@Observable
final class PlozziOSHomeHeroPullModel {
    var distance: CGFloat = 0
    var isVisible = true

    func update(_ distance: CGFloat) {
        guard self.distance != distance else { return }
        self.distance = distance
    }
}

private struct PlozziOSHomeIsFrontmostKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    @Entry var plozzHomeEntranceReady: (@MainActor (String) -> Void)? = nil

    var plozziOSHomeIsFrontmost: Bool {
        get { self[PlozziOSHomeIsFrontmostKey.self] }
        set { self[PlozziOSHomeIsFrontmostKey.self] = newValue }
    }
}

private struct HomeEntranceReadiness: ViewModifier {
    @Environment(\.plozzHomeEntranceReady) private var report
    let profileID: String
    let ready: Bool

    func body(content: Content) -> some View {
        content.onChange(of: ready && report != nil ? profileID : nil, initial: true) { _, id in
            if let id { report?(id) }
        }
    }
}

/// The outgoing feed stays mounted during the crossfade. Its scrolling
/// controls must disappear before the editor toolbar takes the same space.
private struct HomePageActionVisibility: ViewModifier {
    @Binding var session: PlozziOSHomeEditSession?

    func body(content: Content) -> some View {
        content
            .opacity(session == nil ? 1 : 0)
            .transaction(value: session != nil) { $0.animation = nil }
    }
}

private struct HomeSignInOverlay: ViewModifier {
    let appModel: PlozziOSAppModel
    let isVisible: Bool
    @Environment(\.managedProviderSetupRouter) private var router
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var logoSize = 24.0

    func body(content: Content) -> some View {
        let notice = isVisible && router != nil && router?.reauthenticationAccount == nil
            && appModel.transientStatusPresenter.message == nil && appModel.guidePreparation.notificationStatus == nil
            ? appModel.homeSignInNotice : nil
        content.adaptiveStatusOverlay(isPresented: notice != nil) {
            if let notice, let router {
                PlozziOSDismissibleStatusNotice(palette: palette, dismissIdentifier: "home-sign-in-dismiss", onDismiss: {
                    appModel.dismissHomeSignIn(notice)
                }) {
                    Button { appModel.openHomeSignIn(notice, using: router) } label: {
                        Label {
                            Text(notice.title)
                        } icon: {
                            ProviderBrandMark(provider: notice.provider, size: logoSize, showsBackground: false)
                                .accessibilityHidden(true)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home-sign-in-action")
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 16)
            }
        }
        .onChange(of: notice, initial: true) { _, notice in
            if let notice {
                AccessibilityNotification.Announcement(
                    String(localized: notice.title) // l10n:content — resolved for an immediate spoken announcement
                ).post()
            }
        }
    }
}

extension PlozziOSAppModel {
    var plozziOSSeasonRequestContextID: String {
        let actor: String
        switch activeSeerrRequestIdentity {
        case .admin:
            actor = "admin"
        case let .user(id, server):
            actor = "user:\(id):\(server?.canonicalURL ?? "unbound")"
        }
        return [
            seerService.connectionRevision.uuidString,
            seerService.serverIdentity?.canonicalURL ?? "disconnected",
            profiles.activeProfileID,
            actor
        ].joined(separator: "|")
    }
}

struct PlozziOSHomeLoadID: Equatable {
    let visibility: HomeLibraryVisibility
    let viewModelID: ObjectIdentifier
    let isLoadingAllowed: Bool

    init(
        visibility: HomeLibraryVisibility,
        viewModel: HomeViewModel,
        isLoadingAllowed: Bool = true
    ) {
        self.visibility = visibility
        viewModelID = ObjectIdentifier(viewModel)
        self.isLoadingAllowed = isLoadingAllowed
    }
}

struct PlozziOSHomeEmptyState: View {
    let hasAccounts: Bool
    let onAddSource: () -> Void
    var onReceiveSetup: (() -> Void)?
    var isOfflineMode = false

    private var title: LocalizedStringResource {
        if isOfflineMode { return "No Downloads" }
        return hasAccounts ? "Nothing to watch yet" : "Build your library"
    }

    private var explanation: LocalizedStringResource {
        if isOfflineMode { return "Downloaded movies and episodes appear here." }
        return hasAccounts
            ? "Add media to a source, or connect another."
            : "Connect a media server, network share, or IPTV provider."
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 16) {
                        PlozzBrandArtwork(.neutral)
                            .frame(width: 64, height: 64)
                            .accessibilityHidden(true)
                        VStack(spacing: 8) {
                            Text(title)
                                .font(.title2.weight(.semibold))
                                .plozzForeground(.primary)
                                .accessibilityAddTraits(.isHeader)
                            Text(explanation)
                                .font(.subheadline)
                                .plozzForeground(.secondary)
                        }
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if !isOfflineMode {
                        VStack(spacing: 12) {
                            Button(action: onAddSource) {
                                Label {
                                    Text(SettingsCopy.addSource)
                                } icon: {
                                    Image(systemName: "plus")
                                }
                                .plozzPageActionLabel()
                            }
                            .plozzPageActionButton()
                            .accessibilityIdentifier("home-add-source")
                            if let onReceiveSetup {
                                Button(action: onReceiveSetup) {
                                    Text("Set Up from Another Device")
                                        .plozzPageActionLabel()
                                }
                                .plozzPageActionButton(role: .secondary)
                            }
                        }
                        .frame(maxWidth: 320)
                    }
                }
                .frame(maxWidth: 360)
                .frame(maxWidth: .infinity)
                .padding(24)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct PlozziOSHomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.homeLiveTVSnapshot) private var liveTV
    @Environment(\.isPreparingHomeLiveTV) private var preparingLiveTV
    @Environment(\.openWatchlist) private var openWatchlist
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozziOSHeroContainerHeight) private var heroContainerHeight
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.plozziOSHomeIsFrontmost) private var homeIsFrontmost
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.locale) private var locale
    @Environment(HeroTrailerController.self) private var trailerController
    private let viewModel: HomeViewModel
    @State private var featuredItems: [MediaItem] = []
    @State private var featuredTrailers = FeaturedTrailerCoordinator()
    @State private var homeIsScrolling = false
    @State private var featuredConfiguration: HeroConfigurationKey?
    @State private var featuredDisabledLibraryKeys: Set<String> = []
    @State private var heroItems: [MediaItem] = []
    /// Keep both visible slides in place while a swipe is in progress.
    @State private var heroPinnedItemIDs: Set<String> = []
    @State private var heroRetainedItemIDs: Set<String> = []
    /// An explicit settings change starts a new lineup instead of merging into the old one.
    @State private var heroCuratedConfiguration: HeroConfigurationKey?
    @State private var heroCompletedLoadKey: HeroCurationLoadKey?
    @State private var heroOpeningKey: HeroCurationLoadKey?
    /// The full live curation replaces the provisional opener or launch snapshot
    /// rather than aging stale titles through `HeroLiveMerge.retentionGrace`.
    @State private var heroHasCompletedLiveCuration = false
    /// Keep this predicate out of the SwiftUI modifier chain to limit type-checking cost.
    private var heroFreshnessRunKey: Bool {
        let active = homeIsFrontmost && homePageIsVisible && scenePhase == .active
        let idle = playbackRequest == nil
        let heroOn = appModel.settings.hero.effectiveSettings.isActive
        return active && idle && heroOn
    }
    private func frameTelemetryKey(_ state: LoadState<HomeContent>) -> String {  // l10n:content — PLZXFAN frame telemetry, never rendered
        "state=\(state.diagnosticName) snapshot=\(viewModel.hasPersistedSnapshot) "
            + "loadingRows=\(viewModel.loadingRows.count) heroItems=\(heroItems.count) "
            + "heroShown=\(viewModel.hasCompletedLiveLoad) "
            + "agenda=\(viewModel.upcoming.homeRowFallback) agendaLoading=\(viewModel.upcoming.isLoading)"
    }
    @State private var heroCuratedDisabledLibraryKeys: Set<String> = []
    @State private var heroRetainedMisses: [String: Int] = [:]
    @State private var heroEligibility = HeroSourceEligibility.unrestricted
    @State private var heroSupportingIndex = HeroSupportingSourceIndex()
    @State private var heroCandidatePool = HeroFreshnessCandidatePool.empty
    /// Background refreshes should not reshuffle every connected library.
    @State private var heroRandomRolls = HeroRandomRollStore()
    @State private var playbackRequest: PlozziOSPlaybackRequest?
    @State private var pendingResumeRequest: PlozziOSPlaybackRequest?
    @State private var pendingResumeAnchorID: String?
    @State private var externalOpening = ExternalMediaOpening()
    @State private var isRequestingHero = false
    @State private var heroRequestStatuses: [String: MediaAvailabilityStatus] = [:]
    @State private var heroStatusContext: String?
    @State private var completedStatusKey: HeroStatusRefreshKey?
    @State private var confirmedStatusIDs: Set<String> = []
    /// Only the backdrop observes distance, so scrolling does not invalidate the rows.
    @State private var heroPullModel = PlozziOSHomeHeroPullModel()
    @State private var heroRequestStatusSetAt: [String: Date] = [:]
    @State private var heroRequestConfirmItem: MediaItem?
    @State private var heroRequestConfirmSeasons: [Int]?
    @State private var heroRequestConfirmContext: String?
    @State private var heroRequestError: LocalizedStringResource?
    @State private var heroSeasonRequestItem: MediaItem?
    @State private var heroSeasonRequestStates: [String: SeasonRequestState] = [:]
    @State private var heroSeasonRequestContext: String?
    @State private var heroSeasonLookupFailures: Set<String> = []
    @State private var heroSeasonLookupIDs: [String: UUID] = [:]
    @State private var heroSeasonRefreshingKeys: Set<String> = []
    @State private var watchlistIntentRevision = 0
    @State private var discoveryIdentityRevision = 0
    @State private var homeHasAppeared = false
    @State private var homePageIsVisible = false
    @State private var rowBrowser: HomeRowBrowseModel?
    @State private var showingHomeCustomization = false
    @State private var showingUpcoming = false
    // The feed can temporarily remove a row during reconnect. Keep only its leading ID in this Home.
    @State private var releasePositions: [HomeRowID: UpcomingRelease.ID] = [:]
    @State private var editingHomeRow: PlozziOSHomeRowSettingsRoute?
    @State private var homeEditSession: PlozziOSHomeEditSession?
    @Namespace private var homeRowMotion
    @State private var homeViewport = PlozziOSHomeEditViewport()
    @State private var heroFreshnessRefresh = HeroFreshnessRefreshDriver()
    private let appModel: PlozziOSAppModel
    private let entranceProfileID: String
    private let onAddServer: () -> Void
    private let onShowSettings: () -> Void
    private let heroMetadataEnricher: HeroMetadataEnricher

    private func browseAction(for row: HomePresentationRow) -> (() -> Void)? {
        guard row.supportsBrowsing(
            loadedItemThreshold: isRunningOnMac ? PlozziOSMediaRailLayout.desktopBrowseThreshold : nil
        ) else { return nil }
        if row.id == .global(.watchlist) { return openWatchlist }
        return { rowBrowser = viewModel.browseRow(row) }
    }

    init(
        appModel: PlozziOSAppModel,
        viewModel: HomeViewModel,
        onAddServer: @escaping () -> Void,
        onShowSettings: @escaping () -> Void
    ) {
        self.appModel = appModel
        entranceProfileID = appModel.profiles.activeProfileID
        self.onAddServer = onAddServer
        self.onShowSettings = onShowSettings
        let heroAccounts = appModel.accountsProviders.resolvedActiveAccounts
        let identitySources = appModel.identityIndex.identitySourcesProvider
        heroMetadataEnricher = HeroMetadataEnricher(
            accounts: heroAccounts,
            targetSelector: {
                PlaybackSourceSelection.bestPlayItem(
                    $0,
                    accounts: heroAccounts,
                    identitySources: identitySources
                )
            },
            ratingsProvider: appModel.ratingsProvider,
            requestIdentityResolver: { [seer = appModel.seerService] item in
                guard await seer.hasRequestDestination else { return nil }
                return await ExternalTitleMetadataResolver.shared.tmdbID(for: item)
            },
            libraryTargetResolver: heroLibraryTargetResolver(
                in: heroAccounts, identitySources: identitySources,
                visibility: { [visibility = appModel.settings.homeVisibility] in
                    await visibility.visibility
                },
                allowsDiscovery: { [hero = appModel.settings.hero] in
                    await hero.allowsDiscovery
                }
            ),
            hideWatched: appModel.settings.hero.effectiveSettings.hideWatched
        )
        self.viewModel = viewModel
        _discoveryIdentityRevision = State(initialValue: appModel.identityIndex.identityRevisionProvider())
        let settings = appModel.settings.hero.effectiveSettings
        if FanoutDiagnostics.isEnabled {
            let cachedHero = viewModel.cachedHeroItems(for: settings)
            let rowSeed = Self.cachedRowHeroSeed(for: settings, content: viewModel.isShowingCachedSnapshot ? viewModel.state.value : nil)
            FanoutDiagnostics.emit(
                "HOMESEED launch active=\(settings.isActive) "
                + "sources=\(settings.sources.map(\.rawValue).joined(separator: ",")) "
                + "cached=\(cachedHero.map { String($0.count) } ?? "nil") "
                + "rowSeed=\(rowSeed.map { String($0.count) } ?? "nil") "
                + "cachedContent=\(viewModel.state.value != nil) "
                + "store=\(viewModel.hasPersistedSnapshot) "
                + "cw=\(viewModel.state.value?.continueWatching.count ?? -1) "
                + "liveLoadDone=\(viewModel.hasCompletedLiveLoad)"
            )
        }
        if settings.isActive,
           let seed = viewModel.cachedHeroItems(for: settings)
                ?? Self.cachedRowHeroSeed(for: settings, content: viewModel.isShowingCachedSnapshot ? viewModel.state.value : nil) {
            _heroItems = State(initialValue: HeroDiscoveryStatus.clearingRequestStatus(in: seed))
            _heroCuratedConfiguration = State(
                initialValue: HeroConfigurationKey(settings: settings)
            )
            _heroCuratedDisabledLibraryKeys = State(
                initialValue: appModel.settings.homeVisibility.visibility.disabledKeys
            )
        }
    }

    private var failedPlexAccount: Account? {
        let accounts = appModel.accountsProviders.navigationAccounts
        let failures = appModel.settings.discoveredLibraries.failures
        return accounts.first { account in
            account.server.provider == .plex && (failures[account.id] == .serverUnreachable
                || (accounts.count == 1 && failures[account.id] == nil))
        }
    }

    @ViewBuilder private var plexLibraryRecovery: some View {
        if homeIsFrontmost, homePageIsVisible, !appModel.isOfflineMode, let account = failedPlexAccount {
            PlozziOSPlexNetworkRecovery(server: account.server, failure: .serverUnreachable) {
                await viewModel.load()
            }
            .id(appModel.navigationLibrariesScopeKey)
        }
    }

    private var homeEditScope: String? {
        guard appModel.allowsHomeContentAccess, !appModel.managementRequiresParentalPIN,
              !appModel.isOfflineMode else { return nil }
        return appModel.navigationLibrariesScopeKey
    }

    private var homeEditAnimation: Animation? {
        reduceMotion ? nil : HomeEditorTransition.motion
    }

    private var editHomeAction: (() -> Void)? {
        guard let scope = homeEditScope else { return nil }
        return {
            guard scope == homeEditScope, homeEditSession == nil else { return }
            viewModel.noteHomeNavigationInteraction()
            // Commit the native menu dismissal before building the editor's first cards.
            CATransaction.begin()
            CATransaction.setCompletionBlock { [settings = appModel.settings] in
                guard scope == homeEditScope, settings === appModel.settings, homePageIsVisible,
                      homeIsFrontmost, homeEditSession == nil else { return }
                let entrance = reduceMotion ? nil : UUID()
                let session = PlozziOSHomeEditSession(
                    scope: scope, settings: settings, accounts: appModel.accountsProviders.resolvedActiveAccounts,
                    initialRow: homeViewport.anchor, entrance: entrance
                )
                var transaction = Transaction()
                transaction.addAnimationCompletion {
                    guard let entrance, homeEditSession?.entrance == entrance else { return }
                    homeEditSession?.entrance = nil
                }
                withTransaction(transaction) { homeEditSession = session }
            }
            CATransaction.commit()
        }
    }

    var body: some View {
        let fallbacks = PlozziOSTabShell.homeRowFallbacks(
            appModel: appModel, viewModel: viewModel, preparingLiveTV: preparingLiveTV
        )
        let displayState = HomePresentationRow.displayState(
            viewModel.state, liveTV: liveTV,
            visibility: appModel.settings.homeVisibility.visibility,
            upcoming: viewModel.upcoming.homeReleases(), fallbacks: fallbacks
        )
        let isEditing = homeEditSession != nil && homeEditSession?.scope == homeEditScope
            && homeEditSession?.settings === appModel.settings
        let hasScrollingContent = switch displayState {
        case .idle, .loading, .loaded: true
        case .empty, .failed: false
        }
        let usesScrollingPageActions = hasScrollingContent
            && horizontalSizeClass == .compact && !usesVerticalToolbar
        Group {
            // Removing the last row must not replace the editor with an empty-state page.
            switch (displayState, isEditing) {
            case (_, true), (.idle, _), (.loading, _), (.loaded, _):
                homeContent(
                    viewModel.presentedContent(displayState.value ?? viewModel.loadingPresentationContent),
                    fallbacks: fallbacks,
                    usesScrollingPageActions: usesScrollingPageActions, editSession: isEditing ? homeEditSession : nil
                )
            case (.empty, _):
                PlozziOSHomeEmptyState(
                    hasAccounts: true, onAddSource: onAddServer, isOfflineMode: appModel.isOfflineMode
                )
            case let (.failed(error), _):
                ContentUnavailableView {
                    Label(
                        "Unable to load Home",
                        systemImage: "exclamationmark.triangle"
                    )
                } description: {
                    Text(error.userMessage)
                } actions: {
                    ProfileUnlockButton(error)
                    if error == .serverUnreachable { plexLibraryRecovery }
                    Button("Try Again") {
                        Task { await viewModel.load() }
                    }
                }
            }
        }
        .modifier(HomeEntranceReadiness(profileID: entranceProfileID, ready: !hasScrollingContent))
        .modifier(HomeSignInOverlay(appModel: appModel, isVisible: !isEditing && homeIsFrontmost && homePageIsVisible))
        .onChange(of: homeEditSession != nil && !isEditing) { _, invalidated in
            guard invalidated else { return }
            homeEditSession = nil
            homeViewport = PlozziOSHomeEditViewport()
        }
        .modifier(
            HomePresentationDiagnostics(
                frameKey: FanoutDiagnostics.isEnabled ? frameTelemetryKey(displayState) : nil,
                cwCount: viewModel.state.value?.continueWatching.count ?? -1,
                cwPlaceholder: viewModel.loadingRows.contains(.continueWatching),
                cachedSnapshot: viewModel.isShowingCachedSnapshot
            )
        )
        .plozziOSTracksHeroContainerHeight()
        .artworkGradientBackground(
            scope: ObjectIdentifier(viewModel), isVisible: homeIsFrontmost && homeHasAppeared,
            tintSaturation: AmbientGradientBackground.fullscreenHeroTintSaturation, isHome: true
        )
        .onAppear { homeHasAppeared = true }
        .plozzOnPageAppearanceChange { homePageIsVisible = $0 }
        .environment(\.plozzCardCaptionView, .home)
        .onDisappear { homeHasAppeared = false }
        .navigationDestination(isPresented: $showingUpcoming) { [appModel, viewModel] in
            UpcomingView(model: viewModel.upcoming, interval: UpcomingFeedLoader.window())
                .plozziOSItemNavigation(appModel: appModel)
        }
        .navigationDestination(item: $editingHomeRow) { [appModel] route in
            PlozziOSHomeRowSettingsDestination(route: route, appModel: appModel)
        }
        .onChange(of: showingHomeCustomization) { _, requested in
            guard requested else { return }
            showingHomeCustomization = false
            editHomeAction?()
        }
        // Capturing the whole Home view here loops navigation updates on iOS 18.
        .navigationDestination(item: $rowBrowser) { [appModel] browser in
            PlozziOSRowBrowser(browser: browser, appModel: appModel)
        }
        .onChange(of: ObjectIdentifier(viewModel)) { _, _ in
            rowBrowser?.invalidate()
            rowBrowser = nil
            resetHeroScope()
        }
        .onChange(of: appModel.settings.homeVisibility.visibility.disabledKeys) { _, disabled in
            heroOpeningKey = nil
            heroPinnedItemIDs = []
            heroRetainedItemIDs = []
            heroRetainedMisses = [:]
            let settings = appModel.settings.hero.effectiveSettings
            heroItems = HeroDiscoveryStatus.retainingRequestStatus(
                in: viewModel.cachedHeroItems(for: settings) ?? [], from: heroItems,
                sameRequestContext: heroStatusContext == appModel.plozziOSSeasonRequestContextID
            )
            heroCuratedConfiguration = HeroConfigurationKey(settings: settings)
            heroCuratedDisabledLibraryKeys = disabled
            heroCandidatePool = .empty
            refreshHeroSourceEligibility()
        }
        .onChange(of: appModel.plozziOSSeasonRequestContextID) { _, context in
            heroItems = HeroDiscoveryStatus.clearingRequestStatus(in: heroItems)
            featuredItems = HeroDiscoveryStatus.clearingRequestStatus(in: featuredItems)
            heroRequestStatuses = [:]
            heroRequestStatusSetAt = [:]
            heroStatusContext = context
        }
        .task(id: heroFreshnessRunKey) {
            guard heroFreshnessRunKey else { return }
            await heroFreshnessRefresh.runWhileVisible()
        }
        .navigationTitle(Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(isEditing ? .automatic : .hidden, for: .navigationBar)
        .toolbar(
            usesScrollingPageActions || usesVerticalToolbar ? .visible : .automatic,
            for: .navigationBar
        )
        .toolbar {
            if !isEditing && trailerController.isPlaying && usesVerticalToolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PlozziOSHeroAudioMuteToolbarButton(
                        isMuted: trailerController.isMuted,
                        onToggle: toggleTrailerMute
                    )
                }
                .plozziOSPageActions()
            }
            // Reinsert the pinned profile item when playback ends. UIKit can
            // otherwise drop it when restoring the vertical bar after rotation.
            if !isEditing && !usesScrollingPageActions && (!usesVerticalToolbar || playbackRequest == nil) {
                PlozziOSSettingsToolbarItem(leadingActions: {
                    if trailerController.isPlaying && !usesVerticalToolbar {
                        PlozziOSHeroAudioMuteToolbarButton(
                            isMuted: trailerController.isMuted, onToggle: toggleTrailerMute
                        )
                        .plozziOSPageAction()
                    }
                }, onEditHome: editHomeAction, action: onShowSettings)
            }
        }
        .onAppear {
            #if DEBUG
            appModel.screenshotDirector.firstDetailItem = {
                guard let content = viewModel.state.value else { return nil }
                func isFullPage(_ item: MediaItem) -> Bool {
                    item.kind == .movie || item.kind == .series
                }
                if let item = content.latest.first(where: isFullPage) { return item }
                if let item = content.watchlist.first(where: isFullPage) { return item }
                if let item = content.continueWatching.first(where: isFullPage) { return item }
                return nil
            }
            appModel.screenshotDirector.detailItemAt = { index in
                guard let content = viewModel.state.value else { return nil }
                func isFullPage(_ item: MediaItem) -> Bool {
                    item.kind == .movie || item.kind == .series
                }
                var seen = Set<String>()
                var items: [MediaItem] = []
                var rowItems: [MediaItem] = []
                for group in content.librarySections {
                    for section in group.sections {
                        rowItems.append(contentsOf: section.items)
                    }
                }
                let serverItems: [MediaItem] = content.serverRows.flatMap { row in row.items }
                let collectionItems: [MediaItem] = content.collectionRows.flatMap { row in row.items }
                let candidates: [MediaItem] = content.latest + content.watchlist
                    + content.continueWatching + rowItems + serverItems + collectionItems
                for candidate in candidates.sorted(by: { lhs, rhs in
                    (lhs.kind == .movie ? 0 : 1) < (rhs.kind == .movie ? 0 : 1)
                }) where isFullPage(candidate)
                    && seen.insert(candidate.stablePresentationID).inserted {
                    items.append(candidate)
                }
                guard items.indices.contains(index) else { return nil }
                return items[index]
            }
            #endif
        }
        .task(
            id: PlozziOSHomeLoadID(
                visibility: appModel.settings.homeVisibility.visibility.intent,
                viewModel: viewModel,
                isLoadingAllowed: appModel.allowsHomeContentLoading
            )
        ) {
            guard appModel.allowsHomeContentLoading else {
                viewModel.cancelPendingLoad()
                return
            }
            await viewModel.loadIfNeeded(
                for: appModel.settings.homeVisibility.visibility
            )
        }
        .refreshHomeAfterShareChanges(
            viewModel, isFrontmost: homeIsFrontmost && homePageIsVisible && appModel.allowsHomeContentLoading
                && playbackRequest == nil && pendingResumeRequest == nil,
            isTrailerPlaying: trailerController.isPlaying,
            onPollShares: { Task { await appModel.mediaShareRuntime.pollForChanges() } }
        )
        .environment(appModel.shareScanStatus)
        .refreshHomeAtContentBoundaries(
            viewModel, visibility: appModel.settings.homeVisibility.visibility,
            isVisible: scenePhase == .active && homeIsFrontmost && homePageIsVisible && appModel.allowsHomeContentLoading
                && playbackRequest == nil && pendingResumeRequest == nil
        )
        .contentRefreshSurface(
            id: ContentRefreshSurfaceID(kind: .home),
            isVisible: homeIsFrontmost && homePageIsVisible && appModel.allowsHomeContentLoading
                && playbackRequest == nil && pendingResumeRequest == nil
        ) { request in
            switch request.action {
            case .reloadHome:
                await viewModel.loadIfNeeded(
                    for: appModel.settings.homeVisibility.visibility,
                    trigger: request.reason.diagnosticTrigger,
                    forceRefresh: true
                )
            case .reloadSeriesContext, .refreshWatchStateOnly:
                break
            }
        }
        .task(id: featuredStatusKey) {
            guard featuredStatusKey.isActive else { return }
            await refreshFeaturedStatusLoop()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistDidChange
            )
        ) { _ in
            refreshHeroSourceEligibility()
            watchlistIntentRevision &+= 1
            viewModel.scheduleDurableWatchlistRefresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .watchlistIntentDidChange
            )
        ) { _ in
            refreshHeroSourceEligibility()
            watchlistIntentRevision &+= 1
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistCacheDidLoad
            )
        ) { _ in
            refreshHeroSourceEligibility()
            watchlistIntentRevision &+= 1
            viewModel.scheduleDurableWatchlistRefresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistLoadingProgressDidChange
            )
        ) { _ in
            if isHeroWatchlistMembershipReady {
                refreshHeroSourceEligibility()
                watchlistIntentRevision &+= 1
            }
            viewModel.refreshWatchlistLoadingProgress()
        }
        .onReceive(NotificationCenter.default.publisher(for: .identityIndexDidUpdate)) { _ in
            viewModel.scheduleReenrich {
                discoveryIdentityRevision = appModel.identityIndex.identityRevisionProvider()
            }
        }
        // Rail and hero playback both resolve a series to its next episode.
        .plozziOSRailPlay { play($0) }
        .resumePrompt(
            request: $pendingResumeRequest, mediaItem: { $0.item }, anchorID: pendingResumeAnchorID
        ) { request, position in
            var request = request
            request.startPosition = position
            pendingResumeRequest = nil
            playbackRequest = request
        }
        .onChange(of: appModel.profiles.activeProfileID) { _, _ in pendingResumeRequest = nil }
        .onChange(of: appModel.isActiveProfileAuthorized) { _, authorized in
            if !authorized { pendingResumeRequest = nil }
        }
        .onDisappear { pendingResumeRequest = nil }
        .externalMediaOpeningFailures(externalOpening)
        .plozziOSPlayerCover(
            item: $playbackRequest, orientation: appModel.settings.playback.settings.orientation,
            versionSelectionMode: appModel.settings.playback.settings.versionSelectionMode
        ) { request, orientation in
            if let provider = appModel.provider(for: request.item) {
                PlozziOSPlayerView(request: request, provider: provider, orientation: orientation)
            } else {
                ContentUnavailableView(
                    "Server unavailable",
                    systemImage: "server.rack"
                )
                .onAppear { trailerController.suspendForPlayback(owner: request.id) }
                .onDisappear { trailerController.resumeAfterPlayback(owner: request.id) }
            }
        }
        .modifier(PlozziOSScreenshotPlaybackRegistration(
            director: appModel.screenshotDirector,
            play: { item, seconds in playForScreenshot(item, seconds: seconds) },
            dismiss: { playbackRequest = nil }
        ))
        .plozzSheet(item: $heroSeasonRequestItem) { item in
            PlozziOSSeasonRequestSheet(
                series: item,
                availability: heroSeasonRequestStates[heroSeasonRequestKey(for: item)]?.availability,
                isRequesting: isRequestingHero,
                isRefreshing: heroSeasonRefreshingKeys.contains(heroSeasonRequestKey(for: item)),
                refreshFailed: heroSeasonLookupFailures.contains(heroSeasonRequestKey(for: item)),
                actingName: appModel.activeSeerrRequestActingName,
                onRefresh: { Task { await refreshHeroSeasonAvailability(for: item) } },
                onRequest: { beginHeroSeasonRequest(item, $0) }
            )
            .modifier(heroRequestPresentation(inSheet: true))
            .task { await refreshHeroSeasonAvailability(for: item) }
        }
        .modifier(heroRequestPresentation(inSheet: false))
        .onChange(of: appModel.plozziOSSeasonRequestContextID) { _, _ in
            ensureHeroSeasonRequestContext()
        }
    }

    private func heroRequestPresentation(inSheet: Bool) -> PlozziOSRequestPresentation {
        PlozziOSRequestPresentation(
            isEnabled: (heroSeasonRequestItem != nil) == inSheet,
            error: $heroRequestError,
            confirmationItem: $heroRequestConfirmItem,
            confirmationSeasons: $heroRequestConfirmSeasons,
            confirmationContext: $heroRequestConfirmContext,
            onConfirm: { item, seasons, context in
                Task { await requestFromHero(item, seasons: seasons, context: context) }
            },
            errorTitle: Text("Request Failed")
        )
    }

    private func toggleTrailerMute() {
        // Session-only override — never rewrites the saved mute default.
        trailerController.toggleMuted()
    }

    private var isPreparingHome: Bool {
        switch viewModel.state {
        case .idle, .loading: true
        default: false
        }
    }

    static func homeRows(
        for content: HomeViewModel.Content, appModel: PlozziOSAppModel, viewModel: HomeViewModel
    ) -> [HomeRow] {
        let visibility = appModel.settings.homeVisibility
        let loadingRows: Set<HomeRowKind> = switch viewModel.state {
        case .idle, .loading: Set(HomeRowKind.allCases)
        default: viewModel.loadingRows
        }
        return HomeRow.rows(
            for: content, libraryOrder: appModel.settings.navigation.libraryOrderingKeys,
            isLibraryVisible: visibility.isVisibleOnHome, isLibraryTileVisible: visibility.isVisibleOnHome,
            isGlobalRowEnabled: visibility.isGlobalRowEnabled,
            includesEmptyWatchlist: viewModel.watchlistLoadingPlaceholderCount > 0,
            loadingRows: loadingRows, failures: viewModel.rowFailures, skeletonLayout: viewModel.skeletonLayout
        )
    }

    private func homeContent(
        _ content: HomeViewModel.Content, fallbacks: HomePresentationRow.Fallbacks,
        usesScrollingPageActions: Bool, editSession: PlozziOSHomeEditSession?
    ) -> some View {
        let visibility = appModel.settings.homeVisibility
        let settings = appModel.settings.hero.effectiveSettings
        let loadingRows = isPreparingHome ? Set(HomeRowKind.allCases) : viewModel.loadingRows
        let heroContent = HomeHeroLaunchPolicy.content(
            content, awaitingLiveContinueWatching: !viewModel.hasLiveContinueWatching,
            loadingRows: loadingRows
        )
        let randomLibraries = HeroRandomLibrarySelection.resolve(
            heroContent.libraries, settings: settings,
            isVisible: visibility.isVisibleOnHome
        )
        let sourceEligibility = heroSourceEligibility(
            content: heroContent, randomLibraries: randomLibraries,
            candidates: heroItems, supportingCandidates: heroCandidatePool
        )
        // Source eligibility is provisional while watchlists and libraries load.
        // Filtering early can repeatedly remove and reinsert the selected slide.
        let visibleEligibility: HeroSourceEligibility = viewModel.hasCompletedLiveLoad
            ? sourceEligibility
            : .unrestricted
        let curatedHeroItems = HeroCurator().reconcile(
            heroItems, settings: settings, watchMutations: [],
            // Cached watch state can hide every slide before the server confirms progress.
            preservesLineup: !viewModel.hasCompletedLiveLoad,
            sourceEligibility: visibleEligibility
        )
        // If no cached slide survives the filters, use titles already visible in cached rows.
        let displayHeroItems = curatedHeroItems.isEmpty && viewModel.isShowingCachedSnapshot
            ? (Self.cachedRowHeroSeed(for: settings, content: content) ?? [])
            : curatedHeroItems
        let heroLoadKey = HeroCurationLoadKey(
            content: heroContent,
            settings: settings,
            visibility: visibility.visibility,
            freshnessRevision: heroFreshnessRefresh.revision,
            identityIndexRevision: discoveryIdentityRevision,
            watchlistMembershipRevision: watchlistIntentRevision,
            scopeID: ObjectIdentifier(viewModel),
            seerRevision: appModel.seerService.connectionRevision,
            isPreparingHome: isPreparingHome,
            isShowingTrackerPreview: viewModel.isShowingTrackerPreview,
            loadingRows: loadingRows,
            pendingHeroFeeds: viewModel.pendingHeroFeeds
        )
        let heroConfigurationMatches = heroCuratedConfiguration == HeroConfigurationKey(settings: settings)
            && heroCuratedDisabledLibraryKeys == visibility.visibility.disabledKeys
        let openingIsCurrent = heroOpeningKey.map { heroLoadKey.canRetainOpening(from: $0) } ?? true
        let heroSlotState = HomeHeroSlotState.resolve(
            settings: settings,
            hasItems: heroConfigurationMatches && openingIsCurrent && !displayHeroItems.isEmpty,
            recomputeComplete: !heroLoadKey.isAwaitingSources && heroCompletedLoadKey == heroLoadKey
        )
        if FanoutDiagnostics.isEnabled, heroSlotState == .placeholder, !heroItems.isEmpty {
            FanoutDiagnostics.emit(
                "HOMESLOT placeholder heroItems=\(heroItems.count) "
                + "display=\(displayHeroItems.count) "
                + "configMatches=\(heroConfigurationMatches) "
                + "complete=\(heroCompletedLoadKey == heroLoadKey) "
                + "eligibilityAllows=\(heroEligibility.filtering(heroItems).count)"
            )
        }
        let rows = Self.homeRows(for: content, appModel: appModel, viewModel: viewModel)
        let heroStyle: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        let trailerPauseThreshold = PlozziOSHeroMetrics.height(
            style: heroStyle,
            surfaceRole: .home,
            dynamicTypeSize: dynamicTypeSize,
            containerHeight: heroContainerHeight,
            isRunningOnMac: isRunningOnMac,
            usesVerticalToolbar: usesVerticalToolbar
        ) / 2
        let awaitingLayout = viewModel.isAwaitingServerLayout
        let presentationRows = awaitingLayout ? [] : viewModel.presentationRows(
            rows: rows, content: content, visibility: visibility.visibility, liveTV: liveTV,
            presentation: appModel.settings.libraryPresentation.settings,
            loadingLibraries: loadingRows.contains(.libraries) && content.libraries.isEmpty
                ? appModel.visibleNavigationLibraries : [], fallbacks: fallbacks
        )
        let selectedHero = displayHeroItems.first { heroPinnedItemIDs.contains($0.id) } ?? displayHeroItems.first
        let heroMotion = reduceMotion || heroSlotState != .content ? nil : homeRowMotion
        let scroll = PlozziOSHomeScrollView(
            heroActive: heroSlotState != .hidden, showsPageActions: usesScrollingPageActions
        ) {
            // Hide disabled sources immediately, before the next curation finishes.
            switch heroSlotState {
            case .hidden:
                EmptyView()
            case .placeholder:
                PlozziOSHomeHeroSkeleton(style: heroStyle, logoSize: appModel.settings.hero.settings.logoSize)
            case .content:
                PlozziOSHomeHeroCarousel(
                    selectedItemID: selectedHero?.id,
                    items: displayHeroItems,
                    autoAdvance: appModel.settings.hero.effectiveSettings.autoAdvance && pendingResumeRequest == nil,
                    autoAdvanceSeconds:
                        appModel.settings.hero.effectiveSettings.autoAdvanceSeconds,
                    onPlay: { play($0, resumeAnchorID: $0.id) },
                    isRequesting: isRequestingHero,
                    requestReadiness: heroRequestReadiness,
                    requestStatus: { heroRequestStatuses[$0.id] },
                    onRequest: beginHeroRequest,
                    onOpenSeasonRequests: { item in
                        ensureHeroSeasonRequestContext()
                        heroSeasonRequestItem = item
                    },
                    seasonRequestState: {
                        heroSeasonRequestContext
                            == appModel.plozziOSSeasonRequestContextID
                            ? heroSeasonRequestStates[
                                heroSeasonRequestKey(for: $0)
                            ]
                            : nil
                    },
                    seasonRefreshFailed: {
                        heroSeasonRequestContext == appModel.plozziOSSeasonRequestContextID
                            && heroSeasonLookupFailures.contains(heroSeasonRequestKey(for: $0))
                    },
                    onRefreshSeasonRequests: {
                        await refreshHeroSeasonAvailability(for: $0)
                    },
                    onPinnedItemsChanged: { pinned in
                        heroPinnedItemIDs = pinned
                        heroRetainedItemIDs.formUnion(pinned)
                    },
                    onItemExposed: { viewModel.recordHeroExposure($0) },
                    exposureScopeID: ObjectIdentifier(viewModel),
                    identityIndexRevision: discoveryIdentityRevision,
                    // SwiftUI's onAppear runs while an interactive pop can still
                    // be cancelled. Don't let Home take the detail trailer then.
                    isFrontmost: homeIsFrontmost && homePageIsVisible
                        && playbackRequest == nil && heroRequestConfirmItem == nil
                        && heroRequestError == nil && heroSeasonRequestItem == nil,
                    pullModel: heroPullModel
                )
                .environment(\.plozzArtworkArea, .home)
                .background { Color.clear.modifier(HomeHeroMatch(part: .artwork)) }
                .environment(\.homeHeroMotion, heroMotion)
                .task(id: artworkPolicy.settings.usesPlainTextTitles ? nil : displayHeroItems.map(\.id).joined(separator: "|")) {
                    guard !artworkPolicy.settings.usesPlainTextTitles else { return }
                    await warmHeroLogos(for: displayHeroItems)
                }
            }
        } rows: {
            if awaitingLayout {
                // With no saved server order, don't label provisional rows the server may omit.
                PlozziOSHomeRailLayout(alignsHomeRails: true) { _ in
                    PlozziOSHomeRowView(
                        row: HomeRow(kind: .continueWatching), appModel: appModel, viewModel: viewModel,
                        watchlistIntentRevision: watchlistIntentRevision, watchlistLoadingPlaceholderCount: 0, onBrowse: nil
                    )
                }
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
            if viewModel.rowFailures[.libraries] == .serverUnreachable {
                plexLibraryRecovery
                    .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass))
            }

            ForEach(presentationRows) { presentation in
                PlozziOSHomeRowSlot(
                    presentation: presentation, captions: appModel.settings.cardStyle.captions,
                    continueWatchingLayout: visibility.continueWatchingLayout,
                    continueWatchingUsesSeriesArtwork: visibility.continueWatchingUsesSeriesArtwork
                ) {
                    switch presentation.source {
                    case let .home(row):
                        if row.layoutOverride == .featured, row.kind == .libraries, row.failure == nil {
                            FeaturedMediaRowPresentation(title: row.displayName, isLoading: row.loadingPlaceholderCount > 0) { size in
                                ForEach(row.libraries) { library in
                                    if appModel.accountsProviders.provider(forAccountID: library.accountID) != nil {
                                        NavigationLink(value: PlozziOSLibraryRoute(library: library.library, accountID: library.accountID)) {
                                            HomeFeaturedLibraryArtwork(
                                                library: library, source: viewModel.libraryArtworkSource(for: library), size: size
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        } else if row.layoutOverride == .featured, row.failure == nil {
                            PlozziOSFeaturedCollectionRail(
                                title: row.displayName, items: row.items, isLoading: row.items.isEmpty && row.loadingPlaceholderCount > 0,
                                pendingRemovalIDs: row.pendingRemovalIDs(handler: appModel.mediaItemActionHandler, revision: watchlistIntentRevision),
                                appModel: appModel, scope: ObjectIdentifier(viewModel),
                                coordinator: featuredTrailers, controller: trailerController,
                                isActive: homeIsFrontmost && homePageIsVisible && !homeIsScrolling, onBrowse: browseAction(for: presentation)
                            )
                        } else {
                            PlozziOSHomeRowView(
                                row: row, appModel: appModel, viewModel: viewModel,
                                watchlistIntentRevision: watchlistIntentRevision,
                                watchlistLoadingPlaceholderCount: viewModel.watchlistLoadingPlaceholderCount,
                                onBrowse: browseAction(for: presentation)
                            )
                        }
                    case let .liveTV(channels):
                        if presentation.appearance.style == .featured {
                            HomeFeaturedLiveTVRow(title: presentation.choice.displayName, channels: channels)
                        } else {
                            PlozziOSHomeMediaRail(
                                title: presentation.choice.displayName, items: [],
                                style: presentation.appearance.style == .poster ? .poster : .landscape,
                                appModel: appModel, liveChannels: channels,
                                onNavigationInteraction: viewModel.noteHomeNavigationInteraction
                            )
                        }
                    case let .releases(releases):
                        let row = UpcomingHomeRow(title: presentation.choice.displayName, releases: releases, model: viewModel.upcoming,
                                                  layout: presentation.appearance.style, spoilers: appModel.settings.spoilers.settings) {
                            showingUpcoming = true
                        }
                        if presentation.appearance.style == nil || presentation.appearance.style == .featured {
                            row.modifier(PlozziOSHomeReleasePosition(releases: releases, leadingID: $releasePositions[presentation.id]))
                        } else {
                            row
                        }
                    case let .library(row):
                        PlozziOSHomeLibraryPresentationRow(
                            choice: presentation.choice, row: row,
                            appModel: appModel, viewModel: viewModel,
                            coordinator: featuredTrailers, controller: trailerController,
                            isActive: row.collectionCardStyle == .featured
                                && homeIsFrontmost && homePageIsVisible && !homeIsScrolling,
                            rowBrowser: $rowBrowser, showingHomeCustomization: $showingHomeCustomization
                        )
                        .equatable()
                    }
                }
                .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
                .matchedGeometryEffect(id: presentation.id, in: homeRowMotion, properties: .position, anchor: .topLeading)
                .modifier(PlozziOSHomeRowAnchor(id: presentation.id, viewport: homeViewport))
                .mediaItemActionContext(.init(isWatchHistoryRow: presentation.isWatchHistoryRow))
                .environment(\.homeRowEditAction, {
                    viewModel.noteHomeNavigationInteraction()
                    editingHomeRow = PlozziOSHomeRowSettingsRoute(
                        rowID: presentation.id, profile: ObjectIdentifier(visibility),
                        choice: PlozziOSHomeRowSettingsDestination.choice(
                            for: presentation.id, content: content, visibility: visibility.visibility
                        ),
                        libraries: content.libraries
                    )
                })
            }
        } pageActions: {
            PlozziOSHomePageActions(
                showsAudio: trailerController.isPlaying && trailerController.activeSurfaceRole == .home,
                isMuted: trailerController.isMuted,
                onToggleMute: toggleTrailerMute, onEditHome: editHomeAction, onShowSettings: onShowSettings
            )
            .modifier(HomePageActionVisibility(session: $homeEditSession))
        }
        let feed = scroll
            .id(ObjectIdentifier(viewModel))
            .modifier(PlozziOSHomeRestorePosition(viewport: homeViewport, rows: presentationRows.map(\.id)))
            .modifier(HomeEntranceReadiness(
                profileID: entranceProfileID,
                ready: heroSlotState == .content || presentationRows.first?.showsHomeMedia == true
            ))
            .scrollClipDisabled()
            .onScrollPhaseChange { _, phase in
                homeIsScrolling = phase != .idle
                if phase == .interacting { homeViewport.pendingRow = nil }
            }
            .homeResponsivenessDiagnostics(
                isEnabled: AppReleaseChannel.current.isBeta && appModel.crashReporting.isEnabled
                    && !appModel.isOfflineMode && homeIsFrontmost && homeHasAppeared && playbackRequest == nil,
                scope: ObjectIdentifier(viewModel),
                isScrolling: homeIsScrolling, isLoading: viewModel.isRefreshing
            )
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > trailerPauseThreshold
            } action: { _, isPastHalfHero in
                trailerController.setPaused(isPastHalfHero, surfaceRole: .home)
                heroPullModel.isVisible = !isPastHalfHero
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { oldOffset, newOffset in
                homeViewport.isAtTop = newOffset <= PlozziOSPageHeaderLayout.actionDiameter
                heroPullModel.update(max(0, -newOffset))
                if oldOffset != newOffset {
                    viewModel.noteHomeNavigationInteraction()
                }
            }
            .task(id: viewModel.needsLaunchPreparation ? nil : heroLoadKey) {
                guard !Task.isCancelled, !viewModel.needsLaunchPreparation else { return }
                if !openingIsCurrent {
                    heroOpeningKey = nil
                    heroItems = []
                }
                seedLaunchHeroIfNeeded()
                guard !heroLoadKey.isAwaitingSources || (heroItems.isEmpty && heroLoadKey.openingSource != nil) else { return }
                await loadHero(from: heroContent, key: heroLoadKey)
                guard !Task.isCancelled, !heroLoadKey.isAwaitingSources else { return }
                heroCompletedLoadKey = heroLoadKey
            }
        return ZStack(alignment: .top) {
            if let editSession {
                PlozziOSHomeEditor(
                    session: editSession, appModel: appModel, viewModel: viewModel, content: content,
                    presentations: presentationRows, heroItem: heroSlotState == .content ? selectedHero : nil,
                    rowMotion: homeRowMotion
                ) { row in
                    homeViewport.restore(row)
                    homeEditSession = nil
                }
                .id(ObjectIdentifier(visibility))
                .environment(\.homeHeroMotion, heroMotion)
                .zIndex(1)
                .transition(HomeEditorTransition(reduceMotion: reduceMotion))
            } else {
                feed
                    .transition(.asymmetric(
                        // The opaque editor cards keep matched artwork visible
                        // while the newly exposed trailing edge comes into view.
                        insertion: .opacity.animation(reduceMotion ? nil : HomeEditorTransition.reveal),
                        removal: .opacity.animation(reduceMotion ? nil : .easeIn(duration: 0.4))
                    ))
            }
        }
        // Let the native toolbar swap controls without morphing the profile glass into Done.
        .animation(homeEditAnimation, value: editSession != nil)
    }

    private static let featuredRefreshFast: Duration = .seconds(4)
    private static let featuredRefreshSlow: Duration = .seconds(20)

    private func heroRequestReadiness(for item: MediaItem) -> PlozziOSHeroRequest.Readiness {
        if appModel.isOfflineMode || viewModel.rowFailures[.libraries] != nil { return .unavailable }
        if item.kind == .series,
           heroSeasonRequestContext == appModel.plozziOSSeasonRequestContextID,
           heroSeasonRequestStates[heroSeasonRequestKey(for: item)]?.availability != nil {
            return .ready
        }
        if item.kind == .movie, featuredStatusKey.isActive, completedStatusKey == featuredStatusKey {
            return confirmedStatusIDs.contains(item.id) ? .ready : .unavailable
        }
        guard viewModel.hasCompletedLiveLoad, heroCompletedLoadKey != nil else { return .checking }
        guard heroHasCompletedLiveCuration else { return .unavailable }
        guard item.kind == .movie, featuredStatusKey.isActive,
              heroItems.contains(where: { $0.id == item.id && $0.availability != nil }) else { return .ready }
        guard completedStatusKey == featuredStatusKey else { return .checking }
        return confirmedStatusIDs.contains(item.id) ? .ready : .unavailable
    }

    private var featuredStatusKey: HeroStatusRefreshKey {
        HeroStatusRefreshKey(
            requestableItems: heroItems.filter {
                $0.availability != nil && appModel.seerService.hasRequestIdentity(for: $0)
            },
            settings: appModel.settings.hero.effectiveSettings,
            isConfigured: appModel.seerService.hasRequestDestination,
            contextID: appModel.plozziOSSeasonRequestContextID,
            scopeID: ObjectIdentifier(viewModel)
        )
    }

    /// Refresh status in place so download progress never resets carousel paging.
    private func refreshFeaturedStatusLoop() async {
        while !Task.isCancelled {
            await refreshFeaturedStatusOnce()
            if Task.isCancelled { return }
            try? await Task.sleep(for: nextFeaturedRefreshDelay())
        }
    }

    /// Poll quickly until a request starts downloading, then back off for progress updates.
    private func nextFeaturedRefreshDelay() -> Duration {
        if !heroRequestStatuses.isEmpty { return Self.featuredRefreshFast }
        let transitional = heroItems.contains { item in
            guard let availability = item.availability else { return false }
            switch availability {
            case .pending:
                return true
            case .processing:
                return item.downloadProgress == nil
            case .available, .partiallyAvailable, .unknown, .deleted:
                return false
            }
        }
        return transitional ? Self.featuredRefreshFast : Self.featuredRefreshSlow
    }

    /// Check each title directly because it can leave Trending before the download finishes.
    private func refreshFeaturedStatusOnce() async {
        let key = featuredStatusKey
        guard key.isActive, !Task.isCancelled else { return }
        let updates = await appModel.seerService.availabilityUpdates(for: heroItems)
        guard !Task.isCancelled, key == featuredStatusKey else { return }
        completedStatusKey = key
        confirmedStatusIDs = Set(updates.map(\.id))
        guard !updates.isEmpty else { return }
        let statusByID = Dictionary(
            updates.map { ($0.id, $0) },
            uniquingKeysWith: { _, last in last }
        )
        foldFeaturedStatus(statusByID, into: &heroItems)
        foldFeaturedStatus(statusByID, into: &featuredItems)
        heroStatusContext = appModel.plozziOSSeasonRequestContextID
    }

    private func foldFeaturedStatus(
        _ statusByID: [String: MediaItem],
        into items: inout [MediaItem]
    ) {
        for index in items.indices {
            let id = items[index].id
            guard let status = statusByID[id] else { continue }
            // Seerr can return an untracked status briefly after accepting a request.
            // Bound the grace period so a failed request cannot stay marked as requested.
            if heroRequestStatuses[id] != nil, !Self.isTracked(status.availability) {
                let setAt = heroRequestStatusSetAt[id] ?? .distantPast
                if Date().timeIntervalSince(setAt) < Self.heroRequestOverrideGrace {
                    continue
                }
            }
            guard items[index].availability != status.availability
                || items[index].downloadProgress != status.downloadProgress
                || items[index].hasRequestDownloadActivity != status.hasRequestDownloadActivity else {
                // An unchanged response can still confirm the optimistic state.
                heroRequestStatuses[id] = nil
                heroRequestStatusSetAt[id] = nil
                continue
            }
            items[index].availability = status.availability
            items[index].downloadProgress = status.downloadProgress
            items[index].hasRequestDownloadActivity = status.hasRequestDownloadActivity
            heroRequestStatuses[id] = nil
            heroRequestStatusSetAt[id] = nil
        }
    }

    private static let heroRequestOverrideGrace: TimeInterval = 25

    private static func isTracked(_ status: MediaAvailabilityStatus?) -> Bool {
        switch status {
        case .pending, .processing, .available, .partiallyAvailable:
            return true
        case .unknown, .deleted, nil:
            return false
        }
    }

    /// Warm sequentially so upcoming slides do not compete with the first slide.
    private func warmHeroLogos(for items: [MediaItem]) async {
        for item in items {
            guard !Task.isCancelled else { return }
            let references = item.artworkReferences(for: .logo)
            guard !references.isEmpty else { continue }
            // Resolving a TMDB fallback per slide would occupy the artwork limiter
            // and delay backdrop and Continue Watching prefetches.
            await HeroLogoPreloader.warm(references: references)
        }
    }

    private func play(_ item: MediaItem, resumeAnchorID: String? = nil) {
        guard item.kind.needsPlaybackTargetResolution else {
            presentPlay(PlozziOSPlaybackRequest(
                item: item,
                startPosition: item.resumePosition ?? 0,
                versionPreferences: appModel.versionPreferences
            ), resumeAnchorID: resumeAnchorID)
            return
        }
        guard let provider = appModel.provider(for: item) else { return }
        let profileID = appModel.profiles.activeProfileID
        Task { @MainActor in
            guard let episode = await HeroPlayTargetResolver.playbackTarget(
                for: item,
                provider: provider
            ), !Task.isCancelled, appModel.profiles.activeProfileID == profileID,
               appModel.isActiveProfileAuthorized else { return }
            presentPlay(PlozziOSPlaybackRequest(
                item: episode,
                startPosition: episode.resumePosition ?? 0,
                versionPreferences: appModel.versionPreferences
            ), resumeAnchorID: resumeAnchorID)
        }
    }

    private func presentPlay(_ request: PlozziOSPlaybackRequest, resumeAnchorID: String? = nil) {
        if request.item.opensExternalSource {
            guard let provider = appModel.provider(for: request.item) else {
                externalOpening.failed = true
                return
            }
            let profileID = appModel.profiles.activeProfileID
            Task {
                await externalOpening.open(request.item, provider: provider) {
                    appModel.profiles.activeProfileID == profileID && appModel.isActiveProfileAuthorized
                        && appModel.provider(for: request.item)?.session == provider.session
                }
            }
            return
        }
        if request.item.effectiveDiscPlayback(default: appModel.settings.playback.settings.discPlayback) != .openMenu,
           appModel.settings.playback.settings.shouldAskBeforeResuming(at: request.startPosition) {
            pendingResumeAnchorID = resumeAnchorID
            pendingResumeRequest = request
        } else {
            playbackRequest = request
        }
    }

    /// Captures need the requested playhead, not a resume prompt or a black opening frame.
    private func playForScreenshot(_ item: MediaItem, seconds: Double) {
        guard item.kind.needsPlaybackTargetResolution else {
            playbackRequest = PlozziOSPlaybackRequest(
                item: item,
                startPosition: seconds,
                versionPreferences: appModel.versionPreferences
            )
            return
        }
        guard let provider = appModel.provider(for: item) else { return }
        Task { @MainActor in
            guard let episode = await HeroPlayTargetResolver.playbackTarget(
                for: item,
                provider: provider
            ) else { return }
            playbackRequest = PlozziOSPlaybackRequest(
                item: episode,
                startPosition: seconds,
                versionPreferences: appModel.versionPreferences
            )
        }
    }

    /// Only explicit admin requests require confirmation. Stale user mappings must relink.
    private func beginHeroRequest(_ item: MediaItem) {
        let context = appModel.plozziOSSeasonRequestContextID
        if appModel.seerService.needsAdminConfirmation,
           appModel.profiles.profiles.count > 1 {
            heroRequestConfirmSeasons = nil
            heroRequestConfirmItem = item
            heroRequestConfirmContext = context
        } else {
            Task { await requestFromHero(item, context: context) }
        }
    }

    private func beginHeroSeasonRequest(_ item: MediaItem, _ seasons: [Int]) {
        ensureHeroSeasonRequestContext()
        let context = appModel.plozziOSSeasonRequestContextID
        let itemKey = heroSeasonRequestKey(for: item)
        let eligible = Set(
            heroSeasonRequestStates[itemKey]?.availability?
                .requestableSeasonNumbers ?? []
        )
        let selected = Set(seasons).intersection(eligible).sorted()
        guard !selected.isEmpty else {
            Task { await refreshHeroSeasonAvailability(for: item) }
            return
        }
        if appModel.seerService.needsAdminConfirmation,
           appModel.profiles.profiles.count > 1 {
            heroRequestConfirmSeasons = selected
            heroRequestConfirmItem = item
            heroRequestConfirmContext = context
        } else {
            Task { await requestFromHero(item, seasons: selected, context: context) }
        }
    }

    private func requestFromHero(
        _ item: MediaItem,
        seasons: [Int]? = nil,
        context: String
    ) async {
        guard context == appModel.plozziOSSeasonRequestContextID else {
            heroRequestError = "The request server or profile changed. Review the request and try again."
            return
        }
        guard appModel.seerService.hasRequestDestination else {
            heroRequestError = "Connect Overseerr or Jellyseerr in Settings first."
            return
        }
        isRequestingHero = true
        heroRequestError = nil
        defer { isRequestingHero = false }
        ensureHeroSeasonRequestContext()
        let requestContext = heroSeasonRequestContext
        let requestProfileID = appModel.profiles.activeProfileID
        let requestGeneration = appModel.seerService.requestAuthorizationGeneration
        let outcome = await appModel.seerService.request(
            item,
            seasons: seasons,
            identity: appModel.activeSeerrRequestIdentity
        )
        guard requestProfileID == appModel.profiles.activeProfileID,
              requestGeneration == appModel.seerService.requestAuthorizationGeneration else { return }
        if case let .successElsewhere(message) = outcome {
            appModel.transientStatusPresenter.present(icon: "checkmark", text: message)
            return
        }
        guard context == appModel.plozziOSSeasonRequestContextID else { return }
        switch outcome {
        case .successElsewhere: break
        case let .success(status):
            if let seasons {
                guard heroSeasonRequestContext == requestContext else { return }
                let itemKey = heroSeasonRequestKey(for: item)
                heroSeasonRequestStates[
                    itemKey,
                    default: SeasonRequestState()
                ].accept(seasons)
                await refreshHeroSeasonAvailability(for: item)
            } else {
                heroRequestStatuses[item.id] = status
                heroRequestStatusSetAt[item.id] = Date()
                await refreshFeaturedStatusOnce()
            }
        case .failure(.alreadyRequested):
            if let seasons {
                guard heroSeasonRequestContext == requestContext else { return }
                let refreshed = await refreshHeroSeasonAvailability(for: item)
                let itemKey = heroSeasonRequestKey(for: item)
                let stillRequestable = Set(
                    heroSeasonRequestStates[itemKey]?.availability?
                        .requestableSeasonNumbers ?? []
                ).isDisjoint(with: seasons) == false
                if !refreshed || stillRequestable {
                    heroRequestError =
                        "This season is already requested. Refresh status to see the latest state."
                }
            } else {
                // Seerr already has a pending or approved request. Reflect it until the next lookup.
                heroRequestStatuses[item.id] = .pending
                heroRequestStatusSetAt[item.id] = Date()
                await refreshFeaturedStatusOnce()
            }
        case .failure(.cancelled):
            break
        case let .failure(reason):
            heroRequestError = reason.userMessage
        }
    }

    private func ensureHeroSeasonRequestContext() {
        let context = appModel.plozziOSSeasonRequestContextID
        guard heroSeasonRequestContext != context else { return }
        heroSeasonRequestContext = context
        heroSeasonRequestStates = [:]
        heroSeasonLookupFailures = []
        heroSeasonLookupIDs = [:]
        heroSeasonRefreshingKeys = []
        heroSeasonRequestItem = nil
        heroRequestConfirmItem = nil
        heroRequestConfirmSeasons = nil
        heroRequestConfirmContext = nil
    }

    @discardableResult
    private func refreshHeroSeasonAvailability(
        for item: MediaItem
    ) async -> Bool {
        ensureHeroSeasonRequestContext()
        let context = heroSeasonRequestContext
        let itemKey = heroSeasonRequestKey(for: item)
        let lookupID = UUID()
        heroSeasonLookupIDs[itemKey] = lookupID
        guard item.kind == .series,
              appModel.seerService.hasRequestDestination else {
            return false
        }
        heroSeasonRefreshingKeys.insert(itemKey)
        defer {
            if heroSeasonLookupIDs[itemKey] == lookupID {
                heroSeasonRefreshingKeys.remove(itemKey)
            }
        }
        let availability = await appModel.seerService
            .requestAvailability(for: item)
        guard !Task.isCancelled,
              heroSeasonRequestContext == context,
              appModel.plozziOSSeasonRequestContextID == context,
              heroSeasonLookupIDs[itemKey] == lookupID,
              (heroSeasonRequestItem.map { heroSeasonRequestKey(for: $0) == itemKey } == true
                || heroItems.contains(where: {
                  heroSeasonRequestKey(for: $0) == itemKey
              })) else {
            return false
        }
        guard let availability else {
            heroSeasonLookupFailures.insert(itemKey)
            return false
        }
        heroSeasonRequestStates[
            itemKey,
            default: SeasonRequestState()
        ].apply(availability)
        heroSeasonLookupFailures.remove(itemKey)
        return true
    }

    private func heroSeasonRequestKey(for item: MediaItem) -> String {
        SeasonRequestState.itemKey(for: item)
    }

    private var isHeroWatchlistMembershipReady: Bool {
        let handler = appModel.mediaItemActionHandler
        return handler.isDurableWatchlistPresentationReady()
            && handler.durableWatchlistLoadingTargetCount() == nil
    }

    /// A new viewer must not inherit the previous viewer’s hero or request state.
    private func resetHeroScope() {
        heroStatusContext = nil
        completedStatusKey = nil
        confirmedStatusIDs = []
        heroRequestStatuses = [:]
        heroRequestStatusSetAt = [:]
        heroEligibility = .unrestricted
        heroSupportingIndex.reset()
        heroCandidatePool = .empty
        heroPinnedItemIDs = []
        heroRetainedItemIDs = []
        heroRetainedMisses = [:]
        heroCompletedLoadKey = nil
        heroOpeningKey = nil
        heroHasCompletedLiveCuration = false
        featuredItems = []
        featuredConfiguration = nil
        featuredDisabledLibraryKeys = []
        let settings = appModel.settings.hero.effectiveSettings
        heroItems = HeroDiscoveryStatus.clearingRequestStatus(
            in: viewModel.cachedHeroItems(for: settings) ?? []
        )
        heroCuratedConfiguration = HeroConfigurationKey(settings: settings)
        heroCuratedDisabledLibraryKeys = appModel.settings.homeVisibility.visibility.disabledKeys
        discoveryIdentityRevision = appModel.identityIndex.identityRevisionProvider()
    }

    /// The durable hero snapshot omits Continue Watching, but cached Home rows can supply it.
    static func cachedRowHeroSeed(
        for settings: HeroSettings, content: HomeViewModel.Content?
    ) -> [MediaItem]? {
        guard let content else { return nil }
        var items: [MediaItem] = []
        if settings.isEnabled(.continueWatching) { items += content.continueWatching }
        if settings.isEnabled(.recentlyAdded) { items += content.latest }
        guard !items.isEmpty else { return nil }
        return Array(items.prefix(settings.maxItems))
    }

    /// A cold profile's durable lineup may only become available after init.
    private func seedLaunchHeroIfNeeded() {
        guard heroItems.isEmpty, !heroHasCompletedLiveCuration else { return }
        let settings = appModel.settings.hero.effectiveSettings
        guard settings.isActive,
              let seed = viewModel.cachedHeroItems(for: settings)
                ?? Self.cachedRowHeroSeed(for: settings, content: viewModel.isShowingCachedSnapshot ? viewModel.state.value : nil)
        else { return }
        heroItems = HeroDiscoveryStatus.clearingRequestStatus(in: seed)
        heroCuratedConfiguration = HeroConfigurationKey(settings: settings)
        heroCuratedDisabledLibraryKeys = appModel.settings.homeVisibility.visibility.disabledKeys
    }

    private func refreshHeroSourceEligibility() {
        guard let snapshot = viewModel.state.value else { return }
        let content = HomeHeroLaunchPolicy.content(
            snapshot, awaitingLiveContinueWatching: !viewModel.hasLiveContinueWatching,
            loadingRows: viewModel.loadingRows
        )
        let randomLibraries = HeroRandomLibrarySelection.resolve(
            content.libraries, settings: appModel.settings.hero.effectiveSettings,
            isVisible: appModel.settings.homeVisibility.isVisibleOnHome
        )
        heroEligibility = heroSourceEligibility(
            content: content, randomLibraries: randomLibraries,
            candidates: heroItems + Array(content.watchlist.prefix(HeroFreshnessCandidatePool.maximumItemsPerSource)),
            supportingCandidates: heroCandidatePool
        )
    }

    private func heroSourceEligibility(
        content: HomeViewModel.Content,
        randomLibraries: [HeroRandomLibrary],
        candidates: [MediaItem],
        supportingCandidates: HeroFreshnessCandidatePool
    ) -> HeroSourceEligibility {
        let handler = appModel.mediaItemActionHandler
        let ready = isHeroWatchlistMembershipReady
        return HeroSourceEligibility.capture(
            settings: appModel.settings.hero.effectiveSettings,
            candidates: candidates,
            continueWatching: content.continueWatching,
            recentlyAdded: content.latest,
            randomLibraries: randomLibraries,
            supportingCandidates: supportingCandidates,
            previous: heroEligibility,
            supportingIndex: heroSupportingIndex
        ) { item in
            let subject = item.watchlistSubject
            if handler.isActivelyRemovingFromWatchlist(subject) { return false }
            return ready ? handler.isWatchlisted(subject) : nil
        }
    }

    private func loadHero(from content: HomeViewModel.Content, key: HeroCurationLoadKey) async {
        let settings = appModel.settings.hero.effectiveSettings
        let offline = appModel.isOfflineMode
        let disabledLibraryKeys = appModel.settings.homeVisibility.visibility.disabledKeys
        guard settings.isActive else {
            heroItems = []
            return
        }
        let randomLibraries = HeroRandomLibrarySelection.resolve(
            content.libraries,
            settings: settings,
            isVisible: appModel.settings.homeVisibility.isVisibleOnHome
        )
        let configuration = HeroConfigurationKey(settings: settings)
        let pendingMutations = await viewModel.pendingHeroWatchMutations()
        guard !Task.isCancelled else { return }
        let curator = HeroCurator()
        let initialEligibility = heroSourceEligibility(
            content: content, randomLibraries: randomLibraries,
            candidates: heroItems + Array(content.watchlist.prefix(HeroFreshnessCandidatePool.maximumItemsPerSource)),
            supportingCandidates: heroCandidatePool
        )
        heroEligibility = initialEligibility
        if heroItems.isEmpty, !heroHasCompletedLiveCuration, let source = key.openingSource {
            let opening = curator.curateSync(
                settings: HomeHeroLaunchPolicy.openingSettings(settings, source: source),
                continueWatching: content.continueWatching, watchlist: content.watchlist,
                recentlyAdded: content.latest, watchMutations: pendingMutations,
                freshness: viewModel.heroFreshnessSnapshot(), sourceEligibility: initialEligibility
            )
            if !opening.isEmpty {
                heroOpeningKey = key
                heroCuratedConfiguration = configuration
                heroCuratedDisabledLibraryKeys = disabledLibraryKeys
                heroItems = opening
            }
        }
        guard !key.isAwaitingSources else { return }
        heroFreshnessRefresh.beganCuration()
        let providers = Dictionary(
            uniqueKeysWithValues: appModel.accountsProviders.resolvedActiveAccounts.map {
                ($0.account.id, $0.provider)
            }
        )
        let randomProvider: RandomLibraryContentProviding = { libraries, limit in
            await HeroRandomLibraryLoader.load(
                libraries: libraries,
                limit: limit
            ) { library, requestLimit in
                guard let provider = providers[library.accountID],
                      let page = try? await provider.items(
                          in: library.libraryID,
                          kind: library.kind,
                          page: PageRequest(
                              startIndex: 0,
                              limit: requestLimit,
                              sort: CoreModels.SortDescriptor(
                                  field: .random,
                                  direction: .descending
                              )
                          )
                      ) else {
                    return []
                }
                return page.items.map {
                    $0.taggingSource(library.accountID)
                        .taggingLibrary(library.libraryID)
                }
            }
        }
        let featured = HeroDiscoveryStatus.cachedCandidates(
            featuredItems, configuration: featuredConfiguration,
            disabledLibraryKeys: featuredDisabledLibraryKeys,
            matching: configuration, currentDisabledKeys: disabledLibraryKeys
        ) ?? HeroDiscoveryStatus.cachedCandidates(
            HeroDiscoveryStatus.attributedFeaturedCandidates(
                heroItems, sources: settings.discoverySources
            ),
            configuration: heroCuratedConfiguration,
            disabledLibraryKeys: heroCuratedDisabledLibraryKeys,
            matching: configuration, currentDisabledKeys: disabledLibraryKeys
        ) ?? []
        let heroModel = appModel.settings.hero
        let discovery = HeroDiscoveryRuntime(
            accounts: appModel.accountsProviders.resolvedActiveAccounts,
            identitySources: appModel.identityIndex.identitySourcesProvider,
            allowsDiscovery: { await heroModel.allowsDiscovery }
        )
        let discoveryLanguage = locale.language.languageCode?.identifier ?? "en"
        let discoveryRegion = locale.region?.identifier ?? "US"
        let currentVisibility = appModel.settings.homeVisibility.visibility
        let rolls = heroRandomRolls
        let rollKey = HeroRandomRollStore.Key(
            libraries: randomLibraries,
            limit: HeroFreshnessSnapshot.rawDiscoveryLimit,
            hideWatched: settings.hideWatched,
            // Two profiles can have identical library sets but different permitted titles.
            scope: appModel.profiles.activeNamespace ?? ""
        )
        let result = await curator.curateResult(
            settings: settings,
            continueWatching: content.continueWatching,
            watchlist: content.watchlist,
            recentlyAdded: content.latest,
            randomLibraries: randomLibraries,
            watchMutations: pendingMutations,
            freshness: viewModel.heroFreshnessSnapshot(),
            sourceEligibility: initialEligibility,
            featuredProvider: { limit in
                guard !offline else { return [] }
                let fresh = await discovery.candidates(
                    HeroDiscoveryRequest(
                        limit: limit, language: discoveryLanguage, region: discoveryRegion,
                        seeds: content.watchlist
                    ),
                    sources: settings.discoverySources, hideWatched: settings.hideWatched,
                    visibility: currentVisibility
                )
                guard await heroModel.allowsDiscovery else { return [] }
                return fresh.isEmpty && !settings.discoverySources.isEmpty
                    ? Array(featured.prefix(limit)) : fresh
            },
            randomProvider: { libraries, limit in
                await rolls.items(for: rollKey) {
                    await randomProvider(libraries, limit)
                }
            },
            collectionProvider: { selection, limit in
                try await viewModel.heroCollectionContent(selection, limit: limit, hideWatched: settings.hideWatched)
            }
        )
        guard !Task.isCancelled else { return }
        featuredItems = result.featuredItems
        featuredConfiguration = configuration
        featuredDisabledLibraryKeys = disabledLibraryKeys
        // List records can carry an overview but omit their tagline. Publish only
        // after the full hero metadata is ready, otherwise selecting a slide starts
        // a detail fetch that visibly replaces the overview with the tagline.
        let enriched = await curator.enrichingLineup(result) { batch in
            await heroMetadataEnricher.enrich(batch, preservingPinnedSeries: {
                heroItems.filter { $0.kind == .series && heroPinnedItemIDs.contains($0.id) }
            })
        }
        guard !Task.isCancelled else { return }
        let curated = curator.reconcile(
            curator.deduplicating(enriched), settings: settings, watchMutations: pendingMutations
        )
        // Reapply pending watch changes before deciding which slides can stay.
        let freshIsAuthoritative = HeroEmptyCuration.isAuthoritative(
            settings: settings,
            continueWatching: content.continueWatching,
            watchlist: content.watchlist,
            recentlyAdded: content.latest,
            randomLibraries: randomLibraries,
            seerConnected: appModel.seerService.hasRequestDestination,
            featuredDiscoveryEnabled: !settings.discoverySources.isEmpty,
            collectionState: result.collectionState
        )
        let isLaunchCuration = !heroHasCompletedLiveCuration
        let foldsIntoLoadedSet = !isLaunchCuration
            && heroCuratedConfiguration == configuration
            && heroCuratedDisabledLibraryKeys == disabledLibraryKeys
        let updatedPool = result.candidatePool.updatingItems(enriched)
        let sourceEligibility = heroSourceEligibility(
            content: content, randomLibraries: randomLibraries,
            candidates: heroItems + curated + updatedPool.buckets
                .filter { $0.source == .watchlist }.flatMap(\.items),
            supportingCandidates: updatedPool
        )
        let showing = foldsIntoLoadedSet
            ? curator.reconcile(
                heroItems,
                settings: settings,
                watchMutations: pendingMutations,
                sourceEligibility: sourceEligibility,
                verifiedWatchItems: enriched
            )
            : []
        let merge: HeroLiveMerge.Outcome
        if isLaunchCuration {
            merge = HeroLiveMerge.replaceLaunchSnapshot(
                showing: sourceEligibility.filtering(heroItems),
                fresh: sourceEligibility.filtering(curated),
                limit: settings.maxItems,
                pinnedItemIDs: heroPinnedItemIDs.union(heroRetainedItemIDs),
                freshIsAuthoritative: freshIsAuthoritative
            )
            if !merge.items.isEmpty || freshIsAuthoritative {
                heroOpeningKey = nil
                heroHasCompletedLiveCuration = true
            }
        } else {
            merge = HeroLiveMerge.merge(
                showing: showing,
                fresh: curated,
                limit: settings.maxItems,
                pinnedItemIDs: heroPinnedItemIDs.union(heroRetainedItemIDs),
                misses: foldsIntoLoadedSet ? heroRetainedMisses : [:],
                freshIsAuthoritative: freshIsAuthoritative,
                preservesPinnedItems: true,
                preservesRequestStatus: heroStatusContext == appModel.plozziOSSeasonRequestContextID,
                sourceEligibility: sourceEligibility
            )
        }
        heroEligibility = sourceEligibility
        heroCandidatePool = sourceEligibility.filtering(updatedPool)
        heroCuratedConfiguration = configuration
        heroCuratedDisabledLibraryKeys = disabledLibraryKeys
        heroRetainedMisses = merge.misses
        // An early pass can finish before its sources load. Only a confirmed empty result
        // should remove a carousel that is already visible.
        let mayClearPaintedHero =
            !(merge.items.isEmpty && !heroItems.isEmpty) || freshIsAuthoritative
        if merge.items != heroItems, mayClearPaintedHero {
            heroItems = merge.items
            if FanoutDiagnostics.isEnabled {
                let ids: [String] = heroItems.map { $0.id }
                let joined: String = ids.joined(separator: "|")
                let signature: Int = joined.hashValue
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit(
                    "HEROFRAME t=\(stamp) count=\(ids.count) "
                    + "sig=\(signature) folds=\(foldsIntoLoadedSet)"
                )
            }
        }
        heroStatusContext = appModel.plozziOSSeasonRequestContextID
        let durablePool = heroCandidatePool.durable()
        // A transient failure or a settings change can empty the pool while accounts load.
        // Keep the last launch snapshot until a live load confirms there are no candidates.
        if durablePool.isEmpty, freshIsAuthoritative, viewModel.hasCompletedLiveLoad {
            viewModel.clearCachedHeroItems()
        } else {
            viewModel.cacheHeroCandidatePool(durablePool, for: settings)
        }
    }
}

/// Home owns the player, but the screenshot router lives outside its navigation stack.
private struct PlozziOSScreenshotPlaybackRegistration: ViewModifier {
    let director: PlozziOSScreenshotDirector
    let play: (MediaItem, Double) -> Void
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        #if DEBUG
        content.onAppear {
            director.startPlayback = play
            director.dismissPlayback = dismiss
        }
        #else
        content
        #endif
    }
}

/// Isolate the formatted observers to keep Home’s body within the type checker’s budget.
private struct HomePresentationDiagnostics: ViewModifier {
    let frameKey: String?
    let cwCount: Int
    let cwPlaceholder: Bool
    let cachedSnapshot: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: frameKey, initial: true) { _, key in
                guard let key, FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit("HOMEFRAME t=\(stamp) \(key)")
            }
            .onChange(of: cwCount, initial: true) { _, count in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit(
                    "HOMECW t=\(stamp) count=\(count) "
                    + "placeholder=\(cwPlaceholder) cachedSnapshot=\(cachedSnapshot)"
                )
            }
            .onChange(of: cwPlaceholder, initial: true) { _, loading in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit(
                    "HOMECWLOADING t=\(stamp) placeholder=\(loading) count=\(cwCount)"
                )
            }
    }
}
#endif
