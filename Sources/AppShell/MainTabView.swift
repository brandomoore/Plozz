#if canImport(SwiftUI)
import SwiftUI
import AppRuntime
import CoreModels
import CoreSecureStore
import CoreNetworking
import CoreUI
import CrashReporting
import FeatureHomeCore
import FeatureHome
import FeatureLiveTV
import FeatureMusic
import FeaturePlayback
import MediaTransportCore
import MetadataKit
import FeatureSearch
import FeatureSettings
import EnginePlozzigen
import FeatureProfiles
import RatingsService
import TraktService
import SeerService
import SimklService
import WetrakrService
import MDBListService
import AniListService
import MALService
import LastFmService
import TopShelfKit

@MainActor
private struct LiveTVSettingsSourcesScope<Content: View>: View {
    let content: Content
    @State private var sources: LiveTVSettingsSources

    init(
        content: Content,
        profileID: String,
        sourceNames: @escaping @MainActor () -> [String: String]?,
        preferencesNamespace: String?,
        accountsProviders: AccountsProvidersModel,
        isPresented: @escaping @MainActor () -> Bool,
        isProfileAuthorized: @escaping @MainActor () -> Bool,
        connectServer: @escaping () -> Void,
        didConfigurePlaylist: @escaping () -> Void
    ) {
        self.content = content
        _sources = State(initialValue: LiveTVSettingsSources(xtreamSources: {
            LiveTVXtreamSource.sources(
                in: accountsProviders.accounts, names: sourceNames(), mode: accountsProviders.connectedIPTVMode(accountID:)
            )
        }) { preferences in
            AnyView(LiveTVShellSourcesDestination(
                profileID: profileID,
                preferencesNamespace: preferencesNamespace,
                accountsProviders: accountsProviders,
                connectServer: connectServer,
                didConfigurePlaylist: didConfigurePlaylist,
                isPresented: isPresented(),
                isProfileAuthorized: { isPresented() && isProfileAuthorized() },
                settingsPreferences: preferences
            ))
        })
    }

    var body: some View {
        content.environment(sources)
    }
}

struct DebugSettingsActions {
    let resetToFirstRun: () -> Void
    let reviewSyncErasure: (() -> Void)?

    init(resetToFirstRun: @escaping () -> Void, reviewSyncErasure: (() -> Void)? = nil) {
        self.resetToFirstRun = resetToFirstRun
        self.reviewSyncErasure = reviewSyncErasure
    }
}

private struct RootNavigationTabLabel: View {
    let title: Text
    let systemImage: String
    let usesCompactSidebarText: Bool

    var body: some View {
        Label {
            if usesCompactSidebarText {
                title
                    .font(.system(size: 26, weight: .regular))
            } else {
                title
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

struct SettingsNavigationShell<Navigation: View>: View {
    let style: NavigationStyle
    let showsSettings: Bool
    @ViewBuilder var navigation: (NavigationStyle) -> Navigation
    @State private var lastVisibleStyle: NavigationStyle?

    var body: some View {
        let preservesStyle = showsSettings
        let mountedStyle = preservesStyle ? lastVisibleStyle ?? style : style
        navigation(mountedStyle)
            .environment(\.plozzNavigationStyle, mountedStyle)
            .onChange(of: preservesStyle, initial: true) { _, _ in
                if lastVisibleStyle == nil || !preservesStyle { lastVisibleStyle = style }
            }
            .onChange(of: style) { _, style in
                if !preservesStyle { lastVisibleStyle = style }
            }
    }
}

struct MainTabView: View {
    private var navigationTitles = NavigationTitles()
    private func isActiveTab(_ tab: MainTab) -> Bool {
        guard navigationStyle == .tabBar else {
            switch tab {
            case .home:
                switch activeLibraryNavigationDestination {
                case .home, .library, .allLibraries: return true
                case .watchlist, .upcoming, .search, .music, .settings: return false
                case .liveTV: return false
                }
            case .watchlist: return activeLibraryNavigationDestination == .watchlist
            case .upcoming: return activeLibraryNavigationDestination == .upcoming
            case .search: return activeLibraryNavigationDestination == .search
            case .liveTV: return activeLibraryNavigationDestination == .liveTV
            case .music: return activeLibraryNavigationDestination == .music
            case .settings: return activeLibraryNavigationDestination == .settings
            }
        }
        return mainTab(for: resolvedSelectedTab) == tab
    }

    private enum MainTab: String {
        case home, watchlist, upcoming, search
        case liveTV
        case music, settings
    }

    private var homeTabLabel: some View {
        RootNavigationTabLabel(
            title: navigationTitles(NavigationLibraryLayout.homeKey, default: Text("Home")),
            systemImage: "house.fill",
            usesCompactSidebarText: navigationStyle == .sidebar
        )
    }

    private var searchTabLabel: some View {
        RootNavigationTabLabel(
            title: navigationTitles(NavigationLibraryLayout.searchKey, default: Text("Search")),
            systemImage: "magnifyingglass",
            usesCompactSidebarText: navigationStyle == .sidebar
        )
    }

    private var watchlistTabLabel: some View {
        RootNavigationTabLabel(
            title: navigationTitles(NavigationLibraryLayout.watchlistKey, default: Text("Watchlist")),
            systemImage: "bookmark.fill",
            usesCompactSidebarText: navigationStyle == .sidebar
        )
    }

    private var musicTabLabel: some View {
        RootNavigationTabLabel(
            title: navigationTitles(NavigationLibraryLayout.musicKey, default: Text("Music")),
            systemImage: "music.note",
            usesCompactSidebarText: navigationStyle == .sidebar
        )
    }

    private var liveTVTabLabel: some View {
        RootNavigationTabLabel(
            title: navigationTitles(NavigationLibraryLayout.liveTVKey, default: Text("Live TV")),
            systemImage: "antenna.radiowaves.left.and.right",
            usesCompactSidebarText: navigationStyle == .sidebar
        )
    }

    private var settingsTabLabel: some View {
        RootNavigationTabLabel(
            title: navigationTitles(NavigationLibraryLayout.settingsKey, default: Text("Settings")),
            systemImage: "gearshape.fill",
            usesCompactSidebarText: navigationStyle == .sidebar
        )
    }

    private enum NativeSidebarDestination: Hashable {
        case profile
        case content(NavigationRailDestination)
    }

    private struct ScreenshotTabRouter: View {
        let director: ScreenshotDirector
        let onSelect: (String) -> Void

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .task(id: director.tab) {
                    guard let tab = director.tab else { return }
                    director.tab = nil
                    onSelect(tab)
                    director.finish(.ok)
                }
        }
    }

    /// The native sidebar can retain several Home stacks. Route to Home first when none is
    /// active, then let only the visible stack consume the request.
    private struct HomeRequestDestinationRouter: View {
        let pendingPlay: PendingPlayRequest
        let screenshotDirector: ScreenshotDirector
        let onMediaLink: () -> Void
        let onRequireHome: () -> Void

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .task(id: pendingPlay.request) {
                    guard let request = pendingPlay.request else { return }
                    if request.isMediaLink { onMediaLink() }
                    onRequireHome()
                }
                .task(id: screenshotDirector.request) {
                    guard screenshotDirector.request != nil else { return }
                    onRequireHome()
                }
        }
    }

    private struct TopShelfSettingsObserver: View {
        let runtime: HomeTabRuntime

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .onChange(of: runtime.topShelf.authorizationID, initial: true) { _, authorization in
                    guard authorization != nil else { return }
                    runtime.homeViewModel.existingValue(forKey: runtime.scopeKey)?.publishCurrentContent()
                }
        }
    }

    let accounts: [ResolvedAccount]
    let accountsProviders: AccountsProvidersModel
    let detailSnapshotCache: DetailSnapshotCache
    let currentAccounts: @MainActor () -> [ResolvedAccount]
    let networkFileResolver: any MediaTransportNetworkFileResolving
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    let offlinePlaybackResolver: (any OfflinePlaybackResolving)?
    let profileSettings: ProfileSettingsModel
    let syncServices: SyncServices
    private var subtitleBehaviorModel: SubtitleBehaviorModel { profileSettings.subtitleBehaviorModel }
    private var subtitleStyleModel: SubtitleStyleModel { profileSettings.subtitleStyleModel }
    private static let subtitleStyleDestination = SubtitleStyleSettingsDestination { style, isLiveTV in
        AnyView(SubtitleStyleSettingsView(style: style, isLiveTV: isLiveTV))
    }
    private var spoilerModel: SpoilerSettingsModel { profileSettings.spoilerModel }
    private var playbackModel: PlaybackSettingsModel { profileSettings.playbackModel }
    private var subtitlePolicyModel: SubtitlePolicyModel { profileSettings.subtitlePolicyModel }
    private var audioPolicyModel: AudioPolicyModel { profileSettings.audioPolicyModel }
    private var themeModel: ThemeSettingsModel { profileSettings.themeModel }
    private var themeMusicModel: ThemeMusicSettingsModel { profileSettings.themeMusicModel }
    private var heroBackgroundModel: HeroBackgroundSettingsModel { profileSettings.heroBackgroundModel }
    let seriesTrackStore: any SeriesTrackPreferenceStoring
    private var diagnosticsModel: DiagnosticsSettingsModel { profileSettings.diagnosticsModel }
    let crashReportingModel: CrashReportingSettingsModel
    let crashReportingConfigured: Bool
    private var musicPlayerModel: MusicPlayerSettingsModel { profileSettings.musicPlayerModel }
    private var uiDensityModel: UIDensitySettingsModel { profileSettings.uiDensityModel }
    private var cardStyleModel: CardStyleSettingsModel { profileSettings.cardStyleModel }
    private var watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel { profileSettings.watchStatusIndicatorModel }
    private var navigationStyleModel: NavigationStyleSettingsModel { profileSettings.navigationStyleModel }
    private var transparencyModel: TransparencyPreferenceModel { profileSettings.transparencyModel }
    private var heroSettingsModel: HeroSettingsModel { profileSettings.heroSettingsModel }
    let shareScanStatusModel: ShareScanStatusModel
    private var nightShiftModel: NightShiftSettingsModel { profileSettings.nightShiftModel }
    let audioController: AudioPlaybackController
    private var homeVisibility: HomeLibraryVisibilityModel { profileSettings.homeLibraryVisibilityModel }
    let homeLayoutStore: HomeLayoutStoring
    let homeContentStore: HomeContentStoring
    let watchlistAvailability: () -> (hasItems: Bool, hasTitles: Bool)?
    private var ratingsProvider: any ExternalRatingsProviding { syncServices.ratingsProvider }
    private var trakt: TraktService { syncServices.trakt }
    private var simkl: SimklService { syncServices.simkl }
    private var wetrakr: WetrakrService { syncServices.wetrakr }
    @Environment(\.mdbListService) private var mdbList
    private var seer: SeerService { syncServices.seer }
    private var anilist: AniListService { syncServices.anilist }
    private var mal: MALService { syncServices.mal }
    private var lastfm: LastFmService { syncServices.lastfm }
    let mediaItemActionHandler: any MediaItemActionHandling
    let enqueueWatchMutation: (WatchMutation) -> Void
    let completeLibraryChannelPlayback: @MainActor @Sendable (MediaItem, UUID) throws -> Void
    let isLiveTVProfileAuthorized: @MainActor @Sendable () -> Bool
    let watchBridge: WatchOutboxBridge
    let pendingWatchMutations: @Sendable () async -> [WatchMutation]
    let appliedWatchRecency: @Sendable () async -> [String: AppliedResumeRecord]
    let displayAccounts: [Account]
    let activeAccountID: String?
    let profiles: [Profile]
    let activeProfile: Profile
    /// A nil namespace identifies the owner of legacy preference keys without a suffix.
    let liveTVPreferencesNamespace: String?
    let plexIdentityGeneration: Int
    let automaticSignIn: AutomaticSignInSettings
    let homeRuntime: HomeTabRuntime
    var upcomingAccounts: @MainActor () -> [ResolvedAccount] = { [] }
    var upcomingWatchlist: @MainActor () -> ([MediaItem], MediaAliasSnapshot) = { ([], .empty) }
    var refreshWatchlist: @MainActor () async -> Void = {}
    let isAccountIncludedInActiveProfile: (String) -> Bool
    let onSetAccountIncluded: (String, Bool) -> Void
    let onSaveProfile: (ProfileDraft) -> Void
    var onCreateProfile: (ProfileDraft) -> Void = { _ in }
    let onUpdateProfileCosmetics: (ProfileDraft) -> Void
    let onDeleteProfile: (String) -> Void
    let onAddAccount: () -> Void
    var onAddUser: (MediaServer) -> Void = { _ in }
    let onRemoveAccount: (Account) -> Void
    let onRemoveAccountEverywhere: (Account) -> Void
    var offersRemoveEverywhere: Bool = false
    let onRescanShare: (String) -> Void
    var onRebuildLibraryIndex: (String) -> Void = { _ in }
    let onPollShares: () -> Void
    let onSignOutAll: () -> Void
    let onSwitchProfile: () -> Void
    let debugActions: DebugSettingsActions
    let plexHomeUsersFetcher: (String) async -> [PlexHomeUser]
    let onSelectPlexHomeUser: (String, PlexHomeUser?) -> Void
    var onSetProfileLock: (String, ProfileLock?) -> Void = { _, _ in }
    var validatePlexPIN: (String, String) async -> PlexPINValidationResult = {
        _, _ in .unavailable
    }
    var onSetKidsProfile: (String, Bool) -> Void = { _, _ in }
    var isProfileUnlocked: (String) -> Bool = { _ in true }
    var onProfileUnlocked: (String) -> Void = { _ in }
    var onSetSeerrUser: (String, SeerUser?) -> Void = { _, _ in }
    var metadataSettings: MetadataSettingsDependencies? = nil
    let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    var searchTitleIndex: IdentityIndexSnapshotStore?
    var identityRevision: @Sendable () -> Int = { 0 }
    let onWarmIdentityIndex: () -> Void
    var onSetUpAnotherDevice: (() -> Void)?

    var syncEnabled: Bool = false
    var onSetSyncEnabled: ((Bool) -> Void)?
    var syncStatusSummary: SyncStatusProvider?
    var onSyncNow: (() -> Void)?
    var syncRepair: SyncRepairActions?
    var pendingSyncedServers: [SyncedAccountDescriptor] = []
    var onIgnorePendingServer: (String) -> Void = { _ in }
    var onSetUpPendingServer: ((SyncedAccountDescriptor) -> Void)?
    var admissionContext = AppAdmissionContext(hasMediaAccounts: true)
    var pendingStandaloneLiveTVEntry = false
    var onConsumeStandaloneLiveTVEntry: (() -> Void)?
    var onConfiguredIPTVPlaylist: () -> Void = {}
    var settingsEntryRequested = false
    var onConsumeSettingsEntry: () -> Void = {}

    @State private var hasResolvedStandaloneStartup = false
    @State private var retainsExplicitLiveTVEntry = false
    @State private var retainsActiveWatchlist = false
    @State private var hasChosenNavigationDestination = false
    @State private var discovery = LibraryDiscoveryModel()
    /// Publishing library load state to the Settings root during a tvOS tab focus transition
    /// can trigger a use-after-free in setToViewXFlippedScreenShot:.
    @State private var librariesStore = DiscoveredLibrariesStore()
    @State private var musicAvailability = MusicAvailabilityModel()
    @State private var themeMusicController = ThemeMusicController()
    @State private var heroTrailerController = HeroTrailerController()
    @State private var homeHeroRuntime = HomeHeroRuntimeState()
    @State private var showNowPlaying = false
    @State private var profileTrailerSuppressionID = UUID()
    /// Under the tvOS sidebar style, a fullScreenCover inside a tab's navigation stack can wait
    /// for a Back press before appearing. Host both players at the root.
    @State private var playRequest: PlayRequest?
    @State private var resumePrompt: PlaybackResumeIntent?
    @State private var pendingPlaylistOrigin: VideoPlaylistPlaybackOrigin?
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.transientStatusPresenter) private var transientStatusPresenter

    @SceneStorage("mainTab.selection") private var selectedTabRaw = MainTab.home.rawValue
    @SceneStorage("navigationRail.selection")
    private var railSelectionRaw = NavigationRailDestination.home.storageValue
    @SceneStorage("mainTab.processLaunch") private var recordedProcessLaunch = ""
    private static let processLaunch = UUID().uuidString
    @State private var libraryNavigationEntryOverride: NavigationRailDestination?
    @State private var navigationChrome = NavigationChromeModel()
    @State private var nativeSidebarFocus = NavigationDestinationFocusHandoff()
    @State private var nativeSidebarScroll = TopNavigationScroll()
    private var railLibraries: [AggregatedLibrary] { navigationStyleModel.contentLibraries }
    @State private var railLibrariesLoaded = false
    @State private var pendingPersonRoute: PersonRoute?
    @State private var pendingTitleRoute: MediaItem?
    @Environment(TVSearchIntentInbox.self) private var searchInbox: TVSearchIntentInbox?
    @State private var pendingSearchTerm: String?
    @State private var retainsExplicitHomeEntry = false
    @State private var retainsExplicitWatchlistEntry = false
    @State private var settingsNavigation = SettingsNavigationModel()

    private var selectedTab: Binding<NavigationRailDestination> {
        Binding(
            get: { resolvedSelectedTab },
            set: {
                hasChosenNavigationDestination = true
                HandoffDiagnostics.emit("NAVIGATION event=topTabSelection previous=\(resolvedSelectedTab.storageValue) requested=\($0.storageValue)")
                recordedProcessLaunch = Self.processLaunch
                releaseExplicitLiveTVEntry(ifLeavingFor: $0)
                let destination = resolvedTopBarTab($0)
                selectedTabRaw = destination.storageValue
                libraryNavigationEntryOverride = destination
            }
        )
    }

    private var resolvedSelectedTab: NavigationRailDestination {
        if settingsEntryRequested { return .settings }
        let stored = Self.launchDestination(
            stored: NavigationRailDestination(storageValue: selectedTabRaw) ?? .home,
            recordedProcess: recordedProcessLaunch, currentProcess: Self.processLaunch
        )
        if let startup = standaloneStartupDestination(
            current: stored,
            destinations: topBarDestinations
        ) {
            return startup
        }
        return resolvedTopBarTab(stored)
    }

    private func resolvedTopBarTab(_ tab: NavigationRailDestination) -> NavigationRailDestination {
        if tab == .settings { return .settings }
        return NavigationRailPlan.resolvedSelection(
            tab, destinations: topBarDestinations
        )
    }

    private func persistPrunedTopBarSelection() {
        guard railLibrariesLoaded else { return }
        let resolved = resolvedSelectedTab.storageValue
        if selectedTabRaw != resolved {
            selectedTabRaw = resolved
        }
    }

    private var activeLibraryNavigationDestination: NavigationRailDestination {
        activeLibraryNavigationDestination(in: activeNavigationDestinations)
    }

    private func activeLibraryNavigationDestination(
        in destinations: [NavigationRailDestination]
    ) -> NavigationRailDestination {
        if settingsEntryRequested { return .settings }
        let current = libraryNavigationEntryOverride ?? NavigationRailPlan.resolvedSelection(
            storedRailSelection,
            destinations: destinations
        )
        return standaloneStartupDestination(
            current: current,
            destinations: destinations
        ) ?? current
    }

    private func standaloneStartupDestination(
        current: NavigationRailDestination,
        destinations: [NavigationRailDestination]
    ) -> NavigationRailDestination? {
        guard shouldResolveStartup else {
            return nil
        }
        return AppAdmissionNavigation.initialSelection(
            current: current,
            visible: destinations,
            liveTV: .liveTV,
            fallback: .settings,
            admission: admissionContext,
            hasPendingLiveTVEntry: pendingStandaloneLiveTVEntry,
            prefersLiveTV: navigationAvailability.prefersLiveTV
        )
    }

    private func settleStandaloneStartup() {
        guard shouldResolveStartup else {
            hasResolvedStandaloneStartup = true
            return
        }
        let tab = resolvedSelectedTab
        let rail = activeLibraryNavigationDestination
        retainsExplicitLiveTVEntry = pendingStandaloneLiveTVEntry
        selectedTabRaw = tab.storageValue
        railSelectionRaw = rail.storageValue
        libraryNavigationEntryOverride = nil
        hasResolvedStandaloneStartup = true
        if pendingStandaloneLiveTVEntry { onConsumeStandaloneLiveTVEntry?() }
    }

    private var shouldResolveStartup: Bool {
        !settingsEntryRequested && ((admissionContext.explicitStandaloneChoice && pendingStandaloneLiveTVEntry)
            || (!hasResolvedStandaloneStartup
                && (navigationAvailability.prefersLiveTV
                    || (admissionContext.explicitStandaloneChoice && !admissionContext.hasMediaAccounts))))
    }

    static func launchDestination(
        stored: NavigationRailDestination, recordedProcess: String, currentProcess: String
    ) -> NavigationRailDestination {
        recordedProcess == currentProcess ? stored : .home
    }

    private func settleFreshLaunch() {
        guard recordedProcessLaunch != Self.processLaunch else { return }
        selectedTabRaw = MainTab.home.rawValue
        railSelectionRaw = NavigationRailDestination.home.storageValue
        libraryNavigationEntryOverride = nil
        recordedProcessLaunch = Self.processLaunch
    }

    private func releaseExplicitLiveTVEntry(ifLeavingFor destination: NavigationRailDestination) {
        if destination != .home { retainsExplicitHomeEntry = false }
        if destination != .watchlist { retainsExplicitWatchlistEntry = false }
        if destination != .liveTV { retainsExplicitLiveTVEntry = false }
    }

    private func includingExplicitLiveTVEntry(
        _ destinations: [NavigationRailDestination]
    ) -> [NavigationRailDestination] {
        var destinations = Self.includingExplicitHome(
            destinations, isRequested: retainsExplicitHomeEntry
        )
        if retainsExplicitWatchlistEntry, !destinations.contains(.watchlist) {
            destinations.append(.watchlist)
        }
        return AppAdmissionNavigation.destinations(
            destinations,
            liveTV: .liveTV,
            includesExplicitEntry: (admissionContext.explicitStandaloneChoice && pendingStandaloneLiveTVEntry)
                || retainsExplicitLiveTVEntry
        )
    }

    private var navigationStyle: NavigationStyle {
        navigationStyleModel.style
    }

    // MARK: - Custom navigation rail

    private var libraryNavigationSelection: Binding<NavigationRailDestination> {
        let destinations = activeNavigationDestinations
        return Binding(
            get: { activeLibraryNavigationDestination(in: destinations) },
            set: { destination in
                hasChosenNavigationDestination = true
                recordedProcessLaunch = Self.processLaunch
                releaseExplicitLiveTVEntry(ifLeavingFor: destination)
                libraryNavigationEntryOverride = nil
                railSelectionRaw = destination.storageValue
                selectedTabRaw = destination.storageValue
            }
        )
    }

    private func nativeSidebarSelection(
        in destinations: [NavigationRailDestination]
    ) -> Binding<NativeSidebarDestination> {
        return Binding(
            get: { .content(activeLibraryNavigationDestination(in: destinations)) },
            set: { destination in
                switch destination {
                case .profile:
                    nativeSidebarFocus.cancel()
                    openProfileSwitcher()
                case let .content(content):
                    let reselectsHome = content == .home
                        && content == activeLibraryNavigationDestination(in: destinations)
                    if reselectsHome { nativeSidebarScroll.scrollToTop() }
                    if reselectsHome || content != activeLibraryNavigationDestination(in: destinations) {
                        nativeSidebarFocus.begin(content)
                    }
                    libraryNavigationSelection.wrappedValue = content
                }
            }
        )
    }

    private func mainTab(for destination: NavigationRailDestination) -> MainTab {
        switch destination {
        case .home, .library, .allLibraries: return .home
        case .watchlist: return .watchlist
        case .upcoming: return .upcoming
        case .search: return .search
        case .liveTV: return .liveTV
        case .music: return .music
        case .settings: return .settings
        }
    }

    private func openLiveTVGuide() {
        guard activeNavigationDestinations.contains(.liveTV) else { return }
        if navigationStyle == .tabBar {
            selectedTab.wrappedValue = .liveTV
        } else {
            libraryNavigationSelection.wrappedValue = .liveTV
        }
        NotificationCenter.default.post(name: LiveTVGuideButton.pressed, object: nil)
    }

    private func openDictatedSearch(_ id: UUID) {
        guard isLiveTVProfileAuthorized(),
              let term = searchInbox?.take(id: id, for: activeProfile.id),
              activeNavigationDestinations.contains(.search) else { return }
        pendingSearchTerm = term
        pendingPersonRoute = nil
        pendingTitleRoute = nil
        pendingPlaylistOrigin = nil
        resumePrompt = nil
        playRequest = nil
        showNowPlaying = false
        if navigationStyle == .tabBar {
            selectedTab.wrappedValue = .search
        } else {
            if navigationStyle == .sidebar { nativeSidebarFocus.begin(.search) }
            libraryNavigationSelection.wrappedValue = .search
        }
    }

    private func openWatchlist() {
        retainsExplicitWatchlistEntry = true
        refreshWatchlistNavigation()
        if navigationStyle == .tabBar {
            selectedTab.wrappedValue = .watchlist
        } else {
            if navigationStyle == .sidebar { nativeSidebarFocus.begin(.watchlist) }
            libraryNavigationSelection.wrappedValue = .watchlist
        }
    }

    private func openHomeCustomization() {
        settingsNavigation.openHomeCustomization()
        if navigationStyle == .tabBar {
            selectedTab.wrappedValue = .settings
        } else {
            if navigationStyle == .sidebar { nativeSidebarFocus.begin(.settings) }
            libraryNavigationSelection.wrappedValue = .settings
        }
    }

    private func destination(for tab: MainTab) -> NavigationRailDestination {
        switch tab {
        case .home: return .home
        case .watchlist: return .watchlist
        case .upcoming: return .upcoming
        case .search: return .search
        case .liveTV: return .liveTV
        case .music: return .music
        case .settings: return .settings
        }
    }

    private func openProfileSwitcher() {
        if let override = libraryNavigationEntryOverride {
            railSelectionRaw = override.storageValue
            libraryNavigationEntryOverride = nil
        }
        onSwitchProfile()
    }

    private func requireHomeDestination() {
        guard !isActiveTab(.home) else { return }
        if navigationStyle == .tabBar {
            selectedTabRaw = resolvedTopBarTab(.home).storageValue
        } else {
            libraryNavigationSelection.wrappedValue = NavigationRailPlan.resolvedSelection(
                .home,
                destinations: activeNavigationDestinations
            )
        }
    }

    private var playbackScrobbler: RealtimePlaybackScrobbler {
        RealtimePlaybackScrobbler(
            trakt: trakt.playbackScrobbler(),
            simkl: SimklServiceFactory.make(namespace: liveTVPreferencesNamespace).scrobbler,
            wetrakr: wetrakr.playbackScrobbler(),
            mdbList: mdbList?.playbackScrobbler()
        )
    }

    private func openTitleFromLiveTV(_ item: MediaItem) {
        retainsExplicitHomeEntry = true
        pendingTitleRoute = item
        requireHomeDestination()
    }

    static func includingExplicitHome(
        _ destinations: [NavigationRailDestination], isRequested: Bool
    ) -> [NavigationRailDestination] {
        guard isRequested, !destinations.contains(.home) else { return destinations }
        return [.home] + destinations
    }

    private var storedRailSelection: NavigationRailDestination {
        Self.launchDestination(
            stored: NavigationRailDestination(storageValue: railSelectionRaw) ?? .home,
            recordedProcess: recordedProcessLaunch, currentProcess: Self.processLaunch
        )
    }

    /// Until discovery finishes, every saved library resolves to Home. Persisting that fallback
    /// erases the viewer's selection on cold launch.
    private func persistPrunedRailSelection() {
        guard railLibrariesLoaded else { return }
        let resolved = resolvedRailSelection
        guard resolved.storageValue != railSelectionRaw else { return }
        railSelectionRaw = resolved.storageValue
    }

    /// An account missing from the live set can resolve to the primary provider, sending a
    /// cached library's container ID to the wrong server.
    private var availableRailLibraries: [AggregatedLibrary] {
        let liveAccountIDs = Set(accounts.map(\.account.id))
        return NavigationRailPlan.includedLibraries(railLibraries, accountIDs: liveAccountIDs,
                                                    visibility: homeVisibility.visibility)
    }

    private var navigationAvailability: NavigationContentAvailability {
        NavigationContentAvailability(
            accounts: accountsProviders.navigationAccounts,
            libraries: railLibraries,
            discoveredAccountIDs: navigationStyleModel.discoveredAccountIDs,
            disabledLibraryKeys: homeVisibility.visibility.disabledKeys,
            hasDiscoverySearch: seer.hasRequestDestination,
            hasWatchlistItems: navigationStyleModel.hasWatchlistItems,
            hasWatchlistTitles: navigationStyleModel.hasWatchlistTitles
        )
    }

    private var effectiveNavigationLayout: NavigationLibraryLayout {
        return navigationStyleModel.resolvedLayout(
            additionallyHiddenKeys: navigationAvailability.automaticallyHiddenKeys,
            retainingWatchlist: retainsActiveWatchlist
        )
    }

    private func refreshWatchlistNavigation() {
        if let availability = watchlistAvailability() {
            navigationStyleModel.hasWatchlistItems = availability.hasItems
            navigationStyleModel.hasWatchlistTitles = availability.hasTitles
        }
    }

    private var browsableRailLibraries: [AggregatedLibrary] {
        NavigationRailPlan.browsableLibraries(availableRailLibraries)
    }

    private var railEntries: [NavigationRailLibraryEntry] {
        NavigationRailPlan.entries(
            visibleLibraries: availableRailLibraries,
            layout: effectiveNavigationLayout,
            offlineAccountIDs: navigationStyleModel.offlineAccountIDs
                .union(shareScanStatusModel.offlineShareIDs)
        )
    }

    private var showsMusicDestination: Bool {
        navigationStyleModel.libraryLayout.isVisible(
            NavigationLibraryLayout.musicKey
        ) && musicAvailability.hasMusic
    }

    private var topBarDestinations: [NavigationRailDestination] {
        NavigationDestinationDefaults.topBar(destinations: includingExplicitLiveTVEntry(NavigationRailPlan.destinations(
            visibleLibraries: availableRailLibraries,
            layout: effectiveNavigationLayout,
            availableKeys: sidebarDestinationKeys
        )), layout: effectiveNavigationLayout)
    }

    private var sidebarDestinations: [NavigationRailDestination] {
        includingExplicitLiveTVEntry(NavigationRailPlan.destinations(
            visibleLibraries: availableRailLibraries,
            layout: effectiveNavigationLayout,
            availableKeys: sidebarDestinationKeys
        ))
    }

    private var customRailDestinations: [NavigationRailDestination] {
        includingExplicitLiveTVEntry(NavigationRailPlan.destinations(
            visibleLibraries: availableRailLibraries,
            layout: effectiveNavigationLayout,
            availableKeys: customRailDestinationKeys
        ))
    }

    private var activeNavigationDestinations: [NavigationRailDestination] {
        switch navigationStyle {
        case .tabBar: topBarDestinations
        case .sidebar: sidebarDestinations
        case .rail: customRailDestinations
        }
    }

    private var sidebarDestinationKeys: [String] {
        navigationStyleModel.availableNavigationKeys(NavigationDestinationDefaults.sidebar(
            visibleLibraries: availableRailLibraries,
            hasMusic: musicAvailability.hasMusic
        ))
    }

    private var customRailDestinationKeys: [String] {
        navigationStyleModel.availableNavigationKeys(NavigationDestinationDefaults.rail(
            visibleLibraries: availableRailLibraries,
            hasMusic: musicAvailability.hasMusic
        ))
    }

    private var resolvedRailSelection: NavigationRailDestination {
        NavigationRailPlan.resolvedSelection(
            storedRailSelection,
            destinations: activeNavigationDestinations
        )
    }

    private var railLibrariesKey: String {
        let ids = accounts.map(\.account.connectionScopeKey).sorted()
        let disabled = homeVisibility.visibility.disabledKeys.sorted()
        return (ids + ["|\(plexIdentityGeneration)|\(accountsProviders.activeSignInGeneration)|"] + disabled).joined(separator: ",")
    }

    private var resolvedPalette: ThemePalette {
        ThemePalette.palette(for: themeModel.theme, systemColorScheme: systemColorScheme)
    }

    private var themeMusicAuthorization: ThemeMusicPlaybackAuthorization {
        let scope = accountsProviders.liveTVAuthorizationID
        return ThemeMusicPlaybackAuthorization(
            id: isLiveTVProfileAuthorized() ? scope : nil,
            provider: { accountID in
                guard isLiveTVProfileAuthorized(),
                      accountsProviders.liveTVAuthorizationID == scope else { return nil }
                return accountsProviders.homeAccounts.first { $0.account.id == accountID }?.provider
            }
        )
    }

    private var homeScopeKey: String {
        HomeRuntimeScope.homeScopeKey(
            profileID: activeProfile.id,
            accounts: accounts.map(\.account),
            plexIdentityGeneration: plexIdentityGeneration,
            signInGeneration: accountsProviders.activeSignInGeneration
        )
    }


    private var settingsTabContent: some View {
        LiveTVSettingsSourcesScope(
            content: settingsViewContent,
            profileID: activeProfile.id,
            sourceNames: { [sourceProfiles] in sourceProfiles?.activeProfile.sourceNames },
            preferencesNamespace: liveTVPreferencesNamespace,
            accountsProviders: accountsProviders,
            isPresented: { isActiveTab(.settings) },
            isProfileAuthorized: isLiveTVProfileAuthorized,
            connectServer: onAddAccount,
            didConfigurePlaylist: onConfiguredIPTVPlaylist
        )
    }

    @Environment(ProfilesModel.self) private var sourceProfiles: ProfilesModel?

    private func sourceScope(for profile: Profile) -> ProfileLibrariesScope {
        ProfileLibrariesScope(
            accounts: accountsProviders.accounts, activeProfile: profile,
            discoveredLibraries: librariesStore.state, refreshingLibraryAccountIDs: librariesStore.refreshingAccountIDs,
            unreachableLibraryAccountIDs: librariesStore.unreachableAccountIDs, libraryFailures: librariesStore.failures,
            reloadLibraries: { await reloadLibrariesFromCurrentScope() }, homeVisibility: homeVisibility,
            isAccountIncludedInActiveProfile: { sourceProfiles?.activeProfileID == profile.id && isAccountIncludedInActiveProfile($0) },
            onSetAccountIncluded: { id, enabled in
                guard sourceProfiles?.activeProfileID == profile.id else { return }
                onSetAccountIncluded(id, enabled)
                scheduleLibraryReloadFromCurrentScope(changedAccountID: id)
            }, onAddAccount: onAddAccount, onAddUser: onAddUser, plexHomeUsersFetcher: plexHomeUsersFetcher,
            onSelectPlexHomeUser: onSelectPlexHomeUser, onRescanShare: onRescanShare,
            connectedIPTVMode: accountsProviders.connectedIPTVMode(accountID:)
        )
    }

    private func profileLiveSection(_ presentation: LiveTVSourcesView.Presentation) -> some View {
        LiveTVShellSourcesDestination(
            profileID: activeProfile.id, preferencesNamespace: liveTVPreferencesNamespace,
            accountsProviders: accountsProviders, connectServer: onAddAccount,
            didConfigurePlaylist: onConfiguredIPTVPlaylist, isProfileAuthorized: isLiveTVProfileAuthorized,
            sourcePresentation: presentation
        )
    }

    private func sourceDestination(_ accountID: String, canManage: @escaping @MainActor () -> Bool) -> AnyView {
        let profile = activeProfile
        let owner = sourceProfiles
        let pin = owner?.parentalPIN
        let selection = owner?.selectionGeneration
        return AnyView(ProfileSourceDetail(
            profileID: profile.id, accountID: accountID, scope: { sourceScope(for: profile) },
            isAuthorized: {
                canManage() && isLiveTVProfileAuthorized() && owner?.activeProfileID == profile.id
                    && owner?.selectionGeneration == selection
                    && owner?.activeProfile.effectiveLockRevision == profile.effectiveLockRevision
                    && owner?.activeProfile.effectiveKidsProfileRevision == profile.effectiveKidsProfileRevision
                    && owner?.parentalPIN == pin
            }, liveControls: { profileLiveSection(.profileAccount(accountID)) }
        ).environment(owner))
    }

    private var settingsViewContent: some View {
            SettingsView(
                subtitleBehavior: subtitleBehaviorModel,
                subtitleStyle: subtitleStyleModel,
                spoilers: spoilerModel,
                playback: playbackModel,
                subtitlePolicy: subtitlePolicyModel,
                audioPolicy: audioPolicyModel,
                theme: themeModel,
                themeMusic: themeMusicModel,
                heroBackground: heroBackgroundModel,
                nightShift: nightShiftModel,
                homeVisibility: homeVisibility,
                diagnostics: diagnosticsModel,
                crashReporting: crashReportingModel,
                crashReportingConfigured: crashReportingConfigured,
                trakt: trakt,
                simkl: simkl,
                wetrakr: wetrakr,
                publicMetaDB: syncServices.publicMetaDB,
                makePublicMetaDBHistoryImport: syncServices.makePublicMetaDBHistoryImport,
                makeTraktHistoryImport: syncServices.makeTraktHistoryImport,
                makeSimklHistoryImport: syncServices.makeSimklHistoryImport,
                makeWetrakrHistoryImport: syncServices.makeWetrakrHistoryImport,
                mdbListHistory: syncServices.mdbListHistory,
                makeAniListHistoryImport: syncServices.makeAniListHistoryImport,
                makeMALHistoryImport: syncServices.makeMALHistoryImport,
                seer: seer,
                anilist: anilist,
                mal: mal,
                lastfm: lastfm,
                librariesStore: librariesStore,
                reloadLibraries: {
                    await reloadLibrariesFromCurrentScope()
                },
                accounts: displayAccounts,
                activeAccountID: activeAccountID,
                profiles: profiles,
                activeProfile: activeProfile,
                liveTVPreferencesNamespace: liveTVPreferencesNamespace,
                automaticSignIn: automaticSignIn,
                appVersion: AppInfo.version,
                appBuild: AppInfo.displayBuild,
                repoURL: AppInfo.repoURLString,
                isAccountIncludedInActiveProfile: isAccountIncludedInActiveProfile,
                onSetAccountIncluded: { accountID, included in
                    onSetAccountIncluded(accountID, included)
                    scheduleLibraryReloadFromCurrentScope(changedAccountID: accountID)
                },
                onSwitchProfile: openProfileSwitcher,
                onSaveProfile: onSaveProfile,
                onCreateProfile: onCreateProfile,
                onUpdateProfileCosmetics: onUpdateProfileCosmetics,
                onDeleteProfile: onDeleteProfile,
                onAddAccount: onAddAccount,
                onAddUser: onAddUser,
                onRemoveAccount: onRemoveAccount,
                onRemoveAccountEverywhere: onRemoveAccountEverywhere,
                offersRemoveEverywhere: offersRemoveEverywhere,
                onRescanShare: onRescanShare,
                onRebuildLibraryIndex: onRebuildLibraryIndex,
                onSignOutAll: onSignOutAll,
                onResetToFirstRun: debugActions.resetToFirstRun,
                onReviewSyncErasure: debugActions.reviewSyncErasure,
                plexHomeUsersFetcher: plexHomeUsersFetcher,
                onSelectPlexHomeUser: onSelectPlexHomeUser,
                onSetProfileLock: onSetProfileLock,
                validatePlexPIN: validatePlexPIN,
                onSetKidsProfile: onSetKidsProfile,
                isProfileUnlocked: isProfileUnlocked,
                onProfileUnlocked: onProfileUnlocked,
                onSetSeerrUser: onSetSeerrUser,
                onSetUpAnotherDevice: onSetUpAnotherDevice,
                syncEnabled: syncEnabled,
                onSetSyncEnabled: onSetSyncEnabled,
                syncStatusSummary: syncStatusSummary,
                onSyncNow: onSyncNow,
                syncRepair: syncRepair,
                pendingSyncedServers: pendingSyncedServers,
                onIgnorePendingServer: onIgnorePendingServer,
                onSetUpPendingServer: onSetUpPendingServer,
                metadataSettings: metadataSettings,
                navigation: settingsNavigation,
                homeRowAccounts: accounts
            )
            .settingsPageBackground()
            .environment(Self.subtitleStyleDestination)
            #if os(tvOS)
            .environment(\.makeHDMIAudioTestPlayer, { [audioController, themeMusicController] in
                audioController.suspendForSpeakerTest()
                themeMusicController.stop()
                return HDMIAudioTestPlayer()
            })
            #endif
    }

    private func homeTabContent(
        root: HomeTabRoot = .home,
        id: String? = nil,
        isActive: Bool? = nil
    ) -> some View {
            let _ = PlozzBodyRate.tick("homeTabContent")
            return HomeTab(
                root: root,
                accounts: accounts,
                upcomingAccounts: upcomingAccounts,
                upcomingWatchlist: upcomingWatchlist,
                refreshWatchlist: refreshWatchlist,
                isProfileAuthorized: isLiveTVProfileAuthorized,
                configuredServerCount: displayAccounts.count,
                libraryPreferencesNamespace: liveTVPreferencesNamespace,
                detailSnapshotCache: detailSnapshotCache,
                authenticatedHTTPResolver: authenticatedHTTPResolver,
                networkFileResolver: networkFileResolver,
                seer: seer,
                activeSeerrIdentity: seer.requestIdentity,
                activeSeerrUserName: seer.requestAccountName,
                confirmAdminRequest: profiles.count > 1
                    && seer.needsAdminConfirmation,
                homeVisibility: homeVisibility,
                homeLayoutStore: homeLayoutStore,
                homeContentStore: homeContentStore,
                heroSettings: heroSettingsModel,
                heroBackground: heroBackgroundModel,
                heroTrailerController: heroTrailerController,
                onPollShares: onPollShares,
                heroRuntime: homeHeroRuntime,
                navigationStyle: navigationStyle,
                behavior: subtitleBehaviorModel.settings,
                style: subtitleStyleModel.style,
                playbackSettings: playbackModel.settings,
                subtitlePolicy: subtitlePolicyModel.resolvedPolicy(behavior: subtitleBehaviorModel.settings),
                audioPolicy: audioPolicyModel.resolvedPolicy(settings: playbackModel.settings),
                seriesTrackStore: seriesTrackStore,
                spoilerSettings: spoilerModel.settings,
                showDiagnostics: diagnosticsModel.settings.isEnabled,
                homePerfOverlayEnabled: diagnosticsModel.settings.homePerformanceOverlayEnabled,
                themePalette: resolvedPalette,
                ratingsProvider: ratingsProvider,
                scrobbler: playbackScrobbler,
                enqueueWatchMutation: enqueueWatchMutation,
                watchBridge: watchBridge,
                identitySources: identitySources,
                identityRevision: identityRevision,
                pendingWatchMutations: pendingWatchMutations,
                appliedWatchRecency: appliedWatchRecency,
                onSubtitleStyleChanged: { subtitleStyleModel.style = $0 },
                playRequest: $playRequest,
                resumePrompt: $resumePrompt,
                pendingPlaylistOrigin: $pendingPlaylistOrigin,
                pendingPersonRoute: $pendingPersonRoute,
                pendingTitleRoute: $pendingTitleRoute,
                isActiveTab: isActive ?? isActiveTab(.home),
                runtime: homeRuntime
            )
            .id(id ?? homeScopeKey)
            .environment(\.openWatchlist, openWatchlist)
            .environment(\.openHomeCustomization, openHomeCustomization)
    }

    private var musicTabContent: some View {
        MusicAvailabilityScope(
            availability: musicAvailability,
            accounts: accounts,
            profileID: activeProfile.id,
            controller: audioController,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            appTheme: themeModel.theme,
            musicPlayer: musicPlayerModel,
            showNowPlaying: $showNowPlaying
        )
    }

    private func searchTabContent(isActive: Bool? = nil) -> some View {
            let runtime = homeRuntime
            return SearchTab(
                accounts: accounts,
                musicAvailability: musicAvailability, audioController: audioController, showNowPlaying: $showNowPlaying,
                isProfileAuthorized: isLiveTVProfileAuthorized,
                profileID: activeProfile.id,
                navigationStyleModel: navigationStyleModel,
                libraryPreferencesNamespace: liveTVPreferencesNamespace,
                upcomingAccounts: upcomingAccounts,
                pendingWatchMutations: pendingWatchMutations,
                detailSnapshotCache: detailSnapshotCache,
                authenticatedHTTPResolver: authenticatedHTTPResolver,
                networkFileResolver: networkFileResolver,
                seer: seer,
                activeSeerrIdentity: seer.requestIdentity,
                activeSeerrUserName: seer.requestAccountName,
                confirmAdminRequest: profiles.count > 1
                    && seer.needsAdminConfirmation,
                homeVisibility: homeVisibility,
                behavior: subtitleBehaviorModel.settings,
                style: subtitleStyleModel.style,
                playbackSettings: playbackModel.settings,
                subtitlePolicy: subtitlePolicyModel.resolvedPolicy(behavior: subtitleBehaviorModel.settings),
                audioPolicy: audioPolicyModel.resolvedPolicy(settings: playbackModel.settings),
                seriesTrackStore: seriesTrackStore,
                spoilerSettings: spoilerModel.settings,
                showDiagnostics: diagnosticsModel.settings.isEnabled,
                themePalette: resolvedPalette,
                ratingsProvider: ratingsProvider,
                scrobbler: playbackScrobbler,
                enqueueWatchMutation: enqueueWatchMutation,
                watchBridge: watchBridge,
                identitySources: identitySources,
                searchTitleIndex: searchTitleIndex,
                continueWatchingSnapshot: { runtime.continueWatchingForDetail },
                onSubtitleStyleChanged: { subtitleStyleModel.style = $0 },
                playRequest: $playRequest,
                resumePrompt: $resumePrompt,
                pendingPersonRoute: $pendingPersonRoute,
                pendingTitleRoute: $pendingTitleRoute,
                isActiveTab: isActive ?? isActiveTab(.search),
                dictatedTerm: $pendingSearchTerm
            )
            .id(homeScopeKey)
    }

    private var shellContent: some View {
        SettingsNavigationShell(
            style: navigationStyle, showsSettings: isActiveTab(.settings)
        ) { style in
            navigationShell(style: style)
        }
    }

    @ViewBuilder
    private func navigationShell(style: NavigationStyle) -> some View {
        switch style {
        case .rail:
            railShell
        case .sidebar:
            nativeSidebarShell
        case .tabBar:
            topBarShell
        }
    }

    private var activeDestinationKey: String {
        navigationStyle == .tabBar
            ? resolvedSelectedTab.storageValue
            : activeLibraryNavigationDestination.storageValue
    }

    private var topBarAvailabilityKey: String {
        navigationStyle.rawValue + "|" + topBarDestinations.map(\.storageValue).joined(separator: "|")
    }

    private func openPersonFromPlayer(_ person: MediaPerson, _ accountID: String?) {
        playRequest = nil
        pendingPersonRoute = PersonRoute(person: person, sourceAccountID: accountID)
    }

    private func openTitleFromPlayer(_ item: MediaItem) {
        playRequest = nil
        pendingTitleRoute = item
    }

    private var isLiveTVDestinationActive: Bool {
        navigationStyle == .tabBar
            ? resolvedSelectedTab == .liveTV
            : activeLibraryNavigationDestination == .liveTV
    }

    private func updateLiveTVChrome(_ expanded: Bool) {
        guard navigationStyle != .sidebar, isLiveTVDestinationActive else {
            return
        }
        navigationChrome.setStackDepth(expanded ? 1 : 0)
    }

    private func nativeDestinationContent(
        _ destination: NavigationRailDestination,
        isActive: Bool,
        libraryEntry: NavigationRailLibraryEntry?,
        libraries: [AggregatedLibrary],
        preloadsLiveTV: Bool = false
    ) -> AnyView {
        switch destination {
        case .home:
            return AnyView(
                homeTabContent(isActive: isActive)
            )
        case .watchlist:
            return AnyView(watchlistTabContent(
                isActive: isActive
            ))
        case .upcoming:
            return AnyView(homeTabContent(
                root: .upcoming, id: "\(homeScopeKey)|upcoming", isActive: isActive
            ))
        case .liveTV:
            return AnyView(LiveTVShellDestination(
                isActive: isActive,
                preloadsCatalog: preloadsLiveTV,
                profileID: activeProfile.id,
                preferencesNamespace: liveTVPreferencesNamespace,
                accountsProviders: accountsProviders,
                authenticatedHTTPResolver: authenticatedHTTPResolver,
                connectServer: onAddAccount,
                didConfigurePlaylist: onConfiguredIPTVPlaylist,
                completeLibraryChannelPlayback: completeLibraryChannelPlayback,
                isProfileAuthorized: isLiveTVProfileAuthorized,
                usesNativeNavigation: true,
                onExpandedChange: updateLiveTVChrome,
                onOpenTitle: openTitleFromLiveTV
            ))
        case .search:
            return AnyView(searchTabContent(isActive: isActive))
        case .music:
            return AnyView(musicTabContent)
        case .settings:
            return AnyView(NavigationStack { settingsTabContent })
        case .allLibraries, .library:
            guard let libraryEntry else {
                return AnyView(homeTabContent(isActive: isActive))
            }
            return AnyView(libraryDestination(
                libraryEntry, isActive: isActive, libraries: libraries
            ))
        }
    }

    private func rootNavigationLabel(
        for destination: NavigationRailDestination,
        libraryEntry: NavigationRailLibraryEntry? = nil
    ) -> AnyView {
        switch destination {
        case .home:
            return AnyView(homeTabLabel)
        case .search:
            return AnyView(searchTabLabel)
        case .watchlist:
            return AnyView(watchlistTabLabel)
        case .upcoming:
            return AnyView(RootNavigationTabLabel(
                title: navigationTitles(NavigationLibraryLayout.upcomingKey, default: Text("Upcoming")),
                systemImage: "calendar", usesCompactSidebarText: navigationStyle == .sidebar
            ))
        case .liveTV:
            return AnyView(liveTVTabLabel)
        case .music:
            return AnyView(musicTabLabel)
        case .settings:
            return AnyView(settingsTabLabel)
        case .allLibraries, .library:
            guard let libraryEntry else {
                return AnyView(EmptyView())
            }
            return AnyView(Self.navigationLibraryLabel(
                libraryEntry, usesCompactSidebarText: navigationStyle == .sidebar,
                customName: navigationStyleModel.libraryLayout.customNames[libraryEntry.key]
            ))
        }
    }

    private var topBarShell: some View {
        let libraries = availableRailLibraries
        let entries = NavigationRailPlan.entries(
            visibleLibraries: libraries, layout: effectiveNavigationLayout,
            offlineAccountIDs: navigationStyleModel.offlineAccountIDs
                .union(shareScanStatusModel.offlineShareIDs)
        )
        let entriesByDestination = Dictionary(
            uniqueKeysWithValues: entries.map { ($0.destination, $0) }
        )
        let browsableLibraries = NavigationRailPlan.browsableLibraries(libraries)
        let preloadsLiveTV = topBarDestinations.contains(.liveTV) && isLiveTVProfileAuthorized()
        return TopBarNavigation(
            destinations: topBarDestinations,
            selection: selectedTab,
            preventsAccidentalExit: navigationStyleModel.preventsAccidentalExit,
            content: { destination, isActive in
                nativeDestinationContent(
                    destination, isActive: isActive,
                    libraryEntry: entriesByDestination[destination],
                    libraries: browsableLibraries,
                    preloadsLiveTV: preloadsLiveTV
                )
            },
            label: { destination in
                rootNavigationLabel(
                    for: destination, libraryEntry: entriesByDestination[destination]
                )
            },
            profile: activeProfile,
            onOpenProfileSwitcher: openProfileSwitcher,
            chrome: navigationChrome,
            pinsSettings: navigationStyleModel.libraryLayout.pinsSettingsInTopBar,
            preloadsLiveTV: preloadsLiveTV,
            waitForLiveTVPreload: { [homeRuntime] in
                if HardwarePerformanceTier.resolve().isLegacy { try await homeRuntime.waitForBackgroundWork() }
            }
        )
    }

    /// Keep tab labels and content type-erased because decoding deeply nested TabContentBuilder
    /// metadata can exhaust the tvOS stack.
    private var nativeSidebarShell: some View {
        let libraries = availableRailLibraries
        let layout = effectiveNavigationLayout
        let entries = NavigationRailPlan.entries(
            visibleLibraries: libraries, layout: layout,
            offlineAccountIDs: navigationStyleModel.offlineAccountIDs
                .union(shareScanStatusModel.offlineShareIDs)
        )
        let destinations = includingExplicitLiveTVEntry(NavigationRailPlan.destinations(
            libraryEntries: entries,
            layout: layout,
            availableKeys: NavigationDestinationDefaults.sidebar(
                visibleLibraries: libraries, hasMusic: musicAvailability.hasMusic
            )
        ))
        let selection = activeLibraryNavigationDestination(in: destinations)
        let entriesByDestination = Dictionary(
            uniqueKeysWithValues: entries.map { ($0.destination, $0) }
        )
        let browsableLibraries = NavigationRailPlan.browsableLibraries(libraries)
        let tabs = TabView(selection: nativeSidebarSelection(in: destinations)) {
            Tab(value: NativeSidebarDestination.profile) {
                AnyView(Color.clear.tvNavigationExitProtectionContent())
            } label: {
                AnyView(Label {
                    Text(verbatim: activeProfile.name)
                        .font(.system(size: 26, weight: .regular))
                } icon: {
                    ProfileAvatarView(profile: activeProfile, size: 44, rendersAsImage: true)
                })
            }

            ForEach(destinations, id: \.storageValue) { destination in
                Tab(value: NativeSidebarDestination.content(destination)) {
                    AnyView(NativeSidebarFocusDestination(
                        destination: destination,
                        selection: selection,
                        handoff: nativeSidebarFocus,
                        content: nativeDestinationContent(
                            destination,
                            isActive: selection == destination,
                            libraryEntry: entriesByDestination[destination],
                            libraries: browsableLibraries
                        )
                    )
                    .environment(\.plozzTopNavigationScroll, destination == .home ? nativeSidebarScroll : nil)
                    .tvNavigationExitProtectionContent())
                } label: {
                    rootNavigationLabel(
                        for: destination, libraryEntry: entriesByDestination[destination]
                    )
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tvNavigationExitProtection(isEnabled: navigationStyleModel.preventsAccidentalExit)
        return NativeSidebarNavigation(selection: selection, handoff: nativeSidebarFocus, content: tabs)
        .onChange(of: selection) { _, destination in
            if let request = nativeSidebarFocus.request, request.destination != destination {
                nativeSidebarFocus.cancel()
            }
        }
        .onDisappear { nativeSidebarFocus.cancel() }
    }

    private var railShell: some View {
        NavigationRailShell(
            profile: activeProfile,
            entries: railEntries,
            destinations: customRailDestinations,
            selection: libraryNavigationSelection,
            onOpenProfileSwitcher: openProfileSwitcher,
            chrome: navigationChrome,
            content: railContent,
            contentDestination: activeLibraryNavigationDestination,
            onRequireHome: { retainsExplicitHomeEntry = true }
        )
        .environment(navigationChrome)
    }

    @ViewBuilder
    private var railContent: some View {
        let showsLiveTV = activeLibraryNavigationDestination == .liveTV
        ZStack {
            railDestination
                .opacity(showsLiveTV ? 0 : 1)
                .disabled(showsLiveTV)
                .allowsHitTesting(!showsLiveTV)
                .accessibilityHidden(showsLiveTV)

            RetainedLiveTVDestination(
                isActive: showsLiveTV,
                preloads: activeNavigationDestinations.contains(.liveTV) && isLiveTVProfileAuthorized(),
                waitForPreload: { [homeRuntime] in
                    if HardwarePerformanceTier.resolve().isLegacy { try await homeRuntime.waitForBackgroundWork() }
                }
            ) {
                LiveTVShellDestination(
                    isActive: showsLiveTV,
                    preloadsCatalog: activeNavigationDestinations.contains(.liveTV) && isLiveTVProfileAuthorized(),
                    profileID: activeProfile.id,
                    preferencesNamespace: liveTVPreferencesNamespace,
                    accountsProviders: accountsProviders,
                    authenticatedHTTPResolver: authenticatedHTTPResolver,
                    connectServer: onAddAccount,
                    didConfigurePlaylist: onConfiguredIPTVPlaylist,
                    completeLibraryChannelPlayback: completeLibraryChannelPlayback,
                    isProfileAuthorized: isLiveTVProfileAuthorized,
                    onExpandedChange: updateLiveTVChrome,
                    onOpenTitle: openTitleFromLiveTV
                )
            }
            .id(activeProfile.id)
            .opacity(showsLiveTV ? 1 : 0)
            .disabled(!showsLiveTV)
            .allowsHitTesting(showsLiveTV)
            .accessibilityHidden(!showsLiveTV)
        }
    }

    @ViewBuilder
    private var railDestination: some View {
        switch activeLibraryNavigationDestination {
        case .home, .watchlist:
            homeBackedRailDestination
        case .upcoming:
            homeTabContent(
                root: .upcoming, id: "\(homeScopeKey)|upcoming", isActive: true
            )
        case .search:
            searchTabContent()
        case .liveTV:
            Color.clear
        case .music:
            musicTabContent
        case .settings:
            settingsTabContent
        case .allLibraries, .library:
            if let entry = railEntries.first(where: {
                $0.destination == activeLibraryNavigationDestination
            }) {
                libraryDestination(
                    entry, isActive: true, libraries: browsableRailLibraries
                )
            } else {
                homeTabContent()
            }
        }
    }

    private var homeBackedRailDestination: some View {
        let showsWatchlist = activeLibraryNavigationDestination == .watchlist
        return homeTabContent(
            root: showsWatchlist ? .watchlist : .home,
            id: showsWatchlist ? "\(homeScopeKey)|watchlist" : nil,
            isActive: true
        )
    }

    private func watchlistTabContent(isActive: Bool) -> some View {
        homeTabContent(
            root: .watchlist,
            id: "\(homeScopeKey)|watchlist",
            isActive: isActive
        )
    }

    @ViewBuilder
    private func libraryDestination(
        _ entry: NavigationRailLibraryEntry,
        isActive: Bool,
        libraries: [AggregatedLibrary]
    ) -> some View {
        if let library = entry.library {
            homeTabContent(
                root: .library(library.library),
                id: "\(homeScopeKey)|\(entry.key)|"
                    + librarySourceSignature(library.library),
                isActive: isActive
            )
        } else {
            homeTabContent(
                root: .allLibraries(libraries),
                id: "\(homeScopeKey)|allLibraries|"
                    + allLibrariesSourceSignature(libraries),
                isActive: isActive
            )
        }
    }

    static func navigationLibraryLabel(
        _ entry: NavigationRailLibraryEntry,
        usesCompactSidebarText: Bool = true,
        customName: String? = nil
    ) -> some View {
        let title = customName.map { Text(verbatim: $0) }
            ?? entry.library?.library.displayName ?? Text(AllLibrariesBrowse.title)
        let symbol = entry.library?.library.navigationSymbolName
            ?? "square.stack.3d.up.fill"
        let label = entry.isOffline ? title + Text(verbatim: " · ") + Text("Offline") : title
        return RootNavigationTabLabel(
            title: label, systemImage: symbol,
            usesCompactSidebarText: usesCompactSidebarText
        )
    }

    private var contentAwareShell: some View {
        shellContent
        .onAppear { refreshWatchlistNavigation() }
        .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistDidChange)) { _ in
            refreshWatchlistNavigation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistCacheDidLoad)) { _ in
            refreshWatchlistNavigation()
        }
        .onChange(of: navigationAvailability, initial: true) { _, availability in
            navigationStyleModel.automaticallyHiddenKeys = availability.automaticallyHiddenKeys
        }
        .onChange(of: navigationStyleModel.discoveredAccountIDs) { previous, current in
            settleInitialCatalogue(previous: previous, current: current)
        }
        .task(id: railLibrariesKey, priority: .utility) {
            await reloadLibrariesFromCurrentScope()
        }
    }

    private func settleInitialCatalogue(previous: Set<String>, current: Set<String>) {
        let accountIDs = Set(accounts.map(\.account.id))
        guard !hasChosenNavigationDestination, !accountIDs.isEmpty,
              accounts.allSatisfy({ $0.account.server.provider == .iptv }),
              !previous.isSuperset(of: accountIDs), current.isSuperset(of: accountIDs) else { return }
        let destinations = navigationStyle == .tabBar ? topBarDestinations : activeNavigationDestinations
        let initial = AppAdmissionNavigation.initialSelection(
            current: NavigationRailDestination.home, visible: destinations,
            liveTV: .liveTV, fallback: .settings, admission: admissionContext,
            hasPendingLiveTVEntry: pendingStandaloneLiveTVEntry,
            prefersLiveTV: navigationAvailability.prefersLiveTV
        )
        selectedTabRaw = initial.storageValue
        railSelectionRaw = initial.storageValue
        libraryNavigationEntryOverride = nil
    }

    private var routedShellBase: some View {
        contentAwareShell
        .homeLiveTVScope(
            profileID: activeProfile.id, namespace: liveTVPreferencesNamespace,
            accounts: accountsProviders, isAuthorized: isLiveTVProfileAuthorized,
            navigate: {
                guard isLiveTVProfileAuthorized() else { return false }
                if HomeLiveTVRuntime.model(profileID: activeProfile.id).spokenRequest != nil {
                    playRequest = nil
                    resumePrompt = nil
                    pendingPlaylistOrigin = nil
                    showNowPlaying = false
                }
                retainsExplicitLiveTVEntry = true
                if navigationStyle == .tabBar {
                    selectedTab.wrappedValue = .liveTV
                } else {
                    libraryNavigationSelection.wrappedValue = .liveTV
                }
                return true
            }
        )
        .onChange(of: pendingStandaloneLiveTVEntry, initial: true) { _, _ in
            settleFreshLaunch()
            settleStandaloneStartup()
        }
        .onChange(of: settingsEntryRequested, initial: true) { _, requested in
            guard requested else { return }
            hasChosenNavigationDestination = true
            recordedProcessLaunch = Self.processLaunch
            selectedTabRaw = NavigationRailDestination.settings.storageValue
            railSelectionRaw = NavigationRailDestination.settings.storageValue
            libraryNavigationEntryOverride = .settings
            onConsumeSettingsEntry()
        }
        #if os(tvOS)
        .onContinueUserActivity(LiveTVGuideButton.activityType) { _ in openLiveTVGuide() }
        .onReceive(NotificationCenter.default.publisher(for: HomeViewPlaybackHandoff.requested)) { _ in
            playRequest = nil
            resumePrompt = nil
            pendingPlaylistOrigin = nil
        }
        .onChange(of: audioController.presentationRequest?.id, initial: true) { _, id in
            guard let id, let command = audioController.consumePresentation(id),
                  isLiveTVProfileAuthorized(), audioController.hasActivePlayback else { return }
            showNowPlaying = command != .minimize
        }
        .onChange(of: audioController.hasActivePlayback) { _, active in
            if !active { showNowPlaying = false }
        }
        .onChange(of: homeRuntime.mediaLinkPresentationReady && scenePhase == .active && isLiveTVProfileAuthorized()
                  ? searchInbox?.pending?.id : nil, initial: true) { _, id in
            if let id { openDictatedSearch(id) }
        }
        #endif
    }

    private var routedShell: some View {
        routedShellBase
        .background {
            ScreenshotTabRouter(
                director: homeRuntime.screenshotDirector,
                onSelect: { name in
                    guard let tab = MainTab(rawValue: name) else { return }
                    if navigationStyle == .tabBar {
                        selectedTab.wrappedValue = destination(for: tab)
                    } else {
                        libraryNavigationSelection.wrappedValue = destination(for: tab)
                    }
                }
            )
        }
        .background {
            LiveTVLinkOpenRouter {
                guard activeNavigationDestinations.contains(.liveTV), isLiveTVProfileAuthorized() else { return false }
                playRequest = nil
                resumePrompt = nil
                pendingPlaylistOrigin = nil
                showNowPlaying = false
                if navigationStyle == .tabBar {
                    selectedTab.wrappedValue = .liveTV
                } else {
                    libraryNavigationSelection.wrappedValue = .liveTV
                }
                return true
            }
        }
        #if DEBUG
        .background {
            LiveTVDebugRemoteOpenRouter {
                guard activeNavigationDestinations.contains(.liveTV), isLiveTVProfileAuthorized() else { return false }
                if navigationStyle == .tabBar {
                    selectedTab.wrappedValue = .liveTV
                } else {
                    libraryNavigationSelection.wrappedValue = .liveTV
                }
                return true
            }
        }
        #endif
        .background {
            HomeRequestDestinationRouter(
                pendingPlay: homeRuntime.pendingPlay,
                screenshotDirector: homeRuntime.screenshotDirector,
                onMediaLink: { showNowPlaying = false },
                onRequireHome: requireHomeDestination
            )
        }
        .background {
            TopShelfSettingsObserver(runtime: homeRuntime)
        }
        .onChange(of: resolvedRailSelection) { _, _ in
            guard navigationStyle != .tabBar else { return }
            persistPrunedRailSelection()
        }
        .onChange(of: navigationStyle) { previous, current in
            if previous == .tabBar, current != .tabBar {
                let tab = resolvedSelectedTab
                libraryNavigationEntryOverride = tab
            } else if current == .tabBar {
                libraryNavigationEntryOverride = nil
                persistPrunedTopBarSelection()
            }
        }
        .onChange(of: topBarAvailabilityKey, initial: true) { _, _ in
            guard navigationStyle == .tabBar else { return }
            persistPrunedTopBarSelection()
        }
        // A missing library resolves to Home both before and after discovery, so observing
        // only the resolved selection misses completion.
        .onChange(of: railLibrariesLoaded) { _, _ in
            if navigationStyle == .tabBar {
                persistPrunedTopBarSelection()
            } else {
                persistPrunedRailSelection()
            }
        }
        .onChange(of: activeDestinationKey, initial: true) { _, destination in
            if let selected = NavigationRailDestination(storageValue: destination) {
                retainsActiveWatchlist = selected == .watchlist
                releaseExplicitLiveTVEntry(ifLeavingFor: selected)
            }
            MainThreadStallProbe.context = CrashReportScreen(context: destination).rawValue
            HandoffDiagnostics.emit(
                "NAVIGATION event=screen style=\(navigationStyle.rawValue) screen=\(CrashReportScreen(context: destination).rawValue)")
            BrowseDiagnostics.event("screen tab=\(destination)")
            PersonDiagnostics.armLatchIfTracing()
            HeroArtDiagnostics.armLatchIfTracing()
        }
        .onChange(of: homeScopeKey) { previous, current in
            pendingSearchTerm = nil
            PlozzLog.boot(
                "ScopeKey CHANGED accounts=\(accounts.count) "
                + "fromLen=\(previous.count) toLen=\(current.count) to=\(current.prefix(120))"
            )
            homeHeroRuntime.resetForSourceScopeChange()
            onWarmIdentityIndex()
        }
    }

    private var playbackShell: some View {
        routedShell
        .environment(\.detailPlaybackPreparationAllowed, playRequest == nil && resumePrompt == nil && !showNowPlaying)
        .plozzFullScreenCover(isPresented: $showNowPlaying) {
            NowPlayingView(
                controller: audioController,
                appTheme: themeModel.theme,
                musicPlayer: musicPlayerModel
            )
        }
        .playerHost(
            playRequest: $playRequest,
            resumePrompt: $resumePrompt,
            pendingPlaylistOrigin: $pendingPlaylistOrigin,
            accounts: accounts,
            metadataLanguage: { (profileSettings.appLanguageModel.language.locale ?? .current).identifier },
            networkFileResolver: networkFileResolver,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            offlinePlaybackResolver: offlinePlaybackResolver,
            behavior: subtitleBehaviorModel.settings,
            style: subtitleStyleModel.style,
            playbackSettingsModel: playbackModel,
            circadian: nightShiftModel,
            playbackPreferences: PlaybackPreferencesStore(namespace: liveTVPreferencesNamespace),
            spoilerSettings: spoilerModel.settings,
            subtitlePolicy: subtitlePolicyModel.resolvedPolicy(behavior: subtitleBehaviorModel.settings),
            audioPolicy: audioPolicyModel.resolvedPolicy(settings: playbackModel.settings),
            seriesTrackStore: seriesTrackStore,
            subtitleProfileID: activeProfile.id,
            isKids: activeProfile.isKids,
            disabledLibraryKeys: homeVisibility.visibility.disabledKeys,
            versionPreferences: VersionPreferenceStore(namespace: liveTVPreferencesNamespace),
            scrobbler: playbackScrobbler,
            watchBridge: watchBridge,
            identitySources: identitySources,
            showDiagnostics: diagnosticsModel.settings.isEnabled,
            themePalette: resolvedPalette,
            onSubtitleStyleChanged: { subtitleStyleModel.style = $0 },
            onOpenPerson: openPersonFromPlayer,
            onOpenTitle: openTitleFromPlayer,
            cinemaActions: CinemaPreviewActionBar.factory(
                profileID: activeProfile.id, profiles: sourceProfiles, accounts: accountsProviders,
                isAuthorized: isLiveTVProfileAuthorized, identitySources: identitySources,
                handler: mediaItemActionHandler, seer: seer, status: transientStatusPresenter
            ),
            continueWatching: { [homeRuntime] in homeRuntime.continueWatchingRow },
            seer: seer
        )
    }

    var body: some View {
        let _ = plozzPrintChanges { Self._printChanges() }
        let _ = PlozzBodyRate.tick("MainTabView")
        return playbackShell
        .homeAmbientGradientScope(homeRuntime.scopeKey)
        .environment(\.profileSourceGuideStore, { id in
            guard sourceProfiles?.activeProfileID == id, activeProfile.id == id else { return nil }
            return LiveTVSourceStorage.approvalAwareStore(profileID: id, namespace: liveTVPreferencesNamespace)
        })
        .environment(\.profileSourceDestination, sourceDestination)
        .environment(\.profileSourcePlaylists, { AnyView(profileLiveSection(.profilePlaylists)) })
        #if os(tvOS)
        .background(
            TVProfilePlaybackPresence(
                isActive: playRequest != nil || showNowPlaying || audioController.isPlaying
            )
            .frame(width: 0, height: 0)
        )
        #endif
        .themeMusicScope(
            controller: themeMusicController,
            trailerController: heroTrailerController,
            model: themeMusicModel,
            background: heroBackgroundModel.settings,
            isBlocked: audioController.hasActivePlayback || heroTrailerController.isPlaying
                || heroTrailerController.isPlaybackSuppressed || playRequest != nil
                || isLiveTVDestinationActive,
            authorization: themeMusicAuthorization,
            authenticatedHTTPResolver: authenticatedHTTPResolver
        )
        .environment(\.themeMusicPreviewResolver, {
            try await ThemeMusicPreviewResolver.resolve(
                content: homeRuntime.homeViewModel.existingValue(forKey: homeRuntime.scopeKey)?.state.value,
                accounts: currentAccounts()
            )
        })
        .environment(
            \.seasonRequestContextID,
            "\(seer.connectionRevision)|\(activeProfile.id)|\(activeProfile.seerrUserID.map(String.init) ?? "admin")|\(activeProfile.seerrServerIdentity?.canonicalURL ?? "")"
        )
        .environment(heroTrailerController)
        .environment(\.heroTrailerPlayerFactory, HeroTrailerPlayerFactory { player, title, showsControls, dismiss in
            BorrowedTrailerPlayer(
                player: player, title: title, showsControls: showsControls,
                playbackSettings: playbackModel, circadian: nightShiftModel, palette: resolvedPalette, onDismiss: dismiss
            )
        })
        .onChange(of: isLiveTVProfileAuthorized(), initial: true) { _, authorized in
            if authorized {
                heroTrailerController.resumeAfterPlayback(owner: profileTrailerSuppressionID)
            } else {
                heroTrailerController.suspendForPlayback(owner: profileTrailerSuppressionID)
                heroTrailerController.stop()
            }
        }
        .environment(heroBackgroundModel)
        .onChange(of: artworkPolicy.forArea(.music), initial: true) { _, policy in
            audioController.updateArtworkPolicy(policy)
        }
        .onChange(of: playRequest != nil) { _, videoStarting in
            heroTrailerController.setPaused(videoStarting)
        }
        .onChange(of: heroBackgroundModel.settings, initial: true) { _, settings in
            if !settings.homeTrailerPlaybackEnabled && !settings.detailTrailerEnabled {
                heroTrailerController.stop()
            }
        }
        .onChange(of: activeDestinationKey) {
            themeMusicController.fadeOutAndStop()
            heroTrailerController.stop()
        }
        .environment(musicPlayerModel)
        .environment(uiDensityModel)
        .environment(cardStyleModel)
        .environment(playbackModel)
        .environment(\.discPlaybackDefault, playbackModel.settings.discPlayback)
        .environment(watchStatusIndicatorModel)
        .environment(navigationStyleModel)
        .environment(transparencyModel)
        .environment(heroSettingsModel)
        .environment(shareScanStatusModel)
        .onChange(of: showsMusicDestination, initial: true) { _, available in
            guard available, !hasChosenNavigationDestination, !settingsEntryRequested,
                  navigationAvailability.prefersMusic else { return }
            recordedProcessLaunch = Self.processLaunch
            selectedTabRaw = NavigationRailDestination.music.storageValue
            railSelectionRaw = NavigationRailDestination.music.storageValue
            libraryNavigationEntryOverride = .music
        }
        .task(id: accounts.map(\.account.id), priority: .utility) {
            do { try await homeRuntime.waitForBackgroundWork() }
            catch is CancellationError { return }
            catch { assertionFailure("Unexpected Home navigation error: \(error)"); return }
            guard !Task.isCancelled else { return }
            onWarmIdentityIndex()
        }
        .task(id: musicProbeKey) {
            musicAvailability.seedFromCache(accounts: accounts, visibility: homeVisibility.visibility)
        }
        .task(id: musicProbeKey, priority: .utility) {
            guard scenePhase == .active else { return }
            do { try await homeRuntime.waitForBackgroundWork() }
            catch is CancellationError { return }
            catch { assertionFailure("Unexpected Home navigation error: \(error)"); return }
            guard !Task.isCancelled, scenePhase == .active else { return }
            await musicAvailability.probe(accounts: accounts, visibility: homeVisibility.visibility)
            guard showsMusicDestination else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, showsMusicDestination else { return }
            await MusicLandingPrefetch.warm(
                accounts: musicAvailability.currentDetectedAccounts(in: accounts),
                visibleLibraryIDs: musicAvailability.visibleLibraryIDs,
                profileID: activeProfile.id
            )
        }
        .mediaItemActionHandler(mediaItemActionHandler)
        .onChange(of: syncServices.publicMetaDB?.catalogNavigation?.id) { _, _ in
            guard let item = syncServices.publicMetaDB?.consumeCatalogNavigation() else { return }
            openTitleFromLiveTV(item)
        }
        .liveTVGuideAutoUpdate(
            accountIDs: accounts.map(\.account.id),
            authorizationID: accountsProviders.liveTVAuthorizationID,
            isAuthorized: activeNavigationDestinations.contains(.liveTV) && isLiveTVProfileAuthorized(),
            namespace: liveTVPreferencesNamespace,
            resolver: accountsProviders.liveTVProviderResolver(),
            sources: LiveTVChannelLogoRuntime.serverSourcesLoader(
                profileID: activeProfile.id, namespace: liveTVPreferencesNamespace
            )
        )
    }

    @MainActor
    private func reloadLibrariesFromCurrentScope(changedAccountID: String? = nil) async {
        let navigation = navigationStyleModel
        let authorizationID = accountsProviders.liveTVAuthorizationID
        let scopedAccounts = currentAccounts()
        if !railLibraries.isEmpty { railLibrariesLoaded = true }
        let loaded = await discovery.refreshNavigationLibraries(
            from: scopedAccounts, expectedAccountIDs: Set(accountsProviders.navigationAccounts.map(\.id)),
            navigation: navigation, settings: librariesStore,
            changedAccountID: changedAccountID,
            isCurrent: {
                navigationStyleModel === navigation
                    && accountsProviders.liveTVAuthorizationID == authorizationID
            }
        )
        if loaded { railLibrariesLoaded = true }
    }

    @MainActor
    private func scheduleLibraryReloadFromCurrentScope(changedAccountID: String) {
        Task { @MainActor in
            await reloadLibrariesFromCurrentScope(changedAccountID: changedAccountID)
        }
    }

    private var musicProbeKey: [[String]] {
        [[activeProfile.id, scenePhase == .active ? "active" : "inactive"],
         accounts.map(MusicContext.viewerKey), accounts.map(\.account.connectionScopeKey),
         homeVisibility.visibility.disabledKeys.sorted()]
    }
}
#endif
