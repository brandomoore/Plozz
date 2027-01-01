#if canImport(SwiftUI)
import CoreModels
import CoreUI
import Observation
import SchedulesDirectService
import SwiftUI

public struct LiveTVSettingsView: View {
    private let store: any LiveTVViewSettingsStoring
    private let sourceManagement: ((AnyView) -> AnyView)?
    private let searchPage: SettingsSearchPage
    private let schedulesDirectNamespace: String?
    private let xtreamSources: () -> [LiveTVXtreamSource]
    private let profileID: String?
    @State private var settings: LiveTVViewSettings
    @State private var hiddenChannelsModel: LiveTVHiddenChannelsSettingsModel

    public init(
        store: any LiveTVViewSettingsStoring = LiveTVViewSettingsStore(),
        preferencesStore: any LiveTVPreferencesStoring = LiveTVPreferencesStore(),
        sourceManagement: ((AnyView) -> AnyView)? = nil, searchPage: SettingsSearchPage = .liveTV,
        schedulesDirectNamespace: String? = nil,
        profileID: String? = nil, xtreamSources: @escaping () -> [LiveTVXtreamSource] = { [] }
    ) {
        self.profileID = profileID
        self.xtreamSources = xtreamSources
        self.schedulesDirectNamespace = schedulesDirectNamespace
        self.store = store
        self.sourceManagement = sourceManagement
        self.searchPage = searchPage
        self._settings = State(initialValue: store.load())
        self._hiddenChannelsModel = State(
            initialValue: LiveTVHiddenChannelsSettingsModel(store: preferencesStore)
        )
    }

    public var body: some View {
        content
        .onAppear {
            hiddenChannelsModel.reload()
        }
        .onChange(of: settings) { _, settings in
            store.save(settings)
        }
    }

    @ViewBuilder private var content: some View {
        if searchPage == .liveTVGuide {
            GroupedSettingsPage(title: "Guide preferences") {
                LiveTVGuidePreferences(settings: $settings)
            }
        } else if searchPage == .liveTVVisibility {
            GroupedSettingsPage(title: "Channel visibility") {
                LiveTVChannelVisibilitySettings(settings: $settings, hiddenChannels: hiddenChannelsModel)
            }
        } else {
        GroupedSettingsPage(title: "Live TV") {
            let preferences = AnyView(LiveTVBrowsingSettingsSections(
                settings: $settings, hiddenChannels: hiddenChannelsModel,
                schedulesDirectNamespace: schedulesDirectNamespace,
                profileID: profileID, xtreamSources: xtreamSources
            ))
            if let sourceManagement {
                sourceManagement(preferences)
            } else {
                preferences
            }
        }
        .environment(\.liveTVHiddenChannelsRow, AnyView(LiveTVHiddenChannelsLink(hiddenChannels: hiddenChannelsModel)))
        }
    }
}

private struct LiveTVBrowsingSettingsSections: View {
    @Binding var settings: LiveTVViewSettings
    let hiddenChannels: LiveTVHiddenChannelsSettingsModel
    let schedulesDirectNamespace: String?
    let profileID: String?
    let xtreamSources: () -> [LiveTVXtreamSource]

    @Environment(\.liveTVGuideSourcesRow) private var guideSourcesRow

    private var schedulesDirectPage: AnyView? {
        guard RuntimeFeatureFlags.buildDefault.isEnabled(.schedulesDirect) else { return nil }
        return AnyView(SchedulesDirectSettingsView(service: .standard(namespace: schedulesDirectNamespace)))
    }

    private var showsSchedulesDirectInGuideSources: Bool {
        #if os(tvOS)
        guideSourcesRow != nil
        #else
        false
        #endif
    }

    var body: some View {
        #if os(tvOS)
        SettingsSectionGroup("Smart Guides") {
            channelFilterStyle
        }
        .sectionDescription(Text("Build guides for exactly what you want."))
        SettingsSectionGroup("Guide") {
            guideDisplay
            channelOrder
            combineDuplicates
            guideDensity
            LiveTVGuideRefreshRows(settings: $settings)
            if let guideSourcesRow {
                guideSourcesRow.environment(\.liveTVSchedulesDirectPage, schedulesDirectPage)
            }
        }
        .sectionDescription(Text("Duplicate channels are only combined when you have more than one TV provider."))
        SettingsSectionGroup("Guide wallpaper") {
            guideWallpaper
        }
        .sectionDescription(Text("Shown behind the guide only when nothing is playing. Rotate shows a new one each time you open the guide."))
        streamFormats
        SettingsDetailGroup(title: "Live previews", illustrated: true) {
            LiveTVPreviewStylePicker(selection: settings.previewStyle) { settings.choosePreviewStyle($0) }
        }
        .settingsSearchAnchor("live-auto-preview")
        #else
        SettingsSectionGroup("Guide & browsing") {
            SettingsMenuRow(
                title: "Live TV opens to",
                value: Text(settings.startsWithCategories ? LocalizedStringResource("Categories") : "Guide")
            ) {
                Picker("Live TV opens to", selection: $settings.startsWithCategories) {
                    Text("Categories").tag(true)
                    Text("Guide").tag(false)
                }
            }
            .accessibilityIdentifier("live-tv-start-view")
            .settingsSearchAnchor("live-start")
            channelOrder
            SettingsPageLink {
                GroupedSettingsPage(title: "Guide preferences") {
                    LiveTVGuidePreferences(settings: $settings)
                }
            } label: {
                SettingsDisclosureLabel { Label("Guide preferences", systemImage: "calendar") }
            }
            .settingsActionRow()
            .accessibilityIdentifier("live-tv-guide-preferences")
            .settingsSearchAnchor("guide-preferences")
            SettingsPageLink {
                GroupedSettingsPage(title: "Channel visibility") {
                    LiveTVChannelVisibilitySettings(settings: $settings, hiddenChannels: hiddenChannels)
                }
            } label: {
                SettingsDisclosureLabel { Label("Channel visibility", systemImage: "eye") }
            }
            .settingsActionRow()
            .accessibilityIdentifier("live-tv-channel-visibility")
            .settingsSearchAnchor("channel-visibility")
        }
        LiveTVChannelNameSettings(settings: $settings)
        #endif
        #if os(tvOS)
        if let schedulesDirectPage, !showsSchedulesDirectInGuideSources {
            SettingsSectionGroup("Guide Data") {
                SettingsPageLink {
                    schedulesDirectPage
                } label: {
                    SettingsDisclosureLabel { Label("Schedules Direct", systemImage: "calendar.badge.clock") }
                }
                .settingsActionRow()
                .accessibilityIdentifier("live-tv-schedules-direct")
                .settingsSearchAnchor("schedules-direct")
            }
        }
        #endif
        #if os(iOS)
        SettingsSectionGroup("Playback") {
            Toggle("Stop without Wi-Fi or Ethernet", isOn: $settings.wifiOnly).settingsSearchAnchor("live-network")
        } footer: {
            Text("Stops Live TV after detecting a change away from Wi-Fi or Ethernet. Brief cellular data use may occur during the change. Cellular playback is allowed when this setting is off.")
        }
        #endif
    }
}

private extension LiveTVBrowsingSettingsSections {
    #if os(tvOS)
    @ViewBuilder var streamFormats: some View {
        let sources = xtreamSources()
        if let profileID, !sources.isEmpty {
            SettingsSectionGroup("Playback") {
                ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                    if sources.count > 1 { Text(verbatim: source.name).settingsRowSecondary() }
                    XtreamLiveFormatRow(
                        sourceID: source.id,
                        preference: .init(accountID: source.id, profileID: profileID),
                        isAvailable: { xtreamSources().contains { $0.id == source.id } },
                        isSearchAnchor: index == 0
                    )
                    .id(source.id)
                }
            }
        }
    }
    #endif

    var channelOrder: some View {
        SettingsMenuRow(
            title: "Channel order",
            value: Text(settings.sortByName ? LocalizedStringResource("Name") : "Channel number")
        ) {
            Picker("Channel order", selection: $settings.sortByName) {
                Text("Channel number").tag(false)
                Text("Name").tag(true)
            }
        }
        .accessibilityIdentifier("live-tv-channel-order")
        .settingsSearchAnchor("channel-order")
    }

    #if os(tvOS)
    var combineDuplicates: some View {
        Toggle("Combine duplicate channels", isOn: $settings.deduplicateChannels)
            .accessibilityIdentifier("live-tv-combine-duplicates")
            .settingsSearchAnchor("combine-duplicates")
    }
    #endif

    #if os(tvOS)
    var guideWallpaper: some View {
        SettingsMenuRow(title: "Wallpaper when nothing is playing", value: Text(Self.label(settings.guideWallpaper))) {
            Picker("Wallpaper when nothing is playing", selection: $settings.guideWallpaper) {
                ForEach(LiveTVGuideWallpaperChoice.allCases, id: \.self) { Text(Self.label($0)).tag($0) }
            }
        }
        .accessibilityIdentifier("live-tv-guide-wallpaper")
        .settingsSearchAnchor("guide-wallpaper")
    }

    static func label(_ choice: LiveTVGuideWallpaperChoice) -> LocalizedStringResource {
        switch choice {
        case .rotate: "Rotate"
        case .always(.aurora): "Aurora"
        case .always(.tide): "Tide"
        case .always(.lagoon): "Lagoon"
        case .always(.twilight): "Twilight"
        case .always(.horizon): "Horizon"
        case .always(.mist): "Mist"
        }
    }
    #endif

    var channelFilterStyle: some View {
        SettingsMenuRow(
            title: "Filter channels by",
            value: Text(settings.channelFilterStyle == .providerGroups
                ? LocalizedStringResource("Provider Groups (Legacy)") : "Smart Guides")
        ) {
            Picker("Filter channels by", selection: $settings.channelFilterStyle) {
                Text("Smart Guides").tag(LiveTVChannelFilterStyle.favouriteFilters)
                Text("Provider Groups (Legacy)").tag(LiveTVChannelFilterStyle.providerGroups)
            }
        }
        .accessibilityIdentifier("live-tv-channel-filter-style")
        .settingsSearchAnchor("channel-filter-style")
    }

    var guideDisplay: some View {
        SettingsMenuRow(
            title: "Show channels as",
            value: Text(settings.guideDisplay == .channelList ? LocalizedStringResource("Channel List") : "Guide")
        ) {
            Picker("Show channels as", selection: $settings.guideDisplay) {
                Text("Guide").tag(LiveTVGuideDisplay.guide)
                Text("Channel List").tag(LiveTVGuideDisplay.channelList)
            }
        }
        .accessibilityIdentifier("live-tv-guide-display")
        .settingsSearchAnchor("guide-display")
    }

    var guideDensity: some View {
        SettingsMenuRow(
            title: "Guide density",
            value: Text(settings.guideDensity == .dense ? LocalizedStringResource("Dense") : "Normal")
        ) {
            Picker("Guide density", selection: $settings.guideDensity) {
                Text("Normal").tag(LiveTVGuideDensity.normal)
                Text("Dense").tag(LiveTVGuideDensity.dense)
            }
        }
        .accessibilityIdentifier("live-tv-guide-density")
        .settingsSearchAnchor("guide-density")
    }
}

private struct LiveTVGuideRefreshRows: View {
    @Binding var settings: LiveTVViewSettings

    var body: some View {
        SettingsMenuRow(title: "Refresh while open", value: Text(LiveTVGuidePreferences.label(settings.guideUpdateInterval))) {
            Picker("Refresh while open", selection: $settings.guideUpdateInterval) {
                ForEach(LiveTVGuideUpdateInterval.allCases, id: \.self) { Text(LiveTVGuidePreferences.label($0)).tag($0) }
            }
        }
        .accessibilityIdentifier("live-tv-guide-update")
        .settingsSearchAnchor("live-guide-update")
    }
}

private struct LiveTVGuidePreferences: View {
    @Binding var settings: LiveTVViewSettings
    var body: some View {
        #if !os(tvOS)
        SettingsSectionGroup {
            Toggle("Preview after watching", isOn: $settings.previewAfterWatching)
                .settingsSearchAnchor("live-preview-after")
            Toggle("Recently watched", isOn: $settings.showsRecentChannels).settingsSearchAnchor("live-recent")
        } footer: {
            Text("Preview after watching keeps the channel playing when you return to the guide. Recently watched shows your last watched channels at the top of the guide.")
        }
        #endif
        SettingsSectionGroup {
            LiveTVGuideRefreshRows(settings: $settings)
        } footer: {
            Text("Updates saved channel lists and guides while Plozz is open. When off, they still update when you use Live TV.")
        }
    }

    static func label(_ interval: LiveTVGuideUpdateInterval) -> LocalizedStringResource {
        switch interval {
        case .off: "Off"
        case .hourly: "Every hour"
        case .threeHours: "Every 3 hours"
        case .sixHours: "Every 6 hours"
        case .twelveHours: "Every 12 hours"
        case .daily: "Every 24 hours"
        }
    }
}

private struct LiveTVChannelVisibilitySettings: View {
    @Binding var settings: LiveTVViewSettings
    let hiddenChannels: LiveTVHiddenChannelsSettingsModel

    var body: some View {
        #if !os(tvOS)
        SettingsSectionGroup("Filters") {
            Toggle("Favorites only", isOn: $settings.favoritesOnly).settingsSearchAnchor("live-favorites-only")
            Toggle("With guide listings", isOn: $settings.guideOnly).settingsSearchAnchor("live-guide-only")
        }
        #endif
        SettingsSectionGroup {
            LiveTVHiddenChannelsLink(hiddenChannels: hiddenChannels)
        }
    }
}

#if !os(tvOS)
struct LiveTVChannelNameSettings: View {
    @Binding var settings: LiveTVViewSettings
    @Environment(\.liveTVChannelNamePreviewSamples) private var samples
    private let example = "## UK|NOW TV SPORT U H D 3840P ##"

    var body: some View {
        SettingsSectionGroup("Channel names") {
            Toggle("Clean channel names", isOn: $settings.cleanChannelNames)
                .accessibilityIdentifier("live-tv-clean-channel-names")
                .settingsSearchAnchor("live-clean-channel-names")
            VStack(alignment: .leading, spacing: 8) {
                Text(samples.isEmpty ? LocalizedStringResource("Example") : "Preview")
                    .font(.caption).settingsRowSecondary()
                ForEach(Array((samples.isEmpty ? [example] : samples).enumerated()), id: \.offset) { index, name in
                    Text(verbatim: settings.cleanChannelNames ? IPTVChannelName.cleaned(name) : name)
                        .lineLimit(1)
                        .accessibilityIdentifier(index == 0
                            ? "live-tv-channel-name-preview" : "live-tv-channel-name-preview-\(index)")
                }
            }
        } footer: {
            Text(
                "Cleans up extra symbols and spacing. Names you've edited stay the same.",
                comment: "IPTV channel-name formatting footer. User-renamed channels are not changed."
            )
        }
    }
}
#endif

private struct LiveTVHiddenChannelsLink: View {
    let hiddenChannels: LiveTVHiddenChannelsSettingsModel

    var body: some View {
        SettingsPageLink {
            GroupedSettingsPage(title: "Hidden Channels") {
                LiveTVHiddenChannelsListContent(model: hiddenChannels)
            }
            .onAppear { hiddenChannels.reload() }
        } label: {
            HiddenChannelsNavigationLabel(count: hiddenChannels.hiddenChannels.count)
        }
        .buttonStyle(SettingsFormButtonStyle())
        .accessibilityIdentifier("live-tv-hidden-channels")
    }
}

private struct HiddenChannelsNavigationLabel: View {
    let count: Int

    var body: some View {
        HStack(spacing: 16) {
            Label("Hidden Channels", systemImage: "eye.slash")
            Spacer()
            if count > 0 {
                Text(count, format: .number)
                    .settingsRowSecondary()
            }
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .settingsRowSecondary()
        }
    }
}

private struct LiveTVHiddenChannelsListContent: View {
    let model: LiveTVHiddenChannelsSettingsModel

    var body: some View {
        if model.isLoading && !model.hasLoadedPreferences {
            SettingsSectionGroup {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Loading hidden channels")
                }
            }
        } else if !model.hasLoadedPreferences {
            SettingsSectionGroup {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Hidden channels couldn't be loaded.", systemImage: "exclamationmark.triangle.fill")
                    Button("Retry") {
                        model.retry()
                    }
                    .plozzActionButton(role: .secondary)
                }
            }
        } else {
            if model.hasVisibilityRules {
                SettingsSectionGroup {
                    Text("Category and regional filtering is active. Review filtered channels in Live TV > Show Hidden Channels.")
                    Button("Reset category and region visibility") {
                        model.resetVisibility()
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                    .disabled(model.hasPendingChanges)
                }
            }
            if let issue = model.issue {
                LiveTVHiddenChannelsFailureSection(issue: issue) {
                    model.retry()
                }
            }

            if model.hiddenChannels.isEmpty {
                SettingsSectionGroup {
                    ContentUnavailableView(
                        model.hasVisibilityRules ? "No individually hidden channels" : "No hidden channels",
                        systemImage: "eye"
                    )
                }
            } else {
                SettingsSectionGroup {
                    ForEach(model.hiddenChannels) { channel in
                        HStack(spacing: 16) {
                            Text(channel.name)
                                .lineLimit(2)
                            Spacer()
                            Button("Restore") {
                                model.restoreChannel(id: channel.id)
                            }
                            .plozzActionButton(role: .secondary)
                            .accessibilityLabel("Restore \(channel.name)")
                            .disabled(model.hasPendingChanges)
                        }
                    }
                }

                if model.hiddenChannels.count > 1 {
                    SettingsSectionGroup {
                        Button("Restore all") {
                            model.restoreAllChannels()
                        }
                        .buttonStyle(SettingsFormButtonStyle())
                        .disabled(model.hasPendingChanges)
                    }
                }
            }
        }
    }
}

private struct LiveTVHiddenChannelsFailureSection: View {
    let issue: LiveTVHiddenChannelsSettingsModel.Issue
    let retry: () -> Void

    var body: some View {
        SettingsSectionGroup {
            VStack(alignment: .leading, spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                Button("Retry", action: retry)
                    .plozzActionButton(role: .secondary)
            }
        }
    }

    private var message: LocalizedStringResource {
        switch issue {
        case .loadFailed:
            "Hidden channels couldn't be refreshed."
        case .saveFailed:
            "That change couldn't be saved."
        }
    }
}

@MainActor
@Observable
final class LiveTVHiddenChannelsSettingsModel {
    enum Issue: Equatable {
        case loadFailed
        case saveFailed
    }

    private enum PendingMutation: Equatable {
        case restore(String)
        case restoreAll
        case resetVisibility
    }

    @ObservationIgnored
    private let store: any LiveTVPreferencesStoring
    private var preferences: LiveTVPreferences?
    @ObservationIgnored
    private var pendingMutation: PendingMutation?

    private(set) var isLoading = false
    private(set) var issue: Issue?

    var hiddenChannels: [LiveTVHiddenChannel] {
        preferences?.hiddenChannels ?? []
    }
    var hasVisibilityRules: Bool { preferences?.organization.hasVisibilityRules == true }

    var hasLoadedPreferences: Bool {
        preferences != nil
    }

    var hasPendingChanges: Bool {
        pendingMutation != nil
    }

    init(store: any LiveTVPreferencesStoring) {
        self.store = store
    }

    func reload() {
        if let pendingMutation {
            apply(pendingMutation)
            return
        }

        isLoading = true
        defer { isLoading = false }
        do {
            preferences = try store.load()
            issue = nil
        } catch {
            issue = .loadFailed
        }
    }

    func restoreChannel(id: String) {
        apply(.restore(id))
    }

    func restoreAllChannels() {
        apply(.restoreAll)
    }

    func resetVisibility() {
        apply(.resetVisibility)
    }

    func retry() {
        reload()
    }

    private func apply(_ mutation: PendingMutation) {
        pendingMutation = mutation
        let current: LiveTVPreferences
        do {
            current = try store.load()
        } catch {
            issue = .loadFailed
            return
        }

        var updated: LiveTVPreferences
        switch mutation {
        case let .restore(id):
            updated = current.restoringChannel(id: id)
        case .restoreAll:
            updated = current.restoringAllChannels()
        case .resetVisibility:
            updated = current
            updated.organization = current.organization.resettingVisibility()
        }

        guard updated != current else {
            preferences = current
            pendingMutation = nil
            issue = nil
            return
        }

        do {
            try store.save(updated)
            preferences = updated
            pendingMutation = nil
            issue = nil
        } catch {
            preferences = current
            issue = .saveFailed
        }
    }
}
#endif
