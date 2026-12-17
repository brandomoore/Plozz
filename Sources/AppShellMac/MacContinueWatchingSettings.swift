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
    @Environment(\.locale) private var locale

    var body: some View {
        GeometryReader { geometry in
            // Scale the whole card, including playback text, from its normal rail size.
            let width: CGFloat = style.layout == .portrait ? 170 : 272
            let height = width / style.macCardAspect
            let scale = min(geometry.size.width / width, (geometry.size.height - 13) / height)
            let artwork = switch style {
            case .logoAndArtwork: Self.landscape
            case .thumbnail: Self.thumbnail
            case .portraitPosters: Self.poster
            }
            VStack(alignment: .leading, spacing: 4) {
                MacResumeArtwork(style: style, details: details, item: Self.episode, showsCaption: showsCaption,
                                 image: artwork, logo: style == .logoAndArtwork ? Self.logo : nil,
                                 title: Self.wordmark.macString(locale: locale))
                    .frame(width: width, height: height)
                    .scaleEffect(scale)
                    .frame(width: width * scale, height: height * scale)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(.primary.opacity(0.4)).frame(width: width * scale * 0.58, height: 3)
                    Capsule().fill(.primary.opacity(0.2)).frame(width: width * scale * 0.34, height: 3)
                }
                .opacity(showsCaption ? 1 : 0)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: 115)
    }

    private static let wordmark = LocalizedStringResource("continueWatchingArtwork.logoPlaceholder", defaultValue: "LOGO")
    private static let episode = MediaItem(id: "continue-watching-preview", title: "",
                                           kind: .episode, seasonNumber: 1, episodeNumber: 2, runtime: 3600, resumePosition: 1500)

    private static let landscape = illustration("mountain.2.fill", sky: .indigo, horizon: .pink)
    private static let thumbnail = illustration("sailboat.fill", sky: .orange, horizon: .purple)
    private static let poster = illustration("tree.fill", sky: .teal, horizon: .indigo, portrait: true)
    private static let logo = render(
        Text(wordmark).font(.system(size: 40, weight: .black, design: .rounded)).tracking(4).foregroundStyle(.white)
    )

    private static func illustration(_ symbol: String, sky: Color, horizon: Color, portrait: Bool = false) -> CGImage? {
        render(
            ZStack {
                LinearGradient(colors: [sky, horizon], startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(.white.opacity(0.74)).frame(width: 78).offset(x: -26, y: -28)
                Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(.black.opacity(0.62))
                    .frame(height: portrait ? 164 : 110).offset(y: 24)
            }
            .frame(width: portrait ? 170 : 272, height: portrait ? 255 : 153).clipped()
        )
    }

    private static func render(_ content: some View) -> CGImage? {
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        return renderer.cgImage
    }
}
#endif
