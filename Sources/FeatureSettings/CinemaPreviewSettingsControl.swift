#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public extension EnvironmentValues {
    @Entry var cinemaPreviewSupport: CinemaPreviewSettingsSupport? = nil
}

/// Only the active profile's video libraries contribute choices. A live-only
/// IPTV account must not look like a movie library while discovery is pending.
public struct CinemaPreviewSettingsSupport: Sendable {
    let hasPlexMovies: Bool
    let hasEpisodeServer: Bool
    let trailerLibraries: [AggregatedLibrary]
    let trailerFolders: [AggregatedLibrary]
    let folderAccounts: [String: ResolvedAccount]
    var hasServer: Bool { hasPlexMovies || hasEpisodeServer }

    public init?(
        isKids: Bool, accounts: [Account], libraries: LoadState<[AggregatedLibrary]>, disabledLibraryKeys: Set<String>,
        resolvedAccounts: [ResolvedAccount] = []
    ) {
        guard !isKids, libraries != .empty else { return nil }
        let inventory = Dictionary(grouping: libraries.value ?? [], by: \.accountID)
        var hasVideo = false
        var plexMovies = false
        var episodeServer = false
        var choices: [AggregatedLibrary] = []
        var folders: [AggregatedLibrary] = []
        var sources: [String: ResolvedAccount] = [:]
        for account in accounts {
            let provider = account.server.provider
            guard provider != .subsonic else { continue }
            let video = inventory[account.id]?.filter {
                !$0.library.isMusic && !$0.library.isServerCollectionDirectory && !disabledLibraryKeys.contains($0.key)
            }
            if let video {
                guard !video.isEmpty else { continue }
                choices += video.filter {
                    $0.providerKind == provider && CinemaPreviewSettings.offersTrailers($0.library, on: provider)
                }
                let resolved = resolvedAccounts.first {
                    $0.account.id == account.id && $0.provider.session.server.id == account.server.id
                        && $0.provider.session.userID == account.userID && $0.provider.kind == provider
                        && $0.provider.sharesLibraryInventoryAcrossProfiles
                }
                if provider != .mediaShare || !disabledLibraryKeys.contains(where: { $0.hasPrefix("\(account.id):") }) {
                    if let browser = resolved?.provider as? any MediaFileBrowsing, provider == .mediaShare {
                        folders.append(AggregatedLibrary(
                            accountID: account.id, accountName: account.userName, serverName: account.server.name,
                            providerKind: provider, library: browser.fileBrowserLibrary
                        ))
                    } else {
                        folders += video.filter {
                            $0.providerKind == provider && CinemaPreviewSettings.offersTrailerFolder($0.library, on: provider)
                        }
                    }
                    sources[account.id] = resolved
                }
            } else if provider == .iptv {
                continue
            }
            hasVideo = true
            if provider == .plex, video?.allSatisfy({ [.series, .season, .episode].contains($0.library.kind) }) != true {
                plexMovies = true
            }
            if provider.usesMediaBrowserAPI { episodeServer = true }
        }
        guard hasVideo else { return nil }
        hasPlexMovies = plexMovies
        hasEpisodeServer = episodeServer
        trailerLibraries = choices
        trailerFolders = folders
        folderAccounts = sources
    }

    func isEnabled(_ settings: CinemaPreviewSettings) -> Bool {
        settings.isEnabled && ((settings.source != .server && settings.source != .discover) || hasEpisodeServer
            || (hasPlexMovies && settings.playBefore != .episodes))
    }

    func showsTrailerCount(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source != .server || (hasPlexMovies && settings.playBefore != .episodes)
    }

    func showsWatchedFilters(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source != .server || hasEpisodeServer || settings.trailerCount > 0
    }

    func showsLibraryEditor(_ settings: CinemaPreviewSettings) -> Bool {
        isEnabled(settings) && settings.source != .server && settings.source != .discover && (
            trailerLibraries.count > 1 || trailerLibraries.contains { settings.libraries.hidden.contains($0.key) }
        )
    }

    /// Switching accounts must not silently opt a server-only viewer into Plozz trailers.
    /// Resolve unsupported choices only on an explicit enable or source change.
    func enabling(_ settings: CinemaPreviewSettings, from source: CinemaPreviewSettings.Source) -> CinemaPreviewSettings {
        var result = settings
        result.source = hasServer || source == .automatic ? source : .plozz
        if (result.source == .server || result.source == .discover) && !hasEpisodeServer { result.playBefore = .movies }
        if result.source != .server, result.source != .discover, result.libraries.order.isEmpty, trailerLibraries.count > 1 {
            result.libraries.order = trailerLibraries.map(\.key)
        }
        result.isEnabled = true
        return result
    }
}

struct TrailerSettingsDisclosure: View {
    let title: LocalizedStringResource
    let detail: LocalizedStringResource
    var value: Text?

    var body: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xSmall) {
            SettingsDisclosureLabel { Text(title) } value: { value }
            Text(detail)
                .font(SettingsRowMetrics.helperFont)
                .settingsRowSecondary()
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
    }
}

struct CinemaPreviewSettingsPage: View {
    @Bindable var model: PlaybackSettingsModel
    @Environment(\.cinemaPreviewSupport) private var support

    var body: some View {
        GroupedSettingsPage(title: CinemaPreviewSettings.title, backIdentifier: "cinema-previews-back") {
            if let support {
                CinemaPreviewSettingsControl(settings: $model.settings.cinemaPreviews, support: support)
            } else {
                Text("No video libraries available.").settingsHelperText()
            }
        }
    }
}

struct CinemaPreviewLibrariesPage: View {
    @Binding var settings: CinemaPreviewSettings
    @Environment(\.cinemaPreviewSupport) private var support
    @State private var isLifting = false

    static var title: LocalizedStringResource { "Plozz trailer libraries" }

    var body: some View {
        GroupedSettingsPage(title: Self.title, backIdentifier: "cinema-previews-libraries-back") {
            if let support, !support.trailerLibraries.isEmpty {
                let available = support.trailerLibraries.map(\.key)
                let sections = settings.libraries.sections(available: available)
                let rows = NavigationLibrariesDetailView.rowsByKey(visible: support.trailerLibraries)
                LiftableReorderList(
                    sections: sections, disabledSectionTitle: "Disabled",
                    disabledPlaceholder: "Move a library here to exclude it.",
                    isLifting: $isLifting, requiredEnabled: sections.enabled.count == 1 ? Set(sections.enabled) : [],
                    visibilityActions: .enableDisable,
                    row: { key in
                        rows[key] ?? .init(title: support.trailerLibraries.first { $0.key == key }?.library.displayName ?? Text("Library"))
                    },
                    onChange: { settings.libraries.apply($0, available: available) }
                )
            } else {
                Text("No video libraries available.").settingsHelperText()
            }
        }
    }
}

private struct CinemaPreviewSettingsControl: View {
    @Binding var settings: CinemaPreviewSettings
    let support: CinemaPreviewSettingsSupport
    #if !os(tvOS)
    @State private var choosingFolder = false
    #endif

    var body: some View {
        SettingsSectionGroup { controls }
            #if !os(tvOS)
            .settingsPageDestination(isPresented: $choosingFolder) {
                TrailerFolderSources(selection: $settings.trailerFolder) { choosingFolder = false }
            }
            #endif
    }

    @ViewBuilder private var controls: some View {
        Toggle(isOn: Binding(
            get: { support.isEnabled(settings) },
            set: { enabled in
                if enabled { settings = support.enabling(settings, from: settings.source) }
                else { settings.isEnabled = false }
            }
        )) {
            if support.hasServer {
                Text("Play trailers & pre-rolls")
            } else {
                Text("Play trailers")
            }
        }
        .accessibilityIdentifier("cinema-previews-enabled")
        if support.isEnabled(settings) {
            if support.hasServer {
                SettingsMenuRow(title: "Source", value: sourceLabel(settings.source), subtitle: sourceNote) {
                    Picker("Source", selection: Binding(
                        get: { settings.source },
                        set: { settings = support.enabling(settings, from: $0) }
                    )) {
                        ForEach(CinemaPreviewSettings.Source.allCases, id: \.self) { sourceLabel($0).tag($0) }
                    }
                }
                .accessibilityIdentifier("cinema-previews-source")
                .accessibilityHint(Text(sourceNote))
            }
            if (settings.source != .server && settings.source != .discover) || support.hasEpisodeServer {
                SettingsMenuRow(title: "Play before", value: Text(settings.playBefore.title)) {
                    Picker("Play before", selection: $settings.playBefore) {
                        ForEach(CinemaPreviewSettings.PlayBefore.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                .accessibilityIdentifier("cinema-previews-before")
            }
            if support.showsTrailerCount(settings) {
                let title: LocalizedStringResource = settings.source == .server ? "Plex trailers" : "Trailers"
                SettingsMenuRow(title: title, value: countLabel(settings.trailerCount), subtitle: countNote) {
                    Picker(selection: $settings.trailerCount) {
                        ForEach(settings.source.trailerCounts, id: \.self) { countLabel($0).tag($0) }
                    } label: {
                        Text(title)
                    }
                }
                .accessibilityIdentifier("cinema-previews-count")
            }
            if support.showsWatchedFilters(settings) {
                Toggle("Hide watched movies", isOn: $settings.hideWatchedMovies)
                Toggle("Hide watched trailers", isOn: $settings.hideWatchedTrailers)
            }
            if settings.source != .server, settings.source != .discover {
                if support.trailerFolders.isEmpty && settings.trailerFolder == nil {
                    Text("To use your own trailer folder, connect a network share.")
                        .settingsHelperText()
                } else {
                    folderPicker
                }
            }
            if support.showsLibraryEditor(settings) {
                SettingsPageLink {
                    CinemaPreviewLibrariesPage(settings: $settings)
                } label: {
                    TrailerSettingsDisclosure(
                        title: CinemaPreviewLibrariesPage.title,
                        detail: "Choose which libraries Plozz uses and in what order."
                    )
                }
                .settingsActionRow()
                .accessibilityIdentifier("cinema-previews-libraries")
            }
        }
    }

    @ViewBuilder private var folderPicker: some View {
        let label = SettingsDisclosureLabel { Text("Trailer folder") } value: { folderLabel }
        #if os(tvOS)
        SettingsPageLink {
            TrailerFolderSources(selection: $settings.trailerFolder)
        } label: { label }
        .accessibilityIdentifier("cinema-previews-folder")
        #else
        Button {
            choosingFolder = true
        } label: { label }
        .settingsActionRow()
        .accessibilityIdentifier("cinema-previews-folder")
        #endif
    }

    private var folderLabel: Text {
        guard let folder = settings.trailerFolder else { return Text("None") }
        guard let root = support.trailerFolders.first(where: { $0.key == folder.libraryKey }) else { return Text("Unavailable") }
        return Text(verbatim: root.trailerPath(folder.path))
    }

    private var sourceNote: LocalizedStringResource {
        switch settings.source {
        case .automatic: "Prefer upcoming movies, then other trailers from your servers and libraries."
        case .server: "Play trailers and pre-rolls provided by your media server."
        case .plozz: "Play trailers from your selected folder and movie libraries."
        case .discover: "Play server trailers for movies outside your libraries. Requires a server that offers them."
        case .mixed: "Mix Discover trailers with trailers from your libraries."
        }
    }

    private var countNote: LocalizedStringResource? {
        if settings.source == .server { return "Plex plays trailers before movies only." }
        return nil
    }

    private func sourceLabel(_ source: CinemaPreviewSettings.Source) -> Text {
        switch source {
        case .automatic: Text("Automatic")
        case .server: Text("Server")
        case .plozz: Text("My Libraries")
        case .discover: Text("Discover")
        case .mixed: Text("Mixed")
        }
    }

    private func countLabel(_ count: Int) -> Text {
        count == 0 ? Text("Pre-roll only") : Text(count, format: .number)
    }
}

private extension CinemaPreviewSettings.PlayBefore {
    var title: LocalizedStringResource {
        switch self {
        case .movies: "Movies"
        case .episodes: "Episodes"
        case .both: "Both"
        }
    }
}
#endif
