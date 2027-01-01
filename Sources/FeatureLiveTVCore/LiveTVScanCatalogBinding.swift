import CoreModels
import Foundation
import Observation

@MainActor
@Observable
public final class LiveTVScanCatalogBinding {
    private static var activeBindings: [String: WeakBinding] = [:]
    public let coordinator: LiveTVChannelScanCoordinator
    public private(set) var issue: LiveTVChannelScanError?
    @ObservationIgnored private let profileID: String
    @ObservationIgnored private let ownershipID = UUID()
    @ObservationIgnored private weak var model: LiveTVModel?
    @ObservationIgnored private let authorization:
        @MainActor (LiveTVSourcesConfiguration) throws -> LiveTVSourceAuthorization
    @ObservationIgnored private let serverProviderResolver: LiveTVServerProviderResolver
    @ObservationIgnored private let includesAdult: @MainActor () -> Bool
    @ObservationIgnored private let serverChannelReferences: @MainActor () -> [String: LiveTVServerChannelReference]
    @ObservationIgnored private var configuration = LiveTVSourcesConfiguration.empty
    @ObservationIgnored private var channels: [LiveTVChannel] = []
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var ownsScan = false
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var preparationID = UUID()
    @ObservationIgnored private var preparedInput: (
        authority: LiveTVSourceAuthorization,
        playlists: [LiveTVPlaylistSource],
        servers: [LiveTVServerSource],
        channels: [LiveTVChannel],
        referenceCount: Int,
        includesAdult: Bool
    )?

    public init(
        profileID: String, model: LiveTVModel,
        coordinator: LiveTVChannelScanCoordinator,
        authorization: @escaping @MainActor (LiveTVSourcesConfiguration) throws -> LiveTVSourceAuthorization,
        includesAdult: @escaping @MainActor () -> Bool = { false },
        serverProviderResolver: @escaping LiveTVServerProviderResolver = { _ in nil },
        serverChannelReferences: @escaping @MainActor () -> [String: LiveTVServerChannelReference] = { [:] }
    ) {
        self.profileID = profileID
        self.model = model
        self.coordinator = coordinator
        self.authorization = authorization
        self.includesAdult = includesAdult
        self.serverProviderResolver = serverProviderResolver
        self.serverChannelReferences = serverChannelReferences
    }

    deinit {
        preparation?.cancel()
        let cleanup: @MainActor @Sendable () -> Void = {
            [coordinator, weak model, profileID, ownershipID] in
            if Self.activeBindings[profileID]?.ownershipID == ownershipID {
                Self.activeBindings.removeValue(forKey: profileID)
            }
            coordinator.deactivate()
            model?.setScanHiddenChannelIDs([])
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { cleanup() }
        } else {
            Task { @MainActor in cleanup() }
        }
    }

    public func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            let previous = Self.activeBindings[profileID]?.value
            if previous !== self { previous?.revokeScan() }
            Self.activeBindings[profileID] = WeakBinding(self)
            ownsScan = true
            bind()
        } else {
            releaseScan()
        }
    }

    public func ensureBound(configuration: LiveTVSourcesConfiguration, channels: [LiveTVChannel]) {
        self.configuration = configuration
        self.channels = channels
        if !ownsScan {
            isActive = false
            setActive(true)
        } else if !isActive {
            setActive(true)
        } else if coordinator.sourceIDs.isEmpty && !coordinator.isPreparingCatalog
                    || preparedInput.map({ $0.includesAdult != includesAdult() }) == true {
            bind()
        }
    }

    public func updateCatalog(_ configuration: LiveTVSourcesConfiguration, channels: [LiveTVChannel]) {
        self.configuration = configuration
        self.channels = channels
        if isActive && ownsScan { bind() }
    }

    public func invalidate(_ sourceIDs: Set<String>) {
        cancelPreparation()
        if coordinator.isPreparingCatalog { coordinator.deactivate() }
        for id in sourceIDs { coordinator.invalidate(sourceID: id) }
    }

    public func deactivate() {
        isActive = false
        releaseScan()
    }

    public func retry() {
        guard isActive && ownsScan else { return }
        bind()
    }

    public func waitUntilPrepared() async {
        await preparation?.value
    }

    public func synchronizeVisibility() {
        model?.setScanHiddenChannelIDs(coordinator.scanHiddenChannelIDs)
    }

    private func clearRuntime() {
        cancelPreparation()
        coordinator.deactivate()
        model?.setScanHiddenChannelIDs([])
    }

    private func revokeScan() {
        ownsScan = false
        clearRuntime()
    }

    private func releaseScan() {
        if Self.activeBindings[profileID]?.value === self {
            Self.activeBindings.removeValue(forKey: profileID)
        }
        revokeScan()
    }

    private final class WeakBinding {
        let ownershipID: UUID
        weak var value: LiveTVScanCatalogBinding?
        init(_ value: LiveTVScanCatalogBinding) {
            self.value = value
            ownershipID = value.ownershipID
        }
    }

    private func bind() {
        do {
            let authority = try authorization(configuration)
            guard authority.profileID == profileID else { throw LiveTVChannelScanError.sourceUnavailable }
            let filteredConfig = authority.filtering(configuration)
            let playlists = filteredConfig.playlists.filter(\.isEnabled)
            let servers = filteredConfig.servers.filter(\.isEnabled)
            let references = serverChannelReferences()
            let includesAdult = self.includesAdult()
            if let input = preparedInput,
               input.authority == authority, input.playlists == playlists, input.servers == servers,
               input.channels == channels, input.referenceCount == references.count,
               input.includesAdult == includesAdult {
                return
            }
            var serverProviders: [(source: LiveTVServerSource, provider: any ServerLiveTVProviding)] = []
            for server in servers {
                if let resolved = serverProviderResolver(server.accountID),
                   resolved.provider.supportsLiveTVChannelScanning {
                    serverProviders.append((server, resolved.provider))
                }
            }
            cancelPreparation()
            coordinator.deactivate()
            coordinator.beginCatalogPreparation()
            issue = nil
            preparedInput = (authority, playlists, servers, channels, references.count, includesAdult)
            let channels = channels
            let profileID = profileID
            let request = preparationID
            let coordinator = coordinator
            let worker = Task.detached(priority: .utility) {
                let channels = includesAdult ? channels : LiveTVLineupFilter.withoutAdult(channels)
                var sources = try playlists.map {
                    try Task.checkCancellation()
                    return try LiveTVChannelScanSource(source: $0, channels: channels)
                }
                for entry in serverProviders {
                    try Task.checkCancellation()
                    let serverScanSource = try LiveTVChannelScanSource(
                        serverSource: entry.source,
                        channels: channels,
                        references: references,
                        provider: entry.provider
                    )
                    if serverScanSource.channelCount > 0 {
                        sources.append(serverScanSource)
                    }
                }
                var catalog = try LiveTVChannelScanCoordinator.prepareCatalog(profileID: profileID, sources: sources)
                catalog.savedRecords = coordinator.loadSavedRecords()
                return catalog
            }
            preparation = Task { [weak self] in
                do {
                    let catalog = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    try Task.checkCancellation()
                    guard let self, self.preparationID == request, self.isActive, self.ownsScan else { return }
                    guard try self.authorization(self.configuration) == authority else {
                        throw LiveTVChannelScanError.sourceUnavailable
                    }
                    guard self.includesAdult() == includesAdult else { return self.bind() }
                    try self.coordinator.bind(catalog)
                    self.preparation = nil
                    self.synchronizeVisibility()
                } catch {
                    guard !Task.isCancelled, let self, self.preparationID == request else { return }
                    self.fail(error)
                }
            }
        } catch {
            fail(error)
        }
    }

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
        preparationID = UUID()
        preparedInput = nil
    }

    private func fail(_ error: Error) {
        let resolved = (error as? LiveTVChannelScanError) ?? .sourceUnavailable
        issue = resolved
        clearRuntime()
        HandoffDiagnostics.emit("LIVE_TV event=scanCatalogUnavailable reason=\(resolved)")
    }
}
