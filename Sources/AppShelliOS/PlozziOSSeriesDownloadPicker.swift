#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import MediaDownloads
import MetadataKit
import SeerService
import SwiftUI

enum PlozziOSSeasonPickerMode: Identifiable {
    case requests, downloads
    var id: Self { self }
}

struct PlozziOSSeriesDownloadPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(PlozziOSAppModel.self) private var appModel
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var prompt: PlozziOSSeasonDownloadPrompt?

    let series: MediaItem
    let seasons: [MediaItem]
    let looseEpisodes: [MediaItem]
    let isLoadingLibrary: Bool
    let libraryLoadFailed: Bool
    let onRetryLibrary: () async -> Void
    let viewModel: ItemDetailViewModel
    let mode: PlozziOSSeasonPickerMode
    let seasonRequestAvailability: MediaRequestAvailability?
    let isRequestingSeasons: Bool
    let isRefreshingSeasons: Bool
    let seasonRequestRefreshFailed: Bool
    let requestActingName: String?
    let onRefreshSeasonRequests: () -> Void
    let onRequestSeasons: ([Int]) -> Void
    let onDownloadBatch: (
        [PlozziOSSeasonDownloadPrompt.Batch],
        String,
        DownloadBatchKind,
        String,
        Int,
        DownloadQuality?
    ) async throws -> Int
    let onDownloadSeason: (
        MediaItem,
        [MediaItem],
        String?,
        DownloadBatchKind,
        String,
        Int,
        DownloadQuality?
    ) async throws -> Int
    let onDownloadEpisode: (MediaItem, DownloadQuality?) async throws -> Void

    private var seasonList: SeriesDownloadSeasons {
        SeriesDownloadSeasons(
            librarySeasons: seasons, looseEpisodes: looseEpisodes,
            requestAvailability: mode == .requests ? seasonRequestAvailability : nil
        )
    }

    private var isPreparingBulkDownload: Bool {
        isBusy && prompt?.isBulk != false
    }

    private var preparingEpisodeIDs: Set<String> {
        prompt?.preparingEpisodeIDs ?? []
    }

    var body: some View {
        let seasonList = self.seasonList
        NavigationStack {
            SettingsGroupedSheetList {
                SeriesDownloadActions(
                    hasDownloads: mode == .downloads && (!seasonList.rows.isEmpty || !seasonList.unassignedEpisodes.isEmpty
                        || activeShowBatchID != nil || pausedShowBatchID != nil),
                    canRequestSeasons: mode == .requests && !isLoadingLibrary && !libraryLoadFailed,
                    availability: seasonList.requestAvailability,
                    isSubmitting: isRequestingSeasons,
                    isRefreshing: isRefreshingSeasons,
                    refreshFailed: seasonRequestRefreshFailed,
                    actingName: requestActingName,
                    onRefresh: onRefreshSeasonRequests,
                    onRequest: onRequestSeasons
                ) {
                    PlozziOSShowDownloadAction(
                        series: series, seasons: seasons, looseEpisodes: looseEpisodes,
                        viewModel: viewModel, isBusy: isPreparingBulkDownload, onDownload: beginShowDownload
                    )
                    .disabled((isLoadingLibrary || libraryLoadFailed) && activeShowBatchID == nil && pausedShowBatchID == nil)
                }

                if libraryLoadFailed {
                    InlineErrorMessage(Text("Unable to load episodes"))
                    Button("Retry") { Task { await onRetryLibrary() } }
                } else if isLoadingLibrary {
                    ProgressView("Loading episodes")
                } else if mode == .downloads && seasonList.rows.isEmpty && seasonList.unassignedEpisodes.isEmpty {
                    ContentUnavailableView("No Downloads Available", systemImage: "arrow.down.circle")
                }

                if !seasonList.rows.isEmpty {
                    Section {
                        ForEach(seasonList.rows) { row in
                            seasonRow(row)
                        }
                    } header: {
                        Text("Seasons")
                    }
                }

                if !seasonList.unassignedEpisodes.isEmpty {
                    Section("Episodes") {
                        let groups = EpisodeDownloadSelection.groupedItems(seasonList.unassignedEpisodes)
                        ForEach(groups.indices, id: \.self) { index in
                            if let episode = groups[index].first {
                                PlozziOSEpisodeDownloadRow(
                                    episode: episode, alternatives: groups[index],
                                    preparingEpisodeIDs: preparingEpisodeIDs,
                                    isBusy: isBusy, onDownload: mode == .downloads ? beginEpisodeDownload : nil
                                )
                            }
                        }
                    }
                }
            }
            .contentMargins(.top, 12, for: .scrollContent)
            .listSectionSpacing(16)
            .navigationTitle(mode == .downloads ? Text("Downloads") : Text("Requests"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        dismiss()
                    }
                    .disabled(isBusy)
                }
                if mode == .requests {
                    ToolbarItem(placement: .topBarTrailing) {
                        SeasonRequestRefreshButton(
                            isRefreshing: isRefreshingSeasons,
                            isSubmitting: isRequestingSeasons,
                            onRefresh: onRefreshSeasonRequests
                        )
                    }
                }
            }
        }
        .interactiveDismissDisabled(isBusy)
        .background {
            if let prompt {
                PlozziOSDownloadSelectionSheet(
                    title: prompt.title, items: prompt.batches.flatMap(\.episodes),
                    resolvesSingleItem: !prompt.isBulk, isBulk: prompt.isBulk,
                    onFinish: { self.prompt = nil }
                ) { options, quality in
                    try await performDownload(prompt, options: options, quality: quality)
                }
                .id(prompt.id)
            }
        }
        .alert(
            "Download Failed",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func seasonRow(_ row: SeriesDownloadSeason) -> some View {
        if row.hasLibraryContent {
            NavigationLink {
                seasonDestination(row)
            } label: {
                if mode == .downloads {
                    PlozziOSSeasonDownloadRow(row: row, series: series, viewModel: viewModel)
                } else {
                    PlozziOSSeasonRequestRow(row: row, series: series, isRequesting: isRequestingSeasons, onRequest: onRequestSeasons)
                }
            }
        } else {
            PlozziOSSeasonRequestRow(
                row: row, series: series, isRequesting: isRequestingSeasons, onRequest: onRequestSeasons
            )
            .disabled(isLoadingLibrary || libraryLoadFailed)
        }
    }

    @ViewBuilder
    private func seasonDestination(_ row: SeriesDownloadSeason) -> some View {
        if row.librarySeasons.count > 1
            || (!row.librarySeasons.isEmpty && !row.looseEpisodes.isEmpty) {
            SettingsGroupedSheetList {
                NavigationLink("All Episodes and Versions") {
                    seasonPicker(row)
                }
                ForEach(row.librarySeasons, id: \.stablePresentationID) { librarySeason in
                    NavigationLink {
                        seasonPicker(row, selection: .library(librarySeason.stablePresentationID))
                    } label: {
                        Text(verbatim: librarySeason.title)
                    }
                }
                if !row.looseEpisodes.isEmpty {
                    NavigationLink("Other Episodes") {
                        seasonPicker(row, selection: .loose)
                    }
                }
            }
            .navigationTitle(Text(row.title))
            .navigationBarTitleDisplayMode(.inline)
        } else {
            seasonPicker(row)
        }
    }

    private func seasonPicker(
        _ row: SeriesDownloadSeason,
        selection: PlozziOSSeasonDownloadSelection = .all
    ) -> some View {
        let container: MediaItem
        switch selection {
        case .all: container = row.librarySeasons.first ?? series
        case .loose: container = series
        case .library(let id):
            container = row.librarySeasons.first { $0.stablePresentationID == id } ?? series
        }
        return PlozziOSSeasonDownloadPicker(
            series: series,
            season: row,
            selection: selection,
            viewModel: viewModel,
            isBusy: isBusy,
            isPreparingBulkDownload: isPreparingBulkDownload,
            preparingEpisodeIDs: preparingEpisodeIDs,
            mode: mode,
            requestState: seasonList.rows.first { $0.id == row.id }?.requestState,
            isRequestingSeasons: isRequestingSeasons,
            isRefreshingSeasons: isRefreshingSeasons,
            seasonRequestRefreshFailed: seasonRequestRefreshFailed,
            requestActingName: requestActingName,
            onRefreshSeasonRequests: onRefreshSeasonRequests,
            onRequestSeason: {
                if let number = row.number { onRequestSeasons([number]) }
            },
            onDownloadSeason: {
                beginSeasonDownload(container, title: row.title, episodes: $0)
            },
            onDownloadEpisode: mode == .downloads ? beginEpisodeDownload : nil
        )
    }

    private func beginShowDownload() {
        guard prompt == nil, !isBusy else { return }
        if let batchID = activeShowBatchID {
            Task { await appModel.downloads.pauseBatch(batchID) }
            return
        }
        if let batchID = pausedShowBatchID {
            Task { await appModel.downloads.resumeBatch(batchID) }
            return
        }
        isBusy = true
        Task {
            let profileID = appModel.profiles.activeProfileID
            defer { isBusy = false }
            var batches: [PlozziOSSeasonDownloadPrompt.Batch] = []
            var seen = Set<String>()
            for season in seasons where season.locallyValidatedPlayableSource {
                await viewModel.loadEpisodes(for: season.id)
                guard appModel.profiles.activeProfileID == profileID,
                      appModel.isActiveProfileAuthorized, !Task.isCancelled else { return }
                guard let episodes = viewModel.seasonLoadState(for: season.id)
                    .authoritativeEpisodes else {
                    errorMessage =
                        "Couldn’t load \(season.title). Check the server and try again."
                    return
                }
                let available = SeasonEpisodeList.downloadableEpisodes(from: episodes, for: series)
                    .filter { seen.insert($0.stablePresentationID).inserted }
                if !available.isEmpty {
                    batches.append(.init(season: season, episodes: available))
                }
            }
            let availableLoose = SeasonEpisodeList.downloadableEpisodes(from: looseEpisodes, for: series)
                .filter { seen.insert($0.stablePresentationID).inserted }
            if !availableLoose.isEmpty {
                batches.append(.init(season: series, episodes: availableLoose))
            }

            guard appModel.profiles.activeProfileID == profileID,
                  appModel.isActiveProfileAuthorized, !Task.isCancelled else { return }
            guard !batches.isEmpty else {
                errorMessage = "This show has no episodes available to download."
                return
            }
            prompt = PlozziOSSeasonDownloadPrompt(
                scope: .show(series.title),
                batches: batches
            )
        }
    }

    private func beginSeasonDownload(
        _ season: MediaItem,
        title: SeriesDownloadSeasonTitle,
        episodes: [MediaItem]
    ) {
        guard !episodes.isEmpty, prompt == nil else { return }
        prompt = PlozziOSSeasonDownloadPrompt(
            scope: .season(title), batches: [.init(season: season, episodes: episodes)]
        )
    }

    private func beginEpisodeDownload(_ episodes: [MediaItem]) {
        guard let episode = episodes.first, prompt == nil else { return }
        let spoilers = appModel.settings.spoilers.settings
        let title = spoilers.shouldHideText(for: episode)
            ? String(localized: spoilers.maskedTitle(for: episode)) // l10n:content - stored prompt title
            : episode.title
        prompt = PlozziOSSeasonDownloadPrompt(
            scope: .episode(title),
            batches: [.init(season: series, episodes: episodes)]
        )
    }

    private func performDownload(
        _ prompt: PlozziOSSeasonDownloadPrompt,
        options: [EpisodeDownloadSelection.Option],
        quality: DownloadQuality
    ) async throws {
        guard !options.isEmpty else {
            throw PlozziOSDownloadError.unavailable("Select at least one version.")
        }
        isBusy = true
        defer { isBusy = false }
        if case .episode = prompt.scope, options.count == 1, let option = options.first {
            try await onDownloadEpisode(option.item, quality)
            return
        }
        let batchKind: DownloadBatchKind
        let batchTitle: String
        switch prompt.scope {
        case .season(let title):
            batchKind = .season
            switch title {
            case .content(let value):
                batchTitle = value
            case .localized(var resource):
                resource.locale = locale
                batchTitle = String(localized: resource) // l10n:content - persisted batch label
            }
        case .episode(let title):
            batchKind = .season
            batchTitle = title
        case .show(let title):
            batchKind = .show
            batchTitle = title
        }
        var seen = Set<String>()
        let batches: [PlozziOSSeasonDownloadPrompt.Batch]
        if case .episode = prompt.scope, let batch = prompt.batches.first {
            batches = [.init(season: batch.season, episodes: options.map(\.item))]
        } else {
            batches = prompt.batches.compactMap { batch -> PlozziOSSeasonDownloadPrompt.Batch? in
                let origins = Set(batch.episodes.map(\.stablePresentationID))
                let episodes = options.filter {
                    origins.contains($0.originID) && seen.insert($0.id).inserted
                }.map(\.item)
                return episodes.isEmpty ? nil : .init(season: batch.season, episodes: episodes)
            }
        }
        guard batches.reduce(0, { $0 + $1.episodes.count }) == options.count else {
            throw PlozziOSDownloadError.unavailable("The episode selection changed. Open Downloads and try again.")
        }
        _ = try await onDownloadBatch(
            batches, UUID().uuidString, batchKind, batchTitle, options.count, quality
        )
    }

    private var showBatchRecords: [DownloadedMediaRecord] {
        matchingDownloadRecords(
            downloads: appModel.downloads, episodes: nil, seriesID: series.id,
            sourceAccountID: series.sourceAccountID, seasonNumber: nil
        ).filter { $0.batchKind == .show }
    }

    private var activeShowBatchID: String? {
        showBatchRecords.first { $0.status.isActive }?.batchID
    }

    private var pausedShowBatchID: String? {
        guard activeShowBatchID == nil else { return nil }
        return showBatchRecords.first { $0.status == .paused }?.batchID
    }
}

private struct PlozziOSShowDownloadAction: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let series: MediaItem
    let seasons: [MediaItem]
    let looseEpisodes: [MediaItem]
    let viewModel: ItemDetailViewModel
    let isBusy: Bool
    let onDownload: () -> Void

    private var episodes: [MediaItem]? {
        let librarySeasons = seasons.filter(\.locallyValidatedPlayableSource)
        if librarySeasons.allSatisfy({
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes != nil
        }) {
            let candidates = librarySeasons.flatMap {
                viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
            } + looseEpisodes
            return SeasonEpisodeList.downloadableEpisodes(from: candidates, for: series)
        } else {
            return nil
        }
    }

    var body: some View {
        let episodes = self.episodes
        let records = matchingDownloadRecords(
            downloads: appModel.downloads,
            episodes: episodes,
            seriesID: series.id,
            sourceAccountID: series.sourceAccountID,
            seasonNumber: nil
        )
        let state = downloadCollectionBadgeState(
            records: records,
            expectedCount: episodes?.count,
            scopeKind: .show,
            allEpisodesDownloaded: episodes.map { allDownloadEpisodesCompleted($0, downloads: appModel.downloads) }
        )
        let allRecords = matchingDownloadRecords(
            downloads: appModel.downloads, episodes: nil, seriesID: series.id,
            sourceAccountID: series.sourceAccountID, seasonNumber: nil
        )
        let batch = allRecords.filter { $0.batchKind == .show }
        let action: SeriesDownloadAction = isBusy ? .preparing
            : batch.contains { $0.status.isActive && $0.batchID != nil } ? .pause
            : batch.contains { $0.status == .paused && $0.batchID != nil } ? .resume : .download
        let completedCount = allRecords.filter { $0.status == .completed }.count
        let seasonCount = SeriesDownloadSeasons(
            librarySeasons: seasons, looseEpisodes: looseEpisodes, requestAvailability: nil
        ).rows.count
        PlozziOSShowDownloadActionLabel(
            title: Text(verbatim: series.title),
            seasonCount: seasonCount,
            completedCount: state == nil ? completedCount : 0
        ) {
            PlozziOSDownloadThumbnail(item: series, style: .season)
        } accessory: {
            if state == .completed, !isBusy {
                PlozziOSBulkDownloadActionControl(action: action, state: state)
            } else {
                Button(action: onDownload) {
                    PlozziOSBulkDownloadActionControl(action: action, state: state)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(action.title))
                .disabled(!action.isEnabled)
            }
        }
    }
}

private struct PlozziOSSeasonDownloadRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel

    let row: SeriesDownloadSeason
    let series: MediaItem
    let viewModel: ItemDetailViewModel

    var body: some View {
        let downloadState = self.downloadState
        SeasonDownloadRowContent(
            title: Text(row.title),
            status: row.statusTitle,
            statusSystemImage: row.statusSystemImage,
            showsRequestAction: row.canRequest,
            completedDownloadCount: downloadState == nil ? completedEpisodeCount : 0
        ) {
            PlozziOSSeasonRowArtwork(row: row, series: series)
        } accessory: {
            if let downloadState {
                PlozziOSDownloadControl(state: downloadState)
            }
        }
    }

    private var episodes: [MediaItem]? {
        guard row.librarySeasons.allSatisfy({
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes != nil
        }) else { return nil }
        let candidates = row.librarySeasons.flatMap {
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
        } + row.looseEpisodes
        return SeasonEpisodeList.downloadableEpisodes(from: candidates, for: series)
    }

    private var downloadRecords: [DownloadedMediaRecord] {
        guard row.hasLibraryContent else { return [] }
        guard row.number != nil || episodes != nil else { return [] }
        return matchingDownloadRecords(
            downloads: appModel.downloads,
            episodes: episodes,
            seriesID: row.librarySeasons.first?.seriesID ?? series.id,
            sourceAccountID: row.librarySeasons.first?.sourceAccountID ?? series.sourceAccountID,
            seasonNumber: row.number
        )
    }

    private var downloadState: MediaDownloadBadgeState? {
        downloadCollectionBadgeState(
            records: downloadRecords,
            expectedCount: episodes?.count,
            scopeKind: .season,
            allEpisodesDownloaded: episodes.map { allDownloadEpisodesCompleted($0, downloads: appModel.downloads) }
        )
    }

    private var completedEpisodeCount: Int {
        downloadRecords.filter { $0.status == .completed }.count
    }
}

private enum PlozziOSSeasonDownloadSelection: Equatable {
    case all
    case library(String)
    case loose
}

private enum PlozziOSSeasonEpisodeEntry: Identifiable {
    case roster(SeasonEpisodeRow)
    case library([MediaItem])
    case unavailable(MediaItem)

    var id: String {
        switch self {
        case .roster(let row): "roster:\(row.id)"
        case .library(let items): "library:\(items.first?.stablePresentationID ?? "")"
        case .unavailable(let episode): "unavailable:\(episode.stablePresentationID)"
        }
    }

    var episodeNumber: Int? {
        switch self {
        case .roster(let row): row.episodeNumber
        case .library(let items): items.first?.episodeNumber
        case .unavailable(let episode): episode.episodeNumber
        }
    }
}

private struct PlozziOSSeasonDownloadPicker: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadedMetadataContext: String?
    @State private var isRefreshingEpisodes = false

    let series: MediaItem
    let season: SeriesDownloadSeason
    let selection: PlozziOSSeasonDownloadSelection
    let viewModel: ItemDetailViewModel
    let isBusy: Bool
    let isPreparingBulkDownload: Bool
    let preparingEpisodeIDs: Set<String>
    let mode: PlozziOSSeasonPickerMode
    let requestState: MediaSeasonRequestState?
    let isRequestingSeasons: Bool
    let isRefreshingSeasons: Bool
    let seasonRequestRefreshFailed: Bool
    let requestActingName: String?
    let onRefreshSeasonRequests: () -> Void
    let onRequestSeason: () -> Void
    let onDownloadSeason: ([MediaItem]) -> Void
    let onDownloadEpisode: (([MediaItem]) -> Void)?

    private var selectedLibrarySeasons: [MediaItem] {
        switch selection {
        case .all: season.librarySeasons
        case .library(let id): season.librarySeasons.filter { $0.stablePresentationID == id }
        case .loose: []
        }
    }

    private var selectionIsAvailable: Bool {
        if case .library = selection { return !selectedLibrarySeasons.isEmpty }
        return true
    }

    private var episodeContainerKey: String {
        let containers = season.librarySeasons.map(\.stablePresentationID).joined(separator: "|")
        return "\(series.stablePresentationID)|\(season.id)|\(containers)|\(needsLooseEpisodeLoad)"
    }

    private var hasLoadedLibrary: Bool {
        season.librarySeasons.allSatisfy {
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes != nil
        } && (!needsLooseEpisodeLoad || viewModel.seasonLoadState(for: series.id).authoritativeEpisodes != nil)
    }

    private var needsLooseEpisodeLoad: Bool {
        !season.looseEpisodes.isEmpty || season.librarySeasons.isEmpty
    }

    private var libraryLoadFailed: Bool {
        let containers = season.librarySeasons.map(\.id) + (needsLooseEpisodeLoad ? [series.id] : [])
        return containers.contains {
            if case .failed = viewModel.seasonLoadState(for: $0) { return true }
            return false
        }
    }

    private var libraryEpisodes: [MediaItem] {
        let nested = season.librarySeasons.flatMap {
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
        }
        let loose = needsLooseEpisodeLoad
            ? (viewModel.seasonLoadState(for: series.id).authoritativeEpisodes ?? []).filter {
                $0.kind == .episode && $0.seasonNumber == season.number
            }
            : []
        return nested + loose
    }

    private var selectedEpisodeIDs: Set<String> {
        let candidates: [MediaItem]
        switch selection {
        case .all:
            candidates = libraryEpisodes
        case .library:
            candidates = selectedLibrarySeasons.flatMap {
                viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
            }
        case .loose:
            candidates = (viewModel.seasonLoadState(for: series.id).authoritativeEpisodes ?? [])
                .filter { $0.kind == .episode && $0.seasonNumber == season.number }
        }
        return Set(SeasonEpisodeList.downloadableEpisodes(from: candidates, for: series).map(\.stablePresentationID))
    }

    private var navigationTitle: Text {
        switch selection {
        case .all: Text(season.title)
        case .loose: Text("Other Episodes")
        case .library:
            selectedLibrarySeasons.first.map { Text(verbatim: $0.title) } ?? Text(season.title)
        }
    }

    private var metadataContext: String {
        "\(appModel.plozziOSSeasonRequestContextID)|\(SeasonRequestState.itemKey(for: series))|\(season.id)"
    }

    private var isCurrentSeries: Bool {
        viewModel.state.value.map {
            SeasonRequestState.itemKey(for: $0.item) == SeasonRequestState.itemKey(for: series)
        } == true
    }

    private var metadataState: SeasonEpisodeRosterLoadState {
        guard mode == .requests, let number = season.number else { return .unavailable }
        guard loadedMetadataContext == metadataContext else { return .loading }
        return viewModel.seasonEpisodeRosterState(for: number)
    }

    var body: some View {
        Group {
            if !selectionIsAvailable {
                ContentUnavailableView(
                    "Season Changed", systemImage: "arrow.clockwise",
                    description: Text("Go back and select a current season version.")
                )
            } else if libraryLoadFailed {
                ContentUnavailableView {
                    Label("Couldn’t Load Episodes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Check the server and try again.")
                } actions: {
                    Button("Try Again") {
                        Task { await loadLibrary(forceRefresh: true) }
                    }
                }
            } else if !hasLoadedLibrary {
                ProgressView("Loading Episodes")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let episodes = SeasonEpisodeList(
                    series: series, seasonNumber: season.number,
                    libraryEpisodes: libraryEpisodes, roster: metadataState.roster
                )
                let downloadable = mode == .downloads ? downloadableEpisodes(in: episodes) : []
                let entries = episodeEntries(in: episodes)
                SettingsGroupedSheetList {
                    Section {
                        if !downloadable.isEmpty {
                            PlozziOSSeasonDownloadAction(
                                episodes: downloadable,
                                series: series,
                                artworkItem: selectedLibrarySeasons.first ?? series,
                                seasonNumber: season.number,
                                title: Text(season.title),
                                episodeCount: episodes.coverage?.total ?? entries.count,
                                isBusy: isPreparingBulkDownload,
                                isRefreshing: isRefreshingEpisodes,
                                onDownload: onDownloadSeason
                            )
                        }
                        if mode == .requests, (season.number ?? 0) > 0 {
                            SeasonEpisodeRequestControls(
                                state: requestState,
                                hasUnavailableEpisodes: requestState?.hasConfirmedGaps == true
                                    || episodes.coverage?.hasGapsOtherThanUnaired == true,
                                isSubmitting: isRequestingSeasons,
                                isRefreshing: isRefreshingSeasons || isRefreshingEpisodes,
                                refreshFailed: seasonRequestRefreshFailed,
                                actingName: requestActingName,
                                managementURL: appModel.seerService.mediaManagementURL(for: series),
                                onRefresh: onRefreshSeasonRequests,
                                onRequest: onRequestSeason
                            )
                        }
                        if case .failed(let reason, let status) = metadataState {
                            VStack(alignment: .leading, spacing: 12) {
                                InlineErrorMessage(Text(reason.message))
                                ContentFailureActions(report: .seasonEpisodes(reason, httpStatus: status)) {
                                    Task { await loadMetadata(forceRefresh: true) }
                                }
                                .labelStyle(.titleAndIcon)
                            }
                        }
                    } header: {
                        SeasonEpisodeCoverageHeader(
                            coverage: episodes.coverage,
                            isLoading: metadataState == .loading || metadataState == .notLoaded,
                            hasNumberingConflict: episodes.hasNumberingConflict
                        )
                    }
                    Section("Episodes") {
                        ForEach(entries) { entry in
                            switch entry {
                            case .roster(let row):
                                PlozziOSSeasonEpisodeRow(
                                    row: row,
                                    selectedEpisodeIDs: selectedEpisodeIDs,
                                    preparingEpisodeIDs: preparingEpisodeIDs,
                                    isBusy: isBusy || isRefreshingEpisodes,
                                    onDownload: onDownloadEpisode
                                )
                            case .library(let items):
                                if let episode = items.first {
                                    PlozziOSEpisodeDownloadRow(
                                        episode: episode, alternatives: items,
                                        preparingEpisodeIDs: preparingEpisodeIDs,
                                        isBusy: isBusy || isRefreshingEpisodes,
                                        onDownload: onDownloadEpisode
                                    )
                                }
                            case .unavailable(let episode):
                                PlozziOSUnavailableEpisodeRow(episode: episode)
                            }
                        }
                        if entries.isEmpty {
                            Text("No episode information is available for this season.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .contentMargins(.top, 12, for: .scrollContent)
                .listSectionSpacing(16)
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SeasonRequestRefreshButton(
                    isRefreshing: isRefreshingEpisodes || isRefreshingSeasons,
                    isSubmitting: isBusy || isRequestingSeasons,
                    onRefresh: { Task { await refresh() } }
                )
                .accessibilityLabel(mode == .requests ? Text("Refresh Episodes and Season Status") : Text("Refresh Episodes"))
            }
        }
        .task(id: "\(episodeContainerKey)|\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await loadLibrary(forceRefresh: false)
        }
        .task(id: "\(metadataContext)|\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await loadMetadata(forceRefresh: loadedMetadataContext != metadataContext)
        }
    }

    private func downloadableEpisodes(in list: SeasonEpisodeList) -> [MediaItem] {
        var seen = Set<String>()
        let selection = selectedEpisodeIDs
        return list.rows.flatMap(\.libraryEpisodes).filter {
            !$0.opensExternalSource && selection.contains($0.stablePresentationID)
                && seen.insert($0.stablePresentationID).inserted
        }
    }

    private func episodeEntries(in list: SeasonEpisodeList) -> [PlozziOSSeasonEpisodeEntry] {
        let libraryRows: [PlozziOSSeasonEpisodeEntry]
        if list.coverage == nil {
            libraryRows = EpisodeDownloadSelection.groupedItems(
                downloadableEpisodes(in: list)
            ).map(PlozziOSSeasonEpisodeEntry.library)
        } else {
            libraryRows = list.rows.map(PlozziOSSeasonEpisodeEntry.roster)
        }
        let entries = libraryRows
            + upcomingPlaceholders(in: list).map(PlozziOSSeasonEpisodeEntry.unavailable)
        return entries.sorted {
            let lhs = $0.episodeNumber ?? Int.max
            let rhs = $1.episodeNumber ?? Int.max
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
    }

    private func upcomingPlaceholders(in list: SeasonEpisodeList) -> [MediaItem] {
        guard list.coverage == nil else { return [] }
        let unavailable = libraryEpisodes.filter {
            $0.kind == .episode && !$0.locallyValidatedPlayableSource
        }
        let scheduled = SeriesUpcoming.placeholders(
            for: season.number, seriesID: series.id, seriesTitle: series.title,
            ownedEpisodes: libraryEpisodes,
            schedule: viewModel.upcomingEpisodes(for: season.librarySeasons.map(\.id)), seriesArtwork: series
        )
        var seen = Set<String>()
        return (unavailable + scheduled).filter { seen.insert($0.stablePresentationID).inserted }
    }

    private func loadLibrary(forceRefresh: Bool) async {
        let context = metadataContext
        guard isCurrentSeries, !Task.isCancelled else { return }
        if needsLooseEpisodeLoad {
            await viewModel.loadEpisodes(for: series.id, forceRefresh: forceRefresh)
        }
        for librarySeason in season.librarySeasons {
            guard !Task.isCancelled, isCurrentSeries, context == metadataContext else { return }
            await viewModel.loadEpisodes(for: librarySeason.id, forceRefresh: forceRefresh)
        }
    }

    private func loadMetadata(forceRefresh: Bool) async {
        guard mode == .requests, let number = season.number, isCurrentSeries, !Task.isCancelled else { return }
        let context = metadataContext
        await viewModel.loadSeasonEpisodeRoster(for: number, forceRefresh: forceRefresh)
        guard !Task.isCancelled, isCurrentSeries, context == metadataContext else { return }
        loadedMetadataContext = context
    }

    private func refresh() async {
        let context = metadataContext
        isRefreshingEpisodes = true
        defer { isRefreshingEpisodes = false }
        if mode == .requests { onRefreshSeasonRequests() }
        await loadLibrary(forceRefresh: true)
        guard !Task.isCancelled, isCurrentSeries, context == metadataContext else { return }
        await loadMetadata(forceRefresh: true)
    }
}

private struct PlozziOSSeasonDownloadAction: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let episodes: [MediaItem]
    let series: MediaItem
    let artworkItem: MediaItem
    let seasonNumber: Int?
    let title: Text
    let episodeCount: Int
    let isBusy: Bool
    let isRefreshing: Bool
    let onDownload: ([MediaItem]) -> Void

    var body: some View {
        let records = matchingDownloadRecords(
            downloads: appModel.downloads,
            episodes: episodes,
            seriesID: series.id,
            sourceAccountID: series.sourceAccountID,
            seasonNumber: seasonNumber
        )
        let batchRecords = records.filter { $0.batchKind == .season }
        let activeBatchID = batchRecords.first { $0.status.isActive }?.batchID
        let pausedBatchID = batchRecords.first { $0.status == .paused }?.batchID
        let action: SeriesDownloadAction = isBusy ? .preparing
            : activeBatchID != nil ? .pause
            : pausedBatchID != nil ? .resume : .download
        let state = downloadCollectionBadgeState(
            records: records, expectedCount: episodes.count, scopeKind: .season,
            allEpisodesDownloaded: allDownloadEpisodesCompleted(episodes, downloads: appModel.downloads)
        )
        PlozziOSSeasonDownloadActionLabel(title: title, episodeCount: episodeCount) {
            PlozziOSDownloadThumbnail(item: artworkItem, style: .season)
        } accessory: {
            if state == .completed, !isBusy {
                PlozziOSBulkDownloadActionControl(action: action, state: state)
            } else {
                Button {
                    if let activeBatchID {
                        Task { await appModel.downloads.pauseBatch(activeBatchID) }
                    } else if let pausedBatchID {
                        Task { await appModel.downloads.resumeBatch(pausedBatchID) }
                    } else {
                        onDownload(episodes)
                    }
                } label: {
                    PlozziOSBulkDownloadActionControl(action: action, state: state)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(action.title))
                .disabled(!action.isEnabled || isRefreshing)
            }
        }
    }
}

struct PlozziOSSeasonDownloadActionLabel<Artwork: View, Accessory: View>: View {
    let title: Text
    let episodeCount: Int
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let accessory: Accessory

    var body: some View {
        PlozziOSBulkDownloadActionLabel(title: title) {
            Text(
                "Episodes: \(episodeCount.formatted())",
                comment: "Episode count in the season download header. %@ is the total number of episodes in the season."
            )
        } artwork: {
            artwork
        } accessory: {
            accessory
        }
    }
}

struct PlozziOSShowDownloadActionLabel<Artwork: View, Accessory: View>: View {
    let title: Text
    let seasonCount: Int
    let completedCount: Int
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let accessory: Accessory

    var body: some View {
        PlozziOSBulkDownloadActionLabel(title: title) {
            if seasonCount > 0 {
                Text(
                    "Seasons: \(seasonCount.formatted())",
                    comment: "Season count in the whole-show download header. %@ is the number of distinct seasons available in the library, including specials."
                )
            }
            if completedCount > 0 {
                Text("Downloaded: \(completedCount.formatted())")
            }
        } artwork: {
            artwork
        } accessory: {
            accessory
        }
    }
}

private struct PlozziOSBulkDownloadActionLabel<Details: View, Artwork: View, Accessory: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: Text
    @ViewBuilder let details: Details
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let accessory: Accessory

    var body: some View {
        let summary = VStack(alignment: .leading, spacing: 3) {
            title
                .foregroundStyle(.primary)
            details
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    artwork.accessibilityHidden(true)
                    summary
                    accessory.fixedSize(horizontal: true, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    artwork.accessibilityHidden(true)
                    summary
                }
                ViewThatFits(in: .horizontal) {
                    accessory.fixedSize(horizontal: true, vertical: true)
                    accessory
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

struct PlozziOSBulkDownloadActionControl: View {
    let action: SeriesDownloadAction
    let state: MediaDownloadBadgeState?

    var body: some View {
        HStack(spacing: 0) {
            PlozziOSDownloadControl(
                state: state, isPreparing: action == .preparing,
                showsPauseIcon: action == .pause, showsResumeIcon: action == .resume
            )
            Group {
                if state == .completed, action != .preparing {
                    Text("Downloaded")
                } else {
                    switch action {
                    case .download:
                        Text(
                            "Download All",
                            comment: "Button to download every available episode in the selected show, season, or season version."
                        )
                    case .pause: Text("Pause All")
                    case .resume: Text("Resume All")
                    case .preparing: Text("Preparing Download")
                    }
                }
            }
            .font(.subheadline)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.primary)
    }
}

struct PlozziOSSeasonEpisodeRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let row: SeasonEpisodeRow
    let selectedEpisodeIDs: Set<String>
    let preparingEpisodeIDs: Set<String>
    let isBusy: Bool
    let onDownload: (([MediaItem]) -> Void)?

    var body: some View {
        let selected = row.libraryEpisodes.filter { selectedEpisodeIDs.contains($0.stablePresentationID) }
        if selected.isEmpty {
            let spoilers = appModel.settings.spoilers.settings
            SeasonEpisodeRowContent(
                number: row.episodeNumber,
                title: spoilers.isEnabled ? nil : row.metadata?.title
            ) {
                SeasonEpisodeRowArtwork(showsMediaEdge: false) {
                    if row.libraryEpisodes.isEmpty {
                        PlozziOSSeasonPickerArtwork(
                            references: row.metadata?.stillURL.map { [.remote($0)] } ?? [],
                            variant: .landscapeCard, isMissing: true,
                            spoilerMode: spoilers.isEnabled ? spoilers.mode : nil
                        )
                    } else {
                        MediaArtworkPlaceholder(glyphSize: 16, symbol: .media)
                    }
                }
                .environment(\.plozzArtworkArea, .episodes)
            } status: {
                if row.libraryEpisodes.isEmpty {
                    SeasonEpisodeAvailabilityLabel(
                        availability: row.availability,
                        airDate: row.metadata?.airDate
                    )
                } else {
                    SeasonEpisodeAvailabilityLabel(
                        availability: .inLibrary, title: "Available in Another Version"
                    )
                }
            } accessory: {}
        } else {
            VStack(alignment: .leading, spacing: 12) {
                let groups = EpisodeDownloadSelection.groupedItems(selected)
                ForEach(groups.indices, id: \.self) { index in
                    if let episode = groups[index].first {
                        PlozziOSEpisodeDownloadRow(
                            episode: episode, alternatives: groups[index],
                            displayedEpisodeNumber: row.episodeNumber,
                            preparingEpisodeIDs: preparingEpisodeIDs,
                            isBusy: isBusy, onDownload: onDownload
                        )
                    }
                }
            }
        }
    }
}

private struct PlozziOSUnavailableEpisodeRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let episode: MediaItem

    private var stillReferences: [ArtworkReference] {
        var references = episode.artworkSelections.first { $0.placement == .episodeThumbnail }?.references ?? []
        if let poster = episode.posterURL, poster != episode.seriesPosterURL {
            references.append(.remote(poster))
        }
        return episode.libraryArtworkReferences(references)
    }

    var body: some View {
        let spoilers = appModel.settings.spoilers.settings
        SeasonEpisodeRowContent(
            number: episode.episodeNumber,
            title: spoilers.shouldHideText(for: episode) ? nil : episode.title
        ) {
            SeasonEpisodeRowArtwork(showsMediaEdge: false) {
                PlozziOSSeasonPickerArtwork(
                    references: stillReferences,
                    variant: .landscapeCard, isMissing: true,
                    spoilerMode: spoilers.shouldHideThumbnail(for: episode) ? spoilers.mode : nil
                )
            }
            .environment(\.plozzArtworkArea, .episodes)
        } status: {
            SeasonEpisodeAvailabilityLabel(
                availability: .scheduled(
                    airDate: episode.scheduledAirDate ?? episode.releaseDate,
                    hasTime: episode.scheduledAirDateHasTime,
                    calendarDayStoredInUTC: episode.scheduledAirDate == nil
                ),
                airDate: episode.scheduledAirDate ?? episode.releaseDate,
                calendarDayStoredInUTC: episode.scheduledAirDate == nil
            )
        } accessory: {}
    }
}

private struct PlozziOSEpisodeDownloadRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let episode: MediaItem
    var alternatives: [MediaItem] = []
    var displayedEpisodeNumber: Int? = nil
    var preparingEpisodeIDs: Set<String> = []
    let isBusy: Bool
    let onDownload: (([MediaItem]) -> Void)?

    var body: some View {
        let record = onDownload == nil ? nil : currentDownloadRecord
        let isPreparing = !preparingEpisodeIDs.isEmpty && downloadItems.contains { preparingEpisodeIDs.contains($0.stablePresentationID) }
        SeasonEpisodeRowContent(
            number: displayedEpisodeNumber ?? episode.episodeNumber,
            title: appModel.settings.spoilers.settings.shouldHideText(for: episode) ? nil : episode.title,
            reservesStatusSpace: true,
            showsStatus: onDownload == nil || isPreparing || record != nil
        ) {
            PlozziOSDownloadThumbnail(
                item: episode,
                style: .episode
            )
        } status: {
            if isPreparing {
                Text("Preparing Download")
            } else if let record {
                downloadStatusText(for: record)
            } else {
                SeasonEpisodeAvailabilityLabel(availability: .inLibrary)
            }
        } accessory: {
            if let onDownload {
                downloadAccessory(record: record, isPreparing: isPreparing, onDownload: onDownload)
            }
        }
        .task(id: "\(episode.sourceAccountID ?? "")|\(episode.id)") {
            guard onDownload != nil, let provider = appModel.provider(for: episode) else { return }
            await appModel.downloads.refreshReducedQualitySupport(for: episode, provider: provider)
        }
    }

    @ViewBuilder
    private func downloadAccessory(
        record: DownloadedMediaRecord?, isPreparing: Bool, onDownload: @escaping ([MediaItem]) -> Void
    ) -> some View {
        if isPreparing {
            PlozziOSDownloadControl(isPreparing: true)
        } else if let record {
            if record.status == .queued || record.status == .preparing || record.status == .downloading {
                Button {
                    Task { await appModel.downloads.pause(record) }
                } label: {
                    PlozziOSDownloadControl(state: record.badgeState, showsPauseIcon: true)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel("Pause Download")
            } else if record.status == .paused || record.status == .failed {
                Button {
                    Task { await appModel.downloads.resume(record) }
                } label: {
                    PlozziOSDownloadControl(
                        state: record.badgeState, showsResumeIcon: true, fallbackSystemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel("Resume Download")
            } else if let state = record.badgeState {
                let profileID = appModel.profiles.activeProfileID
                PlozziOSRemoveDownloadButton {
                    Task { await appModel.removeConfirmedDownload(record, profileID: profileID) }
                } label: {
                    PlozziOSDownloadControl(state: state)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .id("\(profileID):\(record.identityKey)")
                .contextMenu {
                    if alternatives.count > 1 || episode.hasMultipleVersions {
                        Button("Choose Versions") { onDownload(downloadItems) }
                    }
                }
            }
        } else {
            Button {
                onDownload(downloadItems)
            } label: {
                PlozziOSDownloadControl()
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel(Text("Download \(displayTitle)"))
        }
    }

    private var displayTitle: Text {
        let spoilers = appModel.settings.spoilers.settings
        if spoilers.shouldHideText(for: episode) {
            if let number = displayedEpisodeNumber ?? episode.episodeNumber {
                return Text("Episode \(number)")
            }
            return Text(spoilers.maskedTitle(for: episode))
        }
        return Text(verbatim: episode.title)
    }

    private var currentDownloadRecord: DownloadedMediaRecord? {
        downloadItems.lazy.compactMap {
            appModel.downloads.cachedRecord(forSelectedVersionOf: $0)
        }.first
    }

    private var downloadItems: [MediaItem] { alternatives.isEmpty ? [episode] : alternatives }

    @ViewBuilder
    private func downloadStatusText(
        for record: DownloadedMediaRecord
    ) -> some View {
        switch record.status {
        case .queued:
            Text("Queued")
        case .preparing:
            if let fraction = record.preparationFraction {
                Text("Preparing on server ") + Text(
                    fraction,
                    format: .percent.precision(.fractionLength(0))
                )
            } else {
                Text("Preparing on server")
            }
        case .downloading:
            downloadingStatusText(for: record)
        case .paused:
            Text("Paused")
        case .failed:
            Text("Download Failed")
        case .completed:
            Text("Downloaded")
        }
    }

    @ViewBuilder
    private func downloadingStatusText(
        for record: DownloadedMediaRecord
    ) -> some View {
        if let fraction = record.fractionCompleted {
            Text(fraction, format: .percent.precision(.fractionLength(0)))
                + (transferMetricsText(for: record, includesSeparator: true) ?? Text(verbatim: ""))
        } else {
            transferMetricsText(for: record, includesSeparator: false) ?? Text("Downloading")
        }
    }

    private func transferMetricsText(
        for record: DownloadedMediaRecord,
        includesSeparator: Bool
    ) -> Text? {
        guard let metrics = appModel.downloads.transferMetrics(for: record),
              metrics.bytesPerSecond > 0 else {
            return nil
        }
        var detail = metrics.bytesPerSecond.formatted(
            .byteCount(style: .file)
        ) + "/s"
        if let eta = metrics.estimatedTimeRemaining, eta >= 1 {
            detail += " • " + Duration.seconds(eta).formatted(
                .units(
                    allowed: [.hours, .minutes],
                    width: .abbreviated,
                    maximumUnitCount: 2
                )
            ) + " remaining"
        }
        return Text(verbatim: (includesSeparator ? " • " : "") + detail)
    }
}

struct PlozziOSDownloadThumbnail: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.locale) private var locale

    enum Style {
        case season
        case episode
    }

    let item: MediaItem
    let style: Style
    var fallbackPoster: URL? = nil

    @ViewBuilder
    var body: some View {
        let showsMediaEdge = MediaArtworkPlaceholder.Symbol(for: item) == .playback
        switch style {
        case .season:
            SeasonDownloadRowArtwork(showsMediaEdge: showsMediaEdge) {
                FallbackAsyncImage(
                    references: item.artworkReferences(for: .poster) + (fallbackPoster.map { [.remote($0)] } ?? []),
                    variant: .posterCard,
                    asyncFallbackURL: { [language = locale.identifier] in
                        await ArtworkRouter.shared.artworkURL(.poster, for: item, language: language)
                    },
                    pinIdentity: item.stablePresentationID
                ) {
                    MediaArtworkPlaceholder(glyphSize: 16, symbol: .init(for: item))
                }
            }

        case .episode:
            let spoilers = appModel.settings.spoilers.settings
            SeasonEpisodeRowArtwork(showsMediaEdge: showsMediaEdge) {
                if spoilers.shouldHideThumbnail(for: item), spoilers.mode == .placeholder {
                    MediaArtworkPlaceholder(glyphSize: 16, symbol: .init(for: item))
                } else {
                    FallbackAsyncImage(
                        references: item.artworkReferences(for: .episodeThumbnail),
                        variant: .landscapeCard,
                        asyncFallbackURL: {
                            await ArtworkRouter.shared.artworkURL(.thumbnail, for: item)
                        },
                        pinIdentity: item.stablePresentationID
                    ) {
                        MediaArtworkPlaceholder(glyphSize: 16, symbol: .init(for: item))
                    }
                    .blur(radius: spoilers.shouldHideThumbnail(for: item) ? 10 : 0)
                }
            }
            .environment(\.plozzArtworkArea, .episodes)
        }
    }
}

struct PlozziOSDownloadControl: View {
    var state: MediaDownloadBadgeState?
    var isPreparing = false
    var showsPauseIcon = false
    var showsResumeIcon = false
    var fallbackSystemImage = "arrow.down"

    var body: some View {
        ZStack {
            if isPreparing {
                ProgressView()
                    .controlSize(.small)
                    .tint(.primary)
                    .accessibilityLabel("Preparing Download")
            } else if let state {
                statusIcon(state)
                    .overlay {
                        if showsPauseIcon, case .inProgress = state {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                        } else if showsResumeIcon, case .paused = state {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                Image(systemName: "\(fallbackSystemImage).circle")
                    .font(.system(size: 25, weight: .regular))
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Download")
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }

    @ViewBuilder
    private func statusIcon(_ state: MediaDownloadBadgeState) -> some View {
        switch state {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 25, weight: .regular))
                .foregroundStyle(.green)
                .accessibilityLabel("Downloaded")
        case .inProgress(let fraction):
            if let fraction {
                PlozziOSTransferProgressRing(fraction: fraction)
                    .frame(width: 25, height: 25)
                    .accessibilityLabel(Text(MediaDownloadDestination.current.downloadingTitle))
                    .accessibilityValue(
                        Text(
                            fraction,
                            format: .percent.precision(.fractionLength(0))
                        )
                    )
            } else if showsPauseIcon {
                Circle()
                    .stroke(Color.primary.opacity(0.25), lineWidth: 3)
                    .frame(width: 25, height: 25)
                    .accessibilityLabel(Text(MediaDownloadDestination.current.downloadingTitle))
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(.primary)
                    .accessibilityLabel(Text(MediaDownloadDestination.current.downloadingTitle))
            }
        case .paused(let fraction):
            if let fraction {
                PlozziOSTransferProgressRing(fraction: fraction)
                    .frame(width: 25, height: 25)
                    .accessibilityLabel("Download Paused")
                    .accessibilityValue(
                        Text(
                            fraction,
                            format: .percent.precision(.fractionLength(0))
                        )
                    )
            } else {
                if showsResumeIcon {
                    Circle()
                        .stroke(Color.primary.opacity(0.25), lineWidth: 3)
                        .frame(width: 25, height: 25)
                        .accessibilityLabel("Download Paused")
                } else {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 25, weight: .regular))
                        .foregroundStyle(.primary)
                        .accessibilityLabel("Download Paused")
                }
            }
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 25, weight: .regular))
                .foregroundStyle(.orange)
                .accessibilityLabel("Download Failed")
        }
    }

}

struct SeasonRequestToolbarIcon: View {
    let symbol: String
    let progress: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared: Bool

    init(symbol: String, progress: Double?, animateEntrance: Bool) {
        self.symbol = symbol
        self.progress = progress
        _appeared = State(initialValue: !animateEntrance)
    }

    var body: some View {
        Image(systemName: progress == nil ? symbol : "plus.circle")
            .opacity(progress == nil ? 1 : 0)
            .overlay {
                if let progress {
                    PlozziOSTransferProgressRing(fraction: progress, lineWidth: 2).padding(2)
                }
            }
            .opacity(appeared || reduceMotion ? 1 : 0)
            .scaleEffect(appeared || reduceMotion ? 1 : 0.75)
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: appeared)
            .onAppear { appeared = true }
    }
}

private struct PlozziOSTransferProgressRing: View {
    let fraction: Double
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle()
                .stroke(.primary.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(fraction, 0.02))
                .stroke(
                    .primary,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: fraction)
        }
    }
}

@MainActor
private func matchingDownloadRecords(
    downloads: PlozziOSDownloadsModel,
    episodes: [MediaItem]?,
    seriesID: String?,
    sourceAccountID: String?,
    seasonNumber: Int?
) -> [DownloadedMediaRecord] {
    if let episodes {
        let candidates = episodes.flatMap { episode in
            [episode] + PlayerVersionSelection.versions(for: episode).compactMap {
                PlayerVersionSelection.selecting($0.id, in: episode)
            }
        }
        var seen = Set<String>()
        return candidates.compactMap {
            downloads.cachedRecord(forSelectedVersionOf: $0)
        }.filter { seen.insert($0.identityKey).inserted }
    }
    guard let seriesID else { return [] }
    return downloads.records.filter { record in
        record.snapshot.seriesID == seriesID
            && (sourceAccountID == nil
                || record.snapshot.sourceAccountID == sourceAccountID)
            && (seasonNumber == nil
                || record.snapshot.seasonNumber == seasonNumber)
    }
}

@MainActor
private func allDownloadEpisodesCompleted(
    _ episodes: [MediaItem], downloads: PlozziOSDownloadsModel
) -> Bool {
    let groups = EpisodeDownloadSelection.groupedItems(episodes)
    return !groups.isEmpty && groups.allSatisfy {
        matchingDownloadRecords(
            downloads: downloads, episodes: $0, seriesID: nil,
            sourceAccountID: nil, seasonNumber: nil
        ).contains { $0.status == .completed }
    }
}

private func downloadCollectionBadgeState(
    records: [DownloadedMediaRecord],
    expectedCount: Int?,
    scopeKind: DownloadBatchKind,
    allEpisodesDownloaded: Bool? = nil
) -> MediaDownloadBadgeState? {
    guard !records.isEmpty else { return nil }
    let explicitBatch = records.filter {
        $0.batchKind == scopeKind && $0.batchID != nil
    }
    let activeBatchID = explicitBatch.first(where: {
        $0.status == .queued
            || $0.status == .preparing
            || $0.status == .downloading
            || $0.status == .paused
            || $0.status == .failed
    })?.batchID
    let progressRecords = activeBatchID.map { id in
        records.filter { $0.batchID == id }
    } ?? []
    let progressExpectedCount =
        progressRecords.first?.batchExpectedCount
        ?? expectedCount
        ?? progressRecords.count
    func visibleFraction(_ record: DownloadedMediaRecord) -> Double? {
        record.status == .preparing
            ? record.preparationFraction
            : record.fractionCompleted
    }
    let hasUnknownProgress = progressRecords.contains {
        $0.status != .completed && visibleFraction($0) == nil
    }
    let fraction: Double? = hasUnknownProgress
        ? nil
        : progressRecords.reduce(0.0) { partial, record in
            partial + (visibleFraction(record)
                ?? (record.status == .completed ? 1 : 0))
        } / Double(max(1, progressExpectedCount))

    if progressRecords.contains(where: { $0.status == .failed }) {
        return .failed
    }
    if progressRecords.contains(where: {
        $0.status == .queued
            || $0.status == .preparing
            || $0.status == .downloading
    }) {
        return .inProgress(fraction: fraction)
    }
    if progressRecords.contains(where: { $0.status == .paused }) {
        return .paused(fraction: fraction)
    }
    if allEpisodesDownloaded == true, records.allSatisfy({ $0.status == .completed }) {
        return .completed
    }
    if allEpisodesDownloaded == nil, let expectedCount,
       expectedCount > 0,
       records.count == expectedCount,
       records.allSatisfy({ $0.status == .completed }) {
        return .completed
    }
    return nil
}

struct PlozziOSSeasonDownloadPrompt: Identifiable {
    var isBulk: Bool {
        if case .episode = scope { return false }
        return true
    }

    var preparingEpisodeIDs: Set<String> {
        guard !isBulk else { return [] }
        return Set(batches.flatMap(\.episodes).map(\.stablePresentationID))
    }

    struct Batch {
        let season: MediaItem
        let episodes: [MediaItem]
    }

    enum Scope {
        case season(SeriesDownloadSeasonTitle)
        case show(String)
        case episode(String)
    }

    let scope: Scope
    let batches: [Batch]

    var id: String { batches.map(\.season.id).joined(separator: "|") }

    var title: Text {
        switch scope {
        case .season(let title):
            Text(title)
        case .show(let title), .episode(let title):
            Text(verbatim: title)
        }
    }

}
#endif
