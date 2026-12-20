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

    init(_ record: DownloadedMediaRecord, spoilers: SpoilerSettings) {
        let snapshot = record.snapshot
        let item = MediaItem(id: record.identityKey, title: snapshot.title, kind: snapshot.kind,
                             seasonNumber: snapshot.seasonNumber, episodeNumber: snapshot.episodeNumber,
                             isPlayed: snapshot.isPlayed ?? false)
        let hidden = spoilers.shouldHideText(for: item)
        hidesArtwork = spoilers.shouldHideThumbnail(for: item) && spoilers.mode == .placeholder
        blurred = spoilers.shouldHideThumbnail(for: item) && spoilers.mode == .blur
        let series = item.kind == .episode ? snapshot.seriesTitle : nil
        title = series ?? spoilers.title(for: item)
        if hidden {
            detail = series == nil ? nil : item.seasonEpisodeLabel ?? spoilers.title(for: item)
            return
        }
        let episode = series != nil ? item.title : nil
        let parts = [item.seasonEpisodeLabel, episode, record.versionLabel].compactMap { $0 }
        detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct MacDownloadsView: View {
    let downloads: MacDownloads
    var notificationID: UUID?
    @State private var notificationRoute: MacDownloadRoute?
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette

    private var sources: [MacDownloads] {
        guard let sources = session.library?.downloadSources, sources.contains(where: { $0 === downloads }) else {
            return [downloads]
        }
        return sources
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloads").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    let bytes = sources.flatMap(\.records).lazy.filter { $0.status == .completed }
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
                }
                if sources.allSatisfy({ $0.records.isEmpty }) {
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                           description: Text("Downloaded movies and episodes appear here."))
                } else {
                    ForEach(sources, id: \.account.id) { source in
                        if source.available, !source.records.isEmpty {
                            MacDownloadSection(downloads: source, multiple: sources.count > 1)
                        }
                    }
                }
            }
            .frame(maxWidth: 1_040)
            .padding(DownloadLayout.pageInset)
            .frame(maxWidth: .infinity)
        }
        .tint(palette.accent)
        .task(id: sources.map(ObjectIdentifier.init)) {
            await withTaskGroup(of: Void.self) { group in
                for source in sources { group.addTask { await source.refreshArtwork() } }
            }
        }
        .task(id: notificationID) {
            guard !Task.isCancelled, let notificationID, session.library?.downloadSources.first === downloads else { return }
            notificationRoute = session.claimDownloadRoute(notificationID)
        }
        .navigationDestination(item: $notificationRoute) { route in
            if let source = route.source(in: session) {
                ScrollView {
                    MacDownloadSection(downloads: source, multiple: sources.count > 1, destination: route.destination)
                        .frame(maxWidth: 1_040)
                        .padding(DownloadLayout.pageInset)
                }
            } else {
                ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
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

private struct MacDownloadSection: View {
    let downloads: MacDownloads
    let multiple: Bool
    var destination: DownloadNotificationDestination = .library
    @Environment(MacSession.self) private var session
    @Environment(\.macBrowserPath) private var path
    @State private var removal: [DownloadedMediaRecord] = []
    @State private var selected: Set<String> = []
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if multiple, let owner = session.library?.source(downloads.account.id) {
                Text(verbatim: owner.sourceLabel).font(.headline)
            }
            switch destination {
            case .library: libraryContents
            case let .item(key, createdAt):
                if let record = downloads.records.first(where: {
                    $0.identityKey == key && $0.createdAt == createdAt && $0.status == .completed
                }) { row(record) }
            case let .show(id, seasonID):
                if let show = DownloadLibrary.make(from: downloads.records).shows.first(where: { $0.id == id }) {
                    Text(verbatim: show.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    ForEach(show.seasons.filter { seasonID == nil || $0.id == seasonID }) { season in
                        Text(verbatim: season.title).font(.headline).padding(.top, 12)
                        ForEach(season.records) { row($0) }
                    }
                }
            case .unavailable:
                ContentUnavailableView("Download unavailable", systemImage: "arrow.down.circle")
            }
        }
        .padding(.top, DownloadLayout.sectionInset)
        .modifier(MacDownloadRemovalConfirmation(downloads: downloads, removal: $removal) { selected.removeAll() })
    }

    private var libraryContents: some View {
        let records = downloads.records
        return Group {
            HStack {
                Button(editing ? "Done" : "Edit") { editing.toggle(); selected.removeAll() }
                if editing {
                    Button("Select All") { selected = Set(records.map(\.identityKey)) }
                    Button("Remove Selected", role: .destructive) {
                        removal = records.filter { selected.contains($0.identityKey) }
                    }.disabled(selected.isEmpty)
                } else {
                    if records.contains(where: \.status.isActive) {
                        Button("Pause All") { Task { for item in records where item.status.isActive { await downloads.pause(item) } } }
                        Button("Cancel Active", role: .destructive) { removal = records.filter(\.status.isActive) }
                    }
                    if !session.offlineMode, records.contains(where: { $0.status == .paused || $0.status == .failed }) {
                        Button("Resume All") {
                            Task {
                                for item in records where item.status == .paused || item.status == .failed {
                                    await downloads.resume(item)
                                }
                            }
                        }
                    }
                    Spacer()
                    Button("Remove All", role: .destructive) { removal = records }
                }
            }.padding(.vertical, 12)
            Divider()
            ForEach(DownloadLibrary.make(from: records).entries) { entry in
                switch entry {
                case .movie(let movie): row(movie.record)
                case .show(let show):
                    DisclosureGroup {
                        ForEach(show.seasons) { season in
                            DisclosureGroup {
                                ForEach(season.records) { row($0) }
                            } label: {
                                Text(verbatim: season.title)
                            }.padding(.vertical, 6)
                        }
                    } label: {
                        HStack {
                            Text(verbatim: show.title).font(.headline)
                            Text("\(show.episodeCount) episodes").foregroundStyle(.secondary)
                            if let fraction = show.fractionCompleted, show.status.isActive {
                                ProgressView(value: fraction).frame(width: 120)
                            }
                        }
                    }
                    .padding(.vertical, 12)
                    .contextMenu {
                        Button("Remove Show", role: .destructive) { removal = show.records }
                    }
                    Divider()
                }
            }
        }
    }

    private func row(_ record: DownloadedMediaRecord) -> some View {
        let label = MacDownloadLabel(record, spoilers: session.spoilers)
        return HStack {
            if editing {
                Toggle(isOn: Binding(get: { selected.contains(record.identityKey) }, set: { value in
                    if value { selected.insert(record.identityKey) } else { selected.remove(record.identityKey) }
                })) { Text(verbatim: label.summary) }.labelsHidden()
            }
            MacDownloadRow(record: record, label: label, play: {
                Task { await downloads.play(record, session: session) }
            }, pause: {
                Task { await downloads.pause(record) }
            }, restart: {
                Task { await downloads.resume(record) }
            }, remove: {
                removal = [record]
            }, refresh: {
                Task { await downloads.refreshSubtitles(record) }
            }, offline: session.offlineMode,
               metrics: downloads.speedSampler.metrics[record.identityKey],
               goToSource: path != nil && !session.offlineMode ? { openSource(record) } : nil,
               artwork: downloads.artwork(for: record, role: label.hidesArtwork ? .poster : .landscape))
        }
    }

    private func openSource(_ record: DownloadedMediaRecord) {
        guard let owner = downloads.owner, let path, session.library?.source(owner.account.id) === owner else { return }
        let snapshot = record.snapshot
        let id = snapshot.kind == .episode ? snapshot.seriesID : snapshot.sourceItemID
        guard let id, !id.isEmpty else { return }
        path.wrappedValue.append(MacTitleRoute(item: MediaItem(
            id: id, title: snapshot.seriesTitle ?? snapshot.title, kind: snapshot.kind == .episode ? .series : .movie,
            sourceAccountID: owner.account.id, libraryID: snapshot.libraryID)))
    }
}

private enum DownloadLayout {
    static let pageInset: CGFloat = 28
    static let sectionInset: CGFloat = 20
    static let rowInset: CGFloat = 16
    static let statusSpacing: CGFloat = 6
}

private extension MacDownloadLabel {
    var summary: String { [title, detail].compactMap { $0 }.joined(separator: " · ") }
}

struct MacDownloadRow: View {
    let record: DownloadedMediaRecord
    let label: MacDownloadLabel
    let play: () -> Void
    let pause: () -> Void
    let restart: () -> Void
    let remove: () -> Void
    var refresh: (() -> Void)?
    var offline = false
    var metrics: DownloadTransferSampler.Metrics?
    var goToSource: (() -> Void)?
    var artwork: URL?

    var body: some View {
        HStack(spacing: DownloadLayout.rowInset) {
            Color.clear
                .frame(width: 80, height: 56)
                .overlay {
                    MacPosterArtwork(candidates: artwork.flatMap { $0.isFileURL ? [.remote($0)] : nil } ?? [],
                                     maxPixels: 240, blurred: label.blurred,
                                     cornerRadius: CardGeometry.contentRadius, glyphSize: 20)
                }.clipShape(CardGeometry.content)
            VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: label.title).font(.headline).lineLimit(2)
                    if record.quality != .original { Text(record.quality.menuTitle).font(.caption) }
                    if let detail = label.detail {
                        Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.accessibilityElement(children: .combine).help(label.summary)
                MacDownloadStatus(record: record)
                if let metrics, metrics.bytesPerSecond > 0 {
                    HStack {
                        Text("\(metrics.bytesPerSecond, format: .byteCount(style: .file))/s")
                        if let remaining = metrics.estimatedTimeRemaining {
                            Text("\(Duration.seconds(remaining).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))) remaining")
                        }
                    }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if record.subtitleStatus == .unavailable, let refresh, !offline {
                    Button("Retry Subtitles", action: refresh)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                primaryAction.buttonBorderShape(.capsule)
                Button("Remove", systemImage: "trash", action: remove)
                    .buttonBorderShape(.circle)
                    .labelStyle(.iconOnly).help("Remove")
                    .accessibilityLabel("Remove \(label.summary)")
            }
            .buttonStyle(.bordered).controlSize(.large).fixedSize()
        }
        .padding(.vertical, DownloadLayout.rowInset)
        .contentShape(.rect)
        .contextMenu {
            primaryAction
            if let goToSource, record.snapshot.kind == .movie || record.snapshot.seriesID != nil {
                if record.snapshot.kind == .episode { Button("Go to Show", action: goToSource) }
                else { Button("Go to Movie", action: goToSource) }
            }
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive, action: remove)
        }
        .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
    }

    @ViewBuilder private var primaryAction: some View {
        switch record.status {
        case .completed:
            Button("Play", systemImage: "play.fill", action: play)
                .accessibilityLabel("Play \(label.summary)")
        case .paused:
            Button("Resume", systemImage: "arrow.down.circle", action: restart)
                .disabled(offline).accessibilityLabel("Resume \(label.summary)")
        case .failed:
            Button("Retry", systemImage: "arrow.clockwise", action: restart)
                .disabled(offline).accessibilityLabel("Retry \(label.summary)")
        case .queued, .preparing, .downloading:
            Button("Pause", systemImage: "pause.fill", action: pause)
                .accessibilityLabel("Pause \(label.summary)")
        }
    }
}

private struct MacDownloadStatus: View {
    let record: DownloadedMediaRecord
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DownloadLayout.statusSpacing) {
                    status
                    byteCount
                }
                VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
                    status
                    byteCount
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            if record.status == .downloading || record.status == .preparing {
                ProgressView(value: record.status == .preparing ? record.preparationFraction : record.fractionCompleted)
                    .progressViewStyle(.linear).controlSize(.small).frame(maxWidth: 260)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: record.status)
    }

    @ViewBuilder private var status: some View {
        switch record.status {
        case .completed:
            Label("Downloaded", systemImage: "checkmark.circle.fill")
        case .paused where record.pauseReason == .networkPolicy:
            Label("Waiting for an allowed network", systemImage: "wifi.slash")
        case .paused where record.pauseReason == .manual:
            Label("Paused", systemImage: "pause.circle")
        case .paused where record.pauseReason == .speedLimitPolicy:
            Label("Requires full speed", systemImage: "speedometer")
        case .paused where record.pauseReason == .inactiveProfile:
            Label("Paused", systemImage: "pause.circle")
        case .paused, .failed:
            Label("Download interrupted", systemImage: "exclamationmark.triangle")
        case .queued:
            Label("Queued", systemImage: "clock")
        case .preparing:
            Label("Preparing", systemImage: "hourglass")
        case .downloading:
            HStack(spacing: DownloadLayout.statusSpacing) {
                Label("Downloading", systemImage: "arrow.down.circle")
                if let fraction = record.fractionCompleted {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit().fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var byteCount: some View {
        if record.bytesDownloaded > 0 {
            Text(record.bytesDownloaded, format: .byteCount(style: .file)).monospacedDigit()
        }
    }
}
#endif
