#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacContinueWatchingSettings: View {
    let library: MacLibrary
    let home: HomeLibraryVisibilityModel
    let cards: CardStyleSettingsModel

    init(library: MacLibrary) {
        self.init(library: library, home: library.home, cards: library.cards)
    }

    init(library: MacLibrary, home: HomeLibraryVisibilityModel, cards: CardStyleSettingsModel) {
        self.library = library
        self.home = home
        self.cards = cards
    }

    var body: some View {
        MacContinueWatchingArtworkChoices(home: home, captions: cards.captions)
            .macSetting("continue-artwork-layout")
        Picker("Playback details", selection: Binding(
            get: { home.continueWatchingPlaybackDetails }, set: home.setContinueWatchingPlaybackDetails
        )) {
            ForEach(ContinueWatchingPlaybackDetails.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .accessibilityIdentifier("continue-watching-playback-details")
        .macSetting("continue-playback-details")
        Picker("Labels", selection: Binding(
            get: { cards.captions.customization(in: .continueWatching) },
            set: { cards.captions.setOverride($0, for: .continueWatching) }
        )) {
            ForEach(CardCaptionView.continueWatching.customizationChoices) { choice in
                Text(choice == .automatic ? LocalizedStringResource("Use default") : choice.displayName).tag(choice)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("card-label-view-\(CardCaptionView.continueWatching.rawValue)")
        .macSetting("continue-labels")
        if library.homeLibraries.contains(where: { LibraryHomeRowKind.available(for: $0).contains(.nextUp) }) {
            let enabled = home.isGlobalRowEnabled(.continueWatching)
            Toggle(isOn: Binding(
                get: { home.visibility.mergeNextUpIntoContinueWatching }, set: home.setMergeNextUpIntoContinueWatching
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Include Next Up")
                    if !enabled {
                        Text("Add Continue Watching to Home to include Next Up.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(MacSettingsSwitchStyle())
            .disabled(!enabled)
            .accessibilityIdentifier("home-merge-next-up")
            .macSetting("continue-next-up")
        }
        Picker("When selecting an item", selection: Binding(
            get: { home.continueWatchingAction }, set: home.setContinueWatchingAction
        )) {
            ForEach(ContinueWatchingAction.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .accessibilityIdentifier("continue-watching-action")
        .macSetting("continue-action")
    }
}

private struct MacContinueWatchingArtworkChoices: View {
    @Bindable var home: HomeLibraryVisibilityModel
    let captions: CardCaptionSettings

    var body: some View {
        MacPreviewPicker(options: ContinueWatchingArtworkStyle.allCases, selection: $home.continueWatchingArtworkStyle,
                         title: \.displayName, identifier: "continue-watching-style", detail: \.detail) { style in
            MacResumeArtworkPreview(style: style, details: home.continueWatchingPlaybackDetails,
                                    showsCaption: style.showsCaptions(settings: captions))
        }
        .accessibilityLabel("Artwork")
    }
}

private struct MacResumeArtworkPreview: View {
    let style: ContinueWatchingArtworkStyle
    let details: ContinueWatchingPlaybackDetails
    let showsCaption: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ContinueWatchingPreview(
            style: style, cornerRadius: CardGeometry.contentRadius, playbackDetails: details,
            showsCaptions: showsCaption, reduceTransparency: reduceTransparency,
            sizeForStyle: { option in
                let height: CGFloat = 160
                return CGSize(width: height * option.macCardAspect, height: height)
            }
        ) { width, height, scale in
            MacResumeIndicators(style: style, details: details, item: Self.sample, showsCaption: showsCaption)
                .environment(\.colorScheme, .dark)
                .frame(width: width / scale, height: height / scale)
                .scaleEffect(scale)
                .frame(width: width, height: height)
        }
        .frame(height: 115)
    }

    private static let sample = MediaItem(id: "continue-watching-preview", title: "", kind: .movie,
                                          runtime: 3600, resumePosition: 1800)
}
#endif
