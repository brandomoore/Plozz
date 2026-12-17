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
    let pages: [String: Page]
    let entries: [SettingsSearchEntry]

    init(session: MacSession) {
        guard let viewer = session.viewer, viewer.profileID == session.profileID, session.unlockRequest == nil,
              let profile = session.roster.first(where: { $0.id == viewer.profileID }) else {
            pages = [:]
            entries = []
            return
        }
        let library = session.library
        var routes: [String: Page] = [:]
        var nativeEntries: [SettingsSearchEntry] = []
        func add(_ page: Page, _ ids: [String]) {
            for id in ids { routes[id] = page }
        }
        func addRatings(_ page: Page, prefix: String, section: SettingsSearchPage) {
            add(page, ["\(prefix)-rating-count", "\(prefix)-rating-sources"])
            nativeEntries.append(.init("\(prefix)-rating-sources", page: section, title: "Rating sources & order",
                                       keywords: "review scores priority reorder"))
            for source in RatingSource.allCases {
                let id = "\(prefix)-rating-source-\(source.rawValue)"
                routes[id] = page
                nativeEntries.append(.init(id, page: section, title: source.macSettingsLabel,
                                           keywords: "review scores rating sources enable disable critics community"))
            }
        }
        add(.appearance, ["theme", "plozz-logo", "gradient-backgrounds", "progress-bars", "card-labels",
                          "detail-ratings", "detail-logo-size", "detail-text-size", "detail-age", "content-ratings",
                          "hide-ratings", "spoilers"])
        if viewer.detailPage.settings.showsHeaderRatings { addRatings(.appearance, prefix: "detail", section: .detail) }
        if viewer.spoilers.settings.isEnabled { add(.appearance, ["spoiler-treatment"]) }
        add(.appearance, Self.captions.map { "card-label-view-\($0.rawValue)" })
        add(.playback, ["skip-backward", "skip-forward", "auto-hide-controls", "audio-language", PlayerOptionalTab.chapters.macSearchID])
        if viewer.playback.settings.controlsAutoHide != .never { add(.playback, ["auto-hide-delay"]) }
        add(.subtitles, ["subtitle-size", "subtitle-font", "subtitle-color", "style-weight", "style-text-opacity",
                         "window-enabled", "dual-placement", "dual-gap", "dual-distinct"])
        if viewer.subtitles.style.background.isEnabled {
            add(.subtitles, ["window-color", "window-opacity", "window-corners", "window-padding-x", "window-padding-y"])
        }
        if viewer.subtitles.style.secondary?.differentiate == true {
            add(.subtitles, ["dual-size", "dual-color"])
        }
        if let library, library.active, library.profileID == viewer.profileID {
            add(.subtitles, ["subtitle-remember"])
            add(.appearance, ["mac-related"])
            nativeEntries.append(.init("mac-related", page: .detail, title: "Related titles",
                                       keywords: "recommendations similar movies shows anime TMDB AniList",
                                       preferredQueries: ["related titles"]))
            add(.playback, ["resume-rewind", "autoplay-next-episode", "autoplay-next-playlist", "identify-songs", "remember-audio"])
            add(.playback, PlayerOptionalTab.allCases.map(\.macSearchID))
            if library.supportsVersionSelection || library.additional.contains(where: \.supportsVersionSelection) {
                add(.playback, ["version-selection", "remember-series-version"])
            }
            if !library.liveTVAccounts.isEmpty {
                add(.playback, ["live-buffer"])
                add(.subtitles, ["live-subtitle-style"])
            }
            add(.home, ["home-row-arrangement", "continue-artwork-layout", "continue-playback-details",
                        "continue-labels", "continue-action", "hero-enabled"])
            if library.home.isGlobalRowEnabled(.continueWatching),
               library.homeLibraries.contains(where: { LibraryHomeRowKind.available(for: $0).contains(.nextUp) }) {
                add(.home, ["continue-next-up"])
            }
            if library.hero.settings.isEnabled {
                add(.home, ["hero-items", "hero-hide-watched", "hero-ratings", "hero-auto-advance", "hero-logo-size", "hero-text-size"])
                if library.hero.settings.showsRatings {
                    add(.home, ["hero-age"])
                    addRatings(.home, prefix: "hero", section: .heroRatings)
                }
                if library.hero.settings.autoAdvance { add(.home, ["hero-advance-seconds"]) }
                add(.home, library.macFeaturedSources.map { "hero-source-\($0.rawValue)" })
                if library.hero.settings.isEnabled(.randomFromLibrary), !library.heroLibraries.isEmpty {
                    add(.home, ["hero-all-libraries"])
                }
            }
            if session.roster.first?.parentalPIN == nil,
               ([library] + library.additional).contains(where: { !$0.accountLibraries.isEmpty }) {
                add(.libraries, ["profile-library-inclusion"])
            }
        }
        let titles: [String: LocalizedStringResource] = [
            "card-labels": "Card labels", "skip-backward": "Skip back", "skip-forward": "Skip forward",
            "spoiler-treatment": "Episode artwork",
            "spoilers": "Hide spoilers for unwatched episodes",
            "hero-enabled": "Show featured titles", "hero-hide-watched": "Hide watched titles",
            "hero-items": "Maximum titles", "hero-advance-seconds": "Change every",
            "home-row-arrangement": "Customize Home", "continue-action": "When selected",
            "profile-library-inclusion": "Media libraries", "window-enabled": "Show background",
            "dual-distinct": "Use a different size and color", "dual-size": "Relative size",
            "window-color": "Background color", "window-opacity": "Background opacity",
            "window-padding-x": "Horizontal padding", "window-padding-y": "Vertical padding"
        ]
        pages = routes
        entries = (SettingsSearchCatalog.entries + nativeEntries).compactMap { entry in
            guard routes[entry.id] != nil, entry.platform == nil, !(profile.isKids && entry.requiresAdultProfile),
                  !entry.page.requiresParentalAuthorization || (!profile.isKids && !session.needsUnlock) else { return nil }
            guard let title = titles[entry.id] else { return entry }
            return SettingsSearchEntry(entry.id, page: entry.page, title: title, keywords: entry.keywords,
                                       minimumOSVersion: entry.minimumOSVersion, requiresAdultProfile: entry.requiresAdultProfile,
                                       anchorID: entry.anchorID, subtitlePage: entry.subtitlePage,
                                       preferredQueries: entry.preferredQueries)
        }
    }

    func location(for entry: SettingsSearchEntry) -> Text {
        guard let page = pages[entry.id] else { return Text(verbatim: "") }
        let section: LocalizedStringResource?
        switch entry.page {
        case .allScreens: section = "All screens"
        case .playerTabs: section = "Player tabs"
        case .continueWatching: section = "Continue Watching"
        case .heroContent: section = "Featured sources"
        case .hero, .heroRatings, .homeFiltering: section = "Featured titles"
        case .detail: section = "Movie & show details"
        case .cardLabels, .homeLabels: section = "Card labels"
        case .subtitleStyle:
            section = entry.subtitlePage == .dual ? "Secondary" : entry.subtitlePage == .background ? "Background" : "Text"
        default: section = nil
        }
        if let section { return Text("\(Text(page.title)) › \(Text(section))") }
        return Text(page.title)
    }
}

extension EnvironmentValues {
    @Entry var macSettingsTarget: String? = nil
}

private struct MacSettingAnchor: ViewModifier {
    let id: String
    @Environment(\.macSettingsTarget) private var target

    func body(content: Content) -> some View {
        content
            .overlay {
                if target == id {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.7), lineWidth: 1.5)
                        .padding(-5).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .id(id)
    }
}

extension View {
    func macSetting(_ id: String) -> some View {
        modifier(MacSettingAnchor(id: id))
    }
}

struct MacSettingsSearch<Destination: View>: View {
    let session: MacSession
    let close: () -> Void
    @ViewBuilder let destination: (MacPlaybackSettings.Page, SettingsSearchEntry) -> Destination
    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var selected: String?
    @State private var opened: String?

    var body: some View {
        let catalog = MacSettingsCatalog(session: session)
        if let opened, let entry = catalog.entries.first(where: { $0.id == opened }),
           let page = catalog.pages[opened] {
            VStack(spacing: 0) {
                HStack {
                    Button("Search results", systemImage: "chevron.backward") { self.opened = nil }
                        .keyboardShortcut("[", modifiers: .command)
                    Spacer()
                    Button("Done", action: close)
                }
                .overlay { Text(page.title).font(.headline) }
                .padding(.horizontal, 20).padding(.vertical, 10)
                Divider()
                ScrollViewReader { proxy in
                    destination(page, entry)
                        .environment(\.macSettingsTarget, entry.anchorID)
                        .onAppear { proxy.scrollTo(entry.anchorID, anchor: .center) }
                }
            }
            .onExitCommand { self.opened = nil }
        } else {
            MacSettingsMatches(catalog: catalog, index: SettingsSearchIndex(entries: catalog.entries, locale: locale),
                               query: $query, selected: $selected, close: close, reveal: reveal)
                .onAppear { opened = nil }
        }
    }

    private func reveal(_ entry: SettingsSearchEntry) {
        guard MacSettingsCatalog(session: session).entries.contains(entry) else { return }
        selected = entry.id
        opened = entry.id
    }
}

private struct MacSettingsMatches: View {
    let catalog: MacSettingsCatalog
    let index: SettingsSearchIndex
    @Binding var query: String
    @Binding var selected: String?
    let close: () -> Void
    let reveal: (SettingsSearchEntry) -> Void
    @Environment(\.locale) private var locale
    @State private var hovered: String?

    var body: some View {
        let results = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ["theme", "card-labels", "resume-rewind", "subtitle-size"].compactMap { id in
                catalog.entries.first { $0.id == id }
            }
            : index.results(for: query)
        let active = results.first(where: { $0.id == selected }) ?? results.first
        VStack(spacing: 0) {
            HStack {
                MacSettingsField(query: $query, move: { step in
                    guard let active, let index = results.firstIndex(of: active) else { return }
                    selected = results[min(max(0, index + step), results.count - 1)].id
                }, open: { if let active { reveal(active) } }, close: close)
                .frame(height: 25)
                Button("Cancel", action: close)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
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
        .onChange(of: query) { selected = nil }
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

private struct MacSettingsField: NSViewRepresentable {
    @Binding var query: String
    let move: (Int) -> Void
    let open: () -> Void
    let close: () -> Void

    final class Field: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: MacSettingsField
        init(_ parent: MacSettingsField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { parent.query = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.open()
            case #selector(NSResponder.cancelOperation(_:)): parent.close()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.placeholderString = String(localized: "Search settings")
        field.setAccessibilityLabel(field.placeholderString)
        field.delegate = context.coordinator
        field.recentsAutosaveName = nil
        field.maximumRecents = 0
        field.stringValue = query
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != query { field.stringValue = query }
    }
}
#endif
