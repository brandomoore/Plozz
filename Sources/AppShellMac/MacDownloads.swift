#if os(macOS)
import CoreModels
import DownloadRuntime
import MediaDownloads
import SharedRendering
import SwiftUI

struct MacDownloadLabel {
    let title: String // l10n:content — saved movie or episode name
    let detail: String?
    let hidesArtwork: Bool
    let blurred: Bool
    private let seriesContext: String?

    init(_ record: DownloadedMediaRecord, spoilers: SpoilerSettings, season: String? = nil) {
        let snapshot = record.snapshot
        let item = MediaItem(id: record.identityKey, title: snapshot.title, kind: snapshot.kind,
                             seasonNumber: snapshot.seasonNumber, episodeNumber: snapshot.episodeNumber,
                             isPlayed: snapshot.isPlayed ?? false)
        let hidden = spoilers.shouldHideText(for: item)
        hidesArtwork = spoilers.shouldHideThumbnail(for: item) && spoilers.mode == .placeholder
        blurred = spoilers.shouldHideThumbnail(for: item) && spoilers.mode == .blur
        let series = item.kind == .episode ? snapshot.seriesTitle : nil
        seriesContext = season.map { [series, $0].compactMap { $0 }.joined(separator: " · ") }
        if season != nil, item.kind == .episode {
            if hidden {
                title = spoilers.title(for: item)
                detail = nil
            } else {
                title = item.episodeNumber.map { "E\($0) · \(item.title)" } ?? item.title
                detail = record.versionLabel
            }
            return
        }
        title = series ?? spoilers.title(for: item)
        if hidden {
            detail = series == nil ? nil : item.seasonEpisodeLabel ?? spoilers.title(for: item)
            return
        }
        let episode = series != nil ? item.title : nil
        let parts = [item.seasonEpisodeLabel, episode, record.versionLabel].compactMap { $0 }
        detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var summary: String { [seriesContext, title, detail].compactMap { $0 }.joined(separator: " · ") }

    @MainActor
    fileprivate func artwork(for record: DownloadedMediaRecord, in downloads: MacDownloads) -> URL? {
        if !hidesArtwork, let landscape = downloads.artwork(for: record) { return landscape }
        return downloads.artwork(for: record, role: .poster)
    }
}

private struct MacDownloadPage: Hashable {
    let catalog: String
    let generation: UUID
    let destination: DownloadNotificationDestination
    let notification: MacDownloadRoute?

    @MainActor
    init(_ downloads: MacDownloads, destination: DownloadNotificationDestination, notification: MacDownloadRoute? = nil) {
        catalog = downloads.catalog
        generation = downloads.generation
        self.destination = destination
        self.notification = notification
    }
}

struct MacDownloadOrigin {
    let downloads: MacDownloads
    let record: DownloadedMediaRecord

    func matches(_ item: MediaItem, version: MediaVersion?) -> Bool {
        guard record.snapshot.sourceItemID == item.id, record.snapshot.sourceAccountID == item.sourceAccountID,
              record.snapshot.kind == item.kind else { return false }
        guard let version else { return true }
        return (version.sourceItemID ?? item.id) == item.id &&
            (version.sourceAccountID ?? item.sourceAccountID) == item.sourceAccountID &&
            (version.id == record.versionID || (version.playbackMediaSourceID != nil &&
                version.playbackMediaSourceID == record.managedHTTPSource?.mediaSourceID))
    }
}

extension EnvironmentValues {
    @Entry var macDownloadOrigin: MacDownloadOrigin?
}

private extension MacDownloads {
    func detailItem(for record: DownloadedMediaRecord, session: MacSession) -> MediaItem? {
        guard let owner, owner.authorizes(record), session.library?.source(account.id) === owner,
              session.viewer === owner.viewer, session.profileID == owner.profileID, !session.switchingProfile,
              !session.needsUnlock, let id = record.snapshot.sourceItemID,
              records.contains(where: { $0.downloadDestination == record.downloadDestination }) else { return nil }
        let snapshot = record.snapshot
        let landscape = artwork(for: record)
        let poster = artwork(for: record, role: .poster)
        var item = MediaItem(
            id: id, title: snapshot.title, kind: snapshot.kind, overview: snapshot.overview,
            parentTitle: snapshot.seriesTitle, seasonNumber: snapshot.seasonNumber, episodeNumber: snapshot.episodeNumber,
            productionYear: snapshot.year, officialRating: snapshot.officialRating, genres: snapshot.genres ?? [],
            seriesID: snapshot.seriesID, seasonID: snapshot.seasonID, runtime: snapshot.runtime,
            resumePosition: snapshot.resumePosition, isPlayed: snapshot.isPlayed ?? false,
            posterURL: snapshot.kind == .episode ? landscape : poster, seriesPosterURL: snapshot.kind == .episode ? poster : nil,
            backdropURL: landscape, logoURL: artwork(for: record, role: .logo), providerIDs: snapshot.providerIDs,
            allowsTitleBasedMetadataMatching: !session.offlineMode, sourceAccountID: account.id, libraryID: snapshot.libraryID
        )
        if let version = record.versionID {
            item.versions = [.init(id: version, name: record.versionLabel, sourceItemID: id, sourceAccountID: account.id,
                                   providerMediaSourceID: record.managedHTTPSource?.mediaSourceID ?? version)]
            item.selectedVersionID = version
        }
        return owner.playback.trackerWatchHistory.project(item)
    }
}

struct MacDownloadsView: View {
    let downloads: MacDownloads
    var notificationID: UUID?
    @State private var selection: MacDownloadPage?
    @State private var showingPage = false
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.macBrowserPath) private var path

    private var sources: [MacDownloads] {
        guard let sources = session.library?.downloadSources, sources.contains(where: { $0 === downloads }) else {
            return [downloads]
        }
        return sources
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                let empty = sources.allSatisfy { !$0.available || $0.records.isEmpty }
                let actions = MacDownloadsActions(sources: sources, showingPage: $showingPage)
                if empty || sources.count > 1 {
                    MacPageHeader(Text("Downloads")) { actions }
                }
                if empty {
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                           description: Text("Downloaded movies and episodes appear here."))
                        .frame(maxWidth: .infinity)
                        .padding(.top, MacPageLayout.spacing)
                } else {
                    ForEach(sources, id: \.account.id) { source in
                        if source.available, !source.records.isEmpty {
                            MacDownloadSection(downloads: source, multiple: sources.count > 1,
                                               actions: sources.count == 1 ? actions : nil) { destination in
                                open(MacDownloadPage(source, destination: destination))
                            }
                        }
                    }
                }
            }
            .padding(.vertical, MacPageLayout.verticalInset)
        }
        .tint(palette.accent)
        .modifier(MacDetailEntrance(initiallyVisible: true, covered: showingPage))
        .task(id: sources.map(ObjectIdentifier.init)) {
            await withTaskGroup(of: Void.self) { group in
                for source in sources { group.addTask { await source.refreshArtwork() } }
            }
        }
        .task(id: notificationID) {
            guard !Task.isCancelled, let notificationID, session.library?.downloadSources.first === downloads,
                  let route = session.claimDownloadRoute(notificationID), let source = route.source(in: session) else { return }
            selection = MacDownloadPage(source, destination: route.destination, notification: route)
        }
        .navigationDestination(for: MacDownloadPage.self, destination: page)
        .navigationDestination(item: $selection, destination: page)
    }

    private func open(_ page: MacDownloadPage) {
        if let path { path.wrappedValue.append(page) }
        else { selection = page }
    }

    @ViewBuilder private func page(_ page: MacDownloadPage) -> some View {
        if let source = sources.first(where: { $0.catalog == page.catalog && $0.generation == page.generation }),
           let owner = source.owner, session.library?.source(owner.account.id) === owner,
           session.viewer === owner.viewer, session.profileID == owner.profileID, !session.switchingProfile, !session.needsUnlock,
           page.notification == nil || page.notification?.source(in: session) === source {
            MacDownloadDestination(downloads: source, multiple: sources.count > 1, destination: page.destination)
                .environment(\.macBrowserPath, path)
                .onAppear { showingPage = true }
                .onDisappear { showingPage = false }
        } else {
            ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
        }
    }
}

private struct MacDownloadDestination: View {
    let downloads: MacDownloads
    let multiple: Bool
    let destination: DownloadNotificationDestination
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @Environment(MacSession.self) private var session
    @Environment(\.macBrowserPath) private var path
    @State private var item: DownloadNotificationDestination?

    var body: some View {
        Group {
            if case .item = destination {
                detail(destination)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        MacDownloadSection(downloads: downloads, multiple: multiple, destination: destination) { item = $0 }
                            .padding(.vertical, MacPageLayout.verticalInset)
                    }
                    .task(id: destination) {
                        guard case let .show(_, seasonID?) = destination else { return }
                        await Task.yield()
                        if !Task.isCancelled { proxy.scrollTo(seasonID, anchor: .top) }
                    }
                }
                .modifier(MacDetailEntrance(covered: item != nil))
            }
        }
        .background { MacPageBackground() }
        .tint(palette.accent)
        .navigationDestination(item: $item, destination: detail)
        .onChange(of: exists) { _, exists in
            if !exists { dismiss() }
        }
    }

    @ViewBuilder private func detail(_ destination: DownloadNotificationDestination) -> some View {
        if let root = session.library, let owner = downloads.owner,
           let record = downloads.records.first(where: { $0.downloadDestination == destination }),
           let item = downloads.detailItem(for: record, session: session) {
            if !session.offlineMode {
                MacSourceDetail(root: root, owner: owner, item: item)
                    .environment(\.macBrowserPath, path)
                    .environment(\.macDownloadOrigin, record.status == .completed ? MacDownloadOrigin(downloads: downloads, record: record) : nil)
                    .modifier(MacDetailEntrance())
                    .background { MacPageBackground() }
            } else if record.status == .completed {
                MacOfflineDetail(item: item, playDownload: { restart in
                    Task { await downloads.play(record, session: session, restart: restart) }
                })
                .modifier(MacDetailEntrance())
                .background { MacPageBackground() }
            } else {
                ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
            }
        } else {
            ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
        }
    }

    private var exists: Bool {
        switch destination {
        case let .show(id, _): DownloadLibrary.make(from: downloads.records).shows.contains { $0.id == id }
        case let .item(key, createdAt): downloads.records.contains { $0.identityKey == key && $0.createdAt == createdAt }
        case .library, .unavailable: false
        }
    }
}

private struct MacDownloadsActions: View {
    let sources: [MacDownloads]
    @Binding var showingPage: Bool
    @Environment(MacSession.self) private var session

    var body: some View {
        HStack(spacing: MacPageLayout.actionSpacing) {
            let bytes = sources.lazy.filter(\.available).flatMap(\.records).filter { $0.status == .completed }
                .reduce(Int64.zero) { $0 + $1.bytesDownloaded }
            if bytes > 0 {
                Label {
                    Text(bytes, format: .byteCount(style: .file))
                } icon: {
                    Image(systemName: "internaldrive")
                }
                .foregroundStyle(.secondary)
                .help("Storage used by completed downloads")
                .accessibilityLabel("Downloaded: \(bytes, format: .byteCount(style: .file))")
            }
            if let viewer = session.viewer, !session.switchingProfile {
                NavigationLink {
                    if viewer === session.viewer, !session.switchingProfile {
                        MacDownloadPreferences(settings: viewer.downloadSettings, session: session)
                            .formStyle(.grouped)
                            .toggleStyle(MacSettingsSwitchStyle())
                            .scrollContentBackground(.hidden)
                            .frame(maxWidth: DownloadLayout.maximumWidth)
                            .frame(maxWidth: .infinity)
                            .modifier(MacDetailEntrance())
                            .background { MacPageBackground(settings: true) }
                            .navigationTitle("Download Settings")
                            .onAppear { showingPage = true }
                            .onDisappear { showingPage = false }
                    }
                } label: {
                    Label("Download Settings", systemImage: "gearshape")
                }
                .labelStyle(.iconOnly)
                .modifier(MacHeroButton(.icon))
                .help("Download Settings")
                .accessibilityIdentifier("download-settings")
            }
        }
    }
}

struct MacDownloadRemovalConfirmation: ViewModifier {
    let downloads: MacDownloads
    @Binding var removal: [DownloadedMediaRecord]
    var onConfirm: () -> Void = {}
    @Environment(MacSession.self) private var session

    func body(content: Content) -> some View {
        let title: LocalizedStringKey = removal.count == 1 ? "Remove this download from this device?" : "Remove downloads?"
        content
            .confirmationDialog(title, isPresented: Binding(get: { !removal.isEmpty }, set: { if !$0 { removal = [] } }),
                                titleVisibility: .visible, presenting: removal) { items in
                Button(role: .destructive) {
                    guard let owner = downloads.owner, session.library?.source(owner.account.id) === owner,
                          session.viewer === owner.viewer, !session.switchingProfile else { return }
                    onConfirm()
                    Task { for item in items { await downloads.remove(item) } }
                } label: {
                    if items.count == 1 { Text("Remove") }
                    else { Text(DownloadRemovalCopy.confirmSelection(items.count)) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { items in
                if items.count == 1, let record = items.first {
                    Text(verbatim: MacDownloadLabel(record, spoilers: session.spoilers).summary)
                } else { Text(DownloadRemovalCopy.selectionMessage) }
            }
            .onChange(of: downloads.generation) { removal = [] }
    }
}

private extension DownloadedMediaRecord {
    var downloadDestination: DownloadNotificationDestination { .item(identityKey: identityKey, createdAt: createdAt) }
}

private struct MacDownloadSection: View {
    let downloads: MacDownloads
    let multiple: Bool
    var actions: MacDownloadsActions?
    var destination: DownloadNotificationDestination = .library
    let open: (DownloadNotificationDestination) -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.macBrowserPath) private var path
    @State private var removal: [DownloadedMediaRecord] = []
    @State private var selected: Set<DownloadNotificationDestination> = []
    @State private var editing = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: DownloadLayout.rowSpacing) {
            switch destination {
            case .library: libraryContents
            case let .show(id, _):
                if let show = DownloadLibrary.make(from: downloads.records).shows.first(where: { $0.id == id }) {
                    showContents(show)
                } else {
                    ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
                }
            case .item, .unavailable:
                ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
            }
        }
        .padding(.top, multiple && destination == .library ? MacPageLayout.spacing : 0)
        .modifier(MacDownloadRemovalConfirmation(downloads: downloads, removal: $removal) { selected.removeAll() })
        .onChange(of: downloads.generation) { editing = false; selected.removeAll() }
    }

    private var sourceHeading: Text? {
        if multiple, let owner = session.library?.source(downloads.account.id) {
            return Text(verbatim: owner.sourceLabel)
        }
        return nil
    }

    @ViewBuilder private var libraryContents: some View {
        let records = downloads.records
        let activity = DownloadTransferSummary(records: records, metrics: downloads.speedSampler.metrics)
        let management = HStack(spacing: MacPageLayout.actionSpacing) {
            editButton
            if !editing {
                Menu {
                    if activity.isRunning {
                        Button("Cancel Active", role: .destructive) { removal = records.filter(\.status.isActive) }
                    } else if !session.offlineMode, activity.transfers.isEmpty, records.contains(where: { $0.status == .failed }) {
                        Button("Resume All") { toggleTransfers(records, running: false) }
                    }
                    Button("Remove All", systemImage: "trash", role: .destructive) { removal = records }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 14, height: 14)
                }
                .menuIndicator(.hidden).modifier(MacHeroButton(.menu)).fixedSize()
                .accessibilityLabel("More actions").help("More actions")
            }
        }
        if multiple {
            HStack {
                sourceHeading?.macRailHeading()
                Spacer()
                management
            }.padding(.horizontal, MacPageLayout.inset)
        } else {
            MacPageHeader(Text("Downloads")) {
                actions
                management
            }
        }
        if editing {
            selectionActions(records).padding(.horizontal, MacPageLayout.inset)
        } else if !session.offlineMode, !activity.transfers.isEmpty {
            MacDownloadSummary(activity: activity, limit: downloads.settings.policy.maximumBytesPerSecond) {
                toggleTransfers(records, running: activity.isRunning)
            }
            .padding(.horizontal, MacPageLayout.inset)
            .padding(.top, MacPageLayout.spacing - DownloadLayout.rowSpacing)
            .padding(.bottom, 4)
        }
        ForEach(DownloadLibrary.make(from: records).entries) { entry in
            switch entry {
            case .movie(let movie):
                row(movie.record).downloadRow(style: session.viewer?.cards.style ?? .default)
            case .show(let show):
                showRow(show).downloadRow(style: session.viewer?.cards.style ?? .default)
            }
        }
    }

    private var editButton: some View {
        Button(editing ? "Done" : "Edit") { editing.toggle(); selected.removeAll(); removal = [] }
            .modifier(MacHeroButton(.secondary))
            .fixedSize()
    }

    private func selectionActions(_ records: [DownloadedMediaRecord]) -> some View {
        let ids = Set(records.map(\.downloadDestination))
        let selection = selected.intersection(ids)
        return HStack {
            Text("Selected: \(selection.count)").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Select All") { selected = ids }.downloadCapsule()
            Button("Remove Selected", role: .destructive) {
                removal = records.filter { selection.contains($0.downloadDestination) }
            }.downloadCapsule().disabled(selection.isEmpty)
        }
        .onChange(of: ids) { selected.formIntersection(ids) }
    }

    @ViewBuilder private func showRow(_ show: DownloadedShow) -> some View {
        let summary = MacDownloadShowSummary(show: show, downloads: downloads)
        if editing {
            let ids = Set(show.records.map(\.downloadDestination))
            Toggle(isOn: Binding(get: { ids.isSubset(of: selected) }, set: { value in
                if value { selected.formUnion(ids) } else { selected.subtract(ids) }
            })) { summary }
            .toggleStyle(.checkbox)
        } else {
            MacDownloadCompactRow(title: show.title, actions: { groupActions(show.records, isShow: true) }) {
                Button { open(.show(id: show.id, seasonID: nil)) } label: {
                    summary.contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Show downloaded episodes")
                .accessibilityHint("Show downloaded episodes")
            }
        }
    }

    @ViewBuilder private func showContents(_ show: DownloadedShow) -> some View {
        MacPageHeader(Text(verbatim: show.title), subtitle: sourceHeading) {
            editButton
        }
        if editing { selectionActions(show.records).padding(.horizontal, MacPageLayout.inset) }
        ForEach(show.seasons) { season in
            MacDownloadCompactRow(title: season.title, actions: { groupActions(season.records, isShow: false) }) {
                HStack {
                    MacDownloadSeasonHeading(season: season)
                    Spacer()
                    let running = season.records.contains(where: \.status.isActive)
                    if !session.offlineMode, running || season.records.contains(where: { $0.status == .paused || $0.status == .failed }) {
                        Button { toggleTransfers(season.records, running: running) } label: {
                            Image(systemName: running ? "pause.fill" : "play.fill")
                                .frame(width: 36, height: 36).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help(running ? Text("Pause") : Text("Resume"))
                        .accessibilityLabel(running ? Text("Pause \(season.title)") : Text("Resume \(season.title)"))
                    }
                }
            }
            .padding(.horizontal, MacPageLayout.inset)
            .padding(.top, DownloadLayout.rowSpacing)
            .id(season.id)
            ForEach(season.records) { record in
                row(record, season: season.title)
                    .downloadRow(style: session.viewer?.cards.style ?? .default)
            }
        }
    }

    @ViewBuilder private func groupActions(_ records: [DownloadedMediaRecord], isShow: Bool) -> some View {
        if !session.offlineMode {
            if path != nil, let record = records.first(where: { $0.snapshot.seriesID?.isEmpty == false }) {
                Button("Go to Show") { openSource(record) }
            }
            if records.contains(where: \.status.isActive) {
                Button(isShow ? "Pause Show" : "Pause", systemImage: "pause.fill") {
                    toggleTransfers(records, running: true)
                }
            } else if records.contains(where: { $0.status == .paused || $0.status == .failed }) {
                Button(isShow ? "Resume Show" : "Resume", systemImage: "play.fill") {
                    toggleTransfers(records, running: false)
                }
            }
        }
        Button(isShow ? "Remove Show" : "Remove Season", systemImage: "trash", role: .destructive) {
            removal = records
        }
    }

    private func toggleTransfers(_ records: [DownloadedMediaRecord], running: Bool) {
        Task {
            for record in records {
                if running, record.status.isActive { await downloads.pause(record) }
                if !running, record.status == .paused || record.status == .failed { await downloads.resume(record) }
            }
        }
    }

    private func row(_ record: DownloadedMediaRecord, season: String? = nil) -> some View {
        let key = record.downloadDestination
        let label = MacDownloadLabel(record, spoilers: session.spoilers, season: season)
        let selection = Binding(get: { selected.contains(key) }, set: { value in
            if value { selected.insert(key) } else { selected.remove(key) }
        })
        return MacDownloadRow(record: record, label: label, open: {
            open(key)
        }, play: {
            Task { await downloads.play(record, session: session) }
        }, pause: {
            Task { await downloads.pause(record) }
        }, restart: {
            Task { await downloads.resume(record) }
        }, remove: {
            removal = [record]
        }, refresh: {
            Task { await downloads.refreshSubtitles(record) }
        }, offline: session.offlineMode, selection: editing ? selection : nil,
           goToSource: path != nil && !session.offlineMode ? { openSource(record) } : nil,
           artwork: label.artwork(for: record, in: downloads))
    }

    private func openSource(_ record: DownloadedMediaRecord) {
        guard !session.offlineMode, let path, let item = downloads.detailItem(for: record, session: session) else { return }
        path.wrappedValue.append(MacTitleRoute(item: item, opensSeries: item.kind == .episode))
    }
}

private enum DownloadLayout {
    static let maximumWidth: CGFloat = 900
    static let artworkRadius: CGFloat = 8
    static let rowSpacing: CGFloat = 12
    static let statusSpacing: CGFloat = 6
}

private extension View {
    func downloadRow(style: CardStyle) -> some View {
        macCardPresentation(style)
            .padding(.horizontal, MacPageLayout.inset - (style == .framed ? CardGeometry.inset : 0))
    }

    func downloadCapsule() -> some View {
        buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .font(.headline)
            .fixedSize()
    }
}

private struct MacDownloadSummary: View {
    let activity: DownloadTransferSummary
    let limit: Int64?
    let toggle: () -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    @Environment(\.gradientBackgroundsEnabled) private var gradient
    @Environment(\.macReduceTransparency) private var opaque

    var body: some View {
        VStack(alignment: .leading, spacing: DownloadLayout.rowSpacing) {
            HStack {
                Text("Active downloads: \(activity.transfers.count.formatted(.number.locale(locale)))").font(.headline)
                Spacer()
                Button(action: toggle) {
                    if activity.isRunning { Label("Pause All", systemImage: "pause.fill") }
                    else { Label("Resume All", systemImage: "play.fill") }
                }
                .labelStyle(.titleAndIcon)
                .downloadCapsule()
            }
            Rectangle().fill(palette.separator).frame(height: 1)
            HStack(alignment: .firstTextBaseline) {
                Group {
                    if !activity.isRunning { Text("Paused") }
                    else if activity.bytesPerSecond > 0 {
                        Text("\(activity.bytesPerSecond, format: .byteCount(style: .file))/s")
                    } else { Text("In Progress") }
                }
                .font(.title3.weight(.semibold)).monospacedDigit()
                Spacer()
                Group {
                    if let limit { Text("\((limit / 125_000).formatted(.number.locale(locale))) Mbps limit") }
                    else { Text("No speed limit") }
                }
                .font(.subheadline).foregroundStyle(palette.secondaryText)
            }
            if let remaining = activity.remaining {
                let duration = Duration.seconds(remaining).formatted(
                    .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(locale)
                )
                Label("\(duration) remaining", systemImage: "clock")
                    .font(.subheadline).monospacedDigit().foregroundStyle(palette.secondaryText)
            }
        }
        .padding(16)
        .background {
            let style = gradient ? (opaque ? palette.opaqueGradientSurface : palette.gradientSurface) : palette.raised
            let shape = RoundedRectangle(cornerRadius: CardGeometry.groupRadius, style: .continuous)
            shape.fill(style.fill)
                .overlay {
                    if let border = style.border { shape.strokeBorder(border, lineWidth: style.borderWidth) }
                }
                .shadow(color: style.shadow?.color ?? .clear, radius: style.shadow?.radius ?? 0, y: style.shadow?.y ?? 0)
        }
    }
}

private struct MacDownloadCompactRow<Actions: View, Content: View>: View {
    let title: String // l10n:content — spoiler-safe title from the pinned snapshot
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .contextMenu { actions() }
            Menu { actions() } label: {
                Image(systemName: "ellipsis").font(.headline.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More actions for \(title)")
            .help("More actions for \(title)")
        }
    }
}

private struct MacDownloadArtwork: View {
    let file: URL?
    let blurred: Bool
    let isMovie: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        Color.clear
            .frame(width: 104, height: 60)
            .overlay {
                if let file, file.isFileURL {
                    MacPosterArtwork(candidates: [.remote(file)], maxPixels: 240, blurred: blurred,
                                     cornerRadius: DownloadLayout.artworkRadius, glyphSize: 20)
                } else {
                    Color.secondary.opacity(0.12).overlay {
                        Image(systemName: isMovie ? "film" : "tv").font(.title2).foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: DownloadLayout.artworkRadius))
            .accessibilityHidden(true)
    }
}

private struct MacDownloadShowSummary: View {
    let show: DownloadedShow
    let downloads: MacDownloads
    @Environment(MacSession.self) private var session

    private var artwork: (file: URL, blurred: Bool)? {
        let spoilers = session.spoilers
        for record in show.records where record.snapshot.artworkFileName != nil || record.snapshot.posterArtworkFileName != nil {
            let label = MacDownloadLabel(record, spoilers: spoilers)
            if let file = label.artwork(for: record, in: downloads) {
                return (file, label.blurred)
            }
        }
        return nil
    }

    var body: some View {
        let cover = artwork
        HStack(alignment: .top, spacing: DownloadLayout.rowSpacing) {
            MacDownloadArtwork(file: cover?.file, blurred: cover?.blurred ?? false, isMovie: false)
            VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
                Text(verbatim: show.title).font(.headline).lineLimit(2)
                MacDownloadStatus(state: show.status, bytes: show.totalBytes, fraction: show.fractionCompleted,
                                  episodes: show.episodeCount, seasons: show.seasons.count)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, CardGeometry.inset)
    }
}

private struct MacDownloadSeasonHeading: View {
    let season: DownloadedSeason
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: season.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            MacDownloadEpisodeCount(episodes: season.episodeCount, bytes: season.totalBytes)
                .font(.subheadline).foregroundStyle(palette.secondaryText)
        }
    }
}

private struct MacDownloadEpisodeCount: View {
    let episodes: Int
    let bytes: Int64
    var seasons = 1

    var body: some View {
        let size = bytes.formatted(.byteCount(style: .file))
        if seasons > 1 { Text("\(episodes) episodes • \(seasons) seasons • \(size)") }
        else if episodes == 1 { Text("1 episode • \(size)") }
        else { Text("\(episodes) episodes • \(size)") }
    }
}

struct MacDownloadRow: View {
    let record: DownloadedMediaRecord
    let label: MacDownloadLabel
    let open: () -> Void
    let play: () -> Void
    let pause: () -> Void
    let restart: () -> Void
    let remove: () -> Void
    var refresh: (() -> Void)?
    var offline = false
    var selection: Binding<Bool>?
    var goToSource: (() -> Void)?
    var artwork: URL?

    var body: some View {
        if let selection {
            Toggle(isOn: selection) { content }.toggleStyle(.checkbox)
                .accessibilityLabel(Text(verbatim: label.summary))
        } else {
            let name = Text("Details: \(label.summary)")
            MacDownloadCompactRow(title: label.summary, actions: { actions }) {
                Button(action: open) { content }
                    .buttonStyle(.plain)
                    .disabled(offline && record.status != .completed)
                    .accessibilityLabel(name)
                    .accessibilityValue(status.accessibleStatus)
                    .help(name)
            }
        }
    }

    private var status: MacDownloadStatus {
        MacDownloadStatus(state: record.status, bytes: record.bytesDownloaded,
                          fraction: record.status == .preparing ? record.preparationFraction : record.fractionCompleted,
                          pauseReason: record.pauseReason)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: DownloadLayout.rowSpacing) {
            MacDownloadArtwork(file: artwork, blurred: label.blurred, isMovie: record.snapshot.kind == .movie)
            VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
                Text(verbatim: label.title).font(.headline).lineLimit(2)
                if let detail = label.detail {
                    Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                if record.quality != .original { Text(record.quality.menuTitle).font(.caption) }
                status
                if record.status == .failed, let reason = record.failureReason {
                    Text(verbatim: reason).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, CardGeometry.inset)
        .contentShape(.rect)
    }

    @ViewBuilder private var actions: some View {
        Button(action: primary.perform) {
            Label { primary.title } icon: { Image(systemName: primary.symbol) }
        }
        .disabled(primaryDisabled)
        if !offline, let goToSource {
            if record.snapshot.kind == .episode, record.snapshot.seriesID?.isEmpty == false {
                Button("Go to Show", action: goToSource)
            } else if record.snapshot.kind == .movie, record.snapshot.sourceItemID?.isEmpty == false {
                Button("Go to Movie", action: goToSource)
            }
        }
        if !offline, let refresh, record.status == .completed, record.managedHTTPSource?.includesTextSubtitleTracks != false {
            if record.subtitleStatus == .unavailable {
                Button("Retry Subtitles", systemImage: "captions.bubble", action: refresh)
            } else {
                Button("Update Subtitles", systemImage: "captions.bubble", action: refresh)
            }
        }
        Divider()
        Button("Remove", systemImage: "trash", role: .destructive, action: remove)
    }

    private var primaryDisabled: Bool { offline && (record.status == .paused || record.status == .failed) }

    private var primary: (title: Text, symbol: String, perform: () -> Void) {
        switch record.status {
        case .completed: (Text("Play"), "play.fill", play)
        case .paused: (Text("Resume"), "arrow.down.circle", restart)
        case .failed: (Text("Retry"), "arrow.clockwise", restart)
        case .queued, .preparing, .downloading: (Text("Pause"), "pause.fill", pause)
        }
    }
}

private struct MacDownloadStatus: View {
    let state: DownloadStatus
    let bytes: Int64
    let fraction: Double?
    var pauseReason: DownloadPauseReason?
    var episodes: Int?
    var seasons = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if state == .completed {
                    Image(systemName: MediaDownloadBadge.completedSystemImage)
                        .accessibilityLabel("Downloaded")
                } else {
                    status
                    if episodes != nil { Text(verbatim: "•") }
                }
                if let episodes {
                    MacDownloadEpisodeCount(episodes: episodes, bytes: bytes, seasons: seasons)
                } else if state == .completed {
                    Text(bytes, format: .byteCount(style: .file))
                }
            }
            .font(.subheadline).monospacedDigit()
            .foregroundStyle(state == .failed ? palette.errorText : palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if state.isActive, let fraction {
                ProgressView(value: fraction)
                    .tint(ThemePalette.brandBlue)
                    .progressViewStyle(.linear).controlSize(.small)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: state)
    }

    var accessibleStatus: Text {
        if state == .downloading, let fraction {
            Text("Downloading: \(fraction, format: .percent.precision(.fractionLength(0)))")
        } else { status }
    }

    private var status: Text {
        switch state {
        case .completed: Text("Downloaded: \(bytes, format: .byteCount(style: .file))")
        case .paused where pauseReason == .networkPolicy: Text("Waiting for an allowed network")
        case .paused where episodes != nil || pauseReason == .manual || pauseReason == .inactiveProfile: Text("Paused")
        case .paused where pauseReason == .speedLimitPolicy: Text("Requires full speed")
        case .paused, .failed: Text("Download interrupted")
        case .queued: Text("Queued")
        case .preparing:
            if let fraction { Text("Preparing on server \(fraction, format: .percent.precision(.fractionLength(0)))") }
            else { Text("Preparing on server") }
        case .downloading:
            if let fraction { Text(fraction, format: .percent.precision(.fractionLength(0))) }
            else { Text("Downloading") }
        }
    }
}
#endif
