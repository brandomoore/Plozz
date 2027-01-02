#if os(macOS)
import CoreModels
import CoreSecureStore
import FeatureShareOnboarding
import HomeBrowseKit
import MetadataKit
import SeerService
import SharedRendering
import SwiftUI

extension View {
    func macAppearance(_ model: ThemeSettingsModel?) -> some View {
        modifier(MacAppearance(model: model))
    }

    /// Setting the scheme above NavigationSplitView pins its AppKit hosts to their initial
    /// appearance. Apply it inside each column instead.
    func macContentScheme() -> some View {
        modifier(MacContentScheme())
    }

    func macSheetSurface(settings: Bool = false) -> some View {
        background { MacPageBackground(settings: settings) }
            .clipShape(.rect(cornerRadius: 20, style: .continuous))
            .presentationBackground(.clear)
    }
}

private struct MacContentScheme: ViewModifier {
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        let resolved: ColorScheme = palette.isLight ? .light : .dark
        content.transformEnvironment(\.colorScheme) { scheme in
            if scheme != resolved { scheme = resolved }
        }
    }
}

private struct MacAppearance: ViewModifier {
    let model: ThemeSettingsModel?
    @Environment(\.colorScheme) private var systemColorScheme

    func body(content: Content) -> some View {
        let theme = model?.theme ?? .default
        let palette = ThemePalette.palette(for: theme, systemColorScheme: systemColorScheme)
        content
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .tint(palette.accent)
            .environment(\.themePalette, palette)
            .environment(\.gradientBackgroundsEnabled, model?.gradientEnabled ?? ThemeSettingsStore.defaultGradientEnabled)
            .syncsWindowInterfaceStyle(theme.preferredColorScheme)
    }
}

struct MacPageBackground: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradient
    var settings = false

    var body: some View {
        Group {
            if gradient {
                let canvas = MacRootView.defaultWindowSize
                Color.clear.overlay {
                    ThemeMesh.mesh(colors: ThemeMesh.meshColors(tint: nil, palette: palette))
                        .frame(minWidth: canvas.width, minHeight: canvas.height)
                }
                .clipped()
            } else {
                settings ? palette.settingsBackground : palette.backgroundBase
            }
        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct MacSetupPage<Content: View>: View {
    var choosingProfile = false
    @ViewBuilder let content: (_ compact: Bool) -> Content
    @Environment(\.themePalette) private var palette

    var body: some View {
        GeometryReader { proxy in
            if choosingProfile {
                MacSetupProfiles(size: proxy.size)
            } else {
                MacSetupScroll(size: proxy.size) { content(proxy.size.height < 600) }
            }
        }
        .background { MacPageBackground() }
        .controlSize(.large)
        .tint(palette.accent)
        .macContentScheme()
    }
}

struct MacSetupScroll<Content: View>: View {
    let size: CGSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        let compact = size.height < 600
        ScrollView {
            VStack(spacing: compact ? 16 : 28, content: content)
                .frame(maxWidth: 600)
                .padding(.horizontal, 32)
                .padding(.vertical, compact ? 18 : 32)
                .frame(maxWidth: .infinity, minHeight: size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct MacWelcomeHeader: View {
    let compact: Bool
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: compact ? 10 : 14) {
            MacLogo(brand: brand)
                .frame(width: compact ? 112 : 148, height: compact ? 53 : 70)
                .accessibilityAddTraits(.isHeader)
            Text("Free forever and open source.").font(.body).foregroundStyle(palette.secondaryText)
        }
    }
}

private struct MacSetupProfiles: View {
    let size: CGSize
    @Environment(MacSession.self) private var session
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themePalette) private var palette
    @Namespace private var identity
    @FocusState private var focusedProfile: Profile.ID?
    @State private var flight: UUID?
    @State private var selectedFromGrid = false

    var body: some View {
        let profiles = session.selectableProfiles
        let layout = ProfilePickerGridLayout(width: min(600, size.width - 64), itemCount: profiles.count,
                                             usesAccessibleText: dynamicTypeSize.isAccessibilitySize, horizontalInset: 0)
        let columns = CGFloat(layout.columnCount)
        let gridWidth = min(layout.contentWidth, columns * 156)
        let tileWidth = (gridWidth - (columns - 1) * layout.columnSpacing) / columns
        let selection = session.unlockRequest?.selection ?? session.plexHome.pending?.selection
        let selected = selection?.fromChooser == true ? selection?.target : nil
        let inPrompt = selected != nil && (flight == nil || reduceMotion)
        ZStack {
            MacSetupScroll(size: size) {
                VStack(spacing: 24) {
                    Text(profiles.count > 1 ? "Who’s watching?" : "Profiles")
                        .font(.largeTitle.bold()).foregroundStyle(palette.primaryText).accessibilityAddTraits(.isHeader)
                        .modifier(MacProfileDeparture(departing: selected != nil))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: layout.columnSpacing, alignment: .top),
                                             count: layout.columnCount), spacing: 24) {
                        ForEach(profiles) { profile in
                            Button {
                                session.select(profile: profile.id, fromChooser: true)
                                selectedFromGrid = session.switchingProfile
                                if session.switchingProfile, !reduceMotion { flight = UUID() }
                            } label: {
                                MacProfileChoiceLabel(profile: profile, size: layout.avatarSize, namespace: identity,
                                                      isSource: selected?.id != profile.id)
                                    .frame(maxWidth: .infinity)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(MacProfileChoiceStyle())
                            .focused($focusedProfile, equals: profile.id)
                            .help(Text(verbatim: profile.name))
                            .zIndex(selected?.id == profile.id ? 1 : 0)
                            .modifier(MacProfileDeparture(departing: selected != nil && selected?.id != profile.id))
                            .animation(nil) { $0.opacity(inPrompt && selected?.id == profile.id ? 0 : 1) }
                        }
                    }
                    .frame(maxWidth: gridWidth)
                }
                if session.viewer != nil {
                    Button("Open File", systemImage: "folder") { session.importing = true }.macPageControl()
                        .modifier(MacProfileDeparture(departing: selected != nil))
                }
            }
            .disabled(selected != nil)
            .allowsHitTesting(selected == nil)
            .accessibilityHidden(selected != nil)

            if let selected {
                let label = MacProfileChoiceLabel(profile: selected, size: layout.avatarSize, namespace: identity,
                                                  drawsIdentity: inPrompt, nameWidth: tileWidth)
                let prompt = MacChooserPrompt(identity: label, size: size, fromGrid: selectedFromGrid)
                Group {
                    if let request = session.unlockRequest {
                        MacProfilePIN(request: request, chooser: prompt).id(request.id)
                    } else if let request = session.plexHome.pending {
                        MacPlexUnlock(session: session, request: request, chooser: prompt).id(request.id)
                    }
                }
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.18)),
                    removal: .opacity.animation(.easeOut(duration: 0.09))
                ))
            }
        }
        .transaction(value: selected?.id) { transaction in
            transaction.animation = reduceMotion ? nil : .smooth(duration: 0.36)
            guard let flight, selected != nil else { return }
            transaction.addAnimationCompletion(criteria: .removed) {
                if self.flight == flight { self.flight = nil }
            }
        }
        .onChange(of: selected?.id) { previous, current in
            if current == nil {
                flight = nil
                selectedFromGrid = false
            }
            focusedProfile = current == nil ? previous : nil
        }
    }
}

struct MacChooserPrompt {
    let identity: MacProfileChoiceLabel
    let size: CGSize
    let fromGrid: Bool

    func page<Content: View>(_ content: Content, back: Bool = false, submitting: Bool = false,
                             cancel: @escaping () -> Void) -> some View {
        let returnsToPicker = fromGrid || back
        return MacSetupScroll(size: size) { content }
            .overlay(alignment: returnsToPicker ? .topLeading : .topTrailing) {
                MacSheetNavigationButton(back: returnsToPicker, action: cancel)
                    .disabled(submitting)
                    .padding(16)
            }
    }
}

private struct MacProfileDeparture: ViewModifier {
    let departing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(departing ? 0 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12).delay(departing ? 0 : 0.16), value: departing)
    }
}

struct MacProfileChoiceLabel: View {
    let profile: Profile
    let size: CGFloat
    let namespace: Namespace.ID
    var isSource = true
    var drawsIdentity = true
    var nameWidth: CGFloat?
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 14) {
            MacProfileAvatar(profile: profile, size: size, photo: session.portraits[profile])
                .overlay { Circle().strokeBorder(.primary.opacity(0.12)) }
            ProfileNameLabel(profile: profile)
                .font(.title3.weight(.medium)).foregroundStyle(palette.primaryText)
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: nameWidth)
        }
        .matchedGeometryEffect(id: profile.id, in: namespace, properties: reduceMotion ? [] : .position, isSource: isSource)
        .opacity(drawsIdentity ? 1 : 0)
    }
}

private struct MacProfileChoiceStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.vertical, 10)
            .background(.primary.opacity(configuration.isPressed ? 0.12 : hovered && enabled ? 0.07 : 0),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 20, style: .continuous))
            .scaleEffect(reduceMotion || !enabled ? 1 : configuration.isPressed ? 0.98 : hovered ? 1.035 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
            .onHover { hovered = $0 }
    }
}

private struct MacPendingServers: View {
    let session: MacSession

    var body: some View {
        if session.canManageSync, !session.cloud.pending.isEmpty {
            Menu("Servers to Set Up") {
                ForEach(session.cloud.pending) { server in
                    Button { session.signIn(to: server) } label: {
                        Text(verbatim: "\(server.serverName) · \(server.userName)")
                    }
                }
            }
            .fixedSize()
        }
    }
}

struct MacWelcome: View {
    @Environment(MacSession.self) private var session
    @State private var editingPIN = false
    @State private var removingPIN = false
    @State private var addingProfile = false
    @State private var managingProfiles = false

    var body: some View {
        MacSetupPage(choosingProfile: session.store != nil && session.viewer == nil) { compact in
            if session.store == nil {
                MacWelcomeHeader(compact: compact)
                Button("Retry", action: session.restore)
                    .macPageControl()
            } else {
                if session.selectableProfiles.count > 1 {
                    MacProfilePicker().labelsHidden().frame(maxWidth: 240)
                } else if let profile = session.activeProfile {
                    Text(verbatim: profile.name).font(.headline)
                }
                if session.canManageProfiles {
                    let pending = session.cloud.pending
                    if pending.isEmpty {
                        Text("No libraries available.").font(.title2.bold())
                        addSource.macProviderPrimary()
                    } else {
                        Text("Saved Servers").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        ForEach(pending) { server in
                            HStack(spacing: 12) {
                                MacProviderMark(kind: server.provider).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: server.serverName).font(.headline)
                                    Text(verbatim: server.serverName == server.provider.displayName
                                         ? server.userName : "\(server.provider.displayName) · \(server.userName)")
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 12)
                                Button("Sign In") { session.signIn(to: server) }
                                    .macProviderPrimary(defaultAction: pending.count == 1)
                                    .disabled(!session.canManageSync || session.busy || session.cloud.status.isRecovering)
                            }
                            .frame(maxWidth: 400)
                        }
                    }
                    Menu("More") {
                        if !pending.isEmpty { addSource }
                        if session.canManageSync, session.cloud.setup != nil {
                            Button("Open Setup Invitation…", systemImage: "qrcode.viewfinder") {
                                session.setupInvitations.present(.open, in: session, fromSettings: false)
                            }
                            .disabled(!session.canPresentDeviceSetup)
                        }
                        Button("Open File", systemImage: "folder") { session.importing = true }
                        Divider()
                        Button("Add Profile") { addingProfile = true }
                        Button("Manage Profiles") { managingProfiles = true }
                        if session.activeProfile?.lock != nil {
                            Button("Lock Profile", action: session.lockCurrentProfile)
                            Button { editingPIN = true } label: { Text(ProfileLockCopy.editPIN) }
                            Button { removingPIN = true } label: { Text(ProfileLockCopy.delete) }
                        }
                    }
                    .fixedSize()
                } else {
                    Text("No libraries available.")
                }
            }
        }
        .disabled(session.player != nil)
        .accessibilityHidden(session.player != nil)
        .sheet(isPresented: $editingPIN) { MacProfilePIN(request: nil, editing: true) }
        .sheet(isPresented: $removingPIN) { MacProfilePIN(request: nil, editing: true, removing: true) }
        .sheet(isPresented: $addingProfile) { MacNewProfile(session: session) }
        .sheet(isPresented: $managingProfiles) { MacProfileManagement(session: session) { _, _ in } }
    }

    private var addSource: some View {
        Button("Add Source") { session.choosingServer = true }
    }
}

struct MacLogo: View {
    let brand: PlozzLogoChoice

    var body: some View {
        OnboardingBrandMark(brand: brand, modernAssets: .main)
    }
}

struct MacProviderChoices: View {
    let select: (ProviderKind) -> Void
    @Environment(\.macReduceTransparency) private var reduceTransparency

    private static let servers: [ProviderKind] = [.jellyfin, .plex, .emby, .silo]
    private static var otherSources: [ProviderKind] {
        var kinds: [ProviderKind] = [.mediaShare, .iptv]
        #if DEBUG
        kinds.append(.subsonic)
        #endif
        return kinds
    }

    static var providers: [ProviderKind] { servers + otherSources }

    var body: some View {
        let choices = VStack(alignment: .leading, spacing: 16) {
            MacSourceGroup(title: "Media Servers", providers: Self.servers, select: select)
            MacSourceGroup(title: "Other Sources", providers: Self.otherSources, select: select)
        }
        .controlSize(.regular)

        if #available(macOS 26, *), !reduceTransparency {
            choices.buttonStyle(.plain)
        } else {
            choices.buttonStyle(MacCardButtonStyle())
        }
    }
}

private struct MacSourceGroup: View {
    let title: LocalizedStringResource
    let providers: [ProviderKind]
    let select: (ProviderKind) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.macReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .headline) private var minimumTileWidth: CGFloat = 184

    var body: some View {
        let minimum = providers.count == 3 ? minimumTileWidth : max(220, minimumTileWidth)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.secondaryText)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12)], spacing: 12) {
                ForEach(providers, id: \.self) { kind in
                    Button { select(kind) } label: {
                        if #available(macOS 26, *), !reduceTransparency {
                            MacSourceTileLabel(choice: .provider(kind))
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .glassEffect(.regular.interactive(), in: CardGeometry.card)
                        } else {
                            MacSourceTileLabel(choice: .provider(kind))
                        }
                    }
                    .accessibilityIdentifier("add-server-provider-\(kind.rawValue)")
                }
            }
        }
    }
}

private struct MacSetupSourceList: View {
    let compact: Bool
    let includesOptions: Bool
    let select: (SetupSourceChoice) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.macReduceTransparency) private var reduceTransparency
    @State private var hovered: SetupSourceChoice?

    var body: some View {
        VStack(spacing: compact ? 8 : 12) {
            section(MacProviderChoices.providers.map(SetupSourceChoice.provider))
            if includesOptions { section([.options]) }
        }
    }

    private func section(_ rows: [SetupSourceChoice]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.self) { choice in
                if choice != rows.first {
                    Divider().padding(.leading, compact ? 58 : 68)
                }
                Button { select(choice) } label: {
                    MacSourceTileLabel(choice: choice, compact: compact, spacing: 12)
                        .padding(.horizontal, 16)
                        .padding(.vertical, compact ? 2 : 6)
                        .background(palette.primaryText.opacity(hovered == choice ? 0.07 : 0))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = choice }
                    else if hovered == choice { hovered = nil }
                }
                .accessibilityIdentifier(choice.accessibilityIdentifier)
            }
        }
        .controlSize(.regular)
        .frame(maxWidth: 510)
        .background(reduceTransparency ? palette.cardOpaqueSurface : palette.cardSurface)
        .clipShape(CardGeometry.card)
        .overlay { CardGeometry.card.strokeBorder(palette.cardBorder).allowsHitTesting(false) }
    }
}

private struct MacSourceTileLabel: View {
    let choice: SetupSourceChoice
    var compact = false
    var spacing: CGFloat = 8
    @Environment(\.themePalette) private var palette

    private static let shareProtocols = MediaShareTransportCatalog.preferenceOrder
        .map(\.badgeLabel)
        .joined(separator: ", ")

    var body: some View {
        let subtitle: String? = switch choice { // l10n:content — protocol and service names
        case .provider(.mediaShare): Self.shareProtocols
        case .provider(.iptv): "M3U · Xtream"
        case .provider(.subsonic): "Subsonic"
        default: nil
        }
        HStack(spacing: spacing) {
            switch choice {
            case .provider(let kind): MacProviderMark(kind: kind, size: compact ? 30 : 40).accessibilityHidden(true)
            case .options: SetupOptionsMark(size: compact ? 30 : 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                switch choice {
                case .provider(.mediaShare): Text("Add Share")
                case .provider(.subsonic): Text(verbatim: "Navidrome")
                case .provider(let kind): Text(verbatim: kind.displayName)
                case .options: Text("Setup Options")
                }
                if let subtitle {
                    Text(verbatim: subtitle).font(.caption).foregroundStyle(palette.secondaryText)
                }
            }
            .font(.headline)
            .foregroundStyle(palette.primaryText)
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                .foregroundStyle(palette.secondaryText).accessibilityHidden(true)
        }
        .frame(minHeight: compact ? 34 : 48)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct MacProviderMark: View {
    let kind: ProviderKind
    var size: CGFloat = 40

    var body: some View {
        let (name, tint): (String, Color) = switch kind {
        case .jellyfin: ("JellyfinLogo", .purple)
        case .plex: ("PlexLogo", .orange)
        case .emby: ("EmbyLogo", .green)
        case .silo: ("SiloLogo", .brown)
        case .subsonic: ("NavidromeLogo", .cyan)
        case .iptv: ("antenna.radiowaves.left.and.right", .pink)
        case .mediaShare: ("externaldrive.connected.to.line.below.fill", .teal)
        }
        return Circle().fill(tint.opacity(0.18)).frame(width: size, height: size)
            .overlay {
                if kind == .iptv || kind == .mediaShare {
                    Image(systemName: name).font(.title3)
                } else {
                    Image(name).renderingMode(kind == .silo ? .original : .template)
                        .resizable().scaledToFit().padding(size * (kind == .plex ? 7 : 9) / 40)
                }
            }.foregroundStyle(tint)
    }
}

struct MacLibraryChoices: View {
    let library: MacLibrary

    var body: some View {
        ForEach([library] + library.additional, id: \.account.id) { owner in
            if !owner.sourceChoices.isEmpty {
                HStack {
                    Label { Text(verbatim: owner.sourceName) } icon: { Image(systemName: "server.rack") }
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(verbatim: owner.account.server.provider.displayName)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Divider()
                MacSourceLibraries(library: library, owner: owner)
            }
        }
    }
}

struct MacSourceLibraries: View {
    let library: MacLibrary
    let owner: MacLibrary

    var body: some View {
        ForEach(owner.sourceChoices) { entry in
            let section = entry.library
            Toggle(isOn: Binding(get: { library.home.isVisibleOnHome(entry) }, set: {
                guard library.source(owner.account.id) === owner,
                      library.home.setIncluded($0, library: entry, choices: owner.sourceChoices) else { return }
                library.recent = []
                library.revision = UUID()
            })) {
                Label { section.displayName } icon: {
                    Image(systemName: section.isMusic ? "music.note" : section.kind == .series ? "tv" : "film")
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

@MainActor @Observable
final class MacViewer {
    let profileID: String
    let sourceProfile: () -> Profile?
    let defaults: UserDefaults
    let namespace: String?
    var step: ProfileSetupCheckpoint?
    private(set) var appearance: ThemeSettingsModel
    private(set) var navigation: NavigationStyleSettingsModel
    private let videoWindowLockKey: String
    var locksVideoWindow: Bool {
        didSet { defaults.set(locksVideoWindow, forKey: videoWindowLockKey) }
    }
    private(set) var appLanguage: AppLanguageSettingsModel
    private(set) var transparency: TransparencyPreferenceModel
    let nightShift: NightShiftSettingsModel
    let diagnostics: DiagnosticsSettingsModel
    let playback: PlaybackSettingsModel
    let downloadSettings: MacDownloadSettings
    var trackers: MacTrackerRuntime?
    var discovery: MacDiscovery?
    private(set) var audioPolicy: AudioPolicyModel
    private(set) var subtitleBehavior: SubtitleBehaviorModel
    private(set) var subtitlePolicy: SubtitlePolicyModel
    let trackStore: SeriesTrackPreferenceStore
    let versionPreferences: VersionPreferenceStore
    let subtitles: SubtitleStyleModel
    private(set) var home: HomeLibraryVisibilityModel
    private(set) var watchlistBrowse: WatchlistBrowseModel
    private(set) var cards: CardStyleSettingsModel
    let density: UIDensitySettingsModel
    private(set) var watchStatus: WatchStatusIndicatorSettingsModel
    private(set) var contentRatings: ContentRatingSettingsModel
    let hero: HeroSettingsModel
    private(set) var heroBackground: HeroBackgroundSettingsModel
    private(set) var themeMusic: ThemeMusicSettingsModel
    private(set) var musicPlayer: MusicPlayerSettingsModel
    private(set) var spoilers: SpoilerSettingsModel
    private(set) var detailPage: DetailPageSettingsModel
    let related: MacRelatedPreference
    let liveTVSuppression: LiveTVServerEnrollmentSuppressionStore
    let liveTVSources: LiveTVApprovalAwareSourcesStore
    let liveTVPreferences: LiveTVPreferencesStore

    init(profileID: String, defaults: UserDefaults = .standard, liveTVStorage: (any SecureStoring)? = nil,
         ownsRoot: Bool? = nil, sourceProfile: @escaping () -> Profile? = { nil }) {
        self.profileID = profileID
        self.sourceProfile = sourceProfile
        self.defaults = defaults
        let namespace = (ownsRoot ?? (profileID == ProfileStore.defaultProfileID)) ? nil : profileID
        self.namespace = namespace
        let lockKey = SettingsKey.scoped("com.plozz.mac.locksVideoWindow", namespace: namespace)
        videoWindowLockKey = lockKey
        locksVideoWindow = defaults.object(forKey: lockKey) as? Bool ?? true
        appearance = ThemeSettingsModel(store: ThemeSettingsStore(defaults: defaults, namespace: namespace))
        navigation = NavigationStyleSettingsModel(
            store: NavigationStyleSettingsStore(defaults: defaults, namespace: namespace),
            layoutStore: NavigationLibraryLayoutStore(defaults: defaults, namespace: namespace)
        )
        appLanguage = AppLanguageSettingsModel(store: AppLanguageSettingsStore(defaults: defaults, namespace: namespace))
        transparency = TransparencyPreferenceModel(store: TransparencyPreferenceStore(defaults: defaults, namespace: namespace))
        nightShift = NightShiftSettingsModel(store: NightShiftSettingsStore(defaults: defaults, namespace: namespace))
        diagnostics = DiagnosticsSettingsModel(store: DiagnosticsSettingsStore(defaults: defaults, namespace: namespace))
        playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults, namespace: namespace))
        downloadSettings = MacDownloadSettings(defaults: defaults, profileID: profileID)
        audioPolicy = AudioPolicyModel(store: AudioPolicyStore(defaults: defaults, namespace: namespace))
        subtitleBehavior = SubtitleBehaviorModel(store: SubtitleBehaviorStore(defaults: defaults, namespace: namespace))
        subtitlePolicy = SubtitlePolicyModel(store: SubtitlePolicyStore(defaults: defaults, namespace: namespace))
        trackStore = SeriesTrackPreferenceStore(defaults: defaults, namespace: namespace)
        versionPreferences = VersionPreferenceStore(defaults: defaults, namespace: namespace)
        subtitles = SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults, namespace: namespace))
        home = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults, namespace: namespace))
        watchlistBrowse = WatchlistBrowseModel(store: WatchlistBrowsePreferencesStore(namespace: namespace, defaults: defaults))
        cards = CardStyleSettingsModel(
            store: CardStyleSettingsStore(defaults: defaults, namespace: namespace),
            focusStore: CardFocusStyleSettingsStore(defaults: defaults, namespace: namespace),
            captionStore: CardCaptionSettingsStore(defaults: defaults, namespace: namespace),
            artworkStore: ArtworkSettingsStore(defaults: defaults, namespace: namespace)
        )
        density = UIDensitySettingsModel(store: UIDensitySettingsStore(defaults: defaults, namespace: namespace))
        watchStatus = WatchStatusIndicatorSettingsModel(
            store: WatchStatusIndicatorSettingsStore(defaults: defaults, namespace: namespace)
        )
        contentRatings = ContentRatingSettingsModel(store: ContentRatingSettingsStore(defaults: defaults, namespace: namespace))
        hero = HeroSettingsModel(store: HeroSettingsStore(defaults: defaults, namespace: namespace))
        heroBackground = HeroBackgroundSettingsModel(store: HeroBackgroundSettingsStore(defaults: defaults, namespace: namespace))
        themeMusic = ThemeMusicSettingsModel(store: ThemeMusicSettingsStore(defaults: defaults, namespace: namespace))
        musicPlayer = MusicPlayerSettingsModel(store: MusicPlayerSettingsStore(defaults: defaults, namespace: namespace))
        spoilers = SpoilerSettingsModel(store: SpoilerSettingsStore(defaults: defaults, namespace: namespace))
        detailPage = DetailPageSettingsModel(store: DetailPageSettingsStore(defaults: defaults, namespace: namespace))
        related = MacRelatedPreference(defaults: defaults, namespace: namespace)
        liveTVSuppression = LiveTVServerEnrollmentSuppressionStore(defaults: defaults, profileID: profileID)
        liveTVPreferences = LiveTVPreferencesStore(defaults: defaults, namespace: namespace)
        liveTVSources = LiveTVApprovalAwareSourcesStore(
            underlying: liveTVStorage.map { LiveTVSourcesStore(secureStore: $0, namespace: namespace) }
                ?? LiveTVSourceStorage.store(namespace: namespace),
            approvals: LiveTVSourceApprovalStore(defaults: defaults, profileID: profileID, namespace: namespace)
        )
        hero.setRatingSources { [weak self] in self?.detailPage }
    }

    func refreshSyncedSettings() {
        let fresh = MacViewer(profileID: profileID, defaults: defaults, ownsRoot: namespace == nil)
        let allowed = hero.allowsDiscovery
        fresh.navigation.setDiscoveryPolicy { allowed }
        appearance = fresh.appearance
        navigation = fresh.navigation
        appLanguage = fresh.appLanguage
        transparency = fresh.transparency
        audioPolicy = fresh.audioPolicy
        subtitleBehavior = fresh.subtitleBehavior
        subtitlePolicy = fresh.subtitlePolicy
        home = fresh.home
        watchlistBrowse = fresh.watchlistBrowse
        cards = fresh.cards
        watchStatus = fresh.watchStatus
        contentRatings = fresh.contentRatings
        hero.reloadStoredValues()
        heroBackground = fresh.heroBackground
        themeMusic = fresh.themeMusic
        musicPlayer = fresh.musicPlayer
        spoilers = fresh.spoilers
        detailPage = fresh.detailPage
        playback.reloadStoredValues()
        subtitles.reloadStoredValues()
    }

    func trackMemory(accountID: String?) -> SeriesTrackMemory {
        SeriesTrackMemory(store: trackStore, accountFallbackID: accountID,
                          rememberAudio: playback.settings.rememberAudioTrackPerSeries,
                          rememberSubtitle: playback.settings.rememberSubtitleTrackPerSeries)
    }

    func subtitleSelection(for item: MediaItem, remembered: RememberedSubtitleSelection?) -> SubtitleStartupSelection? {
        guard !item.isExtra, !item.isTrailer else { return nil }
        let behavior = subtitleBehavior.settings
        let policy = subtitlePolicy.resolvedPolicy(behavior: behavior)
        return SubtitleStartupSelection(remembered: remembered,
                                        rule: policy.effectiveRule(for: ContentClassifier.subtitleCategory(for: item)),
                                        behavior: behavior)
    }

    func hiddenLiveTVAccounts() throws -> Set<String> {
        let disabled = try liveTVSources.load().servers.filter { !$0.isEnabled }.map(\.accountID)
        return try liveTVSuppression.suppressedAccountIDs().union(disabled)
    }
}

struct MacFirstRun: View {
    let viewer: MacViewer
    let profile: Profile
    @Environment(MacSession.self) private var session
    @State private var paused = false
    @State private var creatingPIN = false
    @State private var connectingSeer = false
    @State private var showingOptions = false

    private func move(_ step: ProfileSetupCheckpoint?) {
        do { try session.moveSetup(viewer, to: step) }
        catch { session.failure = (error as? AppError)?.userMessage ?? "Setup didn’t finish" }
    }

    var body: some View {
        if viewer.step == .source, showingOptions, session.canManageSync {
            MacSetupOptions(session: session) { showingOptions = false }
        } else {
            setupPage
        }
    }

    private var setupPage: some View {
        MacSetupPage(choosingProfile: paused) { compact in
            Group {
                switch viewer.step {
                case .details:
                    MacProfileEditor(profile: profile, onboarding: true) { move(.source) }
                        .id(profile.id)
                case .source:
                    MacWelcomeHeader(compact: compact)
                    MacPendingServers(session: session)
                    if let library = session.library {
                        Label { Text(verbatim: library.sourceName) } icon: { Image(systemName: "checkmark.circle") }
                            .font(.headline)
                    }
                    MacSetupSourceList(
                        compact: compact, includesOptions: session.library == nil && session.canManageSync && session.cloud.setup != nil
                    ) { choice in
                        switch choice {
                        case .provider(let provider):
                            session.initialProvider = provider
                            session.choosingServer = true
                        case .options:
                            showingOptions = true
                        }
                    }
                    .padding(.vertical, compact ? 2 : 10)
                    HStack(spacing: 16) {
                        if profile.id != ProfileStore.defaultProfileID {
                            Button("Back") { move(.details) }.keyboardShortcut("[")
                        }
                        if session.library != nil {
                            Button("Continue") { move(.libraries) }.macProviderPrimary()
                        } else {
                            Button("Not Now") { move(.theme) }.buttonStyle(.borderless)
                        }
                    }
                    .macPageControl()
                case .libraries:
                    Text("Choose libraries").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if let library = session.library {
                        if ([library] + library.additional).contains(where: { !$0.libraries.isEmpty }) {
                            VStack(alignment: .leading) { MacLibraryChoices(library: library) }
                                .toggleStyle(MacSettingsSwitchStyle()).padding(20).frame(maxWidth: 420)
                                .background(.regularMaterial, in: .rect(cornerRadius: 20))
                        }
                        if let failure = library.failure {
                            Text(failure)
                            Button("Retry") { library.revision = UUID() }
                        } else if !library.loaded { ProgressView() }
                        if let discovery = viewer.discovery, discovery.authorized {
                            if discovery.seer.isConfigured {
                                Label("Seerr connected", systemImage: "checkmark.circle")
                            } else if let failure = discovery.seer.storageFailure {
                                Text(failure)
                                Button("Try again", action: discovery.retryStorage)
                            } else {
                                Button("Connect Seerr") { connectingSeer = true }
                                    .sheet(isPresented: $connectingSeer) {
                                        MacSeerSignIn(discovery: discovery, replacing: nil)
                                    }
                            }
                        }
                    }
                    HStack {
                        Button("Back") { move(.source) }.keyboardShortcut("[")
                        Button("Continue") { move(.theme) }.macProviderPrimary()
                    }
                    .macPageControl()
                case .theme:
                    Text("Theme for this profile").font(.largeTitle.bold())
                        .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    MacThemeControls(model: viewer.appearance, compact: compact)
                    HStack {
                        Button("Back") { move(session.library == nil ? .source : .libraries) }.keyboardShortcut("[")
                        Button("Continue") { move(.lockOffer) }.macProviderPrimary()
                    }
                    .macPageControl()
                case .lockOffer:
                    VStack(spacing: 12) {
                        MacProfileAvatar(profile: profile, size: 88, photo: session.portraits[profile])
                        Label { Text(ProfileLockCopy.title) } icon: { Image(systemName: profile.isLocked ? "lock.fill" : "lock") }
                            .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text(verbatim: profile.name).font(.headline)
                        if !profile.isLocked {
                            Text(ProfileLockCopy.explanation)
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    HStack(spacing: 12) {
                        Button("Back") { move(.theme) }.keyboardShortcut("[")
                        if profile.lock == nil {
                            Button("Not Now") { move(nil) }
                            Button { creatingPIN = true } label: { Text(ProfileLockCopy.create) }.macProviderPrimary()
                        } else {
                            Button("Continue") { move(nil) }.macProviderPrimary()
                        }
                    }
                    .macPageControl()
                default: EmptyView()
                }
                if profile.lock != nil || profile.id != ProfileStore.defaultProfileID || session.selectableProfiles.count > 1 {
                    Button("Close") {
                        if profile.lock != nil { session.lockCurrentProfile() }
                        else { paused = true }
                    }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                }
            }
        }
        .id(viewer.step)
        .sheet(isPresented: $creatingPIN) { MacProfilePIN(request: nil) }
        .onChange(of: ObjectIdentifier(viewer)) { paused = false }
    }
}

struct MacProfileEditor: View {
    let profile: Profile
    let onboarding: Bool
    let done: () -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @FocusState private var nameFocused: Bool
    @State private var name: String
    @State private var choice: MacAvatarChoice?
    @State private var tab: Tab
    @State private var error = false

    private enum Tab { case symbols, emoji, photos }

    init(profile: Profile, onboarding: Bool = false, done: @escaping () -> Void) {
        self.profile = profile
        self.onboarding = onboarding
        self.done = done
        _name = State(initialValue: profile.name)
        _tab = State(initialValue: profile.avatarPhotoSource != nil ? .photos : profile.avatarEmoji == nil ? .symbols : .emoji)
    }

    private var preview: Profile {
        var copy = profile
        choice?.apply(to: &copy)
        return copy
    }

    var body: some View {
        let avatar = preview
        let accounts = session.accounts.filter { MacAvatarPhoto.eligible($0) && session.library?.source($0.id) != nil }
        VStack(spacing: 14) {
            Text(onboarding ? "Your Profile" : "Edit Profile").font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 12) {
                HStack(spacing: 20) {
                    VStack {
                        MacProfileAvatar(profile: avatar, size: 100, photo: session.portraits[avatar])
                        Text("Name").font(.subheadline.weight(.semibold)).foregroundStyle(palette.secondaryText)
                            .accessibilityHidden(true)
                        TextField("Name", text: $name).labelsHidden().textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.center)
                            .focused($nameFocused)
                            .accessibilityIdentifier("profile-name")
                    }.frame(width: 166)
                    Divider()
                    VStack(spacing: 8) {
                        Picker("Picture", selection: Binding(get: {
                            tab == .photos && accounts.isEmpty ? .symbols : tab
                        }, set: { tab = $0 })) {
                            Text(ProfileAvatarCopy.symbols).tag(Tab.symbols)
                            Text(ProfileAvatarCopy.emoji).tag(Tab.emoji)
                            if !accounts.isEmpty { Text(ProfileAvatarCopy.photos).tag(Tab.photos) }
                        }.pickerStyle(.segmented).labelsHidden()
                        if tab == .photos && !accounts.isEmpty {
                            MacAvatarPhotos(profile: profile, accounts: accounts, selection: $choice)
                                .id(accounts.map(\.id))
                        } else {
                            MacAvatarGrid(profile: avatar, emoji: tab == .emoji, selection: $choice)
                                .id(tab)
                        }
                    }
                }.frame(height: 180)
                Divider()
                MacAvatarBackground(profile: avatar, accounts: accounts, selection: $choice)
            }
            .padding(16)
            .background(.regularMaterial, in: CardGeometry.card)
            if error { MacSetupIssue(message: Text("Couldn’t save this profile.")) }
            HStack {
                if !onboarding { Button("Cancel", role: .cancel, action: done).keyboardShortcut(.cancelAction) }
                Button(onboarding ? "Continue" : "Save") {
                    do {
                        try session.saveProfile(profile, name: name, avatar: choice)
                        done()
                    } catch { self.error = true }
                }
                .macProviderPrimary()
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("profile-save")
            }.macPageControl()
        }
        .defaultFocus($nameFocused, true)
        .tint(palette.accent)
        .controlSize(.regular)
        .frame(maxWidth: 600)
    }
}
#endif
