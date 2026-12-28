#if os(macOS)
import CoreModels
import CoreNetworking
import MediaDownloads
import SharedRendering
import SwiftUI
import TrackerRuntime

@MainActor @Observable
final class MacOfflineMode {
    private let defaults: UserDefaults
    private(set) var enabled: Bool
    @ObservationIgnored private var change: Task<Void, Never>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = OfflineMode.shared.isAvailable && defaults.bool(forKey: OfflineMode.preferenceKey)
        OfflineMode.shared.setEnabled(enabled)
    }

    func set(_ value: Bool, sources: [MacDownloads]) {
        OfflineMode.shared.setEnabled(value)
        enabled = value
        defaults.set(value, forKey: OfflineMode.preferenceKey)
        for source in sources { source.invalidateRequests() }
        change = Task { [previous = change] in
            await previous?.value
            for source in sources { await source.modeChanged(offline: value) }
            if value, OfflineMode.shared.isEnabled { await OfflineNetworkSession.cancelRequests() }
        }
    }
}

struct MacDownloadObservers: View {
    let library: MacLibrary
    @Environment(MacSession.self) private var session

    var body: some View {
        ForEach(library.downloadSources, id: \.account.id) { source in
            Color.clear
                .task(id: session.switchingProfile) {
                    if !session.switchingProfile { await source.observe() }
                }
                .onChange(of: source.settings.policy) { source.applyPolicy() }
                .onChange(of: source.failure) { _, error in
                    if let error, source.available { session.failure = error; source.failure = nil }
                }
        }.allowsHitTesting(false)
    }
}

/// Only local provider values enter this split view. No server-backed details, artwork or search suggestions.
struct MacOfflineBrowser: View {
    let library: MacLibrary
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @State private var selection: Destination? = .home
    @State private var stack = UUID()
    @State private var path = NavigationPath()
    @State private var query = ""
    @State private var items: [MediaItem] = []
    @State private var sections: [String: [MediaLibrary]] = [:]
    @State private var failed = false

    private enum Destination: Hashable {
        case home, watchlist, downloads, library(String, String)
    }

    private struct Request: Equatable {
        let records: [[DownloadedMediaRecord]]
        let switching: Bool
        let history: UInt64
    }

    var body: some View {
        let sources = library.downloadSources
        let request = Request(records: sources.map(\.records), switching: session.switchingProfile,
                              history: library.playback.trackerWatchHistory.revision)
        let activation = stack
        let currentPath = Binding(get: { path }, set: { if stack == activation { path = $0 } })
        let page = Binding(get: { selection }, set: { destination in
            guard destination != selection else { return }
            path = NavigationPath()
            stack = UUID()
            selection = destination
        })
        NavigationSplitView {
            List(selection: page) {
                Label("Home", systemImage: "house").tag(Destination.home)
                if library.universal != nil { Label("Watchlist", systemImage: "bookmark").tag(Destination.watchlist) }
                Label("Downloads", systemImage: "arrow.down.circle").tag(Destination.downloads)
                ForEach(sources, id: \.account.id) { source in
                    Section {
                        ForEach(sections[source.account.id] ?? []) { section in
                            Label { section.displayName } icon: { Image(systemName: section.kind == .series ? "tv" : "film") }
                                .tag(Destination.library(source.account.id, section.id))
                        }
                    } header: { Text(verbatim: library.source(source.account.id)?.sourceName ?? source.account.server.name) }
                }
            }
            .macBrowseSidebar {
                VStack {
                    Label("Offline Mode", systemImage: "wifi.slash").font(.headline).foregroundStyle(palette.primaryText)
                    Button("Go Online") { session.setOfflineMode(false) }
                    if session.selectableProfiles.count > 1 { MacProfilePicker() }
                    SettingsLink()
                }.padding()
            }
            .macContentScheme()
        } detail: {
            if selection == .downloads, let source = sources.first {
                NavigationStack(path: currentPath) {
                    MacDownloadsView(downloads: source)
                }.environment(\.macBrowserPath, currentPath).id(activation).macContentScheme()
            } else if !session.switchingProfile {
                NavigationStack(path: currentPath) {
                    List {
                        MacPageHeader(pageTitle).listRow()
                        if selection == .home, query.isEmpty {
                            let continuing = visibleItems.filter { !$0.isPlayed && ($0.resumePosition ?? 0) > 0 }
                            if !continuing.isEmpty {
                                Section { rows(continuing) } header: {
                                    Text("Continue Watching").macRailHeading()
                                }.listRowInsets(MacPageLayout.listRowInsets)
                            }
                        }
                        Section { rows(visibleItems) } header: {
                            Text("Downloaded").macRailHeading()
                        }.listRowInsets(MacPageLayout.listRowInsets)
                    }
                    .listStyle(.plain)
                    .contentMargins(.horizontal, 0, for: .scrollContent)
                    .scrollContentBackground(.hidden)
                    .searchable(text: $query, prompt: "Search Downloads")
                    .navigationDestination(for: String.self) { id in
                        if let current = items.first(where: { $0.stablePresentationID == id }),
                           library.source(current.sourceAccountID)?.downloads?.available == true {
                            MacOfflineDetail(item: current)
                        } else {
                            ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
                        }
                    }
                    .overlay {
                        if failed { ContentUnavailableView("Couldn’t load downloads", systemImage: "exclamationmark.triangle") }
                        else if visibleItems.isEmpty { ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle") }
                    }
                }.id(activation).macContentScheme()
            }
        }
        .background {
            MacPageBackground()
            MacPageTransition(stack: stack, depth: path.count, motion: library.viewer.pageMotion)
            MacBrowseEscape(session: session, pop: {
                guard activation == stack, !path.isEmpty else { return false }
                path.removeLast()
                return true
            })
        }
        .task(id: session.downloadPresentationID) {
            guard !Task.isCancelled, session.offlineMode, let requested = session.claimDownloadPath(in: library) else { return }
            path = requested
            stack = UUID()
            selection = .downloads
        }
        .task(id: request) {
            guard !session.switchingProfile else { items = []; sections = [:]; return }
            var saved: [MediaItem] = []
            var libraries: [String: [MediaLibrary]] = [:]
            do {
                for source in sources where source.available {
                    saved += try await source.offline.latest(limit: .max)
                    libraries[source.account.id] = try await source.offline.libraries()
                }
                try Task.checkCancellation()
                guard session.library === library, session.offlineMode, !session.switchingProfile else { return }
                items = saved
                sections = libraries
                failed = false
            } catch {
                if !Task.isCancelled { items = []; sections = [:]; failed = true }
            }
        }
    }

    private var pageTitle: Text {
        switch selection {
        case .home: Text("Home")
        case .watchlist: Text("Watchlist")
        case .library(let account, let id):
            sections[account]?.first(where: { $0.id == id })?.displayName ?? Text("Downloads")
        case .downloads, nil: Text("Downloads")
        }
    }

    private var visibleItems: [MediaItem] {
        let allowed = Set(library.downloadSources.filter(\.available).map(\.account.id))
        return items.filter { item in
            guard let id = item.sourceAccountID, allowed.contains(id), let source = library.source(id) else { return false }
            if case .library(let accountID, let libraryID) = selection,
               item.sourceAccountID != accountID || item.libraryID != libraryID { return false }
            if selection == .watchlist, source.universal?.universalWatchlistMembership(item.watchlistSubject) != true { return false }
            return query.isEmpty || session.spoilers.title(for: item).localizedStandardContains(query)
                || item.parentTitle?.localizedStandardContains(query) == true
        }
    }

    private func rows(_ items: [MediaItem]) -> some View {
        ForEach(items, id: \.stablePresentationID) { item in
            NavigationLink(value: item.stablePresentationID) {
                VStack(alignment: .leading) {
                    Text(verbatim: session.spoilers.title(for: item)).font(.headline)
                    if let title = item.parentTitle {
                        Text(verbatim: [title, item.seasonEpisodeLabel].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                    }
                    if let progress = item.resumeProgressFraction {
                        ProgressView(value: progress).frame(maxWidth: 180)
                    }
                }
            }
        }
    }
}

struct MacOfflineDetail: View {
    let item: MediaItem
    var playDownload: ((_ restart: Bool) -> Void)?
    @Environment(MacSession.self) private var session
    @State private var selection: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let hidden = session.spoilers.shouldHideThumbnail(for: item)
                let fallback = item.kind == .episode ? item.seriesPosterURL : item.posterURL
                if let url = hidden && session.spoilers.mode == .placeholder ? fallback : item.backdropURL ?? fallback,
                   url.isFileURL {
                    Color.clear
                        .aspectRatio(url == fallback ? 2.0 / 3 : 16.0 / 9, contentMode: .fit)
                        .frame(maxHeight: 300)
                        .overlay {
                            MacPosterArtwork(candidates: [.remote(url)], maxPixels: 1040,
                                             blurred: hidden && session.spoilers.mode == .blur,
                                             symbol: .init(for: item), cornerRadius: CardGeometry.contentRadius)
                        }
                        .clipShape(CardGeometry.content)
                }
                MacPageHeading(title: Text(verbatim: session.spoilers.title(for: item)))
                if let title = item.parentTitle {
                    Text(verbatim: [title, item.seasonEpisodeLabel].compactMap { $0 }.joined(separator: " · ")).font(.headline)
                } else if let number = item.seasonEpisodeLabel {
                    Text(verbatim: number)
                }
                if item.versions.count > 1 {
                    Picker("Version", selection: $selection) {
                        ForEach(item.versions, id: \.id) { version in
                            if let name = version.name { Text(verbatim: name).tag(Optional(version.id)) }
                            else { Text("Original").tag(Optional(version.id)) }
                        }
                    }.onAppear { selection = item.versions.first?.id }
                } else if playDownload != nil, !session.spoilers.shouldHideText(for: item), let name = item.selectedVersion?.name {
                    Text(verbatim: name).foregroundStyle(.secondary)
                }
                let version = item.versions.first { $0.id == selection }
                HStack {
                    Button("Play", systemImage: "play.fill") { play(version, restart: false) }
                    if (item.resumePosition ?? 0) > 0 {
                        Button("Start Over") { play(version, restart: true) }
                    }
                }.macPageControl()
                if !session.spoilers.shouldHideText(for: item), let overview = item.overview {
                    Text(verbatim: overview)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, MacPageLayout.inset)
                .padding(.vertical, MacPageLayout.verticalInset)
        }
    }

    private func play(_ version: MediaVersion?, restart: Bool) {
        if let playDownload { playDownload(restart) }
        else { session.play(item, version: version, restart: restart) }
    }
}
#endif
