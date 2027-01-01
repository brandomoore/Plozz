#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

enum LiveTVSourcesRefresh {
    @MainActor
    static func run(sources: () -> Void, guides: (any SavedGuideRefreshControlling)?) {
        sources()
        if let guides, guides.isAvailable { guides.requestManualRefresh() }
    }
}

public struct LiveTVSourcesView: View {
    public enum Presentation: Equatable {
        case page, settingsPane, addSource, profileAccount(String), profilePlaylists

        public var isProfileSection: Bool {
            switch self {
            case .profileAccount, .profilePlaylists: true
            default: false
            }
        }

        public func supportsAccount(in choices: [LiveTVServerChoice]) -> Bool {
            guard case .profileAccount(let accountID) = self else { return true }
            return choices.contains { $0.id == accountID }
        }
    }

    @State private var model: LiveTVSourceManagementModel
    @State private var importedRemovalID: UUID?
    @State private var importedRemovalRequest = UUID()
    @State private var catalogReloadRevision = 0
    @State private var retryingSourceIDs: Set<String> = []
    private let presentation: Presentation
    private let imports: LiveTVImportModel?
    private let refresh: (@MainActor () -> Void)?
    private var refreshSource: (@MainActor (String) async throws -> Void)?
    private let serverChoices: [LiveTVServerChoice]
    private let serverProviderResolver: LiveTVServerProviderResolver?
    private let connectServer: (() -> Void)?
    private var connectIPTV: ((LiveTVPlaylistSource?, IPTVCredential.Mode) -> Void)?
    private let sourceFilterID: String?
    private let browseSource: ((String?) -> Void)?
    private let didConfigurePlaylist: () -> Void
    private let createChannel: (() -> Void)?
    private let scanChannels: (() -> Void)?
    private let scanCoordinator: LiveTVChannelScanCoordinator?
    private let didImportPlaylist: (String) -> Void
    private var catalog: LiveTVSourcesCatalog?
    private let refreshAfterMutation: Bool
    private let settingsPreferences: AnyView?
    private let automaticChannels: LiveTVAutomaticChannelsState?
    private let customChannelCount: Int
    private var playlistRecovery: LiveTVPlaylistAccountRecovery?
    private var isProfileAuthorized: @MainActor () -> Bool = { true }

    public init(
        store: any LiveTVSourcesStoring,
        imports: LiveTVImportModel? = nil,
        refresh: (@MainActor () -> Void)? = nil,
        presentation: Presentation = .page,
        serverChoices: [LiveTVServerChoice] = [],
        serverProviderResolver: LiveTVServerProviderResolver? = nil,
        connectServer: (() -> Void)? = nil,
        didConfigurePlaylist: @escaping () -> Void = {},
        createChannel: (() -> Void)? = nil,
        scanChannels: (() -> Void)? = nil,
        scanCoordinator: LiveTVChannelScanCoordinator? = nil,
        didImportPlaylist: @escaping (String) -> Void = { _ in },
        settingsPreferences: AnyView? = nil,
        automaticChannels: LiveTVAutomaticChannelsState? = nil,
        customChannelCount: Int = 0
    ) {
        _model = State(initialValue: LiveTVSourceManagementModel(store: store, canMutate: { false }))
        self.presentation = presentation
        self.imports = imports
        self.refresh = refresh
        self.serverChoices = serverChoices
        self.serverProviderResolver = serverProviderResolver
        self.connectServer = connectServer
        sourceFilterID = nil
        browseSource = nil
        self.didConfigurePlaylist = didConfigurePlaylist
        self.createChannel = createChannel
        self.scanChannels = scanChannels
        self.scanCoordinator = scanCoordinator
        self.didImportPlaylist = didImportPlaylist
        catalog = nil
        refreshAfterMutation = refresh != nil
        self.settingsPreferences = settingsPreferences
        self.automaticChannels = automaticChannels
        self.customChannelCount = customChannelCount
    }

    public init(
        store: any LiveTVSourcesStoring,
        catalog: LiveTVSourcesCatalog,
        presentation: Presentation = .page,
        playlistRecovery: LiveTVPlaylistAccountRecovery? = nil,
        serverChoices: [LiveTVServerChoice] = [],
        serverProviderResolver: LiveTVServerProviderResolver? = nil,
        connectServer: (() -> Void)? = nil,
        didConfigurePlaylist: @escaping () -> Void = {},
        createChannel: (() -> Void)? = nil,
        scanChannels: (() -> Void)? = nil,
        scanCoordinator: LiveTVChannelScanCoordinator? = nil,
        didImportPlaylist: @escaping (String) -> Void = { _ in },
        settingsPreferences: AnyView? = nil,
        automaticChannels: LiveTVAutomaticChannelsState? = nil,
        customChannelCount: Int = 0
    ) {
        self.init(
            store: store, imports: catalog.imports, refresh: catalog.requestRefresh,
            presentation: presentation, serverChoices: serverChoices,
            serverProviderResolver: serverProviderResolver, connectServer: connectServer,
            didConfigurePlaylist: didConfigurePlaylist, createChannel: createChannel,
            scanChannels: scanChannels, scanCoordinator: scanCoordinator,
            didImportPlaylist: didImportPlaylist,
            settingsPreferences: settingsPreferences, automaticChannels: automaticChannels,
            customChannelCount: customChannelCount
        )
        self.catalog = catalog
        self.playlistRecovery = playlistRecovery
        isProfileAuthorized = { catalog.isPresentationCurrent }
        refreshSource = { await catalog.refresh(sourceID: $0) }
    }

    init(
        model: LiveTVSourceManagementModel,
        imports: LiveTVImportModel,
        refresh: @escaping @MainActor () -> Void,
        refreshSource: (@MainActor (String) async throws -> Void)? = nil,
        presentation: Presentation = .page,
        serverChoices: [LiveTVServerChoice] = [],
        serverProviderResolver: LiveTVServerProviderResolver? = nil,
        connectServer: (() -> Void)? = nil,
        connectIPTV: ((LiveTVPlaylistSource?, IPTVCredential.Mode) -> Void)? = nil,
        sourceFilterID: String? = nil,
        browseSource: ((String?) -> Void)? = nil,
        isProfileAuthorized: @escaping @MainActor () -> Bool = { true },
        didConfigurePlaylist: @escaping () -> Void = {},
        createChannel: (() -> Void)? = nil,
        scanChannels: (() -> Void)? = nil,
        scanCoordinator: LiveTVChannelScanCoordinator? = nil,
        didImportPlaylist: @escaping (String) -> Void = { _ in },
        settingsPreferences: AnyView? = nil,
        automaticChannels: LiveTVAutomaticChannelsState? = nil,
        customChannelCount: Int = 0
    ) {
        _model = State(initialValue: model)
        self.presentation = presentation
        self.imports = imports
        self.refresh = refresh
        self.refreshSource = refreshSource
        self.serverChoices = serverChoices
        self.serverProviderResolver = serverProviderResolver
        self.connectServer = connectServer
        self.connectIPTV = connectIPTV
        self.sourceFilterID = sourceFilterID
        self.browseSource = browseSource
        self.isProfileAuthorized = isProfileAuthorized
        self.didConfigurePlaylist = didConfigurePlaylist
        self.createChannel = createChannel
        self.scanChannels = scanChannels
        self.scanCoordinator = scanCoordinator
        self.didImportPlaylist = didImportPlaylist
        catalog = nil
        refreshAfterMutation = false
        self.settingsPreferences = settingsPreferences
        self.automaticChannels = automaticChannels
        self.customChannelCount = customChannelCount
    }

    private var shouldPresent: Bool {
        switch presentation {
        case .profilePlaylists:
            !model.hasLoaded || !model.configuration.playlists.isEmpty
                || playlistRecovery?.eligible(model.configuration).isEmpty == false
        default: presentation.supportsAccount(in: serverChoices)
        }
    }

    private var gatedContent: some View {
        LiveTVSourceAccessGate(
            model: model,
            unrestrictedContent: presentation.isProfileSection ? AnyView(EmptyView()) : settingsPreferences,
            isProfileAuthorized: isProfileAuthorized
        ) { canManage in
            let content = LiveTVSourcesContent(
                model: model, presentation: presentation, catalog: catalog, playlistRecovery: playlistRecovery,
                imports: catalog?.isPresentationCurrent == false ? nil : imports, refresh: refresh,
                retrySource: sourceRetry(while: canManage), retryingSourceIDs: retryingSourceIDs,
                serverChoices: serverChoices, serverProviderResolver: serverProviderResolver,
                connectServer: connectServer, sourceFilterID: sourceFilterID,
                browseSource: browseSource, didConfigurePlaylist: didConfigurePlaylist,
                commitRemoval: remove,
                createChannel: createChannel,
                scanChannels: scanChannels, scanCoordinator: scanCoordinator,
                didImportPlaylist: didImportPlaylist, connectIPTV: connectIPTV,
                settingsPreferences: settingsPreferences, automaticChannels: automaticChannels,
                customChannelCount: customChannelCount, canManage: canManage
            )
            if presentation == .settingsPane || presentation.isProfileSection {
                VStack(alignment: .leading, spacing: 24) {
                    if showsCatalogStatus {
                        catalogStatus
                    }
                    if canManage() || model.loadIssue != nil {
                        content
                    } else if catalog?.issue == nil {
                        ProgressView("Loading sources")
                    }
                }
            } else {
                LiveTVSettingsPage(title: presentation == .addSource ? SettingsCopy.addTVSource : SettingsCopy.tvSources) {
                    catalogStatus
                    if canManage() || model.loadIssue != nil {
                        content
                    } else {
                        ContentUnavailableView("Source unavailable", systemImage: "lock")
                    }
                }
            }
        }
    }

    public var body: some View {
        Group {
            if shouldPresent { gatedContent }
        }
        .toggleStyle(SettingsSwitchToggleStyle(flushLeading: false))
        .task(id: catalogReloadRevision) {
            model.reload()
            if model.hasLoaded {
                if catalogReloadRevision == 0 { await catalog?.restore() }
                else { await catalog?.refresh() }
            }
        }
        .onChange(of: model.mutationRevision) { _, _ in
            if refreshAfterMutation { refresh?() }
        }
        .onChange(of: model.configuration, initial: true) { _, _ in recordSourceScreen() }
        .onChange(of: [model.hasLoaded, model.loadIssue != nil]) { _, _ in recordSourceScreen() }
        .onChange(of: catalog?.imports.configuration) { _, _ in
            model.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVSourceApprovalsDidChange)) { notification in
            guard let catalog, notification.object as? String == catalog.profileID else { return }
            catalog.invalidate()
            catalogReloadRevision &+= 1
        }
        .task(id: importedRemovalRequest) {
            guard let importedRemovalID, let imports else { return }
            do {
                try await imports.removeImportedPlaylistFile(id: importedRemovalID)
                guard self.importedRemovalID == importedRemovalID, !Task.isCancelled else { return }
                self.importedRemovalID = nil
            } catch {
                guard self.importedRemovalID == importedRemovalID, !Task.isCancelled else { return }
                model.mutationIssue = .importedFileRemoval
            }
        }
        .alert("Source changes couldn't be saved", isPresented: Binding(
            get: { model.mutationIssue != nil },
            set: { if !$0 { model.mutationIssue = nil } }
        )) {
            if model.mutationIssue == .importedFileRemoval {
                Button("Retry") {
                    model.mutationIssue = nil
                    importedRemovalRequest = UUID()
                }
            }
            Button("OK", role: .cancel) { model.mutationIssue = nil }
        } message: {
            if let issue = model.mutationIssue { Text(issue.message) }
        }
    }

    private func recordSourceScreen() {
        var identities: [LiveTVSourceDiagnostics.Identity: String] = [:]
        identities[.profile] = catalog?.profileID
        LiveTVSourceDiagnostics.shared.record(
            .sourcesScreen, identities: identities,
            counts: [
                .playlists: model.configuration.playlists.count, .servers: model.configuration.servers.count,
                .choices: serverChoices.count
            ],
            flags: [
                .present: model.hasLoaded, .failed: model.loadIssue != nil,
                .hasSnapshot: catalog != nil, .current: catalog?.isPresentationCurrent ?? true
            ]
        )
    }

    private func sourceRetry(
        while canManage: @escaping @MainActor () -> Bool
    ) -> (@MainActor (String) async throws -> Void)? {
        guard let refreshSource else { return nil }
        return { sourceID in
            guard canManage() else { throw LiveTVSourceManagementModel.MutationError.accessDenied }
            retryingSourceIDs.insert(sourceID)
            defer { retryingSourceIDs.remove(sourceID) }
            try await refreshSource(sourceID)
        }
    }

    private var showsCatalogStatus: Bool {
        guard presentation.isProfileSection else { return true }
        guard let issue = catalog?.issue else { return false }
        if case .enrollment = issue { return false }
        return true
    }

    private func remove(_ source: LiveTVPlaylistSource) -> Bool {
        let revision = model.mutationRevision
        model.removePlaylist(source.id)
        if revision != model.mutationRevision, imports != nil, let id = source.importedPlaylistID {
            importedRemovalID = id
            importedRemovalRequest = UUID()
        }
        return revision != model.mutationRevision
    }

    @ViewBuilder
    private var catalogStatus: some View {
        let issue = catalog?.issue
        let message = issue != nil && issue != .catalog
            ? issue?.message : imports?.unattributedFailure?.userDescription ?? issue?.message
        if let message, model.loadIssue == nil {
            SettingsSectionGroup {
                VStack(alignment: .leading, spacing: 12) {
                    InlineErrorMessage(Text(message))
                    if let refresh {
                        Button("Retry", action: refresh)
                        .plozzActionButton(role: .secondary)
                        .disabled(imports?.isLoading == true || catalog?.isLoading == true)
                        .accessibilityIdentifier("live-tv-page-error-retry")
                    }
                }
                .accessibilityElement(children: .contain)
            }
            .accessibilityIdentifier("live-tv-page-error")
        } else if catalog?.isRefreshing == true, retryingSourceIDs.isEmpty {
            ProgressView("Loading channels and guide")
        }
    }
}

private struct LiveTVSourcesContent: View {
    @Environment(\.savedGuideRefresh) private var guideRefresh
    @Environment(\.managedProviderSetupRouter) private var providerSetupRouter
    @Environment(ProfilesModel.self) private var profiles: ProfilesModel?
    @Environment(LiveTVExtraGuidesModel.self) private var extraGuides: LiveTVExtraGuidesModel?
    let model: LiveTVSourceManagementModel
    let presentation: LiveTVSourcesView.Presentation
    let catalog: LiveTVSourcesCatalog?
    let playlistRecovery: LiveTVPlaylistAccountRecovery?
    private var isAddingSource: Bool { presentation == .addSource }
    let imports: LiveTVImportModel?
    let refresh: (@MainActor () -> Void)?
    let retrySource: (@MainActor (String) async throws -> Void)?
    let retryingSourceIDs: Set<String>
    let serverChoices: [LiveTVServerChoice]
    let serverProviderResolver: LiveTVServerProviderResolver?
    let connectServer: (() -> Void)?
    let sourceFilterID: String?
    let browseSource: ((String?) -> Void)?
    let didConfigurePlaylist: () -> Void
    let commitRemoval: (LiveTVPlaylistSource) -> Bool
    let createChannel: (() -> Void)?
    let scanChannels: (() -> Void)?
    let scanCoordinator: LiveTVChannelScanCoordinator?
    let didImportPlaylist: (String) -> Void
    var connectIPTV: ((LiveTVPlaylistSource?, IPTVCredential.Mode) -> Void)? = nil
    let settingsPreferences: AnyView?
    let automaticChannels: LiveTVAutomaticChannelsState?
    let customChannelCount: Int
    let canManage: @MainActor () -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let issue = model.loadIssue {
                SettingsSectionGroup {
                    InlineErrorMessage(Text(issue.message))
                    Button {
                        model.reload()
                    } label: {
                        LiveTVSetupActionLabel(title: "Retry", symbol: "arrow.clockwise")
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                }
            } else if !model.hasLoaded {
                ProgressView("Loading sources")
            } else if case .profileAccount(let accountID) = presentation {
                if let choice = serverChoices.first(where: { $0.id == accountID }) {
                    if let source = model.configuration.servers.first(where: { $0.accountID == accountID }) {
                        LiveTVProfileAccountControls(
                            model: model, source: source, imports: imports, catalog: catalog,
                            retry: retrySource, canManage: canManage
                        )
                        .id(source.id)
                    } else if let serverProviderResolver {
                        LiveTVAvailableAccountControls(
                            choice: choice, model: model, resolver: serverProviderResolver, canManage: canManage
                        )
                        .id(accountID)
                    }
                }
            } else if presentation == .profilePlaylists {
                if !model.configuration.playlists.isEmpty {
                    SettingsSectionGroup("Playlists") {
                        LiveTVBoundedSourceRows {
                            ForEach(model.configuration.playlists) { source in sourceRow(.playlist(source)) }
                        }
                    }
                }
                if let playlistRecovery, let profileID = catalog?.profileID {
                    let eligible = playlistRecovery.eligible(model.configuration)
                    let sources = model.configuration.servers.filter { eligible.contains($0.accountID) }
                    if !sources.isEmpty {
                        SettingsSectionGroup("Restore playlists") {
                            ForEach(sources) { source in
                                Button {
                                    guard canManage() else { return }
                                    model.restorePlaylistAccount(source, for: profileID, using: playlistRecovery)
                                } label: {
                                    SettingsRowLabel(
                                        icon: "arrow.counterclockwise",
                                        title: Text(verbatim: profiles?.activeProfile.sourceNames?[source.accountID] ?? source.name),
                                        trailing: { Text("Restore") }
                                    )
                                }
                                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                                .accessibilityIdentifier("live-tv-restore-playlist-\(source.id)")
                            }
                        }
                    }
                }
            } else if isAddingSource {
                setupActions
            } else {
                if settingsPreferences != nil {
                    if let settingsPreferences, !presentation.isProfileSection {
                        settingsPreferences.environment(\.liveTVGuideSourcesRow, AnyView(
                            LiveTVGuideSourcesLink(
                                sources: guideSourceAccounts, extraGuides: extraGuides,
                                imports: imports, canManage: canManage
                            )
                        ))
                    }
                    LiveTVSettingsSourceList(sources: configuredSources) { source in
                        sourceRow(source)
                    } setup: {
                        LiveTVSettingsPage(title: SettingsCopy.addTVSource) { setupActions }
                    }
                    if !presentation.isProfileSection, let automaticChannels, let createChannel {
                        LiveTVAutomaticChannelsOverview(
                            state: automaticChannels, customChannelCount: customChannelCount,
                            canManage: canManage, manage: createChannel
                        )
                    }
                } else {
                    if !configuredSources.isEmpty {
                        SettingsSectionGroup("Your sources") { sourceRows }
                    }
                    setupActions
                }
            }
            if model.hasLoaded, !isAddingSource, !presentation.isProfileSection {
                let hasScannableSource = !model.configuration.playlists.isEmpty
                    || !(scanCoordinator?.sourceIDs.isEmpty ?? true)
                    || model.configuration.servers.contains { server in
                        serverProviderResolver?(server.accountID)?.provider.supportsLiveTVChannelScanning == true
                    }
                if browseSource != nil || (settingsPreferences == nil && createChannel != nil)
                    || (refresh != nil && !configuredSources.isEmpty)
                    || (scanChannels != nil && hasScannableSource)
                    || showsCoverageInTools
                {
                    SettingsSectionGroup(settingsPreferences == nil ? nil : "Tools") {
                        if let refresh, !configuredSources.isEmpty {
                            Button {
                                LiveTVSourcesRefresh.run(sources: refresh, guides: guideRefresh)
                            } label: {
                                LiveTVSetupActionLabel(title: "Refresh sources", symbol: "arrow.clockwise")
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .disabled(imports?.isLoading == true)
                            .accessibilityIdentifier("live-tv-refresh-sources")
                            if imports?.isLoading == true, retryingSourceIDs.isEmpty {
                                ProgressView("Refreshing sources")
                            }
                        }
                        if settingsPreferences == nil, let createChannel {
                            Button(action: createChannel) {
                                SettingsRowLabel(
                                    icon: "sparkles.tv", title: "Plozz channels",
                                    trailing: { LiveTVSourceChevron() }
                                )
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .accessibilityHint("Manage your automatic lineup and optional custom channels.")
                            .accessibilityIdentifier("live-tv-manage-library-channels")
                        }
                        if let scanChannels, hasScannableSource {
                            Button(action: scanChannels) {
                                SettingsRowLabel(
                                    icon: "checkmark.circle", title: "Check channel availability",
                                    trailing: { LiveTVSourceChevron() }
                                )
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .accessibilityIdentifier("live-tv-check-channel-availability")
                        }
                        if browseSource != nil {
                            SettingsPageLink {
                                LiveTVSourceFilterList(
                                    configuration: browseConfiguration,
                                    sourceFilterID: sourceFilterID, browseSource: browseSource
                                )
                            } label: {
                                SettingsRowLabel(
                                    icon: "line.3.horizontal.decrease", title: "Browse channels from",
                                    trailing: {
                                        if let name = selectedSourceName {
                                            Text(name).settingsRowSecondary()
                                        } else {
                                            Text("All sources").settingsRowSecondary()
                                        }
                                    })
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        }
                        if let imports, showsCoverageInTools {
                            SettingsPageLink {
                                LiveTVSettingsPage(title: "Guide coverage") {
                                    LiveTVGuideOverview(imports: imports)
                                }
                            } label: {
                                SettingsRowLabel(
                                    icon: "calendar", title: "Guide coverage",
                                    trailing: {
                                        LiveTVSourceChevron()
                                    })
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        }
                    }
                }
            }
        }
    }

    private var sourceRows: some View {
        ForEach(configuredSources) { source in sourceRow(source) }
    }

    private var showsCoverageInTools: Bool {
        if settingsPreferences != nil { return false }
        return (imports?.retainedProgramCount ?? 0) > 0
    }

    private var guideSourceAccounts: [LiveTVServerSource] {
        model.configuration.presented(for: serverChoices, names: profiles?.activeProfile.sourceNames).servers
            .filter { $0.isEnabled && extraGuides?.entries(accountID: $0.accountID) != nil }
    }

    private var configuredSources: [LiveTVConfiguredSourceItem] {
        model.configuration.playlists.map(LiveTVConfiguredSourceItem.playlist)
            + model.configuration.presented(for: serverChoices, names: profiles?.activeProfile.sourceNames)
                .servers.map(LiveTVConfiguredSourceItem.server)
    }

    private var browseConfiguration: LiveTVSourcesConfiguration {
        (imports?.configuration ?? .empty).presented(for: serverChoices, names: profiles?.activeProfile.sourceNames)
    }

    private func sourceRow(_ source: LiveTVConfiguredSourceItem) -> some View {
        LiveTVConfiguredSourceRow(
            source: source, model: model, imports: imports, refresh: refresh,
            retrySource: retrySource, retryingSourceIDs: retryingSourceIDs,
            didConfigurePlaylist: didConfigurePlaylist, commitRemoval: commitRemoval,
            scanCoordinator: scanCoordinator, connectIPTV: connectIPTV,
            showsKind: settingsPreferences != nil || presentation == .profilePlaylists,
            serverChoices: serverChoices, canManage: canManage
        )
    }

    private enum LiveTVConfiguredSourceItem: Identifiable {
        case playlist(LiveTVPlaylistSource)
        case server(LiveTVServerSource)

        var id: String {
            switch self {
            case .playlist(let source): "playlist:\(source.id)"
            case .server(let source): "server:\(source.id)"
            }
        }
    }

    private struct LiveTVConfiguredSourceRow: View {
        @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?
        let source: LiveTVConfiguredSourceItem
        let model: LiveTVSourceManagementModel
        let imports: LiveTVImportModel?
        let refresh: (@MainActor () -> Void)?
        let retrySource: (@MainActor (String) async throws -> Void)?
        let retryingSourceIDs: Set<String>
        let didConfigurePlaylist: () -> Void
        let commitRemoval: (LiveTVPlaylistSource) -> Bool
        let scanCoordinator: LiveTVChannelScanCoordinator?
        let connectIPTV: ((LiveTVPlaylistSource?, IPTVCredential.Mode) -> Void)?
        let showsKind: Bool
        let serverChoices: [LiveTVServerChoice]
        let canManage: @MainActor () -> Bool
        @Environment(\.profileSourceDestination) private var profileSourceDestination

        var body: some View {
            switch source {
            case .playlist(let source):
                VStack(alignment: .leading, spacing: 12) {
                    SettingsPageLink {
                        if canManage() {
                            LiveTVPlaylistSourceDetails(
                                model: model, imports: imports, sourceID: source.id,
                                didConfigurePlaylist: didConfigurePlaylist, refresh: refresh,
                                scanCoordinator: scanCoordinator,
                                removeSource: commitRemoval, connectIPTV: connectIPTV,
                                retrySource: retrySource
                            )
                        } else {
                            ContentUnavailableView("Source unavailable", systemImage: "lock")
                        }
                    } label: {
                        LiveTVPlaylistSourceRow(
                            source: source,
                            status: imports?.playlistSources.first { $0.id == source.id },
                            isRetrying: retryingSourceIDs.contains(source.id), showsKind: showsKind
                        )
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-source-details-\(source.id)")
                    if source.isEnabled, let imports {
                        LiveTVSourceErrors(imports: imports, sourceID: source.id, retry: retrySource)
                    }
                }
                .accessibilityElement(children: .contain)
            case .server(let source):
                VStack(alignment: .leading, spacing: 12) {
                    SettingsPageLink {
                        if canManage(), let profileSourceDestination {
                            profileSourceDestination(source.accountID, canManage)
                        } else {
                            ContentUnavailableView("Source unavailable", systemImage: "lock")
                        }
                    } label: {
                        let icon = LiveTVSourceProviderIcon(
                            source: serverChoices.first { $0.id == source.accountID }?.kind
                        )
                        let status = imports?.serverSources.first { $0.id == source.id }
                        SettingsRowLabel(
                            title: Text(verbatim: source.name),
                            contentInsets: liveTVSourceRowInsets,
                            icon: { icon.accessibilityHidden(true) },
                            secondary: {
                                HStack(spacing: 6) {
                                    if showsKind {
                                        if let provider = icon.provider {
                                            Text(verbatim: provider.displayName)
                                        } else {
                                            Text("Media server")
                                        }
                                    }
                                    if !retryingSourceIDs.contains(source.id) {
                                        if showsKind, !source.isEnabled || status != nil {
                                            Text(verbatim: "·")
                                        }
                                        LiveTVServerSourceState(
                                            source: source, status: status, showsFallbackKind: !showsKind
                                        )
                                    }
                                }
                                .font(SettingsRowMetrics.descriptionFont)
                                .settingsRowSecondary()
                            },
                            trailing: { LiveTVSourceChevron() }
                        )
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .disabled(profileSourceDestination == nil)
                    .accessibilityIdentifier("live-tv-source-details-\(source.id)")
                    if source.isEnabled, let preparation = guidePreparation?.statuses[source.accountID] {
                        LiveTVGuidePreparationStatus(status: preparation)
                            .font(SettingsRowMetrics.descriptionFont)
                            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                    }
                    if source.isEnabled, let imports {
                        LiveTVSourceErrors(imports: imports, sourceID: source.id, retry: retrySource)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var setupActions: some View {
        SettingsSectionGroup(isAddingSource ? nil : SettingsCopy.addTVSource) {
            if connectIPTV != nil || providerSetupRouter != nil {
                Button {
                    if let connectIPTV { connectIPTV(nil, .playlist) }
                    else { providerSetupRouter?.connectIPTV() }
                } label: {
                    LiveTVSetupActionLabel(title: "IPTV provider", symbol: "antenna.radiowaves.left.and.right")
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .accessibilityIdentifier("live-tv-add-playlist")
            } else {
                SettingsPageLink {
                    LiveTVPlaylistEditor { input in
                        let previousIDs = Set(model.configuration.playlists.map(\.id))
                        try model.savePlaylist(input: input)
                        didConfigurePlaylist()
                        if let added = model.configuration.playlists.first(where: { !previousIDs.contains($0.id) }) {
                            didImportPlaylist(added.id)
                        }
                    }
                } label: {
                    LiveTVSetupActionLabel(
                        title: "IPTV playlist", symbol: "list.bullet.rectangle"
                    )
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .accessibilityIdentifier("live-tv-add-playlist")
            }
            SettingsPageLink {
                LiveTVServerSetupView(
                    sources: model, choices: serverChoices,
                    resolver: serverProviderResolver, connectServer: connectServer
                )
            } label: {
                LiveTVSetupActionLabel(
                    title: "Media server", symbol: "server.rack"
                )
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            .accessibilityIdentifier("live-tv-add-server")
        }
    }

    private var selectedSourceName: String? {
        browseConfiguration.playlists.first { $0.id == sourceFilterID && $0.isEnabled }?.name
            ?? browseConfiguration.servers.first { $0.id == sourceFilterID && $0.isEnabled }?.name
    }
}

private struct LiveTVSourceFilterList: View {
    let configuration: LiveTVSourcesConfiguration
    let sourceFilterID: String?
    let browseSource: ((String?) -> Void)?

    var body: some View {
        if let browseSource {
            LiveTVSettingsPage(title: "Browse sources") {
                SettingsSectionGroup {
                    Button {
                        browseSource(nil)
                    } label: {
                        SettingsRowLabel(icon: nil, title: "All sources", trailing: {
                            if sourceFilterID == nil { SettingsSelectionIndicator() }
                        })
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityAddTraits(sourceFilterID == nil ? .isSelected : [])
                    ForEach(configuration.playlists.filter(\.isEnabled)) { source in
                        Button {
                            browseSource(source.id)
                        } label: {
                            SettingsRowLabel(icon: nil, title: Text(source.name), trailing: {
                                if sourceFilterID == source.id { SettingsSelectionIndicator() }
                            })
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        .accessibilityAddTraits(sourceFilterID == source.id ? .isSelected : [])
                    }
                    ForEach(configuration.servers.filter(\.isEnabled)) { source in
                        Button {
                            browseSource(source.id)
                        } label: {
                            SettingsRowLabel(icon: nil, title: Text(source.name), trailing: {
                                if sourceFilterID == source.id { SettingsSelectionIndicator() }
                            })
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        .accessibilityAddTraits(sourceFilterID == source.id ? .isSelected : [])
                    }
                }
            }
        }
    }
}

private struct LiveTVGuideSourcesLink: View {
    let sources: [LiveTVServerSource]
    let extraGuides: LiveTVExtraGuidesModel?
    let imports: LiveTVImportModel?
    let canManage: @MainActor () -> Bool
    @Environment(\.liveTVSchedulesDirectPage) private var schedulesDirectPage

    var body: some View {
        if !sources.isEmpty || (imports?.retainedProgramCount ?? 0) > 0 || schedulesDirectPage != nil {
            let schedulesDirectPage = schedulesDirectPage
            SettingsPageLink {
                LiveTVSettingsPage(title: "Guide sources") {
                    let xmltvSources = extraGuides == nil ? [] : sources
                    if !xmltvSources.isEmpty || schedulesDirectPage != nil {
                        SettingsSectionGroup("Add a guide") {
                            if let extraGuides {
                                ForEach(xmltvSources) { source in
                                    SettingsPageLink {
                                        if canManage() {
                                            LiveTVExtraGuidesPage(
                                                model: extraGuides, accountID: source.accountID,
                                                sourceName: source.name, canManage: canManage
                                            )
                                        } else {
                                            ContentUnavailableView("Source unavailable", systemImage: "lock")
                                        }
                                    } label: {
                                        SettingsRowLabel(icon: "calendar.badge.plus", title: "XMLTV guide", secondary: {
                                            if xmltvSources.count > 1 { Text(verbatim: source.name) }
                                        }, trailing: {
                                            Text("\(extraGuides.entries(accountID: source.accountID)?.count ?? 0)").settingsRowSecondary()
                                            LiveTVSourceChevron()
                                        })
                                    }
                                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                                    .accessibilityIdentifier("live-tv-guide-sources-extra-\(source.id)")
                                }
                            }
                            if let schedulesDirectPage {
                                SettingsPageLink {
                                    schedulesDirectPage
                                } label: {
                                    SettingsRowLabel(icon: "calendar.badge.clock", title: "Schedules Direct", trailing: {
                                        LiveTVSourceChevron()
                                    })
                                }
                                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                                .accessibilityIdentifier("live-tv-schedules-direct")
                            }
                        }
                        .sectionDescription(Text("Listings for channels your provider's guide misses."))
                    }
                    if let imports, imports.retainedProgramCount > 0 {
                        SettingsSectionGroup("Guide Data") {
                            SettingsPageLink {
                                LiveTVSettingsPage(title: "Guide coverage") { LiveTVGuideOverview(imports: imports) }
                            } label: {
                                SettingsRowLabel(icon: "checkmark.circle", title: "Guide coverage", trailing: { LiveTVSourceChevron() })
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .accessibilityIdentifier("live-tv-guide-coverage")
                        }
                    }
                }
            } label: {
                SettingsRowLabel(icon: "calendar.badge.plus", title: "Guide sources", trailing: { LiveTVSourceChevron() })
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            .accessibilityIdentifier("live-tv-guide-sources")
            .settingsSearchAnchor(schedulesDirectPage != nil ? "schedules-direct" : "live-tv-guide-sources")
        }
    }
}

private struct LiveTVGuideOverview: View {
    let imports: LiveTVImportModel

    var body: some View {
        SettingsSectionGroup("Guide coverage") {
            Text("\(imports.matchedChannelCount) channels matched")
            Text("\(imports.retainedProgramCount) cached program listings")
            if let start = imports.coverageStart, let end = imports.coverageEnd {
                Text(start..<end, format: .interval.day().month().hour().minute())
            }
        }
    }
}

private struct LiveTVPlaylistSourceDetails: View {
    let model: LiveTVSourceManagementModel
    let imports: LiveTVImportModel?
    let sourceID: String
    let didConfigurePlaylist: () -> Void
    let refresh: (@MainActor () -> Void)?
    let scanCoordinator: LiveTVChannelScanCoordinator?
    let removeSource: (LiveTVPlaylistSource) -> Bool
    var connectIPTV: ((LiveTVPlaylistSource?, IPTVCredential.Mode) -> Void)? = nil
    var retrySource: (@MainActor (String) async throws -> Void)? = nil
    @State private var confirmsRemoval = false
    @SettingsPageDismiss private var dismiss
    @Environment(\.managedProviderSetupRouter) private var providerSetupRouter

    var body: some View {
        if let source = model.configuration.playlists.first(where: { $0.id == sourceID }) {
            LiveTVSettingsPage(title: "Source details", sourceName: source.name) {
                LiveTVSourceMutationMessage(issue: model.mutationIssue)
                if source.isEnabled, let imports {
                    LiveTVSourceErrors(imports: imports, sourceID: source.id, retry: retrySource, grouped: true)
                }
                if source.importedPlaylistID == nil, connectIPTV != nil || providerSetupRouter != nil {
                    SettingsSectionGroup {
                        Button {
                            do {
                                try model.ensureCanMutate()
                                if let connectIPTV { connectIPTV(source, .playlist) }
                                else { providerSetupRouter?.connectIPTV(playlist: source) }
                            } catch { model.mutationIssue = .accessDenied }
                        } label: {
                            LiveTVSetupActionLabel(title: "Connect as IPTV account", symbol: "person.crop.circle.badge.plus")
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    } footer: {
                        Text("Use account setup for large playlists, authentication, movies, and series. Your existing source and preferences are kept; disable this source after connecting to avoid duplicate channels.")
                    }
                }
                SettingsSectionGroup {
                    Toggle(isOn: Binding(
                        get: { source.isEnabled },
                        set: { model.setPlaylistEnabled(source.id, enabled: $0) }
                    )) {
                        Label("Use this source", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .accessibilityIdentifier("live-tv-source-enabled-\(source.id)").settingsSearchAnchor("live-source-enabled")
                    LiveTVSourceApprovalControl(
                        source: source, sourceStore: model.sourceStoreForApproval,
                        onChange: {
                            model.reload()
                            refresh?()
                        }
                    )
                }
                SettingsSectionGroup {
                    SettingsPageLink {
                        if source.importedPlaylistID != nil {
                            LiveTVImportedPlaylistEditor(
                                sources: model, imports: imports, original: source,
                                didConfigurePlaylist: didConfigurePlaylist
                            )
                        } else {
                            LiveTVPlaylistSourceEditor(
                                model: model, source: source, didConfigurePlaylist: didConfigurePlaylist
                            )
                        }
                    } label: {
                        SettingsRowLabel(icon: "list.bullet.rectangle", title: "Playlist and guides", trailing: {
                            LiveTVSourceChevron()
                        })
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-edit-source-\(source.id)")
                    if let scanCoordinator, scanCoordinator.sourceIDs.contains(source.id) {
                        SettingsPageLink {
                            LiveTVSettingsPage(title: "Check channels") {
                                LiveTVScanSourceSection(
                                    coordinator: scanCoordinator, sourceID: source.id, sourceName: source.name
                                )
                            }
                        } label: {
                            SettingsRowLabel(icon: "checkmark.circle", title: "Check channel availability", trailing: {
                                LiveTVSourceChevron()
                            })
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        .accessibilityIdentifier("live-tv-source-scan-\(source.id)")
                    }
                }
                SettingsSectionGroup {
                    SettingsPageLink {
                        LiveTVPlaylistGuideSettings(model: model, imports: imports, sourceID: source.id)
                    } label: {
                        SettingsRowLabel(icon: "calendar", title: "Guide options", trailing: {
                            LiveTVSourceChevron()
                        })
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-source-guides-\(source.id)")
                    if let imports {
                        SettingsPageLink {
                            LiveTVSettingsPage(title: "Source details") {
                                if let status = imports.playlistSources.first(where: { $0.id == sourceID }) {
                                    SettingsSectionGroup("Channels") {
                                        Text("\(status.channelCount) channels")
                                        LiveTVPlaylistImportStatus(status: status)
                                    }
                                }
                                ForEach(imports.guideSources.filter { $0.playlistSourceID == sourceID }) { status in
                                    SettingsSectionGroup(verbatim: status.source.name) {
                                        LiveTVSourceAddress(url: status.source.url).font(.caption)
                                        LiveTVGuideSourceStatusView(
                                            status: status, enabled: imports.enabledSourceIDs.contains(status.id)
                                        )
                                    }
                                }
                            }
                        } label: {
                            SettingsRowLabel(icon: "info.circle", title: "Source details", trailing: {
                                LiveTVSourceChevron()
                            })
                        }
                        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                        .accessibilityIdentifier("live-tv-source-status-\(source.id)")
                    }
                }
                SettingsSectionGroup {
                    Button(role: .destructive) { confirmsRemoval = true } label: {
                        SettingsRowLabel(icon: "trash", title: "Remove source")
                    }
                    .confirmationDialog("Remove this source?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                        Button("Remove source", role: .destructive) {
                            if removeSource(source) { dismiss() }
                        }
                    } message: {
                        Text("Its channels leave the guide. Channel preferences are kept.")
                    }
                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                    .accessibilityIdentifier("live-tv-remove-source-\(source.id)")
                }
            }
        } else {
            ContentUnavailableView("Source removed", systemImage: "list.bullet.rectangle")
        }
    }
}

private struct LiveTVPlaylistGuideSettings: View {
    let model: LiveTVSourceManagementModel
    let imports: LiveTVImportModel?
    let sourceID: String

    var body: some View {
        if let source = model.configuration.playlists.first(where: { $0.id == sourceID }) {
            LiveTVSettingsPage(title: "Guide options") {
                LiveTVSourceMutationMessage(issue: model.mutationIssue)
                if let imports {
                    let canReviewMappings = imports.supportsDurableCatalog
                        && (!source.guideURLs.isEmpty || imports.guideSources.contains(where: { $0.playlistSourceID == sourceID }))
                    let reviews = imports.identityReviews[sourceID] ?? []
                    if imports.guideDiscoveryFailures[source.id] != nil || canReviewMappings || !reviews.isEmpty {
                        SettingsSectionGroup {
                            if let failure = imports.guideDiscoveryFailures[source.id] {
                                InlineErrorMessage(Text(failure.userDescription))
                                    .font(.caption)
                            }
                            if canReviewMappings {
                                SettingsPageLink {
                                    LiveTVGuideMappingView(
                                        imports: imports, sourceID: sourceID, authorize: model.ensureCanMutate
                                    )
                                } label: {
                                    SettingsRowLabel(icon: "link", title: "Correct guide mapping", trailing: {
                                        LiveTVSourceChevron()
                                    })
                                }
                                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                                .accessibilityIdentifier("live-tv-guide-mapping-\(sourceID)")
                            }
                            if !reviews.isEmpty {
                                SettingsPageLink {
                                    LiveTVIdentityReviewView(
                                        imports: imports, sourceID: sourceID, authorize: model.ensureCanMutate
                                    )
                                } label: {
                                    SettingsRowLabel(
                                        icon: "person.crop.rectangle.badge.questionmark", title: "Review channel identities",
                                        trailing: { Text(reviews.count, format: .number).settingsRowSecondary() }
                                    )
                                }
                                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            }
                        }
                    }
                }
                SettingsSectionGroup("Guide refresh") {
                    LiveTVGuideDaysPicker(
                        title: "Keep previous days", symbol: "clock.arrow.circlepath",
                        options: Array(0...7), selection: Binding(
                            get: { source.guideLookbackDays },
                            set: { model.setGuidePolicy(sourceID, lookbackDays: $0) }
                        ), identifier: "live-tv-guide-lookback"
                    )
                    .settingsSearchAnchor("guide-lookback")
                    LiveTVGuideDaysPicker(
                        title: "Look ahead", symbol: "calendar",
                        options: [1, 3, 7, 14, 28], selection: Binding(
                            get: { source.guideLookaheadDays },
                            set: { model.setGuidePolicy(sourceID, lookaheadDays: $0) }
                        ), identifier: "live-tv-guide-lookahead"
                    )
                    .settingsSearchAnchor("guide-lookahead")
                } footer: {
                    Text("Keeps the listings provided within this range. A guide may supply fewer days.")
                }
            }
        }
    }
}

private struct LiveTVGuideDaysPicker: View {
    let title: LocalizedStringResource
    let symbol: String
    let options: [Int]
    @Binding var selection: Int
    let identifier: String

    var body: some View {
        HStack(spacing: 24) {
            Label { Text(title) } icon: { Image(systemName: symbol) }
            Spacer(minLength: 16)
            Menu {
                Picker(selection: $selection) {
                    ForEach(options, id: \.self) { value in
                        Text("\(value) days").tag(value)
                    }
                } label: {
                    Text(title)
                }
            } label: {
                Text("\(selection) days")
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .accessibilityIdentifier(identifier)
        }
    }
}

private struct LiveTVPlaylistImportStatus: View {
    let status: LiveTVPlaylistSourceStatus

    var body: some View {
        if status.phase == .loading {
            ProgressView("Loading channels")
        } else if status.phase == .idle {
            Text("Ready to load")
        }
        if let failure = status.failure {
            InlineErrorMessage(Text(failure.userDescription))
            if status.lastRefresh != nil { Text("Keeping previously loaded channels") }
        }
        if status.lastRefresh != nil {
            if status.skippedEntryCount > 0 {
                Text("\(status.skippedEntryCount) unsupported or duplicate entries skipped")
            }
        }
        if let date = status.lastRefresh {
            Text("Last refreshed: \(date, format: .dateTime.month().day().hour().minute())")
                .font(.caption)
        }
    }
}

struct LiveTVProfileAccountControls: View {
    let model: LiveTVSourceManagementModel
    let source: LiveTVServerSource
    let imports: LiveTVImportModel?
    let catalog: LiveTVSourcesCatalog?
    let retry: (@MainActor (String) async throws -> Void)?
    let canManage: @MainActor () -> Bool
    @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?
    @Environment(LiveTVAlternateAddressesModel.self) private var alternateAddresses: LiveTVAlternateAddressesModel?
    @State private var refreshing = false
    @State private var refreshFailed = false
    @Environment(LiveTVExtraGuidesModel.self) private var extraGuides: LiveTVExtraGuidesModel?

    var body: some View {
        Group {
        SettingsSectionGroup {
            Toggle(isOn: Binding(
                get: { source.isEnabled },
                set: { enabled in
                    model.perform {
                        guard canManage() else { throw LiveTVSourceManagementModel.MutationError.accessDenied }
                        try model.setServerEnabled(source, enabled: enabled)
                        if !enabled { guidePreparation?.cancel(accountID: source.accountID) }
                    }
                }
            )) {
                Label("Use this source", systemImage: "antenna.radiowaves.left.and.right")
            }
            .accessibilityIdentifier("live-tv-source-enabled-\(source.id)").settingsSearchAnchor("live-source-enabled")
        } footer: {
            Text("Off removes its channels from Live TV. Your sign-in and settings are kept.")
        }
        if source.isEnabled {
            SettingsSectionGroup {
                if let catalog {
                    SettingsPageLink {
                        LiveTVAccountChannels(
                            catalog: catalog, accountID: source.accountID, sourceID: source.id, canManage: canManage
                        )
                    } label: {
                        SettingsDisclosureLabel { Label("Channel list", systemImage: "list.bullet") }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("live-tv-manage-channels-\(source.id)")
                }
                if let alternateAddresses, let alternates = alternateAddresses.alternateAddresses(accountID: source.accountID) {
                    SettingsPageLink {
                        if canManage() {
                            LiveTVAlternateAddressesPage(
                                model: alternateAddresses, accountID: source.accountID,
                                sourceName: source.name, canManage: canManage
                            )
                        } else {
                            ContentUnavailableView("Source unavailable", systemImage: "lock")
                        }
                    } label: {
                        SettingsDisclosureLabel {
                            HStack(spacing: 8) {
                                Label("Alternate server addresses", systemImage: "network")
                                Spacer(minLength: 8)
                                Text("\(alternates.count)").settingsRowSecondary()
                            }
                        }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("live-tv-alternate-addresses-\(source.id)")
                }
                if let extraGuides, let guides = extraGuides.entries(accountID: source.accountID) {
                    SettingsPageLink {
                        if canManage() {
                            LiveTVExtraGuidesPage(
                                model: extraGuides, accountID: source.accountID,
                                sourceName: source.name, canManage: canManage
                            )
                        } else {
                            ContentUnavailableView("Source unavailable", systemImage: "lock")
                        }
                    } label: {
                        SettingsDisclosureLabel {
                            HStack(spacing: 8) {
                                Label("Extra Guides", systemImage: "calendar.badge.plus")
                                Spacer(minLength: 8)
                                Text("\(guides.count)").settingsRowSecondary()
                            }
                        }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("live-tv-extra-guides-\(source.id)")
                }
                if let imports {
                    LiveTVSourceErrors(imports: imports, sourceID: source.id, retry: retry)
                }
                if let status = imports?.serverSources.first(where: { $0.id == source.id && $0.source.accountID == source.accountID }) {
                    LiveTVServerSourceSummary(source: source, status: status, showsName: false)
                        .settingsFormRowLayout()
                }
                if retry != nil {
                    Button { refreshing = true } label: {
                        Label("Refresh channels", systemImage: "arrow.clockwise")
                    }
                    .settingsActionRow()
                    .disabled(refreshing || imports?.isLoading == true)
                    .accessibilityIdentifier("live-tv-refresh-channels-\(source.id)")
                    if refreshing { ProgressView("Loading channels") }
                    if refreshFailed { InlineErrorMessage(Text(LiveTVSourcesCatalog.Issue.catalog.message)) }
                }
                if let guidePreparation, guidePreparation.canPrepare(accountID: source.accountID) {
                    Button {
                        guard canManage() else { return }
                        guidePreparation.start(accountID: source.accountID, refresh: true)
                    } label: {
                        Label("Refresh guide", systemImage: "arrow.clockwise")
                    }
                    .disabled(guidePreparation.statuses[source.accountID]?.phase == .loading)
                    .settingsActionRow()
                    .accessibilityIdentifier("live-tv-refresh-guide-\(source.id)")
                }
            }
        }
        }
        .task(id: refreshing) {
            guard refreshing else { return }
            defer { refreshing = false }
            guard canManage(), source.isEnabled, let retry else { return }
            refreshFailed = false
            do { try await retry(source.id) }
            catch { if !Task.isCancelled, canManage() { refreshFailed = true } }
        }
    }
}

private struct LiveTVSourceMutationMessage: View {
    let issue: LiveTVSourceManagementModel.Issue?

    var body: some View {
        if let issue {
            InlineErrorMessage(Text(issue.message))
            .font(.callout)
            .accessibilityIdentifier("live-tv-source-mutation-error")
        }
    }
}

private struct LiveTVSourceErrors: View {
    let imports: LiveTVImportModel
    let sourceID: String
    let retry: (@MainActor (String) async throws -> Void)?
    var grouped = false
    @State private var retryRequested = false
    @State private var retryFailed = false

    private var playlist: LiveTVPlaylistSourceStatus? {
        imports.playlistSources.first { $0.id == sourceID }
    }
    private var server: LiveTVServerSourceStatus? {
        imports.serverSources.first { $0.id == sourceID }
    }
    private var failedGuides: [LiveTVGuideSourceStatus] {
        imports.guideSources.filter {
            $0.playlistSourceID == sourceID && imports.enabledSourceIDs.contains($0.id) && $0.failure != nil
        }
    }
    private var hasFailures: Bool {
        playlist?.failure != nil || server?.failure != nil || server?.guideFailure != nil
            || !failedGuides.isEmpty || imports.guideDiscoveryFailures[sourceID] != nil
    }

    var body: some View {
        Group {
            if hasFailures || retryRequested || retryFailed {
                if grouped { SettingsSectionGroup { messages } }
                else { messages }
            }
        }
        .task(id: retryRequested) {
            guard retryRequested, let retry else { return }
            retryFailed = false
            defer { retryRequested = false }
            let feedbackDeadline = ContinuousClock.now.advanced(by: .milliseconds(400))
            do {
                try await retry(sourceID)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                retryFailed = true
            }
            try? await Task.sleep(until: feedbackDeadline, clock: .continuous)
        }
    }

    private var messages: some View {
        VStack(alignment: .leading, spacing: 12) {
            if retryFailed {
                InlineErrorMessage(Text(LiveTVSourcesCatalog.Issue.catalog.message))
            }
            if let failure = playlist?.failure {
                InlineErrorMessage(Text(failure.userDescription))
            }
            if let failure = server?.failure {
                InlineErrorMessage(Text(failure.userDescription))
            }
            if let failure = server?.guideFailure, failure != server?.failure {
                InlineErrorMessage(Text(failure.userDescription))
            }
            ForEach(failedGuides) { guide in
                if let failure = guide.failure {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: guide.source.name).font(.caption)
                        InlineErrorMessage(Text(failure.userDescription))
                    }
                }
            }
            if let failure = imports.guideDiscoveryFailures[sourceID] {
                InlineErrorMessage(Text(failure.userDescription))
            }
            if retry != nil {
                if retryRequested {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                        Text("Loading channels and guide")
                    }
                    .font(.callout)
                    .settingsRowSecondary()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("live-tv-source-retry-progress-\(sourceID)")
                } else {
                    Button("Retry") { retryRequested = true }
                        .plozzActionButton(role: .secondary)
                        .disabled(imports.isLoading)
                        .accessibilityIdentifier("live-tv-source-retry-\(sourceID)")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-tv-source-errors-\(sourceID)")
    }
}

struct LiveTVSourceChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.caption.weight(.semibold))
            .settingsRowSecondary()
            .accessibilityHidden(true)
    }
}

private struct LiveTVPlaylistSourceState: View {
    let source: LiveTVPlaylistSource
    let status: LiveTVPlaylistSourceStatus?
    var showsFallbackKind = true

    var body: some View {
        if !source.isEnabled {
            Text("Disabled")
        } else if let status {
            switch status.phase {
            case .idle: Text("Ready to load")
            case .loading: ProgressView("Loading channels")
            case .loaded: Text("\(status.channelCount) channels")
            case .failed: Label("Refresh failed", systemImage: "exclamationmark.triangle")
            }
        } else if showsFallbackKind, source.importedPlaylistID != nil {
            Text("Imported file")
        } else if showsFallbackKind {
            Text("IPTV playlist")
        }
    }
}

private struct LiveTVServerSourceState: View {
    let source: LiveTVServerSource
    let status: LiveTVServerSourceStatus?
    var showsFallbackKind = true

    var body: some View {
        if !source.isEnabled {
            Text("Disabled")
        } else if let status {
            if status.failure != nil {
                Label("Refresh failed", systemImage: "exclamationmark.triangle")
            } else if status.phase == .loading {
                ProgressView("Loading channels")
            } else if status.phase == .idle {
                Text("Ready to load")
            } else {
                Text("\(status.channelCount) channels")
            }
        } else if showsFallbackKind {
            Text("Media server")
        }
    }
}

private struct LiveTVPlaylistSourceEditor: View {
    let model: LiveTVSourceManagementModel
    @State private var source: LiveTVPlaylistSource
    let didConfigurePlaylist: () -> Void

    init(
        model: LiveTVSourceManagementModel,
        source: LiveTVPlaylistSource,
        didConfigurePlaylist: @escaping () -> Void
    ) {
        self.model = model
        _source = State(initialValue: source)
        self.didConfigurePlaylist = didConfigurePlaylist
    }

    var body: some View {
        LiveTVPlaylistEditor(
            name: source.name, playlistURL: source.playlistURL, guideURLs: source.guideURLs,
            isEditing: true
        ) { input in
            try model.savePlaylist(input: input, replacing: source)
            didConfigurePlaylist()
        }
    }
}

struct LiveTVServerSourceSummary: View {
    let source: LiveTVServerSource
    let status: LiveTVServerSourceStatus?
    var showsName = true
    @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsName { Text(source.name).font(.headline) }
            if !source.isEnabled {
                Text("Disabled").font(.caption)
            } else if let status {
                let preparation = guidePreparation?.statuses[source.accountID]
                let refreshed = (preparation?.refreshedAt ?? status.lastGuideRefresh).map { date in
                    Text("Guide refreshed: \(date, format: .dateTime.month().day().hour().minute())")
                }
                if preparation == nil {
                    Label {
                        SettingsDescribedControl {
                            if status.failure != nil {
                                Text("Refresh failed").font(.caption)
                            } else if let availability = status.availability {
                                LiveTVServerAvailabilitySummary(availability: availability)
                            } else if status.phase == .loading {
                                ProgressView("Loading channels")
                            } else if status.phase == .loaded {
                                Text("\(status.channelCount) channels").font(.caption)
                            } else {
                                Text("Ready to load").font(.caption)
                            }
                        } description: {
                            if status.guidePhase == .loading {
                                ProgressView("Loading guide")
                                    .accessibilityIdentifier("live-tv-source-guide-loading-\(source.id)")
                            } else if status.guidePhase == .loaded {
                                Text("\(status.programCount) loaded program listings")
                            }
                            refreshed
                        }
                    } icon: {
                        Image(systemName: status.failure == nil ? "tv" : "exclamationmark.triangle")
                    }
                } else if status.failure != nil {
                    Label("Refresh failed", systemImage: "exclamationmark.triangle").font(.caption)
                } else if let availability = status.availability, !availability.supportsPlayback {
                    LiveTVServerAvailabilitySummary(availability: availability)
                } else if status.phase == .loading {
                    ProgressView("Loading channels")
                }
                if let preparation, preparation.phase == .loaded, let total = preparation.channelCount {
                    Label {
                        SettingsDescribedControl {
                            LabeledContent("Guide ready") {
                                if total == 1 { Text("1 channel") }
                                else { Text("\(total) channels") }
                            }
                        } description: {
                            if preparation.channelsWithListings < total {
                                Text("\(preparation.channelsWithListings) of \(total) channels have current listings")
                            }
                            refreshed
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle")
                    }
                } else if let preparation {
                    LiveTVGuidePreparationStatus(status: preparation)
                    refreshed?.settingsHelperText()
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private var liveTVSourceRowInsets: EdgeInsets {
    let horizontal = SettingsRowMetrics.horizontalPadding
    return .init(top: 8, leading: horizontal, bottom: 8, trailing: horizontal)
}

private struct LiveTVPlaylistSourceRow: View {
    let source: LiveTVPlaylistSource
    let status: LiveTVPlaylistSourceStatus?
    let isRetrying: Bool
    var showsKind = false

    private var sourceKind: LocalizedStringResource {
        source.importedPlaylistID == nil ? "IPTV provider" : "Playlist file (M3U)"
    }

    var body: some View {
        SettingsRowLabel(
            title: Text(verbatim: source.name),
            contentInsets: liveTVSourceRowInsets,
            icon: {
                ProviderSiteIcon(url: source.playlistURL, size: iconSize) {
                    Image(systemName: source.importedPlaylistID == nil ? "antenna.radiowaves.left.and.right" : "doc")
                        .font(.body)
                        .settingsRowIcon()
                }
            },
            secondary: {
                HStack(spacing: 6) {
                    if showsKind {
                        Text(sourceKind)
                    }
                    if !isRetrying {
                        if showsKind, !source.isEnabled || status != nil {
                            Text(verbatim: "·")
                        }
                        LiveTVPlaylistSourceState(source: source, status: status, showsFallbackKind: !showsKind)
                    }
                }
                .font(SettingsRowMetrics.descriptionFont)
                .settingsRowSecondary()
            },
            trailing: { LiveTVSourceChevron() }
        )
    }

    private var iconSize: CGFloat {
        40
    }
}
#endif
