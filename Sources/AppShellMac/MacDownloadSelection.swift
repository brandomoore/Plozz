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
            _ = try await queue.enqueueGroup(requests)
            guard owner === library, !Task.isCancelled else { return }
            await reload()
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

    func selection(for item: MediaItem, version: MediaVersion?) async throws -> EpisodeDownloadSelection {
        guard let owner, canSave, item.sourceAccountID == nil || item.sourceAccountID == account.id else {
            throw AppError.accessRestricted
        }
        let provider = owner.provider
        let seed = item.taggingSource(account.id)
        var items: [MediaItem] = []
        let batch = provider as? any DownloadVersionBatchProviding
        if seed.kind == .season || seed.kind == .series {
            let children = try await provider.children(of: seed.id)
            let content = MacSeriesEpisodes.children(children, of: seed, season: seed.kind == .season ? seed : nil)
            items = content.filter { $0.kind == .episode }
            for season in content where season.kind == .season {
                try Task.checkCancellation()
                guard canSave else { throw AppError.accessRestricted }
                let rows = try await provider.episodes(inSeason: season.id, ofSeries: seed.id)
                items += MacSeriesEpisodes.children(rows, of: seed, season: season)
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
    var isSeasonAccessory = false
    @State private var request: MacDownloadRequest?
    @Environment(MacSession.self) private var session

    private func prepare() {
        request = MacDownloadRequest(downloads: downloads, item: item, version: version)
    }

    var body: some View {
        let existing = downloads.detailRecord(for: item, version: version)
        Group {
            if let existing {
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
            } else if isSeasonAccessory {
                Button("Download Season", systemImage: "arrow.down.circle", action: prepare)
                    .buttonStyle(MacSeasonActionStyle())
                    .accessibilityIdentifier("detail-season-download")
            } else {
                Button("Download", systemImage: "arrow.down.circle", action: prepare)
                    .modifier(MacHeroButton(.icon))
            }
        }
            .labelStyle(.iconOnly)
            .help(isSeasonAccessory ? "Download Season" : "Download").disabled(request != nil)
            .macDownloadPresentation($request, showsProgress: true)
    }
}

@MainActor
final class MacDownloadRequest: Identifiable {
    let downloads: MacDownloads
    let item: MediaItem
    let version: MediaVersion?
    let removal: DownloadedMediaRecord?
    let isCurrent: @MainActor () -> Bool

    init(downloads: MacDownloads, item: MediaItem, version: MediaVersion?, removal: DownloadedMediaRecord? = nil,
         isCurrent: @escaping @MainActor () -> Bool = { true }) {
        self.downloads = downloads
        self.item = item
        self.version = version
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
                    let selection = try await downloads.selection(for: item, version: version)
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
                MacDownloadPicker(selection: choice.selection, qualities: choice.qualities, quality: $quality) { selected in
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

struct MacDownloadPicker: View {
    @State var selection: EpisodeDownloadSelection
    let qualities: [DownloadQuality]
    @Binding var quality: DownloadQuality
    let submit: (EpisodeDownloadSelection) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette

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
            HStack(alignment: .firstTextBaseline) {
                Text("Download").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Selected: \(selection.selectedIDs.count)").monospacedDigit()
                if let bytes = selectedBytes {
                    Text("Estimated: \(bytes, format: .byteCount(style: .file))")
                        .foregroundStyle(palette.secondaryText).monospacedDigit()
                }
            }
            VStack(alignment: .leading, spacing: CardGeometry.inset) {
                if qualities.count == 1 {
                    LabeledContent("Quality") { Text(quality.menuTitle) }
                } else {
                    Picker("Quality", selection: $quality) {
                        ForEach(qualities, id: \.self) { Text($0.menuTitle).tag($0) }
                    }
                }
                Text(quality == .original ? "Keeps embedded tracks and saves available text subtitles." :
                        "Converted files may include fewer audio or subtitle tracks.")
                    .foregroundStyle(palette.secondaryText).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List {
                ForEach(seasons, id: \.id) { season in
                    Section {
                        ForEach(season.episodes) { episode in
                            MacDownloadChoice(episode: episode, selection: $selection, spoilers: session.spoilers)
                                .padding(.vertical, CardGeometry.inset)
                        }
                    } header: {
                        if selection.episodes.count > 1 {
                            if let number = season.id.number { Text("Season \(number)") }
                            else { Text("Episodes") }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(palette.fillSubtle, in: CardGeometry.content)
            .clipShape(CardGeometry.content)
            HStack {
                if selection.episodes.count > 1 {
                    Button("Select All") { for episode in selection.episodes { selection.setSelected(true, episode: episode) } }
                    Button("Deselect All") { for episode in selection.episodes { selection.setSelected(false, episode: episode) } }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Download") { submit(selection) }.keyboardShortcut(.defaultAction)
                    .disabled(selection.selectedIDs.isEmpty || session.switchingProfile)
            }
        }
        .padding(24)
        .frame(width: 520, height: selection.episodes.count > 1 ? 432 : 336)
        .tint(palette.accent)
    }
}

private struct MacDownloadChoice: View {
    let episode: EpisodeDownloadSelection.Episode
    @Binding var selection: EpisodeDownloadSelection
    let spoilers: SpoilerSettings

    var body: some View {
        let hidden = spoilers.shouldHideText(for: episode.item)
        let title = [hidden ? nil : episode.item.seasonEpisodeLabel, spoilers.title(for: episode.item)]
            .compactMap { $0 }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: CardGeometry.inset) {
            if episode.options.count > 1 {
                Text(verbatim: title).font(.headline).lineLimit(2)
            }
            ForEach(Array(episode.options.enumerated()), id: \.element.id) { index, option in
                Toggle(isOn: Binding(get: { selection.selectedIDs.contains(option.id) },
                                     set: { selection.setSelected($0, optionID: option.id) })) {
                    HStack {
                        VStack(alignment: .leading) {
                            if episode.options.count == 1 {
                                Text(verbatim: title).font(.headline).lineLimit(2)
                            }
                            if let detail = versionLabel(option.version, hidden: hidden) {
                                Text(verbatim: detail).lineLimit(2)
                                    .foregroundStyle(episode.options.count == 1 ? .secondary : .primary)
                            } else if episode.options.count > 1 {
                                Text("Version \(index + 1)")
                            }
                        }
                        Spacer(minLength: 0)
                        if episode.options.count > 1, option.id == episode.recommendedID {
                            Text("Recommended").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(.rect)
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private func versionLabel(_ version: MediaVersion, hidden: Bool) -> String? {
        // displayLabel can fall back to the provider's file name, including the episode title.
        guard hidden else { return version.displayLabel }
        let facts = [version.resolutionLabel, version.hdrLabel, version.audioLabel, version.sizeLabel].compactMap { $0 }
        return facts.isEmpty ? nil : facts.joined(separator: " · ")
    }
}
#endif
