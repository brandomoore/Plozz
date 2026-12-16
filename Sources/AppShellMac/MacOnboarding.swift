#if os(macOS)
import CoreModels
import CoreSecureStore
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
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: proxy.size.height < 600 ? 16 : 28, content: content)
                    .frame(maxWidth: 600)
                    .padding(.horizontal, 32)
                    .padding(.vertical, proxy.size.height < 600 ? 18 : 32)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .background { MacPageBackground() }
        .controlSize(.large)
    }
}

private struct MacWelcomeHeader: View {
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard

    var body: some View {
        VStack(spacing: 4) {
            MacLogo(brand: brand).frame(width: 184, height: 88)
            Text("Free forever and open source.").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct MacWelcome: View {
    @Environment(MacSession.self) private var session
    @State private var editingPIN = false
    @State private var removingPIN = false

    var body: some View {
        MacSetupPage {
            MacWelcomeHeader()
            if session.store == nil {
                Button("Retry", action: session.restore)
            } else if session.viewer == nil {
                Text("Choose a Profile").font(.title2)
                ForEach(session.selectableProfiles) { profile in
                    Button { session.select(profile: profile.id) } label: {
                        HStack {
                            MacProfileAvatar(profile: profile, size: 28)
                            Text(verbatim: profile.name)
                            if profile.isLocked { Image(systemName: "lock") }
                        }
                    }
                }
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
        HStack(spacing: 10) {
            ForEach(PlozzLogoChoice.allCases) { choice in
                MacAppearanceOption(title: choice.title, selected: brand == choice, action: { brand = choice }) {
                    MacLogo(brand: choice).padding(6)
                }
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Plozz logo")
    }
}

private struct MacAppearanceOption<Preview: View>: View {
    let title: LocalizedStringResource
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let preview: Preview

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                preview.frame(maxWidth: .infinity).frame(height: 62).clipShape(.rect(cornerRadius: 8))
                HStack(spacing: 4) {
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    Text(title).font(.headline)
                }
            }
            .padding(7)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 14))
            .overlay { if selected { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary, lineWidth: 2) } }
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MacProviderChoices: View {
    let select: (ProviderKind) -> Void
    @State private var hovered: ProviderKind?

    static var providers: [ProviderKind] {
        var kinds: [ProviderKind] = [.jellyfin, .plex, .emby, .silo, .iptv, .mediaShare]
        #if DEBUG
        kinds.append(.subsonic)
        #endif
        return kinds
    }

    var body: some View {
        let providers = Self.providers
        let paired = providers.count - providers.count % 2
        VStack(spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 248), spacing: 12)], spacing: 10) {
                ForEach(providers.prefix(paired), id: \.self) { kind in choice(kind) }
            }
            if let last = providers.dropFirst(paired).first {
                choice(last).frame(maxWidth: 294)
            }
        }
    }

    private func choice(_ kind: ProviderKind) -> some View {
        Button { select(kind) } label: {
            HStack(spacing: 12) {
                MacProviderMark(kind: kind).accessibilityHidden(true)
                if kind == .mediaShare {
                    Text("Add Share").font(.headline)
                } else {
                    Text(verbatim: kind.displayName).font(.headline)
                }
                Spacer()
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.vertical, 8).padding(.horizontal, 14)
            .background(.primary.opacity(hovered == kind ? 0.12 : 0.055), in: .rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = kind } else if hovered == kind { hovered = nil }
        }
        .accessibilityIdentifier("add-server-provider-\(kind.rawValue)")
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
        HStack(spacing: 10) {
            ForEach(AppTheme.pickerOrder) { theme in
                MacAppearanceOption(title: theme.displayName, selected: model.theme == theme,
                                    action: { model.theme = theme }) {
                    ThemeSwatch(theme: theme, cornerRadius: 8)
                }
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Appearance")
        Toggle("Gradient backgrounds", isOn: $model.gradientEnabled)
    }

}

struct MacLibraryChoices: View {
    let library: MacLibrary
    var onboarding = false

    var body: some View {
        ForEach([library] + library.additional, id: \.account.id) { owner in
            if !library.additional.isEmpty && !owner.accountLibraries.isEmpty {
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
        MacSetupPage {
            if paused {
                MacWelcomeHeader()
                ForEach(session.selectableProfiles, id: \.id) { viewer in
                    Button { session.select(profile: viewer.id) } label: {
                        HStack {
                            MacProfileAvatar(profile: viewer, size: 28)
                            Text(verbatim: viewer.name)
                        }
                    }
                }
                Button("Open File", systemImage: "folder") { session.importing = true }
            } else {
                switch viewer.step {
                case .details:
                    MacProfileEditor(profile: profile, onboarding: true) { move(.source) }
                case .source:
                    MacWelcomeHeader()
                    if let library = session.library {
                        Text(verbatim: library.account.server.name).font(.headline)
                    }
                    MacProviderChoices { provider in
                        session.initialProvider = provider
                        session.choosingServer = true
                    }
                    HStack(spacing: 16) {
                        if profile.id != ProfileStore.defaultProfileID {
                            Button("Back") { move(.details) }
                        }
                        if session.library != nil {
                            Button("Continue") { move(.libraries) }.macProviderPrimary()
                        } else {
                            Button("Open File…", systemImage: "folder") { session.importing = true }
                            Button("Not Now") { move(.theme) }
                        }
                    }
                case .libraries:
                    Text("Choose Libraries").font(.largeTitle.bold())
                    if let library = session.library {
                        if ([library] + library.additional).contains(where: { !$0.libraries.isEmpty }) {
                            VStack(alignment: .leading, spacing: 16) { MacLibraryChoices(library: library, onboarding: true) }
                                .toggleStyle(.switch).padding(20).frame(maxWidth: 420)
                                .background(.regularMaterial, in: .rect(cornerRadius: 20))
                        }
                        if let failure = library.failure {
                            Text(failure)
                            Button("Retry") { library.revision = UUID() }
                        } else if !library.loaded { ProgressView() }
                    }
                    HStack {
                        Button("Back") { move(.source) }
                        Button("Continue") { move(.theme) }.macProviderPrimary()
                    }
                case .theme:
                    Text("Choose Appearance").font(.largeTitle.bold())
                    MacThemeControls(model: viewer.appearance)
                    HStack {
                        Button("Back") { move(session.library == nil ? .source : .libraries) }
                        Button("Continue") { move(.lockOffer) }.macProviderPrimary()
                    }
                case .lockOffer:
                    VStack(spacing: 12) {
                        Image(systemName: profile.lock == nil ? "lock" : "lock.fill").font(.largeTitle)
                        Text("Profile PIN").font(.largeTitle.bold())
                        if profile.lock == nil { Text("Require a PIN to open this profile on this Mac.") }
                    }
                    HStack(spacing: 12) {
                        Button("Back") { move(.theme) }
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
            VStack(spacing: 12) {
                HStack(spacing: 20) {
                    VStack(spacing: 16) {
                        MacProfileAvatar(profile: avatar, size: 100)
                        TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.center).controlSize(.large)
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
                        } else {
                            MacAvatarGrid(profile: avatar, emoji: tab == .emoji, selection: $choice)
                                .id(tab)
                        }
                    }
                }.frame(height: 180)
                Divider()
                if avatar.avatarPhotoSource == nil && avatar.avatarImageURL == nil {
                    MacAvatarColors(profile: avatar, selection: $choice)
                } else if let source = avatar.avatarPhotoSource,
                          let account = accounts.first(where: { $0.id == source.accountID }) {
                    Label("\(account.userName) · \(account.server.name)", systemImage: "photo")
                        .lineLimit(1).foregroundStyle(.secondary).frame(height: 48)
                } else {
                    Text("Account photo unavailable.").foregroundStyle(.secondary).frame(height: 48)
                }
            }
            .padding(16)
            .background(.regularMaterial, in: .rect(cornerRadius: 16))
            HStack {
                if error { Text("Couldn’t save this profile.") }
                if !onboarding { Button("Cancel", action: done).buttonStyle(.borderless).keyboardShortcut(.cancelAction) }
                Button(onboarding ? "Continue" : "Save") {
                    do {
                        try session.saveProfile(profile, name: name, avatar: choice)
                        done()
                    } catch { self.error = true }
                }
                .macProviderPrimary()
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.controlSize(.large)
        }
        .controlSize(.regular)
        .frame(maxWidth: 600)
    }
}
#endif
