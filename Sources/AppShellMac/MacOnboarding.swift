#if os(macOS)
import CoreModels
import SwiftUI

extension View {
    func macAppearance(_ model: ThemeSettingsModel?) -> some View {
        let theme = model?.theme ?? AppTheme.default
        return preferredColorScheme(theme == .system ? nil : theme == .light ? .light : .dark)
            .environment(\.macBlackBackground, theme == .pureBlack)
            .environment(\.macGradient, model?.gradientEnabled ?? ThemeSettingsStore.defaultGradientEnabled)
    }
}

extension EnvironmentValues {
    @Entry var macBlackBackground = false
    @Entry var macGradient = true
}

struct MacPageBackground: View {
    @Environment(\.macBlackBackground) private var black
    @Environment(\.macGradient) private var gradient

    var body: some View {
        ZStack {
            if black { Color.black } else { Color(nsColor: .windowBackgroundColor) }
            if gradient {
                LinearGradient(colors: [.indigo.opacity(0.14), .clear, .purple.opacity(0.07)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }.ignoresSafeArea()
    }
}

private struct MacSetupPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 28, content: content)
                    .frame(maxWidth: 600)
                    .padding(32)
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
        VStack(spacing: 14) {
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
                        Label(profile.name, systemImage: profile.isLocked ? "lock" : profile.avatarSymbol)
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let variant = scheme == .light ? "Cobalt" : "Pastel"
        let name = switch brand {
        case .standard: "BrandWordmark\(variant)"
        case .mascot: "BrandTvNeutral\(variant)"
        case .classic: "PlozzWordmark"
        }
        Image(name).renderingMode(.original).resizable()
            .interpolation(brand == .classic ? .none : .high).scaledToFit()
            .accessibilityLabel(Text(verbatim: "Plozz"))
    }
}

struct MacLogoPicker: View {
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard

    var body: some View {
        LabeledContent("Plozz logo") {
            MacLogo(brand: brand).frame(width: 76, height: 46).accessibilityHidden(true)
            Picker("Plozz logo", selection: $brand) {
                ForEach(PlozzLogoChoice.allCases) { Text($0.title).tag($0) }
            }.labelsHidden().fixedSize()
        }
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
        VStack(spacing: 0) {
            ForEach(Self.providers, id: \.self) { kind in
                if kind != Self.providers.first { Divider().padding(.leading, 74) }
                Button { select(kind) } label: {
                    HStack(spacing: 16) {
                        mark(kind).accessibilityHidden(true)
                        if kind == .mediaShare {
                            Text("Add Share").font(.headline)
                        } else {
                            Text(verbatim: kind.displayName).font(.headline)
                        }
                        Spacer()
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10).padding(.horizontal, 18)
                    .contentShape(.rect)
                    .background(.primary.opacity(hovered == kind ? 0.08 : 0))
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = kind } else if hovered == kind { hovered = nil }
                }
                .accessibilityIdentifier("add-server-provider-\(kind.rawValue)")
            }
        }
        .background(.primary.opacity(0.065))
        .clipShape(.rect(cornerRadius: 20))
    }

    private func mark(_ kind: ProviderKind) -> some View {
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
        Picker("Appearance", selection: $model.theme) {
            ForEach(AppTheme.pickerOrder) { option in
                Label(option.displayName, systemImage: option.symbolName).tag(option)
            }
        }.pickerStyle(.segmented)
        Toggle("Gradient backgrounds", isOn: $model.gradientEnabled)
    }
}

struct MacLibraryChoices: View {
    let library: MacLibrary

    var body: some View {
        ForEach([library] + library.additional, id: \.account.id) { owner in
            if !library.additional.isEmpty { Text(owner.account.server.name).font(.headline) }
            ForEach(owner.libraries) { section in
                let key = "\(owner.account.id):\(section.id)"
                Toggle(section.title, isOn: Binding(get: { library.home.isEnabled(key) }, set: {
                    library.home.setEnabled($0, for: key)
                    library.recent = []
                    library.revision = UUID()
                }))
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
    let subtitles: SubtitleStyleModel
    let home: HomeLibraryVisibilityModel

    init(profileID: String, defaults: UserDefaults = .standard) {
        self.profileID = profileID
        let namespace = profileID == ProfileStore.defaultProfileID ? nil : profileID
        appearance = ThemeSettingsModel(store: ThemeSettingsStore(defaults: defaults, namespace: namespace))
        playback = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults, namespace: namespace))
        subtitles = SubtitleStyleModel(store: SubtitleStyleStore(defaults: defaults, namespace: namespace))
        home = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults, namespace: namespace))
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
                        Label(viewer.name, systemImage: viewer.avatarSymbol)
                    }
                }
                Button("Open File", systemImage: "folder") { session.importing = true }
            } else {
                switch viewer.step {
                case .details:
                    MacWelcomeHeader()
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
                    HStack {
                        Button("Back") { move(.details) }
                        if session.library != nil {
                            Button("Continue") { move(.libraries) }.keyboardShortcut(.defaultAction)
                        } else {
                            Button("Not Now") { move(.theme) }
                        }
                    }
                case .libraries:
                    Text("Choose Libraries").font(.largeTitle.bold())
                    if let library = session.library {
                        if ([library] + library.additional).contains(where: { !$0.libraries.isEmpty }) {
                            VStack(alignment: .leading, spacing: 16) { MacLibraryChoices(library: library) }
                                .toggleStyle(.switch).padding(24).background(.regularMaterial, in: .rect(cornerRadius: 20))
                        }
                        if let failure = library.failure {
                            Text(failure)
                            Button("Retry") { library.revision = UUID() }
                        } else if !library.loaded { ProgressView() }
                    }
                    HStack {
                        Button("Back") { move(.source) }
                        Button("Continue") { move(.theme) }.keyboardShortcut(.defaultAction)
                    }
                case .theme:
                    Text("Choose Appearance").font(.largeTitle.bold())
                    MacThemeControls(model: viewer.appearance)
                    HStack {
                        Button("Back") { move(session.library == nil ? .source : .libraries) }
                        Button("Continue") { move(.lockOffer) }.keyboardShortcut(.defaultAction)
                    }
                case .lockOffer:
                    Image(systemName: "lock").font(.largeTitle)
                    Text("Profile PIN").font(.largeTitle.bold())
                    if profile.lock == nil {
                        Text("Require a PIN to open this profile on this Mac.")
                        Button("Set Profile PIN…") { creatingPIN = true }.keyboardShortcut(.defaultAction)
                    }
                    HStack {
                        Button("Back") { move(.theme) }
                        if profile.lock == nil {
                            Button("Not Now") { move(nil) }
                        } else {
                            Button("Continue") { move(nil) }.keyboardShortcut(.defaultAction)
                        }
                    }
                default: EmptyView()
                }
                Button("Close") {
                    if profile.lock != nil { session.lockCurrentProfile() }
                    else { paused = true }
                }.keyboardShortcut(.cancelAction)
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
    @State private var symbol: String
    @State private var error = false

    init(profile: Profile, onboarding: Bool = false, done: @escaping () -> Void) {
        self.profile = profile
        self.onboarding = onboarding
        self.done = done
        _name = State(initialValue: profile.name)
        _symbol = State(initialValue: profile.avatarSymbol)
    }

    var body: some View {
        VStack(spacing: 22) {
            Text("Your Profile").font(.largeTitle.bold())
            Image(systemName: symbol).resizable().scaledToFit().frame(width: 88, height: 88)
            TextField("Name", text: $name).frame(maxWidth: 340)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 10) {
                    ForEach(Profile.defaultAvatarSymbols, id: \.self) { icon in
                        Button { symbol = icon } label: {
                            Image(systemName: icon).font(.title2).frame(width: 44, height: 44)
                                .background(.primary.opacity(symbol == icon ? 0.18 : 0.05), in: .circle)
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: 164)
            if error { Text("Couldn’t save this profile.") }
            HStack {
                if !onboarding { Button("Cancel", action: done).keyboardShortcut(.cancelAction) }
                Button(onboarding ? "Continue" : "Save") {
                    do {
                        try session.saveProfile(profile, name: name, symbol: symbol)
                        done()
                    } catch { self.error = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
#endif
