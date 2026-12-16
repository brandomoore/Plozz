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

struct MacWelcome: View {
    @Environment(MacSession.self) private var session
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard

    var body: some View {
        MacSetupPage {
            VStack(spacing: 14) {
                MacLogo(brand: brand).frame(width: 184, height: 88)
                Text("Free forever and open source.").font(.subheadline).foregroundStyle(.secondary)
            }
            if session.store == nil {
                Button("Retry", action: session.restore)
            } else {
                if session.roster.count > 1 { MacProfilePicker().frame(maxWidth: 300) }
                if session.needsUnlock {
                    Button("Unlock Profile", systemImage: "lock") { session.select(profile: session.profileID) }
                } else {
                    MacProviderChoices { provider in
                        session.initialProvider = provider
                        session.choosingServer = true
                    }
                }
            }
            Button("Open File", systemImage: "folder") { session.importing = true }
                .buttonBorderShape(.capsule)
        }
        .disabled(session.player != nil)
        .accessibilityHidden(session.player != nil)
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
        var kinds: [ProviderKind] = [.jellyfin, .plex, .emby, .silo, .iptv]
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
                        Text(verbatim: kind.displayName).font(.headline)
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

struct MacFirstRun: View {
    let library: MacLibrary
    let profile: Profile
    @Environment(MacSession.self) private var session
    @State private var step = Step.libraries
    private enum Step { case libraries, profile, theme }

    var body: some View {
        MacSetupPage {
            switch step {
            case .libraries:
                Text("Choose Libraries").font(.largeTitle.bold())
                if !library.libraries.isEmpty {
                    VStack(alignment: .leading, spacing: 16) { MacLibraryChoices(library: library) }
                        .toggleStyle(.switch).padding(24).background(.regularMaterial, in: .rect(cornerRadius: 20))
                } else if let failure = library.failure {
                    Text(failure)
                    Button("Retry") { library.revision = UUID() }
                } else if !library.loaded { ProgressView() }
                Button("Continue") { step = .profile }.keyboardShortcut(.defaultAction)
            case .profile:
                MacProfileEditor(profile: profile, back: { step = .libraries }) { step = .theme }
            case .theme:
                Text("Choose Appearance").font(.largeTitle.bold())
                MacThemeControls(model: library.appearance)
                HStack {
                    Button("Back") { step = .profile }
                    Button("Continue") {
                        do { try session.finishSetup(for: library) }
                        catch { session.failure = "Setup didn’t finish" }
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

struct MacProfileEditor: View {
    let profile: Profile
    let back: (() -> Void)?
    let done: () -> Void
    @Environment(MacSession.self) private var session
    @State private var name: String
    @State private var symbol: String
    @State private var error = false

    init(profile: Profile, back: (() -> Void)? = nil, done: @escaping () -> Void) {
        self.profile = profile
        self.back = back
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
                if let back { Button("Back", action: back) }
                else { Button("Cancel", action: done).keyboardShortcut(.cancelAction) }
                Button(back == nil ? "Save" : "Continue") {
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
