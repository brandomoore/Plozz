#if os(tvOS)
import SwiftUI
import CoreModels
import OpenSubtitlesService
import CoreUI
import FeatureProfiles
import TraktService
import SeerService
import SimklService
import WetrakrService
import PublicMetaDBService
import AniListService
import MALService
import LastFmService

public struct SyncRepairActions {
    public var redownload: () -> Void
    public var reset: () -> Void
    public init(redownload: @escaping () -> Void, reset: @escaping () -> Void) {
        self.redownload = redownload
        self.reset = reset
    }
}

public struct SettingsView: View {
    private let navigation: SettingsNavigationModel
    @State private var confirmSignOutAll = false
    private var developerMode: DeveloperModeModel { .shared }
    @State private var showDeveloperUnlockedAlert = false
    @Environment(\.themePalette) private var palette
    @Environment(AppLanguageSettingsModel.self) private var appLanguage
    @Environment(CardStyleSettingsModel.self) private var cardStyle
    @Environment(LibraryPresentationSettingsModel.self) private var libraryPresentation
    @Environment(\.libraryPresentationLoader) private var libraryPresentationLoader

    private static let identityAvatarSize: CGFloat = 58
    private static let identityTitleFont: Font = .system(size: 29, weight: .bold)

    private static let deviceName = "Apple TV"

    #if DEBUG
    @AppStorage("PLZDebugHeroForegroundMode") private var heroForegroundMode = 0
    #endif

    private let subtitleBehavior: SubtitleBehaviorModel
    private let subtitleStyle: SubtitleStyleModel
    private let spoilers: SpoilerSettingsModel
    private let playback: PlaybackSettingsModel
    private let subtitlePolicy: SubtitlePolicyModel
    private let audioPolicy: AudioPolicyModel
    private let theme: ThemeSettingsModel
    private let themeMusic: ThemeMusicSettingsModel
    private let heroBackground: HeroBackgroundSettingsModel
    private let nightShift: NightShiftSettingsModel
    private let homeVisibility: HomeLibraryVisibilityModel
    private let diagnostics: DiagnosticsSettingsModel
    private let crashReporting: CrashReportingSettingsModel
    private let crashReportingConfigured: Bool
    private let trakt: TraktService
    private let simkl: SimklService
    private let wetrakr: WetrakrService
    private let publicMetaDB: PublicMetaDBService?
    private let makePublicMetaDBHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?
    private let makeTraktHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?
    private let makeSimklHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?
    private let makeWetrakrHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?
    private let mdbListHistory: MDBListHistoryActions?
    private let makeAniListHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?
    private let makeMALHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?
    private let seer: SeerService
    private let anilist: AniListService
    private let mal: MALService
    private let lastfm: LastFmService
    private let librariesStore: DiscoveredLibrariesStore
    private let reloadLibraries: () async -> Void
    private let accounts: [Account]
    private let homeRowAccounts: [ResolvedAccount]
    private let activeAccountID: String?
    private let profiles: [Profile]
    private let activeProfile: Profile
    private let liveTVPreferencesNamespace: String?
    @Environment(LiveTVSettingsSources.self) private var liveTVSources: LiveTVSettingsSources?
    @Environment(SubtitleStyleSettingsDestination.self) private var subtitleStyleDestination: SubtitleStyleSettingsDestination?
    private let automaticSignIn: AutomaticSignInSettings
    private let appVersion: String
    private let appBuild: String
    private let repoURL: String
    private let isAccountIncludedInActiveProfile: (String) -> Bool
    private let onSetAccountIncluded: (String, Bool) -> Void
    private let onSwitchProfile: () -> Void
    private let onSaveProfile: (ProfileDraft) -> Void
    private let onCreateProfile: (ProfileDraft) -> Void
    private let onUpdateProfileCosmetics: (ProfileDraft) -> Void
    private let onDeleteProfile: (String) -> Void
    private let onAddAccount: () -> Void
    private let onAddUser: (MediaServer) -> Void
    private let onRemoveAccount: (Account) -> Void
    private let onRemoveAccountEverywhere: (Account) -> Void
    private let offersRemoveEverywhere: Bool
    private let onRescanShare: (String) -> Void
    private let onSignOutAll: () -> Void
    private let onResetToFirstRun: () -> Void
    private let onReviewSyncErasure: (() -> Void)?
    private let onSetUpAnotherDevice: (() -> Void)?
    private let syncEnabled: Bool
    @Environment(ProfilesModel.self) private var profilesModel: ProfilesModel?

    private var hasParentalPIN: Bool { profilesModel?.parentalPIN != nil }
    /// A parental unlock must expire when this screen closes or the active profile changes.
    @State private var unlockedProfileID: String?
    @State private var unlockedParentalPIN: ParentalPIN?

    private var isParentalUnlocked: Bool {
        unlockedProfileID == activeProfile.id && unlockedParentalPIN == profilesModel?.parentalPIN
    }

    private var isParentalSealed: Bool {
        activeProfile.isKids && hasParentalPIN && !isParentalUnlocked
    }
    private let onSetSyncEnabled: ((Bool) -> Void)?
    private let syncStatusSummary: SyncStatusProvider?
    private let onSyncNow: (() -> Void)?
    private let syncRepair: SyncRepairActions?
    private let pendingSyncedServers: [SyncedAccountDescriptor]
    private let onIgnorePendingServer: (String) -> Void
    private let onSetUpPendingServer: ((SyncedAccountDescriptor) -> Void)?
    private let plexHomeUsersFetcher: (String) async -> [PlexHomeUser]
    private let onSelectPlexHomeUser: (String, PlexHomeUser?) -> Void
    private let onSetProfileLock: (String, ProfileLock?) -> Void
    private let validatePlexPIN: (String, String) async -> PlexPINValidationResult
    private let onSetKidsProfile: (String, Bool) -> Void
    private let isProfileUnlocked: (String) -> Bool
    private let onProfileUnlocked: (String) -> Void
    private let onSetSeerrUser: (String, SeerUser?) -> Void
    private let metadataSettings: MetadataSettingsDependencies?

    public init(
        subtitleBehavior: SubtitleBehaviorModel,
        subtitleStyle: SubtitleStyleModel,
        spoilers: SpoilerSettingsModel,
        playback: PlaybackSettingsModel,
        subtitlePolicy: SubtitlePolicyModel,
        audioPolicy: AudioPolicyModel,
        theme: ThemeSettingsModel,
        themeMusic: ThemeMusicSettingsModel,
        heroBackground: HeroBackgroundSettingsModel,
        nightShift: NightShiftSettingsModel,
        homeVisibility: HomeLibraryVisibilityModel,
        diagnostics: DiagnosticsSettingsModel,
        crashReporting: CrashReportingSettingsModel,
        crashReportingConfigured: Bool,
        trakt: TraktService,
        simkl: SimklService,
        wetrakr: WetrakrService,
        publicMetaDB: PublicMetaDBService? = nil,
        makePublicMetaDBHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil,
        makeTraktHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil,
        makeSimklHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil,
        makeWetrakrHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil,
        mdbListHistory: MDBListHistoryActions? = nil,
        makeAniListHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil,
        makeMALHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil,
        seer: SeerService,
        anilist: AniListService,
        mal: MALService,
        lastfm: LastFmService,
        librariesStore: DiscoveredLibrariesStore,
        reloadLibraries: @escaping () async -> Void,
        accounts: [Account],
        activeAccountID: String?,
        profiles: [Profile],
        activeProfile: Profile,
        liveTVPreferencesNamespace: String?,
        automaticSignIn: AutomaticSignInSettings,
        appVersion: String,
        appBuild: String,
        repoURL: String,
        isAccountIncludedInActiveProfile: @escaping (String) -> Bool,
        onSetAccountIncluded: @escaping (String, Bool) -> Void,
        onSwitchProfile: @escaping () -> Void,
        onSaveProfile: @escaping (ProfileDraft) -> Void,
        onCreateProfile: @escaping (ProfileDraft) -> Void = { _ in },
        onUpdateProfileCosmetics: @escaping (ProfileDraft) -> Void,
        onDeleteProfile: @escaping (String) -> Void,
        onAddAccount: @escaping () -> Void,
        onAddUser: @escaping (MediaServer) -> Void = { _ in },
        onRemoveAccount: @escaping (Account) -> Void,
        onRemoveAccountEverywhere: @escaping (Account) -> Void = { _ in },
        offersRemoveEverywhere: Bool = false,
        onRescanShare: @escaping (String) -> Void,
        onSignOutAll: @escaping () -> Void,
        onResetToFirstRun: @escaping () -> Void,
        onReviewSyncErasure: (() -> Void)? = nil,
        plexHomeUsersFetcher: @escaping (String) async -> [PlexHomeUser],
        onSelectPlexHomeUser: @escaping (String, PlexHomeUser?) -> Void,
        onSetProfileLock: @escaping (String, ProfileLock?) -> Void = { _, _ in },
        validatePlexPIN: @escaping (String, String) async
            -> PlexPINValidationResult = { _, _ in .unavailable },
        onSetKidsProfile: @escaping (String, Bool) -> Void = { _, _ in },
        isProfileUnlocked: @escaping (String) -> Bool = { _ in true },
        onProfileUnlocked: @escaping (String) -> Void = { _ in },
        onSetSeerrUser: @escaping (String, SeerUser?) -> Void = { _, _ in },
        onSetUpAnotherDevice: (() -> Void)? = nil,
        syncEnabled: Bool = false,
        onSetSyncEnabled: ((Bool) -> Void)? = nil,
        syncStatusSummary: SyncStatusProvider? = nil,
        onSyncNow: (() -> Void)? = nil,
        syncRepair: SyncRepairActions? = nil,
        pendingSyncedServers: [SyncedAccountDescriptor] = [],
        onIgnorePendingServer: @escaping (String) -> Void = { _ in },
        onSetUpPendingServer: ((SyncedAccountDescriptor) -> Void)? = nil,
        metadataSettings: MetadataSettingsDependencies? = nil,
        navigation: SettingsNavigationModel,
        homeRowAccounts: [ResolvedAccount] = []
    ) {
        self.subtitleBehavior = subtitleBehavior
        self.subtitleStyle = subtitleStyle
        self.spoilers = spoilers
        self.playback = playback
        self.subtitlePolicy = subtitlePolicy
        self.audioPolicy = audioPolicy
        self.theme = theme
        self.themeMusic = themeMusic
        self.heroBackground = heroBackground
        self.nightShift = nightShift
        self.homeVisibility = homeVisibility
        self.diagnostics = diagnostics
        self.crashReporting = crashReporting
        self.crashReportingConfigured = crashReportingConfigured
        self.trakt = trakt
        self.simkl = simkl
        self.wetrakr = wetrakr
        self.publicMetaDB = publicMetaDB
        self.makePublicMetaDBHistoryImport = makePublicMetaDBHistoryImport
        self.makeTraktHistoryImport = makeTraktHistoryImport
        self.makeSimklHistoryImport = makeSimklHistoryImport
        self.makeWetrakrHistoryImport = makeWetrakrHistoryImport
        self.mdbListHistory = mdbListHistory
        self.makeAniListHistoryImport = makeAniListHistoryImport
        self.makeMALHistoryImport = makeMALHistoryImport
        self.seer = seer
        self.anilist = anilist
        self.mal = mal
        self.lastfm = lastfm
        self.librariesStore = librariesStore
        self.reloadLibraries = reloadLibraries
        self.accounts = accounts
        self.homeRowAccounts = homeRowAccounts
        self.activeAccountID = activeAccountID
        self.profiles = profiles
        self.activeProfile = activeProfile
        self.liveTVPreferencesNamespace = liveTVPreferencesNamespace
        self.automaticSignIn = automaticSignIn
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.repoURL = repoURL
        self.isAccountIncludedInActiveProfile = isAccountIncludedInActiveProfile
        self.onSetAccountIncluded = onSetAccountIncluded
        self.onSwitchProfile = onSwitchProfile
        self.onSaveProfile = onSaveProfile
        self.onCreateProfile = onCreateProfile
        self.onUpdateProfileCosmetics = onUpdateProfileCosmetics
        self.onDeleteProfile = onDeleteProfile
        self.onAddAccount = onAddAccount
        self.onAddUser = onAddUser
        self.onRemoveAccount = onRemoveAccount
        self.onRemoveAccountEverywhere = onRemoveAccountEverywhere
        self.offersRemoveEverywhere = offersRemoveEverywhere
        self.onRescanShare = onRescanShare
        self.onSignOutAll = onSignOutAll
        self.onResetToFirstRun = onResetToFirstRun
        self.onReviewSyncErasure = onReviewSyncErasure
        self.plexHomeUsersFetcher = plexHomeUsersFetcher
        self.onSelectPlexHomeUser = onSelectPlexHomeUser
        self.onSetProfileLock = onSetProfileLock
        self.validatePlexPIN = validatePlexPIN
        self.onSetKidsProfile = onSetKidsProfile
        self.isProfileUnlocked = isProfileUnlocked
        self.onProfileUnlocked = onProfileUnlocked
        self.onSetSeerrUser = onSetSeerrUser
        self.onSetUpAnotherDevice = onSetUpAnotherDevice
        self.syncEnabled = syncEnabled
        self.onSetSyncEnabled = onSetSyncEnabled
        self.syncStatusSummary = syncStatusSummary
        self.onSyncNow = onSyncNow
        self.syncRepair = syncRepair
        self.pendingSyncedServers = pendingSyncedServers
        self.onIgnorePendingServer = onIgnorePendingServer
        self.onSetUpPendingServer = onSetUpPendingServer
        self.metadataSettings = metadataSettings
        self.navigation = navigation
    }

    private var activeProfileCanDownloadSubtitles: Bool {
        accounts.contains { account in
            isAccountIncludedInActiveProfile(account.id)
                && (account.server.provider.usesMediaBrowserAPI || [.plex, .silo].contains(account.server.provider)
                    || (OpenSubtitlesClient.configured != nil && [.mediaShare, .iptv].contains(account.server.provider)))
        }
    }

    private var context: SettingsContext {
        SettingsContext(
            spoilers: spoilers,
            playback: playback,
            theme: theme,
            homeVisibility: homeVisibility,
            discoveredLibraries: librariesStore.state,
            refreshingLibraryAccountIDs: librariesStore.refreshingAccountIDs,
            unreachableLibraryAccountIDs: librariesStore.unreachableAccountIDs,
            libraryFailures: librariesStore.failures,
            reloadLibraries: reloadLibraries,
            accounts: accounts,
            activeAccountID: activeAccountID,
            profiles: profiles,
            activeProfile: activeProfile,
            automaticSignIn: automaticSignIn,
            isAccountIncludedInActiveProfile: isAccountIncludedInActiveProfile,
            onSetAccountIncluded: onSetAccountIncluded,
            onSwitchProfile: onSwitchProfile,
            onSaveProfile: onSaveProfile,
            onCreateProfile: onCreateProfile,
            onUpdateProfileCosmetics: onUpdateProfileCosmetics,
            onDeleteProfile: onDeleteProfile,
            pushRoute: { navigation.path.append($0) },
            onAddAccount: onAddAccount,
            hasParentalPIN: hasParentalPIN,
            isParentalUnlocked: isParentalUnlocked,
            matchesParentalPIN: { [profilesModel] pin in profilesModel?.matchesParentalPIN(pin) ?? false },
            onParentalUnlock: {
                unlockedProfileID = activeProfile.id
                unlockedParentalPIN = profilesModel?.parentalPIN
            },
            onSetParentalPIN: { [profilesModel] pin in profilesModel?.setParentalPIN(pin) ?? false },
            onAddUser: onAddUser,
            onRemoveAccount: onRemoveAccount,
            onRemoveAccountEverywhere: onRemoveAccountEverywhere,
            offersRemoveEverywhere: offersRemoveEverywhere,
            onRescanShare: onRescanShare,
            onSignOutAll: onSignOutAll,
            plexHomeUsersFetcher: plexHomeUsersFetcher,
            onSelectPlexHomeUser: onSelectPlexHomeUser,
            onSetProfileLock: onSetProfileLock,
            validatePlexPIN: validatePlexPIN,
            onSetKidsProfile: onSetKidsProfile,
            isProfileUnlocked: isProfileUnlocked,
            onProfileUnlocked: onProfileUnlocked
        )
    }


    public var body: some View {
        SettingsWorkspace(navigation: navigation) {
            settingsRoot
        } detail: { route in
            destination(for: route)
        }
        .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        .environment(themeMusic)
        .environment(playback)
        .environment(\.cinemaPreviewSupport, cinemaPreviewSupport)
        .task { await reloadLibraries() }
        .task(id: seer.connectionRevision) {
            guard !activeProfile.isKids else { return }
            await seer.prepareRequestSettings()
        }
        .onAppear { MainThreadStallProbe.context = "settings" }
        .onChange(of: activeProfile.id) { _, _ in
            unlockedProfileID = nil
            navigation.resetForProfile()
        }
        .onChange(of: profilesModel?.parentalPIN) { _, _ in
            unlockedProfileID = nil
            navigation.resetForProfile()
        }
        .onChange(of: activeProfile.isKids) { _, _ in
            unlockedProfileID = nil
            navigation.resetForProfile()
        }
        .alert("Sign out of all accounts?", isPresented: $confirmSignOutAll) {
            Button("Sign Out", role: .destructive, action: onSignOutAll)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every Plex and Jellyfin sign-in on this Apple TV. You'll need to sign in again.")
        }
    }

    private var cinemaPreviewSupport: CinemaPreviewSettingsSupport? {
        CinemaPreviewSettingsSupport(
            isKids: activeProfile.isKids,
            accounts: accounts.filter { isAccountIncludedInActiveProfile($0.id) },
            libraries: librariesStore.state, disabledLibraryKeys: homeVisibility.visibility.disabledKeys,
            resolvedAccounts: homeRowAccounts
        )
    }

    private var settingsRoot: some View {
        SettingsSearchTelevisionView(
            isKids: activeProfile.isKids, wetrakrConfigured: wetrakr.isConfigured,
            supportsCinemaPreviews: cinemaPreviewSupport != nil
        ) {
            VStack(alignment: .leading, spacing: 28) {
                profileContainer
                ForEach(ProfileSettingsCategory.Section.allCases) { section in
                    VStack(alignment: .leading, spacing: SettingsFormMetrics.relatedControlSpacing) {
                        Text(section.title)
                            .settingsSectionHeader()
                            .padding(.horizontal, SettingsFormMetrics.headingInset)
                            .accessibilityAddTraits(.isHeader)
                        SettingsControlGroup(dividerLeadingInset: SettingsRowMetrics.iconTitleInset) {
                            ForEach(section.categories(
                                isKids: activeProfile.isKids, showsParentalControls: showsParentalControlsSection
                            )) { category in
                                profileRow(category)
                            }
                        }
                    }
                }

                // Kids profiles must not reach household controls, which allow
                // removing servers or profiles without unlocking an adult profile.
                if showsParentalControlsSection {
                    parentalControlsSection
                }

                if !activeProfile.isKids {
                    everyoneSection
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("About").settingsSectionHeader()
                        .padding(.horizontal, SettingsFormMetrics.headingInset)
                    aboutAndSignOut
                }
            }
        }
    }

    // MARK: - Profile identity

    private var profileContainer: some View {
        VStack(alignment: .leading, spacing: 0) {
            profileHeaderInline
            if showsParentalControlsSection {
                PlozzDivider()
                sectionRow(KidsProfileCopy.nameAndAvatar, icon: "person.crop.circle",
                           route: .profileAppearance(profileID: activeProfile.id))
                    .padding(SettingsFormMetrics.groupInset)
            }
        }
        .environment(\.settingsFormTextInset, SettingsRowMetrics.horizontalPadding)
        .environment(\.settingsFormRowsFlushLeading, false)
        .settingsGroupSurface(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
    }

    private var showsParentalControlsSection: Bool {
        activeProfile.isKids && hasParentalPIN
    }

    @ViewBuilder
    private var parentalControlsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 20) {
                Image(systemName: isParentalSealed ? "lock.fill" : "lock.open")
                    .font(.system(size: 40, weight: .regular))
                    .plozzForeground(.secondary)
                    .frame(width: Self.identityAvatarSize, height: Self.identityAvatarSize)
                    .background(Circle().fill(palette.fillSubtle))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))

                VStack(alignment: .leading, spacing: 6) {
                    Text(KidsProfileCopy.parentalControls)
                        .font(Self.identityTitleFont)
                    if !isParentalSealed {
                        Text(KidsProfileCopy.parentalControlsOpen)
                            .font(.subheadline)
                            .plozzForeground(.secondary)
                    }
                }
                Spacer()
            }
            .padding(28)

            PlozzDivider()
                .padding(.leading, SettingsFormMetrics.groupInset + SettingsRowMetrics.iconTitleInset)
                .padding(.trailing, SettingsFormMetrics.headingInset)

            SettingsControlRows(dividerLeadingInset: SettingsRowMetrics.iconTitleInset) {
                SettingsLibrariesRow(
                    accounts: accounts,
                    isAccountIncluded: isAccountIncludedInActiveProfile,
                    icon: isParentalSealed ? "lock.fill" : "rectangle.stack"
                )

                sectionRow(KidsProfileCopy.manageProfile,
                       icon: isParentalSealed ? "lock.fill" : "person.crop.circle",
                       route: .profileSettings(profileID: activeProfile.id))
            }
            .padding(SettingsFormMetrics.groupInset)
        }
        .environment(\.settingsFormTextInset, SettingsRowMetrics.horizontalPadding)
        .environment(\.settingsFormRowsFlushLeading, false)
        .settingsGroupSurface(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
    }

    @ViewBuilder
    private func profileRow(_ category: ProfileSettingsCategory) -> some View {
        switch category {
        case .libraries:
            SettingsLibrariesRow(accounts: accounts, isAccountIncluded: isAccountIncludedInActiveProfile)
        case .language:
            AppLanguagePicker(model: appLanguage, isCategoryRow: true)
        case .seerr:
            SettingsSectionButton(title: Text(verbatim: "Seerr"), icon: category.symbol, assetIcon: category.assetIcon,
                                  value: seerrRowValue, route: .seerr)
        default:
            if let title = category.localizedTitle {
                sectionRow(title, icon: category.symbol,
                           subtitle: category.summary.map { Text($0) }, route: category.settingsRoute)
            }
        }
    }

    @ViewBuilder
    private var everyoneSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: SettingsWorkspaceHeaderMetrics.labelSpacing) {
                SettingsWorkspaceScopeBadge(syncEnabled: syncEnabled)
                    .accessibilityIdentifier("settings-everyone-icon")
                Text(SettingsCopy.everyone)
                    .font(SettingsWorkspaceHeaderMetrics.titleFont)
                    .accessibilityIdentifier("settings-everyone-name")
            }
            .padding(SettingsWorkspaceHeaderMetrics.contentInset)

            PlozzDivider()

            SettingsControlRows(dividerLeadingInset: SettingsRowMetrics.iconTitleInset) {
                sectionRow("Profiles", icon: "person.2",
                       value: Text(verbatim: profiles.count.formatted()),
                       route: .profile)

                SettingsSectionButton(
                    title: Text("Top Shelf"), icon: "rectangle.topthird.inset.filled",
                    assetIcon: "TopShelfIcon", route: .topShelf
                )

                sectionRow(KidsProfileCopy.parentalPIN, icon: "figure.and.child.holdinghands",
                       value: hasParentalPIN ? Text(ProfileLockCopy.on) : Text(ProfileLockCopy.off),
                       route: .parentalPIN)

                if onSetSyncEnabled != nil || onSetUpAnotherDevice != nil {
                    sectionRow("iCloud Sync", icon: "icloud",
                           value: onSetSyncEnabled == nil ? nil : (syncEnabled ? Text("On") : Text("Off")),
                           route: .syncSetup)
                }
                if metadataSettings != nil {
                    sectionRow("Metadata Providers", icon: "sparkles.rectangle.stack",
                           value: nil,
                           route: .metadata)
                }
            }
            .padding(SettingsFormMetrics.groupInset)
        }
        .environment(\.settingsFormTextInset, SettingsRowMetrics.horizontalPadding)
        .environment(\.settingsFormRowsFlushLeading, false)
        .settingsGroupSurface(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
    }

    @ViewBuilder
    private var aboutAndSignOut: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsAboutSection(
                version: appVersion,
                build: appBuild,
                repoURL: repoURL,
                showsReleaseNotes: ReleaseNotesModel.shared.isAvailable,
                // Developer Mode persists across profiles and can reset the
                // household PIN, so block both activation and access from Kids
                // profiles.
                onActivate: activeProfile.isKids ? nil : handleAboutActivation,
                compact: true
            )

            SettingsControlGroup(dividerLeadingInset: SettingsRowMetrics.iconTitleInset) {
                navRow(SettingsCopy.attributions, icon: "doc.text.magnifyingglass",
                       value: nil, route: .attributions)
                sectionRow("Help & Diagnostics", icon: "ladybug", route: .help)
                if !accounts.isEmpty, !activeProfile.isKids {
                    signOutAllRow
                }
            }

            if developerMode.isEnabled, !activeProfile.isKids {
                developerInfoPanel
                if PlayerMarkerPreviewRequest.isAvailable {
                    Button {
                        PlayerMarkerPreviewRequest.open(developerMode: developerMode)
                    } label: {
                        Label {
                            Text(verbatim: "Player marker examples")
                        } icon: {
                            Image(systemName: "play.rectangle")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .prominent))
                    .accessibilityIdentifier("settings-player-marker-examples")
                }
                developerModeRow

                #if DEBUG
                debugHeroForegroundRow
                #endif

                debugResetFirstRunRow

            }
        }
        .alert("Developer Mode Enabled", isPresented: $showDeveloperUnlockedAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Diagnostic tools are now shown at the bottom of Settings. Turn them off again from the Developer Mode row.")
        }
    }


    private func handleAboutActivation() {
        if case .justEnabled = developerMode.registerUnlockActivation() {
            showDeveloperUnlockedAlert = true
        }
    }

    private var developerModeRow: some View {
        Button {
            developerMode.disable()
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "hammer")
                    .font(.system(size: 22, weight: .regular))
                    .frame(width: 30, height: 30)
                Text("Turn Off Developer Mode").font(.callout.weight(.medium))
                Spacer()
            }
            .foregroundStyle(.orange)
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    private var developerInfoPanel: some View {
        FocusableSettingsPanel(title: "Device & Build") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(DeveloperInfo.snapshot()) { item in
                    HStack(alignment: .top, spacing: 16) {
                        Text(item.label)
                            .plozzForeground(.secondary)
                        Spacer(minLength: 24)
                        Text(item.value)
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.callout)
                }
                HStack(alignment: .top, spacing: 16) {
                    Text("OS").plozzForeground(.secondary)
                    Spacer(minLength: 24)
                    Text(ProcessInfo.processInfo.operatingSystemVersionString)
                        .multilineTextAlignment(.trailing)
                }
                .font(.callout)
            }
        }
    }
    #if DEBUG
    private var debugHeroForegroundRow: some View {
        Button {
            heroForegroundMode = (heroForegroundMode + 1) % 3
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .font(.system(size: 22, weight: .regular))
                    .frame(width: 30, height: 30)
                Text("Hero Foreground (Debug)").font(.callout.weight(.medium))
                Spacer()
                Text(heroForegroundModeLabel)
                    .font(.callout)
                    .plozzForeground(.secondary)
            }
            .foregroundStyle(.orange)
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    private var heroForegroundModeLabel: LocalizedStringResource {
        switch heroForegroundMode {
        case 1: return "UIKit (forced)"
        case 2: return "SwiftUI (forced)"
        default: return "Default"
        }
    }
    #endif

    private var debugResetFirstRunRow: some View {
        Button {
            onResetToFirstRun()
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "arrow.counterclockwise.circle")
                    .font(.system(size: 22, weight: .regular))
                    .frame(width: 30, height: 30)
                Text("Reset to First Run").font(.callout.weight(.medium))
                Spacer()
            }
            .foregroundStyle(.orange)
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    private var signOutAllRow: some View {
        Button(role: .destructive) {
            confirmSignOutAll = true
        } label: {
            HStack(spacing: 16) {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.system(size: 22, weight: .regular))
                    .frame(width: 30, height: 30)
                Text("Sign Out of All Accounts").font(.callout.weight(.medium))
                Spacer()
            }
            .foregroundStyle(.red)
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    @ViewBuilder
    private func destination(for route: SettingsRoute) -> some View {
        switch route.access(
            activeProfileID: activeProfile.id,
            isKids: activeProfile.isKids,
            isParentalSealed: isParentalSealed
        ) {
        case .allowed:
            authorizedDestination(for: route)
        case .parentalPIN:
            GrownUpsUnlockView(
                context: context,
                onCancel: { navigation.pages.pop() },
                onUnlock: { navigation.enterDetail() }
            )
            .settingsPageEntryFocus()
        case .adultProfile:
            SettingsPanel {
                Text("Switch to an adult profile to manage these settings.")
                Button("Switch Profile", action: onSwitchProfile)
                    .settingsWorkspaceEntry()
            }
            .padding(28)
        }
    }

    @ViewBuilder
    private func searchDestination(_ entry: SettingsSearchEntry) -> some View {
        let page = entry.destinationPage(on: .television)
        switch page {
        case .theme, .cards:
            AppearanceDetailView(
                librariesScope: context.librariesScope, settingsNavigation: navigation,
                theme: theme, nightShift: nightShift, spoilers: spoilers,
                searchPageID: page == .theme ? "theme" : "cards"
            )
        case .playback: authorizedDestination(for: .playback)
        case .playerTabs: PlayerTabSettingsView(model: playback)
        case .playbackAdvanced: PlaybackAdvancedSettingsView()
        case .externalPlayer: ExternalPlayerSettingsView(custom: entry.id == "external-template")
        case .skipMarkers:
            SkipMarkerSettingsView(model: playback, initialKind: entry.skipKind, initialCategory: entry.contentCategory)
        case .subtitles: authorizedDestination(for: .subtitles)
        case .subtitleStyle: authorizedDestination(for: .subtitleStyle(liveTV: false))
        case .liveSubtitleStyle:
            authorizedDestination(for: subtitleStyle.usesSeparateLiveTVStyle ? .subtitleStyle(liveTV: true) : .subtitles)
        case .cardLabels:
            CardCaptionCustomizationView(
                cards: cardStyle, visibility: homeVisibility, initialView: entry.cardCaptionView
            )
        case .musicPlayer:
            AppearanceDetailView(
                librariesScope: context.librariesScope, settingsNavigation: navigation,
                theme: theme, nightShift: nightShift, spoilers: spoilers, searchPageID: "music-player"
            )
        case .artwork:
            if entry.anchorID.hasPrefix("artwork-view-") {
                ArtworkCustomizationView(
                    cards: cardStyle,
                    continueWatchingShowsSeriesArtwork: homeVisibility.continueWatchingShowsSeriesArtwork,
                    continueWatchingLayout: homeVisibility.continueWatchingLayout
                )
            } else {
                authorizedDestination(for: .artwork)
            }
        case .circadian: authorizedDestination(for: .nightShift)
        case .allScreens: authorizedDestination(for: .allScreens)
        case .navigation: authorizedDestination(for: .navigationLayout)
        case .searchScreen: authorizedDestination(for: .searchScreen)
        case .heroTrailers: authorizedDestination(for: .trailersAndMusic)
        case .home, .hero, .heroContent, .heroRatings, .heroDiscovery,
             .heroLibraries, .heroCollections, .homeRows, .homeRowStyle, .homeFiltering, .homeLabels, .continueWatching:
            HomeRowsSettingsView(
                libraries: librariesStore.state.value ?? [], accounts: homeRowAccounts, visibility: homeVisibility,
                spoilerSettings: spoilers.settings, searchPage: page
            )
            .id(ObjectIdentifier(homeVisibility))
        case .detail: authorizedDestination(for: .detailPage)
        case .libraries: authorizedDestination(for: .customizeLibraries)
        case .liveTV, .liveTVSources: authorizedDestination(for: .liveTV)
        case .liveTVGuide, .liveTVVisibility:
            LiveTVSettingsView(
                store: LiveTVViewSettingsStore(namespace: liveTVPreferencesNamespace),
                preferencesStore: LiveTVPreferencesStore(namespace: liveTVPreferencesNamespace),
                searchPage: page
            )
        case .language: authorizedDestination(for: .language)
        case .trackers, .publicMetaDB, .trakt, .simkl, .wetrakr, .mdbList, .anilist, .myanimelist, .lastfm:
            authorizedDestination(for: .integrations)
        case .topShelf: authorizedDestination(for: .topShelf)
        case .profiles: authorizedDestination(for: .profile)
        case .profileAppearance: authorizedDestination(for: .profileAppearance(profileID: activeProfile.id))
        case .profileSettings: authorizedDestination(for: .profileSettings(profileID: activeProfile.id))
        case .accountLibraries: authorizedDestination(for: .myLibraries)
        case .seerr: authorizedDestination(for: .seerr)
        case .sync: authorizedDestination(for: .syncSetup)
        case .metadata: authorizedDestination(for: .metadata)
        case .metadataDiagnostics: authorizedDestination(for: .metadataDiagnostics)
        case .diagnostics: authorizedDestination(for: .help)
        case .releaseNotes: authorizedDestination(for: .releaseNotes)
        case .downloads, .streamingAdvanced, .detailRatingSources:
            ContentUnavailableView("Setting unavailable", systemImage: "magnifyingglass")
        }
    }

    @ViewBuilder
    private func authorizedDestination(for route: SettingsRoute) -> some View {
        switch route {
        case .search:
            settingsRoot
        case .searchResult(let id):
            if let entry = SettingsSearchCatalog.entry(id: id),
               entry.isAvailable(on: .television, isKids: activeProfile.isKids) {
                let targetID = entry.page == .liveSubtitleStyle && !subtitleStyle.usesSeparateLiveTVStyle
                    ? "live-subtitle-style" : entry.anchorID
                SettingsSearchLanding(targetID: targetID) {
                    AnyView(searchDestination(entry))
                }
                .id("\(id)-\(targetID)")
            } else {
                ContentUnavailableView("Setting unavailable", systemImage: "magnifyingglass")
            }
        case .language:
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsFormMetrics.controlSpacing) {
                    SettingsPageHeader("Language")
                    SettingsControlGroup { AppLanguagePicker(model: appLanguage) }
                        .settingsSearchAnchor("language")
                }

                .padding(.horizontal, SettingsFormMetrics.pageInset)
                .padding(.bottom, SettingsFormMetrics.pageBottomInset)
            }
            .scrollClipDisabled()
        case .screensNavigation:
            AppearanceDetailView(
                librariesScope: context.librariesScope, settingsNavigation: navigation,
                theme: theme, nightShift: nightShift, spoilers: spoilers, section: .screensNavigation
            )
        case .allScreens:
            AllScreensDetailView(spoilers: spoilers)
        case .searchScreen:
            SearchScreenSettingsView()
        case .about:
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsFormMetrics.controlSpacing) {
                    SettingsPageHeader("About")
                    aboutAndSignOut
                }
                .padding(.horizontal, SettingsFormMetrics.pageInset)
                .padding(.bottom, 48)
            }
            .scrollClipDisabled()
        case .artwork:
            AppearanceDetailView(
                librariesScope: context.librariesScope, settingsNavigation: navigation,
                canManageProviders: metadataSettings != nil && !activeProfile.isKids,
                theme: theme, nightShift: nightShift, spoilers: spoilers, section: .artwork
            )
        case .navigationLayout:
            AppearanceDetailView(
                librariesScope: context.librariesScope, settingsNavigation: navigation,
                theme: theme, nightShift: nightShift, spoilers: spoilers, section: .navigation
            )
        case .profile:
            ProfileDetailView(
                context: context,
                appVersion: appVersion,
                appBuild: appBuild,
                repoURL: repoURL
            )
        case .servers:
            personalSources
        case .grownUps:
            GrownUpsUnlockView(context: context)
        case let .profileAppearance(profileID):
            ProfileAppearancePage(context: context, profileID: profileID)
        case let .profileLockSetup(profileID):
            ProfileLockSetupPage(context: context, profileID: profileID, syncEnabled: syncEnabled)
        case .parentalPINSetup:
            ParentalPINSetupPage(context: context)
        case .parentalPIN:
            ParentalPINDetailView(context: context)
        case .topShelf:
            TopShelfSettingsView(model: .shared)
        case let .profileSettings(profileID):
            ProfileSettingsDetailView(context: context, profileID: profileID, syncEnabled: syncEnabled)
        case .myLibraries:
            personalSources
        case .appearance:
            AppearanceDetailView(
                librariesScope: context.librariesScope,
                settingsNavigation: navigation,
                canManageProviders: metadataSettings != nil && !activeProfile.isKids,
                theme: theme,
                nightShift: nightShift,
                spoilers: spoilers
            )
        case .customizeHome:
            CustomizeHomeDetailView(
                discoveredLibraries: librariesStore.state,
                homeVisibility: homeVisibility,
                seerConfigured: seer.isConfigured,
                accounts: homeRowAccounts,
                spoilerSettings: spoilers.settings
            )
        case .customizeLibraries:
            if let libraryPresentationLoader {
                LibraryPresentationSettingsView(
                    model: libraryPresentation, cards: cardStyle, visibility: homeVisibility, accounts: homeRowAccounts,
                    loader: libraryPresentationLoader
                )
                .id(ObjectIdentifier(libraryPresentation))
            } else {
                InlineErrorMessage(Text("Library settings are unavailable."))
            }
        case .liveTV:
            LiveTVSettingsView(
                store: LiveTVViewSettingsStore(
                    namespace: liveTVPreferencesNamespace
                ),
                preferencesStore: LiveTVPreferencesStore(
                    namespace: liveTVPreferencesNamespace
                ),
                sourceManagement: liveTVSources.map { destination in { destination.content(preferences: $0) } }
            )
            .id(activeProfile.id)
        case .nightShift:
            NightShiftDetailView(model: nightShift)
        case .detailPage:
            DetailPageDetailView(
                cards: cardStyle,
                themeMusic: themeMusic,
                heroBackground: heroBackground
            )
        case .trailersAndMusic:
            TrailersAndMusicSettingsView(
                background: heroBackground, themeMusic: themeMusic, backIdentifier: "settings-category-back"
            )
        case .playback, .subtitles:
            PlaybackDetailView(
                playback: playback,
                subtitleBehavior: subtitleBehavior,
                subtitleStyle: subtitleStyle,
                subtitlePolicy: subtitlePolicy,
                audioPolicy: audioPolicy,
                canDownloadSubtitles: activeProfileCanDownloadSubtitles,
                subtitleProfileID: activeProfile.id,
                section: route == .subtitles ? .subtitles : .playback
            )
        case .subtitleStyle(let liveTV):
            if let subtitleStyleDestination {
                subtitleStyleDestination.content(
                    style: Binding(
                        get: { liveTV ? subtitleStyle.resolvedLiveTVStyle : subtitleStyle.style },
                        set: {
                            if liveTV { subtitleStyle.resolvedLiveTVStyle = $0 }
                            else { subtitleStyle.style = $0 }
                        }
                    ),
                    isLiveTV: liveTV
                )
                .id(activeProfile.id)
            } else {
                Text("The subtitle style editor is unavailable.")
            }
        case .spoilers:
            SpoilersDetailView(spoilers: spoilers)
        case .integrations:
            IntegrationsDetailView(
                trakt: trakt, simkl: simkl, wetrakr: wetrakr, publicMetaDB: publicMetaDB,
                makePublicMetaDBHistoryImport: makePublicMetaDBHistoryImport,
                makeTraktHistoryImport: makeTraktHistoryImport, makeSimklHistoryImport: makeSimklHistoryImport,
                makeWetrakrHistoryImport: makeWetrakrHistoryImport,
                mdbListHistory: mdbListHistory,
                makeAniListHistoryImport: makeAniListHistoryImport,
                makeMALHistoryImport: makeMALHistoryImport,
                anilist: anilist, mal: mal, lastfm: lastfm, playback: playback
            )
        case .metadata:
            if let metadataSettings {
                MetadataSettingsDetailView(deps: metadataSettings, onOpenArtwork: navigation.openArtwork)
            }
        case .metadataDiagnostics:
            if let metadataSettings {
                MetadataDiagnosticsDetailView(deps: metadataSettings)
            }
        case .seerr:
            SeerDetailView(seer: seer, knownServerHosts: knownServerHosts, profiles: profiles, onSetSeerrUser: onSetSeerrUser)
        case .syncSetup:
            syncSetupDetail
        case .syncTroubleshooting:
            if let syncRepair {
                SyncTroubleshootingView(
                    repair: syncRepair,
                    statusProvider: syncStatusSummary,
                    syncEnabled: syncEnabled,
                    onReviewErasure: !activeProfile.isKids && !isParentalSealed ? onReviewSyncErasure : nil
                )
            }
        case let .seerUserPicker(profileID):
            if profileID == seer.activeProfileID {
                SeerConnectionsView(seer: seer)
            } else {
                SeerSettingsPage {
                    Text("Switch to this profile to sign in to Seerr.")
                }
            }
        case .releaseNotes:
            ReleaseNotesSettingsView(model: .shared)
        case .attributions:
            AttributionsDetailView()
        case .help:
            HelpDiagnosticsDetailView(
                appVersion: appVersion,
                appBuild: appBuild,
                repoURL: repoURL,
                accounts: accounts,
                diagnostics: diagnostics,
                crashReporting: crashReporting,
                crashReportingConfigured: crashReportingConfigured
            )
        case .recentActivity:
            RecentActivityDetailView(
                crashReporting: crashReporting,
                crashReportingConfigured: crashReportingConfigured
            )
        case let .plexUser(accountID):
            PlexLinkedUserDetailView(scope: context.librariesScope, accountID: accountID)
        case .serverUser, .server:
            personalSources
        }
    }

    private var personalSources: some View {
        ProfileSourcesView(scope: context.librariesScope, canManage: { !isParentalSealed })
    }

    // MARK: - Header (inside the profile container)

    private var profileHeaderInline: some View {
        SettingsWorkspaceProfileHeader(
            profile: activeProfile, canEdit: !isParentalSealed,
            onSwitch: onSwitchProfile,
            onEdit: { source in
                navigation.pages.push(.profileSettings(profileID: activeProfile.id), sourceID: source)
                navigation.enterDetail()
            }
        )
    }

    // MARK: - iCloud sync and setup

    @ViewBuilder
    private var syncSetupDetail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 48) {
                SettingsPageHeader("iCloud Sync")
                if let onSetSyncEnabled {
                    SettingsPanel(
                        title: "iCloud Sync",
                        footer: "Keep profiles, settings, watchlist, and supported sign-ins in sync across your devices."
                    ) {
                        Toggle("Sync With iCloud", isOn: Binding(
                            get: { syncEnabled }, set: { onSetSyncEnabled($0) }
                        ))
                        .toggleStyle(SettingsSwitchToggleStyle())
                        .settingsWorkspaceEntry()
                        .modifier(SyncRecoveryDisabled(provider: syncStatusSummary)).settingsSearchAnchor("icloud-sync")

                        if syncEnabled, let syncStatusSummary {
                            HStack(spacing: 24) {
                                SyncStatusLine(provider: syncStatusSummary)
                                    .font(.callout)
                                    .plozzForeground(.secondary)
                                Spacer(minLength: 0)
                                if let onSyncNow {
                                    Button("Sync Now", action: onSyncNow)
                                        .buttonStyle(PlozzSeasonTabStyle(isSelected: false))
                                        .modifier(SyncRecoveryDisabled(provider: syncStatusSummary))
                                }
                            }
                            .padding(.top, 12)
                            .tvOSFocusSection()
                        }
                    }
                }

                if syncEnabled, onSetSyncEnabled != nil {
                    SettingsPanel(title: "Sync on This Device") {
                        ChannelScheduleSyncToggle { onSyncNow?() }
                            .modifier(SyncRecoveryDisabled(provider: syncStatusSummary))
                    }
                }

                if let onSetUpAnotherDevice {
                    SettingsPanel(contentPadding: .settingsPanelRowContent) {
                        setUpAnotherDeviceRow(onSetUpAnotherDevice)
                            .settingsWorkspaceEntry(onSetSyncEnabled == nil)
                    }
                }
                if !pendingSyncedServers.isEmpty {
                    SettingsPanel(title: "Servers to Set Up") {
                        ForEach(pendingSyncedServers, id: \.id) { server in
                            pendingServerRow(server)
                        }
                    }
                }
                if syncRepair != nil {
                    SettingsPanel(contentPadding: .settingsPanelRowContent) {
                        SettingsRouteLink(value: SettingsRoute.syncTroubleshooting) {
                            SettingsRowLabel(
                                icon: "wrench.and.screwdriver",
                                title: "Troubleshooting",
                                trailing: {
                                    Image(systemName: "chevron.forward")
                                        .font(.caption.weight(.semibold))
                                        .settingsRowSecondary()
                                }
                            )
                        }
                        .buttonStyle(SettingsFocusButtonStyle())
                    }
                }
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
    }

    private func pendingServerRow(_ server: SyncedAccountDescriptor) -> some View {
        HStack(alignment: .center, spacing: 16) {
            ProviderBrandMark(
                provider: server.provider, size: 44,
                mediaShareTransport: server.mediaShareTransportKind
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(server.serverName)
                    .font(.callout.weight(.medium))
                Text("Needs sign-in")
                    .font(.footnote)
                    .settingsRowSecondary()
            }
            Spacer()
            if let onSetUpPendingServer {
                Button("Set Up") { onSetUpPendingServer(server) }
                    .buttonStyle(PlozzSeasonTabStyle(isSelected: false))
            }
            Button("Ignore") { onIgnorePendingServer(server.id) }
                .buttonStyle(PlozzSeasonTabStyle(isSelected: false))
        }
        .padding(.vertical, 8)
        .tvOSFocusSection()
    }

    private func setUpAnotherDeviceRow(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 16) {
                rowIcon("qrcode")
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set Up Another Device")
                        .font(.callout.weight(.medium))
                    Text("Connect an iPhone or iPad.")
                        .font(.footnote)
                        .settingsRowSecondary()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
                    .settingsRowSecondary()
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    // MARK: - Helpers

    private var householdServersSummary: Text {
        if accounts.isEmpty { return Text(SettingsCopy.addSource) }
        return Text(verbatim: Set(accounts.map { $0.server.id }).count.formatted())
    }

    private var knownServerHosts: [String] {
        var seen = Set<String>()
        var hosts: [String] = []
        for account in accounts {
            guard let host = account.server.baseURL.host, seen.insert(host).inserted else { continue }
            hosts.append(host)
        }
        return hosts
    }

    private var seerrRowValue: Text {
        seer.savedBaseURLString == nil ? Text("Not connected") : Text("Connected")
    }

    private func rowIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 22, weight: .regular))
            .frame(width: 30, height: 30)
            .settingsRowIcon()
    }

    @ViewBuilder
    private func navRow(
        _ title: LocalizedStringResource,
        icon: String,
        assetIcon: String? = nil,
        value: Text?,
        route: SettingsRoute
    ) -> some View {
        navRow(Text(title), icon: icon, assetIcon: assetIcon, value: value, route: route) { EmptyView() }
    }

    private func navRow(
        verbatim title: String,   // l10n:content — deliberately verbatim (brand names)
        icon: String,
        assetIcon: String? = nil,
        value: Text?,
        route: SettingsRoute
    ) -> some View {
        navRow(Text(verbatim: title), icon: icon, assetIcon: assetIcon, value: value, route: route) { EmptyView() }
    }

    @ViewBuilder
    private func navRow<Secondary: View>(
        _ title: LocalizedStringResource,
        icon: String,
        assetIcon: String? = nil,
        value: Text?,
        route: SettingsRoute,
        @ViewBuilder secondary: () -> Secondary
    ) -> some View {
        navRow(Text(title), icon: icon, assetIcon: assetIcon,
               value: value, route: route, secondary: secondary)
    }

    private func navRow<Secondary: View>(
        _ title: Text,
        icon: String,
        assetIcon: String? = nil,
        value: Text?,
        route: SettingsRoute,
        @ViewBuilder secondary: () -> Secondary
    ) -> some View {
        SettingsRouteLink(value: route) {
            SettingsRowLabel(icon: icon, assetIcon: assetIcon, title: title, secondary: secondary) {
                HStack(spacing: 16) {
                    if let value {
                        value
                            .font(.subheadline)
                            .settingsRowSecondary()
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .settingsRowSecondary()
                }
            }
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }

    private func sectionRow(
        _ title: LocalizedStringResource, icon: String,
        value: Text? = nil, subtitle: Text? = nil, route: SettingsRoute
    ) -> some View {
        SettingsSectionButton(title: Text(title), icon: icon, value: value, subtitle: subtitle, route: route)
    }
}

private extension ProfileSettingsCategory {
    var settingsRoute: SettingsRoute {
        switch self {
        case .playback: .playback
        case .subtitles: .subtitles
        case .trailersAndMusic: .trailersAndMusic
        case .liveTV: .liveTV
        case .libraries: .myLibraries
        case .appearance: .appearance
        case .customizeHome: .customizeHome
        case .screensNavigation: .screensNavigation
        case .ratingsAndSpoilers: .allScreens
        case .trackers: .integrations
        case .seerr: .seerr
        case .language: .language
        }
    }
}

private struct SyncTroubleshootingView: View {
    let repair: SyncRepairActions
    let statusProvider: SyncStatusProvider?
    let syncEnabled: Bool
    let onReviewErasure: (() -> Void)?
    @State private var confirmsReset = false

    var body: some View {
        let isRecovering = statusProvider?.make().isRecovering == true
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                SettingsPageHeader("Troubleshooting")
                if let statusProvider {
                    SyncComparisonPanel(provider: statusProvider)
                    SyncDataBreakdown(provider: statusProvider)
                }
                SettingsPanel(
                    title: "Recovery",
                    contentPadding: .settingsPanelRowContent
                ) {
                    VStack(spacing: 12) {
                        SyncRecoveryWarning()

                        Button(action: repair.redownload) {
                            SettingsRowLabel(
                                icon: "arrow.down.circle",
                                title: "Reload From iCloud",
                                secondary: {
                                    Text("Download the latest shared settings.")
                                        .font(.footnote)
                                        .settingsRowSecondary()
                                }
                            )
                        }
                        .buttonStyle(SettingsFocusButtonStyle())
                        .disabled(isRecovering || !syncEnabled)
                        .accessibilityIdentifier("cloud-sync-reload")

                        Button { confirmsReset = true } label: {
                            SettingsRowLabel(
                                icon: "arrow.clockwise",
                                title: "Reset Sync",
                                secondary: {
                                    Text("Replace iCloud data with this Apple TV’s copy.")
                                        .font(.footnote)
                                        .settingsRowSecondary()
                                }
                            )
                        }
                        .buttonStyle(SettingsFocusButtonStyle())
                        .disabled(isRecovering || !syncEnabled)
                    }
                }
                LiveTVPortableSyncPendingSettings()
                if let onReviewErasure {
                    SettingsPanel(contentPadding: .settingsPanelRowContent) {
                        Button(action: onReviewErasure) {
                            SettingsRowLabel(icon: "trash", title: "Erase Sync Data")
                        }
                        .buttonStyle(SettingsFocusButtonStyle())
                        .disabled(isRecovering)
                        .accessibilityIdentifier("cloud-sync-erase")
                    }
                }
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .alert("Reset synced data?", isPresented: $confirmsReset) {
            Button("Reset", role: .destructive, action: repair.reset)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Replaces iCloud data with this Apple TV’s copy. Other devices keep their logins.")
        }
    }
}

private struct SyncComparisonPanel: View {
    let provider: SyncStatusProvider

    var body: some View {
        let status = provider.make()
        SettingsPanel(
            title: "Compare Devices",
            footer: "These should match on every device."
        ) {
            LabeledSettingRow("iCloud items", labelWidth: 220) {
                Text(verbatim: status.itemCount?.formatted() ?? "—")
            }
            LabeledSettingRow("iCloud account", labelWidth: 220) {
                Text(verbatim: status.accountTag.map { "\($0)…" } ?? "—")
            }
        }
    }
}

#endif
