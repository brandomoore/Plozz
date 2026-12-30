#if canImport(SwiftUI) && canImport(AVFoundation)
import SwiftUI
import CoreModels
import CoreUI

private enum MusicLayout {
    #if os(iOS)
    static let isMobile = true
    static let gridMinimum: CGFloat = 156
    static let artworkWidth: CGFloat? = nil
    static let title: Font = .title.bold()
    static let screenPadding: CGFloat = 20
    #else
    static let isMobile = false
    static let gridMinimum: CGFloat = 280
    static let artworkWidth: CGFloat? = 480
    static let title: Font = .system(size: 40, weight: .bold)
    static let screenPadding = PlozzTheme.Metrics.screenPadding
    #endif
}

// MARK: - Landing

struct MusicLandingView<LandingActions: View>: View {
    @State var viewModel: MusicLandingViewModel
    @State private var retryRevision = 0
    #if os(tvOS)
    @Environment(\.plozzNavigationRootContentInset) private var rootInset
    #endif
    let controller: AudioPlaybackController
    let onSelectRoute: (MusicRoute) -> Void
    let onPlayTrack: (MusicTrack) -> Void
    var layout: MusicLandingLayout = .default
    let landingActions: LandingActions
    private var navigationTitles = NavigationTitles()

    init(
        viewModel: MusicLandingViewModel, controller: AudioPlaybackController,
        onSelectRoute: @escaping (MusicRoute) -> Void, onPlayTrack: @escaping (MusicTrack) -> Void,
        layout: MusicLandingLayout = .default,
        @ViewBuilder landingActions: () -> LandingActions = { EmptyView() }
    ) {
        _viewModel = State(initialValue: viewModel)
        self.controller = controller
        self.onSelectRoute = onSelectRoute
        self.onPlayTrack = onPlayTrack
        self.layout = layout
        self.landingActions = landingActions()
    }

    var body: some View {
        Group {
            #if os(iOS)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PlozziOSPageHeader(navigationTitles(NavigationLibraryLayout.musicKey, default: Text("Music"))) {
                        landingActions
                    }
                    .padding(.bottom, 20)
                    landingState
                }
            }
            .scrollsTopNavigation()
            #else
            landingState
            #endif
        }
        .navigationEntryFocus(viewModel.state == .idle || viewModel.state.isLoading ? .pending : nil)
        .task(id: retryRevision) { await viewModel.load() }
        .task(id: controller.recentPlayReportToken) {
            guard controller.recentPlayReportToken > 0 else { return }
            await viewModel.refreshAfterPlay()
        }
    }

    private var landingState: some View {
        ContentStateView(state: viewModel.state, emptyMessage: "No music found in your libraries.", onRetry: { retryRevision += 1 }) {
            landing(nil)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } content: { content in
            landing(content)
        }
    }

    @ViewBuilder private func landing(_ content: MusicLandingViewModel.Content?) -> some View {
        let sections = MusicLandingContent(
            content: content, controller: controller, onSelectRoute: onSelectRoute,
            onPlayTrack: onPlayTrack, layout: layout
        )
        #if os(tvOS)
        ScrollView { sections }
            .transformEnvironment(\.plozzNavigationContentInset) { inset in
                if let rootInset { inset = rootInset }
            }
            .scrollClipDisabled()
            .scrollsTopNavigation()
        #else
        sections
        #endif
    }
}

struct MusicLandingContent: View {
    let content: MusicLandingViewModel.Content?
    let controller: AudioPlaybackController
    let onSelectRoute: (MusicRoute) -> Void
    let onPlayTrack: (MusicTrack) -> Void
    var layout: MusicLandingLayout = .default

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var sectionSpacing: CGFloat {
        #if os(iOS)
        PlozziOSMediaRailLayout.sectionGap(metrics: metrics)
        #else
        metrics.rowSpacing
        #endif
    }

    var body: some View {
        let firstSection = content.flatMap(firstRenderedSection)
        VStack(alignment: .leading, spacing: sectionSpacing) {
            ForEach(layout.visibleSections, id: \.self) { section in
                if let content {
                    sectionView(section, content: content, isFirst: section == firstSection)
                } else if section == .browse {
                    entryTiles(trailing: nil)
                } else {
                    MusicRow(title: section.title) {
                        MusicLoadingTiles(isArtist: section == .artists)
                    }
                }
            }
        }
        .padding(.top, MusicLayout.isMobile ? 0 : metrics.rowSpacing)
        .padding(.bottom, metrics.rowSpacing)
    }

    private func firstRenderedSection(_ content: MusicLandingViewModel.Content) -> MusicLandingSection? {
        for section in layout.visibleSections {
            switch section {
            case .recentlyPlayed: if !content.recentlyPlayed.isEmpty { return section }
            case .browse: return section
            case .albums: if !content.albums.isEmpty { return section }
            case .artists: if !content.artists.isEmpty { return section }
            case .playlists: if !content.playlists.isEmpty { return section }
            }
        }
        return nil
    }

    private var nowPlayingTrailing: AnyView {
        AnyView(NowPlayingCard(controller: controller))
    }

    @ViewBuilder
    private func sectionView(_ section: MusicLandingSection, content: MusicLandingViewModel.Content, isFirst: Bool) -> some View {
        let trailing: AnyView? = isFirst && !MusicLayout.isMobile ? nowPlayingTrailing : nil
        switch section {
        case .recentlyPlayed:
            if !content.recentlyPlayed.isEmpty {
                MusicRow(title: section.title, trailing: trailing) {
                    ForEach(content.recentlyPlayed) { item in
                        Group {
                            switch item {
                            case let .album(album):
                                AlbumCard(album: album) { onSelectRoute(.album(album)) }
                            case let .track(track):
                                RecentTrackCard(track: track) { onPlayTrack(track) }
                            case let .playlist(playlist):
                                PlaylistCard(playlist: playlist) { onSelectRoute(.playlist(playlist)) }
                            }
                        }
                        .navigationEntryFocus(.content)
                    }
                }
            }
        case .browse:
            entryTiles(trailing: trailing)
        case .albums:
            if !content.albums.isEmpty {
                MusicRow(title: section.title, trailing: trailing) {
                    ForEach(content.albums) { album in
                        AlbumCard(album: album) { onSelectRoute(.album(album)) }
                    }
                }
            }
        case .artists:
            if !content.artists.isEmpty {
                MusicRow(title: section.title, trailing: trailing) {
                    ForEach(content.artists) { artist in
                        ArtistCard(artist: artist) { onSelectRoute(.artist(artist)) }
                    }
                }
            }
        case .playlists:
            if !content.playlists.isEmpty {
                MusicRow(title: section.title, trailing: trailing) {
                    ForEach(content.playlists) { playlist in
                        PlaylistCard(playlist: playlist) { onSelectRoute(.playlist(playlist)) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func entryTiles(trailing: AnyView?) -> some View {
        #if os(iOS)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                browseButtons
            }
        }
        .contentMargins(
            .horizontal,
            PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing),
            for: .scrollContent
        )
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        #else
        HStack(alignment: .center, spacing: metrics.cardSpacing) {
            browseButtons
            Spacer(minLength: metrics.cardSpacing)
            if let trailing { trailing }
        }
        .padding(
            .leading,
            PlozzTheme.Metrics.screenPadding + navigationContentInset
        )
        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
        #endif
    }

    @ViewBuilder private var browseButtons: some View {
        if content == nil {
            MusicLoadingCategories()
        } else {
            BrowseButton(title: "Playlists") { onSelectRoute(.grid(.playlist)) }
                .navigationEntryFocus(.fallback)
            BrowseButton(title: "Albums") { onSelectRoute(.grid(.album)) }
            BrowseButton(title: "Artists") { onSelectRoute(.grid(.artist)) }
            BrowseButton(title: "Genres") { onSelectRoute(.grid(.genre)) }
        }
    }
}

private struct MusicLoadingCategories: View {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette

    var body: some View {
        ForEach(0..<4) { _ in
            RoundedRectangle(cornerRadius: MusicLayout.isMobile ? 22 : metrics.landscapeCardCornerRadius)
                .fill(palette.fill)
                .frame(width: MusicLayout.isMobile ? 76 : metrics.cardTitleFontSize * 4.5,
                       height: MusicLayout.isMobile ? 44 : NowPlayingCard.nominalHeight)
                .shimmering()
        }
    }
}

private struct MusicLoadingTiles: View {
    let isArtist: Bool
    @Environment(\.specialtyMediaRailViewport) private var viewport
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.themePalette) private var palette

    var body: some View {
        let margin = MusicTileSizing.margin(isArtist: isArtist, metrics: metrics,
                                            borderless: focusStyle.usesSystemEffect || cardStyle == .borderless)
        let edge = MusicTileSizing.edge(isArtist: isArtist, viewport: viewport, metrics: metrics, margin: margin)
        let count = PlozzPlaceholderCapacity.cards(forWidth: viewport.width, cardWidth: edge + 2 * margin, spacing: viewport.spacing)
        ForEach(0..<max(1, count), id: \.self) { _ in
            VStack(alignment: isArtist ? .center : .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: isArtist ? edge / 2 : metrics.landscapeCardCornerRadius)
                    .frame(width: edge, height: edge)
                Capsule().frame(width: edge * 0.66, height: metrics.posterTitleFontSize * 0.75)
                if !isArtist {
                    Capsule().frame(width: edge * 0.42, height: metrics.cardSubtitleFontSize * 0.75)
                }
            }
            .foregroundStyle(palette.fill)
            .padding(.horizontal, margin)
            .shimmering()
        }
    }
}

private struct BrowseButton: View {
    let title: LocalizedStringResource
    let action: () -> Void

    @PlozzCardFocus private var isFocused: Bool
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.themePalette) private var palette

    private var surfaceFocused: Bool { isFocused && focusStyle.drawsFocusOutline }

    private var titleColor: Color {
        PlozzCardCaption.titleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            NativeMusicBrowseButton(title: title, action: action)
        } else {
            customButton
        }
        #else
        Button(action: action) {
            Text(title).font(.subheadline.weight(.medium))
                .fixedSize(horizontal: true, vertical: false)
        }
        .modifier(MobileMusicBrowseStyle())
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(palette.primaryText)
        #endif
    }

    private var customButton: some View {
        Text(title)
            .font(.system(size: metrics.cardTitleFontSize, weight: .semibold))
            .foregroundStyle(titleColor)
            .padding(.horizontal, PlozzTheme.Spacing.xLarge)
            .frame(height: NowPlayingCard.nominalHeight)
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
}

#if os(iOS)
private struct MobileMusicBrowseStyle: ViewModifier {
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reducePanelGlass || reduceTransparency {
            content.buttonStyle(.bordered)
        } else {
            content.plozzActionButton(role: .secondary)
        }
    }
}
#endif

#if os(tvOS)
private struct NativeMusicBrowseButton: View {
    let title: LocalizedStringResource
    let action: () -> Void
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: metrics.cardTitleFontSize, weight: .semibold))
        }
        .modifier(NativeMusicBrowseStyle())
        .buttonBorderShape(.roundedRectangle(radius: metrics.landscapeCardCornerRadius))
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct NativeMusicBrowseStyle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(tvOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}
#endif

private struct MusicRow<Content: View>: View {
    let title: LocalizedStringResource
    var trailing: AnyView? = nil
    @ViewBuilder var content: () -> Content

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        #if os(iOS)
        let spacing = PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
        let inset = PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
        PlozziOSMediaSection(title: Text(title)) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    content()
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .fittingSpecialtyMediaRail(leadingInset: inset, spacing: spacing)
            .scrollTargetBehavior(.viewAligned)
            .plozziOSMediaRailClearance()
        }
        #else
        let trailingInset = max(MusicLayout.screenPadding, metrics.railShadowClearance)
        VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
            HStack(spacing: 24) {
                Text(title)
                    .font(.system(size: metrics.sectionHeaderFontSize, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let trailing { trailing }
            }
            .padding(
                .leading,
                MusicLayout.screenPadding + navigationContentInset
            )
            .padding(.trailing, MusicLayout.screenPadding)

            PinnedSidebarLeadingFade(
                isActive: pinnedSidebarActive,
                inset: navigationContentInset,
                verticalOverhang: metrics.railShadowClearance
            ) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: MusicLayout.isMobile ? 12 : metrics.cardSpacing) {
                        content()
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, MusicLayout.isMobile ? 0 : metrics.railShadowClearance)
                }
                .contentMargins(.leading, MusicLayout.screenPadding, for: .scrollContent)
                .contentMargins(.trailing, trailingInset, for: .scrollContent)
                #if os(tvOS)
                .scrollClipDisabled(focusStyle.usesSystemEffect)
                .ignoresSafeArea(.container, edges: .trailing)
                #endif
                .fittingSpecialtyMediaRail(leadingInset: MusicLayout.screenPadding, spacing: metrics.cardSpacing,
                                           horizontalContentMargins: MusicLayout.screenPadding + trailingInset)
                .scrollTargetBehavior(.viewAligned)
                .padding(.top, MusicLayout.isMobile ? 0 : metrics.railTopClearanceOffset)
                .padding(.bottom, MusicLayout.isMobile ? 0 : metrics.railBottomClearanceOffset)
            }
        }
        #endif
    }
}

struct MusicPageHeader: View {
    let title: LocalizedStringResource
    var titleFont: Font = .system(size: 48, weight: .bold)
    var controller: AudioPlaybackController

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            Text(title).font(MusicLayout.isMobile ? .largeTitle.bold() : titleFont)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 24)
            #if os(tvOS)
            NowPlayingCard(controller: controller)
            #endif
        }
        .padding(.horizontal, MusicLayout.screenPadding)
    }
}

// MARK: - Grid

struct MusicGridView: View {
    @State var viewModel: MusicGridViewModel
    let controller: AudioPlaybackController
    let onSelectRoute: (MusicRoute) -> Void

    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: MusicLayout.isMobile ? MusicLayout.gridMinimum : (280 * metrics.scale).rounded()), spacing: metrics.gridSpacing)]
        return ContentStateView(state: viewModel.state, emptyMessage: emptyMessage, onRetry: { Task { await viewModel.retry() } }) { _ in
            ScrollView {
                VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                    MusicPageHeader(title: title, controller: controller)
                        .padding(.top, metrics.rowSpacing)

                    LazyVGrid(columns: columns, spacing: metrics.gridSpacing) {
                        content
                    }
                    .padding(.horizontal, MusicLayout.screenPadding)
                    if let error = viewModel.pageError {
                        VStack {
                            Text(error.userMessage).foregroundStyle(.secondary)
                            Button("Try Again") { Task { await viewModel.retry() } }
                                .plozzPageActionButton(role: .secondary)
                                .disabled(viewModel.isLoadingMore)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, MusicLayout.screenPadding)
                    }
                    if viewModel.canLoadMore {
                        MusicGridPageBoundary(viewModel: viewModel)
                            .id(viewModel.pageRevision)
                    }
                }
            }
            .scrollClipDisabled()
        }
        .task { await viewModel.loadFirstPageIfNeeded() }
    }

    private struct MusicGridPageBoundary: View {
        let viewModel: MusicGridViewModel
        @State private var requested = false

        var body: some View {
            ProgressView()
                .opacity(viewModel.isLoadingMore ? 1 : 0)
                .accessibilityHidden(!viewModel.isLoadingMore)
                .frame(maxWidth: .infinity)
                .padding()
                .onGeometryChange(for: Bool.self) { proxy in
                    guard let viewport = proxy.bounds(of: .scrollView), viewport.height > 0 else { return false }
                    return viewport.maxY >= -viewport.height
                } action: { nearEnd in
                    if nearEnd { requested = true }
                }
                .task(id: requested) {
                    if requested { await viewModel.loadMore() }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.kind {
        case .album:
            ForEach(viewModel.albums) { album in
                AlbumCard(album: album) { onSelectRoute(.album(album)) }
            }
        case .artist:
            ForEach(viewModel.artists) { artist in
                ArtistCard(artist: artist) { onSelectRoute(.artist(artist)) }
            }
        case .playlist:
            ForEach(viewModel.playlists) { playlist in
                PlaylistCard(playlist: playlist) { onSelectRoute(.playlist(playlist)) }
            }
        case .genre:
            ForEach(Array(viewModel.genres.enumerated()), id: \.element.id) { index, genre in
                GenreCard(genre: genre, index: index) { onSelectRoute(.grid(.album)) }
            }
        case .track:
            EmptyView()
        }
    }

    private var title: LocalizedStringResource {
        switch viewModel.kind {
        case .album: return "Albums"
        case .artist: return "Artists"
        case .playlist: return "Playlists"
        case .genre: return "Genres"
        case .track: return MusicCopy.songs
        }
    }

    private var emptyMessage: LocalizedStringResource { "Nothing here yet." }
}

private struct GenreCard: View {
    let genre: MusicGenre
    let index: Int
    let action: () -> Void
    @PlozzCardFocus private var isFocused: Bool
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    private var showsFocusRim: Bool { isFocused && focusStyle.drawsFocusOutline }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.card, style: .continuous)
        return ZStack {
            LinearGradient(colors: GenrePalette.colors(at: index), startPoint: .topLeading, endPoint: .bottomTrailing)

            Image(systemName: GenreArt.symbol(for: genre.name))
                .font(.system(size: 66, weight: .semibold))
                .foregroundStyle(.white.opacity(0.18))
                .rotationEffect(.degrees(-12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.trailing, 6)
                .padding(.top, 10)

            Text(GenreDisplayFormatter.displayName(for: genre.name))
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.55)
                .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(18)
        }
        .frame(width: MusicLayout.isMobile ? nil : 280, height: MusicLayout.isMobile ? 120 : 160)
        .plozzCardArtworkClip(shape)
        .overlay {
            if !focusStyle.usesSystemEffect {
                shape.strokeBorder(.white.opacity(showsFocusRim ? 0.95 : 0.10), lineWidth: showsFocusRim ? 4 : 1)
            }
        }
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        .shadow(
            color: .black.opacity(focusStyle.usesSystemEffect ? 0 : (isFocused ? 0.4 : 0.15)),
            radius: isFocused && !focusStyle.usesSystemEffect ? 22 : 8,
            y: isFocused && !focusStyle.usesSystemEffect ? 12 : 4
        )
        .plozzCardFocusLift(
            isFocused: isFocused,
            cornerRadius: PlozzTheme.Metrics.Radius.card,
            outlineScale: PlozzTheme.Metrics.mediumFocusedCardScale
        )
        .focusableCard(isFocused: $isFocused, cornerRadius: PlozzTheme.Metrics.Radius.card, action: action)
        .plozzCardFocusTransition(isFocused: isFocused)
    }
}

private enum GenrePalette {
    static func colors(at index: Int) -> [Color] {
        let stops = all[((index % all.count) + all.count) % all.count]
        return stops
    }

    private static func pair(_ t: (Double, Double, Double), _ b: (Double, Double, Double)) -> [Color] {
        [Color(red: t.0, green: t.1, blue: t.2), Color(red: b.0, green: b.1, blue: b.2)]
    }

    static let all: [[Color]] = [
        pair((0.30, 0.28, 0.66), (0.18, 0.16, 0.42)), // indigo
        pair((0.13, 0.52, 0.55), (0.08, 0.34, 0.40)), // teal
        pair((0.74, 0.36, 0.22), (0.50, 0.22, 0.16)), // rust
        pair((0.80, 0.30, 0.48), (0.52, 0.18, 0.36)), // rose
        pair((0.20, 0.46, 0.78), (0.12, 0.28, 0.54)), // blue
        pair((0.80, 0.56, 0.18), (0.56, 0.36, 0.12)), // amber
        pair((0.52, 0.28, 0.66), (0.34, 0.16, 0.48)), // purple
        pair((0.24, 0.54, 0.34), (0.14, 0.36, 0.24)), // green
        pair((0.72, 0.22, 0.30), (0.48, 0.14, 0.22)), // crimson
        pair((0.34, 0.40, 0.48), (0.20, 0.24, 0.32)), // slate (neutral)
        pair((0.16, 0.52, 0.62), (0.10, 0.34, 0.44)), // cyan
        pair((0.62, 0.24, 0.56), (0.42, 0.16, 0.40))  // magenta
    ]
}

private enum GenreArt {
    static func symbol(for name: String) -> String {   // l10n:content — SF Symbol name
        let key = name.lowercased()
        let map: [(String, String)] = [
            ("international", "globe"), ("world", "globe"),
            ("rock", "guitars"), ("metal", "guitars"), ("punk", "bolt.fill"),
            ("pop", "star.fill"), ("dance", "figure.dance"), ("disco", "figure.dance"),
            ("hip", "waveform"), ("rap", "waveform"),
            ("electro", "dial.medium"), ("edm", "dial.medium"), ("techno", "dial.medium"), ("house", "dial.medium"),
            ("jazz", "music.quarternote.3"), ("blues", "music.quarternote.3"),
            ("classic", "pianokeys"), ("piano", "pianokeys"), ("opera", "pianokeys"),
            ("soundtrack", "film"), ("score", "film"), ("film", "film"),
            ("country", "guitars"), ("folk", "guitars"), ("acoustic", "guitars"),
            ("r&b", "music.mic"), ("soul", "music.mic"), ("funk", "music.mic"), ("vocal", "music.mic"),
            ("reggae", "music.note"), ("latin", "music.note.list"),
            ("ambient", "waveform.path"), ("chill", "waveform.path"), ("lo-fi", "waveform.path"), ("lofi", "waveform.path"),
            ("comedy", "theatermasks.fill"), ("spoken", "mic.fill"), ("podcast", "mic.fill"),
            ("new age", "sparkles"), ("kids", "teddybear.fill"),
            ("holiday", "gift.fill"), ("christmas", "gift.fill"), ("radio", "dot.radiowaves.left.and.right")
        ]
        for (needle, symbol) in map where key.contains(needle) {
            return symbol
        }
        let fallbacks = ["music.note", "music.note.list", "music.mic", "waveform", "guitars", "music.quarternote.3", "radio", "hifispeaker.fill"]
        var hash = 0
        for scalar in key.unicodeScalars { hash = (hash &* 31 &+ Int(scalar.value)) & 0xFFFFFF }
        return fallbacks[abs(hash) % fallbacks.count]
    }
}

// MARK: - Artist detail

struct ArtistDetailView: View {
    @State var viewModel: ArtistDetailViewModel
    let controller: AudioPlaybackController
    let onSelectAlbum: (MusicAlbum) -> Void

    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        #if os(iOS)
        MobileMusicArtistDetail(
            artist: viewModel.artist,
            albums: viewModel.albums,
            onSelectAlbum: onSelectAlbum
        )
        .task { await viewModel.load() }
        .detailOpenFeedback()
        #else
        let columns = [GridItem(.adaptive(minimum: MusicLayout.isMobile ? MusicLayout.gridMinimum : (280 * metrics.scale).rounded()), spacing: metrics.gridSpacing)]
        return ScrollView {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                HStack(alignment: .top, spacing: 32) {
                    MusicArtworkImage(
                        url: viewModel.artist.artworkURL,
                        systemPlaceholder: "music.mic",
                        cornerRadius: 130,
                        asyncFallbackURL: MusicArtworkFallback.artistImage(name: viewModel.artist.name),
                        pinIdentity: viewModel.artist.id
                    )
                        .clipShape(Circle())
                        .frame(width: MusicLayout.isMobile ? 96 : 260, height: MusicLayout.isMobile ? 96 : 260)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(viewModel.artist.name).font(MusicLayout.isMobile ? .title.bold() : .system(size: 56, weight: .bold))
                        if !viewModel.artist.genres.isEmpty {
                            Text(
                                GenreDisplayFormatter.displayNames(
                                    for: viewModel.artist.genres
                                )
                                .joined(separator: " · ")
                            )
                                .font(.title3)
                                .plozzForeground(.secondary)
                        }
                    }
                    Spacer()
                    #if os(tvOS)
                    NowPlayingCard(controller: controller)
                    #endif
                }
                .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                #if os(tvOS)
                .focusSection()
                #endif

                Text("Albums").font(.system(size: metrics.sectionHeaderFontSize, weight: .bold))
                    .padding(.horizontal, PlozzTheme.Metrics.screenPadding)

                LazyVGrid(columns: columns, spacing: metrics.gridSpacing) {
                    ForEach(viewModel.albums) { album in
                        AlbumCard(album: album) { onSelectAlbum(album) }
                    }
                }
                .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                #if os(tvOS)
                .focusSection()
                #endif
            }
            .padding(.vertical, metrics.rowSpacing)
        }
        .scrollClipDisabled()
        .task { await viewModel.load() }
        .detailOpenFeedback()
        #endif
    }
}

// MARK: - Album detail

struct AlbumDetailView: View {
    @State var viewModel: AlbumDetailViewModel
    let controller: AudioPlaybackController
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    #if os(tvOS)
    @Environment(\.openNowPlaying) private var openNowPlaying
    #endif

    @FocusState private var playFocused: Bool

    var body: some View {
        #if os(iOS)
        MobileMusicAlbumDetail(
            album: viewModel.album,
            tracks: viewModel.tracks,
            nowPlayingTrack: controller.currentTrack,
            isPlaying: controller.isPlaying,
            onPlay: { play(from: nil) },
            onShuffle: shuffle,
            onPlayTrack: { play(from: $0) }
        )
        .task { await viewModel.load() }
        .detailOpenFeedback()
        #else
        MusicDetailLayout(
            tracks: viewModel.tracks,
            artworkFallback: viewModel.album.artworkURL,
            nowPlayingTrack: controller.currentTrack,
            isPlaying: controller.isPlaying,
            onPlayTrack: { play(from: $0) }
        ) {
            infoColumn
        }
        .defaultFocus($playFocused, true)
        .detailOpenFeedback()
        .task {
            await viewModel.load()
            try? await Task.sleep(for: .milliseconds(50))
            if !viewModel.tracks.isEmpty { playFocused = true }
        }
        #endif
    }

    private let columnWidth = MusicLayout.artworkWidth

    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            MusicArtworkImage(
                url: viewModel.album.artworkURL,
                systemPlaceholder: "opticaldisc",
                asyncFallbackURL: MusicArtworkFallback.albumCover(
                    title: viewModel.album.title,
                    artist: viewModel.album.artistName
                ),
                pinIdentity: viewModel.album.id
            )
                .aspectRatio(1, contentMode: .fit)
                .frame(width: columnWidth, height: columnWidth)
                .frame(maxWidth: MusicLayout.isMobile ? 360 : nil)
            Text(viewModel.album.title).font(MusicLayout.title).lineLimit(3)
            Text(viewModel.album.subtitleLine).font(.body).plozzForeground(.secondary).lineLimit(2)
            if let count = viewModel.album.trackCount {
                (Text(MusicCopy.songCount(count)) + Text(verbatim: " · \(MusicFormat.duration(viewModel.album.totalDuration))"))
                    .font(.subheadline)
                    .plozzForeground(.secondary)
            }
            PlayShuffleButtons(
                isEmpty: viewModel.tracks.isEmpty,
                onPlay: { play(from: nil) },
                onShuffle: { shuffle() },
                fillWidth: true,
                playFocus: $playFocused
            )
            .frame(width: columnWidth)
            .padding(.top, 8)

            #if os(tvOS)
            if controller.currentTrack != nil {
                NowPlayingCard(controller: controller, fillWidth: true)
                    .frame(width: columnWidth)
                    .padding(.top, 12)
            }
            #endif
        }
    }

    private func play(from track: MusicTrack?) {
        guard let provider = viewModel.provider, !viewModel.tracks.isEmpty else { return }
        let start = track.flatMap { t in viewModel.tracks.firstIndex(where: { $0.isSameQueueEntry(as: t) }) } ?? 0
        controller.play(
            tracks: viewModel.tracks,
            startIndex: start,
            resolveStreamURL: streamURLResolver(
                for: provider,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            ),
            resolveLyrics: lyricsResolver(for: provider),
            refreshLyrics: lyricsRefresher(for: provider),
            reportPlayback: playbackReporter(for: provider)
        )
        #if os(tvOS)
        openNowPlaying()
        #endif
    }

    private func shuffle() {
        guard let provider = viewModel.provider, !viewModel.tracks.isEmpty else { return }
        controller.playShuffled(
            tracks: viewModel.tracks,
            resolveStreamURL: streamURLResolver(
                for: provider,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            ),
            resolveLyrics: lyricsResolver(for: provider),
            refreshLyrics: lyricsRefresher(for: provider),
            reportPlayback: playbackReporter(for: provider)
        )
        #if os(tvOS)
        openNowPlaying()
        #endif
    }
}

// MARK: - Playlist detail

struct PlaylistDetailView: View {
    @State var viewModel: PlaylistDetailViewModel
    let controller: AudioPlaybackController
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    #if os(tvOS)
    @Environment(\.openNowPlaying) private var openNowPlaying
    #endif

    @FocusState private var playFocused: Bool

    var body: some View {
        #if os(iOS)
        MobileMusicPlaylistDetail(
            playlist: viewModel.playlist,
            tracks: viewModel.tracks,
            nowPlayingTrack: controller.currentTrack,
            isPlaying: controller.isPlaying,
            onPlay: { play(from: nil) },
            onShuffle: shuffle,
            onPlayTrack: { play(from: $0) }
        )
        .task { await viewModel.load() }
        .detailOpenFeedback()
        #else
        MusicDetailLayout(
            tracks: viewModel.tracks,
            artworkFallback: viewModel.playlist.artworkURL,
            showArtist: true,
            showArtwork: true,
            nowPlayingTrack: controller.currentTrack,
            isPlaying: controller.isPlaying,
            onPlayTrack: { play(from: $0) }
        ) {
            infoColumn
        }
        .defaultFocus($playFocused, true)
        .detailOpenFeedback()
        .task {
            await viewModel.load()
            try? await Task.sleep(for: .milliseconds(50))
            if !viewModel.tracks.isEmpty { playFocused = true }
        }
        #endif
    }

    private let columnWidth = MusicLayout.artworkWidth

    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            MusicArtworkImage(url: viewModel.playlist.artworkURL, systemPlaceholder: "music.note.list")
                .aspectRatio(1, contentMode: .fit)
                .frame(width: columnWidth, height: columnWidth)
                .frame(maxWidth: MusicLayout.isMobile ? 360 : nil)
            Text(viewModel.playlist.title).font(MusicLayout.title).lineLimit(3)
            Text(MusicCopy.songCount(viewModel.tracks.count)).font(.body).plozzForeground(.secondary)
            PlayShuffleButtons(
                isEmpty: viewModel.tracks.isEmpty,
                onPlay: { play(from: nil) },
                onShuffle: { shuffle() },
                fillWidth: true,
                playFocus: $playFocused
            )
            .frame(width: columnWidth)
            .padding(.top, 8)

            #if os(tvOS)
            if controller.currentTrack != nil {
                NowPlayingCard(controller: controller, fillWidth: true)
                    .frame(width: columnWidth)
                    .padding(.top, 12)
            }
            #endif
        }
    }

    private func play(from track: MusicTrack?) {
        guard let provider = viewModel.provider, !viewModel.tracks.isEmpty else { return }
        let start = track.flatMap { t in viewModel.tracks.firstIndex(where: { $0.isSameQueueEntry(as: t) }) } ?? 0
        controller.play(
            tracks: viewModel.tracks,
            startIndex: start,
            resolveStreamURL: streamURLResolver(
                for: provider,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            ),
            resolveLyrics: lyricsResolver(for: provider),
            refreshLyrics: lyricsRefresher(for: provider),
            reportPlayback: playbackReporter(for: provider)
        )
        #if os(tvOS)
        openNowPlaying()
        #endif
    }

    private func shuffle() {
        guard let provider = viewModel.provider, !viewModel.tracks.isEmpty else { return }
        controller.playShuffled(
            tracks: viewModel.tracks,
            resolveStreamURL: streamURLResolver(
                for: provider,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            ),
            resolveLyrics: lyricsResolver(for: provider),
            refreshLyrics: lyricsRefresher(for: provider),
            reportPlayback: playbackReporter(for: provider)
        )
        #if os(tvOS)
        openNowPlaying()
        #endif
    }
}

// MARK: - Shared subviews

struct PlayShuffleButtons: View {
    let isEmpty: Bool
    let onPlay: () -> Void
    let onShuffle: () -> Void
    var fillWidth: Bool = false
    var playFocus: FocusState<Bool>.Binding? = nil

    var body: some View {
        HStack(spacing: 20) {
            playButton
            Button(action: onShuffle) {
                Label("Shuffle", systemImage: "shuffle").padding(.horizontal, 12)
            }
            .buttonStyle(.bordered)
            .disabled(isEmpty)
        }
        .frame(maxWidth: fillWidth ? .infinity : nil, alignment: .leading)
    }

    @ViewBuilder
    private var playButton: some View {
        let button = Button(action: onPlay) {
            Label("Play", systemImage: "play.fill")
                .padding(.horizontal, 12)
                .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .disabled(isEmpty)

        if let playFocus {
            button.focused(playFocus, equals: true)
        } else {
            button
        }
    }
}

struct MusicDetailLayout<InfoColumn: View>: View {
    let tracks: [MusicTrack]
    var artworkFallback: URL?
    var showArtist: Bool = false
    var showArtwork: Bool = false
    var nowPlayingTrack: MusicTrack? = nil
    var isPlaying: Bool = false
    let onPlayTrack: (MusicTrack) -> Void
    @ViewBuilder var info: InfoColumn

    #if !os(iOS)
    @Namespace private var page
    @State private var artworkTop: CGFloat = 0
    #endif

    var body: some View {
        #if os(iOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                info.frame(maxWidth: .infinity, alignment: .center)
                TrackListView(
                    tracks: tracks, artworkFallback: artworkFallback,
                    showArtist: showArtist, showArtwork: showArtwork,
                    nowPlayingTrack: nowPlayingTrack, isPlaying: isPlaying,
                    onPlayTrack: onPlayTrack
                )
            }
            .padding()
        }
        #else
        GeometryReader { geo in
            let infoWidth = max(480, geo.size.width * 0.33)
            let verticalInset = PlozzTheme.Metrics.screenVerticalPadding
            let leftGutter: CGFloat = 60
            let rightGutter: CGFloat = 80
            let trailingPad: CGFloat = 24
            HStack(alignment: .top, spacing: 56 - leftGutter) {
                info
                    .frame(width: infoWidth, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { [page] in
                        $0.frame(in: .named(page)).minY
                    } action: {
                        artworkTop = $0
                    }
                    .padding(.vertical, verticalInset)
                    .frame(maxHeight: .infinity)
                    .focusSection()
                ScrollView {
                    TrackListView(
                        tracks: tracks,
                        artworkFallback: artworkFallback,
                        showArtist: showArtist,
                        showArtwork: showArtwork,
                        nowPlayingTrack: nowPlayingTrack,
                        isPlaying: isPlaying,
                        onPlayTrack: onPlayTrack
                    )
                }
                .frame(maxHeight: .infinity)
                .contentMargins(.top, artworkTop, for: .scrollContent)
                .contentMargins(.bottom, verticalInset + 24, for: .scrollContent)
                .contentMargins(.leading, leftGutter, for: .scrollContent)
                .contentMargins(.trailing, rightGutter, for: .scrollContent)
                .focusSection()
            }
            .coordinateSpace(.named(page))
            .padding(.leading, PlozzTheme.Metrics.screenPadding)
            .padding(.trailing, trailingPad)
        }
        .ignoresSafeArea(.container, edges: .vertical)
        #endif
    }
}

struct TrackListView: View {
    let tracks: [MusicTrack]
    var artworkFallback: URL?
    var showArtist: Bool = false
    var showArtwork: Bool = false
    var nowPlayingTrack: MusicTrack? = nil
    var isPlaying: Bool = false
    var nowPlayingTint: Color = .accentColor
    let onPlayTrack: (MusicTrack) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LazyVStack(spacing: 4) {
            ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                let isCurrent = nowPlayingTrack.map { track.isSameQueueEntry(as: $0) } ?? false
                Button { onPlayTrack(track) } label: {
                    HStack(spacing: MusicLayout.isMobile ? 12 : 20) {
                        leadingAccessory(track: track, index: index, isCurrent: isCurrent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.headline)
                                .foregroundStyle(isCurrent ? nowPlayingTint : .primary)
                                .lineLimit(MusicLayout.isMobile ? nil : 1)
                            if showArtist, let artist = track.artistName {
                                Text(artist).font(.subheadline).plozzForeground(.secondary)
                                    .lineLimit(MusicLayout.isMobile ? nil : 1)
                            }
                        }
                        Spacer()
                        Text(MusicFormat.duration(track.duration))
                            .font(.subheadline.monospacedDigit())
                            .plozzForeground(.secondary)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, MusicLayout.isMobile ? 0 : 22)
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(TrackRowButtonStyle())
                .focusEffectDisabled()
                .onAppear { prefetchArtwork(around: index) }
            }
        }
    }

    private func prefetchArtwork(around index: Int) {
        #if canImport(UIKit)
        guard showArtwork, !tracks.isEmpty else { return }
        let lookahead = 16
        let end = min(index + lookahead, tracks.count - 1)
        guard end > index else { return }
        for i in (index + 1)...end {
            if let url = tracks[i].artworkURL ?? artworkFallback {
                ArtworkImageCache.shared.prefetch(url, variant: .musicThumbnail)
            }
        }
        #endif
    }

    func trackArtwork(for track: MusicTrack) -> MusicArtworkImage {
        MusicArtworkImage(
            url: track.artworkURL ?? artworkFallback,
            systemPlaceholder: "music.note",
            cornerRadius: 8,
            variant: .musicThumbnail,
            asyncFallbackURL: MusicArtworkFallback.trackCover(
                title: track.title, album: track.albumTitle, artist: track.artistName
            ),
            pinIdentity: MusicArtworkFallback.trackIdentity(track)
        )
    }

    @ViewBuilder
    private func leadingAccessory(track: MusicTrack, index: Int, isCurrent: Bool) -> some View {
        if showArtwork {
            trackArtwork(for: track)
            .frame(width: MusicLayout.isMobile ? 48 : 72, height: MusicLayout.isMobile ? 48 : 72)
            .overlay {
                if isCurrent {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.black.opacity(0.45))
                        NowPlayingEqualizer(isAnimating: isPlaying && !reduceMotion, tint: nowPlayingTint)
                    }
                }
            }
        } else {
            Group {
                if isCurrent {
                    NowPlayingEqualizer(isAnimating: isPlaying && !reduceMotion, tint: nowPlayingTint)
                } else {
                    Text(track.trackNumber.map(String.init) ?? "\(index + 1)")
                        .font(.headline.monospacedDigit())
                        .plozzForeground(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(width: MusicLayout.isMobile ? 28 : 56, alignment: .trailing)
        }
    }
}

private struct TrackRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            configuration.label
                .background {
                    shape
                        .fill(.thinMaterial)
                        .overlay(shape.stroke(.white.opacity(0.12), lineWidth: 1))
                        .opacity(isFocused ? 1 : 0)
                }
                .scaleEffect(isFocused ? (configuration.isPressed ? 1.0 : 1.02) : 1)
                .shadow(color: .black.opacity(isFocused ? 0.28 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

struct NowPlayingEqualizer: View {
    var isAnimating: Bool
    var tint: Color? = nil
    var scale: CGFloat = 1
    private let barCount = 4

    var body: some View {
        TimelineView(.animation(paused: !isAnimating)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 3 * scale) {
                ForEach(0..<barCount, id: \.self) { i in
                    Capsule()
                        .fill(tint ?? Color.accentColor)
                        .frame(width: 4 * scale, height: height(bar: i, at: t))
                }
            }
            .frame(height: 24 * scale, alignment: .bottom)
        }
    }

    private func height(bar i: Int, at t: TimeInterval) -> CGFloat {
        guard isAnimating else { return 9 * scale }
        let p = Double(i) * 1.7            // per-bar phase offset (decorrelates bars)
        let f = 1.0 + Double(i) * 0.04     // slight per-bar detune so they never sync
        let s = sin(t * 6.4 * f + p)                       // primary bounce (a touch faster)
              + 0.4  * sin(t * 3.4 * f + p * 1.3 + 1.1)    // slower swell (tamed)
              + 0.26 * sin(t * 9.0 * f + p * 0.7 + 2.2)    // faster shimmer (tamed)
        let v = min(max(s / 3.32 + 0.5, 0), 1) // 0...1
        return (4 + CGFloat(v) * 18) * scale  // (4...22) * scale
    }
}
#endif
