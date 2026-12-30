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

/// Keep the typed environment dependency stable across Settings redraws.
@MainActor
private struct LiveTVSettingsSourcesScope<Content: View>: View {
    let content: Content
    @State private var sources: LiveTVSettingsSources

    init(
        content: Content,
        profileID: String,
        preferencesNamespace: String?,
        accountsProviders: AccountsProvidersModel,
        isPresented: @escaping @MainActor () -> Bool,
        isProfileAuthorized: @escaping @MainActor () -> Bool,
        connectServer: @escaping () -> Void,
        didConfigurePlaylist: @escaping () -> Void
    ) {
        self.content = content
        _sources = State(initialValue: LiveTVSettingsSources { preferences in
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

/// The signed-in experience: Home, Search and Settings tabs, with item-detail
/// navigation and full-screen playback.
///
/// Home and Search are **unified across every active account/provider** via the
/// aggregation seam (`[ResolvedAccount]`). Each merged item/library is tagged
/// with its owning account so a tapped result routes to the correct provider.
/// Settings exposes account management, the customizable Home-libraries
/// checklist, and caption/spoiler/theme settings.
/// Bundles Settings maintenance actions into one value so the (very large)
/// `MainTabView` initializer takes a single argument for them rather than several
/// — keeping the call site within the Swift type-checker's time budget.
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

/// Keep Settings mounted while its style picker saves a new preference.
/// Replace the shell only after leaving Settings, without reparenting its pages.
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
    /// Stable identifiers for the root tabs, used to persist and restore the
    /// selected tab across MainTabView being rebuilt (see `selectedTab`).
    /// The pending person route, visible ONLY to the tab that is showing.
    ///
    /// Both tabs observe the same value, so without this gate both would push
    /// the same page and the hidden one would keep it on its stack.
    /// Whether `tab` is the one on screen. A plain `Bool` rather than a
    /// tab-gated `Binding`, and that difference is the point — see below.
    private func isActiveTab(_ tab: MainTab) -> Bool {
        // Custom rail and native sidebar both select `NavigationRailDestination`.
        // Under either one, "is this the visible stack" is a question about that
        // selection rather than the fixed top-bar TabView. Getting this wrong lets
        // a hidden stack consume the player's pending person/title hand-off.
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

    /// Native sidebar includes one action-like route (`profile`) beside normal
    /// destinations. Selecting profile raises RootView's existing top-level
    /// ProfileSelectionView; the binding deliberately keeps the current content
    /// destination selected so Cancel returns to it.
    private enum NativeSidebarDestination: Hashable {
        case profile
        case content(NavigationRailDestination)
    }

    /// Performs the capture rig's tab requests. See ``ScreenshotDirector``.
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

    /// Makes the visible Home-backed stack the single owner of Top Shelf and
    /// screenshot navigation requests.
    ///
    /// Native sidebar can keep one HomeTab alive per visited library. Letting all
    /// of them observe shared request objects creates a race; active-gating alone
    /// leaves requests latched while Search/Music/Settings is selected. This leaf
    /// first routes the shell to Home. The one HomeTab that becomes active then
    /// consumes the request, while hidden tabs remain inert.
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

    /// Remains mounted while Settings is open, even when Home's view is not.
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
    /// The detail-snapshot cache scoped to the active content identity (profile +
    /// accounts + Plex Home-user generation), injected from `RootView` so every
    /// detail destination shares one identity-isolated instance instead of the
    /// process-global `.shared` cache (which leaked snapshots across identities).
    let detailSnapshotCache: DetailSnapshotCache
    /// Resolves the active accounts at action time for retained Settings
    /// destinations whose render-time `accounts` snapshot may be stale.
    let currentAccounts: @MainActor () -> [ResolvedAccount]
    let networkFileResolver: any MediaTransportNetworkFileResolving
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    /// Offline-download seam: when a completed download exists for the item,
    /// playback is rewritten to the local file. `nil` = offline is a no-op.
    let offlinePlaybackResolver: (any OfflinePlaybackResolving)?
    /// Subtitle behaviour (mode / language / auto-download) and appearance
    /// (`SubtitleStyle`) split out of the retired `CaptionSettings`. Behaviour
    /// feeds the policy resolver; style seeds the player + live overlay.
    let profileSettings: ProfileSettingsModel
    let syncServices: SyncServices
    private var subtitleBehaviorModel: SubtitleBehaviorModel { profileSettings.subtitleBehaviorModel }
    private var subtitleStyleModel: SubtitleStyleModel { profileSettings.subtitleStyleModel }
    private static let subtitleStyleDestination = SubtitleStyleSettingsDestination { style, isLiveTV in
        AnyView(SubtitleStyleSettingsView(style: style, isLiveTV: isLiveTV))
    }
    private var spoilerModel: SpoilerSettingsModel { profileSettings.spoilerModel }
    private var playbackModel: PlaybackSettingsModel { profileSettings.playbackModel }
    /// Per-profile per-content-type subtitle policy overrides, threaded into the
    /// player (resolved against the caption base) and into Settings for editing.
    private var subtitlePolicyModel: SubtitlePolicyModel { profileSettings.subtitlePolicyModel }
    /// Per-profile per-content-type audio-language overrides, threaded into the
    /// player (resolved against the playback base) and into Settings for editing.
    private var audioPolicyModel: AudioPolicyModel { profileSettings.audioPolicyModel }
    private var themeModel: ThemeSettingsModel { profileSettings.themeModel }
    private var themeMusicModel: ThemeMusicSettingsModel { profileSettings.themeMusicModel }
    private var heroBackgroundModel: HeroBackgroundSettingsModel { profileSettings.heroBackgroundModel }
    /// Per-profile remembered per-series audio/subtitle selections, threaded into
    /// the player so a manual track switch sticks across that show's episodes.
    let seriesTrackStore: any SeriesTrackPreferenceStoring
    private var diagnosticsModel: DiagnosticsSettingsModel { profileSettings.diagnosticsModel }
    /// App-wide, opt-in crash-reporting consent (off by default). Threaded into
    /// Settings ▸ Help & Diagnostics so the household can turn it on/off.
    let crashReportingModel: CrashReportingSettingsModel
    /// Whether this build has a crash-reporting endpoint baked in; drives whether
    /// the opt-in toggle is enabled or shown disabled with a note.
    let crashReportingConfigured: Bool
    private var musicPlayerModel: MusicPlayerSettingsModel { profileSettings.musicPlayerModel }
    /// Per-profile UI density, injected into the environment below so the
    /// Settings ▸ Appearance picker can edit it.
    private var uiDensityModel: UIDensitySettingsModel { profileSettings.uiDensityModel }
    /// Per-profile media card style, edited in Settings ▸ Appearance ▸ Display.
    /// Injected into the environment for the Settings editor; card rendering reads
    /// `\.plozzCardStyle` (installed at the app root in RootView).
    private var cardStyleModel: CardStyleSettingsModel { profileSettings.cardStyleModel }
    /// Per-profile watch-status indicator (a "watched" check badge vs an
    /// "unwatched" corner flag), edited in Settings ▸ Appearance ▸ Display.
    /// Injected into the environment for the Settings editor; card rendering reads
    /// `\.plozzWatchStatusIndicator` (installed at the app root in RootView).
    private var watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel { profileSettings.watchStatusIndicatorModel }
    /// Per-profile navigation chrome (top bar vs. sidebar), edited in Settings ▸
    /// Appearance ▸ Display. This view reads its `style` to pick the `TabViewStyle`;
    /// the Settings editor binds the model, and chrome-sensitive views elsewhere
    /// read `\.plozzNavigationStyle` (installed at the app root in RootView).
    private var navigationStyleModel: NavigationStyleSettingsModel { profileSettings.navigationStyleModel }
    /// Per-profile transparency (liquid glass) preference, edited in Settings ▸
    /// Appearance ▸ Display. Injected into the environment for the Settings editor;
    /// the resolved value drives `\.plozzReduceTransparency` (installed in RootView).
    private var transparencyModel: TransparencyPreferenceModel { profileSettings.transparencyModel }
    /// Per-profile Home hero (featured carousel) settings, edited in
    /// Settings ▸ Home display. Threaded into `HomeTab` to drive the carousel and
    /// into Settings for editing.
    private var heroSettingsModel: HeroSettingsModel { profileSettings.heroSettingsModel }
    /// App-wide media-share scan/enrich status, injected into the environment so
    /// Home shows an "Updating library…" banner and Settings shows last-scanned.
    let shareScanStatusModel: ShareScanStatusModel
    /// Per-profile Night Shift settings, edited in Settings ▸ Night Shift. Its
    /// overlay is installed at the app root (RootView); here it's only threaded
    /// into Settings for editing.
    private var nightShiftModel: NightShiftSettingsModel { profileSettings.nightShiftModel }
    /// App-scoped audio engine, owned by `AppState` so it survives the per-profile
    /// subtree rebuild (this view is re-created with a new `.id` on profile switch).
    let audioController: AudioPlaybackController
    private var homeVisibility: HomeLibraryVisibilityModel { profileSettings.homeLibraryVisibilityModel }
    /// Per-profile store for the last-rendered Home row structure, used to seed
    /// the loading skeleton so it matches the user's real Home before content
    /// arrives. Constructed with the active profile's namespace by `RootView`.
    let homeLayoutStore: HomeLayoutStoring
    /// Per-profile store for the last successful Home content snapshot. Stable rows
    /// paint immediately; volatile Continue Watching and mixed heroes wait for fresh
    /// aggregation. Constructed with the active profile's namespace by
    /// `RootView` (same lifecycle as `homeLayoutStore`).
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
    let isLiveTVProfileAuthorized: @MainActor () -> Bool
    let watchBridge: WatchOutboxBridge
    /// Snapshot of the durable outbox's not-yet-confirmed plays, so Home's Continue
    /// Watching row reflects in-app plays the servers haven't recorded yet
    /// (r8-cw-outbox-patch).
    let pendingWatchMutations: @Sendable () async -> [WatchMutation]
    /// Recently-applied in-progress resume writes, so Home's Continue Watching row
    /// can clamp a server's drain-time timestamp inflation back down to the real
    /// play time (h2-cw-clamp).
    let appliedWatchRecency: @Sendable () async -> [String: AppliedResumeRecord]
    let displayAccounts: [Account]
    let activeAccountID: String?
    let profiles: [Profile]
    let activeProfile: Profile
    /// Exact namespace owned by the active profile. `nil` is meaningful: it is
    /// the recorded owner of legacy un-suffixed preference keys.
    let liveTVPreferencesNamespace: String?
    /// Bumps when the effective Plex identity changes. Part of `homeScopeKey`,
    /// because switching "watching as" changes whose rows these are without
    /// changing the profile or the account list.
    let plexIdentityGeneration: Int
    let automaticSignIn: AutomaticSignInSettings
    /// Session-scoped handles for the Home tab, assembled by `RootView`. Stored
    /// rather than computed here on purpose: this view's body is a `TabView`
    /// with four large tabs, and it sits close enough to the Swift
    /// type-checker's budget that one extra computed value in it fails the
    /// build outright.
    let homeRuntime: HomeTabRuntime
    var upcomingAccounts: @MainActor () -> [ResolvedAccount] = { [] }
    var upcomingWatchlist: @MainActor () -> [MediaItem] = { [] }
    var refreshWatchlist: @MainActor () async -> Void = {}
    let isAccountIncludedInActiveProfile: (String) -> Bool
    let onSetAccountIncluded: (String, Bool) -> Void
    let onSaveProfile: (ProfileDraft) -> Void
    var onCreateProfile: (ProfileDraft) -> Void = { _ in }
    /// Live cosmetics-only persistence for editing an existing profile (see
    /// `AppState.updateProfileCosmetics`), so the editor can auto-save.
    let onUpdateProfileCosmetics: (ProfileDraft) -> Void
    let onDeleteProfile: (String) -> Void
    let onAddAccount: () -> Void
    var onAddUser: (MediaServer) -> Void = { _ in }
    let onRemoveAccount: (Account) -> Void
    let onRemoveAccountEverywhere: (Account) -> Void
    var offersRemoveEverywhere: Bool = false
    let onRescanShare: (String) -> Void
    /// Lets Home poke the media shares on a timer, so content that arrives while
    /// the viewer sits there is noticed. Injected like `onRescanShare` rather than
    /// reached through an environment object.
    let onPollShares: () -> Void
    let onSignOutAll: () -> Void
    let onSwitchProfile: () -> Void
    let debugActions: DebugSettingsActions
    let plexHomeUsersFetcher: (String) async -> [PlexHomeUser]
    let onSelectPlexHomeUser: (String, PlexHomeUser?) -> Void
    /// Sets or clears a profile's PIN gate. Defaulted so previews/tests can omit it.
    var onSetProfileLock: (String, ProfileLock?) -> Void = { _, _ in }
    var validatePlexPIN: (String, String) async -> PlexPINValidationResult = {
        _, _ in .unavailable
    }
    /// Marks a profile as restricted (or lifts it).
    var onSetKidsProfile: (String, Bool) -> Void = { _, _ in }
    /// Whether a profile's PIN has been proved this run.
    var isProfileUnlocked: (String) -> Bool = { _ in true }
    /// Records that a profile's PIN was just proved.
    var onProfileUnlocked: (String) -> Void = { _ in }
    /// Maps a household profile to a Seerr user (or clears it) — forwarded to the
    /// Settings "requests are made as" list.
    var onSetSeerrUser: (String, SeerUser?) -> Void = { _, _ in }
    /// Step 6 metadata settings surface (providers/attribution/diagnostics/cache),
    /// forwarded to `SettingsView`. Defaulted so previews/tests can omit it.
    var metadataSettings: MetadataSettingsDependencies? = nil
    /// The shared source-of-truth lookup: a title → its full cross-server source
    /// set from the eager identity index. Threaded into Home/Search/Browse merging,
    /// the detail picker and the watch fan-out so all read one consistent set.
    let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    var searchTitleIndex: IdentityIndexSnapshotStore?
    /// The identity index's publish counter, threaded to the cross-server browse so
    /// a long merge re-folds when the index grows. Defaulted for previews/tests.
    var identityRevision: @Sendable () -> Int = { 0 }
    /// Kicks off (or incrementally refreshes) the identity index for the signed-in
    /// accounts. Invoked when the signed-in UI appears.
    let onWarmIdentityIndex: () -> Void
    /// Presents the tvOS "set up another device" (sender) flow. Optional so the
    /// feature can be omitted; hosted by RootView where AppState is available.
    var onSetUpAnotherDevice: (() -> Void)?

    /// Cross-device sync opt-in state + setter, forwarded to Settings.
    var syncEnabled: Bool = false
    var onSetSyncEnabled: ((Bool) -> Void)?
    /// Live sync status summary + manual sync action for the iCloud Sync page.
    var syncStatusSummary: SyncStatusProvider?
    var onSyncNow: (() -> Void)?
    var syncRepair: SyncRepairActions?
    /// Pending (needs-sign-in) synced servers + their actions.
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
    /// Owns the Settings library-discovery result as an `@Observable` reference so
    /// that a reload (which fires on Settings appearance, DURING the tab focus-flip)
    /// only re-renders the library detail pages that read it — never the Settings
    /// ROOT list. Threading the raw `LoadState` value through `SettingsView`
    /// instead rebuilt the root rows mid-flip → `setToViewXFlippedScreenShot:` UAF.
    @State private var librariesStore = DiscoveredLibrariesStore()
    @State private var musicAvailability = MusicAvailabilityModel()
    @State private var themeMusicController = ThemeMusicController()
    /// One app-level trailer player shared by the Home and detail heroes so
    /// hero→detail navigation can keep the same trailer rolling.
    @State private var heroTrailerController = HeroTrailerController()
    /// Retains loaded Hero content across tvOS tab subtree recreation.
    @State private var homeHeroRuntime = HomeHeroRuntimeState()
    /// Hosts the full-screen Now Playing player as a `fullScreenCover` on the root
    /// TabView rather than inside the Music tab's navigation stack — the latter
    /// presents unreliably under the sidebar tab style (the cover only appears
    /// after a stray Back press). Bound down into `MusicTabView`, which flips it.
    @State private var showNowPlaying = false
    @State private var profileTrailerSuppressionID = UUID()
    /// The video player is hosted here on the root `TabView` (not inside a tab's
    /// navigation stack) so it presents reliably on the FIRST trigger — the same
    /// reason `showNowPlaying` lives here. A `fullScreenCover` attached inside a
    /// NavigationStack presents a beat late (only after a stray Back press), which
    /// is why playing from deep in a media-share folder tree only fired once the
    /// user backed all the way out to Home. HomeTab/SearchTab write these bindings.
    @State private var playRequest: PlayRequest?
    @State private var resumePrompt: PlaybackResumeIntent?
    @State private var pendingPlaylistOrigin: VideoPlaylistPlaybackOrigin?
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.transientStatusPresenter) private var cinemaStatus

    /// The selected root tab, persisted so it survives MainTabView being torn
    /// down and rebuilt — e.g. the add-server flow swaps the whole root out for
    /// the onboarding chooser, and on return we want to land back on the tab the
    /// user left from (usually Settings), not reset to Home.
    @SceneStorage("mainTab.selection") private var selectedTabRaw = MainTab.home.rawValue
    /// Each chrome retains its selected destination across style changes.
    @SceneStorage("navigationRail.selection")
    private var railSelectionRaw = NavigationRailDestination.home.storageValue
    @SceneStorage("mainTab.processLaunch") private var recordedProcessLaunch = ""
    private static let processLaunch = UUID().uuidString
    /// Carries the currently-visible top-bar destination into rail/sidebar when
    /// the style changes, without erasing the separately remembered library
    /// destination. Prepared as top-bar selection changes so the first frame of
    /// a style switch does not temporarily leave Settings.
    @State private var libraryNavigationEntryOverride: NavigationRailDestination?
    /// Whether a detail page is on top of the visible destination, so the rail can
    /// step aside. Owned here and injected, so the stacks that know their depth can
    /// report it without any of them knowing about the chrome.
    @State private var navigationChrome = NavigationChromeModel()
    @State private var nativeSidebarFocus = NavigationDestinationFocusHandoff()
    @State private var nativeSidebarScroll = TopNavigationScroll()
    private var railLibraries: [AggregatedLibrary] { navigationStyleModel.contentLibraries }
    /// Whether the rail's library list reflects a real answer yet (snapshot or
    /// discovery), as opposed to the empty value it starts at.
    ///
    /// Load-bearing for persistence, not for display: before this is true, every
    /// library selection prunes to Home simply because nothing is known yet, and
    /// writing that back would destroy the viewer's remembered destination on
    /// every cold launch.
    @State private var railLibrariesLoaded = false
    /// A person page the in-player Cast card asked for, waiting to be pushed.
    ///
    /// Consumed by whichever tab is on screen — see `personRoute(for:)`. Held
    /// here because the player that raises it is presented at this level.
    @State private var pendingPersonRoute: PersonRoute?
    /// A title the in-player Cast card asked for, waiting to be pushed once the
    /// player has closed. Same hand-off as `pendingPersonRoute`.
    @State private var pendingTitleRoute: MediaItem?
    @Environment(TVSearchIntentInbox.self) private var searchInbox: TVSearchIntentInbox?
    @State private var pendingSearchTerm: String?
    @State private var retainsExplicitHomeEntry = false
    @State private var retainsExplicitWatchlistEntry = false
    /// Settings navigation identity owned above all three navigation shells.
    /// MainTabView passes the reference but never reads its path, so Settings
    /// pushes do not invalidate this large shell body.
    @State private var settingsNavigation = SettingsNavigationModel()

    private var selectedTab: Binding<NavigationRailDestination> {
        Binding(
            get: { resolvedSelectedTab },
            // Top-bar selection is deliberately separate. A viewer can leave a
            // library selected in rail/sidebar mode, use the top bar, then return
            // without that library destination being erased.
            set: {
                hasChosenNavigationDestination = true
                HandoffDiagnostics.emit("NAVIGATION event=topTabSelection previous=\(resolvedSelectedTab.storageValue) requested=\($0.storageValue)")
                recordedProcessLaunch = Self.processLaunch
                releaseExplicitLiveTVEntry(ifLeavingFor: $0)
                let destination = resolvedTopBarTab($0)
                selectedTabRaw = destination.storageValue
                // This binding can still belong to the mounted top bar after
                // Settings has saved a different style.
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

    /// Destination currently visible under native sidebar or custom rail.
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

    /// Effective selections above already render the requested destination on
    /// the first frame. Only then persist both chrome variants and acknowledge.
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

    /// Library navigation's binding, shared by custom rail and native sidebar.
    /// Reads the **pruned** selection.
    ///
    /// The rail must be told what is actually on screen, not what was last stored:
    /// when the selected destination disappears, content falls back to the first
    /// visible destination rather than an invisible Home. The setter writes the
    /// raw value, and `railShell` persists the resolved one when they diverge —
    /// otherwise a library returning later could silently yank the viewer away.
    private var libraryNavigationSelection: Binding<NavigationRailDestination> {
        // Every rail item reads this binding repeatedly during focus updates.
        // Resolve its library layout once, while retaining live selection reads.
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

    /// The feature stack owning a destination. Each library is Home-backed, but
    /// keeps its own selection identity in every navigation style.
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

    /// The remote's Guide button: bring Live TV forward, then let the player —
    /// if one is fullscreen — raise its guide over the picture.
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

    /// Opens RootView's existing profile page while preserving the destination
    /// currently on screen. RootView removes MainTabView while the picker is up,
    /// so a transient style-entry override would otherwise vanish and Cancel
    /// would restore an older library destination.
    private func openProfileSwitcher() {
        // Only the transient override needs saving. Writing the resolved selection
        // in the normal case is dangerous before library discovery completes:
        // a remembered library/music destination temporarily prunes to Home, and
        // persisting that would erase it permanently.
        if let override = libraryNavigationEntryOverride {
            railSelectionRaw = override.storageValue
            libraryNavigationEntryOverride = nil
        }
        onSwitchProfile()
    }

    /// Routes shell-level requests to the one Home stack allowed to consume them.
    private func requireHomeDestination() {
        // Home and every library root are already Home-backed and have one active
        // router. Moving them to `.home` is redundant and would permanently erase
        // the viewer's remembered library selection on a Top Shelf launch.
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

    /// The stored selection before pruning. Only used to notice divergence.
    private var storedRailSelection: NavigationRailDestination {
        Self.launchDestination(
            stored: NavigationRailDestination(storageValue: railSelectionRaw) ?? .home,
            recordedProcess: recordedProcessLaunch, currentProcess: Self.processLaunch
        )
    }

    /// Commits the pruning, so a destination that has genuinely gone away stops
    /// being the stored one — otherwise the moment its server answers again the
    /// viewer is thrown out of whatever they were looking at and back into a
    /// library they never picked.
    ///
    /// Gated on the library list being known: at launch it is empty, so every
    /// library selection prunes to Home, and writing THAT back would erase the
    /// remembered destination on every cold start. The rail still *displays* the
    /// pruned value throughout, so its highlight is never a lie — only the
    /// persistence waits.
    private func persistPrunedRailSelection() {
        guard railLibrariesLoaded else { return }
        let resolved = resolvedRailSelection
        guard resolved.storageValue != railSelectionRaw else { return }
        railSelectionRaw = resolved.storageValue
    }

    /// The rail's candidate libraries: discovered (or remembered), still owned by a
    /// signed-in account, and not switched off.
    ///
    /// The account filter is what makes the persisted snapshot safe to paint from.
    /// A remembered library whose account has since been removed would otherwise
    /// stay in the rail, and opening it resolves through `resolveProvider`, which
    /// falls back to the PRIMARY account for an unknown id — i.e. it would browse a
    /// different server's container id. Better to drop the row.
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

    /// The libraries the profile can actually browse right now (music excluded —
    /// it has its own destination).
    private var browsableRailLibraries: [AggregatedLibrary] {
        NavigationRailPlan.browsableLibraries(availableRailLibraries)
    }

    /// The rail's library slots, in the profile's own arrangement.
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

    /// The selection after pruning. A hidden/removed destination falls back to the
    /// first destination this style can render, never to an invisible Home.
    private var resolvedRailSelection: NavigationRailDestination {
        NavigationRailPlan.resolvedSelection(
            storedRailSelection,
            destinations: activeNavigationDestinations
        )
    }

    /// Folds a discovery result into what the rail already knew, **per account**.
    ///
    /// Discovery is a whole-household fan-out, and a single unreachable server
    /// comes back as "that account contributed nothing" — indistinguishable, in the
    /// merged result, from "that account has no libraries". Replacing the rail
    /// wholesale on a partial answer therefore deletes the unreachable server's
    /// rows, and because the rail persists its pruned selection, a two-second
    /// outage would permanently forget the library the viewer had chosen.
    ///
    /// So an account that answered is authoritative for its own libraries (removals
    /// included), and an account that did not answer keeps what it had. A library
    /// only leaves the rail when its own server says it is gone.
    static func reconcileRailLibraries(
        discovered: [AggregatedLibrary],
        unreachableAccountIDs: Set<String>,
        remembered: [AggregatedLibrary]
    ) -> [AggregatedLibrary] {
        NavigationContentAvailability.reconcileLibraries(
            discovered: discovered,
            unreachableAccountIDs: unreachableAccountIDs,
            remembered: remembered
        )
    }

    /// Re-runs library discovery for the rail when the signed-in accounts or the
    /// per-profile library switches change.
    private var railLibrariesKey: String {
        let ids = accounts.map(\.account.connectionScopeKey).sorted()
        let disabled = homeVisibility.visibility.disabledKeys.sorted()
        return (ids + ["|\(plexIdentityGeneration)|\(accountsProviders.activeSignInGeneration)|"] + disabled).joined(separator: ",")
    }

    private var resolvedPalette: ThemePalette {
        // `systemColorScheme` here is the scheme RootView pushed down via
        // `.environment(\.colorScheme,)` — for `.system` that equals the real
        // device scheme, so Settings' theme switching follows the device.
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

    /// The identity of both tab subtrees. Includes the active profile, so
    /// switching profiles rebuilds Home/Search even when the two profiles share
    /// the same servers — otherwise the cached view model keeps serving the
    /// previous profile's rows.
    private var homeScopeKey: String {
        HomeRuntimeScope.homeScopeKey(
            profileID: activeProfile.id,
            accounts: accounts.map(\.account),
            plexIdentityGeneration: plexIdentityGeneration,
            signInGeneration: accountsProviders.activeSignInGeneration
        )
    }


    /// Extracted from `body` deliberately. `SettingsView` takes 65 arguments,
    /// and leaving that call inside the `TabView` expression pushed the whole
    /// body past the Swift type-checker's budget — the build failed outright
    /// with "unable to type-check this expression in reasonable time" as soon
    /// as anything else in the body grew. Naming it gives the checker a fixed
    /// point and keeps the tab list readable.
    private var settingsTabContent: some View {
        LiveTVSettingsSourcesScope(
            content: settingsViewContent,
            profileID: activeProfile.id,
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

    /// Extracted from `body`: the `HomeTab` initializer takes ~40 arguments and,
    /// inside the `TabView` expression, it is a large part of why this body sat
    /// on the Swift type-checker's budget.
    private func homeTabContent(
        root: HomeTabRoot = .home,
        id: String? = nil,
        isActive: Bool? = nil
    ) -> some View {
            // TEMPORARY discriminator. HomeTab's body runs ~46/s during the hang
            // while MainTabView's body does not run at all, which leaves two very
            // different explanations: either this closure is being re-evaluated
            // (so HomeTab's VALUE is rebuilt, and the cause is an observable read
            // in MainTabView's scope), or HomeTab is invalidating itself from its
            // own dependency. `_printChanges` cannot tell them apart here, because
            // the `Binding(get:set:)` values below are non-comparable and get
            // blamed either way. This tick answers it directly.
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
                // Home performance HUD, gated on the Help & Diagnostics toggle
                // (Diagnostics ▸ Home Performance Overlay). Off by default and opt-in
                // per profile. Remote env-gated PLZPERF capture also remains available.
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
            // A rail library root gets its own identity, so switching libraries
            // rebuilds the stack instead of re-using the previous library's grid.
            .id(id ?? homeScopeKey)
            .environment(\.openWatchlist, openWatchlist)
            .environment(\.openHomeCustomization, openHomeCustomization)
    }

    /// The Music destination.
    ///
    /// The availability model is handed over by REFERENCE and read inside the Music
    /// tab, not unpacked here. Reading `detectedAccounts` / `visibleLibraryIDs` in
    /// this body made the whole tab tree a subscriber of them, so the first cache
    /// seed after launch re-ran the body and took the Home tab's `@State` — and its
    /// entire in-flight four-account load — down with it.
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

    /// Extracted for the same reason as ``homeTabContent`` — see there.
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

    /// The whole signed-in shell, in whichever chrome the profile chose. Every
    /// modifier the shell needs — the player hosts, the environment injections, the
    /// music probe — is applied to this in `body`, so the two chromes can never
    /// drift in what they provide.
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

    /// A stable key for "which destination is on screen", used by the diagnostics
    /// event and the ambient-audio stop. Spans both chromes so neither needs its own
    /// copy of those rules.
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

    /// Live playback blocks all shell-owned ambient audio for as long as the
    /// Live TV destination is visible.
    private var isLiveTVDestinationActive: Bool {
        navigationStyle == .tabBar
            ? resolvedSelectedTab == .liveTV
            : activeLibraryNavigationDestination == .liveTV
    }

    /// Custom-rail chrome is shared by destination stacks. An outgoing retained
    /// Live TV view can report disappearance after the next destination has
    /// already installed its own depth, so only the currently selected Live TV
    /// destination may write it.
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
        libraries: [AggregatedLibrary]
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
            // Give this native tab its own navigation root, independent of a
            // detail pushed in the previous tab. Settings still owns its subpages.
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

    /// Both custom navigation layouts use the same profile-scoped library plan.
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
        return TopBarNavigation(
            destinations: topBarDestinations,
            selection: selectedTab,
            preventsAccidentalExit: navigationStyleModel.preventsAccidentalExit,
            content: { destination, isActive in
                nativeDestinationContent(
                    destination, isActive: isActive,
                    libraryEntry: entriesByDestination[destination],
                    libraries: browsableLibraries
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
            pinsSettings: navigationStyleModel.libraryLayout.pinsSettingsInTopBar
        )
    }

    /// Native tvOS sidebar. Uses the same ordered/hidden library plan as custom
    /// rail, but lets SwiftUI own presentation and expansion. Content focus waits
    /// for the selected page's appearance and first rendered frame.
    ///
    /// Keep every tab's content and label erased at this boundary. Adding the
    /// Watchlist destination made the nested `TabContentBuilder` type large enough
    /// to exhaust the tvOS runtime's stack while decoding generic metadata.
    private var nativeSidebarShell: some View {
        // Tab content is evaluated repeatedly; never rebuild the library plan inside it.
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
                // Selection immediately raises RootView's existing profile page.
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

    /// Plozz's own chrome: the collapsible library rail plus the selected
    /// destination.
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

    /// Keeps Live TV mounted after its first visit while another custom-rail
    /// route is selected. Native TabView already retains visited tabs; matching that
    /// lifetime here preserves in-memory source, Favorites, and filter choices while
    /// `isActive = false` still tears down playback and pending tune work.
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

    /// The destination custom rail has selected.
    ///
    /// This root-level erasure is intentional. `HomeTab` has a large generic view
    /// type, and adding another Home-backed destination pushed the result builder's
    /// nested `_ConditionalContent` metadata past tvOS's runtime stack limit during
    /// launch. Rail destinations switch only on explicit user input, so erasing at
    /// this coarse boundary avoids that crash without affecting scrolling content.
    private var railDestination: AnyView {
        switch activeLibraryNavigationDestination {
        case .home, .watchlist:
            return AnyView(homeBackedRailDestination)
        case .upcoming:
            return AnyView(homeTabContent(
                root: .upcoming, id: "\(homeScopeKey)|upcoming", isActive: true
            ))
        case .search:
            return AnyView(searchTabContent())
        case .liveTV:
            // The retained sibling in `railContent` renders Live TV. Keeping this
            // switch exhaustive avoids creating a second player tree.
            return AnyView(Color.clear)
        case .music:
            return AnyView(musicTabContent)
        case .settings:
            return AnyView(settingsTabContent)
        case .allLibraries, .library:
            if let entry = railEntries.first(where: {
                $0.destination == activeLibraryNavigationDestination
            }) {
                return AnyView(libraryDestination(
                    entry, isActive: true, libraries: browsableRailLibraries
                ))
            } else {
                return AnyView(homeTabContent())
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

    /// One library root shared by all navigation styles.
    @ViewBuilder
    private func libraryDestination(
        _ entry: NavigationRailLibraryEntry,
        isActive: Bool,
        libraries: [AggregatedLibrary]
    ) -> some View {
        if let library = entry.library {
            homeTabContent(
                root: .library(library.library),
                // A cross-server library's source set can change under a stable key.
                id: "\(homeScopeKey)|\(entry.key)|"
                    + librarySourceSignature(library.library),
                // Native navigation owns one HomeTab per library Tab. Only the visible
                // one may consume pending player routes; custom rail renders exactly
                // one destination, so it is always active.
                isActive: isActive
            )
        } else {
            homeTabContent(
                root: .allLibraries(libraries),
                // Exact source set is part of identity: the browse view model is
                // created once, so a recovered server must rebuild this root.
                id: "\(homeScopeKey)|allLibraries|"
                    + allLibrariesSourceSignature(libraries),
                isActive: isActive
            )
        }
    }

    /// Native navigation label for a real or synthetic library destination.
    static func navigationLibraryLabel(
        _ entry: NavigationRailLibraryEntry,
        usesCompactSidebarText: Bool = true,
        customName: String? = nil
    ) -> some View {
        let title = customName.map { Text(verbatim: $0) }
            ?? entry.library?.library.displayName ?? Text(AllLibrariesBrowse.title)
        let symbol = entry.library?.library.navigationSymbolName
            ?? "square.stack.3d.up.fill"
        // Native tabs extract one title; sibling Text views are discarded.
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

    private var routedShell: some View {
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
        .background {
            // Switching tabs is `MainTabView`'s job, so the capture rig's tab
            // requests are consumed here rather than in either shell. A leaf
            // for the usual reason: reading the request in this body would make
            // the whole signed-in shell a subscriber of it.
            ScreenshotTabRouter(
                director: homeRuntime.screenshotDirector,
                onSelect: { name in
                    guard let tab = MainTab(rawValue: name) else { return }
                    if navigationStyle == .tabBar {
                        selectedTab.wrappedValue = destination(for: tab)
                    } else {
                        // Sidebar and custom rail are driven by library navigation
                        // selection, not `selectedTabRaw`. Capture routing must use
                        // the same binding or it acknowledges success without
                        // changing the screen.
                        libraryNavigationSelection.wrappedValue = destination(for: tab)
                    }
                }
            )
        }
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
                // Style picker lives inside Settings. Carry the screen currently
                // visible in top bar into the new leading-edge shell, but do not
                // overwrite a separately remembered library destination.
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
        // Also on the FLAG, not just the value. At launch the library list is empty
        // so a stored library already resolves to Home; when discovery completes
        // without it, the resolved value is Home before and after — no value edge.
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
            // Keeps person tracing alive across relaunches once it has been
            // asked for, so restoring the live stream never costs the repro.
            PersonDiagnostics.armLatchIfTracing()
            HeroArtDiagnostics.armLatchIfTracing()
        }
        .onChange(of: homeScopeKey) { previous, current in
            pendingSearchTerm = nil
            // TEMPORARY. `homeScopeKey` is the `.id()` of BOTH tab subtrees, so
            // every change destroys and rebuilds the whole Home/Search tree —
            // including any detail page pushed on top of it. That is the only
            // thing on this path that explains `DetailStackDepth` cycling
            // appeared/dismissed during a hang, and the suspicion is that the key
            // is still settling while accounts load (opening a title before the
            // load finishes is the reported trigger). Logged as a transition, so
            // it costs nothing unless it actually moves.
            PlozzLog.boot(
                "ScopeKey CHANGED accounts=\(accounts.count) "
                + "fromLen=\(previous.count) toLen=\(current.count) to=\(current.prefix(120))"
            )
            homeHeroRuntime.resetForSourceScopeChange()
            onWarmIdentityIndex()
        }
    }

    private var playbackShell: some View {
        // Host the full-screen Now Playing player here, on the root TabView, so it
        // presents reliably on the first trigger under both tab styles. Hosting it
        // inside the Music tab's navigation stack made it present a beat late under
        // the sidebar style (only appearing after a stray Back press).
        routedShell
        .environment(\.detailPlaybackPreparationAllowed, playRequest == nil && resumePrompt == nil && !showNowPlaying)
        .plozzFullScreenCover(isPresented: $showNowPlaying) {
            NowPlayingView(
                controller: audioController,
                appTheme: themeModel.theme,
                musicPlayer: musicPlayerModel
            )
        }
        // The VIDEO player is hosted here on the root TabView too, for the same
        // first-trigger reliability reason as the music player above. HomeTab and
        // SearchTab set `playRequest` / `resumePrompt`; this presents over the
        // whole shell no matter how deep the active tab's navigation stack is.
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
            // Close the player, then hand the person to whichever tab is
            // showing. The player is hosted here on the root TabView while the
            // navigation stacks live inside the tabs, so this is the only place
            // that can see both.
            onOpenPerson: openPersonFromPlayer,
            onOpenTitle: openTitleFromPlayer,
            seer: seer,
            cinemaActions: CinemaPreviewActionBar.factory(
                profileID: activeProfile.id, profiles: sourceProfiles, accounts: accountsProviders,
                isAuthorized: isLiveTVProfileAuthorized, identitySources: identitySources,
                handler: mediaItemActionHandler, seer: seer, status: cinemaStatus
            ),
            continueWatching: { [homeRuntime] in homeRuntime.continueWatchingRow }
        )
    }

    var body: some View {
        // TEMPORARY. MainTabView was the one view in the detail-page loop with no
        // probe, and the loop is driven through the bindings IT creates: the
        // capture showed HomeTab reporting only `_pendingPersonRoute,
        // _pendingTitleRoute changed`, 3,559 times, with its own state and
        // `__path` untouched. Those two bindings are built inline here, so a
        // re-run of this body hands HomeTab fresh ones every pass. Without this
        // probe the cycle is invisible at exactly the point it turns over.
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
        .environment(\.heroTrailerPlayerFactory, HeroTrailerPlayerFactory { player, surface, title, showsControls, dismiss in
            BorrowedTrailerPlayer(
                player: player, surface: surface, title: title, showsControls: showsControls,
                playbackSettings: playbackModel, circadian: nightShiftModel, palette: resolvedPalette, onDismiss: dismiss
            )
        })
        .onChange(of: isLiveTVProfileAuthorized(), initial: true) { _, authorized in
            if authorized {
                heroTrailerController.resumeAfterPlayback(owner: profileTrailerSuppressionID)
            } else {
                heroTrailerController.suspendForPlayback(owner: profileTrailerSuppressionID)
            }
        }
        .environment(heroBackgroundModel)
        .onChange(of: artworkPolicy.forArea(.music), initial: true) { _, policy in
            audioController.updateArtworkPolicy(policy)
        }
        .onChange(of: playRequest != nil) { _, videoStarting in
            // Full-screen playback suspends the ambient hero in place; dismissing
            // the player resumes the same trailer/timeline instead of restarting.
            heroTrailerController.setPaused(videoStarting)
        }
        .onChange(of: heroBackgroundModel.settings, initial: true) { _, settings in
            // Stop the shared trailer player only when NEITHER surface wants a
            // trailer; otherwise leave it to the active hero view. Mute is a live
            // session state on the controller, so it isn't touched here.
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
            // Paint the Music tab on the first frame from the last persisted
            // result (synchronous, no network) so tab visibility never waits on
            // a probe. Re-runs when accounts or the per-profile library toggles
            // change, so hiding/showing a music library live re-evaluates the tab.
            musicAvailability.seedFromCache(accounts: accounts, visibility: homeVisibility.visibility)
        }
        .task(id: musicProbeKey, priority: .utility) {
            guard scenePhase == .active else { return }
            // Everything network-bound runs at LOW priority and after Home's
            // initial live rows settle (or the startup fallback expires) so the
            // Home page always wins the launch network/CPU. The synchronous seed
            // above already shows the tab; the probe only refreshes its presence.
            do { try await homeRuntime.waitForBackgroundWork() }
            catch is CancellationError { return }
            catch { assertionFailure("Unexpected Home navigation error: \(error)"); return }
            guard !Task.isCancelled, scenePhase == .active else { return }
            await musicAvailability.probe(accounts: accounts, visibility: homeVisibility.visibility)
            guard showsMusicDestination else { return }
            // Defer the heavy multi-account landing prefetch until after Home has
            // had the launch window. The Music tab still opens instantly from this
            // warm cache once the user gets there; if they open it sooner,
            // MusicLandingView's own load() fetches on demand (and caches) anyway.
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
            resolver: accountsProviders.liveTVProviderResolver()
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

    /// Restarts the music probe whenever the signed-in accounts or the per-profile
    /// **app-wide disabled** libraries change. Music availability keys off the
    /// enabled (disabled) state, not the Home-only "Show on Home" bit, so hiding a
    /// library from Home no longer re-probes Music while disabling it does.
    private var musicProbeKey: [[String]] {
        [[activeProfile.id, scenePhase == .active ? "active" : "inactive"],
         accounts.map(MusicContext.viewerKey), accounts.map(\.account.connectionScopeKey),
         homeVisibility.visibility.disabledKeys.sorted()]
    }
}
#endif
