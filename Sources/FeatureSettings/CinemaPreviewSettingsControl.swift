#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

/// Only the active profile's video libraries contribute choices. A live-only
/// IPTV account must not look like a movie library while discovery is pending.
public struct CinemaPreviewSettingsSupport: Equatable, Sendable {
    let hasPlexMovies: Bool
    let hasEpisodeServer: Bool
    var hasServer: Bool { hasPlexMovies || hasEpisodeServer }
    static let plozzNote: LocalizedStringResource = "Plozz picks trailers for movies in your libraries."
    var implicitSourceNote: LocalizedStringResource? { hasServer ? nil : Self.plozzNote }

    public init?(
        isKids: Bool, accounts: [Account], libraries: LoadState<[AggregatedLibrary]>, disabledLibraryKeys: Set<String>
    ) {
        guard !isKids, libraries != .empty else { return nil }
        let inventory = Dictionary(grouping: libraries.value ?? [], by: \.accountID)
        var hasVideo = false
        var plexMovies = false
        var episodeServer = false
        for account in accounts {
            let provider = account.server.provider
            guard provider != .subsonic else { continue }
            let video = inventory[account.id]?.filter {
                !$0.library.isMusic && !$0.library.isServerCollectionDirectory && !disabledLibraryKeys.contains($0.key)
            }
            if let video {
                guard !video.isEmpty else { continue }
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
    }

    func isEnabled(_ settings: CinemaPreviewSettings) -> Bool {
        settings.isEnabled && (settings.source == .plozz || hasEpisodeServer
            || (hasPlexMovies && settings.playBefore != .episodes))
    }

    func showsTrailerCount(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source == .plozz || (hasPlexMovies && settings.playBefore != .episodes)
    }

    func showsWatchedFilters(_ settings: CinemaPreviewSettings) -> Bool {
        settings.source == .plozz || hasEpisodeServer || settings.trailerCount > 0
    }

    /// Switching accounts must not silently opt a server-only viewer into Plozz trailers.
    /// Resolve unsupported choices only on an explicit enable or source change.
    func enabling(_ settings: CinemaPreviewSettings, from source: CinemaPreviewSettings.Source) -> CinemaPreviewSettings {
        var result = settings
        result.source = hasServer ? source : .plozz
        if result.source == .server && !hasEpisodeServer { result.playBefore = .movies }
        result.isEnabled = true
        return result
    }
}

public struct CinemaPreviewSettingsControl: View {
    @Binding private var settings: CinemaPreviewSettings
    private let support: CinemaPreviewSettingsSupport

    public init(settings: Binding<CinemaPreviewSettings>, support: CinemaPreviewSettingsSupport) {
        _settings = settings
        self.support = support
    }

    public var body: some View {
        #if os(tvOS)
        SettingsControlRows { controls }
        #else
        SettingsSectionGroup {
            controls
        } footer: {
            if let note = support.implicitSourceNote { Text(note) }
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
            Text(PlaybackFormSection.cinemaPreviews.title)
        }
        .accessibilityIdentifier("cinema-previews")
        .settingsSearchAnchor("cinema-previews")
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
            if settings.source == .plozz || support.hasEpisodeServer {
                SettingsMenuRow(title: "Play before", value: Text(settings.playBefore.title)) {
                    Picker("Play before", selection: $settings.playBefore) {
                        ForEach(CinemaPreviewSettings.PlayBefore.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                .accessibilityIdentifier("cinema-previews-before")
            }
            if support.showsTrailerCount(settings) {
                let title: LocalizedStringResource = settings.source == .server ? "Plex trailers" : "Trailers"
                SettingsMenuRow(title: title, value: countLabel(settings.trailerCount)) {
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
        if settings.source == .plozz { return CinemaPreviewSettingsSupport.plozzNote }
        if support.hasPlexMovies { return "Plex trailers and intros play before movies only." }
        return "Your server chooses the trailers and intros."
    }

    private func sourceLabel(_ source: CinemaPreviewSettings.Source) -> Text {
        switch source {
        case .server: Text("Server")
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
