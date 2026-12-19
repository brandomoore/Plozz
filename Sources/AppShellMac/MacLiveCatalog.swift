#if os(macOS)
import CoreModels
import CoreNetworking
import FeatureLiveTVCore
import Foundation
import Observation

/// One activation's server-backed channels. Standalone playlist grants are never inferred.
@MainActor @Observable
final class MacLiveCatalog: AuthenticatedHTTPResourceResolving {
    private weak var root: MacLibrary?
    private let authorization: LiveTVSourceAuthorization
    private let preferences: LiveTVPreferencesStore
    private let viewStore: LiveTVViewSettingsStore
    private(set) var viewSettings: LiveTVViewSettings
    let model: LiveTVPrototypeModel
    private let imports: LiveTVPrototypeImportModel
    private let resolver: LiveTVServerProviderResolver
    private var configuredIdentities: [String: String] = [:]
    private var homeRequest = UUID()
    private(set) var loading = true
    private(set) var failed = false

    init(root: MacLibrary, preferences: LiveTVPreferencesStore) {
        self.root = root
        self.preferences = preferences
        viewStore = LiveTVViewSettingsStore(defaults: root.viewer.defaults, namespace: root.viewer.namespace)
        viewSettings = viewStore.load()
        authorization = .serversOnly(profileID: root.profileID, activation: UUID())
        model = LiveTVPrototypeModel(now: .now, channels: [], preferencesStore: preferences)
        resolver = { [weak root] id in
            guard let owner = root?.source(id), owner.liveTV?.supportsPlayback == true,
                  let provider = try? owner.liveTVProvider(),
                  let kind = LiveTVPrototypeSource(rawValue: owner.provider.kind.rawValue) else { return nil }
            return .init(accountID: id, authorizationID: owner.liveAuthorizationID, kind: kind, provider: provider)
        }
        imports = LiveTVPrototypeImportModel(serverProviderResolver: resolver,
            catalogIsAuthorized: { [weak root] in root?.active == true })
        applyViewSettings()
    }

    func setViewSetting<Value: Equatable>(_ key: WritableKeyPath<LiveTVViewSettings, Value>, to value: Value) {
        guard root?.active == true else { return }
        var settings = viewStore.load()
        if settings[keyPath: key] != value {
            settings[keyPath: key] = value
            viewStore.save(settings)
        }
        viewSettings = settings
        applyViewSettings()
    }

    func reloadViewSettings() {
        guard root?.active == true else { return }
        viewSettings = viewStore.load()
        applyViewSettings()
    }

    private func applyViewSettings() {
        guard model.preferencesIssue == nil else { return }
        model.sort = viewSettings.sortByName ? .name : .channelNumber
        model.cleanChannelNames = viewSettings.cleanChannelNames
    }

    struct GuideUpdate: Equatable {
        let authorizations: [String: String]
        let interval: TimeInterval
    }

    var guideUpdate: GuideUpdate? {
        guard let root, root.active, let interval = viewSettings.guideUpdateInterval.seconds else { return nil }
        let accounts = root.liveTVAccounts.filter { $0.provider.kind == .iptv }
        guard !accounts.isEmpty else { return nil }
        return GuideUpdate(authorizations: Dictionary(uniqueKeysWithValues: accounts.map {
            ($0.account.id, $0.liveAuthorizationID)
        }), interval: interval)
    }

    func updateSavedGuides(_ update: GuideUpdate) async {
        guard guideUpdate == update else { return }
        await LiveTVGuideAutoUpdate.run(
            accountIDs: update.authorizations.keys.sorted(), interval: update.interval,
            resolver: { [resolver] id in
                guard !Task.isCancelled, let context = resolver(id),
                      context.authorizationID == update.authorizations[id] else { return nil }
                return context
            }
        )
    }

    func displaysGuide(_ sourceID: String, for owner: MacLibrary) -> Bool {
        root?.source(owner.account.id) === owner && owner.liveTV?.supportsPlayback == true
            && !owner.liveTVHidden && configuredIdentities[sourceID] == owner.liveAuthorizationID
    }

    func acceptsPreferencesChange(_ notification: Notification) -> Bool {
        preferences.matchesChange(notification)
    }

    private func configure() throws -> [(MacLibrary, LiveTVServerSource)] {
        guard let root, root.active else { throw AppError.accessRestricted }
        var sources: [(MacLibrary, LiveTVServerSource)] = []
        for owner in root.liveTVAccounts {
            do { sources.append((owner, try owner.liveSource())) }
            catch {
                failed = true
                PlozzLog.playback.error("Live TV source is no longer available.")
            }
        }
        try imports.applyConfiguration(.init(servers: sources.map(\.1)), into: model)
        let identities = Dictionary(uniqueKeysWithValues: sources.map { ($1.id, $0.liveAuthorizationID) })
        if identities.contains(where: { id, identity in
            configuredIdentities[id].map { $0 != identity } == true
        }) {
            try imports.setServerProviderResolver(resolver, into: model)
        }
        configuredIdentities = identities
        return sources
    }

    func loadHome() async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        homeRequest = request
        loading = true
        defer { if homeRequest == request { loading = false } }
        failed = false
        let sources: [(MacLibrary, LiveTVServerSource)]
        do { sources = try configure() }
        catch {
            failed = true
            PlozzLog.playback.error("Couldn’t configure Live TV for Home.")
            return
        }
        guard model.preferencesIssue == nil else { return }
        let slots = ConcurrencyLimiter(limit: 4)
        await withTaskGroup(of: Void.self) { group in
            for (owner, source) in sources {
                let identity = owner.liveAuthorizationID
                group.addTask {
                    _ = await slots.runUnlessCancelled {
                        await self.loadPreview(from: owner, source: source, identity: identity, request: request)
                    }
                }
            }
        }
    }

    private func loadPreview(from owner: MacLibrary, source: LiveTVServerSource, identity: String, request: UUID) async {
        func current() -> Bool {
            !Task.isCancelled && homeRequest == request && owner.liveAuthorizationID == identity
                && root?.source(source.accountID) === owner
        }
        func loaded() -> Bool {
            imports.serverSources.contains { $0.source == source && $0.phase == .loaded }
        }
        guard current(), !loaded() else { return }
        do {
            let snapshot = try await preview(from: owner, source: source)
            // A full guide may have arrived while this source's bounded preview was loading.
            guard current(), !loaded() else { return }
            try await publish(snapshot, from: owner, source: source)
        } catch {
            guard current(), !loaded() else { return }
            failed = true
            PlozzLog.playback.error("Couldn’t prepare a Live TV source for Home.")
        }
    }

    private func preview(from owner: MacLibrary, source: LiveTVServerSource) async throws -> ServerLiveTVCatalogSnapshot {
        if let snapshot = owner.livePreview { return snapshot }
        let saved: ServerLiveTVCatalogSnapshot
        let provider = try owner.liveTVProvider()
        if let cached = try await provider.cachedLiveTVCatalog() {
            saved = cached
        } else if owner.provider.kind != .iptv {
            try Task.checkCancellation()
            let discovery = try await owner.guideDiscovery(refresh: false)
            saved = try await .init(channels: discovery.lineup(from: provider),
                                    supportsGuide: discovery.availability.supportsGuide)
        } else {
            throw AppError.invalidResponse
        }
        try Task.checkCancellation()
        let selection = Task.detached(priority: .utility) { [preferences] in
            try HomeLiveTVCatalogProjection.serverPreview(saved.channels, source: source,
                                                         preferences: preferences.load())
        }
        let selected = try await withTaskCancellationHandler { try await selection.value }
            onCancel: { selection.cancel() }
        return .init(channels: selected, supportsGuide: saved.supportsGuide)
    }

    private func publish(_ snapshot: ServerLiveTVCatalogSnapshot, from owner: MacLibrary,
                         source: LiveTVServerSource) async throws {
        let identity = owner.liveAuthorizationID
        guard try owner.liveSource() == source else { throw AppError.accessRestricted }
        let published = await imports.restoreCachedServerCatalogs(into: model, replacing: (source, identity, snapshot))
        try Task.checkCancellation()
        guard try owner.liveSource() == source, owner.liveAuthorizationID == identity else { throw AppError.accessRestricted }
        guard published else { throw AppError.invalidResponse }
    }

    func guide(_ channels: [ServerLiveTVChannel], for owner: MacLibrary,
               supportsGuide: Bool) async throws -> String {
        guard let (_, source) = try configure().first(where: { $0.0 === owner }) else { throw AppError.accessRestricted }
        try await publish(.init(channels: channels, supportsGuide: supportsGuide), from: owner, source: source)
        return source.id
    }

    func loadListings(_ ids: [String], for owner: MacLibrary, from now: Date, force: Bool) async throws {
        let source = try owner.liveSource()
        let identity = owner.liveAuthorizationID
        guard ids.allSatisfy({ imports.serverChannelReferences[$0]?.authorizationID == identity }) else {
            throw AppError.accessRestricted
        }
        await imports.reloadServerGuides(channelIDs: ids, from: now, to: now.addingTimeInterval(7200),
                                         into: model, force: force)
        try Task.checkCancellation()
        guard try owner.liveSource() == source, owner.liveAuthorizationID == identity else { throw AppError.accessRestricted }
        guard let status = imports.serverSources.first(where: { $0.source == source }) else {
            throw AppError.accessRestricted
        }
        if let problem = status.guideFailure ?? status.failure { throw problem }
    }

    // Rendering reads activation state only. Selection rechecks secure storage.
    private func displayProvider(_ id: String) -> LiveTVAuthorizedServerProvider? {
        guard let owner = root?.source(id), !owner.liveTVHidden, owner.liveTV?.supportsPlayback == true,
              let kind = LiveTVPrototypeSource(rawValue: owner.provider.kind.rawValue),
              let provider = owner.provider as? any ServerLiveTVProviding else { return nil }
        return .init(accountID: id, authorizationID: owner.liveAuthorizationID, kind: kind, provider: provider)
    }

    var snapshot: HomeLiveTVSnapshot {
        HomeLiveTVCatalogProjection.snapshot(model: model, imports: imports, profileID: authorization.profileID,
            authorization: authorization, serverAuthorizationID: nil, serverDisplayName: { source in
                root?.source(source.accountID)?.sourceDisplayName(enrolledName: source.name) ?? source.name
            }, serverProvider: { self.displayProvider($0) })
    }

    func route(for id: String) -> HomeLiveTVRoute? {
        guard let reference = imports.serverChannelReferences[id] else { return nil }
        return .init(profileID: authorization.profileID, channelID: id, sourceID: reference.sourceID,
                     accountID: reference.accountID, sourceAuthorizationID: authorization.identity,
                     serverAuthorizationID: reference.authorizationID)
    }

    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        guard let owner = root?.source(locator.accountID) else { throw AppError.accessRestricted }
        _ = try owner.liveTVProvider()
        return try await owner.resolver.resolve(locator)
    }

    func makePreparation() -> LiveTVPlaybackPreparation {
        LiveTVPlaybackPreparation(serverProviderResolver: resolver, authenticatedHTTPResolver: self)
    }

    func reference(for id: String) -> LiveTVServerChannelReference? {
        imports.serverChannelReferences[id]
    }

    func authorizes(_ channel: LiveTVPrototypeChannel, reference: LiveTVServerChannelReference?) -> Bool {
        guard let reference, self.reference(for: channel.id) == reference,
              let route = route(for: channel.id) else { return false }
        return (try? resolve(route)) != nil
    }

    func resolve(_ route: HomeLiveTVRoute) throws -> (MacLibrary, ServerLiveTVChannel) {
        guard model.preferencesIssue == nil, let id = route.accountID, let owner = root?.source(id),
              try owner.liveSource().id == route.sourceID,
              HomeLiveTVCatalogProjection.accepts(route, model: model, imports: imports,
                profileID: authorization.profileID, authorization: authorization,
                serverAuthorizationID: owner.liveAuthorizationID, serverProvider: { self.displayProvider($0) }),
              let reference = imports.serverChannelReferences[route.channelID],
              let channel = model.channel(id: route.channelID) else { throw AppError.accessRestricted }
        return (owner, .init(id: reference.channelID, name: channel.name))
    }

    func watched(_ route: HomeLiveTVRoute) {
        guard (try? resolve(route)) != nil else { return }
        model.tune(route.channelID)
        model.recordWatched(route.channelID)
        model.stop()
    }
}
#endif
