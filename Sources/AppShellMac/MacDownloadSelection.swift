#if os(macOS)
import CoreModels
import DownloadRuntime
import EnginePlozzigenMac
import MediaDownloads
import MetadataKit
import PlaybackSelectionKit
import ProviderSilo
import SharedRendering
import SwiftUI

extension MacDownloads {
    func detailRecord(for item: MediaItem, version: MediaVersion?) -> DownloadedMediaRecord? {
        let version = version ?? item.selectedVersion
        guard !records.isEmpty, eligible(item, version: version) else { return nil }
        let sourceID = version?.sourceItemID ?? item.id
        let candidates = records.filter { $0.snapshot.kind == item.kind && $0.snapshot.sourceItemID == sourceID }
        let versionID = version?.id ?? item.selectedVersionID
        let exact = candidates.filter { $0.versionID == versionID }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        // A qualified version ID can differ from the provider ID saved with an older copy.
        // Never choose between multiple saved files by registry iteration order.
        if let mediaID = version?.playbackMediaSourceID ?? versionID {
            let matches = candidates.filter { $0.managedHTTPSource?.mediaSourceID == mediaID }
            return matches.count == 1 ? matches.first : nil
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    func eligible(_ item: MediaItem, version: MediaVersion?) -> Bool {
        canSave && [.movie, .episode].contains(item.kind) && !item.id.isEmpty &&
            item.locallyValidatedPlayableSource && !item.opensExternalSource && !item.isMetadataOnlyEpisode &&
            !item.isExtra && !item.isTrailer && !item.isYouTubeTrailer &&
            (item.sourceAccountID == nil || item.sourceAccountID == account.id) &&
            (version?.sourceAccountID == nil || version?.sourceAccountID == account.id) &&
            version?.isExternalSource != true
    }

    func save(_ item: MediaItem, version: MediaVersion?) async {
        await save([(item, version)], quality: account.server.provider == .mediaShare ? .original : settings.policy.quality)
    }

    func save(_ choices: [(MediaItem, MediaVersion?)], quality: DownloadQuality,
              batch: DownloadBatchKind? = nil, title: String? = nil) async { // l10n:content — provider title for the batch
        do {
            guard let library = owner, canSave, !choices.isEmpty else { throw AppError.accessRestricted }
            let activation = generation
            let policy = settings.policy
            let batchID = batch.map { _ in UUID().uuidString }
            var requests: [DownloadRequest] = []
            let existing = await registry.all()
            for (candidate, version) in choices {
                try Task.checkCancellation()
                guard activation == generation, eligible(candidate, version: version) else { throw AppError.accessRestricted }
                var item = candidate.taggingSource(account.id)
                item.id = version?.sourceItemID ?? item.id
                item.selectedVersionID = version?.playbackMediaSourceID ?? item.selectedVersionID
                guard !item.id.isEmpty, let identity = DownloadMediaIdentity.requestIdentity(for: item, existingRecords: existing)
                else { throw AppError.invalidResponse }
                let languages = library.viewer.trackMemory(accountID: account.id).preferredAudioLanguages(
                    for: item, policy: library.viewer.audioPolicy.resolvedPolicy(settings: library.playback.settings),
                    originalLanguage: ContentClassifier.originalAudioLanguage(for: item))
                var request = try await DownloadRequestBuilder.make(
                    item: item, provider: library.provider, kind: library.provider.kind, identity: identity,
                    snapshot: .init(item: item, sourceUserID: account.userID),
                    versionID: version?.id ?? item.selectedVersionID, mediaSourceID: item.selectedVersionID,
                    label: version?.displayLabel, groupID: item.seasonID, batchID: batchID,
                    batchKind: batch, batchTitle: title, batchExpectedCount: batchID == nil ? nil : choices.count,
                    quality: quality, policy: policy, languages: languages,
                    release: { await MacPlaybackRequest.video($0).release(on: library.provider) }
                ) {
                    guard self.canSave else { throw AppError.accessRestricted }
                    if requests.isEmpty {
                        let qualities = try await self.qualities(for: item)
                        guard qualities.contains(quality) else { throw MediaDownloadError.unsupportedSource }
                    }
                }
                if quality == .original {
                    request.expectedBytes = request.expectedBytes ?? version?.sizeBytes
                    if request.fileExtension?.isEmpty != false { request.fileExtension = version?.container }
                }
                if let ext = request.fileExtension, ext.contains("/") || ext.contains("\\") { throw AppError.invalidResponse }
                requests.append(request)
            }
            try Task.checkCancellation()
            guard owner === library, canSave, policy == settings.policy, activation == generation else { throw AppError.accessRestricted }
            try await enqueue(requests, artwork: choices.map(\.0))
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if case ProviderDownloadError.nativeServer(let message) = error { failure = message }
            else if quality != .original {
                failure = "Couldn’t prepare this quality. Try Original or turn off Limit Download Speed."
            } else { failure = "Couldn’t start the download." }
        }
    }

    func qualities(for item: MediaItem) async throws -> [DownloadQuality] {
        guard let library = owner, eligible(item, version: nil) else { throw AppError.accessRestricted }
        let options = settings.qualities
        if let silo = library.provider as? SiloProvider {
            let presets = try await silo.downloadCapability().quality_presets
            return options.filter { quality in
                guard let preset = try? SiloOfflineDownload.preset(quality) else { return false }
                return presets.contains(preset.name)
            }
        }
        guard library.provider.kind != .mediaShare,
              library.provider.kind != .jellyfin || settings.policy.maximumBytesPerSecond == nil else { return [.original] }
        let probe: PlaybackRequest?
        do {
            probe = try await library.provider.playbackInfo(for: item.id, mediaSourceID: item.selectedVersionID, forceTranscode: true)
        } catch StreamingQualityError.unavailable, StreamingQualityError.unsupported {
            // A server can offer the original file without a converted rendition.
            probe = nil
        }
        if let probe { await MacPlaybackRequest.video(probe).release(on: library.provider) }
        try Task.checkCancellation()
        guard owner === library, canSave else { throw AppError.accessRestricted }
        guard let probe else { return [.original] }
        if library.provider.kind == .emby, probe.audioTracks.isEmpty, settings.policy.maximumBytesPerSecond != nil { return [.original] }
        return probe.isTranscoding || probe.deliveryMode == .transcode ? options : [.original]
    }

    func selection(for item: MediaItem, version: MediaVersion?, episodes: [MediaItem]? = nil) async throws -> EpisodeDownloadSelection {
        guard let owner, canSave, item.sourceAccountID == nil || item.sourceAccountID == account.id else {
            throw AppError.accessRestricted
        }
        let provider = owner.provider
        let seed = item.taggingSource(account.id)
        var items: [MediaItem] = []
        let batch = provider as? any DownloadVersionBatchProviding
        if seed.kind == .season || seed.kind == .series || (seed.kind == .episode && episodes != nil) {
            if let episodes {
                if seed.kind == .episode {
                    guard let group = EpisodeDownloadSelection.groupedItems(episodes).first(where: {
                        $0.contains(where: { $0.stablePresentationID == seed.stablePresentationID })
                    }) else { throw AppError.notFound }
                    items = group
                } else {
                    items = MacSeriesEpisodes.children(episodes, of: seed, season: seed.kind == .season ? seed : nil)
                }
            } else {
                let children = try await provider.children(of: seed.id)
                let content = MacSeriesEpisodes.children(children, of: seed, season: seed.kind == .season ? seed : nil)
                items = content.filter { $0.kind == .episode }
                for season in content where season.kind == .season {
                    try Task.checkCancellation()
                    guard canSave else { throw AppError.accessRestricted }
                    let rows = try await provider.episodes(inSeason: season.id, ofSeries: seed.id)
                    items += MacSeriesEpisodes.children(rows, of: seed, season: season)
                }
            }
            items = items.filter { eligible($0, version: nil) }
            if let batch {
                items = try await EpisodeDownloadSelection.resolvingBulkVersions(for: items) { ids in
                    guard self.canSave else { throw AppError.accessRestricted }
                    return try await batch.downloadVersionItems(ids: ids)
                }
            }
        } else {
            guard eligible(seed, version: version) else { throw AppError.accessRestricted }
            let full: MediaItem
            if let batch { full = try await batch.downloadVersionItem(id: seed.id) }
            else { full = try await owner.playbackInventory(for: seed) }
            guard full.id == seed.id, full.kind == seed.kind, eligible(full, version: nil) else { throw AppError.notFound }
            var resolved = PlayerVersionSelection.item(opened: seed, resolved: full, authoritativeVersions: true)
            if let version {
                guard let match = PlayerVersionSelection.versions(for: resolved).first(where: {
                    $0.id == version.id || ($0.playbackMediaSourceID == version.playbackMediaSourceID &&
                        ($0.sourceItemID ?? seed.id) == (version.sourceItemID ?? seed.id))
                }) else { throw AppError.notFound }
                resolved.selectedVersionID = match.id
            }
            items = [resolved]
        }
        try Task.checkCancellation()
        guard self.owner === owner, canSave, !items.isEmpty else { throw AppError.notFound }
        return EpisodeDownloadSelection(items: items, preferences: owner.viewer.versionPreferences, capabilities: .detected())
    }
}

struct MacDownloadAction: View {
    let downloads: MacDownloads
    let item: MediaItem
    let version: MediaVersion?
    var seriesModel: MacSeriesEpisodes?
    var alternatives: [MediaItem]?
    @State private var request: MacDownloadRequest?
    @State private var showingSeries = false
    @Environment(MacSession.self) private var session

    private func prepare() {
        request = MacDownloadRequest(downloads: downloads, item: item, version: version, episodes: alternatives)
    }

    var body: some View {
        let existing = downloads.detailRecord(for: item, version: version)
        Group {
            if item.kind == .series {
                let button = Button("Downloads", systemImage: "arrow.down.circle") { showingSeries = true }
                if seriesModel != nil {
                    button.buttonStyle(MacSeasonActionStyle()).accessibilityIdentifier("detail-season-download")
                } else {
                    button.modifier(MacHeroButton(.icon))
                }
            } else if let existing {
                Menu {
                    switch existing.status {
                    case .completed:
                        Button("Play Download") { Task { await downloads.play(existing, session: session) } }
                    case .failed, .paused:
                        Button("Resume") { Task { await downloads.resume(existing) } }
                    default:
                        Button("Pause") { Task { await downloads.pause(existing) } }
                    }
                    Button("Download Options", action: prepare)
                    if existing.status == .completed {
                        Divider()
                        let action = MediaItemAction.removeDownload
                        Button(role: .destructive) {
                            request = MacDownloadRequest(downloads: downloads, item: item, version: version, removal: existing)
                        } label: {
                            Label { Text(action.title) } icon: { Image(systemName: action.systemImage) }
                        }
                    }
                } label: {
                    Label("Download Options", systemImage: existing.status == .completed ? "checkmark.circle.fill" : "arrow.down.circle")
                }.menuIndicator(.hidden).modifier(MacHeroButton(.menu))
            } else {
                Button("Download", systemImage: "arrow.down.circle", action: prepare)
                    .modifier(MacHeroButton(.icon))
            }
        }
        .labelStyle(.iconOnly)
        .help(item.kind == .series ? "Downloads" : "Download").disabled(request != nil)
        .macDownloadPresentation($request, showsProgress: true)
        .sheet(isPresented: $showingSeries) {
            MacSeriesDownloadsSheet(downloads: downloads, series: item, model: seriesModel)
        }
    }
}

@MainActor
final class MacDownloadRequest: Identifiable {
    let downloads: MacDownloads
    let item: MediaItem
    let version: MediaVersion?
    let episodes: [MediaItem]?
    let removal: DownloadedMediaRecord?
    let isCurrent: @MainActor () -> Bool

    init(downloads: MacDownloads, item: MediaItem, version: MediaVersion?, episodes: [MediaItem]? = nil,
         removal: DownloadedMediaRecord? = nil,
         isCurrent: @escaping @MainActor () -> Bool = { true }) {
        self.downloads = downloads
        self.item = item
        self.version = version
        self.episodes = episodes
        self.removal = removal
        self.isCurrent = isCurrent
    }
}

extension View {
    // The card, not the transient menu, owns preparation and the resulting sheet.
    func macDownloadPresentation(_ request: Binding<MacDownloadRequest?>, showsProgress: Bool = false) -> some View {
        overlay {
            if let current = request.wrappedValue {
                MacDownloadPresentation(request: current, showsProgress: showsProgress) {
                    if request.wrappedValue === current { request.wrappedValue = nil }
                }
                .id(current.id)
            }
        }
    }
}

private struct MacDownloadPresentation: View {
    private struct Picker: Identifiable {
        let id = UUID()
        let selection: EpisodeDownloadSelection
        let qualities: [DownloadQuality]
    }

    let request: MacDownloadRequest
    let showsProgress: Bool
    let finish: () -> Void
    @State private var picker: Picker?
    @State private var quality: DownloadQuality = .original
    @State private var removal: [DownloadedMediaRecord] = []
    @Environment(MacSession.self) private var session

    private var downloads: MacDownloads { request.downloads }
    private var item: MediaItem { request.item }
    private var batch: DownloadBatchKind? { item.kind == .series ? .show : item.kind == .season ? .season : nil }

    var body: some View {
        Color.clear
            .overlay {
                if showsProgress, picker == nil, request.removal == nil { ProgressView().controlSize(.small) }
            }
            .allowsHitTesting(false)
            .modifier(MacDownloadRemovalConfirmation(downloads: downloads, removal: $removal))
            .onChange(of: removal.isEmpty) { if removal.isEmpty { finish() } }
            .task {
                defer { if picker == nil && removal.isEmpty { finish() } }
                guard request.isCurrent(), downloads.canSave else { return }
                let version = request.version
                let existing = downloads.detailRecord(for: item, version: version)
                if let record = request.removal {
                    guard existing?.identityKey == record.identityKey, existing?.createdAt == record.createdAt,
                          existing?.status == .completed else { return }
                    removal = [record]
                    return
                }
                do {
                    let selection = try await downloads.selection(for: item, version: version, episodes: request.episodes)
                    guard request.isCurrent() else { return }
                    guard let first = selection.selectedOptions.first else { throw AppError.notFound }
                    let qualities: [DownloadQuality]
                    do { qualities = try await downloads.qualities(for: first.item) }
                    catch let error as AppError where !error.isTransportFailure && !error.deniesLibraryAccess &&
                        downloads.account.server.provider != .silo {
                        qualities = [.original]
                    }
                    try Task.checkCancellation()
                    guard request.isCurrent() else { return }
                    guard downloads.canSave, !qualities.isEmpty else { throw AppError.notFound }
                    let preferred = downloads.settings.policy.quality
                    quality = qualities.contains(preferred) ? preferred : qualities[0]
                    if selection.requiresConfirmation(alwaysAsk: existing != nil || downloads.settings.preferences.asksBeforeDownloading,
                                                      isBulk: batch != nil) || quality != preferred {
                        picker = Picker(selection: selection, qualities: qualities)
                    } else { await enqueue(selection) }
                } catch {
                    if !Task.isCancelled && request.isCurrent() && downloads.available {
                        downloads.failure = "Couldn’t load download options."
                    }
                }
            }
            .sheet(item: $picker, onDismiss: finish) { choice in
                MacDownloadPicker(selection: choice.selection, qualities: choice.qualities, quality: $quality,
                                  isBulk: batch != nil) { selected in
                    picker = nil
                    Task { await enqueue(selected) }
                }
            }
    }

    private func enqueue(_ selection: EpisodeDownloadSelection) async {
        guard request.isCurrent(), downloads.canSave else { return }
        let activation = downloads.generation
        let requested = quality
        await downloads.settings.updateNotifications(for: session.library?.downloadSources ?? [], requestPermission: true)
        guard activation == downloads.generation, request.isCurrent(), downloads.canSave, !Task.isCancelled else { return }
        await downloads.save(selection.selectedOptions.map { ($0.item, $0.version) },
                             quality: requested, batch: batch, title: batch == nil ? nil : item.title)
    }
}

struct MacSeriesDownloadsSheet: View {
    let downloads: MacDownloads
    let series: MediaItem
    let model: MacSeriesEpisodes?
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: LoadState<SeriesDownloadSeasons> = .idle
    @State private var selected: SeriesDownloadSeason?
    @State private var episodes: LoadState<[MediaItem]> = .idle
    @State private var request: MacDownloadRequest?
    @State private var attempt = UUID()

    private var authorized: Bool {
        guard let owner = downloads.owner, let root = session.library else { return false }
        return downloads.canSave && root.source(series.sourceAccountID) === owner
            && session.viewer === owner.viewer && session.profileID == owner.profileID
            && !session.switchingProfile && !session.needsUnlock && session.unlockRequest == nil
            && root.discoveryScope.allows(accountID: owner.account.id, libraryID: series.libraryID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if selected != nil {
                    Button("Back", systemImage: "chevron.backward") { selected = nil }
                        .labelStyle(.iconOnly).help("Back")
                }
                (selected?.macTitle ?? Text("Downloads"))
                    .font(.title2.bold()).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer()
                if request != nil { ProgressView().controlSize(.small) }
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .controlSize(.large).buttonBorderShape(.capsule)
            if authorized {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let selected {
                            switch episodes {
                            case .loaded(let items): episodePage(selected, items: items)
                            case .failed(let error): retry(error)
                            case .empty: Text("No episodes available.")
                            case .idle, .loading: ProgressView("Loading episodes…")
                            }
                        } else {
                            switch catalog {
                            case .loaded(let seasons): seasonPage(seasons)
                            case .failed(let error): retry(error)
                            case .empty: Text("No Downloads Available")
                            case .idle, .loading: ProgressView("Loading seasons…")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(request != nil)
                .task(id: attempt) { await load() }
                .id(selected?.id)
                .macDownloadPresentation($request)
            } else {
                ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
            }
        }
        .padding(20)
        .frame(width: 540, height: 500)
        .tint(palette.accent)
        .onChange(of: session.library?.revision) { dismiss() }
        .onChange(of: authorized) { if !authorized { dismiss() } }
    }

    private func retry(_ error: AppError) -> some View {
        HStack {
            Text(error.userMessage)
            Spacer()
            Button("Retry") { attempt = UUID() }
        }
    }

    private func load() async {
        guard authorized, let owner = downloads.owner, let revision = session.library?.revision else { return }
        let cached = model?.requestChildren(for: revision)
        do {
            if let selected {
                episodes = .loading
                let items = try await MacSeriesEpisodes.libraryEpisodes(in: selected, of: series, owner: owner,
                                                                        reusing: model, revision: revision) {
                    authorized && session.library?.revision == revision
                }
                guard !Task.isCancelled, authorized, session.library?.revision == revision else { return }
                let available = SeasonEpisodeList.downloadableEpisodes(from: items, for: series)
                    .filter { downloads.eligible($0, version: nil) }
                episodes = available.isEmpty ? .empty : .loaded(available)
            } else {
                if catalog.value != nil { return }
                catalog = .loading
                let content: [MediaItem]
                if let cached { content = cached }
                else {
                    let rows = try await owner.provider.children(of: series.id)
                    guard !Task.isCancelled, authorized, session.library?.revision == revision else { return }
                    content = MacSeriesEpisodes.children(rows, of: series, season: nil)
                }
                let seasons = SeriesDownloadSeasons(librarySeasons: content, looseEpisodes: content, requestAvailability: nil)
                catalog = seasons.rows.isEmpty && seasons.unassignedEpisodes.isEmpty ? .empty : .loaded(seasons)
            }
        } catch {
            guard !Task.isCancelled, authorized else { return }
            let failure = (error as? AppError) ?? .invalidResponse
            if selected == nil { catalog = .failed(failure) }
            else { episodes = .failed(failure) }
        }
    }

    @ViewBuilder private func seasonPage(_ seasons: SeriesDownloadSeasons) -> some View {
        bulkAction(item: series, title: Text(verbatim: series.title), detail: Text("Seasons: \(seasons.rows.count.formatted())"))
        MacSeriesSeasonRows(rows: seasons.rows, series: series, open: { row in
            episodes = .idle
            selected = row
        }) { _ in EmptyView() }
        if !seasons.unassignedEpisodes.isEmpty {
            episodeRows(EpisodeDownloadSelection.groupedItems(seasons.unassignedEpisodes))
        }
    }

    @ViewBuilder private func episodePage(_ row: SeriesDownloadSeason, items: [MediaItem]) -> some View {
        let groups = EpisodeDownloadSelection.groupedItems(items)
        let item = row.librarySeasons.count == 1 && row.looseEpisodes.isEmpty ? row.librarySeasons[0] : series
        bulkAction(item: item, title: row.macTitle, detail: Text("Episodes: \(groups.count.formatted())"), items: items)
        episodeRows(groups)
    }

    private func bulkAction(item: MediaItem, title: Text, detail: Text, items: [MediaItem]? = nil) -> some View {
        HStack(spacing: 12) {
            MacDownloadSheetArtwork(item: item, series: series)
            VStack(alignment: .leading, spacing: 4) {
                title.font(.headline).lineLimit(2)
                detail.foregroundStyle(.secondary)
            }
            Spacer()
            Button("Download All", systemImage: "arrow.down.circle") {
                guard authorized else { return }
                request = MacDownloadRequest(downloads: downloads, item: item, version: nil, episodes: items,
                                             isCurrent: { authorized })
            }
            .controlSize(.large).buttonBorderShape(.capsule)
        }
        .padding(12)
        .background(palette.fillSubtle, in: CardGeometry.card)
    }

    private func episodeRows(_ groups: [[MediaItem]]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Episodes").font(.headline).accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: 0) {
                ForEach(groups, id: \.first?.stablePresentationID) { group in
                    if let episode = group.first {
                        episodeRow(episode, alternatives: group, first: episode.id == groups.first?.first?.id)
                    }
                }
            }
            .background(palette.fillSubtle, in: CardGeometry.card)
        }
    }

    @ViewBuilder private func episodeRow(_ episode: MediaItem, alternatives: [MediaItem], first: Bool) -> some View {
        if !first { Divider().padding(.leading, 112) }
        HStack(spacing: 12) {
            MacDownloadSheetArtwork(item: episode, series: series)
            VStack(alignment: .leading, spacing: 4) {
                if let number = episode.episodeNumber, !session.spoilers.shouldHideText(for: episode) {
                    Text("Episode \(number)").font(.caption).foregroundStyle(.secondary)
                }
                Text(verbatim: session.spoilers.title(for: episode)).font(.headline).lineLimit(2)
            }
            Spacer()
            MacDownloadAction(downloads: downloads, item: episode, version: episode.selectedVersion,
                              alternatives: alternatives.count > 1 ? alternatives : nil)
        }
        .padding(12)
    }
}

struct MacDownloadPicker: View {
    @State var selection: EpisodeDownloadSelection
    let qualities: [DownloadQuality]
    @Binding var quality: DownloadQuality
    var isBulk = true
    let submit: (EpisodeDownloadSelection) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @State private var focusedEpisode: EpisodeDownloadSelection.Episode?
    @State private var availableSpace: String?

    private struct Season: Hashable {
        let account: String?
        let series: String?
        let number: Int?
        let unnumberedID: String?

        init(_ episode: EpisodeDownloadSelection.Episode) {
            let item = episode.item
            account = item.sourceAccountID
            series = item.seriesID
            number = item.seasonNumber
            unnumberedID = number == nil ? item.seasonID : nil
        }
    }

    private var seasons: [(id: Season, episodes: [EpisodeDownloadSelection.Episode])] {
        var order: [Season] = []
        var groups: [Season: [EpisodeDownloadSelection.Episode]] = [:]
        for episode in selection.episodes {
            let season = Season(episode)
            if groups[season] == nil { order.append(season) }
            groups[season, default: []].append(episode)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    private var selectedBytes: Int64? {
        var total: Int64 = 0
        for option in selection.selectedOptions {
            let size = quality == .original ? option.version.sizeBytes :
                DownloadRequestBuilder.estimatedRenditionBytes(runtime: option.item.runtime, quality: quality)
            guard let size, size > 0, size <= Int64.max - total else { return nil }
            total += size
        }
        return total > 0 ? total : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let focusedEpisode {
                    Button("Back", systemImage: "chevron.backward") { self.focusedEpisode = nil }
                        .labelStyle(.iconOnly).help("Back")
                    Text(verbatim: session.spoilers.title(for: focusedEpisode.item))
                        .font(.title2.bold()).lineLimit(1).accessibilityAddTraits(.isHeader)
                } else {
                    Text("Download").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if focusedEpisode == nil, isBulk {
                    let allSelected = selection.episodes.allSatisfy { episode in
                        episode.options.contains { selection.selectedIDs.contains($0.id) }
                    }
                    Button(allSelected ? "Deselect All" : "Select All") {
                        for episode in selection.episodes where allSelected || !episode.options.contains(where: {
                            selection.selectedIDs.contains($0.id)
                        }) {
                            selection.setSelected(!allSelected, episode: episode)
                        }
                    }
                }
            }
            .controlSize(.large).buttonBorderShape(.capsule)
            if let focusedEpisode {
                versions(focusedEpisode)
            } else {
                summary
                if !isBulk, selection.episodes.count == 1, let episode = selection.episodes.first {
                    versions(episode)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(seasons, id: \.id) { season in
                                Section {
                                    ForEach(season.episodes) { episode in
                                        MacDownloadChoice(episode: episode, selection: $selection,
                                                          spoilers: session.spoilers) {
                                            focusedEpisode = episode
                                        }
                                        if episode.id != season.episodes.last?.id { Divider() }
                                    }
                                } header: {
                                    Group {
                                        if let number = season.id.number { Text("Season \(number)") }
                                        else { Text("Episodes") }
                                    }
                                    .font(.headline).foregroundStyle(palette.secondaryText)
                                    .accessibilityAddTraits(.isHeader)
                                }
                            }
                        }
                        .padding(14)
                    }
                    .background(palette.fillSubtle, in: CardGeometry.card)
                    .clipShape(CardGeometry.card)
                }
            }
            HStack(spacing: 12) {
                Text("Selected: \(selection.selectedIDs.count.formatted())").monospacedDigit()
                if let bytes = selectedBytes {
                    Text("Estimated: \(bytes, format: .byteCount(style: .file))")
                        .foregroundStyle(palette.secondaryText).monospacedDigit()
                }
                Spacer()
                if focusedEpisode != nil {
                    Button("Done") { focusedEpisode = nil }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Download") { submit(selection) }.keyboardShortcut(.defaultAction)
                        .disabled(selection.selectedIDs.isEmpty || session.switchingProfile)
                }
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 540, height: isBulk || (selection.episodes.first?.options.count ?? 0) > 2 ? 500 : 372)
        .tint(palette.accent)
        .onExitCommand {
            if focusedEpisode != nil { focusedEpisode = nil }
            else { dismiss() }
        }
        .task {
            availableSpace = await Task.detached(priority: .utility) {
                let bytes = try? DownloadStorageCapacity.device.availableBytes(at: .applicationSupportDirectory)
                return MediaFileSizeFormatter.string(fromByteCount: bytes)
            }.value
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if qualities.count == 1 {
                    LabeledContent("Quality") { Text(quality.menuTitle) }.fixedSize()
                } else {
                    Picker("Quality", selection: $quality) {
                        ForEach(qualities, id: \.self) { Text($0.menuTitle).tag($0) }
                    }
                    .frame(maxWidth: 210)
                }
                Spacer()
                if let availableSpace {
                    Text("Available: \(availableSpace)").foregroundStyle(palette.secondaryText)
                }
            }
            Text(quality == .original ? "Keeps embedded tracks and saves available text subtitles." :
                    "Converted files may include fewer audio or subtitle tracks.")
                .foregroundStyle(palette.secondaryText).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func versions(_ episode: EpisodeDownloadSelection.Episode) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if focusedEpisode == nil {
                    HStack(spacing: 12) {
                        MacDownloadSheetArtwork(item: episode.item)
                        Text(verbatim: session.spoilers.title(for: episode.item)).font(.headline)
                    }
                    Divider()
                }
                ForEach(Array(episode.options.enumerated()), id: \.element.id) { index, option in
                    let selected = selection.selectedIDs.contains(option.id)
                    Button {
                        if episode.item.kind == .movie {
                            selection.setSelected(false, episode: episode)
                            selection.setSelected(true, optionID: option.id)
                        } else {
                            selection.setSelected(!selected, optionID: option.id)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.title2).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Version \(index + 1)").font(.headline)
                                    if option.id == episode.recommendedID {
                                        Text("Recommended").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                if let name = session.library?.source(option.item.sourceAccountID)?.sourceName {
                                    Text(verbatim: name).foregroundStyle(.secondary)
                                }
                                if let detail = option.version.downloadSummary {
                                    Text(verbatim: detail).foregroundStyle(.secondary)
                                }
                                if !session.spoilers.shouldHideText(for: episode.item),
                                   let file = option.version.fileName ?? option.version.name {
                                    Text(verbatim: file).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("download-version-\(index + 1)")
                    if index + 1 < episode.options.count { Divider() }
                }
            }
            .padding(14)
        }
        .background(palette.fillSubtle, in: CardGeometry.card)
        .clipShape(CardGeometry.card)
    }
}

private extension MediaVersion {
    var downloadSummary: String? {
        let facts = [resolutionLabel, hdrLabel, audioLabel, sizeLabel].compactMap { $0 }
        return facts.isEmpty ? nil : facts.joined(separator: " · ")
    }
}

private struct MacDownloadChoice: View {
    let episode: EpisodeDownloadSelection.Episode
    @Binding var selection: EpisodeDownloadSelection
    let spoilers: SpoilerSettings
    let openVersions: () -> Void

    var body: some View {
        let selected = episode.options.filter { selection.selectedIDs.contains($0.id) }
        let title = spoilers.title(for: episode.item)
        HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { !selected.isEmpty }, set: { selection.setSelected($0, episode: episode) })) {
                Text(verbatim: title)
            }
            .toggleStyle(.checkbox).labelsHidden()
            Button {
                if episode.options.count > 1 { openVersions() }
                else { selection.setSelected(selected.isEmpty, episode: episode) }
            } label: {
                HStack(spacing: 12) {
                    MacDownloadSheetArtwork(item: episode.item)
                    VStack(alignment: .leading, spacing: 4) {
                        if let number = episode.item.episodeNumber, !spoilers.shouldHideText(for: episode.item) {
                            Text("Episode \(number)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(verbatim: title).font(.headline).lineLimit(2)
                        if selected.count > 1 {
                            Text("\(selected.count) versions selected").font(.subheadline).foregroundStyle(.secondary)
                        } else if let detail = selected.first?.version.downloadSummary {
                            Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if episode.options.count > 1 {
                        Text("\(episode.options.count) versions").foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

struct MacDownloadSheetArtwork: View {
    let item: MediaItem
    var series: MediaItem?
    var season: SeriesDownloadSeason?
    @Environment(MacSession.self) private var session

    var body: some View {
        let landscape = item.kind == .episode
        let placement: ArtworkPlacement = landscape ? .episodeThumbnail : item.kind == .season ? .seasonPoster : .poster
        let local = season?.librarySeasons.isEmpty == true ? [] : item.artworkReferences(for: placement)
        let poster = season?.requestState?.posterURL.map { [ArtworkReference.remote($0)] } ?? []
        let fallback = season?.catalogSeriesPosterURL.map { [ArtworkReference.remote($0)] } ?? []
        let candidates = local + poster + item.artworkReferences(for: .poster)
            + (series?.artworkReferences(for: .poster) ?? []) + fallback
        let artwork = MacEpisodeArtwork(item, candidates: candidates, spoilers: session.spoilers, portrait: !landscape)
        MacPreferredArtwork(item: item, area: .downloads, placements: [placement], local: artwork.candidates) { candidates in
            MacPosterArtwork(candidates: candidates, maxPixels: 320, blurred: artwork.blurred,
                             symbol: .init(for: item), cornerRadius: 6, glyphSize: 18)
        }
        .frame(width: landscape ? 88 : 44, height: landscape ? 50 : 66)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityHidden(true)
    }
}
#endif
