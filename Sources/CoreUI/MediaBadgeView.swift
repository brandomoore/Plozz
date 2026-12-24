#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import SharedRendering
#if canImport(UIKit)
import UIKit
#endif

enum MetadataBadgeSpacing {
    static let betweenRatings: CGFloat = 14
    static let betweenBadges: CGFloat = 12
    static let iconToValue: CGFloat = 4

    static func textScale(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        #if canImport(UIKit)
        let traits = UITraitCollection(
            preferredContentSizeCategory: dynamicTypeSize.plozzContentSizeCategory
        )
        let standardTraits = UITraitCollection(preferredContentSizeCategory: .large)
        return UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize
            / UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: standardTraits).pointSize
        #else
        return 1
        #endif
    }

    static func ratingGap(for dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        #if os(iOS)
        betweenRatings * textScale(for: dynamicTypeSize)
        #else
        betweenRatings
        #endif
    }
}

private struct MediaBadgeScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

private struct MetadataTextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    public var mediaBadgeScale: CGFloat {
        get { self[MediaBadgeScaleKey.self] }
        set { self[MediaBadgeScaleKey.self] = newValue }
    }

    /// Scales text and its badge artwork together, independently of compact badge styling.
    public var metadataTextScale: CGFloat {
        get { self[MetadataTextScaleKey.self] ?? 1 }
        set { self[MetadataTextScaleKey.self] = newValue }
    }

    fileprivate var mediaChipTextScale: CGFloat {
        #if os(tvOS)
        self[MetadataTextScaleKey.self] ?? MetadataBadgeSpacing.textScale(for: dynamicTypeSize)
        #else
        metadataTextScale
        #endif
    }
}

public struct MediaBadgeRow: View {
    @Environment(\.mediaBadgeScale) private var containerScale
    @Environment(\.mediaChipTextScale) private var textScale
    private var scale: CGFloat { containerScale * textScale }
    private let badges: [MediaBadge]

    public init(badges: [MediaBadge]) {
        self.badges = badges
    }

    public var body: some View {
        if !badges.isEmpty {
            WrappingHStackLayout(spacing: MetadataBadgeSpacing.betweenBadges * scale, lineSpacing: 8 * scale) {
                ForEach(badges) { MediaBadgeChip(badge: $0) }
            }
        }
    }
}

/// Compact capability marks that grow with the subheadline metadata beside them.
public struct MetadataMediaBadgeChip: View {
    let badge: MediaBadge
    let drawsChannelLayout: Bool
    private let adjacentSpacing: CGFloat?
    private let abbreviated: Bool
    #if !os(tvOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif
    @Environment(\.mediaBadgeScale) private var containerScale
    @Environment(\.mediaChipTextScale) private var contentScale

    /// - Parameters:
    ///   - abbreviated: draw the short names (DV, Atmos) for a one-line row.
    ///   - drawsChannelLayout: `false` leaves an audio layout such as 7.1 off the chip.
    ///     VoiceOver still speaks it.
    public init(
        badge: MediaBadge, adjacentSpacing: CGFloat? = nil, abbreviated: Bool = false,
        drawsChannelLayout: Bool = true
    ) {
        self.badge = badge
        self.adjacentSpacing = adjacentSpacing
        self.abbreviated = abbreviated
        self.drawsChannelLayout = drawsChannelLayout
    }

    public var body: some View {
        MediaBadgeChip(
            badge: badge,
            adjacentSpacing: adjacentSpacing ?? MetadataBadgeSpacing.betweenBadges * containerScale * textScale,
            abbreviated: abbreviated, drawsChannelLayout: drawsChannelLayout
        )
            .environment(\.mediaBadgeScale, containerScale * compactScale)
            .environment(\.metadataTextScale, textScale)
    }

    private var compactScale: CGFloat {
        #if os(iOS)
        badge.compactFormatScale
        #else
        0.75
        #endif
    }

    private var textScale: CGFloat {
        #if os(tvOS)
        contentScale
        #else
        MetadataBadgeSpacing.textScale(for: dynamicTypeSize) * contentScale
        #endif
    }
}

/// Text-only capability chips in the quiet style of a metadata row: a filled chip for
/// picture quality and a thin outline for everything else, the age rating included, all one
/// height, with full-ink text and a quieter outline. `MediaFormatBadge` draws the chip.
public struct MediaBadgeChip: View {
    private let badge: MediaBadge
    private let adjacentSpacing: CGFloat?
    private let abbreviated: Bool
    private let drawsChannelLayout: Bool
    @Environment(\.mediaBadgeScale) private var containerScale
    @Environment(\.mediaChipTextScale) private var textScale
    private var scale: CGFloat { containerScale * textScale }
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.settingsRowIsFocused) private var isRowFocused
    @Environment(\.settingsRowFocusForeground) private var rowFocusForeground

    public init(
        badge: MediaBadge, adjacentSpacing: CGFloat? = nil, abbreviated: Bool = false,
        drawsChannelLayout: Bool = true
    ) {
        self.badge = badge
        self.adjacentSpacing = adjacentSpacing
        self.abbreviated = abbreviated
        self.drawsChannelLayout = drawsChannelLayout
    }

    var drawnBadge: MediaBadge { drawsChannelLayout ? badge : badge.withoutChannelLayout }
    var spokenLabel: String { badge.accessibilityText }  // l10n:content — format names, never translated

    public var body: some View {
        if badge.style != .rating || showsContentRatings {
            visibleBadge
        }
    }

    private var visibleBadge: some View {
        MediaFormatBadge(
            badge: drawnBadge, scale: scale, reduceTransparency: reducePanelGlass,
            // Inside a focused settings row the palette ink would vanish against the inverted
            // row, so the chip follows the row's focus foreground like the other text tiers.
            focusInk: isRowFocused ? rowFocusForeground : nil,
            abbreviated: abbreviated
        )
        .fixedSize(horizontal: true, vertical: false)
        .layoutValue(
            key: WrappingHStackLayout.AdjacentSpacing.self,
            value: adjacentSpacing ?? MetadataBadgeSpacing.betweenBadges * scale
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spokenLabel))
    }
}
#endif
