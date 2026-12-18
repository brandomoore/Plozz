#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public extension EnvironmentValues {
    @Entry var cinemaPreviewSupport: CinemaPreviewSettingsSupport? = nil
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

    var body: some View {
        SettingsSectionGroup { controls }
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

    private var sourceNote: LocalizedStringResource {
        switch settings.source {
        case .automatic: "If the server has no trailers or pre-rolls, Plozz picks trailers from your libraries."
        case .server: "Play trailers and pre-rolls provided by your media server."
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
