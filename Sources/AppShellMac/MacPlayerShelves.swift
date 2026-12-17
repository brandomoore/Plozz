#if os(macOS)
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import SharedRendering
import SwiftUI

@MainActor @Observable
final class MacPlayerShelves {
    private let selected: MediaItem
    private let library: MacLibrary
    @ObservationIgnored fileprivate weak var session: MacSession?
    @ObservationIgnored private weak var player: MacPlayer?
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var loadedEpisodes = false
    private var denied = false
    private var detail: MediaItem?

    private struct History {
        let items: [MediaItem]
        let owners: [String: MacLibrary]
        let scope: LibraryMatchScope
        let revision: UUID
    }

    private var history: History?
    fileprivate private(set) var episodes: [MediaItem] = []
    private var neighbors: (previous: MediaItem?, next: MediaItem?) = (nil, nil)

    init(item: MediaItem, library: MacLibrary, session: MacSession, player: MacPlayer) {
        selected = item
        self.library = library
        self.session = session
        self.player = player
    }

    private var current: Bool {
        guard !denied, let session, let player, session.player === player, !player.isMusic, !player.isLive,
              session.profileID == library.profileID, session.library?.source(selected.sourceAccountID) === library,
              selected.locallyValidatedPlayableSource, !selected.opensExternalSource else { return false }
        return true
    }

    private func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard request == token, current else { throw CancellationError() }
        guard library.authorized else { throw AppError.accessRestricted }
    }

    private func enabled(_ tab: PlayerOptionalTab) -> Bool {
        library.playback.settings[keyPath: tab.visibilityKeyPath]
    }

    var item: MediaItem { current ? detail ?? selected : selected }
    var previous: MediaItem? { current && enabled(.episodes) ? neighbors.previous : nil }
    var next: MediaItem? { current && enabled(.episodes) ? neighbors.next : nil }

    private var visibleHistory: History? {
        guard let history, let root = session?.library, history.revision == root.revision,
              history.scope == root.discoveryScope,
              history.owners.allSatisfy({ root.source($0.key) === $0.value }) else { return nil }
        return history
    }

    fileprivate var continuing: [MediaItem] { visibleHistory?.items ?? [] }
    fileprivate var cast: [MediaPersonCredit] { MediaPersonCredit.ordered(item.cast) }
    fileprivate var canPlay: Bool { player?.canChangeStream == true && session?.busy == false }
    var playlist: VideoPlaylistPlaybackContext? {
        guard current, let playlist = session?.videoPlaylist, playlist.accountID == library.account.id,
              playlist.totalCount > 0, library.authorized else { return nil }
        return playlist
    }

    func selectSlot(_ index: Int) {
        guard let playlist, let player, canPlay else { return }
        session?.playPlaylistSlot(index, in: playlist, from: player)
    }

    fileprivate func presentation(for episode: MediaItem, spoilers: SpoilerSettings) -> MediaItem {
        guard episode.id == selected.id else { return episode }
        // A season listing can disagree with the opening card about watch state.
        for source in [selected, item] where spoilers.shouldHideThumbnail(for: source) { return source }
        for source in [selected, item] where spoilers.shouldHideText(for: source) { return source }
        return episode
    }

    func hasContent(_ tab: PlayerOptionalTab) -> Bool {
        guard enabled(tab), current else { return false }
        switch tab {
        case .cast:
            guard let spoilers = session?.spoilers, session?.unlockRequest == nil,
                  !item.cast.isEmpty, Self.belongs(item, to: library.account.id), library.authorized else { return false }
            return !spoilers.shouldHideText(for: selected) && !spoilers.shouldHideText(for: item)
        case .episodes: return !episodes.isEmpty
        case .continueWatching: return !continuing.isEmpty
        case .playlist: return playlist != nil
        case .chapters: return false
        }
    }

    fileprivate func personRoute(for credit: MediaPersonCredit) -> MacPersonRoute? {
        var person = credit.person
        if !credit.characters.isEmpty { person.role = credit.characters.joined(separator: ", ") }
        let route = MacPersonRoute(person: person, owner: library)
        return castRoot(for: route) == nil ? nil : route
    }

    func castRoot(for route: MacPersonRoute) -> MacLibrary? {
        guard hasContent(.cast), let root = session?.library, route.accountID == library.account.id,
              route.isCurrent(in: root), item.cast.contains(where: { $0.id == route.person.id }) else { return nil }
        return root
    }

    static func playableCredits(_ rows: [MediaItem], excluding playing: MediaItem) -> [MediaItem] {
        guard let account = playing.sourceAccountID else { return [] }
        var seen = Set<String>()
        return rows.filter { row in
            guard row.sourceAccountID == account, belongs(row, to: account),
                  row.additionalSourceAccountIDs.allSatisfy({ $0 == account }),
                  !row.id.isEmpty, row.id != playing.id, !row.sources.contains(where: { $0.itemID == playing.id }),
                  !row.versions.contains(where: { $0.sourceItemID == playing.id }),
                  [.movie, .episode, .video].contains(row.kind), !row.isExtra, !row.isTrailer,
                  row.locallyValidatedPlayableSource, !row.opensExternalSource, !row.isUpcomingUnaired,
                  row.kind != .episode || (row.id != row.seriesID && row.id != row.seasonID) else { return false }
            return seen.insert(row.stablePresentationID).inserted
        }
    }

    func playCredit(_ credit: MediaItem, for route: MacPersonRoute) {
        guard let root = castRoot(for: route), let player, canPlay,
              let target = Self.playableCredits(root.visibleSearchItems([credit]), excluding: item).first else { return }
        session?.switchVideo(to: target, from: player)
    }

    func play(_ item: MediaItem) {
        guard let session, let player, current, canPlay, library.authorized,
              let account = item.sourceAccountID, let root = session.library,
              item.id != selected.id || account != library.account.id else { return }
        func matches(_ row: MediaItem) -> Bool {
            row.id == item.id && row.sourceAccountID == account && row.kind == item.kind
        }
        if enabled(.episodes), account == library.account.id,
           let target = episodes.first(where: matches) ?? [previous, next].compactMap({ $0 }).first(where: matches) {
            session.switchVideo(to: target, from: player)
        } else if enabled(.continueWatching), let history = visibleHistory,
                  let owner = history.owners[account], root.source(account) === owner,
                  owner.profileID == session.profileID, owner.authorized,
                  let target = history.items.first(where: matches), !root.visibleSearchItems([target]).isEmpty {
            session.switchVideo(to: target, from: player)
        }
    }

    func load() async {
        guard !Task.isCancelled, current else { return }
        let token = UUID()
        request = token
        do {
            try check(token)
            if detail == nil {
                // A merged opening card can carry parent IDs from a different server.
                let full = try await library.provider.item(id: selected.id)
                try check(token)
                guard full.id == selected.id, full.kind == selected.kind,
                      Self.belongs(full, to: library.account.id),
                      full.locallyValidatedPlayableSource, !full.opensExternalSource else { throw AppError.invalidResponse }
                var enriched = full.taggingSource(library.account.id)
                if Self.belongs(selected, to: library.account.id) {
                    enriched.fillingMissingPresentation(from: selected)
                    enriched.parentTitle = enriched.parentTitle ?? selected.parentTitle
                    enriched.seasonNumber = enriched.seasonNumber ?? selected.seasonNumber
                    enriched.episodeNumber = enriched.episodeNumber ?? selected.episodeNumber
                    enriched.seasonID = enriched.seasonID ?? selected.seasonID
                    enriched.seriesID = enriched.seriesID ?? selected.seriesID
                }
                detail = enriched
            }
        } catch {
            failed(error, token: token)
            if (error as? AppError)?.interruptsAccountReads == true { return }
        }
        guard request == token, !Task.isCancelled, current else { return }
        async let resume: Void = loadHistory(token)
        if let detail, detail.kind == .episode, !selected.isTrailer, !selected.isExtra,
           enabled(.episodes), !loadedEpisodes {
            do {
                try await loadEpisodes(detail, token: token)
                if request == token, !Task.isCancelled, current, enabled(.episodes) { loadedEpisodes = true }
            } catch {
                failed(error, token: token)
            }
        }
        await resume
    }

    private func failed(_ error: Error, token: UUID) {
        guard request == token, !Task.isCancelled, current, !(error is CancellationError) else { return }
        if (error as? AppError)?.deniesLibraryAccess == true || !library.authorized {
            denied = true
            detail = nil
            history = nil
            episodes = []
            neighbors = (nil, nil)
        }
        PlozzLog.playback.error("Couldn’t load Mac player information.")
    }

    nonisolated static func belongs(_ item: MediaItem, to account: String) -> Bool {
        (item.sourceAccountID == nil || item.sourceAccountID == account)
            && (item.selectedSourceAccountID == nil || item.selectedSourceAccountID == account)
            && item.allSourceAccountIDs.allSatisfy { $0 == account }
            && item.artworkSourceAccountIDsByURL.values.allSatisfy { $0 == account }
            && item.versions.allSatisfy { $0.sourceAccountID == nil || $0.sourceAccountID == account }
    }

    private func loadHistory(_ token: UUID) async {
        guard enabled(.continueWatching), visibleHistory == nil, let root = session?.library else { return }
        do {
            try check(token)
            let revision = root.revision
            let scope = root.discoveryScope
            let rows: [MediaItem]
            if root.homeRequest.history, root.failure == nil, root.loaded || !root.continuing.isEmpty {
                rows = root.continuing
            } else {
                let visibility = root.home.visibility
                let result = try await root.combined { provider, account in
                    try await provider.homeContinueWatching(
                        limit: 24, inLibraries: nil, separateNextUp: visibility.separatesNextUp
                            || (provider.kind == .mediaShare && !visibility.mergesNextUpRows)
                    ).filter { Self.belongs($0, to: account) }
                }
                try check(token)
                if let failure = result.failures[library.account.id], failure.deniesLibraryAccess { throw failure }
                if !result.failures.isEmpty { PlozzLog.playback.error("Some Mac player history sources failed.") }
                rows = result.value.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
            }
            guard enabled(.continueWatching), session?.library === root,
                  root.revision == revision, root.discoveryScope == scope else { return }
            let items = Self.resumeItems(root.visibleSearchItems(rows), excluding: item)
            var owners: [String: MacLibrary] = [:]
            var accounts = Set(items.compactMap(\.sourceAccountID))
            for row in items {
                accounts.formUnion(row.allSourceAccountIDs)
                accounts.formUnion(row.additionalSourceAccountIDs)
                accounts.formUnion(row.artworkSourceAccountIDsByURL.values)
            }
            for account in accounts {
                guard let owner = root.source(account),
                      owner.profileID == library.profileID else { return }
                owners[account] = owner
            }
            history = History(items: items, owners: owners, scope: scope, revision: revision)
        } catch {
            failed(error, token: token)
        }
    }

    static func resumeItems(_ rows: [MediaItem], excluding playing: MediaItem) -> [MediaItem] {
        guard let account = playing.sourceAccountID else { return [] }
        var seen = Set<String>()
        return rows.filter { row in
            guard let source = row.sourceAccountID, !row.id.isEmpty,
                  row.selectedSourceAccountID == nil || row.selectedSourceAccountID == source,
                  !row.sources.contains(where: { $0.accountID == account && $0.itemID == playing.id }),
                  [.movie, .video, .episode].contains(row.kind), !row.isExtra, ContinueWatchingPolicy.admits(row),
                  row.locallyValidatedPlayableSource, !row.opensExternalSource, row.scheduledAirDate == nil
            else { return false }
            if source == account && (row.id == playing.id || (row.seriesID != nil && row.seriesID == playing.seriesID)) {
                return false
            }
            return seen.insert(row.stablePresentationID).inserted
        }
    }

    private func loadEpisodes(_ playing: MediaItem, token: UUID) async throws {
        let provider = library.provider
        let series = playing.seriesID.flatMap { $0.isEmpty ? nil : $0 }
        var season = playing.seasonID.flatMap { $0.isEmpty ? nil : $0 }
        var seriesChildren: [MediaItem]?
        if season == nil, let series {
            let children = try await provider.children(of: series)
            try check(token)
            guard enabled(.episodes) else { return }
            seriesChildren = MacSeriesEpisodes.children(children, of: playing, season: nil)
            if let number = playing.seasonNumber {
                season = seriesChildren?.first { $0.kind == .season && $0.seasonNumber == number }?.id
            }
        }
        let rows: [MediaItem]
        if let season {
            rows = try await EpisodeChildListing.fetch(from: provider, containerID: season, seriesID: series).items
        } else {
            rows = seriesChildren ?? []
        }
        try check(token)
        guard enabled(.episodes) else { return }
        let pool = Self.episodeItems(rows, for: playing, seasonID: season, number: playing.seasonNumber)
        guard pool.contains(where: { $0.id == playing.id }) else { return }
        episodes = pool
        neighbors = EpisodeSequence.neighbors(of: playing, in: pool)

        // Only cross a season boundary when the adjacent control actually needs it.
        guard let series, let season, let number = playing.seasonNumber, number > 0,
              number > 1 || neighbors.next == nil,
              neighbors.previous == nil || neighbors.next == nil else { return }
        if seriesChildren == nil {
            let children = try await provider.children(of: series)
            try check(token)
            seriesChildren = MacSeriesEpisodes.children(children, of: playing, season: nil)
        }
        for direction in [-1, 1] {
            guard enabled(.episodes), direction < 0 ? neighbors.previous == nil : neighbors.next == nil,
                  let adjacent = seriesChildren?.first(where: {
                      $0.kind == .season && $0.id != season && ($0.seasonNumber ?? 0) > 0
                          && $0.seasonNumber.map { $0 - number == direction } == true
                  }) else { continue }
            let rows = try await provider.episodes(inSeason: adjacent.id, ofSeries: series)
            try check(token)
            guard enabled(.episodes) else { return }
            let candidates = Self.episodeItems(rows, for: playing, seasonID: adjacent.id, number: adjacent.seasonNumber)
            guard let target = direction < 0 ? candidates.last : candidates.first,
                  !pool.contains(where: { $0.id == target.id }) else { continue }
            if direction < 0 { neighbors.previous = target } else { neighbors.next = target }
        }
    }

    static func episodeItems(_ rows: [MediaItem], for playing: MediaItem, seasonID: String?, number: Int?) -> [MediaItem] {
        guard let account = playing.sourceAccountID else { return [] }
        let valid = rows.filter { row in
            row.kind == .episode && row.id != seasonID && belongs(row, to: account)
                && (seasonID == nil || row.seasonID == nil || row.seasonID == seasonID)
                && (number == nil || row.seasonNumber == nil || row.seasonNumber == number)
        }
        let episodes = MacSeriesEpisodes.children(valid, of: playing, season: nil).map { row in
            var scoped = row
            scoped.seasonID = scoped.seasonID ?? seasonID
            scoped.seasonNumber = scoped.seasonNumber ?? number
            return scoped
        }
        return EpisodeSequence.sorted(episodes)
    }
}

struct MacPlayerShelf: View {
    let model: MacPlayerShelves
    let tab: PlayerOptionalTab
    @State private var person: MacPersonRoute?
    @FocusState private var face: String?
    nonisolated fileprivate static let videoHeight: CGFloat = 155
    nonisolated static let spacing: CGFloat = 10
    nonisolated static let portraitSize: CGFloat = 72

    var body: some View {
        if let session = model.session, model.hasContent(tab) {
            GeometryReader { proxy in
                // Keep the rail mounted so Back restores its scroll position as well as its focus.
                MacPlayerShelfRail(model: model, tab: tab, viewport: proxy.size.width, face: $face) {
                    person = model.personRoute(for: $0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .opacity(person == nil ? 1 : 0)
                .disabled(person != nil)
                .accessibilityHidden(person != nil)
                .overlay {
                    if let person {
                        MacPlayerCastDetail(model: model, route: person, viewport: proxy.size.width,
                                            canPlay: model.canPlay, spoilers: session.spoilers) {
                            self.person = nil
                        }
                        .id(person)
                    }
                }
            }
            .frame(height: tab == .cast && person == nil ? 113 : Self.videoHeight, alignment: .top)
            .onChange(of: person) { old, new in
                if new == nil { face = old?.person.id }
            }
            .environment(session)
            .environment(\.plozzShowsProgressBars, session.viewer?.watchStatus.showsProgressBars ?? true)
        }
    }
}

private struct MacPlayerShelfRail: View {
    let model: MacPlayerShelves
    let tab: PlayerOptionalTab
    let viewport: CGFloat
    let face: FocusState<String?>.Binding
    let open: (MediaPersonCredit) -> Void
    @Environment(MacSession.self) private var session
    @State private var fadesTrailing = false
    @State private var leadingID: String?

    var body: some View {
        let spacing = MacPlayerShelf.spacing
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: spacing) {
                if tab == .cast {
                    let width = DesktopMediaRailLayout.width(in: viewport, maximum: DesktopMediaRailLayout.castMaximum,
                                                             leadingInset: 0, spacing: spacing)
                    ForEach(model.cast) { credit in
                        Button { open(credit) } label: {
                            MacPlayerCredit(credit: credit).frame(width: width).contentShape(.rect)
                        }
                        .modifier(MacBrowseCardInteraction())
                        .focusable(true, interactions: .edit)
                        .focused(face, equals: credit.id)
                        .onKeyPress(.return, phases: .down) { _ in open(credit); return .handled }
                        .disabled(credit.id.isEmpty)
                        .accessibilityIdentifier("player-cast-face-\(credit.id)")
                    }
                } else if tab == .episodes {
                    let currentID = model.item.id
                    let width = MediaRailLayout.slotWidth(available: viewport, count: 3, spacing: spacing)
                    ForEach(model.episodes, id: \.stablePresentationID) { row in
                        let card = model.presentation(for: row, spoilers: session.spoilers)
                        MacPlayerEpisodeCard(item: card, playing: row.id == currentID, spoilers: session.spoilers) {
                            model.play(row)
                        }
                        .disabled(!model.canPlay)
                        .frame(width: width)
                    }
                } else if tab == .playlist, let playlist = model.playlist {
                    let width = MediaRailLayout.slotWidth(available: viewport, count: 3, spacing: spacing)
                    ForEach(0..<playlist.totalCount, id: \.self) { index in
                        MacPlaylistSlot(model: model, playlist: playlist, index: index)
                            .frame(width: width)
                            .id(String(index))
                    }
                } else if tab == .continueWatching, let viewer = session.viewer {
                    ForEach(model.continuing, id: \.stablePresentationID) { row in
                        MacPlayerResumeCard(item: row, viewer: viewer, viewport: viewport) { model.play(row) }
                            .disabled(!model.canPlay)
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $leadingID, anchor: .leading)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxX < geometry.contentSize.width - 1
        } action: { _, more in fadesTrailing = more }
        .mask {
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, fadesTrailing ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: spacing * 3)
            }
        }
        .onChange(of: tab, initial: true) { _, tab in
            if tab == .episodes, let index = model.episodes.firstIndex(where: { $0.id == model.item.id }) {
                leadingID = model.episodes[max(0, index - 1)].stablePresentationID
            } else if tab == .playlist, let playlist = model.playlist {
                leadingID = String(max(0, playlist.currentIndex - 1))
            } else {
                leadingID = nil
            }
        }
        .id(tab)
    }
}

private struct MacPlayerCredit: View {
    let credit: MediaPersonCredit

    var body: some View {
        let person = credit.person
        VStack(spacing: 4) {
            MacPersonPortrait(person: person, size: MacPlayerShelf.portraitSize).padding(.bottom, 4)
            Text(verbatim: person.name).font(.headline).help(person.name)
            if !credit.characters.isEmpty {
                let roles = credit.characters.joined(separator: ", ")
                Text(verbatim: roles).font(.subheadline).foregroundStyle(.secondary).help(roles)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

struct MacPlayerResumeCard: View {
    let item: MediaItem
    let viewer: MacViewer
    let viewport: CGFloat
    let play: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let style = viewer.home.continueWatchingArtworkStyle
        let captions = style.showsCaptions(settings: viewer.cards.captions)
        let spoilers = viewer.spoilers.settings
        let title = item.posterCaptionText(spoilerSettings: spoilers)
        let value = item.posterCaptionSubtitle(continueWatchingSpoilers: spoilers, locale: locale)
        MacPlayerResumeSlot(viewport: viewport, aspect: style.macCardAspect) {
            Button(action: play) {
                MacResumeCardFace(item: item, style: style, details: viewer.home.continueWatchingPlaybackDetails,
                                  showsCaption: captions, reservesSubtitle: true)
            }
            .buttonStyle(MacVideoButtonStyle(.artwork, artworkAspect: style.macCardAspect, artworkRadius: 12))
            .pointerStyle(.link)
            .accessibilityLabel(title)
            .accessibilityValue(Text(verbatim: value ?? ""))
            .accessibilityHint(item.resumeProgressFraction == nil ? Text("Play") : Text("Resume"))
            .help(value.map { Text("\(title) · \($0)") } ?? title)
        }
    }
}

private struct MacPlayerResumeSlot: Layout {
    let viewport: CGFloat
    let aspect: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let card = subviews.first else { return .zero }
        // Start with full-height artwork to measure the actual caption lines and spacing.
        let height = MacPlayerShelf.videoHeight
        let full = card.sizeThatFits(.init(width: height * aspect, height: nil))
        let captions = max(0, full.height - height)
        let maximum = max(1, (height - captions) * aspect)
        let width = DesktopMediaRailLayout.width(in: viewport, maximum: maximum,
                                                  leadingInset: 0, spacing: MacPlayerShelf.spacing)
        return CGSize(width: width, height: card.sizeThatFits(.init(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: nil))
    }
}

private struct MacPlaylistSlot: View {
    let model: MacPlayerShelves
    let playlist: VideoPlaylistPlaybackContext
    let index: Int
    @Environment(MacSession.self) private var session
    @State private var failure: AppError?

    var body: some View {
        Group {
            if let item = playlist.items[index], MacPlayerShelves.belongs(item, to: playlist.accountID) {
                let playing = index == playlist.currentIndex
                MacPlayerEpisodeCard(item: playing ? model.presentation(for: item, spoilers: session.spoilers) : item,
                                     playing: playing, spoilers: session.spoilers, slot: index) {
                    model.selectSlot(index)
                }
                .disabled(!model.canPlay || !item.locallyValidatedPlayableSource || item.opensExternalSource
                          || item.isMetadataOnlyEpisode || item.isUpcomingUnaired)
            } else if let failure {
                Button("Retry") { playlist.retry() }.help(Text(failure.userMessage))
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: playlist.retryGeneration) {
            guard model.playlist === playlist else { return }
            failure = nil
            do {
                guard let item = try await playlist.item(at: index), MacPlayerShelves.belongs(item, to: playlist.accountID)
                else { throw AppError.invalidResponse }
            } catch {
                guard !Task.isCancelled, model.playlist === playlist else { return }
                failure = (error as? AppError) ?? .invalidResponse
            }
        }
    }
}

struct MacPlayerEpisodeCard: View {
    let item: MediaItem
    let playing: Bool
    let spoilers: SpoilerSettings
    var slot: Int?
    let play: () -> Void
    @Environment(\.plozzShowsProgressBars) private var progressBars

    private var title: String {
        let name = spoilers.title(for: item)
        if let slot { return "\(slot + 1). \(name)" }
        guard let number = item.episodeNumber, !spoilers.shouldHideText(for: item) else { return name }
        return "E\(number) · \(name)"
    }

    private var artwork: MacEpisodeArtwork {
        let placements: [ArtworkPlacement] = item.kind == .episode ? [.episodeThumbnail] : [.landscapeCard, .homeHero, .poster]
        for placement in placements {
            for case let .remote(url) in item.artworkReferences(for: placement) {
                return MacEpisodeArtwork(item, url: url, spoilers: spoilers)
            }
        }
        return MacEpisodeArtwork(item, url: nil, spoilers: spoilers)
    }

    var body: some View {
        if playing {
            label.accessibilityElement(children: .combine).accessibilityAddTraits(.isSelected)
        } else {
            Button(action: play) { label }
                .buttonStyle(MacVideoButtonStyle(.artwork))
                .accessibilityHint(item.resumeProgressFraction == nil ? Text("Play") : Text("Resume"))
        }
    }

    private var label: some View {
        let art = artwork
        let shape = RoundedRectangle(cornerRadius: 8)
        return VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(.quaternary)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    MacArtwork(url: art.url, maxPixels: 480, blurred: art.blurred, fadeIn: true) { image in
                        if let image { image.resizable().scaledToFill() }
                        else { Image(systemName: "film").font(.title).foregroundStyle(.secondary) }
                    }
                }
                .overlay(alignment: .bottom) {
                    if progressBars, let progress = item.resumeProgressFraction {
                        ResumeProgressCapsule(progress: progress, onLight: false, width: .infinity,
                                              height: 3, flexesToFitRow: true)
                            .shadow(radius: 2).padding(8)
                    }
                }
                .clipShape(shape)
                .overlay { if playing { shape.strokeBorder(.primary, lineWidth: 2) } }
                .accessibilityHidden(true)
            Text(verbatim: title).font(.headline)
            HStack(spacing: 4) {
                if item.isPlayed && !item.hasVisiblePlaybackProgress {
                    Text("Watched")
                } else if let runtime = item.cardRuntimeText {
                    if item.cardRuntimeIsRemaining { Text("\(runtime) left") }
                    else { Text(verbatim: runtime) }
                }
                if playing { Image(systemName: "waveform").accessibilityLabel("Now Playing") }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .contentShape(.rect)
        .help(title)
    }
}
#endif
