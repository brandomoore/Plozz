#if canImport(SwiftUI) && canImport(AVFoundation)
import SwiftUI
import CoreModels
import CoreUI

private struct OpenNowPlayingKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var openNowPlaying: () -> Void {
        get { self[OpenNowPlayingKey.self] }
        set { self[OpenNowPlayingKey.self] = newValue }
    }
}

private struct NowPlayingCardFocusedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var nowPlayingCardFocused: Bool {
        get { self[NowPlayingCardFocusedKey.self] }
        set { self[NowPlayingCardFocusedKey.self] = newValue }
    }
}

struct NowPlayingCard: View {
    var controller: AudioPlaybackController
    @Environment(\.openNowPlaying) private var openNowPlaying

    static let nominalHeight: CGFloat = 64 + 16 * 2

    var textWidth: CGFloat = 320

    var fillWidth: Bool = false

    var body: some View {
        if controller.hasActivePlayback, let track = controller.currentTrack {
            Button(action: openNowPlaying) {
                NowPlayingCardContent(
                    track: track,
                    isPlaying: controller.isPlaying,
                    textWidth: textWidth,
                    fillWidth: fillWidth
                )
            }
            // On tvOS the plain button style can still draw a plate over the focus fill
            // even with the focus effect disabled.
            .buttonStyle(NowPlayingCardButtonStyle())
            .focusEffectDisabled()
        }
    }
}

private struct NowPlayingCardContent: View {
    let track: MusicTrack
    let isPlaying: Bool
    let textWidth: CGFloat
    var fillWidth: Bool = false

    @Environment(\.nowPlayingCardFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.plozzMetrics) private var metrics

    private var focusForeground: Color { colorScheme == .dark ? .black : .white }

    private var artworkCornerRadius: CGFloat {
        max(metrics.landscapeCardCornerRadius - artworkRingInset, 6)
    }
    private let artworkRingInset: CGFloat = 16

    var body: some View {
        HStack(spacing: 16) {
            MusicArtworkImage(
                url: track.artworkURL,
                systemPlaceholder: "music.note",
                cornerRadius: artworkCornerRadius,
                asyncFallbackURL: MusicArtworkFallback.trackCover(
                    title: track.title,
                    album: track.albumTitle,
                    artist: track.artistName
                ),
                pinIdentity: MusicArtworkFallback.trackIdentity(track)
            )
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: artworkCornerRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(isFocused ? AnyShapeStyle(focusForeground) : AnyShapeStyle(.primary))
                if let subtitle = track.subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(isFocused ? AnyShapeStyle(focusForeground.opacity(0.72)) : AnyShapeStyle(.secondary))
                }
            }
            .frame(maxWidth: textWidth, alignment: .leading)

            if fillWidth { Spacer(minLength: 12) }

            Group {
                if isPlaying {
                    NowPlayingEqualizer(isAnimating: true, tint: isFocused ? focusForeground : nil)
                        .frame(width: 22)
                } else {
                    Image(systemName: "pause.fill")
                        .font(.subheadline)
                        .foregroundStyle(isFocused ? AnyShapeStyle(focusForeground.opacity(0.85)) : AnyShapeStyle(.secondary))
                }
            }
        }
        .padding(.leading, artworkRingInset)
        .padding(.trailing, 28)
        .padding(.vertical, artworkRingInset)
        .frame(maxWidth: fillWidth ? .infinity : nil, alignment: .leading)
    }
}

private struct NowPlayingCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.plozzMetrics) private var metrics

        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: metrics.landscapeCardCornerRadius, style: .continuous)
        }

        private var focusFill: Color { colorScheme == .dark ? .white : .black }

        var body: some View {
            configuration.label
                .environment(\.nowPlayingCardFocused, isFocused)
                .contentShape(shape)
                .background {
                    Color.clear
                        .plozzGlassCard(
                            cornerRadius: metrics.landscapeCardCornerRadius,
                            isFocused: false
                        )
                        .overlay { shape.fill(focusFill).opacity(isFocused ? 1 : 0) }
                }
                .clipShape(shape)
                .scaleEffect(isFocused ? (configuration.isPressed ? 1.03 : 1.06) : 1)
                .shadow(color: .black.opacity(isFocused ? 0.35 : 0.18), radius: isFocused ? 18 : 8, y: isFocused ? 8 : 4)
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

extension AudioPlaybackController {
    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }
}
#endif
