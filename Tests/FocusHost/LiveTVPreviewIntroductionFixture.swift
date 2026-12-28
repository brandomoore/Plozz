import CoreModels
import CoreUI
@testable import FeatureLiveTV
import FeatureLiveTVCore
import SwiftUI
import UIKit
@testable import AppShell

struct LiveTVPreviewIntroductionFixture: View {
    @State private var previewStarted = false
    @State private var preferences = PreviewIntroductionPreferences()
    @State private var playbackID: UUID?
    @State private var nativeSelection = NavigationRailDestination.liveTV
    @State private var nativeHandoff = NavigationDestinationFocusHandoff()
    @State private var chrome = NavigationChromeModel()
    @State private var settings: LiveTVViewSettings
    @State private var refreshProvider = PreviewRefreshProvider()
    @State private var profiles: ProfilesModel
    private let store: LiveTVViewSettingsStore
    private let profileID: String
    private let namespace: String
    private let approval: LiveTVSourceApprovalContext

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let suite = String(arguments.first { $0.hasPrefix("--preview-suite=") }!
            .dropFirst("--preview-suite=".count))
        let defaults = UserDefaults(suiteName: suite)!
        if arguments.contains("--reset-preview-choice") { defaults.removePersistentDomain(forName: suite) }
        _profiles = State(initialValue: ProfilesModel(store: ProfileStore(defaults: defaults)))
        let profile = arguments.contains("--second-preview-profile") ? "second" : ProfileStore.defaultProfileID
        let store = LiveTVViewSettingsStore(
            defaults: defaults, namespace: profile == ProfileStore.defaultProfileID ? nil : profile
        )
        var browsing = store.load()
        let changesStartView = arguments.contains("--change-live-tv-start-view")
        browsing.startsWithCategories = changesStartView
        if changesStartView { browsing.chooseAutoPreview(false) }
        store.save(browsing)
        if arguments.contains("--preview-refresh-catalog") {
            var selected = store.load()
            selected.chooseAutoPreview(false)
            store.save(selected)
        }
        self.store = store
        profileID = profile
        approval = LiveTVSourceApprovalContext(
            profile: Profile(id: profile, name: "Fixture"), parentalPIN: nil,
            activeAccountIDs: arguments.contains("--preview-refresh-catalog") ? ["refresh-account"] : []
        )
        namespace = suite + "." + profile
        _settings = State(initialValue: store.load())
    }

    @ViewBuilder
    var body: some View {
        if usesNativeNavigation {
            nativeNavigation
                .tvNavigationExitProtection(isEnabled: true)
                .environment(\.layoutDirection, ProcessInfo.processInfo.arguments.contains("--preview-rtl")
                    ? .rightToLeft : .leftToRight)
                .onDisappear { nativeHandoff.cancel() }
        } else {
            liveTV
        }
    }

    private var usesNativeTopBar: Bool {
        ProcessInfo.processInfo.arguments.contains("--preview-native-top-bar")
    }

    private var usesNativeNavigation: Bool {
        usesNativeTopBar || ProcessInfo.processInfo.arguments.contains("--preview-native-sidebar")
    }

    @ViewBuilder private var nativeNavigation: some View {
        if usesNativeTopBar {
            TopBarNavigation(
                destinations: [.home, .liveTV, .search],
                selection: $nativeSelection, preventsAccidentalExit: true,
                content: { destination, _ in AnyView(nativeContent(for: destination)) },
                label: { destination in
                    switch destination {
                    case .home: AnyView(Label("Home", systemImage: "house"))
                    case .liveTV: AnyView(Label("Live TV", systemImage: "tv"))
                    default: AnyView(Label("Search", systemImage: "magnifyingglass"))
                    }
                },
                profile: Profile(id: profileID, name: "Fixture"),
                onOpenProfileSwitcher: {},
                chrome: chrome
            )
        } else {
            NativeSidebarNavigation(
                selection: nativeSelection, handoff: nativeHandoff,
                content: nativeTabs.tabViewStyle(.sidebarAdaptable)
            )
        }
    }

    private var nativeTabs: some View {
        TabView(selection: Binding(get: { nativeSelection }, set: { destination in
            if destination != nativeSelection { nativeHandoff.begin(destination) }
            nativeSelection = destination
        })) {
            ForEach(nativeDestinations, id: \.destination) { entry in
                Tab(value: entry.destination) {
                    AnyView(NativeSidebarFocusDestination(
                        destination: entry.destination, selection: nativeSelection,
                        handoff: nativeHandoff,
                        content: nativeContent(for: entry.destination)
                    ).tvNavigationExitProtectionContent())
                } label: {
                    AnyView(Label(entry.title, systemImage: entry.symbol))
                }
            }
        }
    }

    private var nativeDestinations: [(destination: NavigationRailDestination, title: String, symbol: String)] {
        let entries: [(NavigationRailDestination, String, String)] = [
            (.library("profile"), "Fixture profile", "person.crop.circle"),
            (.home, "Home", "house"),
            (.liveTV, "Live TV", "tv"),
            (.search, "Search", "magnifyingglass"),
            (.allLibraries, "All Libraries", "rectangle.stack"),
            (.library("movies"), "Movies", "film"),
            (.library("shows"), "TV Shows", "tv"),
            (.settings, "Settings", "gearshape")
        ]
        return usesNativeTopBar ? entries.filter { [.home, .liveTV, .settings].contains($0.0) } : entries
    }

    @ViewBuilder
    private func nativeContent(for destination: NavigationRailDestination) -> some View {
        if destination == .liveTV {
            LiveTVNavigationContainer { liveTV }
        } else if ProcessInfo.processInfo.arguments.contains("--change-live-tv-start-view") {
            Button("Open to Guide") {
                var saved = store.load()
                saved.startsWithCategories = false
                store.save(saved)
            }
        } else {
            Button("Fixture destination") {}
        }
    }

    private var refreshCatalog: Bool {
        ProcessInfo.processInfo.arguments.contains("--preview-refresh-catalog")
    }

    private var liveTV: some View {
        LiveTVPrototypeView(
            isActive: !usesNativeNavigation || nativeSelection == .liveTV,
            usesNativeFullscreen: usesNativeNavigation,
            preferencesStore: preferences,
            viewSettingsStore: store,
            sourceStore: PreviewIntroductionSources(
                refreshCatalog: refreshCatalog,
                empty: ProcessInfo.processInfo.arguments.contains("--preview-empty-sources")
            ),
            serverProviderResolver: { account in
                guard refreshCatalog, account == "refresh-account" else { return nil }
                return LiveTVAuthorizedServerProvider(
                    accountID: account, authorizationID: "refresh-authorization",
                    kind: .iptv, provider: refreshProvider
                )
            },
            onExpandedChange: { expanded in
                if usesNativeTopBar && nativeSelection == .liveTV {
                    chrome.setStackDepth(expanded ? 1 : 0)
                }
            },
            sourceLoader: PreviewIntroductionLoader(),
            profileID: profileID,
            preferencesNamespace: namespace,
            sourceApprovalContext: { approval }
        ) { playback in
            let videoFixture = ProcessInfo.processInfo.arguments.contains("--preview-video-fixture")
            (videoFixture ? Color(red: 1, green: 0, blue: 1) : .black)
                .preference(key: LiveTVPreviewVideoKey.self, value: videoFixture ? playback.reportingID : nil)
                .onAppear { previewStarted = true }
                .onChange(of: playback.reportingID, initial: true) { _, id in playbackID = id }
        }
        .overlayPreferenceValue(PrototypeHeroBoundsKey.self) { anchors in
            GeometryReader { geometry in
                if let header = anchors["content"] {
                    let origin = geometry.frame(in: .global).minY
                    Text(verbatim: "\(geometry[header].minY + origin)")
                        .font(.caption2)
                        .accessibilityIdentifier("preview-browse-top-alignment")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing) {
                Text(verbatim: "\(settings.hasChosenAutoPreview ? (settings.autoPreview ? "chosen-on" : "chosen-off") : "unanswered"); playback=\(previewStarted)")
                    .accessibilityIdentifier("preview-fixture-status")
                NativeSidebarFocusVisits()
                Text(verbatim: playbackID?.uuidString ?? "none")
                    .accessibilityIdentifier("preview-playback-session")
            }
            .font(.caption2)
            .padding(12)
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveTVViewSettingsStore.didChange)) { _ in
            settings = store.load()
        }
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
        .environment(profiles)
        .environment(\.layoutDirection, ProcessInfo.processInfo.arguments.contains("--preview-rtl")
            ? .rightToLeft : .leftToRight)
    }
}

private struct NativeSidebarFocusVisits: View {
    @State private var count = 0

    var body: some View {
        // Diagnostics must not invalidate the TabView that owns the focus transition.
        Text(verbatim: "\(count)")
            .accessibilityIdentifier("preview-native-focus-visits")
            .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { notification in
                guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                    as? UIFocusUpdateContext else { return }
                // Guide cells cannot focus; only the native tab sidebar owns focusable cells.
                if context.nextFocusedItem is UICollectionViewCell { count += 1 }
            }
    }
}

private final class PreviewIntroductionPreferences: LiveTVPreferencesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var preferences: LiveTVPreferences

    init() {
        preferences = LiveTVPreferences(favoriteMultiviews: ProcessInfo.processInfo.arguments.contains("--preview-saved-multiviews") ? (1...8).map { index in
            LiveTVMultiviewFavorite(
                id: "fixture-\(index)",
                name: index == 2 ? "Weekend sports and international highlights" : "Saved Multiview \(index)",
                channelIDs: ["channels-1", "channels-2"], layout: .sideBySide
            )
        } : [])
    }
    func load() throws -> LiveTVPreferences { lock.withLock { preferences } }
    func save(_ preferences: LiveTVPreferences) throws { lock.withLock { self.preferences = preferences } }
}

private struct PreviewIntroductionSources: LiveTVSourcesStoring {
    var refreshCatalog = false
    var empty = false

    func load() throws -> LiveTVSourcesConfiguration {
        if empty { return LiveTVSourcesConfiguration() }
        if refreshCatalog {
            return LiveTVSourcesConfiguration(servers: [
                LiveTVServerSource(id: "refresh-server", name: "Refresh fixture", accountID: "refresh-account")
            ])
        }
        return LiveTVSourcesConfiguration(playlists: [
            LiveTVPlaylistSource(
                id: "preview-fixture", name: "Fixture",
                playlistURL: URL(string: "https://fixture.invalid/list.m3u")!
            )
        ])
    }

    func save(_ configuration: LiveTVSourcesConfiguration) throws {}
}

private actor PreviewRefreshProvider: ServerLiveTVProviding {
    private var refreshed = false

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        ServerLiveTVAvailability(
            status: refreshed ? .available : .noChannels,
            channelCount: refreshed ? 1 : 0, supportsGuide: false
        )
    }

    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        refreshed = true
        return try await liveTVAvailability()
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        refreshed ? [ServerLiveTVChannel(id: "refreshed", name: "Refreshed fixture channel")] : []
    }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        throw LiveTVSourceImportError.invalidGuide
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw LiveTVSourceImportError.invalidPlaylist
    }
}

private struct PreviewIntroductionLoader: LiveTVSourceLoading {
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        try LiveTVPlaylistParser(baseURL: url).parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="first" group-title="Entertainment & Lifestyle",Fixture channel one
        https://fixture.invalid/one.m3u8
        #EXTINF:-1 tvg-id="second" group-title="United Kingdom & Ireland",Fixture channel two
        https://fixture.invalid/two.m3u8
        """)
    }
    func loadGuide(
        from url: URL, channels: [LiveTVPrototypeChannel], now: Date
    ) async throws -> LiveTVGuideImport {
        throw LiveTVSourceImportError.invalidGuide
    }
}
