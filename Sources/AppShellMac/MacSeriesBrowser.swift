#if os(macOS)
import CoreModels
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
    private var catalogRevision: UUID?

    var selectedSeason: MediaItem? { seasons.first { $0.id == selectedID } }
    var hasLooseEpisodes: Bool { !loose.isEmpty }

    func requestChildren(for revision: UUID) -> [MediaItem]? {
        guard catalogRevision == revision else { return nil }
        return seasons + loose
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
                episodes = .loading
                let children = try await library.provider.children(of: subject.id)
                try checkAccess()
                let previous = selectedID
                let keepLoose = previous == nil && hasLooseEpisodes
                let items = Self.children(children, of: subject, season: subject.kind == .season ? subject : nil)
                seasons = items.filter { $0.kind == .season }
                loose = items.filter { $0.kind == .episode }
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
                catalogRevision = revision
            } else if episodes.value != nil {
                return
            }

            let rows: [MediaItem]
            if let season = selectedSeason {
                let children = try await library.provider.episodes(inSeason: season.id, ofSeries: subject.id)
                try checkAccess()
                rows = Self.children(children, of: subject, season: season)
            } else {
                rows = loose
            }
            episodes = rows.isEmpty ? .empty : .loaded(EpisodeSequence.sorted(rows))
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

    // A provider may omit the owning IDs. Never overwrite a conflicting identity.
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

struct MacSeriesBrowser<Route: Hashable>: View {
    let library: MacLibrary
    let subject: MediaItem
    let route: (MediaItem) -> Route
    @Environment(MacSession.self) private var session
    @State private var model = MacSeriesEpisodes()

    private struct Request: Equatable {
        let revision: UUID?
        let generation: UUID
    }

    var body: some View {
        let request = Request(revision: session.library?.revision, generation: model.generation)
        if session.library?.source(library.account.id) === library, session.profileID == library.profileID {
            VStack(alignment: .leading, spacing: 16) {
                if subject.kind == .series, !subject.isPersonalVideo, let revision = request.revision,
                   let children = model.requestChildren(for: revision), let discovery = library.viewer.discovery,
                   let scope = discovery.audience, scope.accounts.contains(library.account.id),
                   discovery.seer.isConfigured, discovery.seer.hasRequestIdentity(for: subject),
                   library.discoveryScope.allows(accountID: library.account.id, libraryID: subject.libraryID) {
                    MacRequestPanel(discovery: discovery, item: subject, children: children).id(scope)
                }
                HStack {
                    Text("Episodes").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !model.seasons.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            if model.seasons.count <= 4 { picker.pickerStyle(.segmented).fixedSize() }
                            picker.pickerStyle(.menu).frame(maxWidth: 230)
                        }
                        if let season = model.selectedSeason {
                            if let downloads = library.downloads, downloads.canSave {
                                MacDownloadAction(downloads: downloads, item: season, version: nil).id(season.id)
                            }
                            NavigationLink(value: route(season)) {
                                Label("Season Details", systemImage: "info.circle")
                            }
                            .labelStyle(.iconOnly)
                            .help("Season Details")
                        }
                    }
                }
                switch model.episodes {
                case .idle, .loading:
                    ProgressView("Loading episodes…").frame(maxWidth: .infinity, minHeight: 120)
                case .failed(let error):
                    HStack {
                        Text(error.userMessage)
                        Button("Retry", action: model.retry)
                    }
                case .empty:
                    Text("No episodes available.").foregroundStyle(.secondary)
                case .loaded(let episodes):
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(episodes, id: \.stablePresentationID) { episode in
                            let isCurrent = { @MainActor in
                                request.generation == model.generation && request.revision == session.library?.revision &&
                                    session.library?.source(episode.sourceAccountID) === library && session.profileID == library.profileID
                            }
                            MacSeriesEpisodeRow(episode: episode, destination: route(episode), spoilers: session.spoilers,
                                                siblings: episodes, isCurrent: isCurrent) { restart in
                                guard isCurrent(), library.authorized else {
                                    session.failure = AppError.accessRestricted.userMessage
                                    return
                                }
                                session.play(episode, restart: restart)
                            }
                        }
                    }
                }
            }
            .task(id: request) { await model.load(subject, library: library, session: session) }
        }
    }

    private var picker: some View {
        Picker("Season", selection: Binding(get: { model.selectedID }, set: model.select)) {
            ForEach(model.seasons, id: \.id) { season in
                Text(verbatim: season.title).tag(Optional(season.id))
            }
            if model.hasLooseEpisodes { Text("Other Episodes").tag(String?.none) }
        }
        .labelsHidden()
        .accessibilityIdentifier("series-season-picker")
    }
}

private struct MacSeriesEpisodeRow<Route: Hashable>: View {
    let episode: MediaItem
    let destination: Route
    let spoilers: SpoilerSettings
    let siblings: [MediaItem]
    let isCurrent: @MainActor () -> Bool
    let play: (_ restart: Bool) -> Void

    var body: some View {
        let title = spoilers.title(for: episode)
        let subtitle = [episode.seasonEpisodeLabel, title].compactMap { $0 }.joined(separator: " · ")
        let resumable = episode.hasVisiblePlaybackProgress && !episode.isPlayed
        let action = resumable ? Text("Resume \(subtitle)") : Text("Play \(subtitle)")
        HStack(spacing: 16) {
            Button { play(false) } label: {
                MacSeriesThumbnail(episode: episode, spoilers: spoilers)
            }
            .buttonStyle(.plain)
            .help(action)
            .accessibilityLabel(action)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let number = episode.seasonEpisodeLabel { Text(verbatim: number) }
                    else if let number = episode.episodeNumber, !spoilers.shouldHideText(for: episode) {
                        Text("Episode \(number)")
                    }
                    if let runtime = episode.cardRuntimeText {
                        if episode.cardRuntimeIsRemaining { Text("\(runtime) left") }
                        else { Text(verbatim: runtime) }
                    }
                    if episode.isPlayed { Text("Watched") }
                }
                .font(.subheadline).foregroundStyle(.secondary)
                Text(verbatim: title).font(.headline).lineLimit(2)
                if !spoilers.shouldHideText(for: episode), let summary = episode.overview {
                    let plain = HTMLText.plainText(from: summary)
                    Text(verbatim: plain.contains("[") ? plain.overviewPlainText : plain)
                        .lineLimit(2).foregroundStyle(.secondary)
                }
                if resumable {
                    ViewThatFits(in: .horizontal) {
                        HStack { resumeActions(action, subtitle: subtitle) }.fixedSize()
                        HStack { resumeActions(action, subtitle: subtitle) }.labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            NavigationLink(value: destination) {
                Label("Episode Details", systemImage: "info.circle")
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Details for \(subtitle)")
            .help("Episode Details")
        }
        .contextMenu {
            Button { play(false) } label: { Label { action } icon: { Image(systemName: "play.fill") } }
            if resumable { Button("Start Over", systemImage: "arrow.counterclockwise") { play(true) } }
            MacProviderActions(item: episode, context: .init(orderedSiblings: siblings), isCurrent: isCurrent)
        }
    }

    @ViewBuilder private func resumeActions(_ action: Text, subtitle: String) -> some View { // l10n:content — episode number and name
        Button("Resume", systemImage: "play.fill") { play(false) }
            .accessibilityLabel(action)
            .help(action)
        Button("Start Over", systemImage: "arrow.counterclockwise") { play(true) }
            .accessibilityLabel("Start \(subtitle) over")
            .help("Start Over")
    }
}

private struct MacSeriesThumbnail: View {
    let episode: MediaItem
    let spoilers: SpoilerSettings
    @Environment(\.plozzShowsProgressBars) private var progressBars
    @Environment(\.macCardScale) private var scale

    var body: some View {
        let url = episode.artworkReferences(for: .episodeThumbnail).compactMap { reference -> URL? in
            if case .remote(let url) = reference { return url }
            return nil
        }.first
        let art = MacEpisodeArtwork(episode, url: url, spoilers: spoilers)
        Rectangle().fill(.quaternary)
            .aspectRatio(16 / 9, contentMode: .fit)
            .containerRelativeFrame(.horizontal) { width, _ in min(240, max(112, width * 0.25 * scale)) }
            .overlay {
                MacPreferredArtwork(item: episode, area: .episodes, placements: [.episodeThumbnail],
                                    local: art.url.map { [$0] } ?? []) { urls in
                    MacArtwork(candidates: urls, blurred: art.blurred, fadeIn: true) { image, _, unavailable in
                        if let image { ArtworkFillImage(Image(decorative: image, scale: 1)) }
                        else if unavailable && episode.isUpcomingUnaired {
                            MediaArtworkPlaceholder(symbol: .media, cornerRadius: CardGeometry.radius)
                        } else { MediaArtworkSkeleton() }
                    }
                }
            }
            .macWatchStatus(episode, spoilers: spoilers)
            .overlay {
                if !episode.isUpcomingUnaired {
                    Image(systemName: "play.circle.fill").font(.largeTitle)
                        .foregroundStyle(.white, .black.opacity(0.55)).shadow(radius: 3)
                }
            }
            .overlay(alignment: .bottom) {
                if progressBars, let progress = episode.resumeProgressFraction {
                    ResumeProgressCapsule(progress: progress, onLight: false, width: .infinity, flexesToFitRow: true)
                        .shadow(radius: 2).padding(8)
                }
            }
            .contentShape(.rect)
    }
}
#endif
