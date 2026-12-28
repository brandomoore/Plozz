#if canImport(SwiftUI)
import CoreModels
import SwiftUI

private struct HomeLiveTVSnapshotKey: EnvironmentKey {
    static let defaultValue = HomeLiveTVSnapshot.empty
}

private struct HomeLiveTVSelectionKey: EnvironmentKey {
    static let defaultValue: @MainActor (HomeLiveTVRoute) -> Void = { _ in }
}

public extension EnvironmentValues {
    @Entry var isPreparingHomeLiveTV = false

    var homeLiveTVSnapshot: HomeLiveTVSnapshot {
        get { self[HomeLiveTVSnapshotKey.self] }
        set { self[HomeLiveTVSnapshotKey.self] = newValue }
    }
    var openHomeLiveTV: @MainActor (HomeLiveTVRoute) -> Void {
        get { self[HomeLiveTVSelectionKey.self] }
        set { self[HomeLiveTVSelectionKey.self] = newValue }
    }
}

/// An intentionally non-VOD card: a channel logo, never a playback
/// preview. The broadcast badge makes its one-press tune behavior explicit.
public struct HomeLiveTVCard: View {
    public let channel: HomeLiveTVChannel
    public let width: CGFloat
    private let isPoster: Bool
    private let featuredHeight: CGFloat?
    private var height: CGFloat { featuredHeight ?? width * (isPoster ? 1.5 : 9 / 16) }
    private let onFocused: ((HomeLiveTVChannel) -> Void)?
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openHomeLiveTV) private var open
    @FocusState private var isFocused: Bool

    public init(
        channel: HomeLiveTVChannel, width: CGFloat, isPoster: Bool = false, featuredHeight: CGFloat? = nil,
        onFocused: ((HomeLiveTVChannel) -> Void)? = nil
    ) {
        self.channel = channel
        self.width = width
        self.isPoster = isPoster
        self.featuredHeight = featuredHeight
        self.onFocused = onFocused
    }

    public var body: some View {
        control
            .onChange(of: isFocused) { _, focused in
                if focused { onFocused?(channel) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: channel.name) + Text(", Live TV"))
            .accessibilityHint("Watch this channel")
            .accessibilityIdentifier("home-live-channel-\(channel.route.channelID)")
    }

    @ViewBuilder
    private var control: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            Button { open(channel.route) } label: { label }
                .buttonStyle(.card)
                .focused($isFocused)
                .frame(width: width, height: height)
        } else {
            label
                .plozzFocusHalo(
                    cornerRadius: metrics.landscapeCardCornerRadius,
                    focusScale: reduceMotion ? 1 : PlozzTheme.Metrics.mediumFocusedCardScale,
                    isFocused: isFocused
                )
                .focusableCard(
                    isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius,
                    action: { open(channel.route) }
                )
                .frame(width: width, height: height)
                .zIndex(isFocused ? 1 : 0)
                .plozzCardFocusTransition(isFocused: isFocused, animates: !reduceMotion)
        }
        #else
        Button { open(channel.route) } label: { label }
            .buttonStyle(.plain)
        #endif
    }

    private var label: some View {
        HomeLiveTVCardContent(channel: channel, width: width, height: height, isPoster: isPoster) { size in
            #if canImport(UIKit)
            ChannelLogoArtwork(name: channel.name, logoURL: channel.logoURL, size: size,
                               cornerRadius: metrics.landscapeCardCornerRadius * 0.5)
            #endif
        }
        .background {
            #if os(tvOS)
            if !focusStyle.usesSystemEffect {
                fallbackSurface
            }
            #else
            fallbackSurface
            #endif
        }
    }

    private var fallbackSurface: some View {
        RoundedRectangle(cornerRadius: metrics.landscapeCardCornerRadius)
            .fill(palette.cardSurface)
            .overlay {
                RoundedRectangle(cornerRadius: metrics.landscapeCardCornerRadius)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            }
    }
}

#if canImport(UIKit)
public struct HomeFeaturedLiveTVRow: View {
    let title: Text
    let channels: [HomeLiveTVChannel]

    public init(title: Text, channels: [HomeLiveTVChannel]) {
        self.title = title
        self.channels = channels
    }

    public var body: some View {
        FeaturedMediaRowPresentation(title: title) { size in
            ForEach(channels) { channel in
                HomeLiveTVCard(channel: channel, width: size.width, isPoster: true, featuredHeight: size.height)
            }
        }
    }
}
#endif
#endif
