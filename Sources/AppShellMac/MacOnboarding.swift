#if os(macOS)
import CoreModels
import CoreSecureStore
import FeatureShareOnboarding
import SharedRendering
import SwiftUI

extension View {
    func macAppearance(_ model: ThemeSettingsModel?) -> some View {
        modifier(MacAppearance(model: model))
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
            .environment(\.colorScheme, palette.isLight ? .light : .dark)
            .preferredColorScheme(theme.preferredColorScheme)
    }
}

struct MacPageBackground: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradient
    var settings = false

    var body: some View {
        Group {
            if gradient {
                ThemeMesh.mesh(colors: ThemeMesh.meshColors(tint: nil, palette: palette))
            } else {
                settings ? palette.settingsBackground : palette.backgroundBase
            }
        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct MacSetupPage<Content: View>: View {
    @ViewBuilder let content: (_ compact: Bool) -> Content
    @Environment(\.themePalette) private var palette

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 600
            ScrollView {
                VStack(spacing: compact ? 16 : 28) { content(compact) }
                    .frame(maxWidth: 600)
                    .padding(.horizontal, 32)
                    .padding(.vertical, compact ? 18 : 32)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { MacPageBackground() }
        .controlSize(.large)
        .tint(palette.accent)
    }
}

private struct MacWelcomeHeader: View {
    let compact: Bool
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack {
            MacLogo(brand: brand)
                .frame(width: compact ? 156 : 212, height: compact ? 72 : 100)
                .accessibilityAddTraits(.isHeader)
            Text("Free forever and open source.").font(.body).foregroundStyle(palette.secondaryText)
        }
    }
}

private struct MacSetupProfiles: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        let profiles = session.selectableProfiles
        Text("Choose a Profile").font(.title.bold()).accessibilityAddTraits(.isHeader)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132))]) {
            ForEach(profiles) { profile in
                Button { session.select(profile: profile.id) } label: {
                    VStack {
                        MacProfileAvatar(profile: profile, size: 72)
                        HStack {
                            Text(verbatim: profile.name).lineLimit(1)
                            if profile.isLocked {
                                Image(systemName: "lock.fill").accessibilityHidden(true)
                            }
                        }.font(.headline)
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 16))
                .help(Text(verbatim: profile.name))
                .accessibilityValue(profile.isLocked ? Text("Locked") : Text(""))
            }
        }
        .frame(maxWidth: CGFloat(profiles.count) * 148)
    }
}

struct MacWelcome: View {
    @Environment(MacSession.self) private var session
    @State private var editingPIN = false
    @State private var removingPIN = false

    var body: some View {
        MacSetupPage { compact in
            MacWelcomeHeader(compact: compact)
            if session.store == nil {
                Button("Retry", action: session.restore)
            } else if session.viewer == nil {
                MacSetupProfiles()
            } else {
                if session.selectableProfiles.count > 1 { MacProfilePicker().frame(maxWidth: 300) }
                if let profile = session.roster.first(where: { $0.id == session.profileID }), profile.lock != nil {
                    Menu(profile.name, systemImage: "lock.open") {
                        Button("Lock Profile", action: session.lockCurrentProfile)
                        Button("Change Profile PIN…") { editingPIN = true }
                        Button("Remove Profile PIN…") { removingPIN = true }
                    }
                }
                MacProviderChoices { provider in
                    session.initialProvider = provider
                    session.choosingServer = true
                }
                Button("Open File", systemImage: "folder") { session.importing = true }
                    .buttonBorderShape(.capsule)
            }
        }
        .disabled(session.player != nil)
        .accessibilityHidden(session.player != nil)
        .sheet(isPresented: $editingPIN) { MacProfilePIN(request: nil, editing: true) }
        .sheet(isPresented: $removingPIN) { MacProfilePIN(request: nil, editing: true, removing: true) }
    }
}

struct MacLogo: View {
    let brand: PlozzLogoChoice

    var body: some View {
        OnboardingBrandMark(brand: brand, modernAssets: .main)
    }
}

struct MacLogoPicker: View {
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard

    var body: some View {
        MacAppearancePicker(options: PlozzLogoChoice.allCases, selection: $brand, title: \.title) { choice in
            MacLogo(brand: choice).padding(4)
        }
        .accessibilityLabel("Plozz logo")
    }
}

private struct MacAppearancePicker<Option: Identifiable, Preview: View>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: KeyPath<Option, LocalizedStringResource>
    @ViewBuilder let preview: (Option) -> Preview
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focused: Option.ID?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(options) { option in
                MacAppearanceOption(title: option[keyPath: title], selected: selection.id == option.id,
                                    action: { selection = option }) {
                    preview(option)
                }
                .focused($focused, equals: option.id)
            }
        }
        .accessibilityElement(children: .contain)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
                  let focused, let index = options.firstIndex(where: { $0.id == focused }) else { return .ignored }
            let forward = (press.key == .rightArrow) == (layoutDirection == .leftToRight)
            let next = index + (forward ? 1 : -1)
            guard options.indices.contains(next) else { return .ignored }
            selection = options[next]
            self.focused = selection.id
            return .handled
        }
    }
}

private struct MacAppearanceOption<Preview: View>: View {
    let title: LocalizedStringResource
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let preview: Preview
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                preview.frame(maxWidth: .infinity).frame(height: controlSize == .large ? 62 : 48)
                    .clipShape(.rect(cornerRadius: 8)).accessibilityHidden(true)
                HStack(spacing: 5) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? .primary : .secondary)
                        .accessibilityHidden(true)
                    Text(title).font(.body.weight(.medium)).multilineTextAlignment(.center)
                }
            }
            .padding(6)
            .background(.primary.opacity(hovered ? 0.10 : 0.05), in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.primary.opacity(selected ? 0.85 : hovered ? 0.35 : 0), lineWidth: 1.5)
            }
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MacProviderChoices: View {
    let select: (ProviderKind) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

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
            choices.buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 16))
        }
    }
}

private struct MacSourceGroup: View {
    let title: LocalizedStringResource
    let providers: [ProviderKind]
    let select: (ProviderKind) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .headline) private var minimumTileWidth: CGFloat = 184

    var body: some View {
        // Keep pairs aligned, but allow the three Debug sources to share a row.
        let minimum = providers.count == 3 ? minimumTileWidth : max(220, minimumTileWidth)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.secondaryText)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12)], spacing: 12) {
                ForEach(providers, id: \.self) { kind in
                    Button { select(kind) } label: {
                        if #available(macOS 26, *), !reduceTransparency {
                            MacSourceTileLabel(kind: kind)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
                        } else {
                            MacSourceTileLabel(kind: kind)
                        }
                    }
                    .accessibilityIdentifier("add-server-provider-\(kind.rawValue)")
                }
            }
        }
    }
}

private struct MacSourceTileLabel: View {
    let kind: ProviderKind
    @Environment(\.themePalette) private var palette

    private static let shareProtocols = MediaShareTransportCatalog.preferenceOrder
        .filter { MediaShareTransportCatalog.descriptor(for: $0)?.isImplemented == true }
        .map(\.badgeLabel)
        .joined(separator: ", ")

    var body: some View {
        let subtitle: String? = switch kind {
        case .mediaShare: Self.shareProtocols
        case .iptv: "M3U · Xtream"
        case .subsonic: "Subsonic"
        default: nil
        }
        HStack(spacing: 8) {
            MacProviderMark(kind: kind).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                switch kind {
                case .mediaShare: Text("Add Share")
                case .subsonic: Text(verbatim: "Navidrome")
                default: Text(verbatim: kind.displayName)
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
        .frame(minHeight: 48)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct MacProviderMark: View {
    let kind: ProviderKind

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
        return Circle().fill(tint.opacity(0.18)).frame(width: 40, height: 40)
            .overlay {
                if kind == .iptv || kind == .mediaShare {
                    Image(systemName: name).font(.title3)
                } else {
                    Image(name).renderingMode(kind == .silo ? .original : .template)
                        .resizable().scaledToFit().padding(kind == .plex ? 7 : 9)
                }
            }.foregroundStyle(tint)
    }
}

struct MacThemeControls: View {
    @Bindable var model: ThemeSettingsModel

    var body: some View {
        MacAppearancePicker(options: AppTheme.pickerOrder, selection: $model.theme, title: \.displayName) { theme in
            ThemeSwatch(theme: theme, cornerRadius: 8)
        }
        .environment(\.gradientBackgroundsEnabled, model.gradientEnabled)
        .accessibilityLabel("Theme")
        .macSetting("theme")
        Toggle("Gradient backgrounds", isOn: $model.gradientEnabled)
            .toggleStyle(MacSettingsSwitchStyle())
            .macSetting("gradient-backgrounds")
    }
}

struct MacLibraryChoices: View {
    let library: MacLibrary
    var onboarding = false

    var body: some View {
        ForEach([library] + library.additional, id: \.account.id) { owner in
            if onboarding && !owner.accountLibraries.isEmpty {
                HStack {
                    Label { Text(verbatim: owner.account.server.name) } icon: { Image(systemName: "server.rack") }
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(verbatim: owner.account.server.provider.displayName)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Divider()
            } else if !library.additional.isEmpty && !owner.accountLibraries.isEmpty {
                Text(owner.account.server.name).font(.headline)
            }
            ForEach(owner.accountLibraries) { entry in
                let section = entry.library
                Toggle(isOn: Binding(get: { library.home.isEnabled(entry.key) }, set: {
                    library.home.setEnabled($0, for: entry.key)
                    library.recent = []
                    library.revision = UUID()
                })) {
                    if onboarding {
                        Label { section.displayName } icon: {
                            Image(systemName: section.isMusic ? "music.note" : section.kind == .series ? "tv" : "film")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        section.displayName
                    }
                }
            }
        }
    }
}

@MainActor @Observable
final class MacViewer {
    let profileID: String
    var step: ProfileSetupCheckpoint?
    let appearance: ThemeSettingsModel
    let playback: PlaybackSettingsModel
    let versionPreferences: VersionPreferenceStore
    let subtitles: SubtitleStyleModel
    let home: HomeLibraryVisibilityModel
    let cards: CardStyleSettingsModel
    let watchStatus: WatchStatusIndicatorSettingsModel
    let hero: HeroSettingsModel
    let spoilers: SpoilerSettingsModel
    let detailPage: DetailPageSettingsModel
    let liveTVSuppression: LiveTVServerEnrollmentSuppressionStore
    let liveTVSources: LiveTVApprovalAwareSourcesStore
    let liveTVPreferences: LiveTVPreferencesStore

    init(profileID: String, defaults: UserDefaults = .standard, liveTVStorage: (any SecureStoring)? = nil) {
        self.profileID = profileID
        let namespace = profileID == ProfileStore.defaultProfileID ? nil : profileID
        appearance = ThemeSettingsModel(store: ThemeSettingsStore(defaults: defaults, namespace: namespace))
        playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults, namespace: namespace))
        versionPreferences = VersionPreferenceStore(defaults: defaults, namespace: namespace)
        subtitles = SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults, namespace: namespace))
        home = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults, namespace: namespace))
        cards = CardStyleSettingsModel(
            store: CardStyleSettingsStore(defaults: defaults, namespace: namespace),
            focusStore: CardFocusStyleSettingsStore(defaults: defaults, namespace: namespace),
            captionStore: CardCaptionSettingsStore(defaults: defaults, namespace: namespace),
            artworkStore: ArtworkSettingsStore(defaults: defaults, namespace: namespace)
        )
        watchStatus = WatchStatusIndicatorSettingsModel(
            store: WatchStatusIndicatorSettingsStore(defaults: defaults, namespace: namespace)
        )
        hero = HeroSettingsModel(store: HeroSettingsStore(defaults: defaults, namespace: namespace))
        spoilers = SpoilerSettingsModel(store: SpoilerSettingsStore(defaults: defaults, namespace: namespace))
        detailPage = DetailPageSettingsModel(store: DetailPageSettingsStore(defaults: defaults, namespace: namespace))
        liveTVSuppression = LiveTVServerEnrollmentSuppressionStore(defaults: defaults, profileID: profileID)
        liveTVPreferences = LiveTVPreferencesStore(defaults: defaults, namespace: namespace)
        liveTVSources = LiveTVApprovalAwareSourcesStore(
            underlying: liveTVStorage.map { LiveTVSourcesStore(secureStore: $0, namespace: namespace) }
                ?? LiveTVSourceStorage.store(namespace: namespace),
            approvals: LiveTVSourceApprovalStore(defaults: defaults, profileID: profileID)
        )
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

    private func move(_ step: ProfileSetupCheckpoint?) {
        do { try session.moveSetup(viewer, to: step) }
        catch { session.failure = (error as? AppError)?.userMessage ?? "Setup didn’t finish" }
    }

    var body: some View {
        MacSetupPage { compact in
            if paused {
                MacWelcomeHeader(compact: compact)
                MacSetupProfiles()
                Button("Open File", systemImage: "folder") { session.importing = true }
            } else {
                switch viewer.step {
                case .details:
                    MacProfileEditor(profile: profile, onboarding: true) { move(.source) }
                        .id(profile.id)
                case .source:
                    MacWelcomeHeader(compact: compact)
                    if let library = session.library {
                        Label { Text(verbatim: library.account.server.name) } icon: { Image(systemName: "checkmark.circle") }
                            .font(.headline)
                    }
                    MacProviderChoices { provider in
                        session.initialProvider = provider
                        session.choosingServer = true
                    }
                    HStack(spacing: 16) {
                        if profile.id != ProfileStore.defaultProfileID {
                            Button("Back") { move(.details) }.keyboardShortcut("[")
                        }
                        if session.library != nil {
                            Button("Continue") { move(.libraries) }.macProviderPrimary()
                        } else {
                            Button("Open File…", systemImage: "folder") { session.importing = true }
                            Button("Not Now") { move(.theme) }
                        }
                    }
                case .libraries:
                    Text("Choose Libraries").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if let library = session.library {
                        if ([library] + library.additional).contains(where: { !$0.libraries.isEmpty }) {
                            VStack(alignment: .leading) { MacLibraryChoices(library: library, onboarding: true) }
                                .toggleStyle(MacSettingsSwitchStyle()).padding(20).frame(maxWidth: 420)
                                .background(.regularMaterial, in: .rect(cornerRadius: 20))
                        }
                        if let failure = library.failure {
                            Text(failure)
                            Button("Retry") { library.revision = UUID() }
                        } else if !library.loaded { ProgressView() }
                    }
                    HStack {
                        Button("Back") { move(.source) }.keyboardShortcut("[")
                        Button("Continue") { move(.theme) }.macProviderPrimary()
                    }
                case .theme:
                    Text("Choose Appearance").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    MacThemeControls(model: viewer.appearance)
                    HStack {
                        Button("Back") { move(session.library == nil ? .source : .libraries) }.keyboardShortcut("[")
                        Button("Continue") { move(.lockOffer) }.macProviderPrimary()
                    }
                case .lockOffer:
                    VStack(spacing: 12) {
                        MacProfileAvatar(profile: profile, size: 88)
                        Label("Profile PIN", systemImage: profile.isLocked ? "lock.fill" : "lock")
                            .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text(verbatim: profile.name).font(.headline)
                        if !profile.isLocked {
                            Text("Require a PIN to open this profile on this Mac.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    HStack(spacing: 12) {
                        Button("Back") { move(.theme) }.keyboardShortcut("[")
                        if profile.lock == nil {
                            Button("Not Now") { move(nil) }
                            Button("Set Profile PIN…") { creatingPIN = true }.macProviderPrimary()
                        } else {
                            Button("Continue") { move(nil) }.macProviderPrimary()
                        }
                    }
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
                        MacProfileAvatar(profile: avatar, size: 100)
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
                            Text("Symbols").tag(Tab.symbols)
                            Text("Emoji").tag(Tab.emoji)
                            if !accounts.isEmpty { Text("Photos").tag(Tab.photos) }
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
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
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
            }.controlSize(.large)
        }
        .defaultFocus($nameFocused, true)
        .tint(palette.accent)
        .controlSize(.regular)
        .frame(maxWidth: 600)
    }
}
#endif
