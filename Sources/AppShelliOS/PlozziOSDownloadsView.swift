#if os(iOS)
import CoreModels
import CoreUI
import DownloadRuntime
import MediaDownloads
import SwiftUI
import UIKit

struct PlozziOSDownloadsView: View {
    private var navigationTitles = NavigationTitles()
    @Environment(\.plozziOSIsOverflowDestination) private var isOverflowDestination
    @Environment(\.plozziOSOverflowNavigation) private var overflowNavigation
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Bindable var model: PlozziOSDownloadsModel
    let appModel: PlozziOSAppModel
    let onShowSettings: () -> Void
    // Only the rebuilt stack may consume the tap; the retiring view must not race it.
    var notificationPresentationID: UUID?

    @State private var pendingBulkDeletion: PlozziOSDownloadsBulkDeletion?
    @State private var notificationDestination: PlozziOSDownloadNotificationDestination?
    @State private var selectedShowID: String?
    @State private var detailNav: PlozziOSDownloadDetailNav?
    @State private var showsDownloadSettings = false

    var body: some View {
        let library = appModel.isOfflineMode ? model.offlineLibrary : model.library
        Group {
            if let error = model.initializationError {
                unavailableContent {
                    ContentUnavailableView(
                        "Downloads Unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(error)
                    )
                }
            } else if library.isEmpty {
                unavailableContent {
                    ContentUnavailableView(
                        "No Downloads",
                        systemImage: "arrow.down.circle",
                        description: Text(
                            "Download a movie or episode from its detail page to watch offline."
                        )
                    )
                }
            } else {
                libraryList(library)
            }
        }
        .navigationTitle(Text(verbatim: ""))
        .task { await model.refreshArtwork() }
        .task(id: notificationPresentationID) {
            let navigation = PlozziOSDownloadNotificationNavigation.shared
            guard let notificationPresentationID,
                  navigation.presentation?.id == notificationPresentationID,
                  appModel.isActiveProfileAuthorized,
                  let destination = navigation.claimDestination(
                profileID: appModel.profiles.activeProfileID
            ) else { return }
            notificationDestination = destination == .library ? nil : destination
        }
        .navigationDestination(item: $notificationDestination) { destination in
            notificationPage(destination)
        }
        .navigationDestination(item: $selectedShowID) { showID in
            PlozziOSDownloadedShowView(showID: showID, model: model, appModel: appModel)
        }
        .navigationDestination(isPresented: $showsDownloadSettings) {
            PlozziOSDownloadSettingsView(model: model, appModel: appModel)
                .toolbar(.visible, for: .navigationBar)
        }
        .navigationDestination(item: $detailNav) { nav in
            if let provider = appModel.provider(for: nav.item) {
                PlozziOSItemDetailView(
                    appModel: appModel, provider: provider, item: nav.item,
                    seerService: appModel.seerService
                )
            } else {
                ContentUnavailableView(
                    "Server unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text("This title's server is no longer connected.")
                )
            }
        }
        .toolbarTitleDisplayMode(.inline)
        .toolbar(sizeClass == .compact && !isOverflowDestination && !usesVerticalToolbar ? .hidden : .visible,
                 for: .navigationBar)
        .toolbar {
            // Compose with the page's actions; a separate ancestor toolbar can be displaced.
            if isOverflowDestination, let overflowNavigation {
                PlozziOSOverflowBackToolbarItem(action: overflowNavigation.returnToMore)
            }
            if usesVerticalToolbar {
                PlozziOSSettingsToolbarItem(action: onShowSettings)
            }
        }
        .confirmationDialog(
            pendingBulkDeletion.map { Text($0.title) } ?? Text(verbatim: ""),
            isPresented: Binding(
                get: { pendingBulkDeletion != nil },
                set: { if !$0 { pendingBulkDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let deletion = pendingBulkDeletion {
                Button(deletion.confirmLabel, role: .destructive) {
                    let reevaluate = deletion.reevaluatesActiveAtConfirm
                    let records = deletion.records
                    pendingBulkDeletion = nil
                    Task {
                        if reevaluate {
                            await model.cancelActiveTransfers()
                        } else {
                            await model.remove(records)
                        }
                    }
                }
                Button("Cancel", role: .cancel) { pendingBulkDeletion = nil }
            }
        } message: {
            if let deletion = pendingBulkDeletion {
                Text(deletion.message)
            }
        }
    }

    private var pageHeading: some View {
        PlozziOSPageHeader(navigationTitles(NavigationLibraryLayout.downloadsKey, default: Text("Downloads"))) {
            downloadSettingsButton
            if !usesVerticalToolbar {
                PlozziOSSettingsAvatarButton(action: onShowSettings)
                    .accessibilityIdentifier("downloads-settings-avatar")
            }
        }
    }

    private var downloadSettingsButton: some View {
        Button { showsDownloadSettings = true } label: {
            Label("Download Settings", systemImage: "gearshape")
        }
        .plozziOSPageAction()
    }

    private func unavailableContent<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    pageHeading
                    content().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minHeight: geometry.size.height)
            }
        }
    }

    @ViewBuilder
    private func notificationPage(_ destination: PlozziOSDownloadNotificationDestination) -> some View {
        switch destination {
        case .library:
            EmptyView()
        case let .show(id, seasonID):
            PlozziOSDownloadedShowView(
                showID: id, model: model, appModel: appModel, initialSeasonID: seasonID
            )
        case let .item(identityKey, createdAt):
            let records = appModel.isOfflineMode ? model.playableRecords : model.records
            if let record = records.first(where: {
                $0.identityKey == identityKey && $0.createdAt == createdAt && $0.status == .completed
            }), let item = model.playbackItem(for: record) {
                if let provider = appModel.provider(for: item) {
                    PlozziOSItemDetailView(
                        appModel: appModel, provider: provider, item: item,
                        seerService: appModel.seerService,
                        originSourceAccountID: item.sourceAccountID,
                        presentsEpisodeAsSubject: item.kind == .episode
                    )
                } else {
                    ContentUnavailableView(
                        "Server unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text("This title's server is no longer connected.")
                    )
                }
            } else {
                unavailableNotificationPage
            }
        case .unavailable:
            unavailableNotificationPage
        }
    }

    private var unavailableNotificationPage: some View {
        ContentUnavailableView(
            "Downloads Unavailable",
            systemImage: "arrow.down.circle",
            description: Text("This download has been removed or replaced.")
        )
    }

    private func libraryList(_ library: PlozziOSDownloadLibrary) -> some View {
        GeometryReader { proxy in
            List {
                pageHeading
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
                if model.hasActiveTransfers && !appModel.isOfflineMode {
                    activeTransfersHeader
                        .labelStyle(.titleAndIcon)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(
                            top: 6, leading: max(20, (proxy.size.width - 900) / 2),
                            bottom: 10, trailing: max(20, (proxy.size.width - 900) / 2)
                        ))
                }
                ForEach(library.entries) { entry in
                    switch entry {
                    case let .movie(movie):
                        movieRow(movie)
                    case let .show(show):
                        showRow(show)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(
                    top: 6, leading: max(20, (proxy.size.width - 900) / 2),
                    bottom: 6, trailing: max(20, (proxy.size.width - 900) / 2)
                ))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var activeTransfersHeader: some View {
        let isRunning = model.activeTransfers.contains {
            $0.status == .downloading || $0.status == .preparing || $0.status == .queued
        }
        return PlozziOSActiveDownloadsSummary(
            count: model.activeTransfers.count,
            isRunning: isRunning,
            bytesPerSecond: model.aggregateBytesPerSecond,
            remaining: model.aggregateETA,
            limitDescription: model.activeLimitDescription
        ) {
            Task {
                if isRunning {
                    await model.pauseAllActive()
                } else {
                    await model.resumeAllPaused()
                }
            }
        }
    }

    @ViewBuilder
    private func movieRow(_ movie: PlozziOSDownloadedMovie) -> some View {
        let record = movie.record
        DownloadCompactCard(
            menu: {
                PlozziOSDownloadNavigationAction(
                    records: [record], model: model, appModel: appModel
                ) { detailNav = PlozziOSDownloadDetailNav(item: $0) }
                transferMenuActions(for: record)
                Button("Remove", systemImage: "trash", role: .destructive) {
                    Task { await model.remove(record) }
                }
            },
            accessibilityTitle: record.snapshot.title
        ) {
            DownloadRowButton(record: record, model: model, appModel: appModel, open: {
                detailNav = PlozziOSDownloadDetailNav(item: $0)
            }) {
                DownloadRowContent(
                    title: record.snapshot.title,
                    subtitle: DownloadFormatting.status(for: record),
                    status: record.status,
                    fraction: DownloadFormatting.activeFraction(for: record),
                    failure: DownloadFormatting.failure(for: record),
                    artworkURL: model.artworkURL(for: record),
                    kind: record.snapshot.kind
                )
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func showRow(_ show: PlozziOSDownloadedShow) -> some View {
        DownloadCompactCard(
            menu: {
                PlozziOSDownloadNavigationAction(
                    records: show.records, model: model, appModel: appModel
                ) { detailNav = PlozziOSDownloadDetailNav(item: $0) }
                if show.records.contains(where: { $0.status.isActive }) {
                    Button("Pause Show", systemImage: "pause.fill") {
                        Task { await model.pause(show.records) }
                    }
                } else if show.records.contains(where: { $0.status == .paused || $0.status == .failed }) {
                    Button("Resume Show", systemImage: "play.fill") {
                        Task { await model.resume(show.records) }
                    }
                }
                Button("Remove", systemImage: "trash", role: .destructive) {
                    pendingBulkDeletion = .show(show)
                }
            },
            accessibilityTitle: show.title
        ) {
            Button {
                selectedShowID = show.id
            } label: {
                DownloadRowContent(
                    title: show.title,
                    subtitle: DownloadFormatting.status(for: show),
                    status: show.status,
                    fraction: show.status.isActive ? show.fractionCompleted : nil,
                    failure: show.records.first { $0.status == .failed }?.failureReason,
                    artworkURL: show.artworkRecord.flatMap(model.artworkURL(for:)),
                    kind: .series
                )
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func transferMenuActions(
        for record: DownloadedMediaRecord
    ) -> some View {
        switch record.status {
        case .preparing, .downloading, .queued:
            Button("Pause", systemImage: "pause") {
                Task { await model.pause(record) }
            }
        case .paused, .failed:
            Button("Resume", systemImage: "play") {
                Task { await model.resume(record) }
            }
        case .completed:
            PlozziOSDownloadSubtitleAction(record: record, model: model)
        }
    }
}

struct PlozziOSDownloadNavigationAction: View {
    let records: [DownloadedMediaRecord]
    let model: PlozziOSDownloadsModel
    let appModel: PlozziOSAppModel
    let open: (MediaItem) -> Void

    var body: some View {
        if let navigation = records.lazy.compactMap({ record in
            model.detailItem(for: record).flatMap(Self.navigation(for:))
        }).first(where: { appModel.provider(for: $0.item) != nil }) {
            Button {
                open(navigation.item)
            } label: {
                Label {
                    Text(navigation.action.title)
                } icon: {
                    Image(systemName: navigation.action.systemImage)
                }
            }
        }
    }

    static func navigation(for item: MediaItem) -> (action: MediaItemAction, item: MediaItem)? {
        switch item.kind {
        case .movie:
            return (.goToMovie, item)
        case .series:
            return (.goToSeason, item)
        case .episode, .season:
            guard let target = item.navigationTarget(for: .goToSeason) else { return nil }
            return (.goToSeason, target)
        default:
            return nil
        }
    }
}

struct PlozziOSDownloadSubtitleAction: View {
    let record: DownloadedMediaRecord
    let model: PlozziOSDownloadsModel

    var body: some View {
        if record.status == .completed, record.managedHTTPSource?.includesTextSubtitleTracks != false {
            Button {
                Task { await model.refreshSubtitles(record) }
            } label: {
                if record.subtitleStatus == .unavailable {
                    Label("Retry Subtitles", systemImage: "captions.bubble")
                } else {
                    Label("Update Subtitles", systemImage: "captions.bubble")
                }
            }
            .disabled(model.subtitleState.refreshing.contains(record.identityKey))
        }
    }
}

/// A device storage capacity bar for the Downloads page: shows how much space
/// Plozz downloads use relative to what's used by other apps and what's free,
/// so "Delete All" sits next to a clear picture of the impact. Falls back to a
/// plain size line when the volume capacity can't be read.
struct PlozziOSDownloadsStorageBar: View {
    let downloadsBytes: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let capacity = Self.deviceCapacity() {
                let total = max(1, Double(capacity.total))
                let downloads = min(Double(downloadsBytes), total)
                let free = min(Double(capacity.free), total - downloads)
                let other = max(0, total - free - downloads)

                GeometryReader { proxy in
                    let width = proxy.size.width
                    HStack(spacing: 1.5) {
                        segment(width: width * other / total, color: .secondary.opacity(0.35))
                        segment(width: width * downloads / total, color: .accentColor, minWidth: downloadsBytes > 0 ? 3 : 0)
                        segment(width: width * free / total, color: .secondary.opacity(0.12))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)

                HStack(spacing: 14) {
                    legendDot(color: .accentColor, label: "Downloads \(DownloadFormatting.byteText(downloadsBytes))")
                    Spacer(minLength: 0)
                    Text("\(DownloadFormatting.byteText(capacity.free)) free")
                        .font(.caption)
                        .plozzForeground(.secondary)
                }
            } else {
                Text("\(DownloadFormatting.byteText(downloadsBytes)) used by downloads")
                    .font(.caption)
                    .plozzForeground(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    private func segment(width: CGFloat, color: Color, minWidth: CGFloat = 0) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: max(minWidth, width))
    }

    private func legendDot(color: Color, label: LocalizedStringResource) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.caption)
                .plozzForeground(.secondary)
        }
    }

    private static func deviceCapacity() -> (total: Int64, free: Int64)? {
        let url = URL.documentsDirectory
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey
        ]),
            let total = values.volumeTotalCapacity,
            let free = try? DownloadStorageCapacity.device.availableBytes(at: url)
        else {
            return nil
        }
        return (Int64(total), free)
    }
}

/// A single source of truth for status/size text so movie rows, episode rows,
/// and show rows read identically.
enum DownloadFormatting {
    static func status(for record: DownloadedMediaRecord) -> Text {
        let base = status(
            record.status, fraction: record.fractionCompleted,
            preparationFraction: record.preparationFraction,
            summary: Text(verbatim: byteText(record.bytesDownloaded))
        )
        // Version labels are pinned so two offline copies remain distinguishable.
        guard let version = record.versionLabel, !version.isEmpty else {
            return base
        }
        return Text(verbatim: "\(version) • ") + base
    }

    static func status(for show: PlozziOSDownloadedShow) -> Text {
        let summary = Text(showSubtitle(
            episodeCount: show.episodeCount,
            seasonCount: show.seasons.count,
            bytes: show.totalBytes
        ))
        let base = status(
            show.status, fraction: show.fractionCompleted,
            preparationFraction: show.fractionCompleted, summary: summary
        )
        return show.status == .completed ? base : base + Text(verbatim: " • ") + summary
    }

    private static func status(
        _ status: DownloadStatus,
        fraction: Double?,
        preparationFraction: Double?,
        summary: Text
    ) -> Text {
        switch status {
        case .queued: return Text("Queued")
        case .preparing:
            if let fraction = preparationFraction {
                return Text("Preparing on server ") + Text(
                    fraction,
                    format: .percent.precision(.fractionLength(0))
                )
            } else {
                return Text("Preparing on server")
            }
        case .downloading:
            if let fraction {
                return Text(
                    fraction,
                    format: .percent.precision(.fractionLength(0))
                )
            } else {
                return Text("Downloading")
            }
        case .paused: return Text("Paused")
        case .completed: return summary
        case .failed: return Text("Failed")
        }
    }

    static func activeFraction(for record: DownloadedMediaRecord) -> Double? {
        guard record.status == .downloading
                || record.status == .preparing
                || record.status == .queued else {
            return nil
        }
        return record.fractionCompleted
    }

    static func failure(for record: DownloadedMediaRecord) -> String? {
        record.status == .failed ? record.failureReason : nil
    }

    /// Both forms are whole sentences so translators can reorder them, and both
    /// counts are real placeholders so the catalog can carry plural variations.
    static func showSubtitle(
        episodeCount: Int,
        seasonCount: Int,
        bytes: Int64
    ) -> LocalizedStringResource {
        if seasonCount > 1 {
            return "\(episodeCount) episodes • \(seasonCount) seasons • \(byteText(bytes))"
        }
        return "\(episodeCount) episodes • \(byteText(bytes))"
    }

    static func byteText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    /// A compact episode label for rows inside a season section, e.g.
    /// "E5 · The Battle" (the season is already the section header).
    static func episodeLabel(for record: DownloadedMediaRecord) -> String {
        if let episode = record.snapshot.episodeNumber {
            return "E\(episode) · \(record.snapshot.title)"
        }
        return record.snapshot.title
    }
}

/// Opens details when the record maps back to a live
/// provider item; otherwise shows the content inert (e.g. a stale source).
struct DownloadRowButton<Content: View>: View {
    let record: DownloadedMediaRecord
    let model: PlozziOSDownloadsModel
    let appModel: PlozziOSAppModel
    let open: (MediaItem) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let item = model.playbackItem(for: record) ?? model.detailItem(for: record),
           appModel.provider(for: item) != nil {
            Button {
                open(item)
            } label: {
                content()
            }
        } else {
            content()
        }
    }
}

struct DownloadRowContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.themePalette) private var palette
    /// Media title and a formatted status line — both provider/derived content.
    let title: String   // l10n:content — media title from the server
    let subtitle: Text
    let status: DownloadStatus
    let fraction: Double?
    let failure: String?
    let artworkURL: URL?
    let kind: MediaItemKind

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                DownloadArtwork(url: artworkURL, kind: kind)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .foregroundStyle(palette.primaryText)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if status == .completed {
                        Image(systemName: MediaDownloadBadge.completedSystemImage)
                            .accessibilityLabel("Downloaded")
                    }
                    subtitle
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle(status == .failed ? palette.errorText : palette.secondaryText)
                .accessibilityElement(children: .combine)
                if let fraction {
                    ProgressView(value: fraction)
                        .tint(ThemePalette.brandBlue)
                        .accessibilityHidden(true)
                }
                if let failure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(palette.errorText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

struct DownloadCompactCard<MenuContent: View, Card: View>: View {
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.themePalette) private var palette
    @ViewBuilder var menu: () -> MenuContent
    let accessibilityTitle: String // l10n:content - pinned media title.
    @ViewBuilder var card: () -> Card

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            card()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu { menu() }
            Menu {
                menu()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("More actions for \(accessibilityTitle)")
        }
        .modifier(DownloadCompactCardSurface(isFramed: cardStyle == .framed))
    }
}

private struct DownloadCompactCardSurface: ViewModifier {
    @Environment(\.plozzMetrics) private var metrics
    let isFramed: Bool

    func body(content: Content) -> some View {
        if isFramed {
            content.plozzFramedMediaCard(innerCornerRadius: 8, glassAtRest: false)
                // The frame surrounds the row without shifting its artwork off the list's content edge.
                .padding(.horizontal, -metrics.cardInset)
        } else {
            content
        }
    }
}

struct PlozziOSActiveDownloadsSummary: View {
    let count: Int
    let isRunning: Bool
    let bytesPerSecond: Int64
    let remaining: TimeInterval?
    let limitDescription: LocalizedStringResource
    let onToggle: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    title.fixedSize(horizontal: true, vertical: true)
                    Spacer(minLength: 0)
                    toggleButton.fixedSize(horizontal: true, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    toggleButton
                }
            }
            PlozzDivider()
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    speed
                    limit
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    speed
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    limit
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if isRunning, let remaining {
                let duration = Duration.seconds(remaining).formatted(
                    .units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2)
                        .locale(locale)
                )
                Label {
                    Text("\(duration) remaining")
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "clock")
                }
                .font(.caption)
                .plozzForeground(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(MobileSettingsMetrics.rowInset)
        .settingsGroupSurface(cornerRadius: MobileSettingsMetrics.groupCornerRadius)
    }

    private var title: some View {
        Text("Active downloads: \(count.formatted(.number.locale(locale)))")
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var toggleButton: some View {
        Button(action: onToggle) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    toggleLabel.labelStyle(.titleOnly)
                } else {
                    toggleLabel
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    private var toggleLabel: some View {
        Group {
            if isRunning {
                Label("Pause All", systemImage: "pause.fill")
            } else {
                Label("Resume All", systemImage: "play.fill")
            }
        }
    }

    private var speed: some View {
        Group {
            if isRunning, bytesPerSecond > 0 {
                Text(verbatim: bytesPerSecond.formatted(.byteCount(style: .file).locale(locale)) + "/s")
            } else if isRunning {
                Text("In Progress")
            } else {
                Text("Paused")
            }
        }
        .font(.title3.weight(.semibold))
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
    }

    private var limit: some View {
        Text(limitDescription)
            .font(.caption)
            .plozzForeground(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// Keep live record observation out of the view that constructs native picker menus.
private struct PlozziOSDownloadManagementSettings: View {
    let model: PlozziOSDownloadsModel
    @Binding var pendingBulkDeletion: PlozziOSDownloadsBulkDeletion?

    var body: some View {
        if model.hasActiveTransfers {
            SettingsSectionGroup("In Progress") {
                Button("Pause All", systemImage: "pause.circle") {
                    Task { await model.pauseAllActive() }
                }
                Button("Resume All", systemImage: "play.circle") {
                    Task { await model.resumeAllPaused() }
                }
                Button(
                    "Cancel Active Downloads",
                    systemImage: "xmark.circle",
                    role: .destructive
                ) {
                    pendingBulkDeletion = .cancelActive(model.activeTransfers)
                }
            }
        }

        SettingsSectionGroup("Storage") {
            PlozziOSDownloadsStorageBar(downloadsBytes: model.library.totalBytes)
            LabeledContent("Downloaded titles") {
                Text(model.records.filter { $0.status == .completed }.count.formatted())
            }
            if !model.library.isEmpty {
                Button(
                    "Delete All Downloads",
                    systemImage: "trash",
                    role: .destructive
                ) {
                    pendingBulkDeletion = .all(model.library)
                }
            }
        }
    }
}

struct PlozziOSDownloadSettingsView: View {
    @Bindable var model: PlozziOSDownloadsModel
    let appModel: PlozziOSAppModel
    @State private var pendingBulkDeletion: PlozziOSDownloadsBulkDeletion?

    var body: some View {
        List {
            if appModel.isOfflineModeAvailable {
                SettingsSectionGroup {
                    PlozziOSOfflineModeToggle(appModel: appModel)
                        .settingsSearchAnchor("offline-mode")
                }
            }
            SettingsSectionGroup("Network") {
                Toggle("Use Cellular", isOn: $model.allowsCellular).settingsSearchAnchor("downloads-cellular")
                Toggle(
                    "Pause in Low Data Mode",
                    isOn: $model.pausesOnLowDataMode
                ).settingsSearchAnchor("downloads-low-data")
            }
            .settingsSearchGroup(["downloads-cellular", "downloads-low-data"])

            SettingsSectionGroup("Speed") {
                Picker(
                    "Limit",
                    selection: Binding(
                        get: {
                            let value = model.maximumDownloadMegabitsPerSecond
                            return [nil, 5, 10, 25, 50].contains(where: {
                                $0 == value
                            }) ? value ?? 0 : -1
                        },
                        set: {
                            model.maximumDownloadMegabitsPerSecond =
                                $0 == 0 ? nil : ($0 == -1 ? 15 : $0)
                        }
                    )
                ) {
                    Text("Unlimited").tag(0)
                    Text("5 Mbps").tag(5)
                    Text("10 Mbps").tag(10)
                    Text("25 Mbps").tag(25)
                    Text("50 Mbps").tag(50)
                    Text("Custom").tag(-1)
                }.settingsMenuPicker().settingsSearchAnchor(
                    "downloads-speed",
                    fallbackFor: (model.maximumDownloadMegabitsPerSecond == nil ? ["downloads-background"] : [])
                        + ([nil, 5, 10, 25, 50].contains(model.maximumDownloadMegabitsPerSecond)
                            ? ["downloads-custom-speed"] : [])
                )
                if let limit = model.maximumDownloadMegabitsPerSecond,
                   ![5, 10, 25, 50].contains(limit) {
                    Stepper(
                        "\(limit) Mbps",
                        value: Binding(
                            get: { limit },
                            set: {
                                model.maximumDownloadMegabitsPerSecond = $0
                            }
                        ),
                        in: 1...1_000
                    ).settingsSearchAnchor("downloads-custom-speed")
                }
                if model.maximumDownloadMegabitsPerSecond != nil {
                    Picker(
                        "In Background",
                        selection: $model.cappedBackgroundBehavior
                    ) {
                        Text("Pause Downloads")
                            .tag(CappedDownloadBackgroundBehavior.pause)
                        Text("Continue at Full Speed")
                            .tag(
                                CappedDownloadBackgroundBehavior
                                    .continueAtFullSpeed
                            )
                    }.settingsMenuPicker().settingsSearchAnchor("downloads-background")
                }
            } footer: {
                if model.maximumDownloadMegabitsPerSecond != nil {
                    Text("The speed limit doesn’t apply to background downloads.")
                }
            }
            .settingsSearchGroup(["downloads-speed", "downloads-custom-speed", "downloads-background"])

            SettingsSectionGroup("Quality") {
                Picker("Default", selection: $model.downloadQuality) {
                    Text("Original").tag(DownloadQuality.original)
                    Text("1080p • 20 Mbps")
                        .tag(DownloadQuality.hd1080)
                    Text("720p • 4 Mbps")
                        .tag(DownloadQuality.hd720)
                    Text("480p • 1.5 Mbps")
                        .tag(DownloadQuality.sd480)
                    if case .constrained(let constraint) =
                        model.downloadQuality,
                       ![
                           DownloadQuality.hd1080,
                           .hd720,
                           .sd480
                       ].contains(model.downloadQuality) {
                        Text(
                            "Custom • \(constraint.maximumHeight)p"
                        )
                        .tag(model.downloadQuality)
                    }
                }.settingsMenuPicker().settingsSearchAnchor(
                    "downloads-quality",
                    fallbackFor: model.downloadQuality == .original ? ["downloads-resolution", "downloads-bitrate"] : []
                )
                Toggle(
                    "Ask Each Time",
                    isOn: $model.asksBeforeDownloading
                ).settingsSearchAnchor("downloads-confirm")
                if case .constrained(let constraint) = model.downloadQuality {
                    Stepper(
                        "Maximum Resolution: \(constraint.maximumHeight)p",
                        value: qualityHeightBinding(constraint),
                        in: 144...2_160,
                        step: 120
                    ).settingsSearchAnchor("downloads-resolution")
                    Stepper(
                        "Video Bitrate: \(Double(constraint.maximumVideoBitrateBps) / 1_000_000, specifier: "%.1f") Mbps",
                        value: qualityBitrateBinding(constraint),
                        in: 500_000...100_000_000,
                        step: 500_000
                    ).settingsSearchAnchor("downloads-bitrate")
                }
            } footer: {
                PlozziOSDownloadQualityDescription(quality: model.downloadQuality)
            }
            .settingsSearchGroup([
                "downloads-quality", "downloads-confirm",
                "downloads-resolution", "downloads-bitrate"
            ])

            SettingsSectionGroup("Notifications") {
                Toggle(
                    "Download Complete",
                    isOn: $model.notifiesOnStandaloneCompletion
                ).settingsSearchAnchor("downloads-notify-one")
                Toggle(
                    "Season or Show Complete",
                    isOn: $model.notifiesOnBatchCompletion
                ).settingsSearchAnchor("downloads-notify-batch")
                Toggle(
                    "Download Failed",
                    isOn: $model.notifiesOnFailure
                ).settingsSearchAnchor("downloads-notify-failure")
            }
            .settingsSearchGroup(["downloads-notify-one", "downloads-notify-batch", "downloads-notify-failure"])

            PlozziOSDownloadManagementSettings(
                model: model, pendingBulkDeletion: $pendingBulkDeletion
            )
        }
        .settingsPageSurface()
        .navigationTitle("Downloads")
        .confirmationDialog(
            pendingBulkDeletion.map { Text($0.title) } ?? Text(verbatim: ""),
            isPresented: Binding(
                get: { pendingBulkDeletion != nil },
                set: { if !$0 { pendingBulkDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let deletion = pendingBulkDeletion {
                Button(deletion.confirmLabel, role: .destructive) {
                    let reevaluate = deletion.reevaluatesActiveAtConfirm
                    let records = deletion.records
                    pendingBulkDeletion = nil
                    Task {
                        if reevaluate {
                            await model.cancelActiveTransfers()
                        } else {
                            await model.remove(records)
                        }
                    }
                }
                Button("Cancel", role: .cancel) { pendingBulkDeletion = nil }
            }
        } message: {
            if let deletion = pendingBulkDeletion {
                Text(deletion.message)
            }
        }
    }

    private func qualityHeightBinding(
        _ constraint: DownloadRenditionConstraint
    ) -> Binding<Int> {
        Binding(
            get: { constraint.maximumHeight },
            set: {
                model.downloadQuality = .constrained(
                    .init(
                        maximumHeight: $0,
                        maximumVideoBitrateBps:
                            currentConstraint.maximumVideoBitrateBps
                    )
                )
            }
        )
    }

    private func qualityBitrateBinding(
        _ constraint: DownloadRenditionConstraint
    ) -> Binding<Int> {
        Binding(
            get: { constraint.maximumVideoBitrateBps },
            set: {
                model.downloadQuality = .constrained(
                    .init(
                        maximumHeight: currentConstraint.maximumHeight,
                        maximumVideoBitrateBps: $0
                    )
                )
            }
        )
    }

    private var currentConstraint: DownloadRenditionConstraint {
        if case .constrained(let constraint) = model.downloadQuality {
            return constraint
        }
        return .init(
            maximumHeight: 720,
            maximumVideoBitrateBps: 4_000_000
        )
    }
}

struct DownloadArtwork: View {
    let url: URL?
    let kind: MediaItemKind

    var body: some View {
        DownloadLocalArtwork(url: url) {
            ZStack {
                Color.secondary.opacity(0.12)
                Image(systemName: fallbackSymbol)
                    .font(.title2)
                    .plozzForeground(.secondary)
            }
        }
        .frame(width: 104, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .plozzMediaEdge(cornerRadius: 8)
        .accessibilityHidden(true)
    }

    private var fallbackSymbol: String {
        switch kind {
        case .episode, .series, .season:
            return "tv"
        case .movie, .video:
            return "film"
        case .collection, .playlist, .mixedLibrary, .folder, .unknown:
            return "photo"
        }
    }
}

/// Loads a pinned local artwork file off the main thread and caches the decoded,
/// display-ready image. A grid of download tiles re-renders on every download
/// progress publish; decoding synchronously in `body` each time caused main-thread
/// work per tile, so decoding is moved to a detached task and cached by file path.
struct DownloadLocalArtwork<Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard let url else {
            image = nil
            return
        }
        let key = url.path as NSString
        if let cached = DownloadArtworkCache.shared.object(forKey: key) {
            image = cached
            return
        }
        let decoded = await Task.detached(priority: .userInitiated) {
            UIImage(contentsOfFile: url.path)?.preparingForDisplay()
        }.value
        guard !Task.isCancelled else { return }
        if let decoded {
            DownloadArtworkCache.shared.setObject(decoded, forKey: key)
        }
        image = decoded
    }
}

/// Process-wide cache of decoded download artwork, keyed by file path, so the
/// same pinned image isn't re-read/re-decoded on every re-render.
enum DownloadArtworkCache {
    static let shared: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 240
        return cache
    }()
}

/// Describes a confirmed bulk removal (a whole show, a whole season, all active
/// transfers, or everything) routed through one confirmation dialog.
struct PlozziOSDownloadsBulkDeletion: Identifiable {
    let id: String
    let title: LocalizedStringResource
    let message: LocalizedStringResource
    let confirmLabel: LocalizedStringResource
    let records: [DownloadedMediaRecord]
    /// When true, the confirm handler should re-derive the currently-active
    /// transfers instead of trusting `records` — so a download that completes
    /// while the dialog is on screen is not deleted (honoring "completed kept").
    var reevaluatesActiveAtConfirm = false

    static func selection(_ records: [DownloadedMediaRecord]) -> Self {
        Self(
            id: "selection",
            title: "Remove Downloads?",
            message: "This removes the selected downloads from this device.",
            confirmLabel: "Remove \(records.count) Downloads",
            records: records
        )
    }

    static func show(_ show: PlozziOSDownloadedShow) -> Self {
        Self(
            id: "show:\(show.id)",
            title: "Remove \(show.title)?",
            message: "This deletes all \(show.episodeCount) downloaded episodes.",
            confirmLabel: "Remove \(show.episodeCount) Episodes",
            records: show.records
        )
    }

    static func season(
        _ season: PlozziOSDownloadedSeason,
        showTitle: String
    ) -> Self {
        Self(
            id: "season:\(season.id)",
            title: "Remove \(showTitle) \(season.title)?",
            message: "This deletes all \(season.episodeCount) downloaded episodes in this season.",
            confirmLabel: "Remove \(season.episodeCount) Episodes",
            records: season.records
        )
    }

    static func all(_ library: PlozziOSDownloadLibrary) -> Self {
        let records = library.movies.map(\.record) + library.shows.flatMap(\.records)
        return Self(
            id: "all",
            title: "Remove All Downloads?",
            message: "This deletes every downloaded movie and episode for this profile.",
            confirmLabel: "Remove All",
            records: records
        )
    }

    static func cancelActive(_ records: [DownloadedMediaRecord]) -> Self {
        Self(
            id: "cancel-active",
            title: "Cancel Active Downloads?",
            message: "This stops and removes \(records.count) in-progress downloads. Completed downloads are kept.",
            confirmLabel: "Cancel \(records.count) Downloads",
            records: records,
            reevaluatesActiveAtConfirm: true
        )
    }
}
#endif
