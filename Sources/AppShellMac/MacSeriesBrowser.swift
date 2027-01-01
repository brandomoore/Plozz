#if os(macOS)
import CoreModels
import HomeBrowseKit
import SeerService
import SharedRendering
import SwiftUI

@MainActor @Observable
final class MacSeriesEpisodes {
    private(set) var seasons: [MediaItem] = []
    private(set) var selectedID: String?
    private(set) var episodes: LoadState<[MediaItem]> = .idle
    private(set) var generation = UUID()
    private var loose: [MediaItem] = []
    private var loosePreviews: [UpcomingEpisode] = []
    private var catalogRevision: UUID?
    private var episodesRevision: UUID?

    var selectedSeason: MediaItem? { seasons.first { $0.id == selectedID } }
    var hasLooseEpisodes: Bool { !loose.isEmpty }
    var hasCatalog: Bool { catalogRevision != nil }
    var catalogFailed: Bool {
        if case .failed = episodes { return !hasCatalog }
        return false
    }

    func requestChildren(for revision: UUID) -> [MediaItem]? {
        guard catalogRevision == revision else { return nil }
        return seasons + loose
    }

    static func libraryEpisodes(in row: SeriesDownloadSeason, of series: MediaItem, owner: MacLibrary,
                                reusing model: MacSeriesEpisodes?, revision: UUID,
                                isCurrent: () -> Bool) async throws -> [MediaItem] {
        var items = row.looseEpisodes
        for season in row.librarySeasons {
            try Task.checkCancellation()
            guard isCurrent() else { throw AppError.accessRestricted }
            if let model, model.selectedID == season.id, model.episodesRevision == revision,
               let loaded = model.episodes.value {
                items += loaded.filter(EpisodeSequence.isPlaybackCandidate)
            } else {
                let rows = try await owner.provider.episodes(inSeason: season.id, ofSeries: series.id)
                try Task.checkCancellation()
                guard isCurrent() else { throw AppError.accessRestricted }
                items += children(rows, of: series, season: season)
            }
        }
        return items
    }

    func select(_ id: String?) {
        guard id != selectedID else { return }
        selectedID = id
        retry()
    }

    func retry() {
        episodes = .loading
        generation = UUID()
    }

    func load(_ subject: MediaItem, library: MacLibrary, session: MacSession) async {
        let token = generation
        let revision = session.library?.revision
        let accountID = library.account.id
        func checkAccess() throws {
            try Task.checkCancellation()
            guard token == generation, revision == session.library?.revision else { throw CancellationError() }
            guard subject.sourceAccountID == accountID, subject.locallyValidatedPlayableSource,
                  !subject.opensExternalSource, session.library?.source(accountID) === library,
                  session.profileID == library.profileID, library.authorized else { throw AppError.accessRestricted }
        }

        do {
            try checkAccess()
            if catalogRevision != revision {
                if episodes.value == nil { episodes = .loading }
                let listing = try await EpisodeChildListing.fetch(from: library.provider, containerID: subject.id)
                try checkAccess()
                let previous = selectedID
                let keepLoose = previous == nil && hasLooseEpisodes
                let items = Self.children(listing.items, of: subject, season: subject.kind == .season ? subject : nil)
                seasons = items.filter { $0.kind == .season }
                loose = items.filter { $0.kind == .episode }
                loosePreviews = listing.upcoming
                let resume = session.library?.continuing.first {
                    $0.sourceAccountID == accountID && $0.seriesID == subject.id
                        && SeasonEpisodeList.isLibraryEpisode($0, of: subject) && !$0.opensExternalSource
                }
                let resumeID = resume?.seasonID ?? resume?.seasonNumber.flatMap { number in
                    seasons.first { $0.seasonNumber == number }?.id
                }
                selectedID = keepLoose && hasLooseEpisodes ? nil : DetailOpeningSelection.openingSeasonID(
                    children: seasons, resumeSeasonID: seasons.contains { $0.id == previous } ? previous : resumeID
                )
                if previous != selectedID { episodes = .loading }
                catalogRevision = revision
            } else if episodesRevision == revision, episodes.value != nil {
                return
            }

            let rows: [MediaItem]
            if let season = selectedSeason {
                let listing = try await EpisodeChildListing.fetch(from: library.provider, containerID: season.id, seriesID: subject.id)
                try checkAccess()
                let owned = Self.children(listing.items, of: subject, season: season)
                rows = owned + SeriesUpcoming.placeholders(
                    for: season.seasonNumber, seriesID: subject.id, seriesTitle: subject.title,
                    ownedEpisodes: owned, schedule: listing.upcoming, seriesArtwork: subject
                )
            } else {
                rows = loose + SeriesUpcoming.placeholders(
                    for: subject.seasonNumber, seriesID: subject.seriesID, seriesTitle: subject.parentTitle,
                    ownedEpisodes: loose, schedule: loosePreviews, seriesArtwork: subject
                )
            }
            episodes = rows.isEmpty ? .empty : .loaded(EpisodeSequence.sorted(rows))
            episodesRevision = revision
        } catch {
            guard !Task.isCancelled, token == generation, revision == session.library?.revision else { return }
            let failure = (error as? AppError) ?? (error is CancellationError ? .cancelled : .invalidResponse)
            if failure.deniesLibraryAccess || !library.authorized {
                catalogRevision = nil
                seasons = []
                loose = []
            }
            episodes = .failed(failure)
        }
    }

    static func children(_ results: [MediaItem], of subject: MediaItem, season: MediaItem?) -> [MediaItem] {
        guard let accountID = subject.sourceAccountID else { return [] }
        let seriesID = subject.kind == .series ? subject.id : subject.seriesID
        var seen = Set<String>()
        return results.compactMap { child in
            guard child.sourceAccountID == nil || child.sourceAccountID == accountID,
                  !child.id.isEmpty, child.id != seriesID, child.id != season?.id,
                  !child.opensExternalSource,
                  !child.isExtra, !child.isTrailer else { return nil }
            var item = child.taggingSource(accountID)
            switch item.kind {
            case .season where season == nil:
                guard item.locallyValidatedPlayableSource, item.seriesID == nil || item.seriesID == seriesID else { return nil }
            case .episode:
                if subject.kind == .series {
                    guard SeasonEpisodeList.isLibraryEpisode(item, of: subject) else { return nil }
                } else {
                    guard item.scheduledAirDate == nil, item.locallyValidatedPlayableSource,
                          seriesID == nil || item.seriesID == nil || item.seriesID == seriesID else { return nil }
                }
                guard season == nil || item.seasonID == nil || item.seasonID == season?.id,
                      season?.seasonNumber == nil || item.seasonNumber == nil || item.seasonNumber == season?.seasonNumber
                else { return nil }
                item.seasonID = item.seasonID ?? season?.id
                item.seasonNumber = item.seasonNumber ?? season?.seasonNumber
                item.parentTitle = item.parentTitle ?? (subject.kind == .series ? subject.title : subject.parentTitle)
            default:
                return nil
            }
            item.seriesID = item.seriesID ?? seriesID
            if item.libraryID == nil { item.libraryID = LibraryMatchScope.unrestricted.linkedChild(child, of: subject)?.libraryID }
            return seen.insert(item.stablePresentationID).inserted ? item : nil
        }
    }
}

extension SeriesDownloadSeason {
    var macTitle: Text {
        switch title {
        case .content(let name): Text(verbatim: name)
        case .localized(let resource): Text(resource)
        }
    }
}

struct MacSeriesSeasonRows<Accessory: View>: View {
    let rows: [SeriesDownloadSeason]
    let series: MediaItem
    let open: (SeriesDownloadSeason) -> Void
    @ViewBuilder let accessory: (SeriesDownloadSeason) -> Accessory
    @Environment(\.themePalette) private var palette

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Seasons").font(.headline).accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Divider().padding(.leading, 68) }
                        if row.hasLibraryContent {
                            Button { open(row) } label: { label(row) }
                                .buttonStyle(.plain)
                        } else {
                            label(row)
                        }
                    }
                }
                .background(palette.fillSubtle, in: CardGeometry.card)
            }
        }
    }

    private func label(_ row: SeriesDownloadSeason) -> some View {
        HStack(spacing: 12) {
            MacDownloadSheetArtwork(item: row.librarySeasons.first ?? series, series: series, season: row)
            VStack(alignment: .leading, spacing: 4) {
                row.macTitle.font(.headline)
                HStack(spacing: 6) {
                    Label { Text(row.statusTitle) } icon: { Image(systemName: row.statusSystemImage) }
                    if let count = row.requestState?.episodesToCover, count > 0 {
                        Text(verbatim: "·")
                        Text("\(count) episodes")
                    }
                }.foregroundStyle(.secondary)
            }
            Spacer()
            if row.hasLibraryContent {
                Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
            } else {
                accessory(row)
            }
        }
        .padding(12).contentShape(.rect)
    }
}

struct MacSeriesBrowser<Route: Hashable>: View {
    let library: MacLibrary
    let subject: MediaItem
    let route: (MediaItem) -> Route
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: MacSeriesEpisodes
    @State private var seasonDownload: MacDownloadRequest?

    private struct Request: Equatable {
        let revision: UUID?
        let generation: UUID
    }

    var body: some View {
        let request = Request(revision: session.library?.revision, generation: model.generation)
        if session.library?.source(library.account.id) === library, session.profileID == library.profileID {
            VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                HStack {
                    if model.seasons.isEmpty {
                        Text("Episodes").macRailHeading()
                            .opacity(subject.kind == .series && !model.hasCatalog ? 0 : 1)
                        Spacer()
                    } else {
                        SeriesSeasonPicker(
                            seasons: model.seasons, selection: model.selectedID, hasLooseEpisodes: model.hasLooseEpisodes,
                            style: library.viewer.detailPage.settings.seasonPickerStyle, horizontalInset: 0,
                            tabStyle: MacSeasonTabStyle.init(isSelected:),
                            contextActions: { id in
                                if let season = model.seasons.first(where: { $0.id == id }) {
                                    NavigationLink(value: route(season)) { Text("Season Details") }
                                    MacDownloadMenuAction(item: season, request: $seasonDownload) { [session, library, model] in
                                        request.generation == model.generation && request.revision == session.library?.revision &&
                                            session.library?.source(season.sourceAccountID) === library
                                    }
                                }
                            },
                            onSelect: model.select
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .macDownloadPresentation($seasonDownload)
                    }
                }
                .padding(.horizontal, MacDetail.pageInset)
                switch model.episodes {
                case .idle, .loading:
                    MacCardRail(title: Text("Episodes"), customTitle: nil, preferredWidth: 260, showsHeading: false,
                                loadingCard: .init(layout: .episode)) { _ in EmptyView() }
                        .accessibilityElement(children: .ignore).accessibilityLabel("Loading episodes…")
                        .transition(.identity)
                case .failed(let error):
                    HStack {
                        Text(error.userMessage)
                        Button("Retry", action: model.retry)
                    }
                    .padding(.horizontal, MacDetail.pageInset)
                case .empty:
                    Text("No episodes available.").foregroundStyle(.secondary)
                        .padding(.horizontal, MacDetail.pageInset)
                case .loaded(let episodes):
                    let siblings = episodes.filter(EpisodeSequence.isPlaybackCandidate)
                    let resume = session.library?.continuing.first {
                        $0.sourceAccountID == library.account.id && $0.seriesID == (subject.seriesID ?? subject.id)
                    }
                    MacCardRail(title: Text("Episodes"), customTitle: nil, preferredWidth: 260, showsHeading: false,
                                initialIndex: episodes.firstIndex { $0.id == resume?.id }) { width in
                        ForEach(episodes, id: \.stablePresentationID) { episode in
                            let isCurrent = { @MainActor in
                                request.generation == model.generation && request.revision == session.library?.revision &&
                                    session.library?.source(episode.sourceAccountID) === library && session.profileID == library.profileID
                            }
                            if let date = episode.scheduledAirDate {
                                MacUpcomingEpisodeCard(episode: episode, date: date)
                                    .frame(width: width, alignment: .leading)
                            } else {
                                MacSeriesEpisodeCard(episode: episode, destination: route(episode),
                                                     season: model.selectedSeason.map(route), spoilers: session.spoilers,
                                                     siblings: siblings, isCurrent: isCurrent) { restart in
                                    guard isCurrent(), library.authorized else {
                                        session.failure = AppError.accessRestricted.userMessage
                                        return
                                    }
                                    session.play(episode, restart: restart)
                                }
                                .frame(width: width, alignment: .leading)
                            }
                        }
                    }
                    .id(model.selectedID)
                    .transition(.identity)
                }
            }
            .modifier(MacCardArrival(loaded: model.episodes.value != nil))
            .animation(reduceMotion || !model.hasCatalog ? nil : MacDetail.revealAnimation, value: model.hasCatalog)
            .animation(reduceMotion || model.episodes.value == nil ? nil : MacDetail.revealAnimation, value: model.episodes.value != nil)
            .task(id: request) { await model.load(subject, library: library, session: session) }
        }
    }
}

private struct MacSeasonCapsule: View {
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.themePalette) private var palette

    var body: some View {
        if #available(macOS 26, *), !opaque {
            Color.clear.glassEffect(.regular, in: .capsule)
        } else {
            Capsule().fill(palette.fill)
        }
    }
}

struct MacSeasonTabStyle: ButtonStyle {
    let isSelected: Bool
    @Environment(\.themePalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .controlSize(MacHeroButtonMetrics.controlSize)
            .font(MacHeroButtonMetrics.font)
            .foregroundStyle(isSelected ? palette.primaryText : palette.secondaryText)
            .padding(.horizontal, PlozzContentTabsLayout.horizontalPadding)
            .background { if isSelected { MacSeasonCapsule() } }
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct MacUpcomingEpisodeCard: View {
    @Environment(MacSession.self) private var session
    let episode: MediaItem
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                .background { MacPosterArtwork(candidates: episode.artworkReferences(for: .detailBackdrop)) }
                .overlay { Color.black.opacity(0.5).macCardDetail() }
                .overlay {
                    Label { Text(SeasonEpisodeAvailability.unaired.title) } icon: { Image(systemName: "calendar") }
                        .font(.headline).foregroundStyle(.white)
                        .macCardDetail()
                }
                .clipShape(CardGeometry.card)
            VStack(alignment: .leading, spacing: 3) {
                if let number = episode.episodeNumber {
                    Text("Episode \(number)").font(.caption2.weight(.semibold)).textCase(.uppercase)
                        .foregroundStyle(.secondary)
                }
                Text(date, style: .date).font(.headline)
            }
            .macCardDetail()
        }
        .macCardPresentation(session.viewer?.cards.style ?? .default)
        .accessibilityElement(children: .combine)
    }
}

private struct MacSeriesEpisodeCard<Route: Hashable>: View {
    @Environment(MacSession.self) private var session
    @State private var download: MacDownloadRequest?
    let episode: MediaItem
    let destination: Route
    let season: Route?
    let spoilers: SpoilerSettings
    let siblings: [MediaItem]
    let isCurrent: @MainActor () -> Bool
    let play: (_ restart: Bool) -> Void

    var body: some View {
        let title = spoilers.title(for: episode)
        let subtitle = [episode.seasonEpisodeLabel, title].compactMap { $0 }.joined(separator: " · ")
        let resumable = episode.hasVisiblePlaybackProgress && !episode.isPlayed
        let action = resumable ? Text("Resume \(subtitle)") : Text("Play \(subtitle)")
        let showsLabels = session.viewer?.cards.captions.showsLabels(in: .episodes) != false
        Button { play(false) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                    .background { MacSeriesThumbnail(episode: episode, spoilers: spoilers) }
                    .overlay(alignment: .bottomLeading) {
                        EpisodeWatchStatePill(item: episode, showsWatched: false, showsBackground: false,
                                              barWidth: 38, barHeight: 4)
                            .font(.caption.weight(.semibold))
                            .padding(12)
                            .macCardDetail()
                    }
                    .macWatchStatus(episode, spoilers: spoilers)
                if showsLabels { caption(title).macCardDetail { MacEpisodeCaptionPlaceholder() } }
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(action)
        .accessibilityLabel(action)
        .overlay(alignment: .topLeading) {
            Menu {
                actions(action, resumable: resumable)
            } label: {
                Image(systemName: "ellipsis").font(.body.bold()).foregroundStyle(.white)
                    .frame(width: 32, height: 32).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("More actions for \(subtitle)")
            .padding(6)
            .macCardDetail()
        }
        .macCardPresentation(session.viewer?.cards.style ?? .default)
        .contextMenu { actions(action, resumable: resumable) }
        .macDownloadPresentation($download)
    }

    private func caption(_ title: String) -> some View { // l10n:content — episode display title
        let hidden = spoilers.shouldHideText(for: episode)
        let plain = hidden ? "" : HTMLText.plainText(from: episode.overview ?? "")
        return VStack(alignment: .leading, spacing: 3) {
            if !hidden, let number = episode.episodeNumber {
                Text("Episode \(number)").font(.caption2.weight(.semibold)).textCase(.uppercase)
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: title).font(.headline).lineLimit(1)
            Text(verbatim: plain.contains("[") ? plain.overviewPlainText : plain)
                .font(.subheadline).lineLimit(2, reservesSpace: true).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func actions(_ action: Text, resumable: Bool) -> some View {
        Button { play(false) } label: { Label { action } icon: { Image(systemName: "play.fill") } }
        if resumable { Button("Start Over", systemImage: "arrow.counterclockwise") { play(true) } }
        NavigationLink(value: destination) { Text("Episode Details") }
        if let season { NavigationLink(value: season) { Text("Season Details") } }
        MacDownloadMenuAction(item: episode, request: $download, isCurrent: isCurrent)
        MacProviderActions(item: episode, context: .init(orderedSiblings: siblings), isCurrent: isCurrent)
    }
}

private struct MacSeriesThumbnail: View {
    let episode: MediaItem
    let spoilers: SpoilerSettings

    var body: some View {
        let art = MacEpisodeArtwork(episode, candidates: episode.artworkReferences(for: .episodeThumbnail), spoilers: spoilers)
        Rectangle().fill(Color.black)
            .overlay {
                MacPreferredArtwork(item: episode, area: .episodes, placements: [.episodeThumbnail],
                                    local: art.candidates) { candidates in
                    MacPosterArtwork(candidates: candidates, blurred: art.blurred, symbol: .init(for: episode))
                }
            }
            .overlay { MediaArtworkChromeScrim(top: true, bottom: true).macCardDetail() }
            .environment(\.colorScheme, .dark)
    }
}
#endif
