#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

public struct LiveTVScanSourceSection: View {
    private let coordinator: LiveTVChannelScanCoordinator
    private let sourceID: String
    private let sourceName: String?
    private let selectedFilter: LiveTVScanFilterOption?

    public init(
        coordinator: LiveTVChannelScanCoordinator,
        sourceID: String,
        sourceName: String? = nil,
        selectedFilter: LiveTVScanFilterOption? = nil
    ) {
        self.coordinator = coordinator
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.selectedFilter = selectedFilter
    }

    public var body: some View {
        if let sourceName {
            SettingsSectionGroup(verbatim: sourceName) {
                LiveTVScanSourceActions(
                    coordinator: coordinator,
                    sourceID: sourceID,
                    selectedFilter: selectedFilter
                )
            }
        } else {
            SettingsSectionGroup {
                LiveTVScanSourceActions(
                    coordinator: coordinator,
                    sourceID: sourceID,
                    selectedFilter: selectedFilter
                )
            }
        }
    }
}

public struct LiveTVScanSourcesView: View {
    private let coordinator: LiveTVChannelScanCoordinator
    private let sourceNames: [String: String]
    private let filterOptions: [LiveTVScanFilterOption]
    private let isLoadingCatalog: Bool
    @State private var selectedFilterID: String?
    @Environment(\.scenePhase) private var scenePhase
    @SettingsPageDismiss private var dismissPage

    public init(
        coordinator: LiveTVChannelScanCoordinator,
        sourceNames: [String: String],
        filterOptions: [LiveTVScanFilterOption] = [],
        isLoadingCatalog: Bool = false
    ) {
        self.coordinator = coordinator
        self.sourceNames = sourceNames
        self.filterOptions = filterOptions
        self.isLoadingCatalog = isLoadingCatalog
    }

    public static func sourceNames(for configuration: LiveTVSourcesConfiguration) -> [String: String] {
        Dictionary(
            configuration.playlists.map { ($0.id, $0.name) }
                + configuration.servers.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var selectedFilter: LiveTVScanFilterOption? {
        guard let selectedFilterID else { return nil }
        return filterOptions.first { $0.id == selectedFilterID }
    }

    public var body: some View {
        LiveTVSettingsPage(title: "Check channels") {
            if coordinator.isPreparingCatalog || (isLoadingCatalog && coordinator.sourceIDs.isEmpty) {
                SettingsSectionGroup {
                    HStack(spacing: PlozzTheme.Spacing.medium) {
                        ProgressView()
                        Text("Preparing channels…")
                            .font(SettingsRowMetrics.titleFont)
                            .settingsRowSecondary()
                    }
                    .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                    .padding(.vertical, PlozzTheme.Spacing.xSmall)
                    Button { dismissPage() } label: {
                        SettingsRowLabel(icon: "chevron.left", title: "Back")
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-scan-back")
                }
            } else if coordinator.sourceIDs.isEmpty {
                SettingsSectionGroup {
                    Text("Add a TV source before scanning.")
                        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                        .padding(.vertical, PlozzTheme.Spacing.xSmall)
                    LiveTVScanIssueContent(coordinator: coordinator)
                    Button { dismissPage() } label: {
                        SettingsRowLabel(icon: "chevron.left", title: "Back")
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-scan-empty-back")
                }
            } else {
                if !filterOptions.isEmpty {
                    SettingsSectionGroup("Filter") {
                        SettingsPageLink {
                            LiveTVScanFilterPickerView(
                                filterOptions: filterOptions,
                                selectedFilterID: selectedFilterID,
                                select: { selectedFilterID = $0 }
                            )
                        } label: {
                            SettingsRowLabel(
                                icon: "line.3.horizontal.decrease",
                                title: "Smart Guide",
                                trailing: {
                                    if let selectedFilter {
                                        Text(selectedFilter.name).settingsRowSecondary()
                                    } else {
                                        Text("All channels").settingsRowSecondary()
                                    }
                                }
                            )
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        .accessibilityIdentifier("live-tv-scan-filter")
                    }
                }
                ForEach(coordinator.sourceIDs.sorted(), id: \.self) { id in
                    LiveTVScanSourceSection(
                        coordinator: coordinator,
                        sourceID: id,
                        sourceName: sourceNames[id],
                        selectedFilter: selectedFilter
                    )
                }
            }
        }
        .onChange(of: filterOptions) { _, updated in
            if let selectedFilterID, !updated.contains(where: { $0.id == selectedFilterID }) { self.selectedFilterID = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                coordinator.savePendingResults()
            }
        }
    }
}

private struct LiveTVScanFilterPickerView: View {
    let filterOptions: [LiveTVScanFilterOption]
    let selectedFilterID: String?
    let select: (String?) -> Void
    @SettingsPageDismiss private var dismiss

    var body: some View {
        LiveTVSettingsPage(title: "Scan filter") {
            SettingsSectionGroup {
                Button {
                    select(nil)
                    dismiss()
                } label: {
                    SettingsRowLabel(icon: nil, title: "All channels", trailing: {
                        if selectedFilterID == nil { SettingsSelectionIndicator() }
                    })
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .accessibilityAddTraits(selectedFilterID == nil ? .isSelected : [])
                .accessibilityIdentifier("live-tv-scan-filter-all")
                ForEach(filterOptions) { option in
                    Button {
                        select(option.id)
                        dismiss()
                    } label: {
                        SettingsRowLabel(icon: nil, title: Text(verbatim: option.name), trailing: {
                            HStack(spacing: 12) {
                                Text("\(option.channelIDs.count)")
                                    .settingsRowSecondary()
                                if selectedFilterID == option.id {
                                    SettingsSelectionIndicator()
                                }
                            }
                        })
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityAddTraits(selectedFilterID == option.id ? .isSelected : [])
                    .accessibilityIdentifier("live-tv-scan-filter-\(option.id)")
                }
            }
        }
    }
}

private struct LiveTVScanSourceActions: View {
    let coordinator: LiveTVChannelScanCoordinator
    let sourceID: String
    let selectedFilter: LiveTVScanFilterOption?

    var body: some View {
        let filterIDs = selectedFilter?.channelIDs
        let matchingCount = coordinator.matchingChannelCount(sourceID: sourceID, onlyChannelIDs: filterIDs)
        let checkedCount = coordinator.checkedChannelCount(sourceID: sourceID, onlyChannelIDs: filterIDs)
        let uncheckedCount = coordinator.uncheckedChannelCount(sourceID: sourceID, onlyChannelIDs: filterIDs)
        if coordinator.isPreparingCatalog {
            ProgressView()
        } else if let progress = coordinator.progress, progress.sourceID == sourceID,
           coordinator.isScanning {
            LiveTVScanProgressContent(coordinator: coordinator, progress: progress)
        } else if coordinator.canScan(sourceID: sourceID) {
            if let selectedFilter, matchingCount == 0 {
                Text("No channels in this source match \(selectedFilter.name).")
                    .foregroundStyle(.secondary)
            } else if checkedCount > 0 && uncheckedCount > 0 {
                Button {
                    coordinator.start(sourceID: sourceID, onlyChannelIDs: filterIDs, resume: true)
                } label: {
                    SettingsRowLabel(
                        icon: "play.circle",
                        title: "Resume scan",
                        trailing: {
                            scanRemainingText(filterName: selectedFilter?.name, count: uncheckedCount)
                                .settingsRowSecondary()
                        }
                    )
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .accessibilityIdentifier("live-tv-resume-scan-source")
                Button {
                    coordinator.start(sourceID: sourceID, onlyChannelIDs: filterIDs, resume: false)
                } label: {
                    SettingsRowLabel(
                        icon: "arrow.clockwise",
                        title: "Rescan all",
                        trailing: { scanScopeLabel(matchingCount: matchingCount) }
                    )
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .accessibilityIdentifier("live-tv-scan-source")
            } else {
                Button {
                    coordinator.start(sourceID: sourceID, onlyChannelIDs: filterIDs, resume: false)
                } label: {
                    if checkedCount > 0 || coordinator.hasResults(sourceID: sourceID) {
                        SettingsRowLabel(
                            icon: "arrow.clockwise",
                            title: "Rescan channels",
                            trailing: { scanScopeLabel(matchingCount: matchingCount) }
                        )
                    } else {
                        SettingsRowLabel(
                            icon: "checkmark.circle",
                            title: "Scan channels",
                            trailing: { scanScopeLabel(matchingCount: matchingCount) }
                        )
                    }
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .accessibilityIdentifier("live-tv-scan-source")
            }
        }
        if coordinator.hasResults(sourceID: sourceID) {
            let rows = coordinator.results(sourceID: sourceID)
            let liveCount = rows.filter { $0.status == .reachable }.count
            let hiddenCount = rows.filter(\.isScanHidden).count
            SettingsPageLink {
                LiveTVScanResultsView(
                    coordinator: coordinator,
                    sourceID: sourceID,
                    selectedFilter: selectedFilter
                )
            } label: {
                SettingsRowLabel(
                    icon: "checklist",
                    title: "Scan results",
                    trailing: {
                        if hiddenCount > 0 {
                            Text(
                                "\(liveCount) live · \(hiddenCount) offline",
                                comment: "Compact Live TV scan summary. The first count is reachable channels; the second is unavailable channels hidden by the scan. The counts vary independently."
                            )
                            .settingsRowSecondary()
                        } else if !rows.isEmpty {
                            Text("\(rows.count) checked", comment: "Number of Live TV channels already checked by a scan.")
                                .settingsRowSecondary()
                        }
                    }
                )
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            SettingsPageLink {
                LiveTVScanResultsView(
                    coordinator: coordinator,
                    sourceID: sourceID,
                    showHiddenOnly: true,
                    selectedFilter: selectedFilter
                )
            } label: {
                SettingsRowLabel(icon: "eye.slash", title: "Show Hidden Channels")
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        }
        LiveTVScanIssueContent(coordinator: coordinator)
    }

    @ViewBuilder
    private func scanScopeLabel(matchingCount: Int) -> some View {
        if let selectedFilter {
            scanFilterCountText(filterName: selectedFilter.name, count: matchingCount)
                .settingsRowSecondary()
        } else if matchingCount > 0 {
            Text(matchingCount, format: .number)
                .settingsRowSecondary()
        }
    }
}

private func scanRemainingText(filterName: String?, count: Int) -> Text {
    if let filterName {
        return Text(
            "\(filterName) · \(count) left",
            comment: "Resume scan detail: the selected filter name and the number of matching channels still to check."
        )
    }
    return Text("\(count) left", comment: "Resume scan detail: the number of Live TV channels still to check.")
}

private func scanFilterCountText(filterName: String, count: Int) -> Text {
    Text(verbatim: filterName) + Text(verbatim: " · ") + Text(count, format: .number)
}

public struct LiveTVScanImportOffer: View {
    private let coordinator: LiveTVChannelScanCoordinator
    private let sourceID: String
    private let skip: () -> Void

    public init(coordinator: LiveTVChannelScanCoordinator, sourceID: String, skip: @escaping () -> Void) {
        self.coordinator = coordinator
        self.sourceID = sourceID
        self.skip = skip
    }

    public var body: some View {
        if coordinator.isPreparingCatalog {
            ProgressView()
        } else if coordinator.canScan(sourceID: sourceID) {
            SettingsSectionGroup("Check channels") {
                Text("Scan for unavailable links, or start watching now.")
                    .foregroundStyle(.secondary)
                Button("Scan channels", systemImage: "checkmark.circle") {
                    if coordinator.start(sourceID: sourceID) { skip() }
                }
                .buttonStyle(SettingsFormButtonStyle())
                .accessibilityIdentifier("live-tv-import-scan")
                Button("Not now", action: skip)
                    .buttonStyle(SettingsFormButtonStyle())
                    .accessibilityIdentifier("live-tv-skip-scan")
            }
        }
    }
}

public struct LiveTVScanResultsView: View {
    public enum ResultsFilter: String, CaseIterable, Identifiable {
        case all
        case certified4K
        case uncertified4K
        case hidden

        public var id: String { rawValue }

        var title: LocalizedStringResource {
            switch self {
            case .all: "All"
            case .certified4K: "Certified 4K"
            case .uncertified4K: "Uncertified"
            case .hidden: "Hidden"
            }
        }
    }

    private let coordinator: LiveTVChannelScanCoordinator
    private let sourceID: String
    private let selectedFilter: LiveTVScanFilterOption?
    @State private var resultsFilter: ResultsFilter

    public init(
        coordinator: LiveTVChannelScanCoordinator,
        sourceID: String,
        showHiddenOnly: Bool = false,
        selectedFilter: LiveTVScanFilterOption? = nil
    ) {
        self.coordinator = coordinator
        self.sourceID = sourceID
        self.selectedFilter = selectedFilter
        _resultsFilter = State(initialValue: showHiddenOnly ? .hidden : .all)
    }

    private func filteredRows(from rows: [LiveTVChannelScanRow]) -> [LiveTVChannelScanRow] {
        switch resultsFilter {
        case .all:
            return rows
        case .certified4K:
            return rows.filter { $0.certification == .certified4K }
        case .uncertified4K:
            return rows.filter { $0.certification == .uncertified4K }
        case .hidden:
            return rows.filter(\.isScanHidden)
        }
    }

    public var body: some View {
        let rows = coordinator.results(sourceID: sourceID)
        let displayed = filteredRows(from: rows)
        let matchingCount = coordinator.matchingChannelCount(
            sourceID: sourceID,
            onlyChannelIDs: selectedFilter?.channelIDs
        )
        let uncheckedCount = coordinator.uncheckedChannelCount(
            sourceID: sourceID,
            onlyChannelIDs: selectedFilter?.channelIDs
        )
        let checkedCount = coordinator.checkedChannelCount(
            sourceID: sourceID,
            onlyChannelIDs: selectedFilter?.channelIDs
        )
        LiveTVSettingsPage(title: "Scan results") {
            if let progress = coordinator.progress, progress.sourceID == sourceID {
                SettingsSectionGroup {
                    if coordinator.isScanning {
                        LiveTVScanProgressContent(coordinator: coordinator, progress: progress)
                    } else if progress.isCancelled {
                        Text("Scan stopped. \(progress.completed) of \(progress.total) checked.")
                    } else {
                        Text("Scan complete. \(progress.completed) channels checked.")
                    }
                }
            }
            SettingsSectionGroup {
                LiveTVScanSummary(rows: rows)
                Picker("Show", selection: $resultsFilter) {
                    ForEach(ResultsFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                .padding(.vertical, PlozzTheme.Spacing.xxSmall)
                if rows.contains(where: \.isScanHidden) {
                    Button {
                        coordinator.restoreAll(sourceID: sourceID)
                    } label: {
                        SettingsRowLabel(icon: "eye", title: "Restore Hidden Channels")
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-scan-restore-all")
                }
                if coordinator.canScan(sourceID: sourceID), !coordinator.isScanning,
                   selectedFilter == nil || matchingCount > 0 {
                    if checkedCount > 0 && uncheckedCount > 0 {
                        Button {
                            coordinator.start(sourceID: sourceID, onlyChannelIDs: selectedFilter?.channelIDs, resume: true)
                        } label: {
                            SettingsRowLabel(
                                icon: "play.circle",
                                title: "Resume scan",
                                trailing: {
                                    scanRemainingText(filterName: selectedFilter?.name, count: uncheckedCount)
                                        .settingsRowSecondary()
                                }
                            )
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    }
                    Button {
                        coordinator.start(sourceID: sourceID, onlyChannelIDs: selectedFilter?.channelIDs, resume: false)
                    } label: {
                        SettingsRowLabel(
                            icon: "arrow.clockwise",
                            title: checkedCount > 0 && uncheckedCount > 0 ? "Rescan all" : "Rescan channels",
                            trailing: {
                                if let selectedFilter {
                                    scanFilterCountText(filterName: selectedFilter.name, count: matchingCount)
                                        .settingsRowSecondary()
                                } else if matchingCount > 0 {
                                    Text(matchingCount, format: .number).settingsRowSecondary()
                                }
                            }
                        )
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                }
                LiveTVScanIssueContent(coordinator: coordinator)
            }
            if rows.isEmpty {
                SettingsSectionGroup { Text("No checks yet.") }
            } else if displayed.isEmpty {
                SettingsSectionGroup {
                    switch resultsFilter {
                    case .all: Text("No checks yet.")
                    case .certified4K: Text("No certified 4K channels yet.")
                    case .uncertified4K: Text("No uncertified 4K channels found.")
                    case .hidden: Text("No channels hidden by scanning.")
                    }
                }
            } else {
                LazyVStack(spacing: 16) {
                    ForEach(displayed) { row in
                        LiveTVScanResultRow(row: row) { coordinator.restore(channelID: row.id) }
                    }
                }
            }
        }
    }
}

private struct LiveTVScanProgressContent: View {
    @Environment(\.themePalette) private var palette
    let coordinator: LiveTVChannelScanCoordinator
    let progress: LiveTVChannelScanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
            HStack(alignment: .firstTextBaseline) {
                Text("Checking channels")
                    .font(SettingsRowMetrics.titleFont)
                Spacer()
                Text("\(progress.completed) of \(progress.total)")
                    .font(SettingsRowMetrics.descriptionFont)
                    .settingsRowSecondary()
            }
            ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total)))
                .tint(palette.accent)
                .accessibilityIdentifier("live-tv-scan-progress")
            if let name = progress.currentChannelName, !name.isEmpty {
                Text("Checking \(name)")
                    .font(SettingsRowMetrics.descriptionFont)
                    .settingsRowSecondary()
                    .lineLimit(1)
            }
            LiveTVScanMetricsStrip(
                reachable: progress.reachable,
                hidden: progress.unavailable,
                offlinePlaceholders: progress.offlinePlaceholders,
                uncertain: progress.uncertain,
                certified4K: progress.certified4K,
                uncertified4K: progress.uncertified4K,
                discoveredLabels: progress.orderedDiscoveredLabels
            )
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, PlozzTheme.Spacing.xSmall)
        Button {
            coordinator.cancel()
        } label: {
            SettingsRowLabel(icon: "xmark.circle", title: "Cancel scan")
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        .accessibilityIdentifier("live-tv-cancel-scan")
    }
}

private struct LiveTVScanMetricsStrip: View {
    @Environment(\.themePalette) private var palette
    let reachable: Int
    let hidden: Int
    let offlinePlaceholders: Int
    let uncertain: Int
    let certified4K: Int
    let uncertified4K: Int
    let discoveredLabels: [(label: LiveChannelResolutionLabel, count: Int)]

    var body: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
            HStack(spacing: PlozzTheme.Spacing.small) {
                LiveTVScanStatPill(title: "Live", count: reachable, tint: palette.accent)
                if hidden > 0 {
                    LiveTVScanStatPill(
                        title: offlinePlaceholders == hidden && offlinePlaceholders > 0 ? "Offline" : "Hidden",
                        count: hidden,
                        tint: .orange
                    )
                }
                if uncertain > 0 {
                    LiveTVScanStatPill(title: "Retry", count: uncertain, tint: .secondary)
                }
            }
            if certified4K > 0 || uncertified4K > 0 || !discoveredLabels.isEmpty {
                HStack(spacing: PlozzTheme.Spacing.small) {
                    if certified4K > 0 {
                        LiveTVScanStatPill(title: "Certified 4K", count: certified4K, tint: palette.accent)
                    }
                    if uncertified4K > 0 {
                        LiveTVScanStatPill(title: "Uncertified 4K", count: uncertified4K, tint: .orange)
                    }
                    ForEach(discoveredLabels.filter { !$0.label.isUltraHD }, id: \.label) { entry in
                        LiveTVScanStatPill(title: entry.label.text, count: entry.count, tint: .primary)
                    }
                }
            }
        }
    }
}

private struct LiveTVScanStatPill: View {
    let title: String
    let count: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: title)
                .font(.caption.weight(.semibold))
            Text("\(count)")
                .font(.caption.monospacedDigit().weight(.bold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

private struct LiveTVScanSummary: View {
    let rows: [LiveTVChannelScanRow]

    private var discoveredLabels: [(label: LiveChannelResolutionLabel, count: Int)] {
        let counts = rows.reduce(into: [LiveChannelResolutionLabel: Int]()) { acc, row in
            guard row.status == .reachable, let label = row.measuredLabel else { return }
            acc[label, default: 0] += 1
        }
        let order: [LiveChannelResolutionLabel] = [.ultraHD, .fullHD, .hd, .sd]
        return order.compactMap { label in
            guard let count = counts[label], count > 0 else { return nil }
            return (label, count)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
            LiveTVScanMetricsStrip(
                reachable: rows.filter { $0.status == .reachable }.count,
                hidden: rows.filter(\.isScanHidden).count,
                offlinePlaceholders: rows.filter { $0.reason == .offlinePlaceholder }.count,
                uncertain: rows.filter { $0.status == .uncertain }.count,
                certified4K: rows.filter { $0.certification == .certified4K }.count,
                uncertified4K: rows.filter { $0.certification == .uncertified4K }.count,
                discoveredLabels: discoveredLabels
            )
            Text("Checks reachability, actual stream resolution, bitrate, and offline placeholders.")
                .font(SettingsRowMetrics.descriptionFont)
                .settingsRowSecondary()
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, PlozzTheme.Spacing.xSmall)
    }
}

private struct LiveTVScanResultRow: View {
    @Environment(\.themePalette) private var palette
    let row: LiveTVChannelScanRow
    let restore: () -> Void

    private var technicalSummary: String? {
        var parts: [String] = []
        if let w = row.measuredWidth, let h = row.measuredHeight, w > 0, h > 0 {
            parts.append("\(w)×\(h)")
        }
        if let kbps = row.measuredBitrateKbps, kbps > 0 {
            parts.append(LiveTVScanFormatting.bitrate(kbps: kbps))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        SettingsSectionGroup {
            if row.isScanHidden {
                rowSummary
                Button(action: restore) {
                    SettingsRowLabel(icon: "eye", title: "Restore channel")
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .accessibilityIdentifier("live-tv-scan-restore-channel")
            } else {
                Button(action: {}) {
                    rowSummary
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            }
        }
    }

    private var rowSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: row.name)
                    .font(SettingsRowMetrics.titleFont)
                if row.certification == .certified4K {
                    badge(text: "Certified 4K", tint: palette.accent)
                } else if row.certification == .uncertified4K {
                    badge(text: "Uncertified 4K", tint: .orange)
                    if let label = row.measuredLabel {
                        badge(text: label.text, tint: .primary)
                    }
                } else if let label = row.measuredLabel {
                    badge(text: label.text, tint: .primary)
                }
            }
            if let technicalSummary {
                Text(verbatim: technicalSummary)
                    .font(SettingsRowMetrics.descriptionFont)
                    .settingsRowSecondary()
            }
            Text(row.reason.scanDescription)
                .font(SettingsRowMetrics.descriptionFont)
                .settingsRowSecondary()
            if let checkedAt = row.checkedAt {
                Text(checkedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption)
                    .settingsRowSecondary()
            }
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, PlozzTheme.Spacing.xxSmall)
    }

    private func badge(text: String, tint: Color) -> some View {
        Text(verbatim: text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(tint.opacity(0.16), in: Capsule())
    }
}

private enum LiveTVScanFormatting {
    static func bitrate(kbps: Int) -> String {
        if kbps >= 1_000 {
            let mbps = Double(kbps) / 1_000.0
            return String(format: "%.1f Mbps", mbps)
        }
        return "\(kbps) kbps"
    }
}

private struct LiveTVScanIssueContent: View {
    let coordinator: LiveTVChannelScanCoordinator

    var body: some View {
        if let issue = coordinator.issue {
            Label {
                Text(issue.scanDescription)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            if issue == .healthSaveFailed {
                Button("Retry saving") { coordinator.retrySaving() }
                    .buttonStyle(SettingsFormButtonStyle())
            }
        }
    }
}

private extension LiveTVChannelScanError {
    var scanDescription: LocalizedStringResource {
        switch self {
        case .ineligibleChannel, .sourceUnavailable, .invalidCatalog:
            "Refresh this source before scanning."
        case .healthLoadFailed:
            "Saved scan results couldn't be read. Refresh sources to retry."
        case .healthSaveFailed:
            "Latest scan results couldn't be saved."
        }
    }
}

private extension LiveTVChannelHealthReason {
    var scanDescription: LocalizedStringResource {
        switch self {
        case .mediaObserved: "Media reached."
        case .repeatedlyMissing: "Link unavailable on repeated checks."
        case .offlinePlaceholder: "Channel is serving an offline placeholder clip."
        case .authorizationRequired: "Check this source's sign-in or access."
        case .restricted: "Access is restricted in this region."
        case .timedOut: "Check timed out. Try again later."
        case .networkUnavailable: "Check your connection, then rescan."
        case .rateLimited: "Source is busy. Rescan later."
        case .serverFailure: "Source couldn't respond. Rescan later."
        case .staleManifest: "Stream playlist is out of date. Rescan later."
        case .expiredSegment: "Recent media expired. Rescan later."
        case .encryptedMedia: "Encrypted stream. Playback wasn't checked."
        case .unsupportedMedia: "Playback support wasn't checked."
        case .invalidManifest: "Stream response wasn't recognized."
        case .unsafeOrigin: "Stream address isn't allowed by its network policy."
        case .responseLimit, .requestLimit: "Check reached its safety limit."
        }
    }
}
#endif
