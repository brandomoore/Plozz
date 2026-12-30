#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct MusicArtworkImage: View {
    let url: URL?
    var systemPlaceholder: String = "music.note"
    var cornerRadius: CGFloat = 12
    var variant: ArtworkImageVariant = .original
    var showsMediaEdge: Bool = true
    var asyncFallbackURL: (@Sendable () async -> URL?)? = nil
    var pinIdentity: String? = nil
    var placeholderColor: Color? = nil
    var onResolveReference: ((ArtworkReference?) -> Void)? = nil
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy

    init(
        url: URL?,
        systemPlaceholder: String = "music.note",
        cornerRadius: CGFloat = 12,
        variant: ArtworkImageVariant = .original,
        showsMediaEdge: Bool = true,
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        pinIdentity: String? = nil,
        placeholderColor: Color? = nil,
        onResolveReference: ((ArtworkReference?) -> Void)? = nil
    ) {
        self.url = url
        self.systemPlaceholder = systemPlaceholder
        self.cornerRadius = cornerRadius
        self.variant = variant
        self.showsMediaEdge = showsMediaEdge
        self.asyncFallbackURL = asyncFallbackURL
        self.pinIdentity = pinIdentity
        self.placeholderColor = placeholderColor
        self.onResolveReference = onResolveReference
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(palette.fill)
            FallbackAsyncImage(
                references: [url].compactMap { $0 }.map(ArtworkReference.remote),
                variant: variant,
                artworkPolicy: artworkPolicy.forArea(.music),
                asyncFallbackURL: asyncFallbackURL,
                onResolveReference: onResolveReference,
                pinIdentity: pinIdentity,
                content: ArtworkFillImage.init
            ) {
                placeholder
            }
        }
        .plozzCardArtworkClip(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .modifier(OptionalMediaEdge(cornerRadius: cornerRadius, enabled: showsMediaEdge))
    }

    private var placeholder: some View {
        Image(systemName: systemPlaceholder)
            .font(.system(size: 44))
            .foregroundStyle(placeholderColor ?? .secondary)
    }
}

private struct OptionalMediaEdge: ViewModifier {
    let cornerRadius: CGFloat
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.plozzMediaEdge(cornerRadius: cornerRadius)
        } else {
            content
        }
    }
}

// MARK: - Cards

enum MusicTileSizing {
    static func margin(isArtist: Bool, metrics: PlozzMetrics, borderless: Bool) -> CGFloat {
        #if os(tvOS)
        isArtist ? metrics.circleFocusPadding : (borderless ? metrics.borderlessCardSideMargin : metrics.cardInset)
        #else
        0
        #endif
    }

    static func edge(isArtist: Bool, viewport: MediaRailViewport, metrics: PlozzMetrics,
                     margin: CGFloat, coverWidth: CGFloat = 260) -> CGFloat {
        #if os(tvOS)
        let preferred = isArtist ? metrics.artistTileDiameter : (coverWidth * metrics.scale).rounded()
        return max(1, viewport.slot(preferred: preferred + 2 * margin, sideMargin: margin) - 2 * margin)
        #else
        return viewport.slot(preferred: 150)
        #endif
    }
}

struct MusicCard: View {
    let artworkURL: URL?
    var systemPlaceholder: String = "music.note"
    let width: CGFloat
    let title: String   // l10n:content — album/track name from the server
    var subtitle: String? = nil   // l10n:content — album/track name from the server
    var asyncFallbackURL: (@Sendable () async -> URL?)? = nil
    let action: () -> Void

    @PlozzCardFocus private var isFocused: Bool
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.specialtyMediaRailViewport) private var viewport

    private var scaledWidth: CGFloat {
        let margin = MusicTileSizing.margin(isArtist: false, metrics: metrics,
                                            borderless: focusStyle.usesSystemEffect || cardStyle == .borderless)
        return MusicTileSizing.edge(isArtist: false, viewport: viewport, metrics: metrics, margin: margin, coverWidth: width)
    }

    init(
        artworkURL: URL?,
        systemPlaceholder: String = "music.note",
        width: CGFloat,
        title: String,   // l10n:content — album/track name from the server
        subtitle: String? = nil,   // l10n:content — album/track name from the server
        asyncFallbackURL: (@Sendable () async -> URL?)? = nil,
        action: @escaping () -> Void
    ) {
        self.artworkURL = artworkURL
        self.systemPlaceholder = systemPlaceholder
        self.width = width
        self.title = title
        self.subtitle = subtitle
        self.asyncFallbackURL = asyncFallbackURL
        self.action = action
    }

    private var surfaceFocused: Bool { isFocused && focusStyle.drawsFocusOutline }

    private var titleColor: Color {
        PlozzCardCaption.titleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }
    private var subtitleColor: Color {
        PlozzCardCaption.subtitleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            NativeArtworkPoster(
                width: scaledWidth, title: title, subtitle: subtitle,
                placeholderSymbol: systemPlaceholder, focus: $isFocused, action: action
            ) {
                artwork
            }
        } else {
            customCard
        }
        #else
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                artwork.frame(width: scaledWidth, height: scaledWidth)
                BorderlessCardCaption(
                    title: Text(verbatim: title), subtitle: subtitle,
                    horizontalInset: 0, usesPosterTypography: true
                )
            }
            .frame(width: scaledWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder
    private var customCard: some View {
        switch cardStyle {
        case .framed:
            framedCard
        case .borderless:
            borderlessCard
        }
    }

    private var framedCard: some View {
        VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            artwork
                .frame(width: scaledWidth, height: scaledWidth)

            VStack(alignment: .leading, spacing: 4) {
                PlozzMarqueeText(
                    text: Text(title),
                    font: .system(size: metrics.cardTitleFontSize, weight: .semibold),
                    color: titleColor,
                    inset: metrics.landscapeCaptionHorizontalInset,
                    isFocused: isFocused
                )
                PlozzMarqueeText(
                    text: Text(subtitle ?? " "),
                    font: .system(size: metrics.cardSubtitleFontSize),
                    color: subtitleColor,
                    inset: metrics.landscapeCaptionHorizontalInset,
                    isFocused: isFocused
                )
                .opacity(subtitle == nil ? 0 : 1)
            }
            .padding(.bottom, metrics.landscapeCaptionInset)
            .frame(width: scaledWidth, alignment: .leading)
        }
        .padding(metrics.cardInset)
        .plozzGlassCard(cornerRadius: metrics.landscapeCardCornerRadius, isFocused: surfaceFocused)
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        .plozzRestingCardShadow(isFocused: isFocused)
        .plozzCardFocusLift(
            isFocused: isFocused,
            cornerRadius: metrics.landscapeCardCornerRadius,
            outlineScale: PlozzTheme.Metrics.mediumFocusedCardScale
        )
        .focusableCard(isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius, action: action)
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    private var borderlessCard: some View {
        VStack(alignment: .leading, spacing: borderlessCaptionSpacing) {
            borderlessArtwork
                .frame(width: scaledWidth, height: scaledWidth)
                .plozzFocusHalo(
                    cornerRadius: metrics.landscapeCardCornerRadius,
                    focusScale: PlozzTheme.Metrics.mediumFocusedCardScale,
                    isFocused: isFocused
                )

            BorderlessCardCaption(
                title: Text(verbatim: title),
                subtitle: subtitle,
                horizontalInset: metrics.landscapeCaptionHorizontalInset,
                isFocused: isFocused
            )
            .frame(width: scaledWidth)
            .offset(y: focusStyle.usesSystemEffect || isFocused ? 0 : -captionPush)
        }
        .padding(.horizontal, metrics.borderlessCardSideMargin)
        .focusableCard(isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius, action: action)
        .compositingGroup()
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    private var borderlessCaptionSpacing: CGFloat {
        metrics.landscapeCaptionTopSpacing + captionPush
    }

    private var captionPush: CGFloat {
        metrics.focusCaptionPush(for: focusStyle)
    }

    @ViewBuilder
    private var artwork: some View {
        MusicArtworkImage(
            url: artworkURL,
            systemPlaceholder: systemPlaceholder,
            cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius,
            asyncFallbackURL: asyncFallbackURL,
            pinIdentity: "\(title)\n\(subtitle ?? "")",
            placeholderColor: subtitleColor
        )
    }

    @ViewBuilder
    private var borderlessArtwork: some View {
        MusicArtworkImage(
            url: artworkURL,
            systemPlaceholder: systemPlaceholder,
            cornerRadius: metrics.landscapeCardCornerRadius,
            asyncFallbackURL: asyncFallbackURL,
            pinIdentity: "\(title)\n\(subtitle ?? "")",
            placeholderColor: .secondary
        )
    }
}

struct AlbumCard: View {
    let album: MusicAlbum
    var width: CGFloat = 260
    let action: () -> Void

    var body: some View {
        MusicCard(
            artworkURL: album.artworkURL,
            systemPlaceholder: "opticaldisc",
            width: width,
            title: album.title,
            subtitle: album.subtitleLine,
            asyncFallbackURL: MusicArtworkFallback.albumCover(title: album.title, artist: album.artistName),
            action: action
        )
    }
}

struct RecentTrackCard: View {
    let track: MusicTrack
    var width: CGFloat = 260
    let action: () -> Void

    var body: some View {
        MusicCard(
            artworkURL: track.artworkURL,
            systemPlaceholder: "music.note",
            width: width,
            title: track.title,
            subtitle: track.artistName,
            asyncFallbackURL: MusicArtworkFallback.albumCover(title: track.albumTitle ?? track.title, artist: track.artistName),
            action: action
        )
    }
}

struct ArtistCard: View {
    let artist: MusicArtist
    var slotWidth: CGFloat? = nil
    let action: () -> Void

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.specialtyMediaRailViewport) private var viewport

    var body: some View {
        let margin = MusicTileSizing.margin(isArtist: true, metrics: metrics, borderless: false)
        let diameter = slotWidth.map { max(1, $0 - 2 * margin) }
            ?? MusicTileSizing.edge(isArtist: true, viewport: viewport, metrics: metrics, margin: margin)
        #if os(iOS)
        Button(action: action) {
            VStack(spacing: 8) {
                MusicArtworkImage(
                    url: artist.artworkURL,
                    systemPlaceholder: "music.mic",
                    cornerRadius: diameter / 2,
                    asyncFallbackURL: MusicArtworkFallback.artistImage(name: artist.name),
                    pinIdentity: artist.id
                )
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
                Text(artist.name)
                    .font(.system(size: metrics.posterTitleFontSize, weight: .semibold))
                    .lineLimit(2)
            }
            .frame(width: diameter)
        }
        .buttonStyle(.plain)
        #else
        CircularFocusTile(
            diameter: diameter,
            focusPadding: metrics.circleFocusPadding,
            action: action,
            nativeName: artist.name,
            avatar: {
                MusicArtworkImage(
                    url: artist.artworkURL,
                    systemPlaceholder: "music.mic",
                    cornerRadius: diameter / 2,
                    asyncFallbackURL: MusicArtworkFallback.artistImage(name: artist.name),
                    pinIdentity: artist.id
                )
            },
            caption: { isFocused in
                Text(artist.name)
                    .font(.system(size: metrics.cardTitleFontSize, weight: .semibold))
                    .foregroundStyle(isFocused ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .frame(width: diameter + 2 * margin)
            }
        )
        .plozzCircularFocusStyle()
        #endif
    }
}

struct PlaylistCard: View {
    let playlist: MusicPlaylist
    var width: CGFloat = 260
    let action: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        MusicCard(
            artworkURL: playlist.artworkURL,
            systemPlaceholder: "music.note.list",
            width: width,
            title: playlist.title,
            subtitle: playlist.trackCount.map { count in
                var resource = MusicCopy.songCount(count)
                resource.locale = locale
                return String(AttributedString(localized: resource).characters)
            },
            action: action
        )
    }
}

#if os(tvOS) || os(iOS)
public struct MusicSearchResultView: View {
    let hit: MusicSearchHit
    let action: () -> Void
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.locale) private var locale
    #if os(tvOS)
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @State private var slotWidth: CGFloat?
    #else
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    public init(hit: MusicSearchHit, accounts: [ResolvedAccount], action: @escaping () -> Void) {
        // Signed artwork URLs must stay out of search state and may be restored only
        // through the hit's own account.
        let provider = accounts.first { $0.account.id == hit.accountID }?.provider
        func restore(_ url: URL?) -> URL? {
            guard let provider, let url else { return nil }
            guard provider.ownsPersistedImageURL(url) else { return url }
            return provider.reauthenticatedImageURL(url, maxWidth: nil)
        }
        switch hit {
        case .artist(var artist):
            artist.artworkURL = restore(artist.artworkURL)
            self.hit = .artist(artist)
        case .album(var album):
            album.artworkURL = restore(album.artworkURL)
            self.hit = .album(album)
        case .track(var track):
            track.artworkURL = restore(track.artworkURL)
            self.hit = .track(track)
        case .playlist(var playlist):
            playlist.artworkURL = restore(playlist.artworkURL)
            self.hit = .playlist(playlist)
        }
        self.action = action
    }

    private var albumCover: (@Sendable () async -> URL?)? {
        guard case .album(let album) = hit else { return nil }
        return MusicArtworkFallback.albumCover(title: album.title, artist: album.artistName)
    }

    public var body: some View {
        let info = metadata
        #if os(tvOS)
        Group {
            let slot = slotWidth ?? metrics.castTileDiameter
            if case .artist(let artist) = hit {
                ArtistCard(artist: artist, slotWidth: slot, action: action)
            } else {
                let margin = MusicTileSizing.margin(isArtist: false, metrics: metrics,
                                                    borderless: focusStyle.usesSystemEffect || cardStyle == .borderless)
                MusicCard(artworkURL: info.url, systemPlaceholder: info.symbol, width: max(1, slot - 2 * margin) / metrics.scale,
                          title: hit.title, subtitle: info.caption, asyncFallbackURL: albumCover, action: action)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { slotWidth = $0 }
        #else
        let regular = sizeClass == .regular
        let size = (regular ? metrics.posterWidth * 0.8 : 56 * metrics.scale).rounded()
        Button(action: action) {
            HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
                MusicArtworkImage(url: info.url, systemPlaceholder: info.symbol,
                                  cornerRadius: info.round ? size / 2 : 8, asyncFallbackURL: albumCover, pinIdentity: hit.id)
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: hit.title).font(regular ? .title3.weight(.semibold) : .headline)
                    Text(verbatim: info.caption).font(regular ? .body : .subheadline).plozzForeground(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .padding(.vertical, regular ? 0 : PlozziOSPageHeaderLayout.actionSpacing)
            .plozzForeground(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("search-music-\(hit.id)")
        #endif
    }

    private var metadata: (url: URL?, symbol: String, caption: String, round: Bool) {
        func caption(_ label: LocalizedStringResource, artist: String? = nil) -> String {
            var label = label
            label.locale = locale
            let kind = String(localized: label) // l10n:content — MusicCard takes a String; recompute with the live locale.
            return [kind, artist].compactMap { $0 }.joined(separator: " · ")
        }
        switch hit {
        case .artist(let artist): return (artist.artworkURL, "music.mic", caption("Artist"), true)
        case .album(let album): return (album.artworkURL, "opticaldisc", caption("Album", artist: album.artistName), false)
        case .track(let track): return (track.artworkURL, "music.note", caption("Song", artist: track.artistName), false)
        case .playlist(let list): return (list.artworkURL, "music.note.list", caption("Playlist"), false)
        }
    }
}

#endif

// MARK: - Display helpers

extension MusicAlbum {
    var subtitleLine: String {
        switch (artistName, year) {
        case let (name?, year?): return "\(name) · \(year)"
        case let (name?, nil): return name
        case let (nil, year?): return String(year)
        default: return " "
        }
    }
}
#endif
