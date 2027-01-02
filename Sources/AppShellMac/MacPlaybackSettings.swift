#if os(macOS)
import AppKit
import CoreModels
import HomeBrowseKit
import SharedRendering
import SwiftUI
import TrackerSettingsUI

@MainActor
public protocol MacSoftwareUpdating: AnyObject, Observable {
    var canCheck: Bool { get }
    var automatic: Bool { get }
    var installs: Bool { get }
    var lastChecked: Date? { get }
    func check()
    func setAutomatic(_ enabled: Bool)
    func setInstalls(_ enabled: Bool)
}

public struct MacSoftwareUpdateSettings: View {
    public static let checkTitle: LocalizedStringResource = "Check for Updates…"
    static let automaticTitle: LocalizedStringResource = "Automatically check for updates"
    static let installTitle: LocalizedStringResource = "Automatically download and install updates"
    let updates: any MacSoftwareUpdating

    public var body: some View {
        Form {
            MacSettingsSection(title: "Software Updates", systemImage: "arrow.triangle.2.circlepath") {
                Toggle(Self.automaticTitle, isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                    .macSetting("mac-update-checks")
                Toggle(isOn: Binding(get: { updates.automatic && updates.installs }, set: updates.setInstalls)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Self.installTitle)
                        Text("Updates install when you quit Plozz.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .disabled(!updates.automatic)
                .opacity(updates.automatic ? 1 : 0.55)
                .macSetting("mac-update-install")
                LabeledContent {
                    Button(Self.checkTitle, action: updates.check)
                        .disabled(!updates.canCheck)
                } label: {
                    if let date = updates.lastChecked {
                        Text("Last checked: \(date, format: .dateTime.month().day().hour().minute())")
                    } else {
                        Text("Last checked: Never")
                    }
                }
                .macSetting("mac-update-now")
            }
        }
    }
}

public struct MacPlaybackSettings: View {
    let session: MacSession
    @State private var showingConsent = false
    let updates: (any MacSoftwareUpdating)?
    enum Page: String {
        case general
        case appearance, libraries, playback, subtitles, trackers, trailersAndMusic, liveTV, downloads
        case navigation, ratingsAndSpoilers, editHome, libraryPresentation, detail, musicPlayer
        case profiles, sync, language, metadata, support, about, seerr

        var title: Text {
            switch self {
            case .general: Text("General")
            case .support: Text("Help & Diagnostics")
            case .about: Text("About")
            case .metadata: Text("Metadata Providers")
            case .libraryPresentation: Text(SettingsCopy.libraries)
            case .musicPlayer: Text("Music player")
            case .profiles: Text("Profiles")
            case .seerr: Text(verbatim: "Seerr")
            default: Text(ProfileSettingsCategory(rawValue: rawValue)?.localizedTitle ?? "Sync & Transfer")
            }
        }

        var icon: String {
            switch self {
            case .general: "gearshape"
            case .support: SettingsSearchPage.diagnostics.symbol
            case .about: "info.circle"
            case .metadata: SettingsSearchPage.metadata.symbol
            case .libraryPresentation: "books.vertical"
            case .musicPlayer: "music.note"
            case .profiles: SettingsSearchPage.profiles.symbol
            case .seerr: SettingsSearchPage.seerr.symbol
            default: ProfileSettingsCategory(rawValue: rawValue)?.symbol ?? SettingsSearchPage.sync.symbol
            }
        }
    }

    struct SidebarGroup: Identifiable {
        let title: LocalizedStringResource
        let pages: [Page]
        var id: String { title.key }
    }

    private let initialPage: Page

    public init(session: MacSession, updates: (any MacSoftwareUpdating)? = nil) {
        self.init(session: session, page: .appearance, updates: updates)
    }

    init(session: MacSession, page: Page, updates: (any MacSoftwareUpdating)? = nil) {
        self.session = session
        self.updates = updates
        initialPage = page
    }

    private func isAvailable(_ page: Page) -> Bool {
        switch page {
        case .general: updates != nil && !session.switchingProfile && !session.needsUnlock && session.activeProfile?.isKids != true
        case .appearance, .playback: true
        case .navigation: !session.switchingProfile && (MacNavigationSettings.canEdit(session) || session.viewer?.discovery?.authorized == true)
        case .support, .about: session.viewer != nil && !session.switchingProfile && session.activeProfile?.isKids == false
        case .downloads: session.library?.downloadSources.isEmpty == false && !session.switchingProfile
        case .editHome: session.library != nil && session.canManageProfiles
        case .libraries: session.store != nil && session.canManageProfiles
        case .trailersAndMusic, .libraryPresentation: session.library != nil && !session.switchingProfile
        case .musicPlayer: session.musicPlayer != nil && session.library?.hasMusicLibrary == true && !session.switchingProfile
        case .liveTV: session.canManageProfiles && (session.library?.liveTVChoices.isEmpty == false ||
            session.library?.liveTVDiscoveryFailed == true)
        case .ratingsAndSpoilers, .detail, .subtitles, .language: session.viewer != nil && !session.switchingProfile
        case .trackers: session.trackers != nil && !session.switchingProfile
        case .profiles: (session.canManageProfiles && session.activeProfile?.isKids == false) || session.canEditOwnPlexAppearance
        case .metadata: MacMetadataSettings.canEdit(session)
        case .seerr: !session.switchingProfile && session.viewer?.discovery?.authorized == true
        case .sync: session.canManageSync
        }
    }

    var sidebarGroups: [SidebarGroup] {
        let kids = session.activeProfile?.isKids == true
        var groups = ProfileSettingsCategory.Section.allCases.map { section in
            let categories = section.categories(isKids: kids, showsParentalControls: kids && !session.canManageProfiles)
            var pages = categories.compactMap { Page(rawValue: $0.rawValue) }
            if section == .personalization {
                pages += [.libraryPresentation, .musicPlayer]
            }
            return SidebarGroup(title: section.title, pages: pages.filter(isAvailable))
        }
        groups.append(SidebarGroup(title: SettingsCopy.everyone, pages: [.general, .profiles, .sync, .metadata].filter(isAvailable)))
        if isAvailable(.support) { groups.append(SidebarGroup(title: "About", pages: [.support, .about])) }
        return groups.filter { !$0.pages.isEmpty }
    }

    public var body: some View {
        let canSearch = session.viewer != nil && !session.switchingProfile && !session.needsUnlock
        MacSettingsNavigation(session: session, groups: sidebarGroups, canSearch: canSearch, initialPage: initialPage) { page, target, tracker in
            settings(page, target: target, tracker: tracker)
        }
        .id(session.viewer.map(ObjectIdentifier.init))
        .macServerSheet(session, in: .settings)
        .formStyle(.grouped)
        .disclosureGroupStyle(MacSettingsDisclosureStyle())
        .frame(minWidth: 760, idealWidth: 800, minHeight: session.viewer == nil ? 320 : 480,
               idealHeight: session.viewer == nil ? 360 : 620)
        .environment(session)
        .macMediaPreferences(session.viewer)
        .scrollContentBackground(.hidden)
        .background { MacPageBackground(settings: true) }
        .macDiagnosticConsent(session, isPresented: $showingConsent)
        .macContentScheme()
        .macAppearance(session.appearance)
        .macAppearancePreferences(session.viewer)
        .macAppLanguage(session.viewer?.appLanguage)
    }

    @ViewBuilder private func settings(_ page: Page, target: SettingsSearchEntry?, tracker: Binding<SettingsSearchPage?>) -> some View {
        switch page {
        case .general:
            if let updates { MacSoftwareUpdateSettings(updates: updates) }
        case .language:
            if let viewer = session.viewer { Form { MacLanguagePicker(model: viewer.appLanguage) } }
        case .support:
            MacSupportSettings(consent: $showingConsent)
        case .about:
            MacAboutSettings(notes: session.releaseNotes)
        case .metadata:
            MacMetadataSettings(session: session)
        case .navigation:
            MacNavigationSettings(session: session)
        case .seerr:
            if let discovery = session.viewer?.discovery, discovery.authorized {
                MacSeerSettings(discovery: discovery)
            }
        case .profiles:
            MacProfilesSettings(session: session)
        case .downloads:
            if let viewer = session.viewer {
                MacDownloadPreferences(settings: viewer.downloadSettings, session: session)
            }
        case .sync:
            MacSyncSettings(session: session)
        case .appearance:
            MacAppearanceSettings(session: session, labelsExpanded: target?.id == "card-labels" || target?.cardCaptionView != nil,
                                  artworkExpanded: target?.id.hasPrefix("artwork-view-") == true)
        case .detail, .ratingsAndSpoilers, .libraryPresentation:
            if let viewer = session.viewer {
                MacScreenPreferences(session: session, viewer: viewer, page: page)
            }
        case .editHome:
            if let library = session.library {
                MacHomeSettings(library: library)
            }
        case .libraries:
            MacSourcesSettings(session: session, searchTarget: target?.id)
        case .liveTV:
            if let library = session.library { MacLiveTVSettings(session: session, library: library) }
        case .trailersAndMusic:
            if let viewer = session.viewer {
                MacAmbientSettings(session: session, background: viewer.heroBackground, theme: viewer.themeMusic)
            }
        case .playback: MacPlayerSettings(session: session, customPlayerExpanded: target?.id == "external-template")
        case .musicPlayer:
            if let model = session.musicPlayer { MacMusicSettings(model: model) }
        case .trackers:
            if let runtime = session.trackers, !session.switchingProfile {
                MacTrackerSettings(runtime: runtime, selected: tracker).id(ObjectIdentifier(runtime))
            }
        case .subtitles:
            if let viewer = session.viewer {
                MacSubtitleSettings(model: viewer.subtitles, supportsLiveTV: session.library?.liveTVAccounts.isEmpty == false,
                                    live: target?.id == "live-subtitle-style",
                                    section: target?.subtitlePage ?? .appearance,
                                    viewer: session.library == nil ? nil : viewer)
                    .id(ObjectIdentifier(viewer))
            }
        }
    }
}

struct MacSettingsSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            Toggle(configuration)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(nil)
                .fixedSize()
                .background {
                    // AppKit desaturates even explicitly tinted switches in inactive windows.
                    if enabled && configuration.isOn {
                        Capsule().fill(Color(nsColor: .controlAccentColor))
                    }
                }
        } label: {
            configuration.label
                .accessibilityHidden(true)
                .contentShape(.rect)
                .onTapGesture {
                    if enabled { configuration.isOn.toggle() }
                }
        }
    }
}

struct MacSettingsIconButton: View {
    let title: LocalizedStringResource
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Size the label inside the native bezel, independent of the symbol's bounds.
            Label { Text(title) } icon: { Image(systemName: systemImage) }
                .labelStyle(.iconOnly)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle)
        .controlSize(.regular)
        .font(.body)
        .help(Text(title))
    }
}

struct MacSettingsRowLabel<Icon: View, Title: View>: View {
    @ViewBuilder let icon: Icon
    @ViewBuilder let title: Title

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 20).accessibilityHidden(true)
            title
        }
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .contentShape(.rect)
    }
}

struct MacSettingsDisclosureStyle: DisclosureGroupStyle {
    var animation: Animation = .smooth(duration: 0.22)
    var collapse: Animation?

    func makeBody(configuration: Configuration) -> some View {
        Header(configuration: configuration,
               animation: configuration.isExpanded ? collapse ?? animation : animation)
        if configuration.isExpanded { configuration.content }
    }

    private struct Header: View {
        let configuration: DisclosureGroupStyleConfiguration
        let animation: Animation
        @Environment(\.layoutDirection) private var direction
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button {
                withAnimation(reduceMotion ? nil : animation) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                MacSettingsRowLabel {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 0 : (direction == .rightToLeft ? 90 : -90)))
                } title: {
                    configuration.label
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? Text("Expanded") : Text("Collapsed"))
        }
    }
}

struct MacSettingsSection<Content: View>: View {
    let title: LocalizedStringResource
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        Section {
            content.toggleStyle(MacSettingsSwitchStyle())
                .disclosureGroupStyle(MacSettingsDisclosureStyle())
        } header: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage).accessibilityHidden(true)
            }
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
        }
    }
}

struct MacCardLabels: View {
    let cards: CardStyleSettingsModel
    @Binding var expanded: Bool

    var body: some View {
        DisclosureGroup("Card labels", isExpanded: $expanded) {
            ForEach(MacSettingsCatalog.captions, id: \.self) { view in
                MacCaptionPicker(cards: cards, view: view)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
        }
        .macSetting("card-labels")
    }
}

struct MacCaptionPicker: View {
    let cards: CardStyleSettingsModel
    let view: CardCaptionView

    var body: some View {
        Picker(view.displayName, selection: Binding(
            get: { cards.captions.customization(in: view) },
            set: { cards.captions.setOverride($0, for: view) }
        )) {
            ForEach(view.customizationChoices) { choice in Text(choice.displayName).tag(choice) }
        }
        .macSetting("card-label-view-\(view.rawValue)")
    }
}

private struct MacAppearanceSettings: View {
    let session: MacSession
    @State var labelsExpanded: Bool
    let artworkExpanded: Bool

    var body: some View {
        Form {
            if let appearance = session.appearance {
                MacSettingsSection(title: "Theme", systemImage: "circle.lefthalf.filled") {
                    MacThemeControls(model: appearance)
                }
            }
            if let viewer = session.viewer {
                MacSettingsSection(title: "Cards", systemImage: "rectangle.stack") {
                    MacCardAppearanceControls(watch: viewer.watchStatus, density: viewer.density)
                    MacCardLabels(cards: viewer.cards, expanded: $labelsExpanded)
                    MacCardStyleControl(cards: viewer.cards, watchStatus: viewer.watchStatus)
                }
                MacSettingsSection(title: "Liquid Glass", systemImage: "drop") {
                    MacTransparencyControl(model: viewer.transparency)
                }
                MacCircadianSettings(model: viewer.nightShift)
                MacArtworkPreferences(cards: viewer.cards, expanded: artworkExpanded)
            }
            MacSettingsSection(title: "Plozz logo", systemImage: "app") { MacLogoPicker().macSetting("plozz-logo") }
        }
    }
}

private struct MacScreenPreferences: View {
    let session: MacSession
    let viewer: MacViewer
    let page: MacPlaybackSettings.Page

    var body: some View {
        Form {
            if page == .libraryPresentation {
                MacSettingsSection(title: "Card labels", systemImage: "textformat") {
                    ForEach(MacSettingsCatalog.libraryCaptions(session), id: \.self) { view in
                        MacCaptionPicker(cards: viewer.cards, view: view)
                    }
                }
            } else if page == .detail {
                @Bindable var detail = viewer.detailPage
                MacSettingsSection(title: "Header", systemImage: "film") {
                    MacHeaderControls(logo: $detail.settings.logoSize, text: $detail.settings.textSize,
                                      ratings: $detail.settings)
                    if session.library != nil, viewer.hero.allowsDiscovery { MacRelatedControl(preference: viewer.related) }
                }
                MacSettingsSection(title: "TV Shows", systemImage: "tv") {
                    SeasonPickerSetting(selection: $detail.settings.seasonPickerStyle)
                        .macSetting("detail-seasons")
                }
            } else {
                @Bindable var spoilers = viewer.spoilers
                @Bindable var detail = viewer.detailPage
                @Bindable var hero = viewer.hero
                MacSettingsSection(title: "Ratings", systemImage: "star") {
                    if session.library != nil, hero.settings.isEnabled {
                        Toggle("Show on Home", isOn: $hero.settings.showsRatings)
                    }
                    Toggle("Show on details", isOn: $detail.settings.showsHeaderRatings)
                    MacContentRatingToggle(model: viewer.contentRatings)
                        .macSetting("content-ratings")
                    Toggle("Hide ratings until watched", isOn: $spoilers.settings.hideRatingsUntilWatched)
                        .macSetting("hide-ratings")
                }
                MacSettingsSection(title: "Rating sources", systemImage: "list.star") {
                    MacRatingSourceList(settings: $detail.settings, library: session.library)
                }
                MacSettingsSection(title: "Spoilers", systemImage: "eye.slash") {
                    Toggle("Hide spoilers for unwatched episodes", isOn: $spoilers.settings.isEnabled)
                        .macSetting("spoilers")
                    if spoilers.settings.isEnabled {
                        Picker("Episode artwork", selection: $spoilers.settings.mode) {
                            ForEach(SpoilerSettings.Mode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .macSetting("spoiler-treatment")
                    }
                }
            }
        }
    }
}

private struct MacLiveTVSettings: View {
    let session: MacSession
    let library: MacLibrary

    var body: some View {
        Form {
            if session.library === library, session.canManageProfiles {
                MacSettingsSection(title: "Live TV", systemImage: "antenna.radiowaves.left.and.right") {
                    ForEach(library.liveTVChoices, id: \.account.id) { owner in
                        Toggle(isOn: Binding(get: { !owner.liveTVHidden }, set: { enabled in
                            do { try library.showLiveTV(enabled, on: owner) }
                            catch { session.failure = "Couldn’t save Live TV sources." }
                        })) {
                            Text(verbatim: owner.sourceLabel)
                        }.disabled(session.player?.isLive == true || session.busy)
                        .macSetting("mac-live-source-\(owner.account.id)")
                    }
                    if library.liveTVDiscoveryFailed {
                        LabeledContent("Couldn’t check all sources.") {
                            Button("Retry", action: library.retryLiveTVDiscovery)
                        }
                    }
                    if session.player?.isLive == true {
                        Text("Stop Live TV to change sources.").font(.callout).foregroundStyle(.secondary)
                    }
                    if !library.liveTVAccounts.isEmpty {
                        @Bindable var session = session
                        Picker("Live TV buffer", selection: $session.liveBuffer) {
                            ForEach(LivePlaybackBuffer.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .macSetting("live-buffer")
                        MacLiveGuideControls(library: library)
                    }
                }
            }
        }
    }
}

struct MacSourceNameEditor: View {
    @State var name: String
    let save: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename source").font(.title2.bold())
            TextField("Source name", text: $name)
            if failed { Text("Couldn’t update this source. Reopen Sources and try again.") }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try save(cleaned)
                        dismiss()
                    } catch { failed = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(cleaned.isEmpty || cleaned.utf8.count > 512)
            }
        }
        .padding(20).frame(width: 400)
    }
}

private struct MacPlayerSettings: View {
    let session: MacSession
    let customPlayerExpanded: Bool

    var body: some View {
        Form {
            if let viewer = session.viewer {
                ForEach(PlaybackFormSection.allCases, id: \.self) { section in
                    MacPlaybackSection(section: section, session: session, viewer: viewer,
                                       customPlayerExpanded: customPlayerExpanded)
                }
                .defaultAppStorage(viewer.defaults)
            } else {
                MacSettingsSection(title: PlaybackFormSection.player.title, systemImage: "play.rectangle") {
                    MacControlsDelay(mode: .whilePlaying).macSetting("auto-hide-delay")
                }
            }
        }
    }
}

private struct MacPlaybackSection: View {
    @Environment(\.macSettingsTarget) private var searchTarget
    let section: PlaybackFormSection
    let session: MacSession
    let viewer: MacViewer
    let customPlayerExpanded: Bool

    var body: some View {
        @Bindable var playback = viewer.playback
        let hasLibrary = session.library != nil
        switch section {
        case .autoplay:
            if hasLibrary {
                MacSettingsSection(title: section.title, systemImage: "play.circle") {
                    Toggle("Autoplay next episode", isOn: $playback.settings.autoPlayNextEpisode)
                        .macSetting("autoplay-next-episode")
                    Toggle("Autoplay next playlist item", isOn: $playback.settings.autoPlayNextPlaylistItem)
                        .macSetting("autoplay-next-playlist")
                    Toggle("Show Up Next card", isOn: $playback.settings.showUpNextCard)
                        .macSetting("show-up-next-card")
                    if playback.settings.showUpNextCard {
                        Picker("Show at least", selection: $playback.settings.upNextLeadSeconds) {
                            ForEach(PlaybackSettings.upNextLeadSecondsOptions, id: \.self) {
                                Text("\($0) sec before the end").tag($0)
                            }
                        }.macSetting("up-next-lead")
                    }
                }
            }
        case .skipMarkers:
            if hasLibrary { MacSkipPreferences(playback: playback, searchTarget: searchTarget) }
        case .resuming:
            if hasLibrary {
                MacSettingsSection(title: section.title, systemImage: "gobackward") {
                    Toggle("Ask to resume or start over", isOn: $playback.settings.askBeforeResuming)
                        .macSetting("ask-before-resuming")
                    Picker(selection: $playback.settings.resumeRewindInterval) {
                        ForEach(ResumeRewindInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        Text("Rewind on resume")
                        Text(playback.settings.resumeRewindInterval.effectDescription)
                    }
                    .macSetting("resume-rewind")
                }
            }
        case .streaming:
            if let support = session.library?.qualitySupport {
                MacStreamingPreferences(settings: $playback.settings.streaming, support: support)
            }
        case .seeking:
            MacSettingsSection(title: section.title, systemImage: "goforward") {
                Picker("Jump back", selection: $playback.settings.skipBackwardInterval) {
                    ForEach(SkipInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .macSetting("skip-backward")
                Picker("Jump forward", selection: $playback.settings.skipForwardInterval) {
                    ForEach(SkipInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .macSetting("skip-forward")
                Toggle("Seek without pausing", isOn: $playback.settings.seekWithoutPausing)
                    .macSetting("seek-without-pausing")
            }
        case .player:
            MacSettingsSection(title: section.title, systemImage: "play.rectangle") {
                Picker("Auto-hide controls", selection: $playback.settings.controlsAutoHide) {
                    ForEach(PlaybackControlsAutoHide.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .macSetting("auto-hide-controls")
                if playback.settings.controlsAutoHide != .never {
                    MacControlsDelay(mode: playback.settings.controlsAutoHide).macSetting("auto-hide-delay")
                }
            }
            MacSettingsSection(title: "Player tabs", systemImage: "rectangle.stack") {
                ForEach(PlayerOptionalTab.allCases.filter { $0 == .chapters || hasLibrary }, id: \.self) { tab in
                    Toggle(isOn: $playback.settings[dynamicMember: tab.visibilityKeyPath]) {
                        Text(tab.title)
                    }
                    .macSetting(tab.macSearchID)
                }
            }
        case .audio:
            MacSettingsSection(title: section.title, systemImage: "speaker.wave.2") {
                MacAudioPreferences(playback: playback, policy: viewer.audioPolicy, hasLibrary: hasLibrary)
                MacLosslessAudioPreference()
                if hasLibrary {
                    Toggle("Identify songs", isOn: $playback.settings.identifySongs)
                        .macSetting("identify-songs")
                }
            }
        case .video:
            MacVideoPreferences(playback: playback)
        case .versions:
            if let library = session.library,
               library.supportsVersionSelection || library.additional.contains(where: \.supportsVersionSelection) {
                MacSettingsSection(title: section.title, systemImage: "film.stack") {
                    PlaybackVersionPreferencePicker(model: playback).macSetting("version-selection")
                    VersionDisplayPicker(useServerFormatting: $playback.settings.useServerVersionFormatting)
                        .macSetting("version-display")
                    Toggle("Remember series version choices", isOn: $playback.settings.rememberVersionPerSeries)
                        .macSetting("remember-series-version")
                }
            }
        case .discs:
            EmptyView()
        case .advanced:
            if hasLibrary {
                MacSettingsSection(title: section.title, systemImage: "gearshape") {
                    MacExternalPlayerPicker(legacy: playback.settings.externalPlayer, model: session.externalPlayer)
                    MacCustomPlayerEditor(model: session.externalPlayer, expanded: customPlayerExpanded)
                }
            }
        }
    }
}

private struct MacControlsDelay: View {
    let mode: PlaybackControlsAutoHide
    @AppStorage(PlaybackControlsDelay.storageKey) private var seconds = PlaybackControlsInactivity.defaultGrace

    var body: some View {
        let manualDelay = duration(PlaybackControlsDelay.interactionDelay(for: seconds))
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Auto-hide delay") {
                Slider(value: $seconds, in: PlaybackControlsDelay.range, step: PlaybackControlsDelay.sliderStep)
                    .accessibilityLabel("Auto-hide delay")
                    .accessibilityValue(duration(seconds))
                    .accessibilityIdentifier("auto-hide-delay")
                duration(seconds).monospacedDigit().frame(minWidth: 84, alignment: .trailing).accessibilityHidden(true)
            }
            Group {
                if mode == .whilePlayingOrPaused {
                    Text("Applies when you pause or resume. Controls you open stay visible for \(manualDelay).")
                } else {
                    Text("Applies when you resume playback. Controls you open stay visible for \(manualDelay).")
                }
            }
            .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func duration(_ value: Double) -> Text {
        Text(Measurement(value: value, unit: UnitDuration.seconds), format: .measurement(
            width: .wide, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))
        ))
    }
}
#endif
