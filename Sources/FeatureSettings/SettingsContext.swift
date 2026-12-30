#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureProfiles
import MDBListService

struct SettingsContext {
    let spoilers: SpoilerSettingsModel
    let playback: PlaybackSettingsModel
    let theme: ThemeSettingsModel
    let homeVisibility: HomeLibraryVisibilityModel
    let discoveredLibraries: LoadState<[AggregatedLibrary]>
    let refreshingLibraryAccountIDs: Set<String>
    let unreachableLibraryAccountIDs: Set<String>
    var libraryFailures: [String: AppError] = [:]
    let reloadLibraries: () async -> Void
    let accounts: [Account]
    let activeAccountID: String?
    let profiles: [Profile]
    let activeProfile: Profile
    let automaticSignIn: AutomaticSignInSettings
    let isAccountIncludedInActiveProfile: (String) -> Bool
    let onSetAccountIncluded: (String, Bool) -> Void
    let onSwitchProfile: () -> Void
    let onSaveProfile: (ProfileDraft) -> Void
    let onCreateProfile: (ProfileDraft) -> Void
    let onUpdateProfileCosmetics: (ProfileDraft) -> Void
    let onDeleteProfile: (String) -> Void
    let pushRoute: (SettingsRoute) -> Void
    let onAddAccount: () -> Void
    var hasParentalPIN: Bool = false
    var isParentalUnlocked: Bool = false
    var matchesParentalPIN: (String) -> Bool = { _ in false }
    var onParentalUnlock: () -> Void = {}
    var onSetParentalPIN: (ParentalPIN?) -> Bool = { _ in false }
    let onAddUser: (MediaServer) -> Void
    let onRemoveAccount: (Account) -> Void
    let onRemoveAccountEverywhere: (Account) -> Void
    let offersRemoveEverywhere: Bool
    let onRescanShare: (String) -> Void
    let onSignOutAll: () -> Void
    let plexHomeUsersFetcher: (String) async -> [PlexHomeUser]
    let onSelectPlexHomeUser: (String, PlexHomeUser?) -> Void
    let onSetProfileLock: (String, ProfileLock?) -> Void
    let validatePlexPIN: (String, String) async -> PlexPINValidationResult
    let onSetKidsProfile: (String, Bool) -> Void
    let isProfileUnlocked: (String) -> Bool
    let onProfileUnlocked: (String) -> Void
}

public enum SettingsRoute: Hashable {
    case search
    case searchResult(String)
    case language
    case screensNavigation
    case allScreens
    case about
    case artwork
    case navigationLayout
    case searchScreen
    case profile
    case liveTV
    case profileSettings(profileID: String)
    case grownUps
    case profileAppearance(profileID: String)
    case profileLockSetup(profileID: String)
    case parentalPINSetup
    case parentalPIN
    case topShelf
    /// Features still being tested (Manage Plozz › Experimental).
    case experimental
    /// Experimental › Sonos: the Sonos speaker's sound profiles.
    case sonos
    case servers
    case myLibraries
    case appearance
    case customizeHome
    case customizeLibraries
    case detailPage
    case nightShift
    case playback
    case subtitles
    case trailersAndMusic
    case subtitleStyle(liveTV: Bool)
    case spoilers
    case integrations
    case metadata
    case metadataDiagnostics
    case seerr
    case syncSetup
    case syncTroubleshooting
    case seerUserPicker(profileID: String)
    case releaseNotes
    case attributions
    case help
    case recentActivity
    case plexUser(accountID: String)
    case serverUser(serverKey: String)
    case server(key: String)
}

enum SettingsRouteAccess: Equatable {
    case allowed, parentalPIN, adultProfile
}

extension SettingsRoute {
    var isSearchResult: Bool {
        if case .searchResult = self { return true }
        return false
    }

    var usesFullScreenDetail: Bool {
        switch self {
        case .searchResult(let id):
            return SettingsSearchCatalog.entry(id: id).map {
                $0.page == .subtitleStyle || $0.page == .liveSubtitleStyle || $0.page == .profileAppearance
            } == true
        case .subtitleStyle, .profileAppearance, .profileLockSetup, .parentalPINSetup, .sonos:
            return true
        default:
            return false
        }
    }

    func access(activeProfileID: String, isKids: Bool, isParentalSealed: Bool) -> SettingsRouteAccess {
        guard isKids else { return .allowed }
        switch self {
        case .searchResult(let id):
            guard let entry = SettingsSearchCatalog.entry(id: id) else { return .allowed }
            if entry.requiresAdultProfile { return .adultProfile }
            return entry.page.requiresParentalAuthorization && isParentalSealed ? .parentalPIN : .allowed
        case .profile, .servers, .server, .parentalPIN, .topShelf, .experimental, .sonos, .searchScreen,
             .metadata, .metadataDiagnostics, .seerr, .seerUserPicker,
             .syncSetup, .syncTroubleshooting:
            return .adultProfile
        case .myLibraries, .plexUser, .serverUser, .parentalPINSetup:
            return isParentalSealed ? .parentalPIN : .allowed
        case let .profileSettings(profileID), let .profileLockSetup(profileID):
            guard profileID == activeProfileID else { return .adultProfile }
            return isParentalSealed ? .parentalPIN : .allowed
        case let .profileAppearance(profileID):
            return profileID == activeProfileID ? .allowed : .adultProfile
        default:
            return .allowed
        }
    }
}

@MainActor
@Observable
public final class SettingsNavigationModel {
    #if os(tvOS)
    let pages = SettingsPageNavigation<SettingsRoute>()
    var searchQuery = ""
    private(set) var isSearching = false

    func beginSearch() {
        select(.search)
        isSearching = true
    }

    func endSearch() {
        searchQuery = ""
        isSearching = false
        select(.search)
        returnToSidebar()
    }

    var path: [SettingsRoute] {
        get { pages.routes }
        set { pages.routes = newValue }
    }
    #else
    var path: [SettingsRoute] = []
    #endif
    var section: SettingsRoute = .playback
    var isCategoryOpen: Bool {
        #if os(tvOS)
        !pages.pages.isEmpty
        #else
        !path.isEmpty
        #endif
    }
    var focusInDetail = false
    var restoringSidebar = true
    var enteringDetail = false
    var sidebarFocusRequest = 0
    var detailFocusRequest = 0
    var appearanceRowID: String?

    public init() {}

    func openArtwork() {
        appearanceRowID = "artwork"
        select(.appearance)
        path = [.appearance, .artwork]
        enterDetail()
    }

    public func openHomeCustomization() {
        #if os(tvOS)
        searchQuery = ""
        isSearching = false
        #endif
        resetPages()
        select(.customizeHome)
        enterDetail()
    }

    func select(_ route: SettingsRoute) {
        guard section != route else { return }
        resetPages()
        section = route
    }

    func enterDetail(sourceID: UUID? = nil) {
        restoringSidebar = false
        enteringDetail = true
        detailFocusRequest += 1
        if !isCategoryOpen {
            #if os(tvOS)
            pages.push(section, sourceID: sourceID)
            #else
            path = [section]
            #endif
        }
    }

    func returnToSidebar() {
        resetPages()
        restoreCategoryFocus()
    }

    func restoreCategoryFocus() {
        #if os(tvOS)
        let categoryAlreadyFocused = !focusInDetail && !enteringDetail && !restoringSidebar
        #endif
        enteringDetail = false
        focusInDetail = false
        #if os(tvOS)
        if pages.returnSourceID != nil {
            restoringSidebar = !categoryAlreadyFocused
            return
        }
        #endif
        restoringSidebar = true
        sidebarFocusRequest += 1
    }

    func resetForProfile() {
        resetPages()
        #if os(tvOS)
        searchQuery = ""
        isSearching = false
        #endif
        section = .playback
        appearanceRowID = nil
        returnToSidebar()
    }

    private func resetPages() {
        #if os(tvOS)
        pages.reset()
        #else
        path.removeAll()
        #endif
    }
}

extension View {
    @ViewBuilder
    func settingsWorkspaceEntry(_ isEntry: Bool = true) -> some View {
        #if os(tvOS)
        settingsPageEntryFocus(enabled: isEntry)
        #else
        self
        #endif
    }
}

extension EdgeInsets {
    static var settingsPanelDefault: EdgeInsets {
        EdgeInsets(top: SettingsFormMetrics.pageInset, leading: SettingsFormMetrics.pageInset,
                   bottom: SettingsFormMetrics.pageInset, trailing: SettingsFormMetrics.pageInset)
    }

    static var settingsPanelRowContent: EdgeInsets {
        EdgeInsets(top: PlozzTheme.Spacing.medium, leading: SettingsFormMetrics.pageInset,
                   bottom: PlozzTheme.Spacing.medium, trailing: SettingsFormMetrics.pageInset)
    }
}

struct SettingsPanel<Content: View>: View {
    @Environment(\.themePalette) private var palette
    let title: LocalizedStringResource?
    var subtitle: LocalizedStringResource?
    var footer: LocalizedStringResource?
    var contentPadding: EdgeInsets
    var showsSurface: Bool
    @ViewBuilder let content: Content

    init(
        title: LocalizedStringResource? = nil,
        subtitle: LocalizedStringResource? = nil,
        footer: LocalizedStringResource? = nil,
        contentPadding: EdgeInsets = .settingsPanelDefault,
        showsSurface: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.footer = footer
        self.contentPadding = contentPadding
        self.showsSurface = showsSurface
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if title != nil || subtitle != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if let title {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .textCase(.uppercase)
                            .tracking(1.0)
                            .plozzForeground(.secondary)
                    }
                    if let subtitle {
                        Text(subtitle)
                            #if os(tvOS)
                            .font(SettingsRowMetrics.helperFont)
                            #else
                            .font(.footnote)
                            #endif
                            .plozzForeground(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            content
            if let footer {
                Text(footer)
                    #if os(tvOS)
                    .font(SettingsRowMetrics.helperFont)
                    #else
                    .font(.footnote)
                    #endif
                    .plozzForeground(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(contentPadding)
        .modifier(ConditionalRaisedSurface(active: showsSurface, cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius))
    }
}

private struct ConditionalRaisedSurface: ViewModifier {
    let active: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if active {
            content.settingsGroupSurface(cornerRadius: cornerRadius)
        } else {
            content
        }
    }
}

/// A tvOS scroll view follows focus, so a read-only panel with no focusable children can be
/// unreachable unless the panel itself takes focus.
struct FocusableSettingsPanel<Content: View>: View {
    let title: LocalizedStringResource?
    var footer: LocalizedStringResource?
    var onActivate: (() -> Void)?
    @ViewBuilder let content: Content

    init(
        title: LocalizedStringResource? = nil,
        footer: LocalizedStringResource? = nil,
        onActivate: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.onActivate = onActivate
        self.content = content()
    }

    var body: some View {
        SettingsPanel(title: title, footer: footer, showsSurface: false) { content }
            .plozzFocusableCard(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
            .plozzAdaptiveCardSurface()
            .accessibilityElement(children: .combine)
            .onTapGesture { onActivate?() }
    }
}

struct ProviderIcon: View {
    let provider: ProviderKind
    var size: CGFloat = 14
    var mediaShareTransport: MediaShareTransportKind? = nil
    var siteURL: URL? = nil

    var body: some View {
        ProviderBrandMark(
            provider: provider, size: size, mediaShareTransport: mediaShareTransport, siteURL: siteURL
        )
    }

    static func tint(_ provider: ProviderKind) -> Color {
        ProviderBrandMark.brandTint(provider)
    }
}

struct AccountAvatar: View {
    let name: String
    let imageURL: URL?
    var size: CGFloat = 40

    @Environment(\.settingsRowIsFocused) private var isFocused
    @Environment(\.settingsRowFocusForeground) private var focusForeground
    @Environment(\.themePalette) private var palette

    var body: some View {
        Group {
            if let imageURL {
                FallbackAsyncImage(urls: [imageURL], variant: .musicThumbnail) { placeholder }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(
                isFocused
                    ? focusForeground.opacity(0.16)
                    : palette.primaryText.opacity(0.10)
            )
            Text(String(name.prefix(1)).uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(
                    isFocused ? focusForeground : palette.secondaryText
                )
        }
    }
}

#endif
