#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

/// Only the active profile's video libraries contribute choices. A live-only
/// IPTV account must not look like a movie library while discovery is pending.
public struct CinemaPreviewSettingsSupport: Equatable, Sendable {
    let hasPlexMovies: Bool
    let hasEpisodeServer: Bool
    let trailerLibraries: [AggregatedLibrary]
    var hasServer: Bool { hasPlexMovies || hasEpisodeServer }

    public init?(
        isKids: Bool, accounts: [Account], libraries: LoadState<[AggregatedLibrary]>, disabledLibraryKeys: Set<String>
    ) {
        guard !isKids, libraries != .empty else { return nil }
        let inventory = Dictionary(grouping: libraries.value ?? [], by: \.accountID)
        var hasVideo = false
        var plexMovies = false
        var episodeServer = false
        var choices: [AggregatedLibrary] = []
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
    }

    func isEnabled(_ settings: CinemaPreviewSettings) -> Bool {
        settings.isEnabled && (settings.source != .server || hasEpisodeServer
            || (hasPlexMovies && settings.playBefore != .episodes))
    }

    func showsTrailerCount(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source != .server || (hasPlexMovies && settings.playBefore != .episodes)
    }

    func showsWatchedFilters(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source != .server || hasEpisodeServer || settings.trailerCount > 0
    }

    /// Switching accounts must not silently opt a server-only viewer into Plozz trailers.
    /// Resolve unsupported choices only on an explicit enable or source change.
    func enabling(_ settings: CinemaPreviewSettings, from source: CinemaPreviewSettings.Source) -> CinemaPreviewSettings {
        var result = settings
        result.source = hasServer ? source : .plozz
        if result.source == .server && !hasEpisodeServer { result.playBefore = .movies }
        if result.source != .server, result.libraries.order.isEmpty, trailerLibraries.count > 1 {
            result.libraries.order = trailerLibraries.map(\.key)
        }
        result.isEnabled = true
        return result
    }
}

public struct CinemaPreviewSettingsLabel: View {
    private let enabled: Bool

    public init(settings: CinemaPreviewSettings, support: CinemaPreviewSettingsSupport) {
        enabled = support.isEnabled(settings)
    }

    public var body: some View {
        SettingsDisclosureLabel {
            Text(PlaybackFormSection.cinemaPreviews.title)
        } value: {
            if enabled { Text("On") } else { Text("Off") }
        }
    }
}

public struct CinemaPreviewSettingsPage: View {
    @Bindable private var model: PlaybackSettingsModel
    private let support: () -> CinemaPreviewSettingsSupport?

    public init(model: PlaybackSettingsModel, support: @escaping () -> CinemaPreviewSettingsSupport?) {
        self.model = model
        self.support = support
    }

    public var body: some View {
        if let support = support() {
            CinemaPreviewSettingsControl(settings: $model.settings.cinemaPreviews, support: support)
        } else {
            GroupedSettingsPage(title: PlaybackFormSection.cinemaPreviews.title, backIdentifier: "cinema-previews-back") {
                Text("No video libraries available.").settingsHelperText()
            }
        }
    }
}

struct CinemaPreviewSettingsControl: View {
    @Binding private var settings: CinemaPreviewSettings
    private let support: CinemaPreviewSettingsSupport
    @State private var isLifting = false

    init(settings: Binding<CinemaPreviewSettings>, support: CinemaPreviewSettingsSupport) {
        _settings = settings
        self.support = support
    }

    public var body: some View {
        GroupedSettingsPage(title: PlaybackFormSection.cinemaPreviews.title, backIdentifier: "cinema-previews-back") {
            SettingsSectionGroup { controls }
                .disabled(isLifting)
            if support.isEnabled(settings), settings.source != .server {
                libraryList
            }
        }
    }

    @ViewBuilder private var libraryList: some View {
        let available = support.trailerLibraries.map(\.key)
        let sections = settings.libraries.sections(available: available)
        if available.count > 1 || !sections.disabled.isEmpty {
            let rows = NavigationLibrariesDetailView.rowsByKey(visible: support.trailerLibraries)
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
                Text("Trailer libraries").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Plozz picks trailers from these libraries in order.").settingsHelperText()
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
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Toggle(isOn: Binding(
            get: { support.isEnabled(settings) },
            set: { enabled in
                if enabled { settings = support.enabling(settings, from: settings.source) }
                else { settings.isEnabled = false }
            }
        )) {
            Text("Play trailers")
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
            if settings.source != .server || support.hasEpisodeServer {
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
        }
    }

    private var sourceNote: LocalizedStringResource {
        switch settings.source {
        case .automatic: "If the server has no trailers or pre-rolls, Plozz picks trailers from your libraries."
        case .server: "Only play trailers and pre-rolls from the server you’re watching."
        case .plozz: "Plozz picks movie trailers from your libraries instead of using server pre-rolls."
        }
    }

    private var countNote: LocalizedStringResource? {
        if settings.source == .server { return "Plex plays trailers before movies only." }
        guard settings.source == .automatic else { return nil }
        return support.hasPlexMovies && settings.playBefore != .episodes
            ? "Applies to Plex movies and Plozz picks." : "Applies to Plozz picks only."
    }

    private func sourceLabel(_ source: CinemaPreviewSettings.Source) -> Text {
        switch source {
        case .automatic: Text("Automatic")
        case .server: Text("Server only")
        case .plozz: Text(verbatim: "Plozz")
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
