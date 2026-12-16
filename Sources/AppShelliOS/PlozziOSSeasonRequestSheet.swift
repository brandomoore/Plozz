#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI

/// The request-only season manager shared by Home and detail heroes.
struct PlozziOSSeasonRequestSheet: View {
    @Environment(\.dismiss) private var dismiss
    let series: MediaItem
    let availability: MediaRequestAvailability?
    let isRequesting: Bool
    let isRefreshing: Bool
    let refreshFailed: Bool
    let actingName: String?
    let onRefresh: () -> Void
    let onRequest: ([Int]) -> Void

    var body: some View {
        let seasons = SeriesDownloadSeasons(
            librarySeasons: [], looseEpisodes: [], requestAvailability: availability
        )
        NavigationStack {
            SettingsGroupedSheetList {
                SeriesDownloadActions(
                    hasDownloads: false, canRequestSeasons: true,
                    availability: seasons.requestAvailability,
                    isSubmitting: isRequesting, isRefreshing: isRefreshing,
                    refreshFailed: refreshFailed, actingName: actingName,
                    onRefresh: onRefresh, onRequest: onRequest
                ) {
                    EmptyView()
                }
                if !seasons.rows.isEmpty {
                    Section {
                        ForEach(seasons.rows) { row in
                            PlozziOSSeasonRequestRow(
                                row: row, series: series, isRequesting: isRequesting, onRequest: onRequest
                            )
                        }
                    } header: {
                        Text(verbatim: series.title).textCase(nil)
                    }
                }
            }
            .contentMargins(.top, 12, for: .scrollContent)
            .listSectionSpacing(16)
            .navigationTitle("Requests")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SeasonRequestRefreshButton(
                        isRefreshing: isRefreshing, isSubmitting: isRequesting, onRefresh: onRefresh
                    )
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

struct PlozziOSSeasonRequestRow: View {
    let row: SeriesDownloadSeason
    let series: MediaItem
    let isRequesting: Bool
    let onRequest: ([Int]) -> Void

    var body: some View {
        if row.canRequest, let number = row.number {
            MediaRequestButton(isSubmitting: isRequesting) { onRequest([number]) } label: { loading in
                label(loading: loading)
                    .accessibilityValue(Text(row.statusTitle), isEnabled: !loading)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Request \(Text(row.title))"))
        } else {
            label(loading: false)
        }
    }

    private func label(loading: Bool) -> some View {
        let title: Text
        let status: LocalizedStringResource
        if let state = row.requestState, state.isAwaitingRelease(), let premiere = state.premiereDate {
            title = Text("\(Text(row.title)) · Requested")
            status = "Premieres \(premiere, format: Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt))"
        } else {
            title = Text(row.title)
            status = row.statusTitle
        }
        return SeasonDownloadRowContent(
            title: title, status: status,
            statusSystemImage: row.statusSystemImage,
            showsRequestAction: row.canRequest, isRequesting: loading, completedDownloadCount: 0
        ) {
            PlozziOSSeasonRowArtwork(row: row, series: series)
        } accessory: {
            EmptyView()
        }
    }
}

struct PlozziOSSeasonRowArtwork: View {
    let row: SeriesDownloadSeason
    let series: MediaItem

    var body: some View {
        if let librarySeason = row.librarySeasons.first {
            PlozziOSDownloadThumbnail(item: librarySeason, style: .season, fallbackPoster: row.requestState?.posterURL)
        } else {
            let coverage = row.requestState?.coverageStatus
            let missing = !row.hasLibraryContent && coverage != .available && coverage != .partiallyAvailable
            SeasonDownloadRowArtwork(showsMediaEdge: false) {
                PlozziOSSeasonPickerArtwork(
                    references: (row.requestState?.posterURL.map { [.remote($0)] } ?? [])
                        + series.artworkReferences(for: .poster)
                        + (row.catalogSeriesPosterURL.map { [.remote($0)] } ?? []),
                    variant: .posterCard, isMissing: missing
                )
            }
        }
    }
}

struct PlozziOSSeasonPickerArtwork: View {
    let references: [ArtworkReference]
    let variant: ArtworkImageVariant
    let isMissing: Bool
    var spoilerMode: SpoilerSettings.Mode?

    var body: some View {
        let outline = MediaArtworkPlaceholder(symbol: .media).opacity(isMissing ? 0.92 : 1)
        if !references.isEmpty, spoilerMode != .placeholder {
            FallbackAsyncImage(references: references, prefersPrimaryReference: true, variant: variant) { image in
                if isMissing {
                    outline.background {
                        ArtworkFillImage(image)
                            .blur(radius: spoilerMode == .blur ? 10 : 0, opaque: true)
                            .saturation(0)
                            .opacity(0.25)
                    }
                } else {
                    ArtworkFillImage(image)
                }
            } placeholder: {
                outline
            }
            .showingPlaceholderWhileLoading(true)
        } else {
            outline
        }
    }
}
#endif
