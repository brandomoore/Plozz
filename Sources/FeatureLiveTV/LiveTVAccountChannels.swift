#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVAvailableAccountControls: View {
    let choice: LiveTVServerChoice
    let model: LiveTVSourceManagementModel
    let canManage: @MainActor () -> Bool
    @State private var probe: LiveTVServerProbeModel
    @State private var attempt = 0
    @Environment(NavigationStyleSettingsModel.self) private var navigation: NavigationStyleSettingsModel?

    init(choice: LiveTVServerChoice, model: LiveTVSourceManagementModel,
         resolver: @escaping LiveTVServerProviderResolver, canManage: @escaping @MainActor () -> Bool) {
        self.choice = choice
        self.model = model
        self.canManage = canManage
        _probe = State(initialValue: LiveTVServerProbeModel(resolver: resolver))
    }

    var body: some View {
        Group {
            if probe.canAdd {
                SettingsSectionGroup("Live TV") {
                    Toggle(isOn: Binding(get: { false }, set: { enabled in
                        guard enabled, canManage() else { return }
                        model.perform {
                            try model.addServer(probe.checkedChoice())
                            navigation?.showsLiveTV = true
                        }
                    })) {
                        Label("Use this source", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
            } else if probe.isChecking {
                ProgressView("Checking Live TV")
            } else if let failure = probe.failure, failure != .unsupportedAPI {
                SettingsSectionGroup("Live TV") {
                    InlineErrorMessage(Text(failure.userDescription))
                    retryButton
                }
            } else if let availability = probe.availability, availability.status == .serviceUnavailable {
                SettingsSectionGroup("Live TV") {
                    LiveTVServerAvailabilitySummary(availability: availability)
                    retryButton
                }
            }
        }
        .task(id: attempt) {
            guard canManage() else { return }
            probe.beginCheck(choice)
            if let request = probe.pendingRequest { await probe.perform(request) }
        }
    }

    private var retryButton: some View {
        Button("Retry") { attempt &+= 1 }
            .plozzActionButton(role: .secondary)
    }
}

struct LiveTVAccountChannels: View {
    let catalog: LiveTVSourcesCatalog
    let accountID: String
    let sourceID: String
    let canManage: @MainActor () -> Bool
    @State private var query = ""
    @State private var refresh = 0
    @State private var listed = LiveTVLongSettingsList.step

    private var isAvailable: Bool {
        canManage() && catalog.isPresentationCurrent && catalog.imports.configuration.servers.contains {
            $0.id == sourceID && $0.accountID == accountID && $0.isEnabled
        }
    }

    var body: some View {
        LiveTVSettingsPage(title: "Channel list") {
            if isAvailable {
                let model = catalog.catalog
                let hidden = model.effectiveHiddenChannelIDs
                let references = catalog.imports.serverChannelReferences
                let channels = model.channels.filter {
                    references[$0.id]?.sourceID == sourceID && references[$0.id]?.accountID == accountID
                        && (query.isEmpty || $0.name.localizedStandardContains(query))
                }
                LiveTVOrganizationFailure(model: model)
                if let failure = status?.failure {
                    SettingsSectionGroup {
                        InlineErrorMessage(Text(failure.userDescription))
                        Button("Retry") { refresh &+= 1 }.plozzActionButton(role: .secondary)
                    }
                }
                SettingsSectionGroup {
                    TextField("Find a channel", text: $query).autocorrectionDisabled()
                }
                if channels.isEmpty {
                    if status?.phase == .loading || catalog.isLoading {
                        ProgressView("Loading channels")
                    } else {
                        ContentUnavailableView("No channels", systemImage: "tv")
                    }
                } else {
                    let shown = channels.prefix(listed)
                    LazyVStack(spacing: SettingsRowMetrics.formRowSpacing) {
                        ForEach(shown) { channel in
                            SettingsPageLink {
                                LiveTVChannelSettingsPage(
                                    model: model, channelID: channel.id,
                                    isAvailable: { isAvailable && catalog.isCurrent
                                        && catalog.imports.serverChannelReferences[channel.id] == references[channel.id] }
                                )
                            } label: {
                                let provider = model.providerName(of: channel.id)
                                SettingsRowLabel(icon: nil, title: Text(verbatim: channel.name), secondary: {
                                    if let provider, provider != channel.name { Text(verbatim: provider) }
                                }, trailing: {
                                    if hidden.contains(channel.id) { Text("Hidden").settingsRowSecondary() }
                                    LiveTVSourceChevron()
                                })
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .accessibilityIdentifier("live-tv-channel-\(channel.id)")
                            .task(id: channel.id == shown.last?.id) {
                                if channel.id == shown.last?.id { listed += LiveTVLongSettingsList.step }
                            }
                        }
                    }
                }
            } else {
                ContentUnavailableView("Source unavailable", systemImage: "lock")
            }
        }
        .task(id: refresh) {
            guard isAvailable, refresh > 0 || status?.phase == .idle else { return }
            await catalog.refresh(sourceID: sourceID)
        }
    }

    private var status: LiveTVServerSourceStatus? {
        catalog.imports.serverSources.first { $0.id == sourceID && $0.source.accountID == accountID }
    }
}

struct LiveTVChannelSettingsPage: View {
    let model: LiveTVModel
    let channelID: String
    let isAvailable: @MainActor () -> Bool
    @State private var name = ""
    @State private var failed = false

    var body: some View {
        let channel = model.channel(id: channelID)
        let provider = model.providerName(of: channelID)
        let isRenamed = model.metadataOverride(for: channelID)?.name != nil
        LiveTVSettingsPage(title: "Channel") {
            if let channel {
                SettingsSectionGroup("Name") {
                    TextField(provider ?? channel.name, text: $name)
                        .autocorrectionDisabled()
                        .onSubmit { rename(to: name) }
                        .accessibilityIdentifier("live-tv-channel-name")
                    Button { rename(to: name) } label: {
                        SettingsRowLabel(icon: "checkmark", title: "Save Name")
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .disabled(name == (model.metadataOverride(for: channelID)?.name ?? ""))
                    .accessibilityIdentifier("live-tv-channel-name-save")
                    if isRenamed {
                        Button { rename(to: nil) } label: {
                            SettingsRowLabel(icon: "arrow.counterclockwise", title: "Use the provider's name")
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        .accessibilityIdentifier("live-tv-channel-name-reset")
                    }
                } footer: {
                    if let provider { Text("From the provider: \(provider)") }
                }
                SettingsSectionGroup {
                    Toggle(isOn: Binding(
                        get: { !model.effectiveHiddenChannelIDs.contains(channelID) },
                        set: { setShown($0) }
                    )) {
                        Label("Show in guide", systemImage: "eye")
                    }
                    .disabled(model.scanHiddenChannelIDs.contains(channelID) || model.guideDiscontinuedChannelIDs.contains(channelID))
                    .accessibilityIdentifier("live-tv-channel-shown")
                } footer: {
                    Text("Hidden Channels are in Set Up My Channels.")
                }
                if failed {
                    SettingsSectionGroup { InlineErrorMessage(Text("That change couldn't be saved.")) }
                }
            } else {
                ContentUnavailableView("Channel unavailable", systemImage: "tv")
            }
        }
        .onAppear { name = model.metadataOverride(for: channelID)?.name ?? "" }
    }

    private func rename(to value: String?) {
        guard isAvailable() else { return }
        failed = !model.renameChannel(channelID, to: value)
        if !failed { name = model.metadataOverride(for: channelID)?.name ?? "" }
    }

    private func setShown(_ shown: Bool) {
        guard isAvailable() else { return }
        model.reloadPreferences()
        guard model.preferencesIssue == nil else { failed = true; return }
        let hidden = model.effectiveHiddenChannelIDs.contains(channelID)
        if shown, hidden { failed = !model.showChannel(channelID) }
        else if !shown, !hidden, let row = model.channel(id: channelID) { failed = !model.hideChannel(row) }
    }
}
#endif
