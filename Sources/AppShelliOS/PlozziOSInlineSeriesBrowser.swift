#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import MediaDownloads
import MetadataKit
import SwiftUI

struct PlozziOSInlineSeriesBrowser: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    let viewModel: ItemDetailViewModel
    let seasonPickerStyle: SeasonPickerStyle
    let seasons: [MediaItem]
    let looseEpisodes: [MediaItem]
    let initialEpisode: MediaItem?
    let initialSeasonID: String?
    let onPlay: (MediaItem, Bool) -> Void

    init(
        viewModel: ItemDetailViewModel,
        seasonPickerStyle: SeasonPickerStyle = .tabs,
        seasons: [MediaItem],
        looseEpisodes: [MediaItem],
        initialSeasonID: String?,
        initialEpisode: MediaItem?,
        onPlayTargetChange: ((MediaItem?) -> Void)? = nil,
        onPlay: @escaping (MediaItem, Bool) -> Void
    ) {
        self.viewModel = viewModel
        self.seasonPickerStyle = seasonPickerStyle
        self.seasons = seasons
        self.looseEpisodes = looseEpisodes
        self.initialEpisode = initialEpisode
        self.initialSeasonID = initialSeasonID
        self.onPlay = onPlay
    }

    private var selectedSeasonID: String? {
        viewModel.seriesSelection.selectedSeasonID
            ?? SeriesEpisodeEntry.seasonID(
                initialEpisode: initialEpisode,
                initialSeasonID: initialSeasonID,
                seasons: seasons
            )
    }

    private var isSelectedSeasonFailed: Bool {
        guard !seasons.isEmpty, let selectedSeasonID else { return false }
        if case .failed = viewModel.seasonLoadState(for: selectedSeasonID) {
            return true
        }
        return false
    }

    var body: some View {
        if !seasons.isEmpty || !looseEpisodes.isEmpty {
            let overviewRequest = viewModel.seasonOverviewRequest(for: selectedSeasonID)
            VStack(alignment: .leading, spacing: 14) {
                if !seasons.isEmpty {
                    SeriesSeasonPicker(
                        seasons: seasons, selection: selectedSeasonID,
                        style: seasonPickerStyle, horizontalInset: pageInset,
                        tabStyle: PlozzSeasonTabStyle.init(isSelected:)
                    ) { id in
                        if let id { viewModel.selectSeriesSeason(id) }
                    }
                }

                PlozziOSInlineEpisodeRail(
                    episodes: displayedEpisodes,
                    isLoading: !seasons.isEmpty
                        && selectedSeasonID != nil
                        && displayedEpisodes == nil
                        && !isSelectedSeasonFailed
                        && !viewModel.isRestoringSnapshot,
                    loadFailed: isSelectedSeasonFailed,
                    currentEpisodeID: viewModel.seriesSelection.railTargetID ?? initialEpisode?.id,
                    onInteraction: {},
                    onRetry: selectedSeasonID.map { seasonID in
                        { viewModel.retrySeriesSeason(seasonID) }
                    },
                    onPlay: onPlay
                )
            }
            .onAppear {
                guard FanoutDiagnostics.isEnabled else { return }
                FanoutDiagnostics.emit(
                    "DETAILRAIL appeared seasons=\(seasons.count) "
                    + "loose=\(looseEpisodes.count) "
                    + "episodes=\(displayedEpisodes?.count ?? -1)"
                )
            }
            .task(id: overviewRequest) { await viewModel.fillSeasonOverviews(overviewRequest) }
            .onChange(of: displayedEpisodes?.count ?? -1, initial: true) { _, count in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit("DETAILCARDS t=\(stamp) count=\(count)")
            }
            .onChange(of: viewModel.state.value?.item.detailCredits.count ?? -1, initial: true) { _, count in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit("DETAILCAST t=\(stamp) count=\(count)")
            }
            .onChange(of: viewModel.relatedTitlesLoader?.entries.count ?? -1, initial: true) { _, count in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit("DETAILRELATED t=\(stamp) count=\(count)")
            }
            .onChange(
                of: !seasons.isEmpty && selectedSeasonID != nil && displayedEpisodes == nil
                    && !isSelectedSeasonFailed && !viewModel.isRestoringSnapshot
                    && viewModel.seriesSelection.hasExplicitSeasonSelection,
                initial: true
            ) { _, skeleton in
                if FanoutDiagnostics.isEnabled {
                    FanoutDiagnostics.emit(
                        "DETAILRAIL t=\(Int(ProcessInfo.processInfo.systemUptime * 1000)) skeleton=\(skeleton) "
                        + "episodes=\(displayedEpisodes?.count ?? -1) "
                        + "seasons=\(seasons.count) "
                        + "loose=\(looseEpisodes.count)"
                    )
                }
            }
        }
    }

    private var displayedEpisodes: [MediaItem]? {
        guard let owned = ownedEpisodes else { return nil }
        return owned + upcomingPlaceholders(after: owned)
    }

    private var ownedEpisodes: [MediaItem]? {
        if seasons.isEmpty {
            return looseEpisodes
        }
        guard let selectedSeasonID else { return nil }
        if case .failed = viewModel.seasonLoadState(for: selectedSeasonID) {
            return nil
        }
        return viewModel.episodes(for: selectedSeasonID)
    }

    private func upcomingPlaceholders(after owned: [MediaItem]) -> [MediaItem] {
        guard let series = viewModel.state.value?.item else { return [] }
        let schedule = viewModel.upcomingEpisodes(for: [selectedSeasonID ?? series.id])
        guard !schedule.isEmpty else { return [] }
        let seasonNumber = selectedSeasonID
            .flatMap { id in seasons.first { $0.id == id } }?
            .seasonNumber
        return SeriesUpcoming.placeholders(
            for: seasonNumber,
            seriesID: series.id,
            seriesTitle: series.title,
            ownedEpisodes: owned,
            schedule: schedule,
            seriesArtwork: series
        )
    }

    private var pageInset: CGFloat {
        PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass)
    }
}

struct PlozziOSInlineEpisodeRail: View {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var scrollPositionID: String?
    let episodes: [MediaItem]?
    let isLoading: Bool
    var loadFailed: Bool = false
    var currentEpisodeID: String? = nil
    let onInteraction: () -> Void
    var onRetry: (() -> Void)? = nil
    let onPlay: (MediaItem, Bool) -> Void

    init(
        episodes: [MediaItem]?,
        isLoading: Bool,
        loadFailed: Bool = false,
        currentEpisodeID: String? = nil,
        onInteraction: @escaping () -> Void = {},
        onRetry: (() -> Void)? = nil,
        onPlay: @escaping (MediaItem, Bool) -> Void
    ) {
        self.episodes = episodes
        self.isLoading = isLoading
        self.loadFailed = loadFailed
        self.currentEpisodeID = currentEpisodeID
        self.onInteraction = onInteraction
        self.onRetry = onRetry
        self.onPlay = onPlay
        _scrollPositionID = State(initialValue: currentEpisodeID)
    }

    var body: some View {
        PlozziOSRailViewport { _ in
            PlozzReservedPlaceholder(isPending: isLoading, revealsPlaceholder: true) {
                PlozziOSInlineEpisodeSkeletonRail()
            } content: {
                railContent
            }
        }
    }

    @ViewBuilder private var railContent: some View {
        if loadFailed {
            ContentUnavailableView {
                Label("Unable to load episodes", systemImage: "exclamationmark.triangle")
            } description: {
                EmptyView()
            } actions: {
                if let onRetry {
                    Button("Try Again", action: onRetry)
                }
            }
            .frame(minHeight: 180)
        } else if let episodes, episodes.isEmpty {
            ContentUnavailableView(
                "No episodes",
                systemImage: "play.rectangle"
            )
            .frame(minHeight: 180)
        } else if let episodes {
            ScrollView(.horizontal) {
                LazyHStack(
                    alignment: .top,
                    spacing: PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
                ) {
                    ForEach(episodes) { episode in
                        PlozziOSInlineEpisodeEntry(
                            episode: episode,
                            episodes: episodes,
                            onPlay: onPlay
                        )
                        .environment(\.plozzArtworkArea, .episodes)
                        .id(episode.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollPosition(id: $scrollPositionID, anchor: .leading)
            .contentMargins(
                .horizontal,
                PlozziOSPageLayout.horizontalInset(
                    for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing
                ) - (metrics.usesDesktopSizing && cardStyle == .framed ? metrics.cardInset : 0),
                for: .scrollContent
            )
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting {
                    onInteraction()
                }
            }
            .onChange(of: currentEpisodeID, initial: true) { _, target in
                guard let target else { return }
                scrollPositionID = target
            }
        }
    }
}

private struct PlozziOSInlineEpisodeSkeletonRail: View {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ScrollView(.horizontal) {
            HStack(
                alignment: .top,
                spacing: PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
            ) {
                ForEach(0..<6, id: \.self) { _ in
                    PlozziOSInlineEpisodeSkeleton()
                }
            }
        }
        .contentMargins(
            .horizontal,
            PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
                - (metrics.usesDesktopSizing && cardStyle == .framed ? metrics.cardInset : 0),
            for: .scrollContent
        )
        .scrollIndicators(.hidden)
        .scrollDisabled(true)
        .accessibilityLabel("Loading episodes")
    }
}

private struct PlozziOSInlineEpisodeSkeleton: View {
    @Environment(\.plozziOSHomeViewportWidth) private var viewportWidth
    @Environment(\.plozzCardCaptionSettings) private var captionSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette

    @ViewBuilder
    var body: some View {
        if cardStyle == .framed {
            content
                .plozzFramedMediaCard(
                    innerCornerRadius: metrics.landscapeArtworkCornerRadius
                )
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            RoundedRectangle(
                cornerRadius: metrics.landscapeArtworkCornerRadius,
                style: .continuous
            )
            .fill(palette.fill)
            .frame(width: cardWidth, height: cardWidth * 9 / 16)
            .plozzMediaEdge(
                cornerRadius: metrics.landscapeArtworkCornerRadius
            )

            if captionSettings.showsLabels(in: .episodes) {
                VStack(alignment: .leading, spacing: 6) {
                    skeletonLine(width: 72, height: 10)
                    skeletonLine(width: cardWidth * 0.64, height: 17)
                    skeletonLine(width: cardWidth * 0.88, height: 13)
                    skeletonLine(width: cardWidth * 0.72, height: 13)
                }
                .frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)
                .padding(.horizontal, metrics.landscapeCaptionHorizontalInset)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .padding(cardStyle == .framed && !metrics.usesDesktopSizing ? 10 : 0)
        .shimmering()
    }

    private func skeletonLine(width: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(palette.fill)
            .frame(width: width, height: height)
    }

    private var cardWidth: CGFloat {
        PlozziOSMediaLayout.episodeWidth(
            metrics: metrics, sizeClass: horizontalSizeClass, viewport: viewportWidth, cardStyle: cardStyle
        )
    }
}

struct PlozziOSInlineEpisodeEntry: View {
    @Environment(\.plozziOSHomeViewportWidth) private var viewportWidth
    @ScaledMetric(relativeTo: .subheadline) private var overviewFontSize: CGFloat = 15
    @Environment(\.plozzCardCaptionSettings) private var captionSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.mediaItemNavigator) private var navigator
    @State private var pendingNavigationTarget: MediaItem?
    @State private var downloadRecord: DownloadedMediaRecord?
    @State private var downloadError: String?

    let episode: MediaItem
    let episodes: [MediaItem]
    let onPlay: (MediaItem, Bool) -> Void

    var body: some View {
        Group {
            if cardStyle == .framed {
                content
                    .plozzFramedMediaCard(
                        innerCornerRadius: metrics.landscapeArtworkCornerRadius
                    )
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            } else {
                content
            }
        }
        .mediaArtworkZoomOrigin(id: episode.stablePresentationID)
    }

    private var content: some View {
        let spoilers = appModel.settings.spoilers.settings
        let hidesText = spoilers.shouldHideText(for: episode)
        let title = hidesText ? Text(spoilers.maskedTitle(for: episode)) : Text(verbatim: episode.title)
        return VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            artworkControl(title: title)

            if captionSettings.showsLabels(in: .episodes) {
                VStack(alignment: .leading, spacing: 3) {
                    if !hidesText, let number = episode.episodeNumber {
                        Text("Episode \(number)")
                            .font(.caption2.weight(.semibold))
                            .textCase(.uppercase)
                            .plozzForeground(.secondary)
                    }
                    title
                        .font(.headline)
                        .lineLimit(1)
                    if let overview = episode.overview, !overview.isEmpty {
                        Group {
                            if hidesText {
                                SpoilerSafeOverviewText(
                                    overview: overview, hidesSpoilers: true, mode: spoilers.mode,
                                    lineCount: 2, fontSize: overviewFontSize, reservesSpace: false
                                )
                            } else {
                                Text(overview.overviewMarkdown ?? AttributedString(overview))
                                    .font(.subheadline)
                                    .plozzForeground(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                    } else {
                        Color.clear.frame(height: 40).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, metrics.landscapeCaptionHorizontalInset)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .padding(cardStyle == .framed && !metrics.usesDesktopSizing ? 10 : 0)
        .contextMenu { if !episode.isUpcomingUnaired { episodeMenuActions } }
        .mediaItemMenuNavigation(target: $pendingNavigationTarget)
        .task(id: "\(episode.id)|\(episode.selectedVersionID ?? "")") {
            guard !episode.isUpcomingUnaired else { return }
            downloadRecord = await appModel.downloads
                .record(forSelectedVersionOf: episode)
        }
        .alert(
            "Download Failed",
            isPresented: Binding(
                get: { downloadError != nil },
                set: { if !$0 { downloadError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: downloadError ?? "")
        }
    }

    @ViewBuilder
    private func artworkControl(title: Text) -> some View {
        if episode.isUpcomingUnaired {
            let release = episode.upcomingReleaseText.map { Text($0) }
            episodeArtwork
                .overlay {
                    if let release {
                        UpcomingEpisodeReleaseOverlay(
                            release: release, title: captionSettings.showsLabels(in: .episodes) ? nil : title
                        )
                        .font(.subheadline.weight(.semibold))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(release ?? Text(verbatim: ""))
        } else {
            Button { onPlay(episode, false) } label: { episodeArtwork }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .overlay(alignment: .topLeading) {
                    Menu {
                        episodeMenuActions
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: metrics.artworkMenuGlyphSize, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: metrics.artworkMenuTargetSize, height: metrics.artworkMenuTargetSize)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("More actions for \(title)")
                }
                .overlay(alignment: .topTrailing) {
                    MediaCardPlaybackIndicators(
                        item: episode, showsProgressBar: false, badgeInset: 8,
                        artworkCornerRadius: metrics.landscapeArtworkCornerRadius
                    )
                    .clipShape(RoundedRectangle(cornerRadius: metrics.landscapeArtworkCornerRadius, style: .continuous))
                }
                .overlay(alignment: .bottom) {
                    HStack(alignment: .center, spacing: 8) {
                        EpisodeWatchStatePill(item: episode, showsWatched: false, showsBackground: false)
                            .font(.caption.weight(.semibold))
                            .frame(height: 24)
                        Spacer(minLength: 8)
                        if let state = currentDownloadRecord?.badgeState {
                            MediaDownloadBadge(state: state, size: metrics.resumeChipAccessorySize)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
        }
    }

    private var cardWidth: CGFloat {
        PlozziOSMediaLayout.episodeWidth(
            metrics: metrics, sizeClass: horizontalSizeClass, viewport: viewportWidth, cardStyle: cardStyle
        )
    }

    private var episodeArtwork: some View {
        PlozziOSEpisodeStill(
            item: episode, spoilers: appModel.settings.spoilers.settings
        ) {
            MediaArtworkPlaceholder(
                glyphSize: 32, symbol: .init(for: episode),
                cornerRadius: metrics.landscapeArtworkCornerRadius,
                title: captionSettings.showsLabels(in: .episodes) || episode.upcomingReleaseText != nil ? nil : EpisodeColumnPresentation(
                    item: episode, spoilerSettings: appModel.settings.spoilers.settings
                ).titleLine,
                titleFont: .system(size: metrics.cardTitleFontSize, weight: .semibold)
            )
        }
        .frame(width: cardWidth, height: cardWidth * 9 / 16)
        .plozzUpcomingEpisodeArtwork(episode.isUpcomingUnaired)
        .background { if episode.isUpcomingUnaired { palette.cardSurface } }
        .overlay {
            if !episode.isUpcomingUnaired {
                MediaArtworkChromeScrim(top: true, bottom: true)
            }
        }
        .clipShape(
            RoundedRectangle(
                cornerRadius: metrics.landscapeArtworkCornerRadius,
                style: .continuous
            )
        )
        .plozzMediaEdge(
            cornerRadius: metrics.landscapeArtworkCornerRadius,
            isEnabled: MediaArtworkPlaceholder.Symbol(for: episode) == .playback
        )
        .mediaArtworkZoomSource(cornerRadius: metrics.landscapeArtworkCornerRadius)
    }

    @ViewBuilder
    private var episodeMenuActions: some View {
        ForEach(mediaActions) { action in
            Button(role: action.isDestructive ? .destructive : nil) {
                if action.isNavigation {
                    pendingNavigationTarget = episode.navigationTarget(for: action)
                } else {
                    appModel.mediaItemActionHandler.perform(
                        action,
                        on: episode,
                        context: MediaItemActionContext(orderedSiblings: episodes)
                    )
                }
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
        }
    }

    private var mediaActions: [MediaItemAction] {
        appModel.mediaItemActionHandler.actions(
            for: episode,
            context: MediaItemActionContext(orderedSiblings: episodes)
        )
        .filter { !$0.isNavigation || navigator != nil }
    }
    private var currentDownloadRecord: DownloadedMediaRecord? {
        guard let downloadRecord else { return nil }
        return appModel.downloads.records.first {
            $0.identityKey == downloadRecord.identityKey
        } ?? downloadRecord
    }

    private func startDownload() async {
        do {
            guard let provider = appModel.provider(for: episode) else {
                downloadError = "The selected server is no longer available."
                return
            }
            downloadRecord = try await appModel.downloads.enqueue(
                item: episode,
                provider: provider
            )
        } catch {
            downloadError = error.localizedDescription
        }
    }

    private func pauseDownload() async {
        guard let record = currentDownloadRecord else { return }
        await appModel.downloads.pause(record)
        downloadRecord = appModel.downloads.records.first {
            $0.identityKey == record.identityKey
        }
    }

    private func resumeDownload() async {
        guard let record = currentDownloadRecord else { return }
        await appModel.downloads.resume(record)
        downloadRecord = appModel.downloads.records.first {
            $0.identityKey == record.identityKey
        }
    }

    private func removeDownload() async {
        guard let record = currentDownloadRecord else { return }
        await appModel.downloads.remove(record)
        downloadRecord = nil
    }
}
#endif
