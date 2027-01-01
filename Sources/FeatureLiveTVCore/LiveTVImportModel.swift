import CoreModels
import Foundation
import Observation

public protocol LiveTVSourceLoading: Sendable {
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport
    func loadGuide(
        from url: URL, channels: [LiveTVChannel], now: Date
    ) async throws -> LiveTVGuideImport
}

public protocol LiveTVIndexedSourceLoading: LiveTVSourceLoading {
    func loadIndexedGuide(
        from url: URL, sourceID: String, channels: [LiveTVChannel], now: Date,
        cache: LiveTVIndexedCache, lookbackDays: Int, lookaheadDays: Int
    ) async throws -> LiveTVGuideImport
}

@MainActor
@Observable
private final class LiveTVServerReferenceRevisionState {
    var revision = 0
}

public enum LiveTVImportPhase: Equatable, Sendable {
    case idle, loading, loaded, failed
}

public struct LiveTVGuideSourceStatus: Identifiable, Equatable, Sendable {
    public let source: LiveTVGuideSource
    public let playlistSourceID: String
    public var id: String { source.id }
    public fileprivate(set) var phase: LiveTVImportPhase = .idle
    public fileprivate(set) var failure: LiveTVSourceImportError?
    public fileprivate(set) var matchedChannelCount = 0
    public fileprivate(set) var programCount = 0
    public fileprivate(set) var lastRefresh: Date?
}

public struct LiveTVPlaylistSourceStatus: Identifiable, Equatable, Sendable {
    public let source: LiveTVPlaylistSource
    public var id: String { source.id }
    public fileprivate(set) var phase: LiveTVImportPhase = .idle
    public fileprivate(set) var failure: LiveTVSourceImportError?
    public fileprivate(set) var entryCount = 0
    public fileprivate(set) var skippedEntryCount = 0
    public fileprivate(set) var channelCount = 0
    public fileprivate(set) var lastRefresh: Date?
}

public enum LiveTVGuideGapState: Equatable, Sendable {
    case loading, disabled, failed, unmatched, noListings, unrequested

    public var title: LocalizedStringResource {
        switch self {
        case .loading: "Loading guide..."
        case .disabled: "No program guide available"
        case .failed: "Guide update failed"
        case .unmatched: "No matching program guide"
        case .noListings: "No listings for this time"
        case .unrequested: "Guide not loaded for this time"
        }
    }
}

@MainActor
@Observable
private final class LiveTVImportGuideCoverage {
    var guideChannelCount = 0
    var matchedChannelCount = 0
    var programCount = 0
    var coverageStart: Date?
    var coverageEnd: Date?
    var lastGuideRefresh: Date?
    var availability = LiveTVGuideAvailability.unknown
}

public typealias LiveTVGeneratedProgramLoader =
    @MainActor (Set<String>, DateInterval, LiveTVProgramSearchMatcher, Int) async throws -> [LiveTVProgram]

public struct LiveTVRestoredGuideViewport: Equatable, Sendable {
    public let anchor: LiveTVGuideRowID
    public let relativeOffset: Double
    public let focus: LiveTVGuideRowID?

    public init(anchor: LiveTVGuideRowID, relativeOffset: Double, focus: LiveTVGuideRowID?) {
        self.anchor = anchor
        self.relativeOffset = relativeOffset
        self.focus = focus
    }
}

@MainActor
@Observable
public final class LiveTVImportModel {
    @ObservationIgnored public let guideMotion = LiveTVGuideMotionGate()
    public private(set) var configuration: LiveTVSourcesConfiguration
    public private(set) var playlistSources: [LiveTVPlaylistSourceStatus]
    public internal(set) var serverSources: [LiveTVServerSourceStatus] = [] {
        didSet {
            var summaries: [String: LiveTVServerSourceSummary] = [:]
            for status in serverSources where summaries[status.id] == nil {
                summaries[status.id] = LiveTVServerSourceSummary(status)
            }
            if serverSourceSummaries != summaries { serverSourceSummaries = summaries }
        }
    }
    public private(set) var serverSourceSummaries: [String: LiveTVServerSourceSummary] = [:]
    public internal(set) var serverGuideWindows: [LiveTVServerGuideWindowStatus] = [] {
        didSet {
            if serverGuideWindowIndex != nil, !oldValue.elementsEqual(serverGuideWindows, by: {
                $0.id == $1.id && $0.channelIDs.count == $1.channelIDs.count
            }) {
                serverGuideWindowIndex = nil
            }
        }
    }
    @ObservationIgnored private var serverGuideWindowIndex: [String: [Int]]?
    @ObservationIgnored var serverGuideUse: [String: Int] = [:]
    @ObservationIgnored var serverGuideUseCount = 0
    @ObservationIgnored var discontinuedChecks: [String: Date] = [:]
    @ObservationIgnored var reportedSavedListings: Int?

    func serverGuideWindows(covering channelID: String) -> [LiveTVServerGuideWindowStatus] {
        let windows = serverGuideWindows
        if serverGuideWindowIndex == nil {
            var index: [String: [Int]] = [:]
            for (position, window) in windows.enumerated() {
                for id in window.channelIDs { index[id, default: []].append(position) }
            }
            serverGuideWindowIndex = index
        }
        return (serverGuideWindowIndex?[channelID] ?? []).map { windows[$0] }
    }
    public var playlistURL: URL? { configuration.playlists.first?.playlistURL }
    public private(set) var guideSources: [LiveTVGuideSourceStatus]
    public private(set) var enabledSourceIDs: Set<String>
    public private(set) var selectedSourceByChannel: [String: String] = [:]
    public private(set) var playlistSourceIDByChannel: [String: String] = [:]
    public private(set) var configuredSourceIDByChannel: [String: String] = [:]
    @ObservationIgnored private let serverReferenceRevisionState = LiveTVServerReferenceRevisionState()

    public private(set) var serverChannelReferences: [String: LiveTVServerChannelReference] = [:] {
        didSet { serverReferenceRevisionState.revision &+= 1 }
    }
    public var serverChannelReferencesRevision: Int { serverReferenceRevisionState.revision }
    public private(set) var playlistPhase: LiveTVImportPhase = .idle
    public private(set) var guidePhase: LiveTVImportPhase = .idle
    public private(set) var playlistFailure: LiveTVSourceImportError?
    public private(set) var guideFailure: LiveTVSourceImportError?
    public var entryCount: Int {
        playlistSources.filter(\.source.isEnabled).reduce(0) { $0 + $1.entryCount }
    }
    public var skippedEntryCount: Int {
        playlistSources.filter(\.source.isEnabled).reduce(0) { $0 + $1.skippedEntryCount }
    }
    private let guideCoverage = LiveTVImportGuideCoverage()
    public private(set) var guideChannelCount: Int {
        get { guideCoverage.guideChannelCount }
        set { guideCoverage.guideChannelCount = newValue }
    }
    public private(set) var matchedChannelCount: Int {
        get { guideCoverage.matchedChannelCount }
        set { guideCoverage.matchedChannelCount = newValue }
    }
    public private(set) var programCount: Int {
        get { guideCoverage.programCount }
        set { guideCoverage.programCount = newValue }
    }
    public var retainedProgramCount: Int {
        _ = catalogRevision
        return guideSources.filter { enabledSourceIDs.contains($0.id) }
            .reduce(0) { $0 + (cachedGuides[$1.id]?.programCount ?? 0) }
            + serverSources.filter(\.source.isEnabled).reduce(0) { $0 + (cachedServerCatalogs[$1.id]?.programCount ?? 0) }
            + generatedPrograms.count
    }
    public private(set) var coverageStart: Date? {
        get { guideCoverage.coverageStart }
        set { guideCoverage.coverageStart = newValue }
    }
    public private(set) var coverageEnd: Date? {
        get { guideCoverage.coverageEnd }
        set { guideCoverage.coverageEnd = newValue }
    }
    public private(set) var lastGuideRefresh: Date? {
        get { guideCoverage.lastGuideRefresh }
        set { guideCoverage.lastGuideRefresh = newValue }
    }
    public private(set) var identityReviews: [String: [LiveTVIdentityReview]] = [:]
    public private(set) var guideDiscoveryFailures: [String: LiveTVSourceImportError] = [:]
    public private(set) var cacheFailure: LiveTVSourceImportError?
    public private(set) var catalogRevision = 0
    public var channelNamePreviewSamples: [String] {
        _ = catalogRevision
        guard catalogIsAuthorized(), let model = publishedModel else { return [] }
        let hidden = model.effectiveHiddenChannelIDs
        let overrides = model.channelOverrides
        return IPTVChannelName.previewSamples(from: sourceChannels.lazy.filter {
            $0.source == .iptv && !hidden.contains($0.id) && overrides[$0.id]?.name == nil
        }.map(\.name))
    }
    public private(set) var mappingOverrides: [String: LiveTVGuideMappingOverride] = [:]
    public var supportsDurableCatalog: Bool { cache != nil }
    public var portableGuideMappings: [String: LiveTVPortableGuideMapping] {
        guard catalogIsAuthorized() else { return [:] }
        var result: [String: LiveTVPortableGuideMapping] = [:]
        for (channelID, override) in mappingOverrides {
            guard let sourceID = playlistSourceIDByChannel[channelID],
                  let source = configuration.playlists.first(where: { $0.id == sourceID && $0.isEnabled }) else { continue }
            let candidates = guideSources.filter {
                $0.playlistSourceID == sourceID && $0.id == override.guideSourceID
                    && enabledSourceIDs.contains($0.id)
            }
            guard candidates.count == 1,
                  cachedGuides[candidates[0].id]?.guideChannels[override.guideChannelID] != nil else { continue }
            let mapping = LiveTVPortableGuideMapping(
                guideSourceID: LiveTVPortableGuideMapping.boundSourceID(playlist: source, guideURL: candidates[0].source.url),
                guideChannelID: override.guideChannelID
            )
            if mapping.isSafe { result[channelID] = mapping }
        }
        return result
    }
    public var portableIdentityHints: [String: LiveTVPortableChannelIdentityHint] {
        _ = catalogRevision
        guard catalogIsAuthorized() else { return [:] }
        var result: [String: LiveTVPortableChannelIdentityHint] = [:]
        for (sourceID, playlist) in cachedPlaylists {
            let hints = playlist.channels.compactMap { channel -> (String, LiveTVPortableChannelIdentityHint)? in
                guard let nativeID = LiveTVChannelIdentity.portableNativeID(for: channel) else { return nil }
                let hint = LiveTVPortableChannelIdentityHint(sourceID: sourceID, nativeID: nativeID)
                return hint.isSafe ? (channel.id, hint) : nil
            }
            let counts = Dictionary(grouping: hints, by: { $0.1.nativeID }).mapValues(\.count)
            for (id, hint) in hints where counts[hint.nativeID] == 1 { result[id] = hint }
        }
        return result
    }

    @discardableResult
    public func applyPortableGuideState(
        mappings: [String: LiveTVPortableGuideMapping?],
        identityHints: [String: LiveTVPortableChannelIdentityHint?],
        into model: LiveTVModel
    ) async throws -> Set<String> {
        guard ensureCatalogAuthorization(into: model) else { throw CancellationError() }
        guard let cache else { throw LiveTVSourceImportError.cacheFailed }
        let request = revision
        try await cache.applyPortableIdentityHints(identityHints)
        guard request == revision, ensureCatalogAuthorization(into: model) else { throw CancellationError() }
        let applied = try await cache.applyPortableGuideMappings(mappings, configuration: configuration)
        let overrides = try await cache.mappingOverrides()
        guard request == revision, !Task.isCancelled, ensureCatalogAuthorization(into: model) else {
            throw CancellationError()
        }
        replaceMappingOverrides(overrides)
        try publishGuides(into: model)
        await reload(into: model)
        return applied
    }

    @ObservationIgnored private let loader: any LiveTVSourceLoading
    @ObservationIgnored let guideClock: @MainActor () -> Date
    @ObservationIgnored private let cache: LiveTVIndexedCache?
    @ObservationIgnored private let catalogIsAuthorized: @MainActor () -> Bool
    @ObservationIgnored public var beforeCatalogPublication:
        (@MainActor (LiveTVSourcesConfiguration, [LiveTVChannel]) -> Void)?
    @ObservationIgnored public var beforeSourceRefresh: (@MainActor (Set<String>) -> Void)?
    @ObservationIgnored public var generatedProgramLoader: LiveTVGeneratedProgramLoader?
    @ObservationIgnored private var cachedGuideWindows: [String: [LiveTVProgram]] = [:]
    @ObservationIgnored private var windowRevision = 0
    @ObservationIgnored private var requestedGuideWindow: (channelIDs: [String], range: DateInterval)?
    @ObservationIgnored private var listedChannelIDs: Set<String> = []
    @ObservationIgnored private weak var publishedModel: LiveTVModel?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var cachedGuides: [String: LiveTVGuideImport] = [:]
    @ObservationIgnored private var cachedPlaylists: [String: LiveTVPlaylistImport] = [:]
    @ObservationIgnored public var lineupState: LiveTVLineupState? {
        didSet { syncAdultPolicy(into: publishedModel) }
    }
    @ObservationIgnored private var mayHoldAdult = false
    @ObservationIgnored private var publishedStandaloneProgramCount = 0
    @ObservationIgnored private var lineupResults: [String: (inventory: LiveTVLineupInventory, leftOut: [LiveTVLeftOutChannel])] = [:]
    @ObservationIgnored private var disabledGuideIDs: Set<String> = []
    @ObservationIgnored private var legacySourceID: String?
    @ObservationIgnored private var sourceChannels: [LiveTVChannel] = []
    @ObservationIgnored private var sourceChannelIDs: Set<String> = []
    @ObservationIgnored private var publishedChannelInputs: [PublishedChannelInput] = []
    @ObservationIgnored private var lastSeenStore: (any LiveTVLastSeenStoring)?
    @ObservationIgnored private var lastSeenRead: Task<LiveTVLastSeenSnapshot?, Never>?
    @ObservationIgnored private var retainedRows: LiveTVLastSeenSnapshot?
    private struct GuideRestoration {
        let viewport: LiveTVRestoredGuideViewport?
        let retained: Bool
    }
    private var guideRestoration: GuideRestoration?
    public var isPresentingRetainedRows: Bool { guideRestoration?.retained == true }
    public var provisionalServerGuideSourceIDs: Set<String> {
        Set(configuration.servers.compactMap { source in
            guard source.isEnabled, cachedServerCatalogs[source.id]?.isProvisional == true else { return nil }
            let summary = serverSourceSummaries[source.id]
            guard summary?.availability?.supportsGuide != false,
                  summary?.guideFailure != .permissionDenied else { return nil }
            return source.id
        })
    }
    @ObservationIgnored private var lastSeenSaveTask: Task<Void, Never>?
    @ObservationIgnored private var preparedPublication: (
        inputs: [PublishedChannelInput], channels: [LiveTVChannel], channelIDs: Set<String>
    )?
    @ObservationIgnored private var generatedChannels: [LiveTVChannel] = []
    @ObservationIgnored private var generatedPrograms: [LiveTVProgram] = []
    @ObservationIgnored private var reloadGeneration = 0
    @ObservationIgnored var serverRevision = 0
    @ObservationIgnored var serverSourceRevisions: [String: Int] = [:]
    @ObservationIgnored var cachedServerCatalogs: [String: LiveTVServerCatalog] = [:]
    @ObservationIgnored var standaloneDiscontinuedChannelIDs: Set<String> = []
    @ObservationIgnored var serverProviderResolver: LiveTVServerProviderResolver = { _ in nil }
    @ObservationIgnored var activeServerGuideRequests: Set<UUID> = []

    public var restoredGuideViewport: LiveTVRestoredGuideViewport? { guideRestoration?.viewport }
    @ObservationIgnored private var observedGuideViewport: (anchorChannelID: String, relativeOffset: Double)?
    @ObservationIgnored private var observedGuideFocusChannelID: String?

    public var isLoading: Bool {
        playlistPhase == .loading || guidePhase == .loading
            || serverSources.contains { $0.phase == .loading || $0.guidePhase == .loading }
    }
    public var unattributedFailure: LiveTVSourceImportError? {
        if let cacheFailure { return cacheFailure }
        if let playlistFailure, !playlistSources.contains(where: { $0.failure == playlistFailure }) {
            return playlistFailure
        }
        if let guideFailure, !guideSources.contains(where: { $0.failure == guideFailure }) {
            return guideFailure
        }
        return nil
    }
    public var catalogPhase: LiveTVImportPhase {
        let phases = playlistSources.filter(\.source.isEnabled).map(\.phase)
            + serverSourceSummaries.values.filter(\.isEnabled).map(\.phase)
        if phases.contains(.loading) { return .loading }
        if phases.contains(.loaded) { return .loaded }
        if phases.contains(.failed) { return .failed }
        return .idle
    }
    public private(set) var guideAvailability: LiveTVGuideAvailability {
        get { guideCoverage.availability }
        set { guideCoverage.availability = newValue }
    }

    private func resolveGuideAvailability(guideChannelCount: Int, hasLibraryChannels: Bool) -> LiveTVGuideAvailability {
        let playlists = playlistSources.filter(\.source.isEnabled)
        let servers = serverSourceSummaries.values.filter(\.isEnabled)
        let enabledGuides = guideSources.filter { enabledSourceIDs.contains($0.id) }
        let declaresUndiscoveredGuide = playlists.contains { status in
            !(cachedPlaylists[status.id]?.declaredGuideURLs.isEmpty ?? true)
                && !guideSources.contains { $0.playlistSourceID == status.id }
        }
        return .resolve(.init(
            includesLibraryChannels: hasLibraryChannels,
            serverOffersGuide: servers.contains {
                $0.availability?.status == .available && $0.availability?.supportsGuide == true
            },
            isSettled: !isLoading && catalogPhase == .loaded
                && playlists.allSatisfy { $0.phase == .loaded || $0.phase == .failed }
                && servers.allSatisfy { $0.phase == .failed || $0.availability != nil },
            hasGuideSource: !enabledGuides.isEmpty || declaresUndiscoveredGuide,
            guideSourcesLoaded: !enabledGuides.isEmpty && enabledGuides.allSatisfy { $0.phase == .loaded },
            guideChannelCount: guideChannelCount
        ))
    }

    public var failedSourceCount: Int {
        guideSources.filter { enabledSourceIDs.contains($0.id) && $0.phase == .failed }.count
    }
    public var completedSourceCount: Int {
        guideSources.filter {
            enabledSourceIDs.contains($0.id) && ($0.phase == .loaded || $0.phase == .failed)
        }.count
    }

    public init(
        configuration: LiveTVSourcesConfiguration = .empty,
        loader: any LiveTVSourceLoading = LiveTVSourceLoader(),
        serverProviderResolver: @escaping LiveTVServerProviderResolver = { _ in nil },
        cache: LiveTVIndexedCache? = nil,
        lastSeen: (any LiveTVLastSeenStoring)? = nil,
        catalogIsAuthorized: @escaping @MainActor () -> Bool = { true },
        generatedProgramLoader: LiveTVGeneratedProgramLoader? = nil,
        guideClock: @escaping @MainActor () -> Date = Date.init
    ) {
        self.configuration = configuration
        playlistSources = configuration.playlists.map { LiveTVPlaylistSourceStatus(source: $0) }
        serverSources = configuration.servers.map { LiveTVServerSourceStatus(source: $0) }
        let sources = configuration.playlists.flatMap { playlist in
            LiveTVConfiguredSources.guides(for: playlist).map {
                LiveTVGuideSourceStatus(source: $0, playlistSourceID: playlist.id)
            }
        }
        guideSources = sources
        let enabledPlaylists = Set(configuration.playlists.filter(\.isEnabled).map(\.id))
        enabledSourceIDs = Set(sources.filter { enabledPlaylists.contains($0.playlistSourceID) }.map(\.id))
        self.loader = loader
        self.serverProviderResolver = serverProviderResolver
        self.cache = cache
        lastSeenStore = lastSeen
        self.catalogIsAuthorized = catalogIsAuthorized
        self.generatedProgramLoader = generatedProgramLoader
        self.guideClock = guideClock
    }

    deinit {
        lastSeenRead?.cancel()
        lastSeenSaveTask?.cancel()
    }

    #if DEBUG
    public init(
        playlistURL: URL,
        guideURL: URL? = nil,
        sources: [LiveTVGuideSource] = [],
        loader: any LiveTVSourceLoading = LiveTVSourceLoader()
    ) {
        let sources = guideURL.map {
            [LiveTVGuideSource(id: "guide", name: "XMLTV", url: $0, provider: LiveTVGuideSource.provider(for: $0))]
        } ?? sources
        precondition(Set(sources.map(\.id)).count == sources.count, "Guide source IDs must be unique.")
        let playlist = LiveTVPlaylistSource(
            id: "prototype", name: "IPTV", playlistURL: playlistURL,
            guideURLs: sources.map(\.url), guideSourceIDs: sources.map(\.id)
        )
        configuration = LiveTVSourcesConfiguration(playlists: [playlist])
        playlistSources = [LiveTVPlaylistSourceStatus(source: playlist)]
        legacySourceID = playlist.id
        guideSources = sources.map { LiveTVGuideSourceStatus(source: $0, playlistSourceID: playlist.id) }
        enabledSourceIDs = Set(sources.map(\.id))
        self.loader = loader
        self.cache = nil
        self.catalogIsAuthorized = { true }
        self.guideClock = Date.init
    }
    #endif

    public func applyConfiguration(
        _ configuration: LiveTVSourcesConfiguration, into model: LiveTVModel
    ) throws {
        try configuration.validate()
        guard ensureCatalogAuthorization(into: model) else { throw CancellationError() }
        guard self.configuration != configuration || legacySourceID != nil
            || (configuration.playlists.allSatisfy({ !$0.isEnabled })
                && configuration.servers.allSatisfy({ !$0.isEnabled })) else { return }
        let oldSources = Dictionary(self.configuration.playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newSources = Dictionary(uniqueKeysWithValues: configuration.playlists.map { ($0.id, $0) })
        let changedSourceIDs = Set(oldSources.keys).union(newSources.keys).filter { oldSources[$0] != newSources[$0] }
        let oldServers = Dictionary(self.configuration.servers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newServers = Dictionary(uniqueKeysWithValues: configuration.servers.map { ($0.id, $0) })
        let changedServerIDs = Set(oldServers.keys).union(newServers.keys).filter { oldServers[$0] != newServers[$0] }
        beforeSourceRefresh?(Set(changedSourceIDs).union(changedServerIDs))
        lastSeenSaveTask?.cancel()
        retainedRows = nil
        reloadGeneration &+= 1
        applyServerConfiguration(configuration.servers)
        let enabledConfiguredIDs = Set(
            configuration.playlists.filter(\.isEnabled).map(\.id)
                + configuration.servers.filter(\.isEnabled).map(\.id)
        )
        let lineupSourceIDs = Set(configuration.playlists.filter(\.isEnabled).map(\.id)
            + configuration.servers.filter(\.isEnabled).map { "server:" + $0.id })
        lineupResults = lineupResults.filter { lineupSourceIDs.contains($0.key) }
        publishLineupInventory()
        if let selected = model.configuredSourceID, !enabledConfiguredIDs.contains(selected) {
            model.configuredSourceID = nil
        }
        if self.configuration.playlists == configuration.playlists, legacySourceID == nil {
            self.configuration = configuration
            try publishPlaylists(into: model)
            return
        }
        revision &+= 1
        let previousPlaylists = playlistSources.reduce(into: [String: LiveTVPlaylistSourceStatus]()) {
            $0[$1.id] = $1
        }
        let previousGuides = guideSources.reduce(into: [String: LiveTVGuideSourceStatus]()) {
            $0[$1.id] = $1
        }
        let retainedIDs = Set(configuration.playlists.filter {
            $0.isEnabled && previousPlaylists[$0.id]?.source.playlistURL == $0.playlistURL
                && $0.id != legacySourceID
        }.map(\.id))
        let retainedGuideOwnerIDs = Set(configuration.playlists.filter {
            retainedIDs.contains($0.id)
                && previousPlaylists[$0.id]?.source.guideLookbackDays == $0.guideLookbackDays
                && previousPlaylists[$0.id]?.source.guideLookaheadDays == $0.guideLookaheadDays
        }.map(\.id))
        cachedPlaylists = cachedPlaylists.filter { retainedIDs.contains($0.key) }
        identityReviews = identityReviews.filter { retainedIDs.contains($0.key) }
        guideDiscoveryFailures = guideDiscoveryFailures.filter { retainedIDs.contains($0.key) }
        self.configuration = configuration
        legacySourceID = nil
        playlistSources = configuration.playlists.map { source in
            var status = LiveTVPlaylistSourceStatus(source: source)
            if retainedIDs.contains(source.id), let previous = previousPlaylists[source.id] {
                status.phase = previous.phase == .loading ? .idle : previous.phase
                status.failure = previous.failure
                status.entryCount = previous.entryCount
                status.skippedEntryCount = previous.skippedEntryCount
                status.channelCount = previous.channelCount
                status.lastRefresh = previous.lastRefresh
            }
            return status
        }
        guideSources = configuration.playlists.flatMap { playlist in
            LiveTVConfiguredSources.guides(for: playlist).map { source in
                var status = LiveTVGuideSourceStatus(source: source, playlistSourceID: playlist.id)
                if retainedGuideOwnerIDs.contains(playlist.id), let previous = previousGuides[source.id],
                   previous.source.url == source.url {
                    status.phase = previous.phase == .loading ? .idle : previous.phase
                    status.failure = previous.failure
                    status.matchedChannelCount = previous.matchedChannelCount
                    status.programCount = previous.programCount
                    status.lastRefresh = previous.lastRefresh
                }
                return status
            }
        }
        let enabledPlaylists = Set(configuration.playlists.filter(\.isEnabled).map(\.id))
        disabledGuideIDs.formIntersection(Set(guideSources.map(\.id)))
        enabledSourceIDs = Set(guideSources.filter {
            enabledPlaylists.contains($0.playlistSourceID) && !disabledGuideIDs.contains($0.id)
        }.map(\.id))
        let retainedGuides = Set(guideSources.filter {
            retainedGuideOwnerIDs.contains($0.playlistSourceID) && enabledSourceIDs.contains($0.id)
                && previousGuides[$0.id]?.source.url == $0.source.url
        }.map(\.id))
        cachedGuides = cachedGuides.filter { retainedGuides.contains($0.key) }
        cachedGuideWindows = cachedGuideWindows.filter { retainedGuides.contains($0.key) }
        lastGuideRefresh = guideSources.filter { cachedGuides[$0.id] != nil }.compactMap(\.lastRefresh).max()
        playlistFailure = nil
        guideFailure = nil
        try publishPlaylists(into: model)
        updatePhases()
    }

    public func setPlaylistEnabled(
        _ sourceID: String, enabled: Bool, into model: LiveTVModel
    ) throws {
        guard let index = configuration.playlists.firstIndex(where: { $0.id == sourceID }) else {
            throw LiveTVSourcesValidationError.invalidSourceID
        }
        var updated = configuration
        updated.playlists[index].isEnabled = enabled
        try applyConfiguration(updated, into: model)
    }

    public func setSourceEnabled(_ sourceID: String, enabled: Bool, into model: LiveTVModel) throws {
        guard let source = guideSources.first(where: { $0.id == sourceID }),
              !enabled || configuration.playlists.contains(where: { $0.id == source.playlistSourceID && $0.isEnabled })
        else {
            throw LiveTVSourceImportError.invalidGuide
        }
        guard enabledSourceIDs.contains(sourceID) != enabled else { return }
        if enabled {
            enabledSourceIDs.insert(sourceID)
            disabledGuideIDs.remove(sourceID)
        }
        else {
            enabledSourceIDs.remove(sourceID)
            disabledGuideIDs.insert(sourceID)
            cachedGuides.removeValue(forKey: sourceID)
        }
        revision &+= 1
        for index in playlistSources.indices where playlistSources[index].phase == .loading {
            playlistSources[index].phase = .idle
        }
        if playlistPhase == .loading { playlistPhase = .idle }
        for index in guideSources.indices where guideSources[index].phase == .loading {
            guideSources[index].phase = .idle
        }
        guidePhase = enabledSourceIDs.isEmpty ? .idle : .loading
        try publishGuides(into: model)
    }

    public func gapState(for channel: LiveTVChannel) -> LiveTVGuideGapState {
        if let reference = serverChannelReferences[channel.id],
           let status = serverSourceSummaries[reference.sourceID] {
            if status.phase == .loading { return .loading }
            if status.hasFailure || status.guideFailure == .permissionDenied { return .failed }
            if status.availability?.supportsGuide == false { return .disabled }
            guard let window = serverGuideWindows(covering: channel.id).last(where: { $0.sourceID == reference.sourceID })
            else { return .unrequested }
            return serverGuideState(channelID: channel.id, from: window.from, to: window.to)
        }
        let owner = playlistSourceIDByChannel[channel.id]
        let enabledGuides = guideSources.filter {
            enabledSourceIDs.contains($0.id) && (owner == nil || $0.playlistSourceID == owner)
        }
        if enabledGuides.isEmpty { return .disabled }
        if selectedSourceByChannel[channel.id] != nil {
            return cache == nil || listedChannelIDs.contains(channel.id) ? .noListings : .loading
        }
        if playlistPhase == .idle || playlistPhase == .loading || guidePhase == .loading { return .loading }
        let provider = LiveTVStreamIdentity(url: channel.streamURL).provider
        let relevant = enabledGuides.filter { $0.source.provider == provider }
        if relevant.contains(where: { $0.phase == .failed }) { return .failed }
        return .unmatched
    }

    public enum ReloadResult: Equatable, Sendable {
        case completed, failed, cancelled

        func merging(_ other: Self) -> Self {
            if self == .cancelled || other == .cancelled { return .cancelled }
            if self == .failed || other == .failed { return .failed }
            return .completed
        }
    }

    @discardableResult
    public func reload(into model: LiveTVModel, forceServerRefresh: Bool = true, warmServerGuides: Bool = true) async -> ReloadResult {
        await reload(into: model, forceServerRefresh: forceServerRefresh, sourceID: nil, warmServerGuides: warmServerGuides)
    }

    public func reloadSource(_ sourceID: String, into model: LiveTVModel) async throws {
        guard ensureCatalogAuthorization(into: model), !Task.isCancelled else { throw CancellationError() }
        guard configuration.playlists.contains(where: { $0.id == sourceID && $0.isEnabled })
            || configuration.servers.contains(where: { $0.id == sourceID && $0.isEnabled }) else {
            throw LiveTVSourcesValidationError.invalidSourceID
        }
        let result = await reload(into: model, forceServerRefresh: true, sourceID: sourceID)
        guard ensureCatalogAuthorization(into: model), result != .cancelled, !Task.isCancelled else {
            throw CancellationError()
        }
    }

    private func reload(
        into model: LiveTVModel, forceServerRefresh: Bool, sourceID: String?, warmServerGuides: Bool = true
    ) async -> ReloadResult {
        openTrace("import.reloadEntry")
        publishedModel = model
        guard ensureCatalogAuthorization(into: model) else { return .cancelled }
        let performance = PerformanceDiagnostics.shared.begin(.liveTVRefresh)
        var outcome = PerformanceDiagnostics.Outcome.cancelled
        defer {
            performance?.finish(outcome, metrics: .init(items: model.channels.count, accounts: configuration.servers.count))
        }
        let refreshedSources = Set(
            configuration.playlists.filter(\.isEnabled).map(\.id)
                + configuration.servers.filter(\.isEnabled).map(\.id)
        ).filter { sourceID == nil || $0 == sourceID }
        beforeSourceRefresh?(Set(refreshedSources))
        reloadGeneration &+= 1
        if sourceID == nil, mayHoldAdult, lineupState?.loadedLineup.includesAdult != true {
            removeAdultChannelsUnlessAllowed(from: model)
            revision &+= 1
            serverRevision &+= 1
            mayHoldAdult = false
        }
        let request = reloadGeneration
        let remount = sourceID == nil && model.channels.isEmpty && !cachedServerCatalogs.isEmpty
        if sourceID == nil { await restoreLastSeen(into: model) }
        guard request == reloadGeneration, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return .cancelled }
        if remount, retireUnauthorizedCatalogs() {
            retainedRows = nil
            do { try publishPlaylists(into: model) }
            catch { return .failed }
        }
        if sourceID == nil, showsLastSeenRows {
            await restoreCachedServerCatalogs(into: model, replacingPreviewOnly: true)
            guard request == reloadGeneration, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return .cancelled }
        }
        if sourceID == nil { await restoreCachedCatalog(into: model, now: model.now) }
        guard request == reloadGeneration, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return .cancelled }
        let playlistResult = sourceID == nil || configuration.playlists.contains(where: { $0.id == sourceID })
            ? await reloadPlaylists(into: model, sourceID: sourceID) : .completed
        guard request == reloadGeneration, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return .cancelled }
        let serverResult = sourceID == nil || configuration.servers.contains(where: { $0.id == sourceID })
            ? await reloadServersResult(into: model, forceRefresh: forceServerRefresh, sourceID: sourceID, warmGuides: warmServerGuides)
            : .completed
        guard request == reloadGeneration, !Task.isCancelled else { return .cancelled }
        discardLastSeenRows(into: model)
        let result = playlistResult.merging(serverResult)
        guard result != .cancelled else { return .cancelled }
        outcome = result == .failed || playlistFailure != nil || guideFailure != nil
            || serverSources.contains { $0.failure != nil || $0.guideFailure != nil } ? .failed : .succeeded
        return result
    }

    private func reloadPlaylists(into model: LiveTVModel, sourceID: String?) async -> ReloadResult {
        revision &+= 1
        let request = revision
        do {
            try configuration.validate()
        } catch {
            playlistPhase = .failed
            playlistFailure = .invalidPlaylist
            guidePhase = .idle
            return .completed
        }
        let enabledPlaylists = playlistSources.filter { $0.source.isEnabled }
        guard !enabledPlaylists.isEmpty else {
            cachedPlaylists = [:]
            cachedGuides = [:]
            playlistFailure = nil
            guideFailure = nil
            lastGuideRefresh = nil
            do { try publishPlaylists(into: model) }
            catch { playlistFailure = .invalidPlaylist }
            playlistPhase = .idle
            guidePhase = .idle
            return .completed
        }
        guidePhase = enabledSourceIDs.isEmpty ? .idle : .loading
        for index in guideSources.indices where guideSources[index].phase == .loading {
            guideSources[index].phase = .idle
        }
        playlistPhase = .loading
        playlistFailure = sourceID == nil ? nil
            : playlistSources.first { $0.id != sourceID && $0.failure != nil }?.failure
        guideFailure = sourceID == nil ? nil
            : guideSources.first { $0.playlistSourceID != sourceID && $0.failure != nil }?.failure
        for index in playlistSources.indices where sourceID == nil || playlistSources[index].id == sourceID {
            playlistSources[index].phase = .idle
            playlistSources[index].failure = nil
        }
        for index in playlistSources.indices where playlistSources[index].source.isEnabled
            && (sourceID == nil || playlistSources[index].id == sourceID) {
            guard revision == request, ensureCatalogAuthorization(into: model) else { return .cancelled }
            let source = playlistSources[index].source
            playlistSources[index].phase = .loading
            do {
                try Task.checkCancellation()
                let read: LiveTVPlaylistImport
                if let importedID = source.importedPlaylistID {
                    guard let cache else { throw LiveTVSourceImportError.cacheFailed }
                    read = try await cache.importedPlaylist(id: importedID)
                } else {
                    read = try await loader.loadPlaylist(from: source.playlistURL)
                }
                let cut = try await applyingLineup(to: read, source: source, model: model)
                let imported = cut.playlist
                try Task.checkCancellation()
                guard revision == request, ensureCatalogAuthorization(into: model) else { return .cancelled }
                let playlist: LiveTVPlaylistImport
                if let cache, source.id != legacySourceID {
                    let resolution = try await cache.reconcile(imported, sourceID: source.id)
                    let updatedMappings = try await cache.mappingOverrides()
                    guard revision == request, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return .cancelled }
                    replaceMappingOverrides(updatedMappings)
                    guard model.migrateChannelIDs(resolution.migratedIDs) else {
                        throw LiveTVSourceImportError.cacheFailed
                    }
                    migrateGuideWindowChannelIDs(resolution.migratedIDs)
                    playlist = resolution.playlist
                    identityReviews[source.id] = resolution.reviews
                    try await cache.storePlaylist(playlist, source: source, now: Date())
                    guard revision == request, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return .cancelled }
                } else {
                    playlist = source.id == legacySourceID ? imported : LiveTVConfiguredSources.scope(
                        imported, to: source.id, preservesChannelIDs: preservesChannelIDs(for: source.id)
                    )
                }
                var storedPlaylist = playlist
                storedPlaylist.mayContainAdult = imported.mayContainAdult
                let previous = cachedPlaylists[source.id]
                cachedPlaylists[source.id] = storedPlaylist
                do {
                    try publishPlaylists(into: model)
                } catch {
                    cachedPlaylists[source.id] = previous
                    throw error
                }
                if let result = cut.result {
                    recordLineup(sourceID: source.id, inventory: result.inventory, leftOut: result.leftOut,
                                 summary: result.summary, kind: "playlist")
                    result.audit?.finishInBackground()
                }
                playlistSources[index].entryCount = playlist.entryCount
                playlistSources[index].skippedEntryCount = playlist.skippedEntryCount
                playlistSources[index].channelCount = playlist.channels.count
                playlistSources[index].lastRefresh = Date()
                playlistSources[index].phase = .loaded
                try await discoverGuides(in: playlist, source: source)
            } catch {
                guard revision == request else { return .cancelled }
                if isCancellation(error) {
                    playlistSources[index].phase = .idle
                    playlistPhase = .idle
                    guidePhase = .idle
                    return .cancelled
                }
                let failure = error as? LiveTVSourceImportError ?? (cache == nil ? .invalidPlaylist : .cacheFailed)
                playlistSources[index].failure = failure
                playlistSources[index].phase = .failed
                playlistFailure = failure
            }
        }
        playlistPhase = playlistSources.contains { $0.source.isEnabled && $0.phase == .loaded }
            ? .loaded : .failed
        playlistFailure = playlistSources.first { $0.source.isEnabled && $0.failure != nil }?.failure

        let loadedPlaylists = Set(playlistSources.filter { $0.source.isEnabled && cachedPlaylists[$0.id] != nil }.map(\.id))
        for index in guideSources.indices where sourceID == nil || guideSources[index].playlistSourceID == sourceID {
            guideSources[index].phase = cachedGuides[guideSources[index].id] == nil ? .idle : .loaded
            guideSources[index].failure = nil
        }
        let now = model.now
        for index in guideSources.indices where enabledSourceIDs.contains(guideSources[index].id)
            && loadedPlaylists.contains(guideSources[index].playlistSourceID)
            && (sourceID == nil || guideSources[index].playlistSourceID == sourceID) {
            guard revision == request, ensureCatalogAuthorization(into: model) else { return .cancelled }
            let source = guideSources[index].source
            let owner = guideSources[index].playlistSourceID
            let channels = cachedPlaylists[owner]?.channels ?? []
            guideSources[index].phase = .loading
            do {
                try Task.checkCancellation()
                let imported: LiveTVGuideImport
                if let cache, let indexedLoader = loader as? any LiveTVIndexedSourceLoading {
                    let settings = configuration.playlists.first { $0.id == owner }
                    imported = try await indexedLoader.loadIndexedGuide(
                        from: source.url, sourceID: source.id, channels: channels, now: now,
                        cache: cache, lookbackDays: settings?.guideLookbackDays ?? 1,
                        lookaheadDays: settings?.guideLookaheadDays ?? 7
                    )
                } else {
                    imported = try await loader.loadGuide(from: source.url, channels: channels, now: now)
                }
                try Task.checkCancellation()
                guard revision == request, ensureCatalogAuthorization(into: model) else { return .cancelled }
                let guide = preservesChannelIDs(for: owner)
                    ? imported : LiveTVConfiguredSources.scope(imported, to: owner)
                let previous = cachedGuides[source.id]
                let previousWindow = cachedGuideWindows[source.id]
                cachedGuides[source.id] = guide
                do {
                    try validateCacheBudget()
                    if let cache, guide.programs.isEmpty {
                        let window = requestedGuideWindow ?? (
                            channelIDs: Array(model.visibleChannels.prefix(LiveTVIndexedCache.maximumWindowChannels).map(\.id)),
                            range: DateInterval(start: model.now, duration: 3 * 3_600)
                        )
                        let windowRequest = windowRevision
                        let programs = try await cache.programs(
                            sourceID: source.id,
                            channelIDs: window.channelIDs.filter { playlistSourceIDByChannel[$0] == owner },
                            range: window.range, sourceURL: source.url
                        )
                        guard revision == request, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return .cancelled }
                        if windowRevision == windowRequest { cachedGuideWindows[source.id] = programs }
                    } else {
                        cachedGuideWindows[source.id] = nil
                    }
                    try publishGuides(into: model)
                } catch {
                    cachedGuides[source.id] = previous
                    cachedGuideWindows[source.id] = previousWindow
                    throw error
                }
                if let directory = LiveTVGuideSnapshotWriter.launchDirectory() {
                    var programmes = guide.programs
                    if programmes.isEmpty, let cache {
                        let ids = playlistSourceIDByChannel.filter { $0.value == owner }.map(\.key).sorted()
                        let range = DateInterval(start: now, duration: LiveTVGuideSnapshot.guideWindow)
                        for offset in stride(from: 0, to: ids.count, by: LiveTVIndexedCache.maximumWindowChannels) {
                            let batch = Array(ids[offset..<min(ids.count, offset + LiveTVIndexedCache.maximumWindowChannels)])
                            programmes += (try? await cache.programs(
                                sourceID: source.id, channelIDs: batch, range: range, limit: 1_000_000, sourceURL: source.url)) ?? []
                        }
                    }
                    LiveTVGuideSnapshotWriter.writeGuide(
                        guideChannels: guide.guideChannels, programmes: programmes, now: now, directory: directory)
                }
                guideSources[index].matchedChannelCount = guide.matchedChannelCount
                guideSources[index].programCount = guide.programCount
                guideSources[index].lastRefresh = Date()
                guideSources[index].phase = .loaded
                lastGuideRefresh = guideSources[index].lastRefresh
            } catch {
                guard revision == request else { return .cancelled }
                if isCancellation(error) {
                    guideSources[index].phase = .idle
                    guidePhase = .idle
                    return .cancelled
                }
                let failure = error as? LiveTVSourceImportError ?? (cache == nil ? .invalidGuide : .cacheFailed)
                guideSources[index].failure = failure
                guideSources[index].phase = .failed
                guideFailure = failure
            }
        }
        guideFailure = guideSources.first { enabledSourceIDs.contains($0.id) && $0.failure != nil }?.failure
        updateGuidePhase()
        if cache != nil {
            let window = requestedGuideWindow ?? (
                channelIDs: Array(model.visibleChannels.prefix(LiveTVIndexedCache.maximumWindowChannels).map(\.id)),
                range: DateInterval(start: model.now, duration: 3 * 3_600)
            )
            return await loadGuideWindowResult(
                channelIDs: window.channelIDs, range: window.range, into: model
            )
        }
        return .completed
    }

    func lineupToLoad() -> LiveTVLineup? {
        let lineup = lineupState?.loadedLineup
        if lineup?.includesAdult == true { mayHoldAdult = true }
        return lineup
    }

    func syncAdultPolicy(into model: LiveTVModel?) {
        guard let model else { return }
        model.allowsAdultChannelsCheck = { [weak self] in
            self?.lineupState?.loadedLineup.includesAdult == true
        }
        model.allowsAdultChannels = lineupState?.loadedLineup.includesAdult == true
    }

    public func removeAdultChannelsUnlessAllowed(from model: LiveTVModel) {
        syncAdultPolicy(into: model)
        guard lineupState?.loadedLineup.includesAdult != true else { return }
        let needsStrip = mayHoldAdult
            || cachedPlaylists.values.contains(where: \.mayContainAdult)
            || cachedServerCatalogs.values.contains(where: \.mayContainAdult)
        guard needsStrip else { return }
        try? publishPlaylists(into: model)
    }

    private func removeAdultUnlessAllowed() {
        guard lineupState?.loadedLineup.includesAdult != true else { return }
        for (id, playlist) in cachedPlaylists where mayHoldAdult || playlist.mayContainAdult {
            cachedPlaylists[id] = playlist.withoutAdult()
        }
        for (id, catalog) in cachedServerCatalogs where mayHoldAdult || catalog.mayContainAdult {
            cachedServerCatalogs[id] = catalog.withoutAdult()
        }
    }

    func adultChannelIDs(among ids: Set<String>) -> Set<String> {
        let rows = sourceChannels.filter { ids.contains($0.id) }
        return Set(rows.map(\.id)).subtracting(LiveTVLineupFilter.withoutAdult(rows).map(\.id))
    }

    private func applyingLineup(
        to read: LiveTVPlaylistImport, source: LiveTVPlaylistSource, model: LiveTVModel
    ) async throws -> (playlist: LiveTVPlaylistImport, result: LiveTVLineupFilter.Result<LiveTVChannel>?) {
        let playlist = await LiveTVModel.detached {
            read.replacingChannels(LiveTVCountryConvention.normalizing(read.channels))
        }
        try Task.checkCancellation()
        guard let lineup = lineupToLoad() else {
            let stripped = await LiveTVModel.detached { playlist.withoutAdult() }
            return (stripped, nil)
        }
        let keeps = lineupKeepIDs(model)
        let preserves = preservesChannelIDs(for: source.id)
        let existing = if let cache, source.id != legacySourceID, !keeps.isEmpty {
            try await cache.existingChannelIDs(playlist, sourceID: source.id)
        } else { [String: String]() }
        return await LiveTVModel.detached {
            let result = LiveTVLineupFilter.apply(
                lineup, to: playlist.channels, keepIDs: keeps,
                scopedID: {
                    let scoped = LiveTVConfiguredSources.scopedChannelID(sourceID: source.id, channelID: $0.id)
                    return existing[scoped] ?? (preserves ? $0.id : scoped)
                },
                audit: LiveTVLineupAudit(source: "playlist"))
            return (playlist.replacingChannels(result.kept, mayContainAdult: lineup.includesAdult), result)
        }
    }

    private func narrowingToLineup(
        _ rows: LiveTVLastSeenSnapshot.Source, _ input: (lineup: LiveTVLineup, keepIDs: Set<String>)?
    ) -> LiveTVLastSeenSnapshot.Source {
        guard let input else {
            let entries = LiveTVLineupFilter.withoutAdult(rows.entries)
            let keptIDs = Set(entries.map(\.channel.id))
            return LiveTVLastSeenSnapshot.Source(
                sourceID: rows.sourceID, accountID: rows.accountID, kind: rows.kind,
                entries: entries, viewerScopeID: rows.viewerScopeID,
                programs: rows.programs?.filter { keptIDs.contains($0.channelID) })
        }
        let entries = LiveTVLineupFilter.narrow(input.lineup, rows.entries, keepIDs: input.keepIDs)
        let keptIDs = Set(entries.map(\.channel.id))
        return LiveTVLastSeenSnapshot.Source(
            sourceID: rows.sourceID, accountID: rows.accountID, kind: rows.kind,
            entries: entries, viewerScopeID: rows.viewerScopeID,
            programs: rows.programs?.filter { keptIDs.contains($0.channelID) })
    }

    func recordLineup(
        sourceID: String, inventory: LiveTVLineupInventory, leftOut: [LiveTVLeftOutChannel],
        summary: LiveTVLineupSummary, kind: String
    ) {
        guard lineupState != nil else { return }
        lineupResults[sourceID] = (inventory, leftOut)
        publishLineupInventory()
        HandoffDiagnostics.emit("LIVE_TV event=lineupApplied " + summary.logFields(source: kind))
    }

    private func publishLineupInventory() {
        lineupState?.record(
            inventory: lineupResults.values.reduce(.empty) { $0.merging($1.inventory) },
            leftOut: lineupResults.values.flatMap(\.leftOut))
    }

    private func lineupKeepIDs(_ model: LiveTVModel) -> Set<String> {
        model.favoriteIDs.union(model.recentChannelIDs)
    }

    private func preservesChannelIDs(for sourceID: String) -> Bool {
        sourceID == legacySourceID || sourceID == "free-us"
    }

    func isCancellation(_ error: any Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? LiveTVSourceImportError) == .cancelled
    }

    private func updatePhases() {
        let enabled = playlistSources.filter { $0.source.isEnabled }
        if enabled.contains(where: { $0.phase == .loaded }) { playlistPhase = .loaded }
        else if !enabled.isEmpty, enabled.allSatisfy({ $0.phase == .failed }) { playlistPhase = .failed }
        else { playlistPhase = .idle }
        updateGuidePhase()
    }

    private func updateGuidePhase() {
        let enabled = guideSources.filter { enabledSourceIDs.contains($0.id) }
        if enabled.contains(where: { $0.phase == .loaded }) { guidePhase = .loaded }
        else if enabled.contains(where: { $0.phase == .failed }) { guidePhase = .failed }
        else { guidePhase = .idle }
    }

    func publishPlaylists(into model: LiveTVModel) throws {
        try frameSpan("import.publishPlaylists") { try publishPlaylistsNow(into: model) }
    }

    private func publishPlaylistsNow(into model: LiveTVModel) throws {
        publishedModel = model
        syncAdultPolicy(into: model)
        removeAdultUnlessAllowed()
        let playlists = playlistSources.filter(\.source.isEnabled).compactMap { status in
            cachedPlaylists[status.id].map { (status.id, $0) }
        }
        let servers = serverSources.filter(\.source.isEnabled).compactMap { cachedServerCatalogs[$0.id] }
        let inputs = publicationInputs()
        let prepared = preparedPublication
        preparedPublication = nil
        if inputs == publishedChannelInputs {
            publishedChannelInputs = inputs
            try publishGuides(into: model)
            return
        }
        let channels: [LiveTVChannel]
        let channelIDs: Set<String>
        if let prepared, prepared.inputs == inputs {
            (channels, channelIDs) = (prepared.channels, prepared.channelIDs)
        } else {
            if playlists.isEmpty, servers.count == 1, generatedChannels.isEmpty {
                channels = servers[0].channels
            } else {
                channels = playlists.flatMap { $0.1.channels } + servers.flatMap(\.channels) + generatedChannels
            }
            channelIDs = Set(channels.map(\.id))
        }
        guard channelIDs.count == channels.count else { throw LiveTVDataError.duplicateChannelID }
        let previousInputs = publishedChannelInputs
        let previousChannelIDs = sourceChannelIDs
        publishedChannelInputs = inputs
        sourceChannelIDs = channelIDs
        let previousChannels = sourceChannels
        let previousPlaylistReferences = playlistSourceIDByChannel
        let previousServerReferences = serverChannelReferences
        let previousConfiguredReferences = configuredSourceIDByChannel
        sourceChannels = channels
        playlistSourceIDByChannel = Dictionary(uniqueKeysWithValues: playlists.flatMap { sourceID, playlist in
            playlist.channels.map { ($0.id, sourceID) }
        })
        if servers.count == 1 {
            serverChannelReferences = servers[0].references
        } else {
            serverChannelReferences = servers.reduce(into: [:]) { result, catalog in
                result.merge(catalog.references) { current, _ in current }
            }
        }
        let serverIDs = serverChannelReferences.mapValues(\.sourceID)
        configuredSourceIDByChannel = playlistSourceIDByChannel.isEmpty ? serverIDs
            : playlistSourceIDByChannel.merging(serverIDs) { current, _ in current }
        for channel in generatedChannels { configuredSourceIDByChannel[channel.id] = channel.configuredSourceID }
        do {
            try publishGuides(into: model)
        } catch {
            if catalogIsAuthorized() {
                publishedChannelInputs = previousInputs
                sourceChannelIDs = previousChannelIDs
                sourceChannels = previousChannels
                playlistSourceIDByChannel = previousPlaylistReferences
                serverChannelReferences = previousServerReferences
                configuredSourceIDByChannel = previousConfiguredReferences
            }
            throw error
        }
    }

    // MARK: Last-seen rows

    private var showsLastSeenRows: Bool {
        serverSources.contains { $0.source.isEnabled && cachedServerCatalogs[$0.id]?.isProvisional == true }
    }

    public func prefetchLastSeen() {
        guard lastSeenRead == nil, let lastSeenStore, catalogIsAuthorized(),
              cachedServerCatalogs.isEmpty, cachedPlaylists.isEmpty else { return }
        lastSeenRead = Task.detached(priority: .userInitiated) { await lastSeenStore.load() }
    }

    private func restoreLastSeen(into model: LiveTVModel) async {
        let read = lastSeenRead
        lastSeenRead = nil
        guard let lastSeenStore, model.channels.isEmpty, cachedPlaylists.isEmpty else { return }
        let remount = !cachedServerCatalogs.isEmpty
        if remount {
            guard !showsLastSeenRows, generatedChannels.isEmpty, retainedRows != nil,
                  sourceChannels.count > LiveTVLastSeenSnapshot.maximumChannels else { return }
        }
        let started = Date()
        let request = serverRevision
        let authorizations = Dictionary(uniqueKeysWithValues: configuration.servers.filter(\.isEnabled).compactMap { source in
            authorizedContext(for: source).map { (source.id, $0.authorizationID) }
        })
        openTrace("lastSeen.readBegin")
        let saved: LiveTVLastSeenSnapshot?
        if remount { saved = retainedRows }
        else if let read { saved = await read.value }
        else { saved = await lastSeenStore.load() }
        openTrace("lastSeen.readDone")
        guard let saved, request == serverRevision, !Task.isCancelled, model.channels.isEmpty,
              (remount || cachedServerCatalogs.isEmpty), ensureCatalogAuthorization(into: model) else { return }
        var restored: [String: LiveTVServerCatalog] = [:]
        let lineup = serverLineupInput(model)
        for source in configuration.servers where source.isEnabled {
            guard let savedRows = saved.sources.first(where: { $0.sourceID == source.id }),
                  let context = authorizedContext(for: source),
                  context.authorizationID == authorizations[source.id],
                  var catalog = LiveTVServerCatalog(
                    lastSeen: narrowingToLineup(savedRows, lineup), source: source, context: context, now: model.now)
            else { continue }
            catalog.mayContainAdult = lineup?.lineup.includesAdult == true
            if remount {
                guard let current = cachedServerCatalogs[source.id], current.kind == context.kind,
                      current.authorizationID == context.authorizationID, current.viewerScopeID == context.viewerScopeID,
                      catalog.references.keys.allSatisfy({ current.references[$0] != nil }) else { return }
            }
            restored[source.id] = catalog
        }
        guard !restored.isEmpty else { return }
        openTrace("lastSeen.catalogBuilt")
        if remount {
            let rows = configuration.servers.compactMap { restored[$0.id] }
            let channels = rows.flatMap(\.channels)
            let programs = rows.flatMap(\.programs)
            beforeCatalogPublication?(configuration, channels)
            guard ensureCatalogAuthorization(into: model) else { return }
            do {
                try model.replaceCatalog(channels: channels, programs: programs, isCompleteLineup: false)
            } catch { return }
            model.setKnownGuideChannels(Set(programs.map(\.channelID)))
            guideRestoration = GuideRestoration(viewport: Self.restorableViewport(saved.viewport, in: model), retained: true)
            openTrace("lastSeen.published")
            await model.prepareCatalog(channels: sourceChannels)
            return
        }
        cachedServerCatalogs = restored
        do {
            try publishPlaylists(into: model)
        } catch {
            cachedServerCatalogs = [:]
            return
        }
        openTrace("lastSeen.published")
        guideRestoration = GuideRestoration(viewport: Self.restorableViewport(saved.viewport, in: model), retained: false)
        HandoffDiagnostics.emit(
            "LIVE_TV event=lastSeenRows channels=\(model.channels.count) elapsed=\(HandoffDiagnostics.ms(started))")
    }

    private static func restorableViewport(
        _ saved: LiveTVGuideViewport?, in model: LiveTVModel
    ) -> LiveTVRestoredGuideViewport? {
        guard let saved, saved.category == model.category,
              saved.favoriteFilterID == model.selectedFavoriteFilterID, saved.sort == model.sort.rawValue,
              model.query.isEmpty, saved.relativeOffset.isFinite,
              let anchor = model.guideRow(for: saved.anchorChannelID) else { return nil }
        return LiveTVRestoredGuideViewport(
            anchor: anchor, relativeOffset: saved.relativeOffset,
            focus: saved.focusedChannelID.flatMap { model.guideRow(for: $0) })
    }

    public func noteGuideViewport(anchor: LiveTVGuideRowID?, relativeOffset: Double) {
        observedGuideViewport = anchor.map { ($0.channelID, relativeOffset) }
    }

    public func noteGuideFocus(_ channelID: String?) {
        observedGuideFocusChannelID = channelID
    }

    private func discardLastSeenRows(into model: LiveTVModel) {
        guard showsLastSeenRows else { return }
        for (id, catalog) in cachedServerCatalogs where catalog.isProvisional {
            cachedServerCatalogs[id] = nil
        }
        try? publishPlaylists(into: model)
    }

    private static let savedRowsAboveViewport = 20

    @discardableResult
    public func saveLastSeen(from model: LiveTVModel) -> Task<Void, Never>? {
        lastSeenSaveTask?.cancel()
        guard let lastSeenStore, catalogIsAuthorized(), !showsLastSeenRows, !isPresentingRetainedRows else { return nil }
        let write = lastSeenStore.prepareSave()
        let request = serverRevision
        let configuration = configuration
        var wanted: [String: Set<String>] = [:]
        var order: [String] = []
        let observed = model.query.isEmpty ? observedGuideViewport : nil
        let anchorIndex = observed.flatMap { observed in
            model.guideChannels.firstIndex { $0.channel.id == observed.anchorChannelID }
        }
        let viewport = observed.flatMap { observed in
            anchorIndex.map { _ in
                LiveTVGuideViewport(
                    anchorChannelID: observed.anchorChannelID, relativeOffset: observed.relativeOffset,
                    focusedChannelID: observedGuideFocusChannelID, category: model.category,
                    favoriteFilterID: model.selectedFavoriteFilterID, sort: model.sort.rawValue)
            }
        }
        let firstSavedIndex = max(0, (anchorIndex ?? 0) - Self.savedRowsAboveViewport)
        for row in model.guideChannels[firstSavedIndex...] {
            guard order.count < LiveTVLastSeenSnapshot.maximumChannels else { break }
            let id = row.channel.id
            guard let reference = serverChannelReferences[id],
                  wanted[reference.sourceID, default: []].insert(id).inserted else { continue }
            order.append(id)
        }
        let references = serverChannelReferences
        let catalogs = cachedServerCatalogs.filter { wanted[$0.key] != nil }
        let browse = model.browseSummary
        let savedAt = model.now
        let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        let task = Task { [weak self] in
            let snapshot: LiveTVLastSeenSnapshot? = await Task.detached(priority: .utility) { () -> LiveTVLastSeenSnapshot? in
                let sources = catalogs.keys.sorted().compactMap { sourceID -> LiveTVLastSeenSnapshot.Source? in
                    guard let catalog = catalogs[sourceID], let ids = wanted[sourceID],
                          let viewerScopeID = catalog.viewerScopeID, !viewerScopeID.isEmpty else { return nil }
                    let entries = catalog.channels.filter { ids.contains($0.id) }
                        .sorted { position[$0.id, default: 0] < position[$1.id, default: 0] }
                        .compactMap { channel -> LiveTVLastSeenSnapshot.Entry? in
                            references[channel.id].map {
                                LiveTVLastSeenSnapshot.Entry(nativeID: $0.channelID, channel: channel)
                            }
                        }
                    guard let accountID = entries.first.flatMap({ references[$0.channel.id]?.accountID }) else {
                        return nil
                    }
                    var perChannel: [String: Int] = [:]
                    let rawPrograms: [LiveTVProgram] = ids.flatMap { catalog.programsByChannel[$0] ?? [] }
                    let sortedPrograms = rawPrograms
                        .filter { $0.end > savedAt }
                        .sorted { lhs, rhs in
                            lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start < rhs.start
                        }
                    var programs: [LiveTVProgram] = []
                    programs.reserveCapacity(sortedPrograms.count)
                    for program in sortedPrograms {
                        let count = perChannel[program.channelID, default: 0]
                        guard count < LiveTVLastSeenSnapshot.maximumProgramsPerChannel else { continue }
                        perChannel[program.channelID] = count + 1
                        programs.append(LiveTVProgram(
                            id: program.id, channelID: program.channelID, title: program.title,
                            subtitle: program.subtitle, start: program.start, end: program.end
                        ))
                    }
                    return .init(
                        sourceID: sourceID, accountID: accountID, kind: catalog.kind,
                        entries: entries, viewerScopeID: viewerScopeID, programs: programs
                    )
                }
                return sources.isEmpty ? nil : LiveTVLastSeenSnapshot(sources: sources, browse: browse, viewport: viewport)
            }.value
            guard let self, !Task.isCancelled, self.catalogIsAuthorized(),
                  request == self.serverRevision, configuration == self.configuration,
                  catalogs.allSatisfy({ sourceID, catalog in
                      guard let source = configuration.servers.first(where: { $0.id == sourceID }),
                            let current = self.authorizedContext(for: source) else { return false }
                      return current.authorizationID == catalog.authorizationID
                          && current.viewerScopeID == catalog.viewerScopeID
                  }) else { return }
            self.retainedRows = snapshot
            await write(snapshot)
        }
        lastSeenSaveTask = task
        return task
    }

    private func publicationInputs(
        replacing replacement: (sourceID: String, catalog: LiveTVServerCatalog)? = nil
    ) -> [PublishedChannelInput] {
        playlistSources.filter(\.source.isEnabled).compactMap { status in
            cachedPlaylists[status.id].map {
                PublishedChannelInput(sourceID: status.id, authorizationID: nil, channels: $0.channels)
            }
        } + serverSources.filter(\.source.isEnabled).compactMap { status in
            (replacement?.sourceID == status.id ? replacement?.catalog : cachedServerCatalogs[status.id]).map {
                PublishedChannelInput(sourceID: status.id, authorizationID: $0.authorizationID, channels: $0.channels)
            }
        } + [PublishedChannelInput(sourceID: "", authorizationID: nil, channels: generatedChannels)]
    }

    func preparePublication(
        replacing sourceID: String, with catalog: LiveTVServerCatalog, into model: LiveTVModel,
        includeFilterIndexes: Bool = true
    ) async {
        let inputs = publicationInputs(replacing: (sourceID, catalog))
        guard inputs != publishedChannelInputs else { return }
        let joined = await Task.detached(priority: .userInitiated) {
            let channels = inputs.flatMap(\.channels)
            return (channels, Set(channels.map(\.id)))
        }.value
        guard !Task.isCancelled, joined.1.count == joined.0.count else { return }
        await model.prepareCatalog(channels: joined.0, includeFilterIndexes: includeFilterIndexes)
        preparedPublication = (inputs, joined.0, joined.1)
    }

    func publishServerGuideBatch(
        incoming: [LiveTVProgram], replacing replaced: Set<String>, from: Date, to: Date,
        dropping dropped: Set<String>, into model: LiveTVModel
    ) throws {
        publishedModel = model
        syncAdultPolicy(into: model)
        guard ensureCatalogAuthorization(into: model) else { throw CancellationError() }
        let adultClean = lineupState?.loadedLineup.includesAdult == true || (
            !mayHoldAdult
                && !cachedPlaylists.values.contains(where: \.mayContainAdult)
                && !cachedServerCatalogs.values.contains(where: \.mayContainAdult)
        )
        guard adultClean, publicationInputs() == publishedChannelInputs else {
            try publishPlaylists(into: model)
            return
        }
        _ = try model.mergeProgramsWindow(
            incoming, replacing: replaced, from: from, to: to, dropping: dropped
        )
        let enabledServers = serverSources.filter(\.source.isEnabled).compactMap { cachedServerCatalogs[$0.id] }
        let serverChannelIDs = enabledServers.reduce(into: Set<String>()) { $0.formUnion($1.programsByChannel.keys) }
        let pendingNativeChannels = serverSources.filter {
            $0.source.isEnabled && $0.availability?.supportsGuide == true && $0.guideFailure != .permissionDenied
        }.compactMap { cachedServerCatalogs[$0.id] }.flatMap(\.pendingGuideChannelIDs)
        model.setKnownGuideChannels(
            Set(selectedSourceByChannel.keys).union(serverChannelIDs).union(generatedChannels.map(\.id))
                .union(generatedPrograms.map(\.channelID)),
            pending: Set(pendingNativeChannels)
        )
        let serverProgramCount = enabledServers.reduce(0) { $0 + $1.programCount }
        matchedChannelCount = selectedSourceByChannel.count
            + serverChannelIDs.union(generatedPrograms.map(\.channelID)).count
        programCount = publishedStandaloneProgramCount + serverProgramCount + generatedPrograms.count
        let activeGuides = guideSources.filter { enabledSourceIDs.contains($0.id) }.compactMap { cachedGuides[$0.id] }
        var earliest = activeGuides.compactMap(\.coverageStart).min()
        var latest = activeGuides.compactMap(\.coverageEnd).max()
        for catalog in enabledServers {
            let bounds = catalog.coverageBounds()
            if let start = bounds.start { earliest = earliest.map { min($0, start) } ?? start }
            if let end = bounds.end { latest = latest.map { max($0, end) } ?? end }
        }
        for program in generatedPrograms {
            earliest = earliest.map { min($0, program.start) } ?? program.start
            latest = latest.map { max($0, program.end) } ?? program.end
        }
        coverageStart = earliest
        coverageEnd = latest
        let availability = guideAvailability.updated(
            to: resolveGuideAvailability(guideChannelCount: matchedChannelCount, hasLibraryChannels: !generatedChannels.isEmpty),
            hasChannels: !sourceChannels.isEmpty)
        if guideAvailability != availability { guideAvailability = availability }
        catalogRevision &+= 1
    }

    private func publishGuides(into model: LiveTVModel) throws {
        openTrace("publish.entry")
        guard ensureCatalogAuthorization(into: model) else { throw CancellationError() }
        let channelIDs = sourceChannelIDs
        var chosen: [String: (
            sourceID: String, method: LiveTVGuideMatchMethod,
            programs: [LiveTVProgram], hasUpcomingListings: Bool
        )] = [:]
        var channelCount = 0
        let localGuideIDsByPlaylist = Dictionary(grouping: guideSources, by: \.playlistSourceID)
            .mapValues { Set($0.map(\.id)) }
        for status in guideSources where enabledSourceIDs.contains(status.id) {
            guard let guide = cachedGuides[status.id] else { continue }
            channelCount += guide.guideChannelCount
            let grouped = Dictionary(grouping: cachedGuideWindows[status.id] ?? guide.programs, by: \.channelID)
            let ownedChannelIDs = channelIDs.filter { playlistSourceIDByChannel[$0] == status.playlistSourceID }
            let matchedIDs = Set(guide.matches.keys).union(grouped.keys).intersection(ownedChannelIDs)
            for channelID in matchedIDs {
                if let manual = mappingOverrides[channelID],
                   localGuideIDsByPlaylist[status.playlistSourceID]?.contains(manual.guideSourceID) == true {
                    guard manual.guideSourceID == status.id,
                          guide.matches[channelID]?.guideChannelID == manual.guideChannelID else { continue }
                }
                let method = guide.matches[channelID]?.method ?? .displayName
                let programs = grouped[channelID] ?? []
                let upcoming = programs.contains {
                    $0.end > model.now && !LiveTVDiscontinuedChannel.isDiscontinuedProgramme(
                        title: $0.title, description: $0.details?.description
                    )
                }
                if let existing = chosen[channelID] {
                    if existing.method == .userConfirmed || (method != .userConfirmed
                        && (existing.hasUpcomingListings || !upcoming)) { continue }
                }
                chosen[channelID] = (status.id, method, programs, upcoming)
            }
        }
        let nativePrograms = serverSources.filter(\.source.isEnabled)
            .compactMap { cachedServerCatalogs[$0.id] }.flatMap(\.programs) + generatedPrograms
        let programs = chosen.values.flatMap(\.programs) + nativePrograms
        guard programs.count <= LiveTVXMLTVParser.maximumRetainedPrograms else {
            throw LiveTVSourceImportError.guideTooLarge
        }
        guard Set(programs.map(\.id)).count == programs.count, programs.allSatisfy({
            channelIDs.contains($0.channelID) && $0.start.timeIntervalSince1970.isFinite
                && $0.end.timeIntervalSince1970.isFinite && $0.start < $0.end
        }) else { throw LiveTVDataError.invalidProgram }
        beforeCatalogPublication?(configuration, sourceChannels)
        guard ensureCatalogAuthorization(into: model) else { throw CancellationError() }
        openTrace("publish.validated")
        let publishedChannels = chosen.isEmpty ? sourceChannels : LiveTVGuideMatcher.channels(sourceChannels) { channel in
            chosen[channel.id].flatMap { cachedGuides[$0.sourceID] }
        }
        openTrace("publish.matched")
        try model.replaceCatalog(channels: publishedChannels, programs: programs, isCompleteLineup: !showsLastSeenRows)
        #if DEBUG
        LiveTVGuideIconDump.record(
            guides: guideSources.filter { enabledSourceIDs.contains($0.id) }.compactMap { cachedGuides[$0.id] },
            playlistChannels: sourceChannels, publishedChannels: publishedChannels
        )
        #endif
        openTrace("publish.replaced")
        if isPresentingRetainedRows || !showsLastSeenRows { guideRestoration = nil }
        model.setProvisionalBrowse(nil)
        let pendingNativeChannels = serverSources.filter {
            $0.source.isEnabled && $0.availability?.supportsGuide == true && $0.guideFailure != .permissionDenied
        }.compactMap { cachedServerCatalogs[$0.id] }.flatMap(\.pendingGuideChannelIDs)
        model.setKnownGuideChannels(
            Set(chosen.keys).union(nativePrograms.map(\.channelID)).union(generatedChannels.map(\.id)),
            pending: Set(pendingNativeChannels)
        )
        var standaloneDiscontinued = Set<String>()
        for (channelID, entry) in chosen {
            guard let guide = cachedGuides[entry.sourceID],
                  let guideChannelID = guide.matches[channelID]?.guideChannelID,
                  guide.discontinuedGuideChannelIDs.contains(guideChannelID),
                  !entry.programs.contains(where: {
                      !LiveTVDiscontinuedChannel.isDiscontinuedProgramme(
                          title: $0.title, description: $0.details?.description
                      )
                  }) else { continue }
            standaloneDiscontinued.insert(channelID)
        }
        standaloneDiscontinuedChannelIDs = standaloneDiscontinued
        syncIndexedDiscontinuedChannels(into: model)
        selectedSourceByChannel = chosen.mapValues(\.sourceID)
        publishedStandaloneProgramCount = chosen.values.reduce(0) { $0 + $1.programs.count }
        guideChannelCount = channelCount
        matchedChannelCount = chosen.count + Set(nativePrograms.map(\.channelID)).count
        programCount = programs.count
        openTrace("publish.bookkept")
        let activeGuides = guideSources.filter { enabledSourceIDs.contains($0.id) }.compactMap { cachedGuides[$0.id] }
        coverageStart = (activeGuides.compactMap(\.coverageStart) + nativePrograms.map(\.start)).min()
        coverageEnd = (activeGuides.compactMap(\.coverageEnd) + nativePrograms.map(\.end)).max()
        let availability = guideAvailability.updated(
            to: resolveGuideAvailability(guideChannelCount: matchedChannelCount, hasLibraryChannels: !generatedChannels.isEmpty),
            hasChannels: !publishedChannels.isEmpty)
        if guideAvailability != availability { guideAvailability = availability }
        catalogRevision &+= 1
    }

    public func restoreCachedCatalog(into model: LiveTVModel, now: Date = Date()) async {
        publishedModel = model
        guard ensureCatalogAuthorization(into: model), let cache else { return }
        do {
            try configuration.validate()
        } catch {
            cacheFailure = .cacheFailed
            return
        }
        cacheFailure = nil
        let allowedSources = Dictionary(uniqueKeysWithValues: configuration.playlists
            .filter(\.isEnabled).map { ($0.id, $0) })
        cachedPlaylists = cachedPlaylists.filter { allowedSources[$0.key] != nil }
        let allowedGuideIDs = Set(guideSources.filter {
            allowedSources[$0.playlistSourceID] != nil && enabledSourceIDs.contains($0.id)
        }.map(\.id))
        cachedGuides = cachedGuides.filter { allowedGuideIDs.contains($0.key) }
        cachedGuideWindows = cachedGuideWindows.filter { allowedGuideIDs.contains($0.key) }
        let request = revision
        do {
            let overrides = try await cache.mappingOverrides()
            guard request == revision, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return }
            replaceMappingOverrides(overrides)
            for source in configuration.playlists where source.isEnabled && cachedPlaylists[source.id] == nil {
                guard request == revision, ensureCatalogAuthorization(into: model) else { return }
                let storedPlaylist = try await cache.playlist(source: source)
                let freshness = try await cache.freshness(kind: "playlist", sourceID: source.id)
                guard request == revision, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return }
                guard let stored = storedPlaylist else { continue }
                let playlist: LiveTVPlaylistImport
                if let lineup = lineupToLoad() {
                    let keeps = lineupKeepIDs(model)
                    playlist = await LiveTVModel.detached {
                        stored.replacingChannels(
                            LiveTVLineupFilter.narrow(lineup, stored.channels, keepIDs: keeps),
                            mayContainAdult: lineup.includesAdult
                        )
                    }
                } else {
                    playlist = await LiveTVModel.detached { stored.withoutAdult() }
                }
                let reviews = try await cache.identityReviews(for: playlist, sourceID: source.id)
                guard request == revision, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return }
                cachedPlaylists[source.id] = playlist
                identityReviews[source.id] = reviews
                if let index = playlistSources.firstIndex(where: { $0.id == source.id }) {
                    playlistSources[index].phase = .loaded
                    playlistSources[index].entryCount = playlist.entryCount
                    playlistSources[index].skippedEntryCount = playlist.skippedEntryCount
                    playlistSources[index].channelCount = playlist.channels.count
                    playlistSources[index].lastRefresh = freshness?.refreshedAt
                }
            }
            for source in configuration.playlists where source.isEnabled {
                guard request == revision, ensureCatalogAuthorization(into: model) else { return }
                guard let playlist = cachedPlaylists[source.id] else { continue }
                let configuredIDs = Set(LiveTVConfiguredSources.guides(for: source).map(\.id))
                if !guideSources.contains(where: {
                    $0.playlistSourceID == source.id && !configuredIDs.contains($0.id)
                }) {
                    try await discoverGuides(in: playlist, source: source)
                }
            }
            for status in guideSources where enabledSourceIDs.contains(status.id) && cachedGuides[status.id] == nil {
                guard request == revision, ensureCatalogAuthorization(into: model) else { return }
                guard let source = allowedSources[status.playlistSourceID],
                      cachedPlaylists[source.id] != nil else { continue }
                let guide = try await cache.guide(
                    sourceID: status.id, sourceURL: status.source.url, provider: status.source.provider,
                    lookbackDays: source.guideLookbackDays, lookaheadDays: source.guideLookaheadDays
                )
                let freshness = try await cache.freshness(kind: "guide", sourceID: status.id)
                guard request == revision, !Task.isCancelled, ensureCatalogAuthorization(into: model) else { return }
                guard let guide else { continue }
                cachedGuides[status.id] = guide
                if let index = guideSources.firstIndex(where: { $0.id == status.id }) {
                    guideSources[index].phase = .loaded
                    guideSources[index].programCount = guide.programCount
                    guideSources[index].matchedChannelCount = guide.matchedChannelCount
                    guideSources[index].lastRefresh = freshness?.refreshedAt
                }
            }
            try publishPlaylists(into: model)
            let window = requestedGuideWindow ?? (
                channelIDs: Array(model.visibleChannels.prefix(LiveTVIndexedCache.maximumWindowChannels).map(\.id)),
                range: DateInterval(start: now, duration: 3 * 3_600)
            )
            await loadGuideWindow(
                channelIDs: window.channelIDs, range: window.range, into: model
            )
            updatePhases()
        } catch {
            if !isCancellation(error) { cacheFailure = .cacheFailed }
        }
    }

    private func migrateGuideWindowChannelIDs(_ migration: [String: String]) {
        guard !migration.isEmpty, let window = requestedGuideWindow else { return }
        var seen: Set<String> = []
        let channelIDs = window.channelIDs.map { migration[$0] ?? $0 }
            .filter { seen.insert($0).inserted }
        guard channelIDs != window.channelIDs else { return }
        windowRevision &+= 1
        requestedGuideWindow = (channelIDs, window.range)
    }

    public static let guideLookback: TimeInterval = 4 * 3_600

    public func loadGuideWindow(
        channelIDs: [String], range: DateInterval, into model: LiveTVModel
    ) async {
        _ = await loadGuideWindowResult(channelIDs: channelIDs, range: range, into: model)
    }

    private func loadGuideWindowResult(
        channelIDs: [String], range: DateInterval, into model: LiveTVModel
    ) async -> ReloadResult {
        guard ensureCatalogAuthorization(into: model), let cache, !channelIDs.isEmpty else { return .completed }
        windowRevision &+= 1
        requestedGuideWindow = (channelIDs, range)
        let windowRequest = windowRevision
        let catalogRequest = revision
        let lookback = DateInterval(start: model.now.addingTimeInterval(-Self.guideLookback), end: model.now)
        // Query disjoint windows separately so intervening days cannot exhaust the result
        // limit before the requested window.
        let ranges = [range, lookback]
        do {
            var windows: [String: [LiveTVProgram]] = [:]
            for status in guideSources where enabledSourceIDs.contains(status.id) {
                guard cachedGuides[status.id] != nil, cachedPlaylists[status.playlistSourceID] != nil else { continue }
                let owned = channelIDs.filter { playlistSourceIDByChannel[$0] == status.playlistSourceID }
                if let inMemory = cachedGuides[status.id]?.programs, !inMemory.isEmpty {
                    let ids = Set(owned)
                    windows[status.id] = inMemory.filter {
                        program in ids.contains(program.channelID) && ranges.contains {
                            program.start < $0.end && program.end > $0.start
                        }
                    }
                } else {
                    var programs: [LiveTVProgram] = []
                    var seen: Set<String> = []
                    for window in ranges {
                        let loaded = try await cache.programs(
                            sourceID: status.id, channelIDs: owned, range: window, sourceURL: status.source.url
                        )
                        programs += loaded.filter { seen.insert($0.id).inserted }
                    }
                    windows[status.id] = programs
                }
                guard windowRequest == windowRevision, catalogRequest == revision, !Task.isCancelled,
                      ensureCatalogAuthorization(into: model) else { return .cancelled }
            }
            cachedGuideWindows = windows
            listedChannelIDs = Set(channelIDs)
            try publishGuides(into: model)
            cacheFailure = nil
        } catch {
            if isCancellation(error) { return .cancelled }
            cacheFailure = .cacheFailed
        }
        return .completed
    }

    public func searchPrograms(
        query: String, range: DateInterval, limit: Int = 100,
        allowedChannelIDs: Set<String>? = nil, catalog: LiveTVModel? = nil
    ) async throws -> [LiveTVProgram] {
        let readings = LiveTVSearchPhrase(query).readings
        for reading in readings {
            let found = try await searchPrograms(
                reading: reading, range: range, limit: limit, allowedChannelIDs: allowedChannelIDs, catalog: catalog
            )
            if !found.isEmpty { return found }
        }
        guard catalogIsAuthorized(), !Task.isCancelled else { throw CancellationError() }
        return []
    }

    private func searchPrograms(
        reading: String, range: DateInterval, limit: Int,
        allowedChannelIDs: Set<String>?, catalog: LiveTVModel?
    ) async throws -> [LiveTVProgram] {
        guard catalogIsAuthorized() else { throw CancellationError() }
        let matcher = LiveTVProgramSearchMatcher(reading)
        let searchText = matcher.tokens.joined(separator: " ")
        guard limit > 0, !matcher.tokens.isEmpty else { return [] }
        guard range.duration > 0, range.duration <= 32 * 86_400,
              range.start.timeIntervalSince1970.isFinite, range.end.timeIntervalSince1970.isFinite else {
            throw LiveTVCacheError.invalidRange
        }
        let request = revision
        let searchRevision = catalogRevision
        let catalog = catalog ?? publishedModel
        let modelRevision = catalog?.catalogRevision
        func checkRequest() throws {
            guard revision == request, searchRevision == catalogRevision, modelRevision == catalog?.catalogRevision,
                  !Task.isCancelled, catalogIsAuthorized() else { throw CancellationError() }
        }
        let logicalAllowed: Set<String>
        let allowed: Set<String>
        var donorRank: [String: Int] = [:]
        if let catalog {
            let known = Set(catalog.channels.map(\.id))
            let eligible = catalog.programmeSearchChannelIDs
            let requested = allowedChannelIDs.map { Set($0.map { catalog.listedChannelID(for: $0) }) } ?? eligible
            logicalAllowed = requested.intersection(known).intersection(eligible)
            let excluded = catalog.hiddenChannelIDs.union(catalog.scanHiddenChannelIDs).union(catalog.guideDiscontinuedChannelIDs)
            var expanded = Set<String>()
            expanded.reserveCapacity(logicalAllowed.count)
            for listedID in logicalAllowed {
                let backing = catalog.listingChannelIDs(for: listedID)
                let healthy = backing.filter { !excluded.contains($0) }
                let chosenIDs = healthy.isEmpty ? [listedID] : healthy
                for (rank, backingID) in chosenIDs.enumerated() {
                    expanded.insert(backingID)
                    if donorRank[backingID] == nil || rank < (donorRank[backingID] ?? Int.max) {
                        donorRank[backingID] = rank
                    }
                }
            }
            allowed = expanded
        } else {
            let known = Set(sourceChannels.map(\.id))
            logicalAllowed = (allowedChannelIDs ?? known).intersection(known)
            allowed = logicalAllowed
        }
        guard !allowed.isEmpty else { return [] }
        let limit = min(limit, LiveTVProgramSearchResults.maximumLimit)
        var results = LiveTVProgramSearchGroups(limit: limit)
        let generatedIDs = Set((catalog?.channels ?? sourceChannels).filter { $0.source == .plozz }.map(\.id))
        let requestedGeneratedIDs = allowed.intersection(generatedIDs)
        let generatedProgramLoader = self.generatedProgramLoader
        let cachedNativeIDs = generatedProgramLoader == nil ? allowed : allowed.subtracting(generatedIDs)

        var lists = catalog?.cachedNativeProgramLists(allowedChannelIDs: cachedNativeIDs) ?? []
        var guideLists: [(source: String, programs: [LiveTVProgram])] = []
        for (source, guide) in cachedGuides where enabledSourceIDs.contains(source) {
            guideLists.append((source, guide.programs))
        }
        for status in serverSources where status.source.isEnabled {
            if let serverCatalog = cachedServerCatalogs[status.id], serverCatalog.programCount > 0 {
                for (channelID, programs) in serverCatalog.programsByChannel where allowed.contains(channelID) {
                    lists.append(programs)
                }
            }
        }
        if generatedProgramLoader == nil { lists.append(generatedPrograms) }
        let selectedSourceByChannel = self.selectedSourceByChannel
        let loaded = await Self.match(
            lists: lists, guideLists: guideLists, selectedSourceByChannel: selectedSourceByChannel,
            allowed: allowed, matcher: matcher, range: range, limit: limit
        )
        try checkRequest()
        results.formUnion(loaded)

        let indexed = try await cache?.searchPrograms(
            query: searchText, sourceIDs: enabledSourceIDs, range: range, limit: limit,
            selectedSourceByChannel: selectedSourceByChannel, allowedChannelIDs: allowed,
            sourceURLs: Dictionary(uniqueKeysWithValues: guideSources.filter {
                enabledSourceIDs.contains($0.id) && cachedPlaylists[$0.playlistSourceID] != nil
            }.map { ($0.id, $0.source.url) })
        )
        try checkRequest()
        for program in indexed ?? [] { results.insert(program, matcher: matcher) }

        try await searchSavedServerGuides(
            searchText: searchText, matcher: matcher, allowed: allowed, range: range, into: &results
        )
        try checkRequest()

        if let generatedProgramLoader, !requestedGeneratedIDs.isEmpty {
            let programs = try await generatedProgramLoader(requestedGeneratedIDs, range, matcher, limit)
            try checkRequest()
            guard programs.count <= limit,
                  programs.allSatisfy({
                      requestedGeneratedIDs.contains($0.channelID)
                          && $0.start.timeIntervalSince1970.isFinite && $0.end.timeIntervalSince1970.isFinite
                          && $0.start < $0.end
                  }) else { throw LiveTVDataError.invalidProgram }
            for program in programs where program.start < range.end && program.end > range.start
                && matcher.matchesAnyField(program) {
                results.insert(program, matcher: matcher)
            }
        }
        try checkRequest()
        let rawSorted = results.sorted
        guard let catalog, !catalog.logicalChannels.isEmpty else { return rawSorted }
        struct LogicalAiringKey: Hashable {
            let channelID: String
            let start: Date
            let end: Date
            let title: String
        }
        var bestByKey: [LogicalAiringKey: (index: Int, rank: Int, program: LiveTVProgram)] = [:]
        var orderedKeys: [LogicalAiringKey] = []
        orderedKeys.reserveCapacity(rawSorted.count)
        for (index, program) in rawSorted.enumerated() {
            let listedID = catalog.listedChannelID(for: program.channelID)
            let remapped = listedID == program.channelID ? program : LiveTVProgram(
                id: program.id, channelID: listedID, title: program.title, subtitle: program.subtitle,
                start: program.start, end: program.end, details: program.details, libraryItem: program.libraryItem
            )
            let key = LogicalAiringKey(
                channelID: listedID, start: program.start, end: program.end,
                title: LiveTVModel.normalized(program.title)
            )
            let rank = donorRank[program.channelID] ?? Int.max
            if let existing = bestByKey[key] {
                if rank < existing.rank {
                    bestByKey[key] = (existing.index, rank, remapped)
                }
            } else {
                orderedKeys.append(key)
                bestByKey[key] = (index, rank, remapped)
            }
        }
        return orderedKeys.compactMap { bestByKey[$0]?.program }
    }

    private func searchSavedServerGuides(
        searchText: String, matcher: LiveTVProgramSearchMatcher, allowed: Set<String>, range: DateInterval,
        into results: inout LiveTVProgramSearchGroups
    ) async throws {
        for source in configuration.servers where source.isEnabled {
            guard serverSources.first(where: { $0.id == source.id })?.availability?.supportsGuide == true,
                  cachedServerCatalogs[source.id] != nil,
                  let context = authorizedContext(for: source),
                  cachedServerCatalogs[source.id]?.authorizationID == context.authorizationID else { continue }
            var nativeIDs: [String] = []
            for id in allowed {
                guard let reference = serverChannelReferences[id], reference.sourceID == source.id,
                      reference.accountID == source.accountID else { continue }
                nativeIDs.append(reference.channelID)
            }
            guard !nativeIDs.isEmpty else { continue }
            let found = (try? await context.provider.searchSavedLiveTVGuide(
                query: searchText, channelIDs: nativeIDs, from: range.start, to: range.end, limit: results.limit
            )) ?? []
            try Task.checkCancellation()
            guard !found.isEmpty, let current = authorizedContext(for: source),
                  current.authorizationID == context.authorizationID,
                  let catalog = cachedServerCatalogs[source.id], catalog.authorizationID == context.authorizationID,
                  let programs = try? catalog.mapPrograms(Array(found.prefix(results.limit)), source: source)
            else { continue }
            for program in programs where allowed.contains(program.channelID)
                && program.start < range.end && program.end > range.start {
                results.insert(program, matcher: matcher)
            }
        }
    }

    private nonisolated static func match(
        lists: [[LiveTVProgram]], guideLists: [(source: String, programs: [LiveTVProgram])],
        selectedSourceByChannel: [String: String], allowed: Set<String>,
        matcher: LiveTVProgramSearchMatcher, range: DateInterval, limit: Int
    ) async -> LiveTVProgramSearchGroups {
        let task = Task.detached(priority: .userInitiated) {
            var results = LiveTVProgramSearchGroups(limit: limit)
            func consider(_ program: LiveTVProgram) {
                guard allowed.contains(program.channelID), program.start < range.end, program.end > range.start,
                      matcher.matchesAnyField(program) else { return }
                results.insert(program, matcher: matcher)
            }
            var scanned = 0
            func stopped() -> Bool {
                scanned &+= 1
                return scanned & 1_023 == 0 && Task.isCancelled
            }
            for programs in lists {
                for program in programs {
                    if stopped() { return results }
                    consider(program)
                }
            }
            for (source, programs) in guideLists {
                for program in programs where selectedSourceByChannel[program.channelID] == source {
                    if stopped() { return results }
                    consider(program)
                }
            }
            return results
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    public func playlistReplayInput(
        channel: LiveTVChannel, program: LiveTVProgram, at now: Date
    ) throws -> LiveChannelInput {
        guard catalogIsAuthorized(), let current = publishedModel?.channel(id: channel.id),
              let interval = current.replayInterval(for: program, at: now),
              current.streamURL == channel.streamURL, current.httpHeaders == channel.httpHeaders,
              let sourceID = playlistSourceIDByChannel[current.id],
              current.configuredSourceID == channel.configuredSourceID,
              current.configuredSourceID == sourceID || (current.configuredSourceID == nil && legacySourceID == sourceID),
              configuration.playlists.contains(where: { $0.id == sourceID && $0.isEnabled }),
              let liveURL = current.streamURL, let template = cachedPlaylists[sourceID]?.replayTemplates[current.id],
              template.availability == current.replayAvailability,
              let url = template.url(liveURL: liveURL, start: program.start, end: program.end, at: now)
        else { throw LiveTVPlaybackPreparationError.archiveUnavailable }
        return .archive(url: url, httpHeaders: current.httpHeaders, requestedDuration: interval.duration)
    }

    public func isProgramSearchResultAvailable(
        _ program: LiveTVProgram, catalog: LiveTVModel
    ) -> Bool {
        let listedID = catalog.listedChannelID(for: program.channelID)
        guard catalogIsAuthorized(), !catalog.effectiveHiddenChannelIDs.contains(listedID),
              let channel = catalog.channel(id: listedID) else { return false }
        let candidates = catalog.backingChannels(for: channel.id)
        return (candidates.isEmpty ? [channel] : candidates).contains { backing in
            guard backing.source == .iptv else { return true }
            if configuration.servers.contains(where: { $0.id == backing.configuredSourceID && $0.isEnabled }) {
                return true
            }
            guard let source = backing.playlistSourceID,
                  configuration.playlists.contains(where: { $0.id == source && $0.isEnabled }),
                  let guide = selectedSourceByChannel[backing.id] else { return false }
            return enabledSourceIDs.contains(guide)
        }
    }

    public func setGeneratedCatalog(
        channels: [LiveTVChannel], programs: [LiveTVProgram], into model: LiveTVModel
    ) throws {
        guard ensureCatalogAuthorization(into: model) else { throw CancellationError() }
        let ids = Set(channels.map(\.id))
        guard ids.count == channels.count, channels.allSatisfy({ $0.source == .plozz }),
              programs.count <= LiveTVXMLTVParser.maximumRetainedPrograms,
              Set(programs.map(\.id)).count == programs.count,
              programs.allSatisfy({
                  ids.contains($0.channelID) && $0.start.timeIntervalSince1970.isFinite
                      && $0.end.timeIntervalSince1970.isFinite && $0.start < $0.end
              }) else {
            throw LiveTVDataError.invalidProgram
        }
        if channels != generatedChannels {
            beforeSourceRefresh?(Set((generatedChannels + channels).compactMap(\.configuredSourceID)))
        }
        let previousChannels = generatedChannels
        let previousPrograms = generatedPrograms
        generatedChannels = channels
        generatedPrograms = programs
        do {
            try publishPlaylists(into: model)
        } catch {
            if catalogIsAuthorized() {
                generatedChannels = previousChannels
                generatedPrograms = previousPrograms
            }
            throw error
        }
    }

    public func importPlaylistFile(
        at url: URL, id: UUID, baseURL: URL? = nil
    ) async throws -> LiveTVPlaylistImport {
        guard let cache else { throw LiveTVSourceImportError.cacheFailed }
        return try await cache.importPlaylistFile(at: url, id: id, baseURL: baseURL)
    }

    public func removeImportedPlaylistFile(id: UUID) async throws {
        guard let cache else { throw LiveTVSourceImportError.cacheFailed }
        try await cache.removeImportedPlaylist(id: id)
    }

    public func mappingChannels(playlistSourceID: String, query: String = "") -> [LiveTVChannel] {
        _ = catalogRevision
        guard catalogIsAuthorized() else { return [] }
        return Array(sourceChannels.lazy.filter {
            $0.playlistSourceID == playlistSourceID
                && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }.prefix(200))
    }

    public func identityCandidateName(_ channelID: String) -> String {
        guard catalogIsAuthorized() else { return "Previously saved channel" }
        return publishedModel?.favoriteChannels.first(where: { $0.id == channelID })?.name
            ?? publishedModel?.hiddenChannels.first(where: { $0.id == channelID })?.name
            ?? "Previously saved channel"
    }

    public func confirmIdentity(sourceID: String, channelID: String, previousChannelID: String) async throws {
        guard catalogIsAuthorized(), let cache, let model = publishedModel,
              sourceChannels.contains(where: { $0.id == channelID && $0.playlistSourceID == sourceID }),
              identityReviews[sourceID]?.contains(where: {
                  $0.channelID == channelID && $0.candidateIDs.contains(previousChannelID)
              }) == true, !sourceChannels.contains(where: { $0.id == previousChannelID }) else {
            throw LiveTVSourceImportError.invalidPlaylist
        }
        let request = revision
        try await cache.confirmIdentity(sourceID: sourceID, channelID: channelID, previousChannelID: previousChannelID)
        guard request == revision, !Task.isCancelled, ensureCatalogAuthorization(into: model) else {
            throw CancellationError()
        }
        guard model.migrateChannelIDs([channelID: previousChannelID]) else { throw LiveTVSourceImportError.cacheFailed }
        await reload(into: model)
    }

    public func guideChannelOptions(sourceID: String, query: String = "") async throws -> [LiveTVGuideChannelOption] {
        guard catalogIsAuthorized() else { throw CancellationError() }
        let request = revision
        guard guideSources.contains(where: { $0.id == sourceID && enabledSourceIDs.contains(sourceID) }) else {
            throw LiveTVSourceImportError.invalidGuide
        }
        if let cache, let source = guideSources.first(where: { $0.id == sourceID })?.source {
            let indexed = try await cache.guideChannels(sourceID: sourceID, query: query, sourceURL: source.url)
            guard request == revision, !Task.isCancelled, catalogIsAuthorized() else { throw CancellationError() }
            if !indexed.isEmpty { return indexed }
        }
        guard let terms = LiveTVGuideChannelOption.searchTerms(query) else { return [] }
        return Array((cachedGuides[sourceID]?.guideChannels ?? [:]).compactMap { id, names -> LiveTVGuideChannelOption? in
            let option = LiveTVGuideChannelOption(id: id, name: names.first ?? id)
            guard LiveTVGuideChannelOption.matchesSearch(
                query: query, terms: terms, names: names, displayID: option.displayID
            ) else { return nil }
            return option
        }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }.prefix(100))
    }

    public func setGuideMapping(
        channelID: String, guideSourceID: String?, guideChannelID: String?
    ) async throws {
        guard catalogIsAuthorized() else { throw CancellationError() }
        guard let cache, let model = publishedModel,
              let channel = sourceChannels.first(where: { $0.id == channelID }) else {
            throw LiveTVSourceImportError.cacheFailed
        }
        let mapping: LiveTVGuideMappingOverride?
        if let guideSourceID, let guideChannelID {
            guard guideSources.contains(where: {
                $0.id == guideSourceID && $0.playlistSourceID == channel.playlistSourceID && enabledSourceIDs.contains($0.id)
            }), !guideChannelID.isEmpty, guideChannelID.utf8.count <= 4_096 else {
                throw LiveTVSourceImportError.invalidGuide
            }
            mapping = LiveTVGuideMappingOverride(guideSourceID: guideSourceID, guideChannelID: guideChannelID)
        } else {
            guard guideSourceID == nil, guideChannelID == nil else { throw LiveTVSourceImportError.invalidGuide }
            mapping = nil
        }
        guard mappingOverrides[channelID] != mapping else { return }
        let request = revision
        try await cache.setMapping(mapping, channelID: channelID)
        guard request == revision, !Task.isCancelled, ensureCatalogAuthorization(into: model) else {
            throw CancellationError()
        }
        var overrides = mappingOverrides
        overrides[channelID] = mapping
        replaceMappingOverrides(overrides)
        try publishGuides(into: model)
        await reload(into: model)
    }

    private func replaceMappingOverrides(_ overrides: [String: LiveTVGuideMappingOverride]) {
        let changedChannels = Set(mappingOverrides.keys).union(overrides.keys).filter {
            mappingOverrides[$0] != overrides[$0]
        }
        let affectedGuides = Set(changedChannels.flatMap {
            [mappingOverrides[$0]?.guideSourceID, overrides[$0]?.guideSourceID].compactMap { $0 }
        })
        for id in affectedGuides {
            cachedGuides[id] = nil
            cachedGuideWindows[id] = nil
            if let index = guideSources.firstIndex(where: { $0.id == id }) {
                guideSources[index].phase = .idle
                guideSources[index].programCount = 0
                guideSources[index].matchedChannelCount = 0
                guideSources[index].lastRefresh = nil
            }
        }
        mappingOverrides = overrides
    }

    @discardableResult
    func ensureCatalogAuthorization(into model: LiveTVModel) -> Bool {
        guard !catalogIsAuthorized() else { return true }
        lastSeenSaveTask?.cancel()
        lastSeenRead?.cancel()
        lastSeenRead = nil
        retainedRows = nil
        guideRestoration = nil
        revision &+= 1
        reloadGeneration &+= 1
        windowRevision &+= 1
        serverRevision &+= 1
        cancelServerGuideRequests()
        configuration = .empty
        lineupResults = [:]
        publishLineupInventory()
        playlistSources = []
        guideSources = []
        serverSources = []
        serverGuideWindows = []
        enabledSourceIDs = []
        playlistPhase = .idle
        guidePhase = .idle
        playlistFailure = nil
        guideFailure = nil
        cachedPlaylists = [:]
        cachedGuides = [:]
        cachedGuideWindows = [:]
        requestedGuideWindow = nil
        listedChannelIDs = []
        serverGuideUse = [:]
        discontinuedChecks = [:]
        cachedServerCatalogs = [:]
        preparedPublication = nil
        model.setProvisionalBrowse(nil)
        generatedChannels = []
        generatedPrograms = []
        sourceChannels = []
        sourceChannelIDs = []
        publishedChannelInputs = []
        playlistSourceIDByChannel = [:]
        configuredSourceIDByChannel = [:]
        serverChannelReferences = [:]
        selectedSourceByChannel = [:]
        publishedStandaloneProgramCount = 0
        identityReviews = [:]
        mappingOverrides = [:]
        guideDiscoveryFailures = [:]
        guideChannelCount = 0
        matchedChannelCount = 0
        programCount = 0
        coverageStart = nil
        coverageEnd = nil
        lastGuideRefresh = nil
        beforeCatalogPublication?(.empty, [])
        standaloneDiscontinuedChannelIDs = []
        model.allowsAdultChannelsCheck = nil
        model.allowsAdultChannels = false
        model.setScanHiddenChannelIDs([])
        model.setIndexedDiscontinuedChannelIDs([])
        do {
            try model.replaceCatalog(channels: [], programs: [])
            model.setKnownGuideChannels([])
        } catch {
            cacheFailure = .cacheFailed
        }
        catalogRevision &+= 1
        return false
    }

    private func discoverGuides(in playlist: LiveTVPlaylistImport, source: LiveTVPlaylistSource) async throws {
        let request = revision
        guideDiscoveryFailures[source.id] = nil
        let configuredGuideIDs = Set(LiveTVConfiguredSources.guides(for: source).map(\.id))
        let oldDiscoveredIDs = Set(guideSources.filter {
            $0.playlistSourceID == source.id && !configuredGuideIDs.contains($0.id)
        }.map(\.id))
        let previousURLs = Dictionary(uniqueKeysWithValues: guideSources.filter {
            oldDiscoveredIDs.contains($0.id)
        }.map { ($0.id, $0.source.url) })
        guideSources.removeAll { oldDiscoveredIDs.contains($0.id) }
        enabledSourceIDs.subtract(oldDiscoveredIDs)
        for (index, url) in playlist.declaredGuideURLs.enumerated() {
            guard !source.guideURLs.contains(where: { LiveTVPlaylistSource.guideURLsShareIdentity($0, url) }) else { continue }
            guard !guideSources.contains(where: { $0.playlistSourceID == source.id && $0.source.url == url }) else { continue }
            guard guideSources.filter({ $0.playlistSourceID == source.id }).count < 32 else {
                guideDiscoveryFailures[source.id] = .guideSourceLimitReached
                continue
            }
            guard LiveTVPlaylistSource.isSupportedURL(url) else {
                guideDiscoveryFailures[source.id] = .invalidGuide
                continue
            }
            let id: String
            if let cache {
                id = try await cache.discoveredGuideSourceID(sourceID: source.id, url: url)
                guard request == revision, !Task.isCancelled else { throw CancellationError() }
            } else {
                id = "\(source.id).declared.\(index)"
            }
            guard !guideSources.contains(where: { $0.id == id }) else { continue }
            if let previousURL = previousURLs[id], previousURL != url {
                cachedGuides[id] = nil
                cachedGuideWindows[id] = nil
            }
            let guide = LiveTVGuideSource(
                id: id, name: "\(source.name) · Playlist guide \(index + 1)", url: url,
                provider: LiveTVGuideSource.provider(for: url)
            )
            guideSources.append(LiveTVGuideSourceStatus(source: guide, playlistSourceID: source.id))
            if !disabledGuideIDs.contains(id) { enabledSourceIDs.insert(id) }
        }
        let retainedIDs = Set(guideSources.map(\.id))
        for id in oldDiscoveredIDs.subtracting(retainedIDs) {
            cachedGuides[id] = nil
            cachedGuideWindows[id] = nil
        }
    }

    func validateCacheBudget() throws {
        var count = 0
        var textBytes = 0
        for guide in cachedGuides.values {
            count += guide.programs.count
            guard count <= LiveTVXMLTVParser.maximumRetainedPrograms else {
                throw LiveTVSourceImportError.guideTooLarge
            }
            for program in guide.programs {
                textBytes += program.title.utf8.count + program.subtitle.utf8.count
                guard textBytes <= LiveTVXMLTVParser.maximumRetainedTextBytes else {
                    throw LiveTVSourceImportError.guideTooLarge
                }
            }
        }
        for catalog in cachedServerCatalogs.values {
            count += catalog.programCount
            textBytes += catalog.programTextBytes
            guard count <= LiveTVXMLTVParser.maximumRetainedPrograms,
                  textBytes <= LiveTVXMLTVParser.maximumRetainedTextBytes else {
                throw LiveTVSourceImportError.guideTooLarge
            }
        }
    }
}

private struct PublishedChannelInput: Equatable, Sendable {
    let sourceID: String
    let authorizationID: String?
    let channels: [LiveTVChannel]
}

@MainActor
public final class LiveTVGuideMotionGate {
    nonisolated static let quietDelay: Duration = .milliseconds(900)
    public nonisolated static let longestWait: Duration = .seconds(8)
    public nonisolated static let longestStop: Duration = .seconds(1)
    private let longestWait: Duration
    private let longestStop: Duration
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var stopWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var deadline: Task<Void, Never>?
    private var stopDeadline: Task<Void, Never>?
    private var quiet: Task<Void, Never>?
    private var isQuiet = true
    private var releasesAtStop = false

    public init(longestWait: Duration = LiveTVGuideMotionGate.longestWait,
                longestStop: Duration = LiveTVGuideMotionGate.longestStop) {
        self.longestWait = longestWait
        self.longestStop = longestStop
    }

    private var movingSources: Set<String> = []

    public func setMoving(_ moving: Bool, source: String) {
        if moving { movingSources.insert(source) } else { movingSources.remove(source) }
        isMoving = !movingSources.isEmpty
    }

    public var isMoving = false {
        didSet {
            guard oldValue != isMoving else { return }
            quiet?.cancel()
            quiet = nil
            if isMoving {
                isQuiet = false
                return
            }
            resumeStopWaiters()
            if releasesAtStop {
                resume()
            }
            quiet = Task { [weak self] in
                try? await LiveTVTimer.sleep(for: Self.quietDelay)
                guard !Task.isCancelled, let self, !self.isMoving else { return }
                self.isQuiet = true
                self.resume()
            }
        }
    }

    public func waitUntilStill() async {
        guard !isQuiet, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !isQuiet, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                waiters[id] = continuation
                armDeadline()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelWaiter(id) }
        }
    }

    public func waitUntilStopped() async {
        guard isMoving, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard isMoving, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                stopWaiters[id] = continuation
                armStopDeadline()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelStopWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        if waiters.isEmpty {
            releasesAtStop = false
            deadline?.cancel()
            deadline = nil
        }
        continuation.resume()
    }

    private func cancelStopWaiter(_ id: UUID) {
        guard let continuation = stopWaiters.removeValue(forKey: id) else { return }
        if stopWaiters.isEmpty {
            stopDeadline?.cancel()
            stopDeadline = nil
        }
        continuation.resume()
    }

    private func resumeStopWaiters() {
        stopDeadline?.cancel()
        stopDeadline = nil
        let resumed = Array(stopWaiters.values)
        stopWaiters.removeAll()
        for waiter in resumed { waiter.resume() }
    }

    private func resume() {
        releasesAtStop = false
        deadline?.cancel()
        deadline = nil
        let resumed = Array(waiters.values)
        waiters.removeAll()
        for waiter in resumed { waiter.resume() }
    }

    private func armDeadline() {
        guard deadline == nil else { return }
        deadline = Task { [weak self, longestWait] in
            try? await LiveTVTimer.sleep(for: longestWait)
            guard !Task.isCancelled, let self else { return }
            if self.isMoving {
                self.releasesAtStop = true
            } else {
                self.resume()
            }
        }
    }

    private func armStopDeadline() {
        guard stopDeadline == nil else { return }
        stopDeadline = Task { [weak self, longestStop] in
            try? await LiveTVTimer.sleep(for: longestStop)
            guard !Task.isCancelled else { return }
            self?.resumeStopWaiters()
        }
    }
}
