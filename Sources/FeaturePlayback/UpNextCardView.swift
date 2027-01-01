#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import CoreModels
import CoreUI

/// UIKit decides when the spoiler-filtered card may render alongside Skip Credits. Select advances
/// in place rather than seeking to the end.
struct UpNextCardView: View {
    let model: PlayerControlsModel
    let palette: ThemePalette
    let onPlayNext: () -> Void
    let onDismiss: (PlaybackOverlayDestination) -> Void
    let onPlayPause: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focused: Bool
    /// Match artwork to the Dynamic Type text height, with a nonzero first frame before
    /// measurement.
    @State private var mediaHeight: CGFloat = 92

    // MARK: Metrics

    static var artRadius: CGFloat { PlozzTheme.Metrics.mediumMediaCornerRadius }

    static var surfaceRadius: CGFloat { artRadius + PlozzTheme.Metrics.cardInset }

    static let controlDiameter: CGFloat = 56

    private var metrics: PlozzMetrics { PlozzMetrics.standard }

    var body: some View {
        VStack {
            Spacer()
            if model.upNextCard.isPresenting, !model.controlBarVisible, let info = model.upNextCard.info {
                card(for: info)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .reportSubtitleControlsFrame(in: model.subtitleLayout, region: .card)
                    .padding(.trailing, 60)
                    .padding(.bottom, model.controlsVisible ? PlayerControls.overlayBottomInset(above: model.controlBar) : 60)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.controlsVisible)
        .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82), value: model.upNextCard.isPresenting)
        .playerPlatformAppearance()
    }

    @ViewBuilder
    private func card(for info: UpNextInfo) -> some View {
        let button = Button(action: onPlayNext) {
            HStack(spacing: 22) {
                thumbnail(for: info)

                VStack(alignment: .leading, spacing: 5) {
                    info.eyebrow
                        .font(.system(size: metrics.cardSubtitleFontSize * 0.78, weight: .heavy))
                        .tracking(1.2)
                        .textCase(.uppercase)
                        .foregroundStyle(Color.primary.opacity(0.65))
                    info.showName
                        .font(.system(size: metrics.cardSubtitleFontSize * 1.2, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .truncationMode(.tail)
                    if let meta = info.metaLine {
                        Text(meta)
                            .font(.system(size: metrics.cardSubtitleFontSize * 0.9, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                // Grow the measured column so the artwork grows too. Keep the outer
                // inset fixed for concentric corners.
                .padding(.vertical, 23)
                .frame(maxWidth: 420, alignment: .leading)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: UpNextMediaHeightKey.self, value: geo.size.height)
                    }
                )

                trailingControl
            }
            .padding(.leading, PlozzTheme.Metrics.cardInset)
            .padding(.trailing, 24)
            .padding(.vertical, PlozzTheme.Metrics.cardInset)
        }
        .buttonStyle(PlayerOverVideoCardStyle(
            focused: focused, cornerRadius: Self.surfaceRadius, scaleAnchor: .bottomTrailing
        ))
        .focused($focused)
        .onChange(of: model.upNextCard.presentation, initial: true) { _, presentation in
            focused = presentation == .focused
        }
        .accessibilityIdentifier("player-up-next")
        .onPreferenceChange(UpNextMediaHeightKey.self) { height in
            if height > 0 { mediaHeight = height }
        }
        #if os(tvOS)
        button
            .onExitCommand { onDismiss(.surface) }
            .onPlayPauseCommand { onPlayPause() }
            .onMoveCommand { direction in
                if direction == .up { onDismiss(.surface) }
                if model.skipSegments.isPresentingButton,
                   direction == (layoutDirection == .leftToRight ? .left : .right) { onDismiss(.otherOverlay) }
            }
        #else
        button
        #endif
    }

    @ViewBuilder
    private func thumbnail(for info: UpNextInfo) -> some View {
        Color.clear
            .frame(width: mediaHeight * 16.0 / 9.0, height: mediaHeight)
            .overlay {
                info.thumbnail(policy: model.artworkPolicy) {
                    ZStack {
                        // Use fixed white against the video scrim,
                        // independent of the app theme.
                        Rectangle().fill(Color.white.opacity(0.08))
                        Image(systemName: "play.rectangle.fill")
                            .font(.title2)
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.artRadius, style: .continuous))
            .blur(radius: info.blurThumbnail ? 18 : 0)
            .clipShape(RoundedRectangle(cornerRadius: Self.artRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Self.artRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
    }

    @ViewBuilder
    private var trailingControl: some View {
        ZStack {
            Circle()
                .fill(Color.primary.opacity(0.15))

            Image(systemName: "play.fill")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(Color.primary)
                .offset(x: 2)
        }
        .frame(width: Self.controlDiameter, height: Self.controlDiameter)
    }
}

struct PlayerOverVideoCardStyle: ButtonStyle {
    @Environment(\.plozzPrefersFlatCompositing) private var flatCompositing
    @Environment(\.isFocused) private var nativeFocus
    var focused: Bool? = nil
    let cornerRadius: CGFloat
    /// The wide card needs a gentler lift than small cards to stay within the screen edges.
    var focusScale: CGFloat = 1.04
    var scaleAnchor: UnitPoint = .center
    var pressScale: CGFloat = 0.94
    var mediaGlass = false
    var showsSurface = true

    private var needsShadow: Bool {
        #if os(tvOS)
        // Native glass supplies depth without shadowing the entire video cell.
        !mediaGlass && !flatCompositing
        #else
        true
        #endif
    }

    func makeBody(configuration: Configuration) -> some View {
        let focused = focused ?? nativeFocus
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return configuration.label
            .background {
                if showsSurface {
                    PlayerOverVideoSurface(focused: focused, cornerRadius: cornerRadius, mediaGlass: mediaGlass)
                }
            }
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(focused ? 0.9 : 0),
                    lineWidth: focused ? 4 : 0
                )
            }
            .clipShape(shape)
            .scaleEffect(
                configuration.isPressed ? focusScale * pressScale : (focused ? focusScale : 1.0), anchor: scaleAnchor
            )
            .shadow(
                color: needsShadow ? .black.opacity(focused ? 0.30 : 0.20) : .clear,
                radius: needsShadow ? (focused ? 14 : 8) : 0, y: focused ? 7 : 4
            )
            .animation(.easeOut(duration: 0.18), value: focused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

}

struct PlayerOverVideoSurface: View {
    var focused: Bool = false
    let cornerRadius: CGFloat
    var mediaGlass = false

    /// Reduced transparency requires a flat scrim, not frosted material.
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    /// Reducing glass for performance avoids live refraction while retaining translucency.
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        surface(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func surface(_ shape: RoundedRectangle) -> some View {
        if #available(iOS 26.0, tvOS 26.0, *), !reducePanelGlass, !reduceTransparency {
            // Draw glass behind the content. Wrapping focusable content in glassEffect
            // can hang the tvOS 27 focus engine.
            #if os(iOS)
            PlayerNativeGlassSurface(shape, glass: mediaGlass ? .clear : .regular)
            #else
            PlayerNativeGlassSurface(shape)
            #endif
        } else {
            #if os(tvOS)
            shape.fill(PlozzFrostedSurface.playerFill(raised: focused, reduceTransparency: reduceTransparency))
            #else
            if reducePanelGlass && !reduceTransparency {
                shape.fill(.clear)
                    .plozzFrostedBackground(shape, raised: focused)
                    .plozzFrostedBorder(shape, visible: !focused)
            } else {
                shape.fill(colorScheme == .light
                    ? PlozzFrostedSurface.fill(colorScheme: .light, raised: focused)
                    : .black.opacity(focused ? 0.72 : 0.55))
            }
            #endif
        }
    }
}

private struct UpNextMediaHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

public extension UpNextInfo {
    @MainActor @ViewBuilder
    func thumbnail(policy: ArtworkPresentationPolicy, @ViewBuilder placeholder: () -> some View) -> some View {
        let fallback = placeholder()
        if item.kind == .episode {
            let source = EpisodeArtworkSource(item: item, spoilerSettings: spoilerSettings, policy: policy)
            FallbackAsyncImage(references: source.references, variant: .landscapeCard, artworkPolicy: source.policy,
                               asyncFallbackURL: source.fallbackURL, pinIdentity: source.pinIdentity) { fallback }
        } else {
            let source = MediaArtworkSource(item: item, placement: .landscapeCard, policy: policy)
            FallbackAsyncImage(references: source.references, variant: .landscapeCard, artworkPolicy: source.policy,
                               asyncFallbackURL: source.fallbackURL, pinIdentity: source.itemIdentity) { fallback }
        }
    }
}
#endif
