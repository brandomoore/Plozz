#if os(macOS)
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import HeroKit
import HomeBrowseKit
import MetadataKit
import PlaybackSelectionKit
import SeerService
import SharedRendering
import SwiftUI
import TrackerSettingsUI

struct MacDetailServerPicker: View {
    let root: MacLibrary
    let choices: [MediaSourceRef]
    @Binding var selection: String

    var body: some View {
        Picker("Server", selection: $selection) {
            ForEach(choices) { copy in
                if let source = root.source(copy.accountID) {
                    Text(verbatim: source.sourceLabel).tag(copy.id)
                }
            }
        }
    }
}

struct MacSourceDetail: View {
    let root: MacLibrary
    let owner: MacLibrary
    let item: MediaItem
    var opensSeries = false
    @State private var selection: String?

    var body: some View {
        let copies = item.sources.filter {
            $0.kind == item.kind && !item.rejectedSourceIDs.contains($0.id) && root.source($0.accountID)?.authorized == true
        }
        let preferred = copies.first { $0.accountID == owner.account.id && $0.itemID == item.id }
        let choices = DetailPlaybackSelection.serverChoices(from: preferred.map { [$0] + copies } ?? copies)
        let selected = choices.first { $0.id == selection }
        let library = selected.flatMap { root.source($0.accountID) } ?? owner
        let target = selected.map { item.selectingSource($0, explicit: true) } ?? item
        let picker = preferred.flatMap { preferred in
            choices.count > 1 ? MacDetailServerPicker(root: root, choices: choices, selection: Binding(
                get: { selected?.id ?? preferred.id }, set: { selection = $0 }
            )) : nil
        }
        Group {
            if opensSeries, target.kind == .episode {
                MacEpisodeDestination(library: library, original: item, episode: target, serverPicker: picker)
            } else {
                MacDetail(library: library, item: target, serverPicker: picker)
            }
        }
        .id(selected?.id ?? preferred?.id ?? target.stablePresentationID)
    }
}

struct MacEpisodeDestination: View {
    let library: MacLibrary
    let original: MediaItem
    let episode: MediaItem
    var serverPicker: MacDetailServerPicker?
    @State private var resolved: MediaItem?
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let sameSource = original.sourceAccountID == episode.sourceAccountID && original.id == episode.id
        if let child = sameSource ? episode : resolved {
            MacDetail(library: library, item: SeriesEpisodeEntry.parent(for: child, originAccountID: library.account.id) ?? child,
                      serverPicker: serverPicker)
        } else if let failure {
            VStack {
                Text(failure)
                serverPicker
            }
        } else {
            // A merged episode's server picker carries episode IDs, not the other server's series ID.
            ProgressView().task {
                do {
                    let child = try await library.detail(for: episode)
                    guard child.id == episode.id, child.sourceAccountID == library.account.id else { throw AppError.invalidResponse }
                    resolved = child
                } catch {
                    if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load details." }
                }
            }
        }
    }
}

struct MacPersonalRatingAction: View {
    @Environment(\.personalRatingMenu) private var personalRatingMenu

    var body: some View {
        if let personalRatingMenu {
            personalRatingMenu.menuStyle(.button).modifier(MacHeroButton(.secondary))
        }
    }
}

struct MacDetailActions: View {
    let library: MacLibrary
    let item: MediaItem
    @Environment(\.macPlaylistOrigin) private var playlistOrigin
    @Environment(\.macDownloadOrigin) private var downloadOrigin
    let downloadVersion: MediaVersion?
    let trailer: MediaItem?
    let versions: [MediaVersion]
    let checkedVersions: Bool
    @Binding var versionID: String?
    @Binding var quality: StreamingQuality
    @Binding var loadingVersions: Bool
    let update: (MediaItem, Bool) -> Void
    var episodes: MacSeriesEpisodes?
    var requests: MacRequestState?
    var serverPicker: MacDetailServerPicker?
    @State private var editing: StreamingQuality?
    @Environment(MacSession.self) private var session
    @Environment(\.personalRatingMenu) private var rating
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canPlay: Bool {
        item.locallyValidatedPlayableSource && !item.opensExternalSource && !item.isMetadataOnlyEpisode
    }

    private var video: Bool {
        canPlay && [.movie, .episode, .video].contains(item.kind)
    }

    var versionPicker: MacHeroVersionPicker? {
        guard video, versions.count > 1 else { return nil }
        return MacHeroVersionPicker(library: library, item: item, versions: versions, versionID: $versionID)
    }

    private enum Extra {
        case trailer(MediaItem), watched(MediaItem), watchlist, navigate(MediaItemAction, MediaItem)
    }

    var body: some View {
        // The request presenter stays mounted even when it has no button.
        HStack(spacing: 0) {
            download
            request
            otherActions
        }
        .animation(reduceMotion ? nil : MacDetail.revealAnimation, value: requestSettled)
    }

    @ViewBuilder private var otherActions: some View {
        let support = (library.provider as? any StreamingQualityProviding)?.streamingQualitySupport
        let checksVersions = library.provider.playbackInventoryRequiresEnrichment && item.kind != .video
        let players = video && [.jellyfin, .emby, .plex].contains(library.provider.kind)
            ? MacExternalPlayer.playWithOptions(session.externalPlayer.settings) : []
        let singleVersion = video && checksVersions && checkedVersions && versions.count <= 1
        let hasOptions = video && (!players.isEmpty || support != nil || singleVersion || (item.resumePosition ?? 0) > 0)
        let canCheck = video && checksVersions && !checkedVersions && versions.count <= 1
        let extras = actions()
        if item.watchlistSubject.id != item.id, library.supportsFavorites {
            MacHeroWatchlist(owner: library, item: item).id(item.stablePresentationID)
                .padding(.trailing, MacHeroButton.spacing)
        }
        ViewThatFits(in: .horizontal) {
            ForEach((0...extras.count).reversed(), id: \.self) { count in
                HStack(spacing: MacHeroButton.spacing) {
                    ForEach(0..<count, id: \.self) { index in
                        command(extras[index]).labelStyle(.iconOnly).modifier(MacHeroButton(.icon))
                    }
                    if serverPicker != nil || hasOptions || canCheck || rating != nil || count < extras.count {
                        Menu {
                            serverPicker
                            ForEach(count..<extras.count, id: \.self) { index in
                                command(extras[index])
                            }
                            if canCheck {
                                Button("Check Versions", systemImage: "square.stack") { loadingVersions = true }
                                    .disabled(loadingVersions).help("Check Versions")
                            }
                            rating
                            MacExternalPlayerActions(players: players) { player in
                                session.play(item.requestingExternalPlayer(player), version: versions.first { $0.id == versionID },
                                             quality: quality, playlistOrigin: playlistOrigin)
                            }
                            if video, (item.resumePosition ?? 0) > 0 {
                                Button("Start Over", systemImage: "arrow.counterclockwise", action: restart)
                            }
                            if singleVersion { Text("One version available") }
                            if video, let support {
                                Menu("Quality") { MacQualityChoices(support: support, selection: $quality, editing: $editing) }
                            }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 14, height: 14)
                        }
                        .menuIndicator(.hidden).accessibilityLabel("More actions")
                        .modifier(MacHeroButton(.menu)).help("More actions")
                        .accessibilityIdentifier("detail-more-actions")
                    }
                }.fixedSize()
            }
        }
        .sheet(item: $editing) { value in
            if let support {
                MacCustomQualityEditor(quality: value, support: support) { quality = $0 }
                    .macAppearance(session.appearance)
            }
        }
    }

    private var requestSettled: Bool {
        guard let revision = session.library?.revision, episodes?.requestChildren(for: revision) != nil else { return false }
        return requests?.status.availability != nil
    }

    private var authorizedSeries: (episodes: MacSeriesEpisodes, revision: UUID)? {
        guard item.kind == .series, let episodes, item.locallyValidatedPlayableSource, !item.opensExternalSource,
              item.sourceAccountID == library.account.id, let root = session.library,
              root.source(library.account.id) === library, session.profileID == library.profileID, library.authorized,
              library.discoveryScope.allows(accountID: library.account.id, libraryID: item.libraryID) else { return nil }
        return (episodes, root.revision)
    }

    @ViewBuilder private var request: some View {
        if let (episodes, revision) = authorizedSeries, !item.isPersonalVideo,
           let discovery = library.viewer.discovery, let scope = discovery.audience,
           scope.accounts.contains(library.account.id), discovery.seer.hasRequestDestination,
           discovery.seer.hasRequestIdentity(for: item) {
            if !episodes.catalogFailed {
                MacRequestAction(discovery: discovery, item: item,
                                 children: episodes.requestChildren(for: revision), episodes: episodes, pageState: requests)
                    .id(scope)
            }
        }
    }

    @ViewBuilder private var download: some View {
        if item.kind == .series {
            if let (episodes, _) = authorizedSeries, let downloads = library.downloads, downloads.canSave {
                MacDownloadAction(downloads: downloads, item: item, version: nil, seriesModel: episodes)
                    .id(item.stablePresentationID)
                    .padding(.trailing, MacHeroButton.spacing)
            }
        } else if let root = session.library,
                  let target = MacProviderActionTarget(item: item, root: root, session: session,
                                                       isCurrent: { root.source(item.sourceAccountID) === library }),
                  let downloads = target.downloads, downloads.canSave,
                  item.kind == .season || downloads.eligible(item, version: downloadVersion) {
            MacDownloadAction(downloads: downloads, item: item, version: downloadVersion)
                .id(downloadVersion?.id ?? item.stablePresentationID)
                .padding(.trailing, MacHeroButton.spacing)
        }
    }

    private func actions() -> [Extra] {
        var result: [Extra] = []
        if let trailer, trailer.youTubeTrailerWatchURL != nil ||
            (!trailer.isYouTubeTrailer && trailer.locallyValidatedPlayableSource && !trailer.opensExternalSource) {
            result.append(.trailer(trailer))
        }
        if !(item.watchlistSubject.id != item.id && library.supportsFavorites), library.canToggleFavorite(item) {
            result.append(.watchlist)
        }
        let target = item.kind.needsPlaybackTargetResolution ? MacHeroPlayback.knownTarget(for: item, session: session) : item
        if library.provider is any WatchStateProviding, canPlay, let target, [.movie, .episode].contains(target.kind),
           !library.playback.trackerWatchHistory.enabled ||
            MediaItemActionCatalog.supportsTrackerOnlyAction(target.isPlayed ? .markUnwatched : .markWatched,
                                                             item: target, history: library.playback.trackerWatchHistory) {
            result.append(.watched(target))
        }
        if library.provider is any MediaFileBrowsing, item.kind != .folder,
           let container = item.fileBrowserContainerID, !container.isEmpty {
            result.append(.navigate(.browseFiles, MediaItem(
                id: container, title: item.title, kind: .folder, allowsTitleBasedMetadataMatching: false,
                sourceAccountID: library.account.id
            )))
        }
        if item.kind == .episode, let series = SeriesEpisodeEntry.parent(for: item) {
            result.append(.navigate(.goToSeason, series))
        }
        return result
    }

    @ViewBuilder private func command(_ extra: Extra) -> some View {
        switch extra {
        case .watched(let target):
            let action: MediaItemAction = target.isPlayed ? .markUnwatched : .markWatched
            icon(action.title, symbol: target.isPlayed ? "checkmark.circle.fill" : "eye") { update(target, false) }
        case .watchlist:
            let saved = library.universal?.universalWatchlistMembership(item) ?? item.isFavorite
            let action: MediaItemAction = saved ? .removeFromWatchlist : .addToWatchlist
            icon(action.title, symbol: saved ? "bookmark.fill" : "bookmark") { update(item, true) }
                .accessibilityIdentifier("detail-watchlist")
        case .navigate(let action, let destination):
            NavigationLink(value: MacTitleRoute(item: destination)) {
                Label { Text(action.title) } icon: { Image(systemName: action.systemImage) }
            }.help(Text(action.title))
        case .trailer(let trailer):
            if let url = trailer.youTubeTrailerWatchURL {
                Link(destination: url) { Label("Watch on YouTube", systemImage: "film.fill") }
                    .help("Watch on YouTube")
            } else {
                icon(trailer.trailerActionTitle, symbol: "film.fill") { session.play(trailer) }
            }
        }
    }

    private func restart() {
        let version = versions.first { $0.id == versionID }
        if let origin = downloadOrigin, origin.matches(item, version: version) {
            Task { await origin.downloads.play(origin.record, session: session, restart: true) }
        } else {
            session.play(item, version: version, quality: quality, restart: true, playlistOrigin: playlistOrigin)
        }
    }

    private func icon(_ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title) } icon: { Image(systemName: symbol) }
        }
        .help(Text(title))
    }
}

struct MacDetailCredits: View {
    private static let width: CGFloat = 112
    let owner: MacLibrary
    let credits: [MediaPersonCredit]
    var loading = false
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 0) {
            if loading {
                MacCardRail(title: Text("Cast & Crew"), customTitle: nil, preferredWidth: Self.width,
                            loadingCard: .init(layout: .person)) { _ in EmptyView() }
                    .transition(.identity)
            } else {
                rail.transition(.identity)
            }
        }
        .modifier(MacCardArrival(loaded: !loading))
    }

    private var rail: some View {
        MacBrowseLinks(key: \MacPersonRoute.linkID) { focus, open in
            MacCardRail(title: Text("Cast & Crew"), customTitle: nil, preferredWidth: Self.width) { width in
                ForEach(credits) { credit in
                    let person = credit.person
                    MacPersonLink(route: MacPersonRoute(person: person, owner: owner), focus: focus, open: open) {
                        VStack(spacing: 6) {
                            MacPersonPortrait(person: person, size: width).padding(.bottom, 4)
                            MacPersonCaption {
                                Text(verbatim: person.name).font(.body.weight(.medium)).lineLimit(2).help(person.name)
                                if let caption = credit.caption(locale: locale) {
                                    Text(verbatim: caption).font(.body).foregroundStyle(.secondary).lineLimit(2).help(caption)
                                }
                            }
                            .macCardDetail { MacPersonCaptionPlaceholder() }
                        }
                        .frame(width: width)
                        .padding(.vertical, 5)
                        .multilineTextAlignment(.center)
                        .contentShape(.rect)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

private struct MacDetailChildren: View {
    let library: MacLibrary
    let subject: MediaItem
    let items: [MediaItem]
    let episodes: MacSeriesEpisodes

    var body: some View {
        if subject.kind == .series || subject.kind == .season {
            if subject.locallyValidatedPlayableSource, !subject.opensExternalSource {
                MacSeriesBrowser(library: library, subject: subject, route: { MacTitleRoute(item: $0) }, model: episodes)
                    .id(subject.stablePresentationID)
            }
        } else if !items.isEmpty {
            let episodes = items.allSatisfy { $0.kind == .episode }
            VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                if episodes {
                    Text("Episodes").macRailHeading().padding(.horizontal, MacDetail.pageInset)
                } else if items.allSatisfy({ $0.kind == .season }) {
                    Text("Seasons").macRailHeading().padding(.horizontal, MacDetail.pageInset)
                }
                MacGrid(items: items, landscape: episodes || LibrarySection.Style.poster.forMediaGroup(items) == .landscape)
            }
        }
    }
}

private struct MacDetailExtras: View {
    let extras: [MediaExtra]
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
            Text("Extras").macRailHeading()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 340), spacing: 12)], alignment: .leading, spacing: 10) {
                ForEach(extras) { extra in
                    let title = session.spoilers.title(for: extra.item)
                    Button {
                        session.play(extra.playbackItem)
                    } label: {
                        Label {
                            Text(verbatim: title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        } icon: {
                            Image(systemName: "play.fill")
                        }
                    }
                    .macPageControl()
                    .help(title)
                    .accessibilityLabel("Play \(title)")
                }
            }
        }.padding(.horizontal, MacDetail.pageInset)
    }
}

struct MacDetailToolbarSpacer: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(placement: .primaryAction) { Spacer() }
        }
    }
}

struct MacDetail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let revealAnimation = Animation.easeInOut(duration: 0.3)
    @Environment(\.macDetailCreditsDeadline) private var creditsDeadline
    private var reveal: Animation? { reduceMotion ? nil : Self.revealAnimation }
    static let pageInset = MacRailLayout.inset
    let library: MacLibrary
    private var provider: any MediaProvider { library.provider }
    let item: MediaItem
    var serverPicker: MacDetailServerPicker?
    @State private var resolved: MediaItem?
    @State private var children: [MediaItem] = []
    @State private var episodes = MacSeriesEpisodes()
    @State private var requests = MacRequestState()
    @State private var failure: LocalizedStringResource?
    @State private var updating = false
    @State private var versionID: String?
    @State private var download: MacDownloadRequest?
    @State private var inventory: MediaItem?
    @State private var loadingVersions = false
    @State private var versionError = false
    @State private var quality: StreamingQuality?
    @State private var extras: [MediaExtra] = []
    @State private var heroRevealed = false
    @State private var credits: [MediaPersonCredit]?
    @State private var people: [MediaPerson] = []
    @State private var heroText: MediaItem?
    @State private var textSettled = false
    @State private var resolvedTarget: MediaItem?
    @State private var targetSettled = false
    @State private var schedule: SeriesScheduleRecord?
    @Environment(\.locale) private var locale
    @Environment(MacSession.self) private var session

    private struct TargetRequest: Equatable {
        let id: String?
        let revision: UUID?
        let playing: Bool
    }

    private var versions: [MediaVersion] {
        PlayerVersionSelection.versions(for: heroItem)
    }

    @ViewBuilder private func detailRows(for resolved: MediaItem, extras: [MediaExtra], version: MediaVersion?) -> some View {
        MacDetailChildren(library: library, subject: resolved, items: children, episodes: episodes)
        if !session.spoilers.shouldHideText(for: resolved) {
            if !(credits ?? resolved.detailCredits).isEmpty {
                MacDetailCredits(owner: library, credits: credits ?? [], loading: credits == nil)
            }
            if !extras.isEmpty { MacDetailExtras(extras: extras) }
            if library.hero.allowsDiscovery, session.viewer?.related.enabled == true, resolved.kind == .movie || resolved.kind == .series {
                MacRelatedTitles(owner: library, item: resolved)
                    .id(resolved.stablePresentationID)
            }
            if [.movie, .series, .episode, .video].contains(resolved.kind) {
                MacDetailInformation(item: resolved, version: version ?? heroItem.selectedVersion,
                                     spoilers: session.spoilers, tagLibrary: session.library, seed: item)
            }
        }
    }

    private var heroItem: MediaItem {
        PlayerVersionSelection.item(opened: resolved ?? item, resolved: inventory, authoritativeVersions: true)
    }

    private var shownHero: MediaItem {
        var item = heroItem.keepingHeroText(of: heroText)
        if credits != nil { item.people = people }
        return item
    }

    var body: some View {
        GeometryReader { proxy in
            page(width: proxy.size.width)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private func page(width: CGFloat) -> some View {
        let selectedVersion = versions.first { $0.id == versionID }
        let downloadVersion = selectedVersion ?? (inventory != nil && versions.count == 1 ? versions.first : resolved?.selectedVersion)
        let selectedQuality = Binding(get: { quality ?? library.streamingOptions(for: heroItem).quality },
                                      set: { quality = $0 })
        let policy = library.viewer.heroBackground.settings.trailerSources
        let visibleExtras = extras.filter { $0.kind != .trailer || policy.allows($0.playbackItem) }
        let subject = resolved.map { media in
            // Sparse detail replies can inherit visibility only from the same library copy.
            let sameCopy = media.id == item.id && media.sourceAccountID == library.account.id && item.sourceAccountID == library.account.id
            return media.taggingLibrary(media.libraryID ?? (sameCopy ? item.libraryID : nil))
        }
        let opened = subject ?? item
        let requested = opened.kind == .series && opened.sourceAccountID == library.account.id ? opened : nil
        let actions = subject.map { media in
            MacDetailActions(
                library: library, item: media,
                downloadVersion: downloadVersion,
                trailer: session.spoilers.shouldHideText(for: media) ? nil : visibleExtras.first { $0.kind == .trailer }?.playbackItem,
                versions: versions, checkedVersions: inventory != nil, versionID: $versionID, quality: selectedQuality,
                loadingVersions: $loadingVersions, update: update, episodes: episodes, requests: requests, serverPicker: serverPicker
            )
        }
        let known = subject.flatMap { MacHeroPlayback.knownTarget(for: $0, session: session) }
        let next = known == nil || known?.id == resolvedTarget?.id ? resolvedTarget : known
        let awaitingDetail = resolved == nil && failure == nil
        let awaitingTarget = subject?.kind.needsPlaybackTargetResolution == true && next == nil && !targetSettled
        return ScrollView {
            VStack(alignment: .leading, spacing: MacPageLayout.sectionSpacing) {
                MacHero(item: shownHero, detail: true, detailWidth: width, version: selectedVersion, quality: quality, detailActions: actions,
                        awaitingDetail: awaitingDetail, awaitingContent: awaitingDetail || awaitingTarget,
                        awaitingText: !textSettled && failure == nil, awaitingCredits: credits == nil && failure == nil, playTarget: next,
                        scheduleLine: schedule.flatMap { SeriesUpcoming.heroLine(for: $0) },
                        onReveal: { heroRevealed = true }, ambientEnabled: resolved != nil)
                    .contextMenu {
                        if let subject {
                            let current = { @MainActor [session, library] in session.library?.source(subject.sourceAccountID) === library }
                            MacDownloadMenuAction(item: subject, version: downloadVersion, request: $download, isCurrent: current)
                            MacProviderActions(item: subject, isCurrent: current)
                        }
                    }
                    .macDownloadPresentation($download)
                    .disabled(updating || (resolved == nil && item.explicitSourceSelection))
                    .task(id: loadingVersions) {
                        guard loadingVersions, let resolved else { return }
                        versionError = false
                        defer { loadingVersions = false }
                        do {
                            let full = try await library.playbackInventory(for: resolved)
                            let available = full.versions.filter {
                                !$0.isExternalSource && ($0.sourceAccountID == nil || $0.sourceAccountID == library.account.id)
                            }
                            guard full.versions.isEmpty || !available.isEmpty else { throw AppError.invalidResponse }
                            inventory = full
                            versionID = nil
                        } catch {
                            if !Task.isCancelled { versionError = true }
                        }
                    }
                if versionError { Text("Couldn't load versions").padding(.horizontal, Self.pageInset) }
                VStack(alignment: .leading, spacing: MacPageLayout.sectionSpacing) {
                    if let resolved = subject {
                        Group {
                            detailRows(for: resolved, extras: visibleExtras,
                                       version: selectedVersion ?? next.flatMap { PlayerVersionSelection.versions(for: $0).first })
                        }
                        .transition(.opacity.combined(with: .offset(y: MacHeroEntrance.rise)))
                    }
                    if let failure {
                        HStack {
                            Text(failure)
                            if resolved == nil { serverPicker }
                        }.padding(.horizontal, Self.pageInset)
                    } else if resolved == nil {
                        ProgressView().frame(maxWidth: .infinity).transition(.identity)
                    }
                }
                .animation(subject == nil ? nil : reveal, value: subject != nil)
                .animation(children.isEmpty ? nil : reveal, value: children.isEmpty)
                .animation(visibleExtras.isEmpty ? nil : reveal, value: visibleExtras.isEmpty)
                .animation(credits == nil ? nil : reveal, value: credits == nil)
                .modifier(MacHeroEntrance())
                .environment(\.macHeroRevealed, heroRevealed)
            }.padding(.bottom, 28)
        }
        .task(id: TargetRequest(id: subject?.id, revision: session.library?.revision, playing: session.player != nil)) {
            guard let subject, subject.kind.needsPlaybackTargetResolution, session.player == nil else { return }
            var target: MediaItem?
            do { target = try await MacHeroPlayback.target(for: subject, session: session, detail: true) }
            catch where error is CancellationError || Task.isCancelled { return }
            catch { PlozzLog.networking.error("Unable to find the next episode for a title page.") }
            guard !Task.isCancelled else { return }
            let previous = resolvedTarget
            if target?.id == previous?.id, target?.versions.isEmpty == true, let previous {
                target?.versions = previous.versions
                target?.mediaInfo = previous.mediaInfo
            }
            resolvedTarget = target
            targetSettled = true
            guard let target, MacHeroCopy.formats(for: target, version: nil).isEmpty,
                  let full = try? await library.detail(for: target), !Task.isCancelled else { return }
            resolvedTarget?.versions = full.versions
            resolvedTarget?.mediaInfo = full.mediaInfo
        }
        .task(id: subject.map { MetadataQuery($0).seriesScoped.enrichmentCacheKey }) {
            guard let subject else { return }
            let record = await session.metadata.schedule(for: subject, in: session)
            if !Task.isCancelled { schedule = record }
        }
        .onChange(of: heroRevealed && resolved != nil) { _, shown in
            if shown { heroText = resolved?.keepingHeroText(of: heroText) }
        }
        .task(id: resolved?.id) {
            guard let resolved, credits == nil, (try? await Task.sleep(for: creditsDeadline)) != nil, credits == nil else { return }
            showWithoutReordering(resolved)
        }
        .detailInventoryPreparation(prepareFile: session.preparePlaybackFile) {
            guard let subject, !session.switchingProfile, !session.offlineMode, !session.busy,
                  session.player == nil, !loadingVersions, inventory == nil,
                  session.library?.source(subject.sourceAccountID) === library,
                  let play = MacHeroPlayback.knownTarget(for: subject, session: session)
            else { return nil }
            return DetailInventoryTarget(play, provider: provider, profileID: session.profileID)
        }
        .mdbListDetailRatings(for: subject, spoilers: session.spoilers, settings: library.viewer.detailPage.settings) {
            guard let subject, let root = session.library, !session.switchingProfile, !session.offlineMode,
                  session.authorizesLinks(to: root), root.source(subject.sourceAccountID) === library,
                  library.authorized else { return false }
            if subject.sourceAccountID == nil, !subject.locallyValidatedPlayableSource {
                return library.permitsCatalogDetail(subject)
            }
            return root.discoveryScope.allows(accountID: library.account.id, libraryID: subject.libraryID)
        }
        .modifier(MacRequestStatusCheck(state: requests, discovery: library.viewer.discovery, item: requested))
        .task(id: session.library?.revision) {
            failure = nil
            do {
                let full = try await library.detail(for: item)
                try Task.checkCancellation()
                resolved = full
                async let membership: Void = refreshMembership(full)
                if DetailMetadataResolver.missingFields(in: full).isDisjoint(with: DetailMetadataResolver.creditFields) { showWithoutReordering(full) }
                if !DetailMetadataResolver.awaitsText(for: full) { settleText(full) }
                async let enrichment = enriched(full)
                guard full.locallyValidatedPlayableSource else {
                    showWithoutReordering(full)
                    settleText(full)
                    await membership
                    return
                }
                if [.folder, .collection, .playlist].contains(full.kind) {
                    let results = try await provider.children(of: full.id)
                    try Task.checkCancellation()
                    children = results.map { $0.taggingSource(library.account.id) }
                }
                if [.movie, .series, .episode].contains(full.kind) {
                    let videos = try await provider.extras(for: full.id)
                    try Task.checkCancellation()
                    extras = MediaExtra.ordered(videos.map { $0.taggingSource(library.account.id) })
                }
                await membership
                guard var display = await enrichment, resolved?.id == full.id else { return }
                display.isFavorite = resolved?.isFavorite ?? full.isFavorite
                resolved = display
            } catch {
                if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load details." }
            }
        }

    }

    private func enriched(_ full: MediaItem) async -> MediaItem? {
        let result = await session.metadata.enrich(full, owner: library, session: session, language: locale.identifier) { described in
            if resolved?.id == full.id { settleText(described) }
        } onCredits: { credited in
            if resolved?.id == full.id { showWithoutReordering(credited) }
        }
        guard !Task.isCancelled, session.library?.source(library.account.id) === library, library.authorized,
              session.viewer === library.viewer, !session.switchingProfile,
              session.library?.discoveryScope.allows(accountID: library.account.id, libraryID: full.libraryID ?? item.libraryID) == true,
              resolved?.id == full.id else { return nil }
        showWithoutReordering(result)
        settleText(result)
        return result
    }

    private func settleText(_ item: MediaItem) {
        heroText = item.keepingHeroText(of: heroText)
        textSettled = true
    }

    private func showWithoutReordering(_ item: MediaItem) {
        let shown = credits ?? [], next = item.detailCredits
        guard next.count >= shown.count, zip(shown, next).allSatisfy({ $0.id == $1.id }) else { return }
        credits = next
        people = item.people
    }

    private func refreshMembership(_ item: MediaItem) async {
        do {
            let updated = try await library.resolvingFavorite(item)
            try Task.checkCancellation()
            resolved = updated
        } catch {
            if !Task.isCancelled { failure = "Couldn’t load the Watchlist." }
        }
    }

    private func update(_ item: MediaItem, favorite: Bool) {
        updating = true
        Task {
            defer { updating = false }
            do {
                try await library.toggle(item, favorite: favorite)
                if session.library !== library, session.library?.source(library.account.id) === library {
                    session.library?.revision = UUID()
                }
                failure = nil
            } catch { failure = (error as? AppError)?.userMessage ?? "Couldn’t update this title." }
        }
    }
}
#endif
