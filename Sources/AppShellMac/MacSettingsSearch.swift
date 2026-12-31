#if os(macOS)
import AppKit
import CoreModels
import SharedRendering
import SwiftUI

extension PlayerOptionalTab {
    var macSearchID: String {
        switch self {
        case .chapters: "player-tab-chapters"
        case .cast: "player-tab-cast"
        case .episodes: "player-tab-episodes"
        case .playlist: "player-tab-playlist"
        case .continueWatching: "continue-watching-in-player"
        }
    }
}

@MainActor
struct MacSettingsCatalog {
    typealias Page = MacPlaybackSettings.Page
    static let captions: [CardCaptionView] = [.home, .continueWatching, .homeLibraries, .browse, .search, .watchlist,
                                              .related, .filmography]

    static func libraryCaptions(_ session: MacSession) -> [CardCaptionView] {
        guard let library = session.library else { return [] }
        let owners = ([library] + library.additional).filter(\.active)
        var views: [CardCaptionView] = [.browse]
        if owners.contains(where: { $0.provider.kind != .mediaShare && $0.provider.kind != .subsonic }) {
            views.append(.recommended)
        }
        let capabilities = owners.compactMap { ($0.provider as? any CapabilityReporting)?.capabilities }
        if capabilities.contains(where: { $0.contains(.libraryCollections) }) { views.append(.collections) }
        if capabilities.contains(where: { $0.contains(.videoPlaylists) }) { views.append(.playlists) }
        return views
    }
    let pages: [String: Page]
    let entries: [SettingsSearchEntry]

    init(session: MacSession, hasUpdates: Bool = false) {
        guard let viewer = session.viewer, viewer.profileID == session.profileID, !session.switchingProfile,
              let profile = session.roster.first(where: { $0.id == viewer.profileID }) else {
            pages = [:]
            entries = []
            return
        }
        let library = session.library
        let canManage = session.canManageProfiles
        var routes: [String: Page] = [:]
        var nativeEntries: [SettingsSearchEntry] = []
        func add(_ page: Page, _ ids: [String]) {
            for id in ids { routes[id] = page }
        }
        if hasUpdates && !profile.isKids {
            let updateEntries: [SettingsSearchEntry] = [
                .init("mac-update-checks", page: .releaseNotes, title: MacSoftwareUpdateSettings.automaticTitle, keywords: "Software Updates"),
                .init("mac-update-install", page: .releaseNotes, title: MacSoftwareUpdateSettings.installTitle, keywords: "Software Updates"),
                .init("mac-update-now", page: .releaseNotes, title: MacSoftwareUpdateSettings.checkTitle, keywords: "Software Updates")
            ]
            add(.general, updateEntries.map(\.id))
            nativeEntries += updateEntries
        }
        if session.canManageSync {
            add(.sync, ["icloud-sync"])
            if session.cloud.enabled { add(.sync, ["sync-channel-schedules"]) }
        }
        add(.language, ["language"])
        add(.appearance, MacAppearanceSearch.targets(for: viewer))
        add(.appearance, ["artwork-preset", "plain-text-titles", "personal-video-previews"] + MacArtworkPreferences.areas.map { "artwork-view-\($0.rawValue)" })
        if MacNavigationSettings.canEdit(session) { add(.navigation, ["navigation-order"]) }
        if MacMetadataSettings.canEdit(session) {
            add(.metadata, MacMetadataSettings.searchIDs)
            nativeEntries += MacMetadataSettings.searchEntries
        }
        if let discovery = viewer.discovery, discovery.authorized {
            add(.navigation, ["discover-in-search"])
            add(.seerr, ["mac-seerr"])
            if discovery.seer.requestDestinations.count > 1 { add(.seerr, ["request-destination"]) }
            if discovery.seer.profileConnections.connections.count > 1 {
                add(.seerr, ["seerr-profile-user"])
            }
            nativeEntries.append(.init("mac-seerr", page: .seerr, title: .verbatim("Seerr"),
                                       keywords: "requests account connections quality server"))
        }
        if !profile.isKids, let sources = library?.downloadSources, !sources.isEmpty {
            add(.downloads, ["downloads-confirm", "downloads-cellular", "downloads-low-data", "downloads-speed",
                             "downloads-notify-one", "downloads-notify-batch", "downloads-notify-failure"])
            if OfflineMode.shared.isAvailable { add(.downloads, ["offline-mode"]) }
            if sources.contains(where: { $0.account.server.provider != .mediaShare }) {
                add(.downloads, ["downloads-quality"])
                if case .constrained = viewer.downloadSettings.policy.quality {
                    add(.downloads, ["downloads-resolution", "downloads-bitrate"])
                }
            }
            if viewer.downloadSettings.policy.maximumBytesPerSecond != nil { add(.downloads, ["downloads-custom-speed"]) }
        }
        if canManage, session.store != nil {
            add(.libraries, ["sources-add-source"])
            nativeEntries.append(.init("sources-add-source", page: .accountLibraries, title: SettingsCopy.addSource,
                                       keywords: "Account", preferredQueries: ["Connect a server"]))
        }
        if !profile.isKids {
            add(.support, MacSupportSettings.helpEntries.map(\.id))
            add(.about, MacAboutSettings.searchEntries.map(\.id))
            nativeEntries += MacSupportSettings.helpEntries + MacAboutSettings.searchEntries
        }
        if canManage && !profile.isKids {
            add(.support, MacSupportSettings.searchEntries.map(\.id) + ["diagnostic-sharing"])
            add(.about, ["release-notes-startup"])
            nativeEntries += MacSupportSettings.searchEntries
            add(.profiles, ["manage-profiles", "add-profile"])
            nativeEntries.append(.init("manage-profiles", page: .profiles, title: "Manage Profiles", keywords: "kids parental PIN accounts"))
            nativeEntries.append(.init("add-profile", page: .profiles, title: "Add Profile", keywords: "new viewer"))
        }
        if let runtime = session.trackers, runtime.authorized {
            add(.trackers, ["tracker-only-watch-history"])
            if !viewer.playback.settings.trackerOnlyWatchHistory { add(.trackers, ["cross-server-watch-sync"]) }
            for page in runtime.services.pages {
                add(.trackers, SettingsSearchCatalog.targets(on: page))
            }
        }
        func addRatingSources() {
            for source in RatingSource.allCases where source != .provider {
                let id = "detail-rating-source-\(source.rawValue)"
                routes[id] = .ratingsAndSpoilers
                nativeEntries.append(.init(id, page: .allScreens, title: source.macSettingsLabel,
                                           keywords: "review scores rating sources enable disable critics community"))
            }
        }
        add(.appearance, ["theme", "plozz-logo", "gradient-backgrounds", "progress-bars", "card-labels"])
        add(.detail, ["detail-ratings", "detail-logo-size", "detail-text-size", "detail-age", "detail-seasons"])
        add(.ratingsAndSpoilers, ["content-ratings", "hide-ratings", "spoilers", "rating-limit"])
        if viewer.detailPage.settings.showsHeaderRatings { add(.detail, ["detail-rating-count"]) }
        addRatingSources()
        if viewer.spoilers.settings.isEnabled { add(.ratingsAndSpoilers, ["spoiler-treatment"]) }
        add(.appearance, Self.captions.map { "card-label-view-\($0.rawValue)" })
        add(.playback, ["skip-backward", "skip-forward", "auto-hide-controls", "audio-language", "read-ahead",
                        "video-upscaling", "dolby-vision-profile7", "hdr10-plus-conversion",
                        "lossless-audio", "seek-without-pausing", PlayerOptionalTab.chapters.macSearchID])
        if viewer.playback.settings.controlsAutoHide != .never { add(.playback, ["auto-hide-delay"]) }
        add(.subtitles, ["subtitle-size", "subtitle-font", "subtitle-color", "style-weight", "style-text-opacity",
                         "style-opacity", "subtitle-reference", "subtitle-position", "style-extra-line",
                         "style-horizontal", "subtitle-avoid-controls", "edge-style", "outline-enabled",
                         "window-enabled", "line-background-color", "line-background-opacity",
                         "file-position", "file-colors", "file-emphasis", "dual-placement", "dual-gap", "dual-distinct"])
        if viewer.subtitles.style.edge.style != .none { add(.subtitles, ["edge-color", "edge-thickness"]) }
        if viewer.subtitles.style.border.isEnabled { add(.subtitles, ["outline-color", "outline-width"]) }
        if viewer.subtitles.style.background.isEnabled {
            add(.subtitles, ["window-color", "window-opacity", "window-corners", "window-padding-x", "window-padding-y"])
        }
        if viewer.subtitles.style.secondary?.differentiate == true {
            add(.subtitles, ["dual-size", "dual-color"])
        }
        if let library, library.active, library.profileID == viewer.profileID {
            add(.libraryPresentation, Self.libraryCaptions(session).map { "card-label-view-\($0.rawValue)" })
            if session.cinemaSupport != nil { add(.trailersAndMusic, ["cinema-previews"]) }
            let background = viewer.heroBackground.settings
            add(.trailersAndMusic, ["trailer-sources", "detail-background"])
            if background.trailerSources.allowsServerTrailers { add(.trailersAndMusic, ["hero-trailers"]) }
            if background.homeTrailerPlaybackEnabled { add(.trailersAndMusic, ["hero-trailers-muted"]) }
            if background.showsTrailerVolume { add(.trailersAndMusic, ["trailer-volume"]) }
            if background.detailTrailerEnabled { add(.trailersAndMusic, ["detail-trailer-muted"]) }
            if background.themeMusicEnabled { add(.trailersAndMusic, ["theme-music-volume"]) }
            if library.hasMusicLibrary {
                add(.musicPlayer, ["music-style", "mac-lyrics"])
                nativeEntries.append(.init("mac-lyrics", page: .musicPlayer, title: "Look up synced lyrics",
                                           keywords: "music lyrics LRCLIB"))
            }
            add(.subtitles, ["subtitle-remember", "subtitle-default", "subtitle-separate", "subtitle-language", "subtitle-sdh"])
            add(.playback, ["audio-separate", "external-player", "external-template", "ask-before-resuming",
                            "show-up-next-card", "skip-intros"])
            if viewer.playback.settings.showUpNextCard { add(.playback, ["up-next-lead"]) }
            if viewer.playback.settings.skipMarkersEnabled {
                add(.playback, ["skip-default"])
                if viewer.playback.settings.skipIntros == .autoDelay { add(.playback, ["skip-default-delay"]) }
                let settings = viewer.playback.settings
                for category in ContentCategory.allCases {
                    add(.playback, ["skip-content-\(category.rawValue)"])
                    guard settings.skipContentCategories.contains(category) else { continue }
                    for kind in MediaSegment.Kind.skippable {
                        add(.playback, ["skip-rule-\(kind.rawValue)-\(category.rawValue)"])
                        if !settings.usesDefaultSkipRule(for: kind, category: category),
                           settings.configuredSkipMode(for: kind, category: category) == .autoDelay {
                            add(.playback, ["skip-rule-\(kind.rawValue)-\(category.rawValue)-delay"])
                        }
                    }
                }
            }
            for category in ContentCategory.allCases where category != .other {
                if !viewer.audioPolicy.overrides.isEmpty { add(.playback, ["audio-language-\(category.rawValue)"]) }
                if !viewer.subtitlePolicy.overrides.isEmpty { add(.subtitles, ["subtitle-default-\(category.rawValue)"]) }
            }
            if library.qualitySupport != nil { add(.playback, ["quality-local", "quality-remote", "quality-codec", "quality-force"]) }
            if viewer.hero.allowsDiscovery { add(.detail, ["mac-related"]) }
            nativeEntries.append(.init("mac-related", page: .detail, title: "Related titles",
                                       keywords: "recommendations similar movies shows anime TMDB AniList",
                                       preferredQueries: ["related titles"]))
            add(.playback, ["resume-rewind", "autoplay-next-episode", "autoplay-next-playlist", "identify-songs", "remember-audio"])
            add(.playback, PlayerOptionalTab.allCases.map(\.macSearchID))
            if library.supportsVersionSelection || library.additional.contains(where: \.supportsVersionSelection) {
                add(.playback, ["version-selection", "version-display", "remember-series-version"])
            }
            if canManage {
                for owner in library.liveTVChoices {
                    add(.liveTV, ["mac-live-source-\(owner.account.id)"])
                    nativeEntries.append(.init("mac-live-source-\(owner.account.id)", page: .liveTVSources,
                                               title: .verbatim(owner.sourceLabel),
                                               keywords: "live television IPTV source M3U guide EPG XMLTV"))
                }
            }
            if !library.liveTVAccounts.isEmpty {
                if canManage { add(.liveTV, ["live-buffer"] + MacLiveGuideControls.searchIDs(for: library)) }
                add(.subtitles, ["live-subtitle-style"])
            }
            add(.editHome, ["home-row-arrangement", "home-labels", "home-hide-watched-recently-added",
                        "continue-artwork-layout", "continue-playback-details",
                        "continue-labels", "continue-action", "hero-enabled"])
            if library.home.isGlobalRowEnabled(.continueWatching),
               library.homeLibraries.contains(where: { LibraryHomeRowKind.available(for: $0).contains(.nextUp) }) {
                add(.editHome, ["continue-next-up"])
            }
            if library.hero.settings.isEnabled {
                add(.editHome, ["hero-items", "hero-hide-watched", "hero-ratings", "hero-auto-advance", "hero-logo-size", "hero-text-size"])
                if library.hero.settings.showsRatings {
                    add(.editHome, ["hero-age"])
                    add(.editHome, ["hero-rating-count"])
                }
                if library.hero.settings.autoAdvance { add(.editHome, ["hero-advance-seconds"]) }
                add(.editHome, library.macFeaturedSources.map { "hero-source-\($0.rawValue)" })
                let settings = library.hero.effectiveSettings
                if settings.isEnabled(.featured) {
                    add(.editHome, ["hero-provider-labels"] + HeroDiscoverySource.allCases.map { "hero-discovery-\($0.rawValue)" })
                }
                if settings.isEnabled(.collection) { add(.editHome, ["hero-choose-collections"]) }
                if settings.isEnabled(.watchlist), library.hasWatchlist { add(.editHome, ["hero-watchlist-rotation"]) }
                if library.hero.settings.isEnabled(.randomFromLibrary), !library.heroLibraries.isEmpty {
                    add(.editHome, ["hero-all-libraries"])
                }
            }
            if canManage {
                add(.libraries, ["mac-rename-source"])
                nativeEntries.append(.init("mac-rename-source", page: .accountLibraries, title: "Rename source",
                                           keywords: "server account profile name", anchorID: "profile-library-inclusion"))
                if ([library] + library.additional).contains(where: { !$0.accountLibraries.isEmpty }) {
                    add(.libraries, ["profile-library-inclusion"])
                }
            }
        }
        let titles: [String: LocalizedStringResource] = [
            "downloads-cellular": "Use Metered Networks", "downloads-speed": "Limit Download Speed",
            "card-labels": "Card labels",
            "spoiler-treatment": "Episode artwork",
            "spoilers": "Hide spoilers for unwatched episodes",
            "hero-hide-watched": "Hide watched titles",
            "home-hide-watched-recently-added": "Hide watched in Recently Added",
            "home-row-arrangement": "Customize Home", "window-enabled": "Show background",
            "window-padding-x": "Horizontal padding", "window-padding-y": "Vertical padding"
        ]
        pages = routes
        entries = (SettingsSearchCatalog.entries + nativeEntries).compactMap { entry in
            guard let route = routes[entry.id], canManage || (route != .editHome && route != .libraries),
                  entry.platform == nil || route == .trackers || route == .downloads || entry.page == .artwork ||
                      entry.id == "circadian-schedule-mobile" || entry.id == "detail-seasons" || entry.id == "rating-limit" ||
                      entry.id.hasPrefix("quality-"),
                  !(profile.isKids && entry.requiresAdultProfile),
                  !entry.page.requiresParentalAuthorization || (!profile.isKids && !session.needsUnlock) else { return nil }
            guard let title = titles[entry.id] else { return entry }
            let queries: [LocalizedStringResource] = entry.id == "home-row-arrangement"
                ? [ProfileSettingsCategory.editHome.localizedTitle, HomeRowCustomization.Defaults.matchServer.title,
                   HomeRowCustomization.Defaults.combined.title, "Preset"].compactMap { $0 }
                : entry.preferredQueries
            return SettingsSearchEntry(entry.id, page: entry.page, title: title, keywords: entry.keywords,
                                       minimumOSVersion: entry.minimumOSVersion, requiresAdultProfile: entry.requiresAdultProfile,
                                       anchorID: entry.anchorID, subtitlePage: entry.subtitlePage,
                                       preferredQueries: queries)
        }
    }

    func location(for entry: SettingsSearchEntry) -> Text {
        guard let page = pages[entry.id] else { return Text(verbatim: "") }
        if let account = entry.page.trackerAccount { return page.title + Text(verbatim: " › \(account.name)") }
        let base = page.title
        if let kind = entry.skipKind, let category = entry.contentCategory {
            let marker = base + Text(verbatim: " › ") + Text(kind.settingsTitle)
            return entry.id.hasSuffix("-delay") ? marker + Text(verbatim: " › ") + Text(category.displayName) : marker
        }
        let section: LocalizedStringResource?
        switch entry.page {
        case .allScreens: section = nil
        case .cards: section = "Cards"
        case .artwork: section = "Artwork"
        case .circadian: section = "Circadian Mode"
        case .externalPlayer: section = PlaybackFormSection.advanced.title
        case .playerTabs: section = "Player tabs"
        case .continueWatching: section = "Continue Watching"
        case .heroContent: section = "Hero content sources"
        case .heroRatings: section = "Appearance"
        case .hero, .homeFiltering: section = "Hero"
        case .detail: section = nil
        case .cardLabels, .homeLabels: section = "Card labels"
        case .subtitleStyle:
            section = switch entry.subtitlePage {
            case .dual: "Secondary"
            case .background: "Background"
            case .outline: "Outline"
            case .formatting: "Formatting"
            default: "Text"
            }
        default: section = nil
        }
        if let section { return base + Text(verbatim: " › ") + Text(section) }
        return base
    }
}

extension EnvironmentValues {
    @Entry var macSettingsOpen: ((MacPlaybackSettings.Page) -> Void)? = nil
}

struct MacSettingsNavigation<Destination: View>: View {
    typealias Page = MacPlaybackSettings.Page
    let session: MacSession
    let groups: [MacPlaybackSettings.SidebarGroup]
    let canSearch: Bool
    let initialPage: Page
    @ViewBuilder let destination: (Page, SettingsSearchEntry?, Binding<SettingsSearchPage?>) -> Destination
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Location: Hashable {
        let page: Page
        var tracker: SettingsSearchPage?
    }

    @State private var path: [Location] = []
    @State private var forward: [Location] = []
    @State private var query = ""
    @State private var selected: String?
    @State private var opened: String?
    @State private var focusRequest = 0

    private var pages: [Page] { groups.flatMap(\.pages) }
    private var trackers: [SettingsSearchPage] { session.trackers?.services.pages ?? [] }

    private func available(_ location: Location) -> Bool {
        pages.contains(location.page) && (location.tracker.map(trackers.contains) ?? true)
    }

    private func pruneHistory() {
        path.removeAll { !available($0) }
        forward.removeAll { !available($0) }
    }

    private var current: Location {
        if let last = path.last(where: available) { return last }
        return Location(page: pages.contains(initialPage) ? initialPage : .appearance)
    }

    private var searching: Bool {
        canSearch && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let catalog = searching ? MacSettingsCatalog(session: session, hasUpdates: pages.contains(.general)) : nil
        let entries = catalog.map { catalog in
            let availablePages = Set(pages)
            return catalog.entries.filter { catalog.pages[$0.id].map(availablePages.contains) == true }
        }
        let target = entries?.first { $0.id == opened }
        let visible = target.flatMap { entry in
            catalog?.pages[entry.id].map { Location(page: $0, tracker: entry.page.trackerAccount == nil ? nil : entry.page) }
        } ?? (searching ? nil : current)
        let results = entries.map { SettingsSearchIndex(entries: $0, locale: locale).results(for: query) } ?? []
        let active = results.first { $0.id == selected } ?? results.first
        let selection = Binding<Page?>(get: { visible?.page }, set: { next in
            if let next { visit(Location(page: next)) }
        })
        let tracker = Binding<SettingsSearchPage?>(get: { visible?.tracker }, set: { next in
            visit(Location(page: .trackers, tracker: next))
        })
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if canSearch {
                    MacSearchField(query: $query, focusRequest: focusRequest, move: { step in
                        guard let active, let index = results.firstIndex(of: active) else { return }
                        opened = nil
                        selected = results[min(max(0, index + step), results.count - 1)].id
                    }, open: { if let active { reveal(active) } }, close: clearSearch)
                    .frame(height: 28)
                    .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
                }
                if canSearch, let profile = session.activeProfile {
                    MacSettingsIdentity(session: session, profile: profile)
                }
                ScrollViewReader { proxy in
                    MacSettingsSidebar(groups: groups.filter { !$0.pages.contains(.about) }, selection: selection)
                        .onChange(of: visible?.page, initial: true) { _, page in
                            if let page { proxy.scrollTo(page) }
                        }
                }
                if pages.contains(.about) {
                    Divider()
                    VStack(spacing: 2) {
                        ForEach([Page.support, .about], id: \.self) { page in
                            Button { selection.wrappedValue = page } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: page.icon).frame(width: 21).accessibilityHidden(true)
                                    page.title.fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .contentShape(.rect)
                                .background(.primary.opacity(visible?.page == page ? 0.12 : 0), in: .rect(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(visible?.page == page ? .isSelected : [])
                            .accessibilityIdentifier("settings-category-\(page.rawValue)")
                        }
                    }
                    .padding(8)
                }
            }
            .frame(width: 200)
            Divider()
            VStack(spacing: 0) {
                MacSettingsHeader(page: visible?.page, account: visible?.tracker?.trackerAccount?.name,
                                  back: searching || !path.isEmpty ? goBack : nil,
                                  forward: !searching && !forward.isEmpty ? goForward : nil,
                                  done: searching ? clearSearch : nil)
                ZStack {
                    if let visible {
                        ScrollViewReader { proxy in
                            destination(visible.page, target, tracker)
                                .environment(\.macSettingsTarget, target?.anchorID)
                                .environment(\.macSettingsOpen) { visit(Location(page: $0)) }
                                .onAppear {
                                    if let target { proxy.scrollTo(target.anchorID, anchor: .center) }
                                }
                        }
                        .id(target?.id)
                        .id(visible)
                        .transition(.opacity)
                    } else if let catalog {
                        MacSettingsMatches(catalog: catalog, results: results, query: query, active: active, reveal: reveal)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: query) { selected = nil; opened = nil }
        .onChange(of: canSearch) { if !canSearch { clearSearch() } }
        .onChange(of: pages) { pruneHistory() }
        .onChange(of: trackers) { pruneHistory() }
        .onKeyPress(.escape, phases: .down) { press in
            guard searching || !path.isEmpty,
                  press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty,
                  let window = NSApp.keyWindow, MacBrowseEscape.acceptsEscape(in: window) else { return .ignored }
            goBack()
            return .handled
        }
        .onKeyPress(.tab, phases: .down) { press in
            guard press.modifiers == .control || press.modifiers == [.control, .shift],
                  let index = pages.firstIndex(of: visible?.page ?? current.page) else { return .ignored }
            let step = press.modifiers.contains(.shift) ? -1 : 1
            selection.wrappedValue = pages[(index + step + pages.count) % pages.count]
            return .handled
        }
    }

    private func visit(_ next: Location) {
        guard available(next) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            clearSearch()
            guard next != current else { return }
            forward.removeAll()
            path.append(next)
        }
    }

    private func goBack() {
        if searching {
            if opened != nil { opened = nil; focusRequest += 1 } else { clearSearch() }
        } else if let last = path.popLast() {
            forward.append(last)
        }
    }

    private func goForward() {
        if let next = forward.popLast() { path.append(next) }
    }

    private struct MacSettingsHeader: View {
        let page: MacPlaybackSettings.Page?
        let account: String?
        let back: (() -> Void)?
        let forward: (() -> Void)?
        let done: (() -> Void)?

        var body: some View {
            HStack(spacing: 12) {
                ControlGroup {
                    Button("Back", systemImage: "chevron.backward") { back?() }
                        .keyboardShortcut("[").help("Back").disabled(back == nil)
                    Button("Forward", systemImage: "chevron.forward") { forward?() }
                        .keyboardShortcut("]").help("Forward").disabled(forward == nil)
                }
                .labelStyle(.iconOnly).controlSize(.large).buttonBorderShape(.capsule).fixedSize()
                Group {
                    if let account { Text(verbatim: account) }
                    else if let page { page.title }
                    else { Text("Search results") }
                }
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let done { Button("Done", action: done) }
            }
            .padding(.horizontal, 20).frame(height: 46)
        }
    }

    private func clearSearch() {
        query = ""
        selected = nil
        opened = nil
    }

    private func reveal(_ entry: SettingsSearchEntry) {
        guard MacSettingsCatalog(session: session, hasUpdates: pages.contains(.general)).entries.contains(entry) else { return }
        selected = entry.id
        opened = entry.id
    }
}

private struct MacSettingsIdentity: View {
    let session: MacSession
    let profile: Profile

    var body: some View {
        let identity = HStack(spacing: 8) {
            MacProfileAvatar(profile: profile, size: 28, photo: session.portraits[profile])
            Text(verbatim: profile.name).font(.headline).lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        Group {
            if session.selectableProfiles.count > 1 {
                Menu {
                    MacProfilePicker().pickerStyle(.inline).labelsHidden()
                } label: {
                    HStack {
                        identity
                        Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .disabled(session.player != nil || session.busy || session.switchingProfile)
            } else {
                identity
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .help(Text(verbatim: profile.name))
    }
}

private struct MacSettingsSidebar: View {
    let groups: [MacPlaybackSettings.SidebarGroup]
    @Binding var selection: MacPlaybackSettings.Page?
    @Environment(\.themePalette) private var palette

    var body: some View {
        List(selection: $selection) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.pages, id: \.self) { page in
                        HStack(spacing: 8) {
                            Image(systemName: page.icon)
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 21, height: 21)
                                .accessibilityHidden(true)
                            page.title.fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("settings-category-\(page.rawValue)")
                        .tag(page)
                    }
                } header: {
                    Text(group.title).accessibilityAddTraits(.isHeader)
                }
            }
        }
        .listStyle(.inset)
        .tint(.gray)
        .environment(\.defaultMinListRowHeight, 30)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("settings-sidebar")
    }
}

private struct MacSettingsMatches: View {
    let catalog: MacSettingsCatalog
    let results: [SettingsSearchEntry]
    let query: String
    let active: SettingsSearchEntry?
    let reveal: (SettingsSearchEntry) -> Void
    @Environment(\.locale) private var locale
    @State private var hovered: String?

    var body: some View {
        if results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(results) { entry in
                            result(entry, active: entry == active)
                        }
                    }.padding(12)
                }
                .onChange(of: active?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func result(_ entry: SettingsSearchEntry, active: Bool) -> some View {
        Button { reveal(entry) } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.page.symbol).frame(width: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.title.resolved(locale: locale)).font(.headline)
                    catalog.location(for: entry).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(10).contentShape(.rect)
            .background(.primary.opacity(active ? 0.11 : hovered == entry.id ? 0.06 : 0), in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = entry.id } else if hovered == entry.id { hovered = nil }
        }
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("settings-search-result-\(entry.id)")
    }
}

struct MacSearchField: NSViewRepresentable {
    @Binding var query: String
    let focusRequest: Int
    var prompt: LocalizedStringResource = "Search settings"
    var size: NSControl.ControlSize = .regular
    var focusOnMount = false
    var move: ((Int) -> Void)?
    var open: (() -> Void)?
    var close: (() -> Void)?

    final class Field: NSSearchField {
        var focusOnMount = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, focusOnMount else { return }
            Task { @MainActor [weak self] in
                guard let self, let window, focusOnMount else { return }
                focusOnMount = false
                window.makeFirstResponder(self)
            }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               event.charactersIgnoringModifiers == "f" {
                selectText(nil)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: MacSearchField
        init(_ parent: MacSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { parent.query = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
                guard let move = parent.move else { return false }
                move(selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            case #selector(NSResponder.insertNewline(_:)):
                guard let open = parent.open else { return false }
                open()
                control.window?.makeFirstResponder(nil)
            case #selector(NSResponder.cancelOperation(_:)):
                guard let close = parent.close else { return false }
                close()
                control.window?.makeFirstResponder(nil)
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.focusOnMount = focusOnMount
        field.controlSize = size
        if size == .large {
            if #available(macOS 26, *) { field.controlSize = .extraLarge }
            field.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
        }
        field.delegate = context.coordinator
        field.recentsAutosaveName = nil
        field.maximumRecents = 0
        field.stringValue = query
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let placeholder = prompt.macString(locale: context.environment.locale)
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(placeholder)
        }
        let focus = context.coordinator.parent.focusRequest != focusRequest
        context.coordinator.parent = self
        if field.stringValue != query { field.stringValue = query }
        if focus { field.selectText(nil) }
    }
}
#endif
