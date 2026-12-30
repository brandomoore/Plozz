#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import CoreUI
import CoreModels
import MetadataKit

struct InfoPanelView: View {

    static var thumbHeight: CGFloat { PlayerCardMetrics.platformDefault.contentHeight }
    static var contentPadding: CGFloat { PlayerCardMetrics.platformDefault.contentPadding }
    static var cardHeight: CGFloat { PlayerCardMetrics.platformDefault.cardHeight }

    static func artworkReferences(
        for item: MediaItem, policy: ArtworkPresentationPolicy
    ) -> [ArtworkReference] {
        let policy = policy.forArea(.playback)
        var seen = Set<ArtworkReference>()
        return artworkPlacements(for: item).flatMap { policy.references(for: item, placement: $0) }
            .filter { seen.insert($0).inserted }
    }

    static func artworkPlacements(for item: MediaItem) -> [ArtworkPlacement] {
        item.kind == .episode
            ? [.detailBackdrop, .episodeThumbnail, .poster]
            : [.detailBackdrop, .poster]
    }

    static func artworkLookup(for item: MediaItem, router: ArtworkRouter = .shared, language: String = Locale.current.identifier) async -> URL? {
        let placements = artworkPlacements(for: item)
        return await ArtworkSession.artworkResolveLimiter.run {
            guard !Task.isCancelled else { return nil }
            return await router.artworkURL(for: item, placements: placements, language: language)
        }
    }

    @Environment(\.playerCardMetrics) private var metrics
    @Environment(\.playerControlForeground) private var foreground
    @Environment(\.playerUsesNativeGlass) private var nativeGlass
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    private var badgePalette: ThemePalette {
        #if os(iOS)
        nativeGlass ? .dark : palette
        #else
        palette
        #endif
    }

    private var badgeColorScheme: ColorScheme {
        #if os(iOS)
        nativeGlass ? .dark : colorScheme
        #else
        colorScheme
        #endif
    }

    let model: PlayerControlsModel
    let actions: PlayerOptionsActions
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    let onClose: () -> Void

    private func infoMetaLine(includingRelease: Bool) -> String {
        [
            model.infoCard.episodeTag,
            model.infoCard.runtimeLabel,
            includingRelease ? model.infoCard.releaseLabel : ""
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
    }

    var body: some View {
        let thumbRadius = PlozzTheme.Metrics.mediumMediaCornerRadius
        let contentPad = metrics.contentPadding

        return PlayerSongLayout(
            enabled: model.songRecognition.isAvailable, state: model.songRecognition.state, focus: $focus,
            onOptionsPresented: {
                model.isPanelOpen = $0
                model.controlBarActivity &+= 1
                if !$0 { actions.restoreInfoFocus() }
            }
        ) {
            Group {
                if metrics.showsThumbnail {
                    regularBody(thumbRadius: thumbRadius, thumbHeight: metrics.contentHeight)
                        .padding(contentPad)
                } else {
                    compactBody
                        .padding(contentPad)
                        .playerCardNaturalHeight(cap: metrics.cardHeight) {
                            compactNaturalBody.padding(contentPad)
                        }
                }
            }
            .modifier(PlayerCardHeight(metrics: metrics))
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(PanelGlassBackground(cornerRadius: metrics.panelCornerRadius, mediaGlass: true))
        }
    }

    private var compactBody: some View {
        compactStack {
            ViewThatFits(in: .vertical) {
                infoTextColumn
                ScrollView(.vertical, showsIndicators: false) { infoTextColumn }
            }
        }
    }

    private var compactNaturalBody: some View {
        compactStack { infoTextColumn }
    }

    private func compactStack<TextColumn: View>(
        @ViewBuilder textColumn: () -> TextColumn
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            textColumn()

            adaptiveMetaRow

            HStack(spacing: 10) {
                infoActionButton(
                    title: "Playback Info",
                    icon: "cpu",
                    prominent: model.diagnosticsEnabled,
                    slot: .infoStats
                ) {
                    model.diagnosticsEnabled.toggle()
                }

                Spacer(minLength: 12)

                infoActionButton(title: "Restart", icon: "arrow.counterclockwise", prominent: false, slot: .infoRestart) {
                    actions.restart()
                    onClose()
                }
                if model.infoCard.hasPreviousEpisode {
                    infoActionButton(title: "Previous", icon: "backward.end.fill", prominent: false, slot: .infoPrev) {
                        actions.playPreviousEpisode()
                    }
                }
                if model.infoCard.hasNextEpisode {
                    infoActionButton(title: "Next Episode", icon: "forward.end.fill", prominent: true, slot: .infoNext) {
                        actions.playNextEpisode()
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var infoTextColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.infoCard.headline.isEmpty ? "Now Playing" : model.infoCard.headline)
                .font(metrics.titleFont)
                .foregroundStyle(foreground)
                .fixedSize(horizontal: false, vertical: true)

            if !model.infoCard.overview.isEmpty {
                Text(model.infoCard.overview)
                    .font(metrics.bodyFont)
                    .foregroundStyle(foreground.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func metaRow(includingBadges: Bool, includingRelease: Bool = true) -> some View {
        let line = infoMetaLine(includingRelease: includingRelease)
        HStack(spacing: 10) {
            if !line.isEmpty {
                Text(line)
                    .font(metrics.captionFont)
                    .foregroundStyle(foreground.opacity(0.6))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if includingBadges, !model.infoCard.badges.isEmpty {
                MediaBadgeRow(badges: model.infoCard.badges)
                    .environment(\.themePalette, badgePalette)
                    .environment(\.colorScheme, badgeColorScheme)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var adaptiveMetaRow: some View {
        if model.infoCard.isTranscoding {
            VStack(alignment: .leading, spacing: 6) {
                metaRow(includingBadges: false, includingRelease: false)
                if model.infoCard.badges.isEmpty {
                    Text("Reading stream details…")
                        .font(metrics.captionFont).foregroundStyle(foreground.opacity(0.6))
                } else {
                    WrappingHStackLayout(spacing: 10 * metrics.badgeScale, lineSpacing: 6) {
                        Text("Transcoded")
                            .font(metrics.captionFont)
                            .foregroundStyle(foreground.opacity(0.6))
                        ForEach(model.infoCard.badges) { badge in
                            MediaBadgeChip(badge: badge)
                                .environment(\.themePalette, badgePalette)
                                .environment(\.colorScheme, badgeColorScheme)
                        }
                    }
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                metaRow(includingBadges: true)
                metaRow(includingBadges: false)
                metaRow(includingBadges: false, includingRelease: false)
            }
        }
    }

    private func regularBody(thumbRadius: CGFloat, thumbHeight: CGFloat) -> some View {
        HStack(alignment: .top, spacing: metrics.columnSpacing) {
            infoThumbnail(cornerRadius: thumbRadius, height: thumbHeight)

            VStack(alignment: .leading, spacing: 6) {
                Text(model.infoCard.headline.isEmpty ? "Now Playing" : model.infoCard.headline)
                    .font(metrics.titleFont)
                    .foregroundStyle(foreground)
                    .lineLimit(2)
                    .truncationMode(.tail)
                if !model.infoCard.overview.isEmpty {
                    Text(model.infoCard.overview)
                        .font(metrics.bodyFont)
                        .foregroundStyle(foreground.opacity(0.82))
                        .lineLimit(metrics.overviewLineLimit)
                        .truncationMode(.tail)
                        .padding(.top, 1)
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
                adaptiveMetaRow
            }
            .frame(maxWidth: metrics.textColumnMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: thumbHeight, alignment: .topLeading)
            .plozzFocusSection()

            VStack(alignment: .trailing, spacing: 0) {
                HStack(spacing: 12) {
                    infoActionButton(title: "Restart", icon: "arrow.counterclockwise", prominent: false, slot: .infoRestart) {
                        actions.restart()
                        onClose()   // focus restored centrally in onChange(of: openPanel)
                    }
                    if model.infoCard.hasPreviousEpisode {
                        infoActionButton(title: "Previous", icon: "backward.end.fill", prominent: false, slot: .infoPrev) {
                            actions.playPreviousEpisode()
                        }
                    }
                    if model.infoCard.hasNextEpisode {
                        infoActionButton(title: "Next Episode", icon: "forward.end.fill", prominent: true, slot: .infoNext) {
                            actions.playNextEpisode()
                        }
                    }
                }
                .plozzFocusSection()
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    infoActionButton(
                        title: "Playback Info",
                        icon: "cpu",
                        prominent: model.diagnosticsEnabled,
                        slot: .infoStats
                    ) {
                        model.diagnosticsEnabled.toggle()
                    }
                }
                .plozzFocusSection()
            }
            .frame(height: thumbHeight, alignment: .topTrailing)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func infoThumbnail(cornerRadius: CGFloat, height: CGFloat) -> some View {
        PlayerInfoArtwork(
            urls: model.infoCard.artworkURLs, item: model.infoCard.artworkItem,
            policy: model.artworkPolicy, cornerRadius: cornerRadius, height: height
        )
    }

    private func infoActionButton(
        title: LocalizedStringResource,
        icon: String,
        prominent: Bool,
        slot: PlayerControls.FocusSlot,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ActionLabel(title: title, icon: icon, font: metrics.actionFont)
        }
        #if os(iOS)
        .playerTouchPanelAction()
        .accessibilityAddTraits(prominent ? .isSelected : [])
        #else
        .buttonStyle(InfoActionButtonStyle(
            prominent: prominent,
            hPadding: metrics.actionHPadding,
            vPadding: metrics.actionVPadding
        ))
        #endif
        .accessibilityLabel(Text(title))
        .focused($focus, equals: slot)
    }

    private struct ActionLabel: View {
        let title: LocalizedStringResource
        let icon: String
        let font: Font
        @Environment(\.isFocused) private var isFocused
        @Environment(\.plozzPrefersFlatCompositing) private var flatCompositing

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: icon)
                if isFocused {
                    Text(title).fixedSize().transition(.identity)
                }
            }
            .font(font)
            .lineLimit(1)
            .animation(flatCompositing ? nil : .easeOut(duration: 0.2), value: isFocused)
        }
    }
}

private struct PlayerInfoArtwork: View {
    @Environment(\.playerControlForeground) private var foreground
    let urls: [URL]
    let item: MediaItem?
    let policy: ArtworkPresentationPolicy
    let cornerRadius: CGFloat
    let height: CGFloat
    @State private var policyRevision = 0

    var body: some View {
        let _ = policyRevision
        let policy = self.policy.forArea(.playback)
        let references = item.map { InfoPanelView.artworkReferences(for: $0, policy: policy) }
            ?? urls.map(ArtworkReference.remote)
        let fallback: (@Sendable () async -> URL?)? = item.map { item in
            { await InfoPanelView.artworkLookup(for: item, language: policy.artworkLanguage) }
        }
        Color.clear
            .frame(width: height * 16.0 / 9.0, height: height)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: PlayerSongArtworkBounds.self,
                        value: [.info: geometry.frame(in: .global)]
                    )
                }
            }
            .overlay {
                FallbackAsyncImage(
                    references: references,
                    variant: .landscapeCard, artworkPolicy: policy,
                    asyncFallbackURL: fallback, pinIdentity: item?.stablePresentationID
                ) {
                    Rectangle().fill(foreground.opacity(0.08))
                        .overlay(
                            Image(systemName: "photo")
                                .font(.system(size: 34, weight: .regular))
                                .foregroundStyle(foreground.opacity(0.28))
                        )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .plozzMediaEdge(cornerRadius: cornerRadius)
            .onReceive(NotificationCenter.default.publisher(for: .metadataProviderSettingsDidChange)
                .receive(on: DispatchQueue.main)) { _ in
                policyRevision &+= 1
            }
    }
}
#endif
