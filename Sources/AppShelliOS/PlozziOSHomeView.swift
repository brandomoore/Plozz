#if os(iOS)
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import FeatureSettings
import HeroUI
import MediaDownloads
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
    /// The slides on screen — the fronted one, plus whatever a committed swipe is
    /// landing on — so a background curation folds new media into a free slot
    /// instead of over one of them.
    @State private var heroPinnedItemIDs: Set<String> = []
    /// Which hero configuration `heroItems` was curated for. A change to it is a
    /// direct instruction from the viewer, so the carousel restarts from the fresh
    /// curation instead of folding into the old one.
    @State private var heroCuratedConfiguration: HeroConfigurationKey?
    @State private var heroCompletedLoadKey: HeroCurationLoadKey?
    @State private var heroOpeningKey: HeroCurationLoadKey?
    /// The full live curation replaces the provisional opener or launch snapshot
    /// rather than aging stale titles through `HeroLiveMerge.retentionGrace`.
    @State private var heroHasCompletedLiveCuration = false
    /// Whether the hero stage has ever painted real content this session. Once it
    /// has, the band must stay reserved: `heroActive` drives BOTH the conditional
    /// hero in `PlozziOSHomeScrollView` and its `ignoresSafeArea(edges: .top)`, so
    /// flipping it re-lays out the entire page (hero band unreserved + status-bar
    /// inset inserted) and then flips back — the "another render of Home with the
    /// wrong hero spacing, flickering until it settles" symptom.
    /// Key for the hero-freshness run loop. Extracted from the modifier because the
    /// inline five-term boolean made the view body expensive enough to blow the
    /// type-checker's budget once the diagnostics grew.
    private var heroFreshnessRunKey: Bool {
        let active = homeIsFrontmost && homePageIsVisible && scenePhase == .active
        let idle = playbackRequest == nil
        let heroOn = appModel.settings.hero.effectiveSettings.isActive
        return active && idle && heroOn
    }
    /// Compact identity of what Home is presenting right now, for the millisecond
    /// frame trace (see the `HOMEFRAME` emit in `body`).
    private func frameTelemetryKey(_ state: LoadState<HomeContent>) -> String {  // l10n:content — PLZXFAN frame telemetry, never rendered
        "state=\(state.diagnosticName) snapshot=\(viewModel.hasPersistedSnapshot) "
            + "loadingRows=\(viewModel.loadingRows.count) heroItems=\(heroItems.count) "
            + "heroShown=\(viewModel.hasCompletedLiveLoad) "
            + "agenda=\(viewModel.upcoming.homeRowFallback) agendaLoading=\(viewModel.upcoming.isLoading)"
    }
    @State private var heroCuratedDisabledLibraryKeys: Set<String> = []
    /// How many consecutive curations have failed to offer each retained title,
    /// so a deleted or un-watchlisted one eventually leaves. See `HeroLiveMerge`.
    @State private var heroRetainedMisses: [String: Int] = [:]
    @State private var heroEligibility = HeroSourceEligibility.unrestricted
    @State private var heroSupportingIndex = HeroSupportingSourceIndex()
    @State private var heroCandidatePool = HeroFreshnessCandidatePool.empty
    /// The Random source's retained draw, so a background recomputation reuses the
    /// titles already on screen instead of re-shuffling every library on every
    /// connected server. See ``HeroRandomRollStore``.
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
    /// High-frequency overscroll state. The Home page passes this reference without
    /// reading it; only the hero backdrop leaf observes `distance`, so pulling no
    /// longer invalidates every Home row on every scroll tick.
    @State private var heroPullModel = PlozziOSHomeHeroPullModel()
    /// When each optimistic override was set. An override may shield the CTA from
    /// an untracked (`.unknown`) poll only briefly — long enough to bridge the gap
    /// until Seerr commits a freshly-created request — after which the authoritative
    /// per-title lookup wins, so a request that actually failed can never stay
    /// stuck on "Requested" forever.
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
        // Paint last session's hero in the first frame instead of a skeleton. It
        // holds no Continue Watching slides (see `HeroCurationResult.durableItems`),
        // and the fresh curation folds into it rather than replacing it, so the
        // slides on screen keep their slots when it lands. Same policy as tvOS.
        let settings = appModel.settings.hero.effectiveSettings
        // Launch-time seed report. Gated by the existing PLZXFAN_STDOUT switch, so it
        // is silent in normal use; it exists to answer ONE question on the device:
        // why the first frame of a relaunch still paints a hero skeleton. Prints
        // counts and source kinds only — never titles, ids or URLs.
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
        // Simplify-toward-upstream (testing step R5): bffac44 has no fork-only
        // shimmer-animations environment gate on the Home content column; it is
        // absent upstream. Re-introduce .environment(\.shimmerAnimationsEnabled,
        // homeIsFrontmost && scenePhase == .active) once the settled flicker is
        // gone on phone AND tester, and the Shimmer.swift consumer is verified
        // fold-safe. Consumer is Sources/CoreUI/Shimmer.swift only.
        // .environment(\.shimmerAnimationsEnabled, homeIsFrontmost && scenePhase == .active)
        // The portrait hero is sized to the phone, not to a constant — see
        // `HeroStageMetrics`. Published here so the loading skeleton reserves the
        // same height the real hero will take, rather than reflowing when it lands.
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
        // Lets a Continue Watching card resume without knowing how playback is
        // presented. Routed through the same `play` the hero uses, so a series
        // still resolves to its next-up episode rather than being handed to the
        // player as a container.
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
        // Before the first live load completes the source eligibility is still
        // provisional — watchlist readiness and per-source resolution are landing.
        // Filtering the visible carousel with it makes the set collapse and expand
        // (measured on device: count 8 → 3 → 8 → 7 → 8 within seconds, with the
        // selected slide changing each time) which is exactly the reported "hero
        // changes images a few times on load". Hold the slides the page already has
        // until a real load has confirmed the filter; the live pass then applies it
        // once, and `preservesLineup` covers the hide-watched half of the same rule.
        let visibleEligibility: HeroSourceEligibility = viewModel.hasCompletedLiveLoad
            ? sourceEligibility
            : .unrestricted
        let curatedHeroItems = HeroCurator().reconcile(
            heroItems, settings: settings, watchMutations: [],
            // First paint (before any live load has completed) must not run the
            // hide-watched rule over cached slides: those copies carry last
            // session's local watch state, so a title the server still considers
            // in-progress can look watched and the WHOLE carousel filters to empty
            // — the slot then paints a skeleton until curation lands. Measured on
            // device: heroItems=8, eligibilityAllows=4, display=0. `preservesLineup`
            // is this curator's own switch for exactly that (it only clears
            // `hideWatched`); the live curation re-applies the real filter.
            preservesLineup: !viewModel.hasCompletedLiveLoad,
            sourceEligibility: visibleEligibility
        )
        // First-paint bridge. The durable snapshot can be non-empty yet curate to
        // NOTHING once the real filters run: measured on device as
        // heroItems=8, eligibilityAllows=4, display=0 — the stored slides are
        // discovery-tagged while this viewer's sources have discovery off, so the
        // curator drops every one and the slot paints a skeleton for seconds.
        // Before the first live load completes, fall back to the titles the rows are
        // ALREADY painting from cache; the live curation then takes over as usual.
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
            // The anomaly this line exists for: a seeded hero that still renders as
            // a skeleton. Distinguishes "reconcile filtered every slide out" from
            // "the configuration key no longer matches" from "curation incomplete".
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
            // Retire a carousel the viewer's own settings just invalidated
            // WITHOUT waiting for the async re-curation, exactly as tvOS's
            // `HomeHeroDisplayResolver` does. Otherwise sources they just
            // switched off keep rendering for the whole refresh.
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
                    onPinnedItemsChanged: { heroPinnedItemIDs = $0 },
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
                // Warm every slide's logo as soon as the carousel exists.
                //
                // `HeroLogoArtwork` shows the styled title while the logo
                // resolves, so a cold logo reads as the show's name flashing
                // and then being replaced — the artwork arriving looks like a
                // glitch rather than like loading. tvOS has warmed logos on its
                // hero for a while (`HeroLogoPreloader` on the carousel's
                // lookahead); iOS never did, so it paid the swap on every
                // slide.
                //
                // Deliberately NOT paired with `.onArrival`, which is how tvOS
                // suppresses a late swap: that keeps the *text* when a logo
                // misses the window, and the ask here is to see the logo. This
                // wins the race instead of hiding the loser.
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
            // Trending row intentionally NOT shown on iOS/iPadOS (2026-07-25).
            // It came from Seerr (`seerService.trending`) and had no tvOS
            // counterpart, so the two platforms disagreed about what Home
            // contains. `featuredItems` is still loaded because the hero
            // carousel consumes it via its `.featured` source; only the
            // standalone row is gone. Restore by re-adding
            // `PlozziOSFeaturedRow(items: featuredItems, appModel: appModel)`
            // here — the view itself is left in place.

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
                        let row = UpcomingHomeRow(title: presentation.choice.displayName, releases: releases,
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

    /// Fast cadence while a title is requested but not yet downloading — the
    /// window where the user is waiting to see it *start* — so "Downloading"
    /// appears within a few seconds of the grab actually beginning.
    private static let featuredRefreshFast: Duration = .seconds(4)
    /// Relaxed cadence once every in-flight title is already downloading (its %
    /// only needs coarse updates) or nothing is transitional, to avoid hammering
    /// Seerr with per-title TMDB lookups indefinitely.
    private static let featuredRefreshSlow: Duration = .seconds(20)

    private func heroRequestReadiness(for item: MediaItem) -> PlozziOSHeroRequest.Readiness {
        if appModel.isOfflineMode || viewModel.rowFailures[.libraries] != nil { return .unavailable }
        guard viewModel.hasCompletedLiveLoad, heroCompletedLoadKey != nil else { return .checking }
        guard heroHasCompletedLiveCuration else { return .unavailable }
        // Launch snapshots clear Seerr status to .unknown. Only a live reply
        // distinguishes an untracked movie from a failed or pending lookup.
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

    /// Periodically re-fetches optional Seerr status and folds each fresh
    /// title's `availability` + `downloadProgress` back onto the matching hero
    /// item **in place**, so the request CTA tracks the server live
    /// (Request → "NN%" → Play) as a download progresses — mirroring tvOS. Only
    /// the request status fields change; item ids and carousel order are untouched,
    /// so the current slide, backdrop, and paging never reset. Polls fast while a
    /// request is still spinning up, then backs off.
    private func refreshFeaturedStatusLoop() async {
        while !Task.isCancelled {
            await refreshFeaturedStatusOnce()
            if Task.isCancelled { return }
            try? await Task.sleep(for: nextFeaturedRefreshDelay())
        }
    }

    /// Fast delay while any hero title is requested/approved but not yet
    /// downloading; relaxed once everything in-flight is downloading or idle.
    private func nextFeaturedRefreshDelay() -> Duration {
        // An outstanding optimistic override means we just requested and are
        // waiting for Seerr to confirm — poll fast until it does.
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

    /// One status-refresh pass. Re-fetches each in-flight hero title's live
    /// availability + download progress by TMDB lookup (`availability(for:)`),
    /// which — unlike `trending` — keeps reporting a title after it's been
    /// requested and left the trending list, so the CTA doesn't get stuck on
    /// "Requested" while it's actually downloading.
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
            // Don't let a stale/untracked lookup downgrade an optimistic
            // post-request state *immediately* after a request: for a beat, Seerr
            // can still report `.unknown` before it commits the new request row,
            // which would flap the CTA back to "Request". But this shield is
            // time-boxed — once the grace window lapses, the authoritative lookup
            // wins, so a request that genuinely failed can't stay stuck on
            // "Requested" forever.
            if heroRequestStatuses[id] != nil, !Self.isTracked(status.availability) {
                let setAt = heroRequestStatusSetAt[id] ?? .distantPast
                if Date().timeIntervalSince(setAt) < Self.heroRequestOverrideGrace {
                    continue
                }
            }
            guard items[index].availability != status.availability
                || items[index].downloadProgress != status.downloadProgress
                || items[index].hasRequestDownloadActivity != status.hasRequestDownloadActivity else {
                // Even when nothing changed, an authoritative tracked/untracked
                // lookup means the override has served its purpose — drop it so it
                // can't linger and shield a later real change.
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

    /// How long an optimistic hero-request override may shield the CTA from an
    /// untracked (`.unknown`) poll before the authoritative lookup takes over.
    private static let heroRequestOverrideGrace: TimeInterval = 25

    /// Whether a Seerr availability represents a real, tracked request state
    /// (as opposed to "not tracked"), so it may supersede an optimistic override.
    private static func isTracked(_ status: MediaAvailabilityStatus?) -> Bool {
        switch status {
        case .pending, .processing, .available, .partiallyAvailable:
            return true
        case .unknown, .deleted, nil:
            return false
        }
    }

    /// Decodes each hero slide's logo into the shared cache before the slide is
    /// looked at, so `HeroLogoArtwork` resolves from memory and the styled title
    /// it falls back to is never seen.
    ///
    /// Ordered rather than concurrent, and at background priority: this is work
    /// for slides the viewer has not reached yet, so it must not compete with the
    /// artwork and metadata the first slide is waiting on. `HeroLogoPipeline`
    /// de-duplicates by URL, so a slide that resolves on its own first costs
    /// nothing here.
    private func warmHeroLogos(for items: [MediaItem]) async {
        for item in items {
            guard !Task.isCancelled else { return }
            let references = item.artworkReferences(for: .logo)
            guard !references.isEmpty else { continue }
            // References only: asking every slide for its TMDb fallback here issued a
            // metadata request per slide and held the shared artwork limiter, which
            // starved the backdrop and Continue Watching prefetches. The fronted
            // slide still prepares its fallback in the reveal gate.
            await HeroLogoPreloader.warm(references: references)
        }
    }

    private func play(_ item: MediaItem, resumeAnchorID: String? = nil) {
        // A series or season can't be played directly (see `playbackTarget`), so
        // resolve the next-up episode first. Every other kind plays as-is.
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

    /// Plays `item` for a capture run, forced to start `seconds` in.
    ///
    /// Separate from `play` because a screenshot wants a specific playhead — a
    /// shot taken at 0:00 is a black frame under an empty scrubber — rather than
    /// the item's own resume point, and it never wants the Resume/Start Over
    /// prompt a resume position would raise. A series still resolves to its
    /// next-up episode first, the same as every other play path.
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


    /// One-tap Seerr request from the Home hero, mirroring the detail hero. When
    /// the active profile explicitly requests as admin (and there are multiple
    /// profiles), confirm that unrestricted identity first. Legacy or mismatched
    /// user mappings go to the service's relink failure instead.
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

    /// Season-scoped counterpart to `beginHeroRequest` for a featured series: the
    /// hero's season picker has already chosen `seasons`, so request exactly those
    /// (still routing through the admin confirm only for a genuinely unmapped
    /// profile).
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
                // Seerr already tracks this title with a live (pending/approved)
                // request — reflect that as "Requested" immediately, shielded only
                // briefly (see `heroRequestOverrideGrace`) before the authoritative
                // lookup takes over.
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
        heroRetainedMisses = [:]
        heroCompletedLoadKey = nil
        heroOpeningKey = nil
        heroHasCompletedLiveCuration = false
        // A different profile/viewer starts from scratch: its hero stage must be
        // allowed to resolve to `.hidden` until it paints content of its own.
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

    /// First-paint hero seed taken from the rows the page is already painting.
    ///
    /// `cachedHeroItems` only carries what the durable snapshot stores, and that
    /// snapshot deliberately excludes Continue Watching — so a hero sourced from
    /// Continue Watching had NO seed and every relaunch painted a hero skeleton
    /// (empty backdrop + placeholder bars) until the network curation landed. The
    /// rows themselves paint immediately from `HomeContentStore`, so seeding the
    /// carousel from those same cached rows keeps the first frame complete; the
    /// live curation still folds into this set and replaces slides as before.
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
            // The draw belongs to one profile's servers. Without this, switching
            // profile could keep serving the previous one's titles for the rest of
            // the lifetime whenever the resolved library set happened to match.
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
        // Fold the fresh curation into what is already on screen rather than
        // replacing it, so a background refresh cannot reshuffle the carousel or
        // move the slide the viewer is looking at. Identical policy to tvOS,
        // including starting fresh when the viewer changed the hero's own
        // configuration rather than reshaping the old set, and re-applying the
        // current watched intent so a finished title can't be retained.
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
            // The launch snapshot is provisional. Replace it with the first live
            // curation instead of letting every cached title age through
            // `retentionGrace`, which kept last session's lineup (including dead or
            // unplayable slides) for several refreshes after relaunch.
            merge = HeroLiveMerge.replaceLaunchSnapshot(
                showing: heroItems,
                fresh: sourceEligibility.filtering(curated),
                limit: settings.maxItems,
                pinnedItemIDs: heroPinnedItemIDs,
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
                pinnedItemIDs: heroPinnedItemIDs,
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
        // Never blank a painted carousel from a refresher that is still folding.
        // Measured on device at millisecond resolution: on every launch `heroItems`
        // went 8 → 0 → 8 within ~1.8s, and that empty window is the hero painting its
        // no-image cover between the cached artwork and the live curation — exactly
        // the reported "hero loads the image, then drops to the no-image cover and
        // reloads". The first curation pass can legitimately resolve before the
        // sources it needs are ready (`foldsIntoLoadedSet` is false on the very first
        // pass), so an empty result there proves nothing and must not clear the
        // slides already on screen. A *confirmed* empty curation is different: if the
        // viewer removed the last eligible title, the hero must retire rather than
        // leave a skeleton behind. `freshIsAuthoritative` is what separates them.
        let mayClearPaintedHero =
            !(merge.items.isEmpty && !heroItems.isEmpty) || freshIsAuthoritative
        if merge.items != heroItems, mayClearPaintedHero {
            heroItems = merge.items
            // Hero-set trace (PLZXFAN-gated; a hash, never titles). The user-visible
            // symptom "the hero changes images a few times while loading" is exactly
            // this assignment firing repeatedly, so record every change with a
            // timestamp. On a warm launch there should be exactly ONE such line.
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
        // What the next launch may repaint instead of a skeleton, re-checked
        // against the final payload (see `HeroDurableSnapshot`).
        // Gated on authority, not on the carousel being empty. `merge.items` is
        // empty whenever nothing was showing and the curation returned nothing —
        // including a transient failure right after a settings change, when
        // `showing` is deliberately empty — and deleting the snapshot there is the
        // very thing `saveHero`'s empty-write refusal exists to prevent.
        let durablePool = heroCandidatePool.durable()
        // Never treat an empty pool as "the viewer has nothing" before a live load
        // has actually completed. On the phone the first curation can run while
        // accounts are still warming, and clearing here deleted the snapshot the
        // next launch paints instantly — so every relaunch showed a hero skeleton
        // with an empty backdrop for seconds before the art arrived.
        if durablePool.isEmpty, freshIsAuthoritative, viewModel.hasCompletedLiveLoad {
            viewModel.clearCachedHeroItems()
        } else {
            viewModel.cacheHeroCandidatePool(durablePool, for: settings)
        }
    }
}

struct PlozziOSHomeHeroCarousel: View {
    @Namespace private var artworkZoom
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozziOSHeroContainerHeight) private var heroContainerHeight
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.scenePhase) private var scenePhase
    @Environment(HeroTrailerController.self) private var trailerController
    @State var selectedItemID: String? = nil
    @State private var untouchedSlide = HeroUntouchedSlide()
    /// Identity of the title currently on screen, used to stay on it when a
    /// curation/enrichment pass hands back the same title under a different copy id
    /// (the "hero changes images a few times while loading" report). Deliberately a
    /// small local key — the hero's internal dedupe tokens are not public outside
    /// FeatureHomeCore.
    @State private var seatedHeroIdentity: String?
    @State private var dwellStart = Date()
    /// Seconds of this slide's dwell spent showing a trailer, which the countdown
    /// does not charge for. Everything else is derived from `dwellStart` — the
    /// same clock the paging gauge reads — so the two can never disagree, and
    /// restarting the countdown task (which a changed item set requires) resumes
    /// it rather than discarding the seconds already served.
    @State private var dwellTrailerSeconds = 0.0
    @State private var pointerActivity = HeroPointerActivity()
    /// The slide `dwellStart` was set for. `selectedItemID` and the dwell reset
    /// on separate passes, so the id is the only reliable way to tell whether
    /// the clock on screen actually belongs to the slide being shown.
    @State private var dwellItemID: String?
    @State private var dragOffset: CGFloat = 0
    /// The slide the current drag is actually targeting. Locking it once the
    /// finger has moved past a small threshold stops a slow horizontal wiggle
    /// from swapping the incoming artwork/text between the previous and next
    /// slide (the "competing options" flicker).
    private struct SwipeTarget {
        let id: String
        let forward: Bool
    }
    @State private var swipeTarget: SwipeTarget?
    private enum Settlement { case advance, returnToCurrent }
    @State private var settlement: Settlement?
    private var transitionInProgress: Bool { settlement != nil }
    private var transitionTargetID: String? { settlement == .advance ? swipeTarget?.id : nil }
    @State private var rootItems: [String: HeroResolutionCacheEntry] = [:]
    @State private var playTargets: [String: HeroResolutionCacheEntry] = [:]
    @State private var foregroundVisible = true
    /// Latest hero stage width. A full-width finger drag maps to exactly one
    /// complete transition.
    @State private var stageWidth: CGFloat = 1

    let items: [MediaItem]
    let autoAdvance: Bool
    let autoAdvanceSeconds: Int
    let onPlay: (MediaItem) -> Void
    var isRequesting: Bool = false
    var requestReadiness: (MediaItem) -> PlozziOSHeroRequest.Readiness = { _ in .ready }
    var requestStatus: (MediaItem) -> MediaAvailabilityStatus? = { _ in nil }
    var onRequest: ((MediaItem) -> Void)?
    var onOpenSeasonRequests: ((MediaItem) -> Void)?
    var seasonRequestState: (MediaItem) -> SeasonRequestState? = { _ in nil }
    var seasonRefreshFailed: (MediaItem) -> Bool = { _ in false }
    var onRefreshSeasonRequests: ((MediaItem) async -> Bool)?
    /// Reports the slides on screen, so a background curation can fold new media
    /// in without displacing what the viewer is looking at (see `HeroLiveMerge`).
    var onPinnedItemsChanged: (Set<String>) -> Void = { _ in }
    var onItemExposed: (MediaItem) -> Void = { _ in }
    var exposureScopeID: ObjectIdentifier?
    var identityIndexRevision = 0
    var isFrontmost = true
    let pullModel: PlozziOSHomeHeroPullModel

    /// "New episode every Friday" for a returning series. The same shared store
    /// the tvOS hero uses — iPhone and iPad simply never adopted it.
    @State private var schedules = HeroScheduleLines()

    var body: some View {
        let style: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        let heroHeight = PlozziOSHeroMetrics.height(
            style: style,
            surfaceRole: .home,
            dynamicTypeSize: dynamicTypeSize,
            containerHeight: heroContainerHeight,
            isRunningOnMac: isRunningOnMac,
            usesVerticalToolbar: usesVerticalToolbar
        )
        let extendsArtwork = PlozziOSHeroMetrics.extendsArtwork(
            style: style,
            surfaceRole: .home
        )
        GeometryReader { proxy in
            let swipeDistance = max(proxy.size.width, 1)
            let progress = min(abs(dragOffset) / swipeDistance, 1)
            let slide = HomeHeroMotion.offsets(width: proxy.size.width, progress: progress, forward: swipeTarget?.forward == true)
            ZStack {
                if let currentItem {
                    let zoomSource = MediaArtworkZoomSource(id: currentItem.stablePresentationID, namespace: artworkZoom)
                    PlozziOSPullResponsiveHomeBackdrop(
                        model: pullModel,
                        style: style,
                        heroHeight: heroHeight,
                        zoomSource: zoomSource,
                        extendsArtwork: extendsArtwork,
                        scrimHeightScale: appModel.settings.hero.settings.textSize.scrimHeightScale(
                            logoSize: appModel.settings.hero.settings.logoSize,
                            descriptionLines: 2
                        )
                    ) { pullScale in
                        ZStack {
                            if let dragTargetItem {
                                let _ = HeroArtDiagnostics.emitOnce(
                                    stage: "slide-layers",
                                    key: "\(currentItem.id)|\(dragTargetItem.id)"
                                ) {
                                    // The incoming layer sits BENEATH at full
                                    // opacity while the outgoing fades over it, so
                                    // an outgoing layer that is still loading shows
                                    // the incoming picture through.
                                    "slide LAYERS under=\(dragTargetItem.title) "
                                    + "over=\(currentItem.title) "
                                    + "underResident=\(backdropIsResident(dragTargetItem)) "
                                    + "overResident=\(backdropIsResident(currentItem))"
                                }
                                PlozziOSHomeStaticBackdrop(
                                    item: dragTargetItem,
                                    style: style,
                                    height: heroHeight,
                                    contentOffsetX: slide.incoming,
                                    showsTrailer: false,
                                    usesSlidingArtwork: true,
                                    ancestorScale: pullScale,
                                    extendsArtwork: extendsArtwork
                                )

                                PlozziOSHomeStaticBackdrop(
                                    item: currentItem,
                                    style: style,
                                    height: heroHeight,
                                    contentOffsetX: slide.outgoing,
                                    showsTrailer: false,
                                    usesSlidingArtwork: true,
                                    ancestorScale: pullScale,
                                    extendsArtwork: extendsArtwork
                                )
                                .opacity(1 - progress)
                            } else {
                                PlozziOSHomeStaticBackdrop(
                                    item: currentItem,
                                    style: style,
                                    height: heroHeight,
                                    ancestorScale: pullScale,
                                    extendsArtwork: extendsArtwork
                                )
                                .id(currentItem.id)
                            }
                        }
                    }

                    PlozziOSHomeHeroSlide(
                        item: currentItem,
                        isSelected: isActive
                    )

                    if let provider = provider(for: currentItem) {
                        PlozziOSHomeHeroArtworkLink(item: currentItem, provider: provider, zoomSource: zoomSource)
                            .disabled(!isFrontmost || swipeTarget != nil)
                    }

                    let rootItem = rootItem(for: currentItem)
                    let playItem = playTarget(for: currentItem) ?? currentItem
                    // Hoisted: folding this call into the view initialiser below
                    // pushes that expression past the type-checker's budget.
                    // Keyed by the item we actually refreshed. Looking this up
                    // by the root instead missed every slide whose hero fronts
                    // an episode, because the store keys on the item's own id.
                    let scheduleLine: LocalizedStringResource? =
                        schedules.line(for: currentItem)
                    let watchlistItem: MediaItem = currentItem.watchlistSubject
                    PlozziOSHomeHeroForeground(
                        item: playItem,
                        detailItem: currentItem,
                        // Continue Watching fronts an episode; an episode is not
                        // watchlistable, so save its show — see `watchlistSubject`.
                        watchlistItem: watchlistItem,
                        presentation: HeroPresentation(
                            item: rootItem,
                            artworkStyle: style,
                            surface: .home
                        ),
                        style: style,
                        onPlay: onPlay,
                        movieUnavailable: unavailableMovie != nil && preparation.heroInventoryTarget(for: playItem)?.id == unavailableMovie,
                        heroRequest: heroRequest(for: currentItem),
                        scheduleLine: scheduleLine,
                        scheduleLines: schedules
                    )
                    .id(currentItem.id)
                    .transition(.identity)
                    // The title swaps at zero opacity. Fade the column, not its
                    // layout: each title's centered badges start in their final positions.
                    .opacity(foregroundVisible ? max(1 - progress * 2, 0) : 0)
                    .allowsHitTesting(foregroundVisible && swipeTarget == nil)
                    // Shared with the loading placeholder — see
                    // `PlozziOSHeroForegroundPlacement`.
                    .plozziOSHeroForegroundPlacement(style: style, logoSize: appModel.settings.hero.settings.logoSize)

                }
            }

            .contentShape(Rectangle())
            .gesture(
                PlozziOSHorizontalHeroDragGesture(
                    isEnabled: isActive && !transitionInProgress,
                    onChanged: { translation in
                        let forward = translation.width < 0
                        if swipeTarget == nil, abs(translation.width) >= 8,
                           let neighbor = adjacentItem(forward: forward) {
                            swipeTarget = SwipeTarget(id: neighbor.id, forward: forward)
                        }
                        if let swipeTarget {
                            dragOffset = swipeTarget.forward ? min(translation.width, 0) : max(translation.width, 0)
                        }
                    },
                    onEnded: { translation, velocity in
                        finishDrag(
                            translation: translation,
                            velocity: velocity
                        )
                    }
                )
            )
            .onChange(of: proxy.size.width, initial: true) { _, width in
                stageWidth = max(width, 1)
            }
        }
        .frame(height: heroHeight)
        .background {
            if isRunningOnMac {
                PlozziOSHeroKeyboardControls(
                    isEnabled: isActive && pullModel.isVisible && items.count > 1,
                    onPage: { page(forward: $0) }
                )
                .allowsHitTesting(false)
            }
        }
        .overlay {
            PlozziOSHeroPagingControls(
                itemCount: items.count,
                isEnabled: isActive && swipeTarget == nil,
                onPage: { page(forward: $0) }
            )
        }
        .heroArtworkSource(
            id: currentItem?.id,
            isActive: isFrontmost
        )
        .overlay(alignment: .topLeading) {
            if let currentItem, foregroundVisible, swipeTarget == nil {
                let attributionSources = appModel.settings.hero.effectiveSettings
                    .discoveryAttributionSources(for: currentItem)
                if !attributionSources.isEmpty {
                    HeroDiscoveryAttribution(
                        sources: attributionSources,
                        links: currentItem.discoveryURLs
                    )
                    .padding(.horizontal, 20)
                    .padding(.top, 64)
                    .padding(.trailing, 72)
                }
            }
        }
        .trackHeroExposure(
            item: currentItem,
            isVisible: isFrontmost && pullModel.isVisible && foregroundVisible && swipeTarget == nil,
            scopeID: exposureScopeID,
            onExposure: onItemExposed
        )
        .overlay(alignment: .bottom) {
            if items.count > 1 {
                pagingIndicator
                    .padding(.horizontal, 20)
                    .offset(y: 10)
            }
        }
        .onContinuousHover { phase in
            guard isRunningOnMac, isActive, autoAdvance, items.count > 1 else { return }
            let now = Date()
            switch phase {
            case .active:
                if !pointerActivity.isPaused { untouchedSlide.viewerActed() }
                pointerActivity.recordMovement(at: now, gauge: pagingIndicator.gauge(at: now))
            case .ended:
                resumePointerActivity(pointerActivity.resume(at: now))
            }
        }
        .task(id: pointerActivity.pauseID) {
            while let deadline = pointerActivity.resumeDeadline {
                do {
                    try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                if let resumption = pointerActivity.resumeIfIdle(at: .now) {
                    resumePointerActivity(resumption)
                    return
                }
            }
        }
        .onChange(of: selectedItemID, initial: true) { _, id in
            guard let id, let item = items.first(where: { $0.id == id }) else {
                seatedHeroIdentity = nil
                return
            }
            seatedHeroIdentity = Self.heroSeatIdentity(item)
        }
        .onChange(of: items.map(\.id), initial: true) { oldIDs, itemIDs in
            // Carousel-set trace (PLZXFAN-gated; hash only). The hero's carried set is
            // stable on warm launches (HEROFRAME = 0 changes), so an image that swaps
            // after first paint must come from THIS filtered set changing — eligibility
            // narrowing as watchlist readiness arrives — or from the artwork reference
            // for the same slide. This line distinguishes the first case.
            if FanoutDiagnostics.isEnabled {
                let joined: String = itemIDs.joined(separator: "|")
                let signature: Int = joined.hashValue
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit(
                    "HOMECAROUSEL t=\(stamp) count=\(itemIDs.count) sig=\(signature) "
                    + "selected=\(selectedItemID ?? "none")"
                )
            }
            guard selectedItemID == nil || !itemIDs.contains(selectedItemID ?? "") else {
                return
            }
            // The slide on screen is still the same TITLE wearing a new copy id (an
            // enrichment/curation pass or another server's edition): keep the viewer
            // on it rather than re-seating them to a different slide.
            if let identity = seatedHeroIdentity,
               let current = items.first(where: { Self.heroSeatIdentity($0) == identity }) {
                selectedItemID = current.id
                dwellStart = .now
                dwellTrailerSeconds = 0
                dwellItemID = current.id
                return
            }
            // Re-seat by POSITION, not to the front. A curation folding into the
            // live set keeps every slot where it was (see `HeroLiveMerge`), so the
            // slide at the same index is the one the viewer was on — jumping to
            // the first slide would throw away their place in the carousel.
            let slot = oldIDs.firstIndex(of: selectedItemID ?? "") ?? 0
            let seated = itemIDs.indices.contains(slot) ? itemIDs[slot] : itemIDs.first
            selectedItemID = seated
            dwellStart = .now
            dwellTrailerSeconds = 0
            dwellItemID = seated
        }
        .task(
            id: PlozziOSHeroTimerID(
                itemIDs: items.map(\.id),
                autoAdvance: autoAdvance && isActive,
                seconds: autoAdvanceSeconds
            )
        ) {
            guard autoAdvance, isActive, items.count > 1 else { return }
            var countdownItemID = selectedItemID
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                // Pointer time is removed on resume. Do not also count overlapping
                // trailer time here, or the same pause would be subtracted twice.
                if pointerActivity.isPaused { continue }
                if countdownItemID != selectedItemID {
                    countdownItemID = selectedItemID
                    dwellTrailerSeconds = 0
                }
                if let selectedItemID,
                   trailerController.isShowing(selectedItemID) {
                    dwellTrailerSeconds += 1
                    continue
                }
                let elapsed = Date().timeIntervalSince(dwellStart)
                    - dwellTrailerSeconds
                if elapsed >= Double(autoAdvanceSeconds) {
                    page(forward: true, automatically: true)
                    countdownItemID = selectedItemID
                    dwellTrailerSeconds = 0
                }
            }
        }
        .onChange(of: isActive) { _, active in
            pointerActivity.reset()
            if active {
                dwellStart = .now
                dwellTrailerSeconds = 0
            }
            installTrailerEndHandler()
        }
        .onChange(of: selectedItemID, initial: true) {
            dwellStart = .now
            pointerActivity.resetSlide(at: dwellStart)
            dwellTrailerSeconds = 0
            dwellItemID = selectedItemID
            installTrailerEndHandler()
        }
        .onChange(of: autoAdvance) { _, enabled in
            if !enabled { pointerActivity.reset() }
        }
        // Both slides a swipe involves are on screen at once, so both
        // are off-limits to a curation folding new media in.
        .onChange(of: PlozziOSHeroPinnedIDs(selectedItemID, swipeTarget?.id), initial: true) { _, pinned in
            onPinnedItemsChanged(pinned.ids)
        }
        .task(id: currentItem.map { resolutionKey(for: $0) }) {
            guard let currentItem else { return }
            if await resolveLibraryPlayableTogether(for: currentItem) { return }
            async let root: Void = resolveRootItem(for: currentItem)
            async let play: Void = resolvePlayTarget(for: currentItem)
            _ = await (root, play)
        }
        .heroPlaybackPreparation(for: preparedPlayItem, unavailableMovie: $unavailableMovie)
        // Simplify-toward-upstream (testing step R1): upstream bffac44 keys the
        // neighbour warm on the fronted slide only and has no drag-start warm
        // task. Re-introduce the fork's set-keyed re-warm and drag warm
        // individually once the settled flicker is gone and each is proven.
        .task(id: selectedItemID) {
            await warmAdjacentArtwork()
        }
        .onChange(of: items.map(\.id)) { _, ids in
            let retained = Set(ids)
            rootItems = rootItems.filter { retained.contains($0.key) }
            playTargets = playTargets.filter { retained.contains($0.key) }
        }
        .onChange(of: exposureScopeID) { _, _ in
            if let resumption = pointerActivity.resume(at: .now) {
                dwellStart += resumption.pausedDuration
            }
            let currentKeys = Dictionary(
                items.map { ($0.id, resolutionKey(for: $0)) },
                uniquingKeysWith: { first, _ in first }
            )
            rootItems = rootItems.filter { id, entry in
                currentKeys[id].flatMap { entry.value(for: $0) } != nil
            }
            playTargets = playTargets.filter { id, entry in
                currentKeys[id].flatMap { entry.value(for: $0) } != nil
            }
        }
        .onAppear(perform: installTrailerEndHandler)
        .onAppear {
            #if DEBUG
            appModel.screenshotDirector.firstHomeItem = { items.first }
            #endif
        }
        .onDisappear {
            pointerActivity.reset()
            trailerController.clearEndHandler(ownerID: endHandlerOwnerID)
            if !trailerController.isPlaybackSuppressed, let currentItem {
                trailerController.stopHero(ifShowing: currentItem.id)
            }
        }
        .task(id: heroSeasonRefreshKey) {
            await refreshVisibleHeroSeasonRequests()
        }
        // Everything already on disk, published before a single request, so a
        // returning viewer's badge is there on the first frame.
        .task(id: items.map(\.id).joined(separator: "|")) {
            await schedules.loadCached(items)
        }
        // Keyed on the curated set rather than the slide: this warms the whole
        // carousel once, and must not restart on every swipe.
        .task(id: items.map(\.id).joined(separator: "|")) {
            await warmHeroPreviews()
        }
        // Only the slide on screen is fetched; the rest fill in as they front
        // rather than firing a burst of requests at first paint.
        .task(id: schedules.fetchKey(for: currentItem)) {
            guard let currentItem else { return }
            await schedules.refreshFronted(currentItem)
        }
    }

    @Environment(PlozziOSAppModel.self) private var appModel

    private var isActive: Bool { isFrontmost && scenePhase == .active }

    @State private var unavailableMovie: DetailInventoryTarget.ID?
    @Environment(\.detailPlaybackPreparation) private var preparation

    private var preparedPlayItem: MediaItem? {
        guard isActive, pullModel.isVisible, swipeTarget == nil, let currentItem,
              untouchedSlide.allowsPreparation(of: currentItem.id) else { return nil }
        return playTarget(for: currentItem)
    }

    private var pagingIndicator: PlozziOSHeroPagingIndicator {
        PlozziOSHeroPagingIndicator(
            itemIDs: items.map(\.id),
            // Follow the incoming slide while its artwork is moving; its dwell
            // starts only when selection commits.
            selectedItemID: transitionTargetID ?? selectedItemID,
            autoAdvance: autoAdvance && isActive,
            autoAdvanceSeconds: autoAdvanceSeconds,
            dwellStart: dwellStart,
            isTransitioning: dwellItemID != (transitionTargetID ?? selectedItemID),
            pausedGauge: pointerActivity.frozenGauge,
            trailerController: trailerController
        )
    }

    private func resumePointerActivity(_ resumption: HeroPointerActivity.Resumption?) {
        guard let resumption else { return }
        dwellStart += resumption.pausedDuration
        if resumption.advanceAfterTrailer, autoAdvance, isActive {
            page(forward: true, automatically: true)
        }
    }

    private var heroSeasonRefreshKey: String {
        let hasActiveRequests = currentItem.flatMap {
            seasonRequestState($0)?.availability
        }?.seasons.contains(where: \.isInFlight) == true
        return [
            appModel.plozziOSSeasonRequestContextID,
            currentItem.map {
                "\($0.stablePresentationID)|\($0.providerIDs["Tmdb"] ?? "")"
            } ?? "_",
            scenePhase == .active ? "active" : "inactive",
            hasActiveRequests ? "in-flight" : "settled"
        ].joined(separator: "|")
    }

    /// Refreshes the fronted series immediately, then polls only while at least
    /// one season remains in flight. The view task is cancelled when Home or the
    /// slide disappears, and foregrounding restarts it through the task key.
    private func refreshVisibleHeroSeasonRequests() async {
        guard let item = currentItem,
              TitleClassifier.isDiscoveryRouting(
                item,
                identitySources: appModel.identityIndex.identitySourcesProvider(item)
              ),
              item.kind == .series,
              appModel.seerService.hasRequestIdentity(for: item),
              appModel.seerService.hasRequestDestination,
              scenePhase == .active,
              let onRefreshSeasonRequests else {
            return
        }
        await plozziOSPollHeroSeasonRequests {
            // A newer sheet/manual refresh may supersede this lookup without a server failure.
            _ = await onRefreshSeasonRequests(item)
        } shouldContinue: {
            !seasonRefreshFailed(item)
                && seasonRequestState(item)?.availability?.seasons.contains(where: \.isInFlight) == true
        }
    }

    private var currentItem: MediaItem? {
        guard let selectedItemID else { return items.first }
        return items.first { $0.id == selectedItemID } ?? items.first
    }

    private var dragTargetItem: MediaItem? {
        guard let swipeTarget else { return nil }
        return items.first { $0.id == swipeTarget.id }
    }

    /// Whether this item's hero backdrop is already decoded and resident.
    ///
    /// The decisive fact for the transition flash. Every transition swaps the
    /// backdrop between two different view TYPES (`PlozziOSHeroBackdrop` when
    /// idle, `PlozziOSSlidingHeroArtwork` while sliding), which SwiftUI cannot
    /// reuse across — so each one is rebuilt and reloads through
    /// `FallbackAsyncImage`. A rebuild whose image is already in this cache is
    /// invisible; a rebuild that misses leaves the layer blank for a moment, and
    /// the incoming slide is drawn directly beneath it at full opacity.
    private func backdropIsResident(_ item: MediaItem) -> Bool {
        let references = HeroPresentation(
            item: item,
            artworkStyle: horizontalSizeClass == .compact ? .compactPortrait : .landscape,
            surface: .home
        ).artworkReferences(settings: artworkPolicy.settings, in: .home)
        return references.contains {
            ArtworkImageCache.shared.cachedImage(for: $0, variant: .heroBackdrop) != nil
        }
    }

    private func provider(for item: MediaItem) -> (any MediaProvider)? {
        if let accountID = item.sourceAccountID {
            return appModel.accountsProviders.provider(forAccountID: accountID)
        }
        return appModel.accountsProviders.primaryProvider
    }

    private func rootItem(for item: MediaItem) -> MediaItem {
        rootItems[item.id]?.value(for: resolutionKey(for: item)) ?? item
    }

    private func resolutionKey(for item: MediaItem) -> HeroPlaybackResolutionKey {
        HeroPlaybackResolutionKey(
            item: item, scopeID: exposureScopeID,
            identityIndexRevision: identityIndexRevision
        )
    }

    /// Request CTA descriptor for a discovery **movie or series** hero. Movies get
    /// a one-tap whole-title Request; series open the shared Seasons sheet.
    /// In-library items keep their normal playback actions.
    private func heroRequest(for item: MediaItem) -> PlozziOSHeroRequest? {
        // Asked through the one shared classifier rather than the availability flag
        // alone: a hero the index can resolve to an owned copy must keep Play and
        // never be handed a Request descriptor at all. The index lookup was already
        // being made a few lines below for the CTA, so this costs nothing new — and
        // it is a hero, one item, not a card wave.
        let indexed = appModel.identityIndex.identitySourcesProvider(item)
        guard let onRequest,
              TitleClassifier.isDiscoveryRouting(item, identitySources: indexed),
              item.kind == .movie || item.kind == .series else {
            return nil
        }
        let isSeries = item.kind == .series
        let supportsSeasonRequests = isSeries
            && appModel.seerService.hasRequestIdentity(for: item)
            && appModel.seerService.hasRequestDestination
        let seasonState = supportsSeasonRequests
            ? seasonRequestState(item)
            : nil
        if supportsSeasonRequests,
           seasonRefreshFailed(item) || seasonState?.availability?.hasNothingLeftToRequest(verifiedSeasons: []) == true {
            return nil
        }
        return PlozziOSHeroRequest(
            cta: MediaItem.heroCTA(
                availability: item.availability,
                requestOverride: requestStatus(item),
                downloadProgress: item.downloadProgress,
                hasValidatedPlayableSource:
                    item.hasPlayableLibraryTarget(additionalSources: indexed),
                seerConnected: appModel.seerService.hasRequestDestination
                    && appModel.seerService.hasRequestIdentity(for: item),
                releaseDate: item.releaseDate,
                hasDownloadActivity: item.hasRequestDownloadActivity == true
            ),
            isRequesting: isRequesting,
            actingName: appModel.activeSeerrRequestActingName,
            onRequest: onRequest,
            readiness: requestReadiness(item),
            seasonAvailability: seasonState?.availability,
            onOpenSeasonRequests: (supportsSeasonRequests ? onOpenSeasonRequests : nil)
                .map { handler in { handler(item) } }
        )
    }

    private func playTarget(for item: MediaItem) -> MediaItem? {
        guard item.discoverySources.isEmpty || item.locallyValidatedPlayableSource else { return nil }
        if let resolved = playTargets[item.id]?.value(for: resolutionKey(for: item)) {
            return resolved
        }
        switch item.kind {
        case .movie, .episode, .video:
            let target = bestLibraryItem(for: item)
            return target.hasPlayableLibraryTarget() ? target : nil
        default:
            return nil
        }
    }

    private func resolveLibraryPlayableTogether(for item: MediaItem) async -> Bool {
        guard (item.kind == .movie || item.kind == .episode), item.discoverySources.isEmpty else { return false }
        let key = resolutionKey(for: item)
        guard rootItems[item.id]?.value(for: key) == nil,
              playTargets[item.id]?.value(for: key) == nil else { return false }
        let target = bestLibraryItem(for: item)
        guard target.kind == item.kind, target.discoverySources.isEmpty,
              let accountID = target.sourceAccountID, !accountID.isEmpty,
              let provider = provider(for: target) else { return false }
        let response = try? await provider.item(id: target.id)
        guard !Task.isCancelled, resolutionKey(for: item) == key else { return true }
        if let response, response.id == target.id, response.kind == target.kind,
           response.discoverySources.isEmpty,
           response.selectedSourceAccountID == nil || response.selectedSourceAccountID == accountID,
           let playable = HeroDiscoveryPlaybackTarget.validatedHydration(response, original: item, selected: target),
           playable.sourceAccountID == accountID {
            let entry = HeroResolutionCacheEntry(key: key, item: playable)
            playTargets[item.id] = entry
            if playable.kind == .movie {
                rootItems[item.id] = entry
            } else {
                // An episode is the Play target; its parent still owns the hero title.
                await finishRootItem(for: item, target: target, key: key, provider: provider, response: response)
            }
        } else {
            // Count the unsuccessful or contradictory read as the root's first attempt.
            // Play still gets its own lookup; it doesn't wait for the root to recover.
            async let root: Void = finishRootItem(for: item, target: target, key: key, provider: provider, response: response)
            await resolvePlayTarget(for: item)
            await root
        }
        return true
    }

    private func resolveRootItem(for item: MediaItem) async {
        guard item.discoverySources.isEmpty || item.locallyValidatedPlayableSource else { return }
        let key = resolutionKey(for: item)
        guard rootItems[item.id]?.value(for: key) == nil else { return }
        let target = bestLibraryItem(for: item)
        guard target.discoverySources.isEmpty || target.locallyValidatedPlayableSource else { return }
        guard let provider = provider(for: target) else {
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: item)
            return
        }
        let response = try? await provider.item(id: target.id)
        await finishRootItem(for: item, target: target, key: key, provider: provider, response: response)
    }

    private func finishRootItem(
        for item: MediaItem, target: MediaItem, key: HeroPlaybackResolutionKey,
        provider: any MediaProvider, response: MediaItem?
    ) async {
        guard !Task.isCancelled,
              let hydrated = HeroDiscoveryPlaybackTarget.validatedHydration(
                response ?? target, original: item, selected: target
              ) else { return }
        if response != nil, hydrated.kind == .movie, hydrated.id == target.id,
           hydrated.sourceAccountID == target.sourceAccountID {
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: hydrated)
            return
        }
        let metadataID: String
        if (hydrated.kind == .episode || hydrated.kind == .season),
           let seriesID = hydrated.seriesID {
            metadataID = seriesID
        } else {
            metadataID = hydrated.id
        }

        do {
            var root = try await provider.item(id: metadataID)
            guard !Task.isCancelled, resolutionKey(for: item) == key else { return }
            if root.sourceAccountID == nil,
               let sourceAccountID = target.sourceAccountID {
                root = root.taggingSource(sourceAccountID)
            }
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: root)
        } catch {
            guard !Task.isCancelled else { return }
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: item)
        }
    }

    private func resolvePlayTarget(for item: MediaItem) async {
        guard item.discoverySources.isEmpty || item.locallyValidatedPlayableSource else { return }
        let key = resolutionKey(for: item)
        guard playTargets[item.id]?.value(for: key) == nil else { return }
        let selected = bestLibraryItem(for: item)
        guard selected.discoverySources.isEmpty || selected.locallyValidatedPlayableSource else { return }
        guard let provider = provider(for: selected) else { return }
        guard let projected = await HeroDiscoveryPlaybackTarget.resolve(
            original: item, selected: selected, provider: provider
        ), !Task.isCancelled else { return }
        playTargets[item.id] = HeroResolutionCacheEntry(key: key, item: projected)
    }

    private func bestLibraryItem(for item: MediaItem) -> MediaItem {
        PlaybackSourceSelection.bestPlayItem(
            item,
            accounts: appModel.accountsProviders.resolvedActiveAccounts,
            identitySources: appModel.identityIndex.identitySourcesProvider
        )
    }

    private var endHandlerOwnerID: String { "ios-home-carousel" }

    private func installTrailerEndHandler() {
        guard autoAdvance, isActive, items.count > 1 else {
            trailerController.clearEndHandler(ownerID: endHandlerOwnerID)
            return
        }
        trailerController.setEndHandler(ownerID: endHandlerOwnerID) {
            guard !pointerActivity.deferAdvanceIfPaused() else { return }
            page(forward: true, automatically: true)
        }
    }

    private func page(forward: Bool, automatically: Bool = false) {
        guard swipeTarget == nil, let target = adjacentItem(forward: forward) else { return }
        beginTransition(forward: forward, target: target, automatically: automatically)
    }

    private func adjacentItem(forward: Bool) -> MediaItem? {
        guard items.count > 1 else { return nil }
        let currentIndex = items.firstIndex {
            $0.id == selectedItemID
        } ?? 0
        let targetIndex = forward
            ? (currentIndex + 1) % items.count
            : (currentIndex - 1 + items.count) % items.count
        return items[targetIndex]
    }

    private func finishDrag(translation: CGSize, velocity: CGSize) {
        guard !transitionInProgress, let swipeTarget else { return }
        untouchedSlide.viewerActed()
        let projectedWidth = translation.width + (velocity.width * 0.15)
        let shouldCommit = abs(translation.width) >= stageWidth * 0.18
            || abs(projectedWidth) >= stageWidth * 0.28
        let forward = translation.width < 0
        guard isActive, abs(translation.width) > abs(translation.height) * 1.2,
              shouldCommit, let target = dragTargetItem, swipeTarget.forward == forward else {
            settlement = .returnToCurrent
            withAnimation(.easeOut(duration: 0.2)) {
                dragOffset = 0
            } completion: {
                self.swipeTarget = nil
                settlement = nil
            }
            return
        }
        beginTransition(
            forward: forward,
            releaseVelocity: velocity.width,
            target: target
        )
    }

    private func beginTransition(
        forward: Bool,
        releaseVelocity: CGFloat? = nil,
        target: MediaItem,
        automatically: Bool = false
    ) {
        guard isActive, !transitionInProgress else { return }
        swipeTarget = SwipeTarget(id: target.id, forward: forward)
        settlement = .advance
        HeroArtDiagnostics.emit(
            "slide BEGIN from=\(currentItem?.title ?? "?") to=\(target.title) "
            + "forward=\(forward) "
            + "fromResident=\(currentItem.map(backdropIsResident) ?? false) "
            + "toResident=\(backdropIsResident(target)) "
            + "trailerShowing=\(currentItem.map { trailerController.isShowing($0.id) } ?? false) "
            + "trailerPlaying=\(trailerController.isPlaying) "
            + "dragOffset=\(Int(dragOffset))"
        )
        let distance = max(stageWidth, 1)
        let currentProgress = min(abs(dragOffset) / distance, 1)
        let remainingProgress = max(1 - currentProgress, 0)
        let animation: Animation
        if let releaseVelocity {
            let velocityProgressPerSecond = abs(releaseVelocity) / distance
            let completionRate = max(velocityProgressPerSecond, 2.8)
            let duration = min(
                HomeHeroMotion.duration,
                max(0.01, remainingProgress / completionRate)
            )
            animation = .easeOut(duration: duration)
        } else {
            animation = HomeHeroMotion.slide
        }
        // Commit the swap on the animation's COMPLETION (not a fixed Task.sleep,
        // which raced the animation and produced a snap when it fired a hair
        // early/late). At completion the incoming image is exactly at rest, so the
        // hard swap to the idle backdrop is seamless — one fluid motion.
        withAnimation(animation) {
            dragOffset = forward ? -distance : distance
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selectedItemID = target.id
                untouchedSlide.arrive(at: target.id, automatically: automatically)
                dragOffset = 0
                swipeTarget = nil
                foregroundVisible = false
                settlement = nil
            }
            HeroArtDiagnostics.emit(
                "slide COMMIT now=\(target.title) "
                // The idle backdrop is a different view TYPE from the sliding one,
                // so it is built fresh here. A miss means it paints blank for a
                // moment at the very end of the transition.
                + "nowResident=\(backdropIsResident(target))"
            )
            withAnimation(HomeHeroMotion.reveal) {
                foregroundVisible = true
            }
        }
    }

    /// Current slide index, clamped. The warm helpers below both key off this.
    private var currentIndex: Int {
        items.firstIndex { $0.id == selectedItemID } ?? 0
    }

    /// Identity of the full-size artwork-warming job: the curated set plus the
    /// fronted slide. Including the set means a curation that folds new media in
    /// re-warms the new neighbours instead of leaving the first swipe onto them
    /// with only a 768px preview.
    private var heroArtworkWarmKey: String {
        items.map(\.id).joined(separator: "|") + "#" + (selectedItemID ?? "")
    }

    /// Small local identity for "is this the same title?", used only for keeping the
    /// viewer's slide seated across copy changes. Title + kind + year is enough to
    /// recognise a re-issued copy and deliberately public-API only.
    static func heroSeatIdentity(_ item: MediaItem) -> String {
        let title = (item.parentTitle ?? item.title).lowercased()
        let year = item.productionYear.map(String.init) ?? ""
        return "\(item.kind.rawValue)|\(title)|\(year)"
    }

    private func heroReferences(for item: MediaItem) -> [ArtworkReference] {
        let style: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        return HeroPresentation(
            item: item,
            artworkStyle: style,
            surface: .home
        ).artworkReferences(settings: artworkPolicy.settings, in: .home)
    }

    /// Decodes the full-size artwork for the slide on screen and its neighbours.
    ///
    /// The fronted slide is included deliberately. It used to be skipped on the
    /// theory that the view was already downloading it, but the carousel's own load
    /// is asynchronous — on device that is exactly what leaves the fronted slide
    /// showing its placeholder band for the first second after a relaunch (measured
    /// in device screenshots). It is warmed CONCURRENTLY with the neighbours, never
    /// serially ahead of them (the original serial version starved them), and
    /// `hasUsableCachedBackdrop` short-circuits immediately when the art is already
    /// on disk, so a warm launch costs nothing. Through the shared artwork limiter,
    /// so this queues behind visible work instead of competing with it.
    private func warmAdjacentArtwork() async {
        guard !items.isEmpty else { return }
        let targets = HeroArtworkWindow
            .indices(count: items.count, centeredAt: currentIndex)
            .map { items[$0] }
        guard !targets.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for target in targets {
                let references = heroReferences(for: target)
                guard !references.isEmpty else { continue }
                group.addTask(priority: .utility) {
                    for reference in references {
                        guard !Task.isCancelled else { return }
                        await ArtworkSession.warmLimiter.run {
                            guard !Task.isCancelled else { return }
                            _ = await ArtworkImageCache.shared.image(
                                for: reference,
                                variant: .heroBackdrop,
                                background: true
                            )
                        }
                        // One usable decode per slide is the whole job; the rest
                        // of the list is fallbacks for when that one is missing.
                        if HeroBackdropArtworkPolicy
                            .hasUsableCachedArtwork(for: [reference]) {
                            return
                        }
                    }
                }
            }
        }
    }

    /// Warms one lightweight 768px frame for every slide in the carousel.
    ///
    /// The reason a cold start used to make every early swipe wait: nothing
    /// touched a slide's artwork until that slide was selected, so the first few
    /// pages were always a network round trip. tvOS has warmed its whole set on
    /// load for a long time; this is the iPhone catching up. Small batches at
    /// utility priority, in likely paging order, so it never competes with the
    /// picture actually on screen — and `previewVariant` on the hero's image is
    /// what turns these into an instant frame rather than dead cache.
    private func warmHeroPreviews() async {
        guard items.count > 1 else { return }
        let ordered = HeroPreviewWarmOrder
            .indices(count: items.count, centeredAt: currentIndex)
            .map { items[$0] }
        let pending = ordered
            .map { (item: $0, references: heroReferences(for: $0)) }
            .filter { candidate in
                !candidate.references.isEmpty
                    && !HeroBackdropArtworkPolicy
                        .hasUsableCachedArtwork(for: candidate.references)
            }

        let batchSize = 4
        var start = 0
        while start < pending.count {
            guard !Task.isCancelled else { return }
            let end = min(start + batchSize, pending.count)
            await withTaskGroup(of: Void.self) { group in
                for candidate in pending[start..<end] {
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        await ArtworkSession.warmLimiter.run {
                            guard !Task.isCancelled else { return }
                            _ = await HeroBackdropArtworkPolicy
                                .warmFirstUsablePreview(for: candidate.references)
                        }
                    }
                }
            }
            start = end
        }
    }
}

/// Owns the only observation of Home overscroll distance. This confines each
/// finger-tracking update to the backdrop/scrim transforms rather than rebuilding
/// the carousel foreground, paging indicator, and every row in `PlozziOSHomeView`.
private struct PlozziOSPullResponsiveHomeBackdrop<Backdrop: View>: View {
    let model: PlozziOSHomeHeroPullModel
    let style: HeroArtworkStyle
    let heroHeight: CGFloat
    let zoomSource: MediaArtworkZoomSource
    var extendsArtwork: Bool = false
    var scrimHeightScale: CGFloat = 1
    @ViewBuilder let backdrop: (CGFloat) -> Backdrop

    var body: some View {
        // The image and its dissolve must share the window-wide bounds; masking
        // only the safe-area column cuts off artwork underneath side chrome.
        if style == .compactPortrait {
            // Sidebars use window coordinates. On phone those coordinates
            // include the navigation slide; the image must move with its title.
            composite
                .frame(maxWidth: .infinity)
                .frame(height: heroHeight)
                .ignoresSafeArea(.container, edges: .horizontal)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            PlozziOSFullWidthHeroStage(height: heroHeight) {
                composite
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var composite: some View {
        let pullDistance = model.distance
        let pullScale = 1 + (pullDistance / max(heroHeight, 1))
        let upwardScaleGrowth = (pullScale - 1) * heroHeight / 2
        let pullOffset = max(pullDistance - upwardScaleGrowth, 0)
            + (pullDistance > 0 ? 2 : 0)

        // ONE mask over the composited image + scrim, which is what tvOS does
        // (`.overlay(scrim).mask(dissolveMask)`) and what this app's own iOS
        // DETAIL hero does ("dissolve the whole stack ... the tvOS approach").
        //
        // Masking each layer separately is not the same operation: it fades the
        // image into the page background FIRST and then lays a separately-faded
        // scrim on top, so the scrim darkens a surface that is already part
        // background. The bottom of the hero came out greyer and flatter than
        // tvOS's, and no amount of re-tuning the gradients could close the gap,
        // because the compositing - not the curve - was what differed.
        return ZStack {
            // The backdrop's EXTRA travel only. The shared `-pullDistance` is
            // applied to the masked composite below, so the two still land at
            // -pullOffset and -pullDistance respectively.
            backdrop(pullScale)
                .scaleEffect(pullScale, anchor: .center)
                .offset(y: -(pullOffset - pullDistance))

            PlozziOSStationaryHeroScrim(
                style: style,
                height: heroHeight,
                extendsArtwork: extendsArtwork
            )
            .environment(\.heroScrimHeightScale, scrimHeightScale)
        }
        // Masked BEFORE the pull offset, exactly as tvOS masks before its recede
        // lift. Applied after, the mask sits in the fixed parent space: the hero
        // slid under a stationary fade, so pulling down exposed the page
        // background above the image and left a hard unfaded edge below.
        .mask {
            PlozziOSHeroFadeMask(
                extendsArtwork: extendsArtwork,
                upwardExtension: 0.20
            )
        }
        .offset(y: -pullDistance)
        // Match the full artwork under the side toolbar, not the narrower scroll column.
        .mediaArtworkZoomSource(zoomSource, cornerRadius: 0)
    }
}

struct PlozziOSHeroPagingControls: View {
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let itemCount: Int
    let isEnabled: Bool
    let onPage: (Bool) -> Void

    var body: some View {
        if isRunningOnMac, itemCount > 1 {
            HStack {
                pagingButton(forward: false)
                Spacer(minLength: 0)
                pagingButton(forward: true)
            }
            .padding(.horizontal, DesktopHomeHero.arrowInset)
            .disabled(!isEnabled)
        }
    }

    private func pagingButton(forward: Bool) -> some View {
        PlozziOSHeroPagingButton(forward: forward, action: { onPage(forward) })
            .frame(width: DesktopHomeHero.arrowSize.width, height: DesktopHomeHero.arrowSize.height)
    }
}

private struct PlozziOSHeroPagingButton: UIViewRepresentable {
    let forward: Bool
    let action: () -> Void

    func makeUIView(context: Context) -> PlozziOSHeroPagingUIButton {
        PlozziOSHeroPagingUIButton(frame: .zero)
    }

    func updateUIView(_ button: PlozziOSHeroPagingUIButton, context: Context) {
        button.forward = forward
        button.increasedContrast = context.environment.colorSchemeContrast == .increased
        button.boldText = context.environment.legibilityWeight == .bold
        button.reduceTransparency = context.environment.accessibilityReduceTransparency
        button.isEnabled = context.environment.isEnabled
        button.isAccessibilityElement = true
        button.accessibilityTraits = button.isEnabled ? .button : [.button, .notEnabled]
        button.onActivate = action
        button.accessibilityLabel = String( // l10n:content - UIKit requires resolved text, refreshed with the environment locale.
            localized: forward ? "Next" : "Previous",
            locale: context.environment.locale
        )
        button.accessibilityIdentifier = forward ? "home-hero-next" : "home-hero-previous"
        button.setNeedsUpdateConfiguration()
    }
}

final class PlozziOSHeroPagingUIButton: UIButton, UIGestureRecognizerDelegate {
    var forward = false
    var increasedContrast = false
    var boldText = false
    var reduceTransparency = false
    var onActivate: (() -> Void)?
    private var pointerInside = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        configuration = .plain()
        // iPad-on-Mac does not draw the system pointer highlight. Track real
        // hover events and let the native button configuration paint its state.
        isPointerInteractionEnabled = false
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged))
        hover.cancelsTouchesInView = false
        hover.delegate = self
        addGestureRecognizer(hover)
        addAction(UIAction { [weak self] _ in
            guard let self, self.isEnabled else { return }
            self.onActivate?()
        }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc func hoverChanged(_ recognizer: UIHoverGestureRecognizer) {
        let inside = recognizer.state == .began || recognizer.state == .changed
        guard pointerInside != inside else { return }
        pointerInside = inside
        setNeedsUpdateConfiguration()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer is UIHoverGestureRecognizer
    }

    override func updateConfiguration() {
        let emphasized = isEnabled && (pointerInside || isHighlighted || isFocused)
        var appearance = UIButton.Configuration.plain()
        appearance.image = UIImage(systemName: forward ? "chevron.compact.right" : "chevron.compact.left")
        appearance.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: 24, weight: boldText ? .semibold : .regular
        )
        appearance.baseForegroundColor = .white.withAlphaComponent(increasedContrast ? 1 : 0.6)
        appearance.contentInsets = .zero
        appearance.cornerStyle = .fixed
        appearance.background.cornerRadius = 10
        appearance.background.backgroundInsets = NSDirectionalEdgeInsets(
            top: 10, leading: 12, bottom: 10, trailing: 12
        )
        appearance.background.backgroundColor = emphasized
            ? UIColor(white: 0.15, alpha: increasedContrast || reduceTransparency ? 1 : 0.55)
            : .clear
        configuration = appearance
    }
}

private struct PlozziOSHorizontalHeroDragGesture:
    UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onChanged: (CGSize) -> Void
    let onEnded: (CGSize, CGSize) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(
        context: Context
    ) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.cancelsTouchesInView = false
        recognizer.allowedScrollTypesMask = .continuous
        return recognizer
    }

    func updateUIGestureRecognizer(
        _ recognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(
        _ recognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        let point = recognizer.translation(in: recognizer.view)
        let translation = CGSize(width: point.x, height: point.y)
        let velocityPoint = recognizer.velocity(in: recognizer.view)
        let velocity = CGSize(width: velocityPoint.x, height: velocityPoint.y)
        switch recognizer.state {
        case .began, .changed:
            onChanged(translation)
        case .ended:
            onEnded(translation, velocity)
        case .cancelled, .failed:
            onEnded(.zero, .zero)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private static let horizontalDominance: CGFloat = 1.35

        func gestureRecognizerShouldBegin(
            _ gestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return true
            }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x)
                > abs(velocity.y) * Self.horizontalDominance
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer:
                UIGestureRecognizer
        ) -> Bool {
            // A scrolling ancestor is the one recognizer this must NOT share with.
            //
            // `gestureRecognizerShouldBegin` already refuses anything that is not
            // decisively horizontal, but recognizing simultaneously meant the
            // scroll view kept its own pan as well — so a swipe that had passed
            // that test still scrolled the page under it by whatever vertical
            // component the finger carried. Almost no real swipe is perfectly
            // level, so this happened constantly.
            //
            // Excluding it makes the two mutually exclusive: a gesture this one
            // has claimed is a page turn and nothing else. Every other recognizer
            // still runs alongside, so taps and the system's edge gestures are
            // unaffected.
            !(otherGestureRecognizer.view is UIScrollView)
        }
    }
}

/// The slides on screen at once: the fronted one and its swipe target.
/// Equatable so the hero only reports a change when the pair
/// genuinely moves.
private struct PlozziOSHeroPinnedIDs: Equatable {
    let ids: Set<String>

    init(_ selected: String?, _ transitionTarget: String?) {
        ids = Set([selected, transitionTarget].compactMap { $0 })
    }
}

private struct PlozziOSHeroTimerID: Equatable {
    /// The countdown task calls `page(forward:)`, which reads the `items` captured
    /// when the task started — so it MUST restart when the set changes, or
    /// auto-advance would keep cycling a stale array and could never reach a
    /// newly admitted slide. The countdown itself is derived from `dwellStart`
    /// rather than accumulated inside the task, so a restart resumes it instead of
    /// resetting it: a curation folding new media in (see `HeroLiveMerge`) must
    /// not keep the carousel from ever advancing.
    let itemIDs: [String]
    let autoAdvance: Bool
    let seconds: Int
}

@MainActor
func plozziOSPollHeroSeasonRequests(
    interval: Duration = .seconds(20),
    refresh: () async -> Void,
    shouldContinue: () -> Bool
) async {
    while !Task.isCancelled {
        await refresh()
        guard !Task.isCancelled, shouldContinue() else { return }
        do {
            try await Task.sleep(for: interval)
        } catch {
            return
        }
    }
}

private struct PlozziOSFeaturedRow: View {
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let items: [MediaItem]
    let appModel: PlozziOSAppModel

    var body: some View {
        PlozziOSHomeRailLayout { rail(metrics: $0) }
    }

    private func rail(metrics: PlozzMetrics) -> some View {
        PlozziOSMediaSection(title: Text("Trending"), artworkInset: cardStyle == .framed ? metrics.cardInset : 0) {
            ScrollView(.horizontal) {
                LazyHStack(
                    alignment: .top,
                    spacing: PlozziOSMediaRailLayout.stackSpacing(
                        metrics: metrics,
                        cardStyle: cardStyle
                    )
                ) {
                    ForEach(items, id: \.stablePresentationID) { item in
                        PlozziOSHomeMediaCard(
                            item: item,
                            isLandscape: false,
                            provider: appModel.accountsProviders.primaryProvider
                        )
                        .frame(
                            width: metrics.cardSlotWidth(
                                for: .poster,
                                cardStyle: cardStyle
                            )
                        )
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .contentMargins(
                .horizontal,
                PlozziOSMediaRailLayout.artworkAlignedInset(
                    PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing),
                    metrics: metrics, cardStyle: cardStyle),
                for: .scrollContent
            )
            .plozziOSMediaRailClearance()
        }
        .environment(\.plozzCardCaptionView, .home)
    }
}

struct PlozziOSHomeRowSettingsRoute: Hashable {
    let rowID: HomeRowID
    let profile: ObjectIdentifier
    let choice: HomeRowChoice?
    let libraries: [AggregatedLibrary]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowID == rhs.rowID && lhs.profile == rhs.profile
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rowID)
        hasher.combine(profile)
    }
}

struct PlozziOSHomeRowSettingsDestination: View {
    let route: PlozziOSHomeRowSettingsRoute
    let appModel: PlozziOSAppModel

    static func choice(
        for id: HomeRowID, content: HomeViewModel.Content, visibility: HomeLibraryVisibility
    ) -> HomeRowChoice? {
        let catalog = HomeSectionCatalog(
            libraries: content.libraries,
            serverRows: content.serverRows.map(\.definition),
            recommendations: Dictionary(
                content.librarySections.map { ($0.library.key, $0.sections) },
                uniquingKeysWith: { first, _ in first }
            )
        )
        return catalog.availableChoices(in: visibility).first { $0.id == id }
            ?? content.sectionIssues.first { $0.id == id }?.choice
    }

    var body: some View {
        if route.profile == ObjectIdentifier(appModel.settings.homeVisibility),
           let choice = route.choice {
            HomeRowSettingsView(
                choice: choice, libraries: route.libraries,
                accounts: appModel.accountsProviders.resolvedActiveAccounts,
                visibility: appModel.settings.homeVisibility, spoilerSettings: appModel.settings.spoilers.settings
            )
            .environment(appModel.settings.cardStyle)
            .environment(appModel.settings.hero)
            .environment(appModel.settings.heroBackground)
            .environment(appModel.settings.libraryPresentation)
            .environment(\.homeRowEditAction, nil)
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "magnifyingglass")
        }
    }
}

private struct PlozziOSHomeSectionStatusRow: View {
    let issue: HomeSectionIssue
    let browseItem: MediaItem?
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let onCustomizeHome: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var isBrowsing = false

    var body: some View {
        PlozziOSMediaSection(
            title: issue.choice.localizedTitle.map(Text.init) ?? Text(verbatim: issue.choice.title),
            onSeeAll: browseItem.map { _ in { isBrowsing = true } }
        ) {
            HomeSectionStatusView(
                issue: issue, showsTitle: false, onCustomizeHome: onCustomizeHome,
                onDismissEmpty: { appModel.settings.homeVisibility.setEmptyHomeRowDismissed(true, id: issue.id) }
            ) {
                if issue.id.isUpcoming {
                    viewModel.upcoming.refreshRevision += 1
                } else {
                    Task { await viewModel.load(showLoadingState: false) }
                }
            }
            .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: sizeClass))
        }
        .disabled(issue.id.isUpcoming ? viewModel.upcoming.isLoading : viewModel.isRefreshing)
        .navigationDestination(isPresented: $isBrowsing) {
            if let item = browseItem {
                PlozziOSHomeCardDetail(
                    item: item,
                    fallbackProvider: item.sourceAccountID.flatMap {
                        appModel.accountsProviders.provider(forAccountID: $0)
                    }
                )
            }
        }
    }
}

private struct PlozziOSHomeRowFailure: View {
    let title: Text
    let error: AppError
    let viewModel: HomeViewModel
    var report: PlaybackDiagnosticReport? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        PlozziOSMediaSection(title: title) {
            MediaRowStatusContent(message: error.userMessage, symbol: "exclamationmark.triangle") {
                EmptyView()
            } actions: {
                ProfileUnlockButton(error)
                ContentFailureActions(report: report) {
                    Task { await viewModel.load(showLoadingState: false) }
                }
            }
            .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: sizeClass))
            .disabled(viewModel.isRefreshing)
        }
    }
}

struct PlozziOSHomeLibraryPresentationRow: View, Equatable {
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let choice: HomeRowChoice
    let row: HomeLibrarySectionGroup.Row
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let coordinator: FeaturedTrailerCoordinator
    let controller: HeroTrailerController
    let isActive: Bool
    @Binding var rowBrowser: HomeRowBrowseModel?
    @Binding var showingHomeCustomization: Bool

    private var presentation: HomePresentationRow {
        HomePresentationRow(choice: choice, source: .library(row))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // Bindings address the same owning Home state for this model/row identity.
        // Settings read inside body still invalidate through Observation/environment.
        lhs.choice == rhs.choice && lhs.row == rhs.row
            && lhs.appModel === rhs.appModel && lhs.viewModel === rhs.viewModel
            && lhs.coordinator === rhs.coordinator && lhs.controller === rhs.controller
            && lhs.isActive == rhs.isActive
    }

    private var onBrowse: (() -> Void)? {
        guard presentation.supportsBrowsing(
            loadedItemThreshold: isRunningOnMac ? PlozziOSMediaRailLayout.desktopBrowseThreshold : nil
        ) else { return nil }
        return { rowBrowser = viewModel.browseRow(presentation) }
    }

    var body: some View {
        let section = row.section
        if let issue = row.issue {
            PlozziOSHomeSectionStatusRow(
                issue: issue, browseItem: row.browseItem, appModel: appModel, viewModel: viewModel,
                onCustomizeHome: appModel.allowsHomeContentAccess && !appModel.managementRequiresParentalPIN
                    && !appModel.isOfflineMode ? { showingHomeCustomization = true } : nil
            )
        } else if let failure = row.failure {
            PlozziOSHomeRowFailure(
                title: section.displayName, error: failure, viewModel: viewModel
            )
        } else if row.isLoading && row.collectionCardStyle != .featured {
            PlozziOSHomeSkeletonRail(
                title: section.displayName,
                style: row.cardStyle == .landscape ? .landscape : .poster,
                showsCaption: appModel.settings.cardStyle.captions.showsLabels(in: .home)
            )
        } else if row.collectionCardStyle == .featured {
            PlozziOSFeaturedCollectionRail(
                title: section.displayName, items: section.items, isLoading: row.isLoading, browseItem: row.browseItem,
                appModel: appModel, scope: ObjectIdentifier(viewModel),
                coordinator: coordinator, controller: controller, isActive: isActive, onBrowse: onBrowse
            )
        } else {
            PlozziOSHomeMediaRail(
                title: section.displayName, items: section.items,
                style: row.cardStyle == .landscape ? .landscape : .poster,
                appModel: appModel, usesPersonalVideoLayout: row.usesPersonalVideoLayout,
                browseItem: row.browseItem, onBrowse: onBrowse,
                onNavigationInteraction: viewModel.noteHomeNavigationInteraction
            )
        }
    }
}

struct PlozziOSHomeRowView: View {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var artworkStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let row: HomeRow
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let watchlistIntentRevision: Int
    let watchlistLoadingPlaceholderCount: Int
    let onBrowse: (() -> Void)?

    private var cardStyle: PosterCardView.Style {
        if row.kind == .continueWatching {
            return appModel.settings.homeVisibility.continueWatchingLayout.cardStyle
        }
        if row.kind == .libraries { return row.layoutOverride == .poster ? .poster : .landscape }
        return row.style == .landscape ? .landscape : .poster
    }

    private var refreshStatus: MediaRowRefreshStatus? {
        guard row.kind == .continueWatching else { return nil }
        return .init(
            isRefreshing: viewModel.isRefreshingContinueWatching,
            failure: viewModel.rowFailures[.continueWatching],
            report: viewModel.continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library),
            onRetry: { Task { await viewModel.load(showLoadingState: false) } }
        )
    }

    var body: some View {
        Group {
            if let failure = row.failure, row.items.isEmpty, row.libraries.isEmpty {
                PlozziOSHomeRowFailure(
                    title: row.displayName, error: failure, viewModel: viewModel,
                    report: row.kind == .continueWatching
                        ? viewModel.continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library) : nil
                )
            } else if row.kind == .libraries, row.loadingPlaceholderCount == 0 {
                PlozziOSMediaSection(title: row.displayName) {
                    PlozziOSRailViewport { viewport in libraryRow(viewport: viewport) }
                }
            } else if row.items.isEmpty {
                // A row that exists but hasn't resolved its items yet: show the
                // placeholder rail rather than a title over empty space. Same
                // geometry as the real rail, so the cards swap in without the
                // page shifting.
                PlozziOSHomeSkeletonRail(
                    title: row.displayName,
                    style: cardStyle,
                    cardCount: row.loadingPlaceholderCount > 0 ? row.loadingPlaceholderCount : 8,
                    showsCaption: row.kind == .libraries
                        ? appModel.settings.cardStyle.captions.showsLabels(in: .homeLibraries)
                        : appModel.settings.cardStyle.captions.showsLabels(
                            in: .home,
                            hasArtworkTitle: row.kind == .continueWatching
                                && appModel.settings.homeVisibility.continueWatchingUsesSeriesArtwork,
                            isContinueWatching: row.kind == .continueWatching
                        ),
                    showsSeriesArtwork: row.kind == .continueWatching
                        && appModel.settings.homeVisibility.continueWatchingUsesSeriesArtwork,
                    isLibraryRow: row.kind == .libraries,
                    isContinueWatching: row.kind == .continueWatching
                )
            } else {
                PlozziOSHomeMediaRail(
                    title: row.displayName,
                    items: row.items,
                    style: cardStyle,
                    appModel: appModel,
                    usesPersonalVideoLayout: row.kind == .recentlyAdded && row.layoutOverride == nil,
                    interaction: row.playsOnSelect(
                        continueWatchingAction: appModel.settings.homeVisibility.continueWatchingAction
                    ) ? .play : .openDetail,
                    showsResumeChip: row.kind == .continueWatching,
                    prefetchesArtwork: row.kind == .continueWatching,
                    pendingRemovalIDs: row.pendingRemovalIDs(handler: appModel.mediaItemActionHandler, revision: watchlistIntentRevision),
                    loadingPlaceholderCount: row.kind == .watchlist
                        ? watchlistLoadingPlaceholderCount
                        : 0,
                    // Continue Watching identifies cards by show art + logo unless
                    // the user has turned that off in Customize Home.
                    showsSeriesArtwork: row.kind == .continueWatching
                        && appModel.settings.homeVisibility.continueWatchingUsesSeriesArtwork,
                    onBrowse: row.items.isEmpty ? nil : onBrowse,
                    onNavigationInteraction:
                        viewModel.noteHomeNavigationInteraction
                )
                .environment(\.plozzArtworkArea, row.kind == .continueWatching ? .continueWatching : .homeRows)
            }
        }
        .environment(\.mediaRowRefreshStatus, refreshStatus)
    }

    private func libraryRow(viewport: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: PlozziOSMediaRailLayout.visibleGap(metrics: metrics)) {
                ForEach(row.libraries) { library in
                    // Still gated on the account having a live provider; the route
                    // resolves it again at push time so this row holds no reference.
                    if appModel.accountsProviders.provider(
                        forAccountID: library.accountID
                    ) != nil {
                        // Value-based: the stack builds the grid once per push, so
                        // a Home re-render cannot remount it under the user.
                        NavigationLink(
                            value: PlozziOSLibraryRoute(
                                library: library.library,
                                accountID: library.accountID
                            )
                        ) {
                            PlozziOSHomeLibraryCard(
                                library: library,
                                artworkSource: viewModel.libraryArtworkSource(for: library),
                                width: PlozziOSMediaLayout.libraryWidth(
                                    in: viewport, metrics: metrics, sizeClass: horizontalSizeClass, cardStyle: artworkStyle,
                                    isPoster: cardStyle == .poster
                                ), isPoster: cardStyle == .poster
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        }
        .contentMargins(
            .horizontal,
            PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
                - (metrics.usesDesktopSizing && artworkStyle == .framed ? metrics.cardInset : 0),
            for: .scrollContent
        )
        .plozziOSMediaRailClearance()
    }

}

private struct PlozziOSFeaturedCollectionRail: View {
    let title: Text
    let items: [MediaItem]
    let isLoading: Bool
    var browseItem: MediaItem?
    var pendingRemovalIDs: Set<String> = []
    let appModel: PlozziOSAppModel
    let scope: ObjectIdentifier
    let coordinator: FeaturedTrailerCoordinator
    let controller: HeroTrailerController
    let isActive: Bool
    let onBrowse: (() -> Void)?
    @State private var selection: MediaItem?
    @State private var artworkSelection: PlozziOSArtworkItemRoute?

    var body: some View {
        FeaturedMediaRow(
            title: title, items: items, scope: scope,
            coordinator: coordinator, controller: controller,
            settings: appModel.settings.heroBackground.settings,
            resolver: appModel.heroTrailerResolver(),
            isActive: isActive && selection == nil && artworkSelection == nil,
            spoilers: appModel.settings.spoilers.settings,
            pendingRemovalIDs: pendingRemovalIDs,
            onSeeAll: browseItem.map { item in { selection = item } },
            onSelect: { selection = $0 }
        )
        .artworkNavigation { artworkSelection = .init(item: $0, source: $1) }
        .browsingRow(onBrowse)
        .loading(isLoading)
        .navigationDestination(item: $artworkSelection) { route in
            PlozziOSHomeCardDetail(
                item: route.item,
                fallbackProvider: route.item.sourceAccountID.flatMap {
                    appModel.accountsProviders.provider(forAccountID: $0)
                }
            )
            .mediaArtworkZoomDestination(route.source)
        }
        .navigationDestination(item: $selection) { item in
            PlozziOSHomeCardDetail(
                item: item,
                fallbackProvider: item.sourceAccountID.flatMap {
                    appModel.accountsProviders.provider(forAccountID: $0)
                }
            )
        }
    }
}

struct PlozziOSHomeMediaRail: View {
    #if DEBUG
    static var artworkPrefetchSourceBuildCount = 0
    #endif
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale

    let title: Text
    let items: [MediaItem]
    let style: PosterCardView.Style
    let appModel: PlozziOSAppModel
    var usesPersonalVideoLayout = false
    /// What pressing a card does. Declared by the caller rather than inferred
    /// from the card's shape — a landscape rail is a presentation choice, not a
    /// promise that the row is Continue Watching.
    var interaction: PlozziOSRailInteraction = .openDetail
    var showsResumeChip: Bool = false
    /// Continue Watching opts in because its backdrop + logo composition costs
    /// more than an ordinary card. Keeping this scoped avoids warming every Home
    /// rail at launch when per-library rows are enabled.
    var prefetchesArtwork: Bool = false
    var pendingRemovalIDs: Set<String> = []
    var loadingPlaceholderCount = 0
    /// Identify each card by its show — artwork plus logo — instead of by the
    /// item's own thumbnail.
    var showsSeriesArtwork: Bool = false
    var liveChannels: [HomeLiveTVChannel] = []
    var browseItem: MediaItem? = nil
    var onBrowse: (() -> Void)? = nil
    var onNavigationInteraction: () -> Void = {}
    var onLoadMore: (@MainActor () async -> Void)?
    @State private var prefetchedIDs: Set<String> = []
    @State private var prefetchedPreviewIDs: Set<String> = []
    @State private var lastArtworkPrefetchIndex: Int?
    @State private var artworkPrefetchDirection = 1
    @State private var artworkPrefetchTasks = PlozziOSArtworkPrefetchTasks()
    @State private var seriesArtworkPrefetch = ArtworkPrefetchWindow()

    var body: some View {
        PlozziOSHomeRailLayout(isContinueWatching: showsResumeChip && style == .landscape) { rail(metrics: $0) }
    }

    private func rail(metrics: PlozzMetrics) -> some View {
        let revisit = PlozziOSDetailArtworkRevisit(
            scope: appModel.detailArtworkScopeID,
            language: locale.identifier,
            style: horizontalSizeClass == .compact ? .compactPortrait : .landscape,
            policy: ArtworkPresentationPolicy(
                area: .details, settings: appModel.settings.cardStyle.artwork,
                providers: appModel.metadataProviderSettingsModel.settings, logoLanguage: locale.identifier
            )
        )
        return PlozziOSMediaSection(
            title: title, artworkInset: cardStyle == .framed ? metrics.cardInset : 0,
            reservesBrowseSpace: true, onBrowse: onBrowse
        ) {
            if browseItem != nil && items.isEmpty && loadingPlaceholderCount == 0 {
                Text("No titles in this collection.")
                    .plozzForeground(.secondary)
                    .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass))
            }
            PlozziOSMediaRailScroll(
                onLoadMore: onLoadMore,
                trailingPlaceholderWidth: CGFloat(loadingPlaceholderCount) * (
                    metrics.cardSlotWidth(
                        for: style, cardStyle: cardStyle, showsSeriesArtwork: showsSeriesArtwork
                    ) + PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
                ),
                onNavigationInteraction: onNavigationInteraction
            ) {
                ForEach(MediaRowView.presentationElements(
                    items: items,
                    loadingPlaceholderCount: loadingPlaceholderCount
                )) { element in
                    switch element {
                    case .item(let item):
                        let itemStyle: PosterCardView.Style = usesPersonalVideoLayout && item.isPersonalVideo ? .landscape : style
                        PlozziOSHomeMediaCard(
                            item: item,
                            isLandscape: itemStyle == .landscape,
                            interaction: interaction,
                            showsResumeChip: showsResumeChip,
                            showsSeriesArtwork: showsSeriesArtwork,
                            isPendingRemoval: pendingRemovalIDs.contains(
                                item.stablePresentationID
                            ),
                            provider: provider(for: item),
                            revisit: revisit
                        )
                        .frame(
                            width: metrics.cardSlotWidth(
                                // A personal video can use wide artwork within a mixed poster row.
                                // Keep the row's pitch even when the item's aspect changes.
                                for: metrics.alignsHomeRails ? style : itemStyle,
                                cardStyle: cardStyle,
                                showsSeriesArtwork: showsSeriesArtwork
                            )
                        )
                        .onAppear {
                            if prefetchesArtwork {
                                prefetchArtwork(around: item)
                            }
                        }
                    case .loadingPlaceholder:
                        PlozziOSPosterCard(
                            item: nil,
                            style: style,
                            showsSeriesArtwork: showsSeriesArtwork,
                            reservesSubtitleSpace: style == .poster || showsSeriesArtwork
                        )
                        .frame(
                            width: metrics.cardSlotWidth(
                                for: style,
                                cardStyle: cardStyle,
                                showsSeriesArtwork: showsSeriesArtwork
                            )
                        )
                    }
                }
                ForEach(liveChannels) { channel in
                    HomeLiveTVCard(
                        channel: channel,
                        width: style == .poster ? metrics.posterWidth : metrics.landscapeWidth, isPoster: style == .poster
                    )
                    .padding(.horizontal, cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin)
                }
            }
        }
        .task(id: artworkPrefetchIdentity) {
            resetArtworkPrefetch()
            guard prefetchesArtwork else { return }
            if let first = MediaRowView.uniqued(items).first {
                prefetchArtwork(around: first)
            }
        }
        .onDisappear {
            artworkPrefetchTasks.cancelAll()
            seriesArtworkPrefetch.cancelAll()
        }
        .environment(\.plozzCardCaptionView, .home)
        .environment(\.continueWatchingLogoScope, detailLogoScope)
        .environment(\.plozzCardCaptionSettings, appModel.settings.cardStyle.captions)
        .environment(\.plozzArtworkSettings, appModel.settings.cardStyle.artwork)
        .environment(\.plozzArtworkProviders, appModel.metadataProviderSettingsModel.settings)
    }

    private func provider(for item: MediaItem) -> (any MediaProvider)? {
        if let accountID = item.sourceAccountID {
            return appModel.accountsProviders.provider(forAccountID: accountID)
        }
        return appModel.accountsProviders.primaryProvider
    }

    private var artworkPrefetchIdentity: PlozziOSArtworkPrefetchIdentity? {
        guard prefetchesArtwork else { return nil }
        // Only a changed *row* should cancel and restart the prefetch. Comparing
        // whole `MediaItem`s restarted it on every progress/played-state publication,
        // so a silent fold or a return from playback cancelled the artwork that was
        // about to be swiped to. Per-card `.onAppear` still fills late enrichment.
        return PlozziOSArtworkPrefetchIdentity(
            itemIDs: items.map(\.stablePresentationID),
            logoScope: detailLogoScope, language: locale.identifier,
            isPortrait: style == .poster,
            showsSeriesArtwork: showsSeriesArtwork,
            spoilers: appModel.settings.spoilers.settings,
            artwork: appModel.settings.cardStyle.artwork,
            providers: appModel.metadataProviderSettingsModel.settings
        )
    }

    private func resetArtworkPrefetch() {
        artworkPrefetchTasks.cancelAll()
        seriesArtworkPrefetch.cancelAll()
        prefetchedIDs.removeAll(keepingCapacity: true)
        prefetchedPreviewIDs.removeAll(keepingCapacity: true)
        lastArtworkPrefetchIndex = nil
        artworkPrefetchDirection = 1
    }

    private var detailLogoScope: String? {
        prefetchesArtwork && showsSeriesArtwork && style == .landscape ? appModel.detailArtworkScopeID : nil
    }

    /// Mirrors tvOS rail look-ahead. UIKit's lazy stack only creates nearby cards;
    /// this warms the next window before touch scrolling realizes those views.
    private func prefetchArtwork(around item: MediaItem) {
        let items = MediaRowView.uniqued(self.items)
        guard let index = items.firstIndex(where: {
            $0.stablePresentationID == item.stablePresentationID
        }) else {
            return
        }
        let direction = MediaRowPrefetchWindow.direction(
            from: lastArtworkPrefetchIndex,
            to: index,
            fallback: artworkPrefetchDirection
        )
        if direction != artworkPrefetchDirection {
            artworkPrefetchTasks.cancelAll()
            prefetchedIDs.removeAll(keepingCapacity: true)
            prefetchedPreviewIDs.removeAll(keepingCapacity: true)
        }
        artworkPrefetchDirection = direction
        lastArtworkPrefetchIndex = index

        let variant: ArtworkImageVariant = style == .poster
            ? .posterCard
            : .landscapeCard
        let fullIndices = MediaRowPrefetchWindow.indices(
            from: index,
            direction: direction,
            count: items.count,
            lookahead: MediaRowPrefetchWindow.fullArtworkLookahead
        )
        if showsSeriesArtwork {
            let scope = detailLogoScope
            seriesArtworkPrefetch.update(fullIndices.map {
                let source = seriesArtworkSource(for: items[$0])
                return .init(id: source.identity) { await source.prepare(detailLogoScope: scope) }
            })
            return
        }
        for candidateIndex in fullIndices {
            let candidate = items[candidateIndex]
            let candidates = MediaArtworkPrefetchPolicy.candidates(
                for: candidate,
                style: style,
                spoilerSettings: appModel.settings.spoilers.settings,
                showsSeriesArtwork: showsSeriesArtwork, policy: artworkPolicy
            )
            if style == .poster,
               let preview = candidates.first,
               MediaArtworkPrefetchPolicy.claimPreview(
                   for: candidate.stablePresentationID,
                   prefetchedIDs: &prefetchedPreviewIDs,
                   isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(
                       from: variant, for: preview
                   )
               ) {
                trackPrefetch(preview, variant: .posterPreview)
            }
            if prefetchedIDs.insert(candidate.stablePresentationID).inserted {
                for url in candidates.prefix(2) {
                    trackPrefetch(url, variant: variant)
                }
            }
        }

        guard style == .poster else { return }
        let near = Set(fullIndices)
        for candidateIndex in MediaRowPrefetchWindow.indices(
            from: index,
            direction: direction,
            count: items.count,
            lookahead: MediaRowPrefetchWindow.previewArtworkLookahead
        ) where !near.contains(candidateIndex) {
            let candidate = items[candidateIndex]
            guard let preview = MediaArtworkPrefetchPolicy.candidates(
                      for: candidate,
                      style: style,
                      spoilerSettings: appModel.settings.spoilers.settings,
                      showsSeriesArtwork: showsSeriesArtwork, policy: artworkPolicy
                  ).first,
                  MediaArtworkPrefetchPolicy.claimPreview(
                      for: candidate.stablePresentationID,
                      prefetchedIDs: &prefetchedPreviewIDs,
                      isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(
                          from: .posterCard, for: preview
                      )
                  )
            else { continue }
            trackPrefetch(preview, variant: .posterPreview)
        }
    }

    private func seriesArtworkSource(for item: MediaItem) -> ContinueWatchingArtworkSource {
        #if DEBUG
        Self.artworkPrefetchSourceBuildCount += 1
        #endif
        return ContinueWatchingArtworkSource(
            item: item, style: style,
            policy: .init(
                area: .continueWatching,
                settings: appModel.settings.cardStyle.artwork,
                providers: appModel.metadataProviderSettingsModel.settings,
                logoLanguage: locale.identifier
            )
        )
    }

    private func trackPrefetch(
        _ url: URL,
        variant: ArtworkImageVariant
    ) {
        if let task = ArtworkImageCache.shared.prefetch(url, variant: variant) {
            artworkPrefetchTasks.track(task)
        }
    }
}

private struct PlozziOSArtworkPrefetchIdentity: Equatable {
    let itemIDs: [String]
    let logoScope: String?
    let language: String
    let isPortrait: Bool
    let showsSeriesArtwork: Bool
    let spoilers: SpoilerSettings
    let artwork: ArtworkSettings
    let providers: MetadataProviderSettings
}

private final class PlozziOSArtworkPrefetchTasks {
    private var tasks: [Task<Void, Never>] = []

    func track(_ task: Task<Void, Never>) {
        tasks.append(task)
    }

    func cancelAll() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll(keepingCapacity: true)
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }
}

/// Only directly playable cards depend on the page's changing Play handler.
private struct PlozziOSHomePlayButton<Label: View, Fallback: View>: View {
    @Environment(\.plozziOSRailPlay) private var railPlay
    let playItem: () -> MediaItem
    @ViewBuilder let label: () -> Label
    @ViewBuilder let fallback: () -> Fallback

    var body: some View {
        if let railPlay {
            Button { railPlay(playItem()) } label: { label() }
                .buttonStyle(.plain)
        } else {
            fallback()
        }
    }
}

struct PlozziOSRowBrowser: View {
    let browser: HomeRowBrowseModel
    let appModel: PlozziOSAppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac

    var body: some View {
        let density = appModel.settings.density.density
        HomeRowBrowseView(
            model: browser,
            columns: browser.style == .landscape
                ? density.iOSLandscapeGridColumns(horizontalSizeClass: horizontalSizeClass, isRunningOnMac: isRunningOnMac)
                : density.iOSPosterGridColumns(horizontalSizeClass: horizontalSizeClass, isRunningOnMac: isRunningOnMac)
        ) { item in
            PlozziOSHomeMediaCard(
                item: item, isLandscape: browser.style == .landscape,
                provider: item.sourceAccountID.flatMap { appModel.accountsProviders.provider(forAccountID: $0) }
            )
        }
        .environment(\.plozzMetrics, PlozziOSMediaLayout.metrics(
            density: density, dynamicTypeSize: dynamicTypeSize, isRunningOnMac: isRunningOnMac
        ))
    }
}

struct PlozziOSHomeMediaCard: View {
    #if DEBUG
    static var routingResolutionCount = 0
    #endif
    @Environment(PlozziOSAppModel.self) private var appModel
    let item: MediaItem
    let isLandscape: Bool
    var interaction: PlozziOSRailInteraction = .openDetail
    var showsResumeChip: Bool = false
    var showsSeriesArtwork: Bool = false
    var isPendingRemoval: Bool = false
    let provider: (any MediaProvider)?
    var revisit: PlozziOSDetailArtworkRevisit? = nil
    var body: some View {
        if interaction == .play && item.isPlayableNow {
            PlozziOSHomePlayButton {
                Self.resolvedItem(item, appModel: appModel, playsDirectly: true)
            } label: {
                card
            } fallback: {
                detailLink
            }
        } else {
            detailLink
        }
    }

    @ViewBuilder private var detailLink: some View {
        if provider != nil || !appModel.accountsProviders.resolvedActiveAccounts.isEmpty {
            MediaArtworkZoomLink(id: item.stablePresentationID) {
                HomeRailDetailDestination(item: item, provider: provider)
            } label: {
                card
            }
            .buttonStyle(.plain)
            .task(id: revisit, priority: .utility) {
                guard !Task.isCancelled, let revisit,
                      let resources = appModel.detailRevisitResources(for: revisit.scope) else { return }
                await revisit.prepare(for: item, snapshots: resources.snapshots, replay: resources.replay)
            }
        } else {
            card
        }
    }

    static func resolvedItem(
        _ item: MediaItem, appModel: PlozziOSAppModel, playsDirectly: Bool
    ) -> MediaItem {
        #if DEBUG
        Self.routingResolutionCount += 1
        #endif
        let accounts = appModel.accountsProviders.resolvedActiveAccounts
        let identitySources = appModel.identityIndex.identitySourcesProvider
        return playsDirectly
            ? PlaybackSourceSelection.bestPlayItem(item, accounts: accounts, identitySources: identitySources)
            : PlaybackSourceSelection.bestDetailItem(item, accounts: accounts, identitySources: identitySources)
    }

    @ViewBuilder
    private var card: some View {
        PlozziOSPosterCard(
            item: item,
            style: isLandscape ? .landscape : .poster,
            showsSeriesArtwork: showsSeriesArtwork,
            // Home rails can surface unwatched episodes (Continue Watching's
            // next-up entries, Recently Added), so they have to honour spoiler
            // protection. They were passing nothing at all, which meant the
            // defaulted `.default` — protection off — no matter what the profile
            // had chosen. That went unnoticed while every rail showed the episode
            // thumbnail regardless; it stops being invisible the moment the
            // artwork toggle below is turned off and the row hands itself back to
            // these settings.
            spoilerSettings: appModel.settings.spoilers.settings,
            reservesSubtitleSpace: !isLandscape || showsSeriesArtwork,
            // The chip is requested explicitly rather than riding an implicit
            // "landscape means playable" rule, so presentation and behaviour stay
            // independently controlled.
            showsResumeChip: item.kind != .collection && (showsResumeChip || (isLandscape && !item.isPersonalVideo) || interaction == .play),
            downloadState: appModel.downloads.cachedRecord(forSelectedVersionOf: item)?.badgeState,
            // No visible "…" while browsing: the actions people actually reach for
            // live on the detail page, which is far more discoverable than a tiny
            // glyph on artwork. Press-and-hold still opens the menu here. The
            // episode cards on a show's page keep their explicit menu, where the
            // per-episode actions have nowhere else to live.
            showsActionsMenu: false,
            isPendingRemoval: isPendingRemoval
        )
    }
}

private struct HomeRailDetailDestination: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let item: MediaItem
    let provider: (any MediaProvider)?

    var body: some View {
        PlozziOSHomeCardDetail(item: item, fallbackProvider: provider)
            .environment(\.plozzMetrics, PlozziOSMediaLayout.metrics(
                density: appModel.settings.density.density, dynamicTypeSize: dynamicTypeSize,
                isRunningOnMac: isRunningOnMac))
            .environment(\.plozzCardCaptionView, .related)
    }
}

private struct PlozziOSHomeCardDetail: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let item: MediaItem
    let fallbackProvider: (any MediaProvider)?

    var body: some View {
        // NavigationLink constructs its destination value while browsing. Keep
        // source resolution in the destination's body, after it is activated.
        let target = PlozziOSHomeMediaCard.resolvedItem(item, appModel: appModel, playsDirectly: false)
        if let provider = appModel.provider(for: target) ?? fallbackProvider {
            PlozziOSItemDetailView(
                appModel: appModel, provider: provider, item: target, seerService: appModel.seerService
            )
        } else {
            ContentUnavailableView(
                "Server unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("This title's server is no longer connected.")
            )
        }
    }
}

struct PlozziOSHomeLibraryCard: View {
    @ScaledMetric(relativeTo: .headline) private var providerBadgeSize: CGFloat = 24
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzCardCaptionSettings) private var captions
    let library: AggregatedLibrary?
    let artworkSource: LibraryArtworkSource?
    let width: CGFloat
    var isPoster = false

    var body: some View {
        Group {
            if let library {
                card
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(library.library.displayName)
                    .accessibilityValue(Text(library.serverName))
            } else {
                card.shimmering().accessibilityHidden(true)
            }
        }
    }

    private var card: some View {
        Group {
            if cardStyle == .framed {
                content
                    .plozzFramedMediaCard(
                        innerCornerRadius: metrics.landscapeArtworkCornerRadius
                    )
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            } else {
                content
            }
        }
    }

    private var content: some View {
        VStack(
            alignment: .leading,
            spacing: metrics.landscapeCaptionTopSpacing
        ) {
            Group {
                if let library {
                    LibraryCardArtwork(library: library, source: artworkSource)
                } else {
                    Rectangle().fill(palette.fill)
                }
            }
            .frame(width: width, height: width * (isPoster ? 1.5 : 0.6))
            .clipShape(
                RoundedRectangle(
                    cornerRadius: metrics.landscapeArtworkCornerRadius,
                    style: .continuous
                )
            )
            .plozzMediaEdge(
                cornerRadius: metrics.landscapeArtworkCornerRadius
            )

            if captions.showsLabels(in: .homeLibraries) {
                caption
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private var caption: some View {
        HStack(spacing: 8) {
            if let library {
                ProviderBrandMark(
                    provider: library.providerKind, size: providerBadgeSize,
                    mediaShareTransport: library.transportKind
                )
                .accessibilityHidden(true)
            } else {
                Circle().fill(palette.fill).frame(width: providerBadgeSize, height: providerBadgeSize)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: library?.library.title ?? " ")
                    .font(.headline)
                    .lineLimit(1)
                    .overlay(alignment: .leading) {
                        if library == nil { Capsule().fill(palette.fill).frame(width: width * 0.6, height: 8) }
                    }
                Text(verbatim: library?.serverName ?? " ")
                    .font(.caption)
                    .plozzForeground(.secondary)
                    .lineLimit(1)
                    .overlay(alignment: .leading) {
                        if library == nil { Capsule().fill(palette.fill).frame(width: width * 0.4, height: 6) }
                    }
            }
        }
        .padding(.trailing, metrics.landscapeCaptionHorizontalInset)
        .padding(
            .bottom,
            cardStyle == .framed ? metrics.landscapeCaptionInset : 0
        )
    }
}

/// Performs the capture rig's screen requests on iOS. A zero-size leaf for the
/// same reason as the tvOS `ScreenshotRouter`: reading the request in the Home
/// body would subscribe the whole page to it, so every request would rebuild it.
///
/// Each request is resolved by *searching the real library* for the named title
/// and driving the same navigation a tap drives — the item/person navigators the
/// enclosing stack installs, and the player this view's owner presents — so the
/// captured screen is the one a person would reach, only reached by name.
/// Performs the capture rig's screen requests on iOS. A zero-size leaf placed in
/// the tab shell's background — OUTSIDE every navigation stack — because a router
/// mounted on the Home screen had its `.task` cancelled the instant the first
/// pushed page covered it, and every request after the first was then consumed
/// without ever being acked. It reaches the pushes and the player through the
/// seams each screen registers on the director.
///
/// Each request is resolved by *searching the real library* for the named title
/// and driving the same navigation a tap drives, so the captured screen is the
/// one a person would reach, only reached by name.
struct PlozziOSScreenshotRouter: View {
    let appModel: PlozziOSAppModel

    private var director: PlozziOSScreenshotDirector { appModel.screenshotDirector }
    private var accounts: [ResolvedAccount] { appModel.accountsProviders.resolvedActiveAccounts }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: director.request) { await perform() }
    }

    private func perform() async {
        guard let request = director.request else { return }
        // Clearing before the work started changed this `.task(id:)`'s identity
        // and cancelled the burst mid-flight. Hold the request until the screen
        // (and any capture) has actually finished.
        let outcome = await reach(request)
        director.request = nil
        director.finish(outcome)
    }

    /// Reaches the requested screen and answers with what the capture script
    /// should see in the ack. Returns text rather than an enum so a probe can
    /// answer with the titles it found; every other request answers `ok` or
    /// `notFound`.
    private func reach(_ request: PlozziOSScreenshotDirector.Request) async -> String {
        switch request {
        case .home:
            await popToRoot()

        case let .detail(title):
            guard let item = await find(title) else { return notFound }
            await popToRoot()
            let checkpoint = director.arrivalCheckpoint()
            director.navigateToItem?(item)
            await director.awaitArrival(after: checkpoint)

        case let .person(title, name):
            guard let item = await find(title) else { return notFound }
            // The cast list belongs to the detail page's fetch, so read the person
            // off the item's own credits rather than waiting on a page to render
            // one. The person page is self-contained, so it is pushed straight onto
            // the root — no detail page underneath it to reach it through.
            guard let person = await person(named: name, in: item) else { return notFound }
            await popToRoot()
            let checkpoint = director.arrivalCheckpoint()
            director.navigateToPerson?(person, item.sourceAccountID)
            await director.awaitArrival(after: checkpoint)

        case let .library(name):
            guard let route = await library(named: name) else { return notFound }
            await popToRoot()
            let checkpoint = director.arrivalCheckpoint()
            director.navigateToLibrary?(route)
            await director.awaitArrival(after: checkpoint)

        case let .play(title, seconds, pause):
            guard let item = await find(title) else { return notFound }
            await popToRoot()
            // Starting partway in is what puts real progress in the scrubber and
            // real artwork behind the overlay — a shot taken at 0:00 is a black
            // frame under a full-width empty bar.
            PlozziOSScreenshotSeed.pausesPlayback = pause
            PlozziOSScreenshotSeed.pendingPlayerSeek = pause ? seconds : nil
            director.startPlayback?(item, seconds)

        case let .burstFirst(index, frames, fps):
            guard let item = director.detailItemAt?(index)
                    ?? (index == 0 ? director.firstDetailItem?() : nil)
                    ?? (index == 0 ? director.firstHomeItem?() : nil)
            else { return notFound }
            await popToRoot()
            return await director.captureDetailEntryBurst(
                item: item, frames: frames, fps: fps
            ) {
                director.navigateToItem?(item)
            }

        case let .burst(title, frames, fps):
            guard let item = await find(title) else { return notFound }
            await popToRoot()
            return await director.captureDetailEntryBurst(
                item: item, frames: frames, fps: fps
            ) {
                director.navigateToItem?(item)
            }

        case let .rotate(landscape):
            await rotate(landscape: landscape)

        case let .probe(title):
            var found: [String] = []
            for resolved in accounts {
                guard let results = try? await resolved.provider.search(query: title, limit: 25)
                else { continue }
                found.append(contentsOf: results.map { "\($0.title) [\($0.kind.rawValue)]" })
            }
            return found.isEmpty ? notFound : found.joined(separator: "\n")
        }
        return PlozziOSScreenshotDirector.Outcome.ok.rawValue
    }

    private var notFound: String { PlozziOSScreenshotDirector.Outcome.notFound.rawValue }

    /// Rotates the device.
    ///
    /// `XCUIDevice.orientation` is the documented way to do this and needs a UI
    /// test running alongside the app — the machinery this capture rig exists to
    /// avoid. `requestGeometryUpdate` asks for the same thing from inside the
    /// app, which is all that is wanted here: the app already declares every
    /// orientation, so nothing is being forced that a user could not do by
    /// turning the device.
    ///
    /// This is what makes a landscape iPad shot possible at all. `simctl` cannot
    /// rotate a simulator, so before this the iPad captures were portrait — the
    /// player among them, which in portrait is a small strip of video adrift in
    /// a lot of black.
    @MainActor
    private func rotate(landscape: Bool) async {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            scene.requestGeometryUpdate(
                .iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait)
            )
        }
        // The rotation animates, and the ack is what the host waits on before it
        // screenshots — returning early photographs the turn.
        try? await Task.sleep(for: .milliseconds(1200))
        #endif
    }

    /// Brings the Home tab forward, dismisses the player, and empties the stack,
    /// then lets them all land.
    ///
    /// Emptying the stack and pushing again in the same runloop turn nets out to
    /// no change as far as SwiftUI is concerned — the tvOS shell photographed the
    /// first title four times over from exactly this — so the pop is separated
    /// from the push by a turn, and the player is dropped here too, or every
    /// request after a `play` would photograph the still-running video.
    private func popToRoot() async {
        director.selectHomeTab?()
        director.dismissPlayback?()
        director.resetNavigation?()
        await settlePush()
    }

    private func settlePush() async {
        try? await Task.sleep(for: .milliseconds(700))
    }

    /// The best match for `title` across every signed-in account.
    ///
    /// Searched by shortening rather than by the full title, because a full title
    /// is often the one query that fails. Asking the share catalog for "The Lord
    /// of the Rings: The Fellowship of the Ring" returns nothing, while "Lord of
    /// the Rings" returns all four films. So the query is shortened a word at a
    /// time until something comes back, and the *full* requested title is then
    /// matched against those results — shortening only widens the search, and the
    /// exact match still decides which result wins.
    private func find(_ title: String) async -> MediaItem? {  // l10n:content — a media title from the server
        var fallback: MediaItem?
        for query in Self.queries(for: title) {
            for resolved in accounts {
                guard let results = try? await resolved.provider.search(query: query, limit: 40),
                      !results.isEmpty
                else { continue }
                let tagged = results.map { $0.taggingSource(resolved.account.id) }
                if let exact = tagged.first(where: {
                    $0.title.compare(title, options: .caseInsensitive) == .orderedSame
                }) {
                    return exact
                }
                fallback = fallback ?? tagged.first
            }
        }
        return fallback
    }

    /// The full title, then progressively shorter leading phrases, down to one
    /// word.
    ///
    /// Every level is tried even after one of them returns results, because
    /// returning *something* is not the same as returning the right thing:
    /// stopping at the first non-empty level answered "Dune: Part Two" with
    /// whatever the two-word query "Dune: Part" happened to surface, and a
    /// two-word floor never reached the bare "Dune" that finds it. Only an
    /// exact title match short-circuits.
    private static func queries(for title: String) -> [String] {  // l10n:content — a media title from the server
        let words = title.split(separator: " ").map(String.init)
        guard words.count > 1 else { return [title] }
        var seen = Set<String>()
        return (1...words.count)
            .reversed()
            .map { words.prefix($0).joined(separator: " ") }
            // Trailing punctuation has to go or the shortening does nothing
            // useful: "Dune: Part Two" shortens to "Dune:", and the catalog
            // answers that with nothing while the bare "Dune" finds it.
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " :-,.")) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func person(named name: String, in item: MediaItem) async -> MediaPerson? {
        let detailed = (try? await appModel.provider(for: item)?.item(id: item.id)) ?? item
        let cast = detailed.cast.isEmpty ? detailed.people : detailed.cast
        return cast.first {
            $0.name.compare(name, options: .caseInsensitive) == .orderedSame
        } ?? cast.first { $0.name.localizedCaseInsensitiveContains(name) }
    }

    private func library(named name: String?) async -> PlozziOSLibraryRoute? {
        for resolved in accounts {
            guard let libraries = try? await resolved.provider.libraries(),
                  !libraries.isEmpty
            else { continue }
            guard let name else {
                return PlozziOSLibraryRoute(library: libraries[0], accountID: resolved.account.id)
            }
            if let match = libraries.first(where: {
                $0.title.localizedCaseInsensitiveContains(name)
            }) {
                return PlozziOSLibraryRoute(library: match, accountID: resolved.account.id)
            }
        }
        return nil
    }
}

/// Hands the Home view's player controls to the screenshot director so the
/// out-of-stack router can start and dismiss playback — the player lives here,
/// but the router does not. Compiled to nothing outside DEBUG, so a shipped build
/// never wires the seam.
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
/// Presentation telemetry for Home, kept out of the page body.
///
/// These are `onChange` observers with string formatting, and inline they pushed
/// the view body past the SwiftUI type-checker's budget (repeated
/// "unable to type-check this expression in reasonable time" failures). A
/// modifier keeps the body readable and the compiler fast. Everything is gated by
/// `PLZXFAN_STDOUT=1` and prints counts, kinds and hashes only — never titles,
/// ids or URLs.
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
