import Foundation
import Observation
import CoreModels
import CoreNetworking

/// The state of the device's connection to a Seerr (Overseerr / Jellyseerr)
/// instance, rendered by Settings.
public enum SeerConnectionPhase: Equatable, Sendable {
    /// Status not yet determined (initial).
    case unknown
    /// No server URL / API key saved — show the entry fields.
    case unconfigured
    /// A connect/test attempt is in flight.
    case connecting
    /// Connected; `summary` is a short label (server version) for the UI.
    case connected(summary: LocalizedStringResource)
    /// A connect/test attempt failed; the message is user-facing.
    case failed(LocalizedStringResource)
}

/// App-level façade for the Seerr integration — the concrete backing for the
/// Home hero's `FeaturedContentProviding` seam plus the Settings connect flow.
///
/// Owns the connection lifecycle (save/test/disconnect + per-profile scoping) and
/// exposes the read paths the app uses: ``trending(limit:)`` for featured hero
/// content, ``search(_:)``, and one-tap ``request(_:)``. Provider-agnostic
/// `MediaItem`s come out, so nothing above this layer imports Seerr types.
///
/// Mirrors `TraktService`'s shape (observable phase, `setActiveProfile`,
/// `refreshStatus`, factory) so it slots into the existing Settings + AppState
/// wiring with no new patterns.
@MainActor
@Observable
public final class SeerService {
    public private(set) var phase: SeerConnectionPhase = .unknown
    /// Changes whenever the adopted connection is replaced. Views can use this
    /// as a reload key without observing the secret-bearing config itself.
    public private(set) var connectionRevision = UUID()
    /// Explicit profile/credential changes invalidate results; remembering a
    /// successful destination changes browsing state without revoking its receipt.
    public var requestAuthorizationGeneration: UInt64 { connectionAttemptGeneration }
    public private(set) var personalRequestsRevision = 0

    @ObservationIgnored private var storedConfig: SeerConfig
    private var config: SeerConfig {
        if let profileSource, profileSource().id != activeProfileID { return .init() }
        return storedConfig
    }
    public private(set) var profileConnections = SeerProfileConnections()
    public private(set) var activeProfileID: String?
    public private(set) var pendingDestination: UUID?
    /// Stable across the permission and profile lookups between picker steps.
    public private(set) var requestPickerID: UUID?
    public private(set) var pendingIntroduction: SeerRequestIntroduction?
    public private(set) var choosingRequestDefault = false
    public private(set) var pendingQualities: [SeerRequestQuality] = []
    static let askForDestination = "ask"
    var requestServers: [MediaRequestServers.Source] = []
    var requestPreference: String?
    var pendingRequestServers: [(id: UUID, server: MediaRequestDestination)] = []
    var pendingAskEachTime: UUID?
    @ObservationIgnored var requestServerRefresh = UUID()
    @ObservationIgnored var requestServerScope: MediaRequestServers?
    @ObservationIgnored var requestServersCurrent: @MainActor @Sendable () -> Bool = { false }
    @ObservationIgnored let requestDefaults: UserDefaults
    public private(set) var storageFailure: LocalizedStringResource?
    @ObservationIgnored private var destinationContinuation: CheckedContinuation<UUID?, Never>?
    @ObservationIgnored private var profileSource: (() -> Profile)?
    @ObservationIgnored private var accountConnectionStore: SeerAccountConnectionStoring = InMemorySeerAccountConnectionStore()
    @ObservationIgnored public var onConnectionsChanged: () -> Void = {}
    @ObservationIgnored public var loginOptions: () -> [SeerLoginOption] = { [] }
    @ObservationIgnored public var embyUsernames: () -> [String] = { [] }
    @ObservationIgnored private var embySetupPassword: String?
    @ObservationIgnored private var embySetupExpiry: Task<Void, Never>?
    private var embySetup: (id: UUID, profile: String, account: Account)?

    public func prepareEmbySignIn(_ session: UserSession, password: String, accounts: [Account]) {
        clearEmbySignIn()
        synchronizeProfile()
        guard session.server.provider == .emby, session.embyConnectGrant == nil,
              !password.isEmpty, let profile = activeProfileID, profileSource?().isKids == false,
              !isConfigured, let account = accounts.first(where: {
                  $0.mediaLinkSourceID == Account.stableID(for: session) && $0.server.baseURL == session.server.baseURL
              }) else { return }
        embySetup = (UUID(), profile, account)
        embySetupPassword = password
        embySetupExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            self?.clearEmbySignIn()
        }
    }

    public func clearEmbySignIn() {
        embySetupExpiry?.cancel()
        embySetupExpiry = nil
        embySetupPassword = nil
        embySetup = nil
    }

    private func permitsEmbySignIn(profile: String, account: Account) -> Bool {
        guard activeProfileID == profile, let current = profileSource?(), current.id == profile,
              !current.isKids, !isConfigured else { return false }
        return setupSources().filter { $0.mediaServerType == 3 }.map(\.scopeID) == [account.connectionScopeKey]
    }

    /// The option captures only identity. Take the password once on explicit sign-in to this destination.
    public func embySetupOption(for destination: URL) -> SeerLoginOption? {
        guard let (id, profile, account) = embySetup, destination.fragment == nil,
              SeerServerIdentity(baseURL: destination) != nil,
              permitsEmbySignIn(profile: profile, account: account) else { return nil }
        return SeerLoginOption(id: account.id, name: account.userName, mediaServerType: 3,
                               serverName: account.server.name, serverURL: account.server.baseURL) { [weak self] url in
            guard let self, url == destination, self.embySetup?.id == id else { throw AppError.unauthorized }
            let revision = self.connectionRevision
            let check: @MainActor @Sendable () throws -> Void = { [weak self] in
                try Task.checkCancellation()
                guard let self, self.connectionRevision == revision,
                      self.permitsEmbySignIn(profile: profile, account: account) else { throw AppError.unauthorized }
            }
            try check()
            let result = try await self.authentication(url).emby(username: account.userName) { [weak self] in
                try check()
                guard let self, self.embySetup?.id == id, let password = self.embySetupPassword else {
                    throw AppError.unauthorized
                }
                self.clearEmbySignIn()
                return password
            }
            try check()
            guard result.mediaUserID?.replacingOccurrences(of: "-", with: "").lowercased()
                    == account.userID.replacingOccurrences(of: "-", with: "").lowercased() else { throw AppError.unauthorized }
            return result
        }
    }
    @ObservationIgnored public var suggestedAddresses: () async throws -> [URL] = { [] }
    public let setupDiscovery = SeerSetupDiscovery()
    @ObservationIgnored public var setupSources: () -> [SeerSetupDiscovery.Source] = { [] }
    @ObservationIgnored public var discoverServers: (SeerDiscovery.Request) -> AsyncStream<DiscoveredSeerServer> = {
        SeerDiscovery(http: SeerAuthentication.makeHTTPClient(timeout: 3)).discover(
            hostHints: $0.hostHints, urlHints: $0.urls,
            includesSubnet: $0.includesSubnet, inspectMethods: true
        )
    }
    @ObservationIgnored public var discoveryMethods: (URL) async throws -> SeerLoginMethods = {
        try await SeerAuthentication(baseURL: $0, http: SeerAuthentication.makeHTTPClient(timeout: 3)).setupMethods()
    }
    @ObservationIgnored public var authentication: (URL) -> SeerAuthentication = { SeerAuthentication(baseURL: $0) }
    @ObservationIgnored public var plexSignIn: ((URL, @escaping @MainActor (URL) -> Void) async throws -> SeerAuthenticatedAccount)?
    /// Retained only for migration and legacy callers. Profile-aware app code
    /// uses `accountConnectionStore`; new profiles never inherit this key.
    @ObservationIgnored private let connectionStore: SeerConnectionStoring
    /// Legacy per-profile credential store, used ONLY to migrate an existing
    /// per-profile connection into the household slot on first launch. `nil` in
    /// contexts with nothing to migrate (tests/previews).
    @ObservationIgnored private let legacyCredentialStore: SeerCredentialStoring?
    @ObservationIgnored private let http: HTTPClient
    @ObservationIgnored let discoveryStatusCoordinator: SeerDiscoveryStatusCoordinator
    /// Invalidates in-flight lifecycle work without changing the revision of the
    /// last successfully adopted connection.
    @ObservationIgnored private var connectionAttemptGeneration: UInt64 = 0

    /// Cached default Radarr/Sonarr servers, used ONLY by the admin (unmapped)
    /// request path to seed `serverId`/`profileId`/`rootFolder` (a mapped user
    /// lets Overseerr apply their own defaults). Each entry is tied to the
    /// connection revision that fetched it.
    @ObservationIgnored private var cachedRadarr: ServerCache?
    @ObservationIgnored private var cachedSonarr: ServerCache?
    @ObservationIgnored private var personalTitleCache: SeerPersonalTitleCache?

    private struct ServerCache {
        let revision: UUID
        let server: SeerServiceServer?
    }

    public init(
        connectionStore: SeerConnectionStoring,
        legacyCredentialStore: SeerCredentialStoring? = nil,
        http: HTTPClient = SeerAuthentication.makeHTTPClient(),
        discoveryStatusResponseBudget: Duration = .seconds(5),
        requestDefaults: UserDefaults = .standard
    ) {
        self.requestDefaults = requestDefaults
        self.connectionStore = connectionStore
        self.legacyCredentialStore = legacyCredentialStore
        self.http = http
        let config = Self.loadConfig(from: connectionStore)
        self.storedConfig = config
        self.discoveryStatusCoordinator = SeerDiscoveryStatusCoordinator(responseBudget: discoveryStatusResponseBudget)
    }

    /// Seerr-specific feeds and settings require a usable Seerr endpoint.
    /// Request controls use `hasRequestDestination` instead.
    public var isConfigured: Bool {
        _ = connectionRevision
        return Self.hasUsableEndpoint(config)
    }

    private var verifiedRequestPermissions: Int?

    /// Display only. Never fetch permissions per poster; submission still rechecks the live user.
    package func showsRequestMark(for item: MediaItem) -> Bool {
        if nativeRequestServer != nil {
            return hasRequestIdentity(for: item) && (item.availability?.isRequestable != false
                || item.availability == .pending || item.availability == .processing)
        }
        guard isConfigured, storageFailure == nil, let connection = profileConnections.selected,
              !connection.requiresRelink, hasRequestIdentity(for: item) else { return false }
        if case .failed = phase { return false }
        if let session = config.session, session.expiresAt <= .now { return false }
        if item.availability == .pending || item.availability == .processing { return true }
        guard item.availability?.isRequestable != false else { return false }
        if let bits = verifiedRequestPermissions ?? config.session?.permissions {
            let rights = SeerRequestPermissions(bits, isTV: item.kind == .series)
            return rights.standard || rights.fourK
        }
        return requestIdentity == .admin
    }

    /// The saved server URL, for pre-filling the Settings field on re-entry.
    public var savedBaseURLString: String? {
        _ = connectionRevision
        return config.baseURL?.absoluteString
    }

    /// Canonical endpoint identity used to bind profile-level Seerr user IDs.
    public var serverIdentity: SeerServerIdentity? {
        _ = connectionRevision
        return config.baseURL.flatMap(SeerServerIdentity.init(baseURL:))
    }

    public var requestIdentity: SeerRequestIdentity {
        let userID = config.session?.userID ?? config.userId
        let server = profileConnections.selected?.requiresRelink == true ? nil : serverIdentity
        return userID.map { .user(id: $0, server: server) } ?? .admin
    }

    public var requestAccountName: String? {
        if preferredRequestDestination == nil && requestDestinations.count > 1 { return nil }
        return nativeRequestServer?.label ?? profileConnections.selected?.accountName
    }

    public var needsAdminConfirmation: Bool {
        isConfigured && nativeRequestServer == nil && !profileConnections.offersChoice
            && config.session == nil && requestIdentity == .admin
    }

    /// Browser URL for managing the title in Seerr. Uses Seerr's public
    /// `/movie/{tmdbId}` and `/tv/{tmdbId}` routes, preserving any reverse-proxy
    /// base path while removing URL credentials, query items, and fragments.
    public func mediaManagementURL(for item: MediaItem) -> URL? {
        _ = connectionRevision
        guard nativeRequestServer == nil, config.isConfigured,
              let mediaType = SeerMapper.requestMediaType(for: item),
              let tmdbID = SeerMapper.tmdbID(for: item),
              tmdbID > 0,
              let baseURL = config.baseURL,
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else { return nil }

        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        var basePath = components.percentEncodedPath
        while basePath.hasSuffix("/") {
            basePath.removeLast()
        }
        components.percentEncodedPath = "\(basePath)/\(mediaType)/\(tmdbID)"
        return components.url
    }

    private var client: SeerClient { SeerClient(config: config, http: http) }

    /// Only this acting user's active requests, never the household request feed.
    public func personallyRequestedTitles(
        identity: SeerRequestIdentity, language: String
    ) async throws -> [MediaItem] {
        guard isConfigured else { return [] }
        guard profileConnections.selected?.requiresRelink != true else { throw AppError.unauthorized }
        guard !identity.requiresRelink(to: serverIdentity) else { throw AppError.unauthorized }
        guard identity != .admin || !refusesAdminRequests() else { throw AppError.unauthorized }
        let revision = connectionRevision
        let client = client
        let userID: Int
        if let mappedID = identity.userID {
            userID = mappedID
        } else {
            userID = try await client.authenticatedUser().id
        }
        guard revision == connectionRevision else { throw CancellationError() }
        guard userID > 0 else { throw AppError.invalidResponse }
        var offset = 0
        var seen = Set<Int>()
        var titles: [String: Set<Int>] = [:]
        while true {
            try Task.checkCancellation()
            let page = try await client.personalRequests(userID: userID, skip: offset)
            guard revision == connectionRevision else { throw CancellationError() }
            guard let total = page.pageInfo.results, total >= offset + page.results.count,
                  !page.results.isEmpty || offset == total else { throw AppError.invalidResponse }
            for request in page.results {
                guard request.requestedBy.id == userID,
                      seen.insert(request.id).inserted else { throw AppError.invalidResponse }
                if ["movie", "tv"].contains(request.media.mediaType), request.status == 1 || request.status == 2,
                   request.media.tmdbId > 0 {
                    titles[request.media.mediaType, default: []].insert(request.media.tmdbId)
                }
            }
            offset += page.results.count
            if offset >= total { break }
        }
        let ordered = ["movie", "tv"].flatMap { type in
            titles[type, default: []].sorted().map { SeerTitleKey(mediaType: type, tmdbID: $0) }
        }
        return try await requestedTitleDetails(ordered, language: language, userID: userID, client: client, revision: revision)
    }

    func requestedTitleDetails(
        _ ordered: [SeerTitleKey], language: String, userID: Int, client: SeerClient, revision: UUID, limit: Int = 4
    ) async throws -> [MediaItem] {
        precondition(limit > 0)
        try Task.checkCancellation()
        guard revision == connectionRevision else { throw CancellationError() }
        let prior = personalTitleCache.flatMap { $0.userID == userID && $0.language == language ? $0.titles : nil }
        personalTitleCache = nil
        return try await withThrowingTaskGroup(of: (Int, SeerTitleDetail).self) { group in
            var items: [(Int, SeerTitleDetail)] = []
            for (index, title) in ordered.enumerated() {
                if index >= limit, let item = try await group.next() { items.append(item) }
                group.addTask { @MainActor in
                    try Task.checkCancellation()
                    guard revision == self.connectionRevision else { throw CancellationError() }
                    let detail = try await client.requestedTitle(title, language: language, previous: prior?[title])
                    try Task.checkCancellation()
                    guard revision == self.connectionRevision else { throw CancellationError() }
                    return (index, detail)
                }
            }
            for try await item in group { items.append(item) }
            try Task.checkCancellation()
            guard revision == connectionRevision else { throw CancellationError() }
            items.sort { $0.0 < $1.0 }
            // Keep only decoded summaries from this verified list, never the large raw detail responses.
            let retained = items.prefix(128).compactMap { index, detail in
                detail.etag == nil ? nil : (ordered[index], detail)
            }
            personalTitleCache = .init(userID: userID, language: language, titles: Dictionary(uniqueKeysWithValues: retained))
            return items.map(\.1.item)
        }
    }

    private static func loadConfig(from store: SeerConnectionStoring) -> SeerConfig {
        guard let connection = store.load() else { return SeerConfig() }
        // Acting user is per-request now, never baked into the connection config.
        return SeerConfig(baseURL: connection.baseURL, apiKey: connection.apiKey, userId: nil)
    }

    private static func hasUsableEndpoint(_ config: SeerConfig) -> Bool {
        config.isConfigured && config.baseURL.flatMap(SeerServerIdentity.init(baseURL:)) != nil
    }

    private static var invalidAddressMessage: LocalizedStringResource {
        "Enter a valid HTTP or HTTPS server address without credentials or a query."
    }

    // MARK: - Lifecycle

    /// Re-scope credentials before probing the active profile's connection.
    public func setActiveProfile(namespace: String?) async {
        synchronizeProfile()
        await refreshStatus()
    }

    public func configureProfiles(
        store: SeerAccountConnectionStoring, profiles: [Profile],
        current: @escaping () -> Profile
    ) {
        accountConnectionStore = store
        profileSource = current
        do {
            _ = try connectionStore.read()
            if let legacyCredentialStore {
                _ = SeerConnectionMigration.migrateIfNeeded(
                    into: connectionStore, legacy: legacyCredentialStore,
                    namespaces: [nil] + profiles.map { Optional($0.id) }
                )
            }
            try store.migrateLegacy(try connectionStore.read(), profiles: profiles)
            storageFailure = nil
        }
        catch {
            PlozzLog.sync.error("Seerr profile connection migration failed")
            storageFailure = "Couldn’t save the Seerr connection."
            phase = .failed("Couldn’t save the Seerr connection.")
        }
        activeProfileID = nil
        synchronizeProfile()
    }

    public func synchronizeProfile() {
        guard let profile = profileSource?(), profile.id != activeProfileID else { return }
        clearEmbySignIn()
        setupDiscovery.reset()
        _ = beginConnectionIntent()
        activeProfileID = profile.id
        if requestServerScope?.profileID != profile.id || profile.isKids { resetRequestServers() }
        loadRequestPreference()
        do {
            profileConnections = try accountConnectionStore.load(profileID: profile.id)
            replaceConfig(with: profileConnections.selected?.config ?? .init())
            phase = storedConfig.isConfigured ? .unknown : .unconfigured
        } catch {
            profileConnections = .init()
            replaceConfig(with: .init())
            PlozzLog.sync.error("Seerr profile connections could not be loaded")
            storageFailure = "Couldn’t read the saved Seerr connections."
            phase = .failed("Couldn’t read the saved Seerr connections.")
        }
    }

    /// End a window's authorization without deleting the profile's saved connections.
    package func retireProfile() {
        clearEmbySignIn()
        setupDiscovery.reset()
        _ = beginConnectionIntent()
        profileSource = nil
        activeProfileID = nil
        profileConnections = .init()
        resetRequestServers()
        replaceConfig(with: .init())
        phase = .unconfigured
    }

    public var setupDiscoveryScope: SeerSetupDiscovery.Scope {
        let sources = setupSources()
        let preferred = profileConnections.setupServer?.canonicalURL ?? savedBaseURLString
        return .init(
            profileID: profileSource?().id ?? activeProfileID, sources: sources,
            preferredURL: preferred.flatMap(URL.init(string:)),
            mediaServerTypes: Set(sources.map(\.mediaServerType) + loginOptions().map(\.mediaServerType))
        )
    }

    public func prepareSetup(force: Bool = false, resolvingAllServers: Bool = false) {
        synchronizeProfile()
        let scope = setupDiscoveryScope
        setupDiscovery.prepare(
            scope: scope, force: force, stopAfterMatch: !resolvingAllServers, discover: discoverServers,
            suggested: suggestedAddresses, methods: discoveryMethods,
            isCurrent: { [weak self] in self?.setupDiscoveryScope == scope }
        )
    }

    public func rememberSetupServer(_ url: URL, expectedProfileID: String) throws {
        synchronizeProfile()
        guard activeProfileID == expectedProfileID else { throw CancellationError() }
        guard let server = SeerServerIdentity(baseURL: url) else { throw AppError.invalidResponse }
        guard profileConnections.setupServer != server else { return }
        var state = profileConnections
        state.setupServer = server
        do {
            try accountConnectionStore.save(state, profileID: expectedProfileID)
        } catch {
            PlozzLog.sync.error("Seerr setup address could not be saved")
            throw error
        }
        // A draft must not adopt credentials or invalidate an authenticated operation.
        profileConnections = state
    }

    public func saveAccount(
        _ account: SeerAuthenticatedAccount, expectedProfileID: String,
        expectedRevision: UUID, replacing: UUID? = nil
    ) throws {
        synchronizeProfile()
        guard activeProfileID == expectedProfileID, connectionRevision == expectedRevision else { throw CancellationError() }
        if case let .session(session) = account.credential, refusesAdminRequests(), session.permissions & 2 != 0 {
            throw AppError.unauthorized
        }
        var state = profileConnections
        if let replacing, !state.connections.contains(where: { $0.id == replacing }) { throw AppError.notFound }
        let existing = state.connections.first(where: { $0.id == replacing })
        var credential = account.credential
        if let existing,
           SeerServerIdentity(baseURL: existing.baseURL) == SeerServerIdentity(baseURL: account.baseURL),
           case let .apiKey(_, userID, userName) = existing.credential,
           case let .apiKey(key, _, _) = credential {
            credential = .apiKey(key: key, userID: userID, userName: userName)
        }
        var saved = SeerAccountConnection(
            id: replacing ?? UUID(), baseURL: account.baseURL,
            name: existing?.name ?? "",
            credential: credential
        )
        if case .apiKey = credential, let existing {
            saved.requiresRelink = existing.requiresRelink
        }
        if replacing == nil, let duplicate = state.connections.first(where: { $0.hasSameIdentity(as: saved) }) {
            saved.id = duplicate.id
            saved.name = duplicate.name
            saved.requiresRelink = duplicate.requiresRelink
        }
        if let prior = state.connections.first(where: { $0.id == saved.id }) {
            if prior.hasSameIdentity(as: saved) {
                saved.movieRequests = prior.movieRequests
                saved.tvRequests = prior.tvRequests
            } else if state.defaultID == saved.id {
                state.useDefaultForRequests = nil
            }
        }
        state.connections.removeAll { $0.id == saved.id }
        state.connections.append(saved)
        state.repairSelection()
        state.configured = true
        state.setupServer = nil
        try persist(state)
    }

    public func setRequestAccount(_ id: UUID?, expectedRevision: UUID) throws {
        synchronizeProfile()
        guard connectionRevision == expectedRevision else { throw CancellationError() }
        var state = profileConnections
        if let id {
            guard state.connections.contains(where: { $0.id == id }) else { throw AppError.notFound }
            state.defaultID = id
        }
        state.rememberLastUsed = false
        state.useDefaultForRequests = id == nil ? nil : true
        try persist(state)
    }

    public func setRequestDefaults(_ defaults: SeerRequestDefaults, connectionID: UUID,
                                   isTV: Bool, expectedRevision: UUID) throws {
        synchronizeProfile()
        guard connectionRevision == expectedRevision else { throw CancellationError() }
        var state = profileConnections
        guard let index = state.connections.firstIndex(where: { $0.id == connectionID }) else { throw AppError.notFound }
        if isTV { state.connections[index].tvRequests = defaults }
        else { state.connections[index].movieRequests = defaults }
        try persist(state)
    }

    public typealias RequestOptions = (movies: SeerRequestOptions, tv: SeerRequestOptions)

    @ObservationIgnored private var optionLoads: [UUID: Task<RequestOptions, Error>] = [:]
    @ObservationIgnored private var preparedOptions: [UUID: (value: RequestOptions, date: ContinuousClock.Instant)] = [:]

    /// Display only. Submission always resolves the current user, servers and profiles again.
    public func preparedRequestOptions(for connectionID: UUID) -> RequestOptions? {
        guard profileSource?().id == activeProfileID, !refusesAdminRequests(),
              let entry = preparedOptions[connectionID], entry.date.duration(to: .now) < .seconds(60)
        else { return nil }
        return entry.value
    }

    public func prepareRequestSettings() async {
        await prepareRequestSettings(verifiedUser: nil)
    }

    private func prepareRequestSettings(verifiedUser: SeerUserDTO?) async {
        synchronizeProfile()
        guard !Task.isCancelled, !refusesAdminRequests(), !profileConnections.offersChoice,
              let connection = profileConnections.selected, !connection.requiresRelink else { return }
        do {
            _ = try await requestOptions(for: connection.id, verifiedUser: verifiedUser)
        } catch is CancellationError {
            return
        } catch {
            PlozzLog.networking.error("Seerr request settings could not be prepared. Opening the page will retry.")
        }
    }

    public func requestOptions(for connectionID: UUID) async throws -> RequestOptions {
        try await requestOptions(for: connectionID, verifiedUser: nil)
    }

    private func requestOptions(for connectionID: UUID, verifiedUser: SeerUserDTO?) async throws -> RequestOptions {
        synchronizeProfile()
        try Task.checkCancellation()
        if let ready = preparedRequestOptions(for: connectionID) { return ready }
        let revision = connectionRevision
        let load: Task<RequestOptions, Error>
        if let existing = optionLoads[connectionID] {
            load = existing
        } else {
            load = Task { @MainActor in
                defer {
                    if self.connectionRevision == revision { self.optionLoads[connectionID] = nil }
                }
                try Task.checkCancellation()
                guard self.connectionRevision == revision else { throw CancellationError() }
                let result = try await self.fetchRequestOptions(for: connectionID, verifiedUser: verifiedUser)
                guard self.connectionRevision == revision else { throw CancellationError() }
                if !result.movies.failed, !result.tv.failed, !self.refusesAdminRequests() {
                    self.preparedOptions[connectionID] = (result, .now)
                }
                return result
            }
            optionLoads[connectionID] = load
        }
        let result = try await load.value
        synchronizeProfile()
        guard !Task.isCancelled, revision == connectionRevision else { throw CancellationError() }
        return result
    }

    private func fetchRequestOptions(for connectionID: UUID, verifiedUser: SeerUserDTO?) async throws -> RequestOptions {
        synchronizeProfile()
        let revision = connectionRevision
        guard let connection = profileConnections.connections.first(where: { $0.id == connectionID }),
              !connection.requiresRelink else { throw AppError.unauthorized }
        let movieDefaults = profileConnections.requestDefaults(for: connection, isTV: false)
        let tvDefaults = profileConnections.requestDefaults(for: connection, isTV: true)
        let config = connection.config
        let client = SeerClient(config: config, http: http)
        let me: SeerUserDTO
        if let verifiedUser, config == self.config { me = verifiedUser }
        else { me = try await client.currentUser() }
        let verify: @MainActor @Sendable () throws -> Void = {
            self.synchronizeProfile()
            guard !Task.isCancelled, revision == self.connectionRevision else { throw CancellationError() }
            guard me.id == (config.session?.userID ?? config.userId ?? 1),
                  !self.refusesAdminRequests() || me.permissions.map({ $0 & 2 == 0 }) == true
            else { throw AppError.unauthorized }
        }
        try verify()
        if profileConnections.selected?.id == connectionID { verifiedRequestPermissions = me.permissions ?? 0 }
        @MainActor @Sendable func load(isTV: Bool) async throws -> SeerRequestOptions {
            try verify()
            let preferences = isTV ? tvDefaults : movieDefaults
            let permissions = SeerRequestPermissions(me.permissions, isTV: isTV)
            var options = SeerRequestOptions()
            do {
                options.servers = try await client.requestServers(isTV: isTV, permissions: permissions)
                try verify()
                if let server = preferences.resolvedServer(in: options.servers)?.server {
                    let details = try await client.serviceDetails(isTV: isTV, server: server)
                    options.profiles = SeerRequestQuality.profiles(in: details)
                } else if preferences.server == .ask && permissions.advanced && options.servers.count > 1 {
                    options.canAskForProfile = true
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                options.failed = true
            }
            try verify()
            return options
        }
        async let movies = load(isTV: false)
        async let tv = load(isTV: true)
        let result = try await (movies, tv)
        try verify()
        // First-use preferences can change without replacing the authenticated connection.
        guard let current = profileConnections.connections.first(where: { $0.id == connectionID }),
              movieDefaults == profileConnections.requestDefaults(for: current, isTV: false),
              tvDefaults == profileConnections.requestDefaults(for: current, isTV: true)
        else { throw CancellationError() }
        return result
    }

    public func removeConnection(_ id: UUID) throws {
        synchronizeProfile()
        var state = profileConnections
        state.connections.removeAll { $0.id == id }
        state.repairSelection()
        state.configured = true
        try persist(state)
    }

    public func users(for connectionID: UUID) async throws -> [SeerUser] {
        synchronizeProfile()
        let revision = connectionRevision
        guard let saved = profileConnections.connections.first(where: { $0.id == connectionID }),
              case .apiKey = saved.credential else { throw AppError.unauthorized }
        var config = saved.config
        config.userId = nil
        return try await users(config: config, revision: revision)
    }

    public func setRequestUser(_ user: SeerUser?, connectionID: UUID) throws {
        synchronizeProfile()
        var state = profileConnections
        guard let index = state.connections.firstIndex(where: { $0.id == connectionID }),
              case let .apiKey(key, _, _) = state.connections[index].credential else { throw AppError.unauthorized }
        if let user {
            guard user.serverIdentity == SeerServerIdentity(baseURL: state.connections[index].baseURL),
                  user.id > 0 else { throw AppError.unauthorized }
        } else if refusesAdminRequests() { throw AppError.unauthorized }
        if state.connections[index].config.userId != user?.id {
            state.connections[index].movieRequests = nil
            state.connections[index].tvRequests = nil
            if state.defaultID == connectionID { state.useDefaultForRequests = nil }
        }
        state.connections[index].credential = .apiKey(key: key, userID: user?.id, userName: user?.name)
        state.connections[index].requiresRelink = false
        try persist(state)
    }

    public func chooseDestination(_ id: UUID?) {
        if id == nil { requestPickerID = nil }
        pendingDestination = nil
        pendingIntroduction = nil
        choosingRequestDefault = false
        pendingQualities = []
        pendingRequestServers = []
        pendingAskEachTime = nil
        let continuation = destinationContinuation
        destinationContinuation = nil
        continuation?.resume(returning: id)
    }

    private func persist(_ state: SeerProfileConnections) throws {
        guard let activeProfileID else { throw AppError.unauthorized }
        try accountConnectionStore.save(state, profileID: activeProfileID)
        onConnectionsChanged()
        storageFailure = nil
        profileConnections = state
        _ = beginConnectionIntent()
        replaceConfig(with: state.selected?.config ?? .init())
        phase = storedConfig.isConfigured ? .unknown : .unconfigured
    }

    /// One-time migration of a legacy per-profile Seerr connection into the shared
    /// household slot. Pass `[nil] + household profile ids` (nil = default/primary
    /// profile). Promotes the first configured connection found; no-op once the
    /// household slot is set. Reloads config + status after a promotion so the app
    /// reflects the now-shared connection immediately.
    @discardableResult
    public func migrateLegacyConnectionIfNeeded(namespaces: [String?]) async -> SeerConnectionMigrationResult {
        guard let legacyCredentialStore else {
            return SeerConnectionMigrationResult(connection: connectionStore.load(), didPromote: false)
        }
        let result = SeerConnectionMigration.migrateIfNeeded(
            into: connectionStore,
            legacy: legacyCredentialStore,
            namespaces: namespaces
        )
        if result.didPromote {
            let attempt = beginConnectionIntent()
            let loaded = Self.loadConfig(from: connectionStore)
            replaceConfig(with: loaded)
            await probe(
                configSnapshot: loaded,
                revision: connectionRevision,
                attempt: attempt
            )
        }
        return result
    }

    /// Re-read the active profile's connections after an out-of-band import.
    ///
    /// Unchanged records do not invalidate a pending sign-in. Legacy callers
    /// without profile configuration still reload the household slot.
    public func reloadConnection() async {
        if profileSource != nil {
            if let profileID = profileSource?().id, profileID == activeProfileID {
                do {
                    guard try accountConnectionStore.load(profileID: profileID) != profileConnections else { return }
                } catch {
                    PlozzLog.sync.error("Seerr profile connections could not be reloaded")
                    storageFailure = "Couldn’t read the saved Seerr connections."
                    return
                }
            }
            activeProfileID = nil
            synchronizeProfile()
            await refreshStatus()
            return
        }
        let attempt = beginConnectionIntent()
        let loaded = Self.loadConfig(from: connectionStore)
        replaceConfig(with: loaded)
        await probe(
            configSnapshot: loaded,
            revision: connectionRevision,
            attempt: attempt
        )
    }

    /// Resolves the current status: probes `/api/v1/status` when a connection is
    /// saved (so the Settings row reflects reachability). Safe to call repeatedly.
    public func refreshStatus() async {
        await probe(
            configSnapshot: config,
            revision: connectionRevision,
            attempt: connectionAttemptGeneration
        )
    }

    /// A single status check can also prepare the selected account's display
    /// options. Submitting a request still rechecks live permissions.
    public func refreshRequestSettings() async {
        synchronizeProfile()
        let revision = connectionRevision
        let attempt = connectionAttemptGeneration
        guard let user = await probe(configSnapshot: config, revision: revision, attempt: attempt),
              !Task.isCancelled, connectionRevision == revision, connectionAttemptGeneration == attempt else { return }
        await prepareRequestSettings(verifiedUser: user)
    }

    /// Validates + saves the household connection ("Connect / Test"). Probes the
    /// server first and only persists when it responds; a bad URL/key surfaces as
    /// `.failed` and nothing is stored.
    public func connect(baseURL: URL, apiKey: String) async {
        synchronizeProfile()
        if let activeProfileID {
            let revision = connectionRevision
            do {
                let account = try await SeerAuthentication(baseURL: baseURL, http: http).apiKey(apiKey)
                try saveAccount(account, expectedProfileID: activeProfileID, expectedRevision: revision)
                await refreshStatus()
            } catch is CancellationError { return }
            catch { phase = .failed(Self.message(for: error)) }
            return
        }
        let attempt = beginConnectionIntent()
        let trial = SeerConfig(baseURL: baseURL, apiKey: apiKey, userId: nil)
        guard trial.isConfigured else {
            phase = .failed("Enter both a server address and an API key.")
            return
        }
        guard trial.baseURL.flatMap(SeerServerIdentity.init(baseURL:)) != nil else {
            phase = .failed(Self.invalidAddressMessage)
            return
        }
        phase = .connecting
        do {
            let status = try await SeerClient(config: trial, http: http).status()
            guard connectionAttemptGeneration == attempt else { return }
            let connection = SeerConnection(baseURL: baseURL, apiKey: trial.apiKey ?? apiKey)
            do {
                try connectionStore.save(connection)
            } catch {
                phase = .failed("Couldn’t save the Seerr connection.")
                return
            }
            replaceConfig(with: trial)
            phase = .connected(summary: Self.summary(from: status))
        } catch {
            guard connectionAttemptGeneration == attempt else { return }
            phase = .failed(Self.message(for: error))
        }
    }

    /// Disconnects: clears the shared household connection and resets to
    /// unconfigured (for the whole household).
    public func disconnect() {
        if profileSource != nil {
            do {
                var empty = SeerProfileConnections()
                empty.configured = true
                try persist(empty)
            } catch { phase = .failed("Couldn’t remove the Seerr connection.") }
            return
        }
        _ = beginConnectionIntent()
        do {
            try connectionStore.clear()
            replaceConfig(with: SeerConfig())
            phase = .unconfigured
        } catch {
            phase = .failed("Couldn’t remove the Seerr connection.")
        }
    }

    @discardableResult
    private func probe(configSnapshot: SeerConfig, revision: UUID, attempt: UInt64) async -> SeerUserDTO? {
        guard configSnapshot.isConfigured else {
            if connectionAttemptGeneration == attempt, connectionRevision == revision {
                phase = .unconfigured
            }
            return nil
        }
        guard Self.hasUsableEndpoint(configSnapshot) else {
            if connectionAttemptGeneration == attempt, connectionRevision == revision {
                phase = .failed(Self.invalidAddressMessage)
            }
            return nil
        }
        phase = .connecting
        do {
            let status = try await SeerClient(config: configSnapshot, http: http).status()
            var verifiedUser: SeerUserDTO?
            if profileSource != nil || configSnapshot.session != nil {
                let me = try await SeerClient(config: configSnapshot, http: http).currentUser()
                guard me.id == (configSnapshot.session?.userID ?? configSnapshot.userId ?? 1) else { throw AppError.unauthorized }
                verifiedUser = me
            }
            guard connectionAttemptGeneration == attempt, connectionRevision == revision else { return nil }
            verifiedRequestPermissions = verifiedUser?.permissions ?? 0
            phase = .connected(summary: Self.summary(from: status))
            return verifiedUser
        } catch {
            guard connectionAttemptGeneration == attempt, connectionRevision == revision else { return nil }
            phase = .failed(Self.message(for: error))
            return nil
        }
    }

    @discardableResult
    private func beginConnectionIntent() -> UInt64 {
        connectionAttemptGeneration &+= 1
        return connectionAttemptGeneration
    }

    private func resetRequestServers() {
        requestServerRefresh = UUID()
        requestServerScope = nil
        requestServersCurrent = { false }
        requestServers = []
        requestPreference = nil
    }

    func requestServersChanged() {
        chooseDestination(nil)
        _ = beginConnectionIntent()
        invalidateRequestCoverage()
    }

    private func invalidateRequestCoverage() {
        connectionRevision = UUID()
        discoveryStatusCoordinator.cancelAll()
    }

    private func replaceConfig(with newConfig: SeerConfig) {
        chooseDestination(nil)
        optionLoads.values.forEach { $0.cancel() }
        optionLoads.removeAll()
        preparedOptions.removeAll()
        verifiedRequestPermissions = nil
        storedConfig = newConfig
        cachedRadarr = nil
        cachedSonarr = nil
        personalTitleCache = nil
        invalidateRequestCoverage()
    }

    private static func summary(from status: SeerStatus) -> LocalizedStringResource {
        if let version = status.version, !version.isEmpty {
            return "Version \(version)"
        }
        return "Connected"
    }

    private static func message(for error: Error) -> LocalizedStringResource {
        if let appError = error as? AppError, appError == .serverUnreachable {
            return "Can’t reach Seerr. Check the address and your connection."
        }
        if let appError = error as? AppError { return appError.userMessage }
        return AppError.unknown("").userMessage
    }

    // MARK: - Discovery

    public func discover(
        _ feed: DiscoverFeed, page: Int = 1, language: String = "en",
        region: String? = Locale.current.region?.identifier, now: Date = Date()
    ) async throws -> DiscoverPage {
        guard Self.hasUsableEndpoint(config) else { throw AppError.unauthorized }
        guard (1...500).contains(page) else { throw AppError.invalidResponse }
        let revision = connectionRevision
        let activeClient = client
        try Task.checkCancellation()
        let chart = DiscoverChartPolicy(feed: feed, language: language, region: region, now: now)
        let result = try await activeClient.discover(chart, page: page, language: language)
        try Task.checkCancellation()
        guard revision == connectionRevision else { throw CancellationError() }
        guard result.page == page, result.totalPages >= 0, result.totalResults >= 0,
              result.results.isEmpty || result.totalPages >= page else {
            throw AppError.invalidResponse
        }
        var seen = Set<String>()
        let candidates: [SeerDiscoverResult]
        if let dates = chart.dates, feed == .upcomingMovies || feed == .upcomingSeries {
            candidates = result.results.filter {
                guard let day = feed == .upcomingMovies ? $0.releaseDate : $0.firstAirDate else { return false }
                return dates.contains(day)
            }
        } else {
            candidates = result.results
        }
        let ranked = chart.ranked(candidates, genres: \.genreIds, countries: \.originCountry,
                                  language: \.originalLanguage, votes: \.voteCount, poster: \.posterPath)
        let items = ranked.filter { $0.adult != true }.compactMap(SeerMapper.mediaItem).filter {
            (feed.kind == nil || $0.kind == feed.kind) && seen.insert($0.id).inserted
        }
        return DiscoverPage(
            items: items,
            nextPage: !ranked.isEmpty && page < min(result.totalPages, 500) ? page + 1 : nil
        )
    }

    /// Featured hero content in upstream order, deduplicated by title identity.
    /// Fetches up to five pages to backfill unmappable/duplicate entries, returning
    /// at most `min(limit, 100)` titles. Empty/repeated content or the reported last
    /// page ends the pool early. Returns `[]` when unconfigured or `limit <= 0`.
    /// Request/decoding failures propagate; cancellation or a replaced connection
    /// discards the whole in-flight pool instead of returning stale partial data.
    public func trending(limit: Int) async throws -> [MediaItem] {
        let activeConfig = config
        let activeRevision = connectionRevision
        guard Self.hasUsableEndpoint(activeConfig), limit > 0 else { return [] }
        let activeClient = SeerClient(config: activeConfig, http: http)
        let candidateLimit = min(limit, 100)
        let maximumPages = 5
        var collected: [MediaItem] = []
        var seenItemIDs: Set<String> = []
        var seenResultIDs: Set<String> = []

        for pageNumber in 1...maximumPages {
            try Task.checkCancellation()
            let page = try await activeClient.trending(page: pageNumber)
            try Task.checkCancellation()
            guard connectionRevision == activeRevision else { throw CancellationError() }
            guard page.page == pageNumber, page.totalPages >= 0, page.totalResults >= 0 else {
                throw AppError.invalidResponse
            }
            guard !page.results.isEmpty else { break }
            guard page.totalPages >= pageNumber else { throw AppError.invalidResponse }

            var madeProgress = false
            for result in page.results {
                try Task.checkCancellation()
                // Rejected titles/people still count as page progress, allowing
                // a wholly unmappable page to backfill from the next one.
                if seenResultIDs.insert("\(result.mediaType.lowercased()):\(result.id)").inserted {
                    madeProgress = true
                }
                guard let item = SeerMapper.mediaItem(from: result),
                      seenItemIDs.insert(item.id).inserted else { continue }
                madeProgress = true
                collected.append(item)
                if collected.count == candidateLimit { return collected }
            }
            guard madeProgress, pageNumber < page.totalPages else { break }
        }
        return collected
    }

    /// Multi-search for movies/TV via Seerr's discovery backend.
    public func search(_ query: String) async throws -> [MediaItem] {
        try await search(query, includePeople: false).items
    }

    public func searchWithPeople(_ query: String) async throws -> MediaSearchPage {
        try await search(query, includePeople: true)
    }

    private func search(_ query: String, includePeople: Bool) async throws -> MediaSearchPage {
        let search = LibrarySearchQuery(query)
        if let source = nativeRequestServer {
            guard !search.text.isEmpty else { return .init() }
            guard requestServersCurrent(), !Task.isCancelled else { throw CancellationError() }
            let revision = connectionRevision
            let items = try await source.provider.searchRequestMedia(search.text)
            guard !Task.isCancelled, revision == connectionRevision, requestServersCurrent() else {
                throw CancellationError()
            }
            return MediaSearchPage(items: items)
        }
        guard Self.hasUsableEndpoint(config), !search.text.isEmpty else { return .init() }
        let activeClient = client
        let revision = connectionRevision
        let authorization = requestAuthorizationGeneration
        func checkScope() throws {
            try Task.checkCancellation()
            guard revision == connectionRevision, authorization == requestAuthorizationGeneration,
                  Self.hasUsableEndpoint(config) else { throw CancellationError() }
        }

        let page = try await activeClient.search(query: search.text)
        try checkScope()
        var items: [MediaItem] = []
        var seen = Set<String>()
        var popularity: [String: Double] = [:]
        func append(_ page: SeerDiscoverPage, matchingYearOnly: Bool) {
            for row in page.results {
                guard let item = SeerMapper.mediaItem(from: row),
                      !matchingYearOnly || search.matchesExplicitYear(item),
                      seen.insert(item.id).inserted else { continue }
                items.append(item)
                popularity[item.id] = row.popularity
            }
        }
        append(page, matchingYearOnly: false)
        var people: [MediaPerson] = []
        var knownForIDs = Set<String>()
        var knownForByPerson: [String: [String]] = [:]
        for row in page.results where includePeople && row.mediaType == "person" && row.adult != true && row.id > 0 {
            guard let name = row.name, search.matchesPerson(name) else { continue }
            let personID = "tmdb:person:\(row.id)"
            people.append(MediaPerson(id: personID, name: name,
                                      imageURL: SeerMapper.imageURL(path: row.profilePath, size: "w185")))
            let fullName = search.matchesFullPersonName(name)
            for credit in row.knownFor ?? [] where !credit.mediaTypeWasOmitted && credit.adult != true {
                guard let item = SeerMapper.mediaItem(from: credit) else { continue }
                knownForByPerson[personID, default: []].append(item.id)
                if fullName { knownForIDs.insert(item.id) }
                if seen.insert(item.id).inserted { items.append(item) }
            }
        }
        if let stem = search.refinementTitle(after: items) {
            do {
                let extra = try await activeClient.search(query: stem)
                try checkScope()
                append(extra, matchingYearOnly: true)
            } catch let error as AppError where !items.isEmpty && !error.deniesLibraryAccess && error != .cancelled {
                PlozzLog.discovery.debug("Seerr year refinement unavailable; retaining literal search matches.")
            }
        }
        try checkScope()
        return MediaSearchPage(items: search.ranked(items, popularityByID: popularity), people: people,
                               knownForIDs: knownForIDs, knownForByPerson: knownForByPerson)
    }

    /// The current request/availability state for a discovery title, fetched fresh
    /// from Seerr by its TMDB id. Lets a discovery detail page refresh itself on
    /// (re)open so a title requested in an earlier visit shows "Requested"/
    /// "Downloading" instead of a stale "Request" seeded from the search result.
    ///
    /// Returns `nil` when unconfigured, when the item isn't a movie/series with a
    /// TMDB id, or when the lookup fails — the caller then just keeps the seeded
    /// state. An untracked (never-requested) title decodes as `.unknown`.
    public func availability(for item: MediaItem) async -> (MediaAvailabilityStatus, Double?)? {
        guard let availability = await requestAvailability(for: item) else { return nil }
        return (availability.status, availability.downloadProgress)
    }

    /// Current title and season-level request coverage. For TV this combines
    /// Seerr's tracked seasons with the complete TMDB season list so Plozz can
    /// offer only seasons that are truly absent or already in flight.
    public func requestAvailability(for item: MediaItem) async -> MediaRequestAvailability? {
        let activeRevision = connectionRevision
        guard hasRequestIdentity(for: item), !Task.isCancelled else { return nil }
        let lookup = requestCoverage
        let result = await lookup.availability(for: item)
        guard !Task.isCancelled, connectionRevision == activeRevision else { return nil }
        return result
    }

    var requestCoverage: RequestCoverage {
        RequestCoverage(seerr: isConfigured && nativeRequestServer == nil ? client : nil,
                        servers: preferredRequestDestination == nil ? requestServers : requestServers.filter {
                            $0.id == requestPreference
                        }, current: requestServersCurrent)
    }

    /// Complete metadata-only episode roster for one TV season. Unlike the
    /// upcoming schedule, Seerr's season endpoint returns past and future
    /// episodes together. Any malformed or internally inconsistent entry fails
    /// the response rather than publishing a truncated authoritative roster.
    public func seasonEpisodeRoster(
        for item: MediaItem,
        seasonNumber: Int
    ) async -> SeasonEpisodeRosterResult {
        let activeConfig = config
        let activeRevision = connectionRevision
        let activeConnectionAttempt = connectionAttemptGeneration
        guard !Task.isCancelled,
              Self.hasUsableEndpoint(activeConfig),
              item.kind == .series,
              seasonNumber >= 0,
              let tmdbID = SeerMapper.tmdbID(for: item),
              tmdbID > 0
        else { return .unavailable }

        let activeClient = SeerClient(config: activeConfig, http: http)
        let captured = await HTTPResponseDiagnostics.capture {
            try await activeClient.tvSeason(tmdbID: tmdbID, seasonNumber: seasonNumber)
        }
        guard !Task.isCancelled, !captured.isCancelled, connectionRevision == activeRevision,
              connectionAttemptGeneration == activeConnectionAttempt else { return .unavailable }
        switch captured.result {
        case .success(let season):
            // TVDB returns a zero-ID empty sentinel even when specials were requested.
            if season.id == 0, season.episodes.isEmpty { return .failed(.notFound) }
            guard let namespace = SeerMapper.episodeIDNamespace(
                for: season, requestedSeason: seasonNumber, seriesTMDbID: tmdbID,
                seriesTVDbID: item.providerID(.tvdb).flatMap(Int.init)
            ) else { return .failed(.wrongSeason) }

            var seenCoordinates: Set<EpisodeCoordinate> = []
            var seenIDs: Set<Int> = []
            var episodes: [SeasonEpisodeMetadata] = []
            episodes.reserveCapacity(season.episodes.count)

            for episode in season.episodes {
                guard episode.id > 0,
                      episode.seasonNumber == seasonNumber,
                      episode.episodeNumber > 0,
                      seenIDs.insert(episode.id).inserted,
                      seenCoordinates.insert(
                        EpisodeCoordinate(
                            seasonNumber: episode.seasonNumber,
                            episodeNumber: episode.episodeNumber
                        )
                      ).inserted
                else { return .failed(.episodeNumbering) }

                let airDate: Date?
                if let rawAirDate = episode.airDate?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawAirDate.isEmpty {
                    guard let parsed = MediaItem.calendarDayReleaseDate(from: rawAirDate) else {
                        return .failed(.invalidAirDate)
                    }
                    airDate = parsed
                } else {
                    airDate = nil
                }

                let trimmedTitle = episode.name?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = trimmedTitle?.isEmpty == false ? trimmedTitle : nil
                episodes.append(
                    SeasonEpisodeMetadata(
                        id: episode.id,
                        seasonNumber: episode.seasonNumber,
                        episodeNumber: episode.episodeNumber,
                        title: title,
                        airDate: airDate,
                        stillURL: SeerMapper.episodeStillURL(path: episode.stillPath)
                    )
                )
            }

            guard !Task.isCancelled,
                  connectionRevision == activeRevision,
                  connectionAttemptGeneration == activeConnectionAttempt
            else {
                return .unavailable
            }
            return .loaded(
                SeasonEpisodeRoster(
                    seriesTMDbID: tmdbID,
                    seasonNumber: seasonNumber,
                    episodeIDNamespace: namespace,
                    episodes: episodes
                )
            )
        case .failure(let error):
            if (error as? URLError)?.code == .cancelled { return .unavailable }
            let reason: SeasonEpisodeRosterFailure = switch error as? AppError {
            case .serverUnreachable: .unreachable
            case .unauthorized, .accessRestricted, .invalidCredentials: .accessDenied
            case .notFound: .notFound
            case .rateLimited: .rateLimited
            case .decoding: .unreadable
            default: .requestFailed
            }
            return .failed(reason, httpStatus: captured.http.last?.httpStatus ?? captured.responses.last?.httpStatus)
        }
    }

    private struct EpisodeCoordinate: Hashable {
        let seasonNumber: Int
        let episodeNumber: Int
    }

    // MARK: - Users

    /// All Seerr users, for the "requests are made as" mapping in Settings.
    /// Fetched as **admin** (the acting user only matters for `request`), paged to
    /// completion, and sorted by display name. Returns `[]` when unconfigured.
    public func users() async throws -> [SeerUser] {
        let activeConfig = config
        let activeRevision = connectionRevision
        guard Self.hasUsableEndpoint(activeConfig) else { return [] }
        if let session = activeConfig.session {
            return [SeerUser(id: session.userID, name: session.name, serverIdentity: serverIdentity)]
        }
        var adminConfig = activeConfig
        adminConfig.userId = nil
        return try await users(config: adminConfig, revision: activeRevision)
    }

    private func users(config activeConfig: SeerConfig, revision activeRevision: UUID) async throws -> [SeerUser] {
        let activeClient = SeerClient(config: activeConfig, http: http)
        let activeServerIdentity = activeConfig.baseURL.flatMap(SeerServerIdentity.init(baseURL:))
        var collected: [SeerUserDTO] = []
        var skip = 0
        let take = 100
        while true {
            let page = try await activeClient.users(take: take, skip: skip)
            synchronizeProfile()
            guard connectionRevision == activeRevision else { throw CancellationError() }
            collected.append(contentsOf: page.results)
            skip += page.results.count
            // Terminate on an empty/short page always. When the server reports a
            // total (`pageInfo.results`), also stop once we've collected it. Do NOT
            // fall back to `collected.count` as the total — that would make the
            // "collected >= total" check trivially true and stop after page one for
            // any payload missing `pageInfo`.
            if page.results.isEmpty || page.results.count < take { break }
            if let total = page.pageInfo?.results, collected.count >= total { break }
            if skip > 5000 { break } // safety cap for pathological instances
        }
        return collected
            .map {
                SeerUser.from(
                    $0,
                    baseURL: activeConfig.baseURL,
                    serverIdentity: activeServerIdentity
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Requests

    /// Whether an UNMAPPED request — one that would run as the unrestricted
    /// Seerr admin — must be refused.
    ///
    /// Set while an enforced Kids Profile is active. A Kids Profile that never
    /// got a Seerr user mapped otherwise fell through to the admin path, so a
    /// child could request anything at all with the household's full permissions,
    /// quota and approval bypass — the one restriction people would most assume
    /// a "Kids Profile" already had.
    ///
    /// Enforced HERE rather than in the views: every request funnels through this
    /// method, and the detail/search screens reach it by several routes.
    ///
    /// A live closure rather than a stored flag, so it can't go stale: the answer
    /// depends on the ACTIVE profile, which changes without this service being
    /// told. Defaults to "allowed" so tests and previews behave normally.
    @ObservationIgnored
    public var refusesAdminRequests: () -> Bool = { false }

    private func introductionScope(
        for servers: [SeerRequestQuality], client: SeerClient, isTV: Bool,
        verify: () throws -> Void
    ) async throws -> SeerRequestIntroduction.Scope {
        // Standard and 4K alone are presented as quality, not named servers.
        guard servers.contains(where: { $0.serverName != nil }) else { return .quality }
        if Set(servers.map(\.is4k)).count > 1 { return .serverAndQuality }
        // A same-tier server list doesn't say whether the next step will offer profiles.
        // Probe only on first use; the chosen server is still validated after selection.
        for server in servers.compactMap(\.server) {
            try verify()
            do {
                let details = try await client.serviceDetails(isTV: isTV, server: server)
                if details.profiles.count > 1 { return .serverAndQuality }
            } catch let error as AppError where !error.deniesLibraryAccess && !error.interruptsAccountReads {
                PlozzLog.networking.error("Could not check quality choices for a Seerr server before selection.")
            }
        }
        return .server
    }

    private func chooseRequestOption(pickerID: UUID, qualities: [SeerRequestQuality],
                                     introduction: SeerRequestIntroduction?, choosingDefault: Bool) async -> UUID? {
        let selectionID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, destinationContinuation == nil,
                      requestPickerID == nil || requestPickerID == pickerID else {
                    continuation.resume(returning: nil)
                    return
                }
                destinationContinuation = continuation
                requestPickerID = pickerID
                pendingIntroduction = introduction
                choosingRequestDefault = choosingDefault
                pendingQualities = qualities
                pendingDestination = selectionID
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.pendingDestination == selectionID else { return }
                self?.chooseDestination(nil)
            }
        }
    }

    /// Requests a title, asking for server and profile only when enabled and needed.
    ///
    /// - **Mapped user:** without an explicit choice, omits overrides so Seerr
    ///   applies *that user's* defaults (never silently seeds the admin default —
    ///   that would file under the user with the admin's server/profile).
    /// - **Admin (unmapped):** seeds the default Radarr/Sonarr server itself, since
    ///   Seerr won't apply defaults for an omitted body with no user context.
    ///
    /// Returns a ``SeerRequestOutcome`` — success carries the resulting
    /// availability (`.pending` = created, awaiting approval), failure a specific
    /// user-facing reason. Never throws; transport errors map to `.unreachable`.
    @discardableResult
    public func request(
        _ item: MediaItem,
        seasons: [Int]? = nil,
        identity: SeerRequestIdentity = .admin,
        isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async -> SeerRequestOutcome {
        // Snapshot first. Requests already in flight are intentionally allowed to
        // finish against this endpoint after a reconnect, but a mapping must
        // match this captured endpoint before any HTTP/default lookup occurs.
        guard !Task.isCancelled, isCurrent() else { return .failure(.cancelled) }
        synchronizeProfile()
        let requestProfileID = activeProfileID
        let selectionGeneration = connectionAttemptGeneration
        let pickerID = UUID()
        var openedPicker = false
        func pick(_ qualities: [SeerRequestQuality] = [], introduction: SeerRequestIntroduction? = nil,
                  choosingDefault: Bool = false) async -> UUID? {
            guard !openedPicker || requestPickerID == pickerID else { return nil }
            openedPicker = true
            return await chooseRequestOption(pickerID: pickerID, qualities: qualities,
                                             introduction: introduction, choosingDefault: choosingDefault)
        }
        func closePicker() {
            if requestPickerID == pickerID { requestPickerID = nil }
        }
        defer { closePicker() }
        let destinations = requestDestinations
        var destination = preferredRequestDestination
        var newPreference: String?
        if destination == nil, !destinations.isEmpty,
           destinations.count > 1 || (requestPreference != nil && requestPreference != Self.askForDestination) {
            guard requestPickerID == nil else { return .failure(.cancelled) }
            let choices = destinations.map { (id: UUID(), server: $0) }
            let askID = UUID()
            let firstChoice = requestPreference != Self.askForDestination
            pendingRequestServers = choices
            pendingAskEachTime = firstChoice ? askID : nil
            var choice = await pick()
            let askEachTime = choice == askID
            if askEachTime, requestPickerID == pickerID, selectionGeneration == connectionAttemptGeneration {
                pendingRequestServers = choices
                choice = await pick()
            }
            synchronizeProfile()
            guard !Task.isCancelled, isCurrent(), requestPickerID == pickerID, activeProfileID == requestProfileID,
                  selectionGeneration == connectionAttemptGeneration,
                  let chosen = choices.first(where: { $0.id == choice })?.server else { return .failure(.cancelled) }
            destination = chosen
            if firstChoice { newPreference = askEachTime ? Self.askForDestination : chosen.id }
        }
        if let source = requestServers.first(where: { $0.id == (destination ?? destinations.first)?.id }) {
            let outcome = await submitNativeRequest(item, seasons: seasons, source: source,
                                                    picker: openedPicker ? pickerID : nil, isCurrent: isCurrent)
            if case .failure = outcome { return outcome }
            if let newPreference {
                rememberRequestDestination(newPreference)
                if newPreference == source.id { invalidateRequestCoverage() }
            }
            personalRequestsRevision &+= 1
            NotificationCenter.default.post(name: .personalRequestsDidChange, object: nil)
            if source.id != nativeRequestServer?.id {
                return .successElsewhere("Request sent to \(source.label).")
            }
            return outcome
        }
        var selected = profileConnections.selected
        if profileSource != nil, profileConnections.offersChoice {
            guard requestPickerID == nil || requestPickerID == pickerID else { return .failure(.unknown("Choose a Seerr connection first.")) }
            let choice = await pick()
            synchronizeProfile()
            guard !Task.isCancelled, requestPickerID == pickerID, requestProfileID == activeProfileID,
                  selectionGeneration == connectionAttemptGeneration,
                  let choice, let connection = profileConnections.connections.first(where: { $0.id == choice })
            else { return .failure(.cancelled) }
            selected = connection
        }
        let activeConfig = profileSource == nil ? config : selected?.config ?? .init()
        if selected?.requiresRelink == true { return .failure(.mappingNeedsRelink) }
        let isOtherDestination = selected?.id != profileConnections.selected?.id
        let activeRevision = connectionRevision
        let identity: SeerRequestIdentity = profileSource == nil ? identity
            : activeConfig.userId.map { .user(id: $0, server: activeConfig.baseURL.flatMap(SeerServerIdentity.init(baseURL:))) } ?? .admin
        guard activeConfig.isConfigured else { return .failure(.unknown("Seerr isn’t connected.")) }
        let activeServerIdentity = activeConfig.baseURL.flatMap(SeerServerIdentity.init(baseURL:))
        guard activeServerIdentity != nil else {
            return .failure(
                .unknown("The saved Seerr server address is invalid. Update it in Settings.")
            )
        }
        guard !identity.requiresRelink(to: activeServerIdentity) else {
            return .failure(.mappingNeedsRelink)
        }
        if refusesAdminRequests(),
           activeConfig.session.map({ $0.permissions & 2 != 0 }) ?? (identity == .admin) {
            return .failure(.unknown("Ask a grown-up to request this."))
        }
        guard let mediaType = SeerMapper.requestMediaType(for: item),
              let tmdbID = SeerMapper.tmdbID(for: item)
        else { return .failure(.unknown("This title can’t be requested.")) }

        let isTV = mediaType == "tv"
        let requestedSeasons = seasons.map { Array(Set($0.filter { $0 > 0 })).sorted() }
        if isTV, let requestedSeasons, requestedSeasons.isEmpty {
            return .failure(.unknown("Choose at least one season to request."))
        }
        let activeClient = SeerClient(config: activeConfig, http: http)
        let actingUserID = identity.userID

        let seedDefaults = identity == .admin && activeConfig.session == nil
        func defaultServer() async -> SeerServiceServer? {
            isTV ? await defaultSonarr(using: activeClient, revision: activeRevision, useCache: !isOtherDestination)
                : await defaultRadarr(using: activeClient, revision: activeRevision, useCache: !isOtherDestination)
        }
        func verify(_ user: SeerUserDTO) throws {
            synchronizeProfile()
            guard !Task.isCancelled, isCurrent(), !openedPicker || requestPickerID == pickerID,
                  requestProfileID == activeProfileID, activeRevision == connectionRevision,
                  selectionGeneration == connectionAttemptGeneration else { throw CancellationError() }
            guard user.id == (activeConfig.session?.userID ?? activeConfig.userId ?? 1) else {
                throw SeerRequestFailure.signInRequired
            }
            if refusesAdminRequests(), user.permissions.map({ $0 & 2 != 0 }) ?? true {
                throw SeerRequestFailure.noPermission
            }
        }

        do {
            var quality = SeerRequestQuality(is4k: false)
            var server: SeerServiceServer?
            var profileID: Int?
            if profileSource != nil, let baseURL = activeConfig.baseURL {
                let me = try await activeClient.currentUser()
                try verify(me)
                if !isOtherDestination { verifiedRequestPermissions = me.permissions ?? 0 }
                var otherMedia: SeerMediaInfo?
                if isOtherDestination || destinations.count > 1 && preferredRequestDestination == nil {
                    let details = try await activeClient.mediaDetails(mediaType: mediaType, tmdbID: tmdbID)
                    try verify(me)
                    if destinations.count > 1, preferredRequestDestination == nil {
                        let coverage = SeerMapper.requestAvailability(from: details)
                        guard requestedSeasons.map({ Set($0).isSubset(of: coverage.requestableSeasonNumbers) })
                            ?? coverage.status.isRequestable else { throw SeerRequestFailure.alreadyRequested }
                    }
                    if isOtherDestination { otherMedia = details.mediaInfo }
                }
                let permissions = SeerRequestPermissions(me.permissions, isTV: isTV)
                func recheckPermissions() async throws {
                    try verify(me)
                    let current = try await activeClient.currentUser()
                    try verify(current)
                    if !isOtherDestination { verifiedRequestPermissions = current.permissions ?? 0 }
                    guard SeerRequestPermissions(current.permissions, isTV: isTV) == permissions else {
                        throw SeerRequestFailure.noPermission
                    }
                }
                let saved = isTV ? selected?.tvRequests : selected?.movieRequests
                let priorMode = profileConnections.requestMode(isTV: isTV)
                var mode = priorMode
                var discoveredServers: [SeerRequestQuality]?
                var discoveredDetails: SeerServiceDetails?
                var fixedDefaults: SeerRequestDefaults?
                if saved == nil, mode == nil, selected != nil,
                   permissions.fourK || (permissions.standard && permissions.advanced) {
                    let scope: SeerRequestIntroduction.Scope?
                    do {
                        let servers = try await activeClient.requestServers(isTV: isTV, permissions: permissions)
                        try verify(me)
                        discoveredServers = servers
                        if servers.count > 1 {
                            scope = try await introductionScope(for: servers, client: activeClient, isTV: isTV) {
                                try verify(me)
                            }
                        } else if let server = servers.first?.server {
                            let details = try await activeClient.serviceDetails(isTV: isTV, server: server)
                            discoveredDetails = details
                            scope = details.profiles.count > 1 ? .quality : nil
                        } else {
                            scope = nil
                        }
                    } catch let error as AppError where !error.deniesLibraryAccess && !error.interruptsAccountReads {
                        PlozzLog.networking.error("Seerr request options unavailable; offering a one-time default request.")
                        scope = .unavailable
                    }
                    try verify(me)
                    if let scope {
                        guard profileConnections.requestMode(isTV: isTV) == nil else { throw CancellationError() }
                        let introduction = SeerRequestIntroduction(isTV: isTV, scope: scope)
                        guard let answer = await pick(introduction: introduction),
                              let choice = introduction.mode(for: answer) else { throw CancellationError() }
                        try await recheckPermissions()
                        if scope == .unavailable {
                            guard choice == .seerr else { throw CancellationError() }
                        } else {
                            mode = choice
                        }
                    }
                }
                let defaults = saved ?? mode?.defaults ?? .init()
                let choosingDefault = saved == nil && mode == .chooseDefault
                if defaults != .init() {
                    guard permissions.standard || permissions.fourK else { return .failure(.noPermission) }
                    func choose(_ options: [SeerRequestQuality]) async throws -> SeerRequestQuality {
                        try verify(me)
                        guard let first = options.first else { throw SeerRequestFailure.noDefaults }
                        guard options.count > 1 else { return first }
                        guard let choice = await pick(options, choosingDefault: choosingDefault),
                              let option = options.first(where: { $0.id == choice }) else { throw CancellationError() }
                        try await recheckPermissions()
                        return option
                    }

                    let servers: [SeerRequestQuality]
                    if let discoveredServers { servers = discoveredServers }
                    else { servers = try await activeClient.requestServers(isTV: isTV, permissions: permissions) }
                    try verify(me)
                    if defaults.server == .ask {
                        quality = try await choose(servers)
                    } else if let match = defaults.resolvedServer(in: servers) {
                        quality = match
                    } else {
                        return .failure(defaults.server == .seerr ? .noDefaults : .unavailableSelection)
                    }
                    let serverSelection = quality.selection
                    if choosingDefault, servers.count > 1 {
                        fixedDefaults = .init(server: serverSelection)
                    }
                    if let selectedServer = quality.server {
                        var details: SeerServiceDetails
                        if let discoveredDetails { details = discoveredDetails }
                        else { details = try await activeClient.serviceDetails(isTV: isTV, server: selectedServer) }
                        try verify(me)
                        let profiles = SeerRequestQuality.profiles(in: details)
                        switch defaults.quality {
                        case .seerr:
                            break
                        case .fixed:
                            guard let match = profiles.first(where: { $0.selection == defaults.quality }) else {
                                return .failure(.unavailableSelection)
                            }
                            quality = match
                        case .ask:
                            quality = try await choose(profiles)
                            if profiles.count > 1 {
                                // Recheck after the picker: Seerr may fall back if a server disappears.
                                details = try await activeClient.serviceDetails(isTV: isTV, server: selectedServer)
                                try verify(me)
                                guard details.profiles.contains(where: { $0.id == quality.profileID }) else {
                                    return .failure(.noDefaults)
                                }
                                if choosingDefault {
                                    fixedDefaults = .init(server: serverSelection, quality: quality.selection)
                                }
                            }
                        }
                        let overrideQuality = defaults.quality.overridesDefault(choiceCount: profiles.count)
                        if seedDefaults || defaults.server.overridesDefault(choiceCount: servers.count) || overrideQuality {
                            server = details.server
                        }
                        if seedDefaults || overrideQuality { profileID = quality.profileID }
                    } else if case .fixed = defaults.quality {
                        return .failure(.unavailableSelection)
                    }
                } else {
                    if seedDefaults {
                        if let discoveredServers { server = Self.pickDefault(discoveredServers.compactMap(\.server)) }
                        else { server = await defaultServer() }
                        try verify(me)
                    }
                    quality = SeerRequestQuality(is4k: server?.is4k == true || (permissions.fourK && !permissions.standard))
                }
                let status = quality.is4k ? otherMedia?.status4k : otherMedia?.status
                if status == MediaAvailabilityStatus.available.rawValue {
                    return .successElsewhere("Already available on \(selected?.label ?? baseURL.host ?? "Seerr").")
                }
                if let mode, let selected, let requestProfileID, priorMode == nil || fixedDefaults != nil {
                    try verify(me)
                    var state = profileConnections
                    try state.remember(mode, isTV: isTV, for: selected.id, fixed: fixedDefaults)
                    // Saving a completed first-use choice doesn't change the active login.
                    do {
                        try accountConnectionStore.save(state, profileID: requestProfileID)
                    } catch {
                        PlozzLog.sync.error("Could not save the Seerr request preference")
                        return .failure(.preferenceSaveFailed)
                    }
                    profileConnections = state
                    preparedOptions.removeAll()
                }
            } else if seedDefaults {
                server = await defaultServer()
                if refusesAdminRequests() { return .failure(.noPermission) }
            }
            try Task.checkCancellation()
            guard isCurrent(), !openedPicker || requestPickerID == pickerID else { throw CancellationError() }
            closePicker()
            let body = SeerRequestBody(
                mediaType: mediaType, mediaId: tmdbID,
                seasons: isTV ? requestedSeasons.map(SeerSeasons.list) ?? .all : nil,
                is4k: quality.is4k, serverId: server?.id,
                profileId: profileID ?? (seedDefaults ? server?.activeProfileId : nil),
                rootFolder: seedDefaults ? server?.activeDirectory : nil,
                languageProfileId: seedDefaults && isTV ? server?.activeLanguageProfileId : nil
            )
            // A transport or server failure after the POST can conceal a committed request.
            var mayHaveChanged = true
            defer {
                if mayHaveChanged, requestProfileID == activeProfileID,
                   selectionGeneration == connectionAttemptGeneration {
                    personalRequestsRevision &+= 1
                    NotificationCenter.default.post(name: .personalRequestsDidChange, object: nil)
                }
            }
            let result = try await activeClient.createRequest(body, actingUserID: actingUserID)
            synchronizeProfile()
            guard isCurrent() else { return .failure(.cancelled) }
            if profileSource != nil,
               requestProfileID != activeProfileID || connectionRevision != activeRevision {
                return .failure(.cancelled)
            }
            switch result {
            case let .created(response, status, rawBody):
                let outcome = interpretCreate(response: response, status: status, rawBody: rawBody)
                if case .success = outcome, let newPreference {
                    rememberRequestDestination(newPreference)
                    if newPreference == MediaRequestDestination.seerr.id { invalidateRequestCoverage() }
                }
                if case .success = outcome, let selected, let requestProfileID, requestProfileID == profileSource?().id {
                    var state = profileConnections
                    state.lastSuccessfulID = selected.id
                    do {
                        try accountConnectionStore.save(state, profileID: requestProfileID)
                        profileConnections = state
                        if state.rememberLastUsed, isOtherDestination { replaceConfig(with: selected.config) }
                    }
                    catch { PlozzLog.sync.error("Seerr request succeeded but its destination could not be remembered") }
                    if isOtherDestination { return .successElsewhere("Request sent as \(selected.label).") }
                    // The browsing surfaces track standard availability, not the separate 4K copy.
                    if quality.is4k { return .successElsewhere("4K request sent.") }
                }
                return outcome
            case let .failed(status, message):
                mayHaveChanged = ![400, 401, 403, 404, 409, 422, 429].contains(status)
                // Recover stale title-wide requests only. A season conflict must
                // not report a sibling's availability or retry/remove its request.
                if status == 409, requestedSeasons == nil, profileSource == nil, activeConfig.session == nil {
                    return await recoverFromConflict(
                        mediaType: mediaType,
                        tmdbID: tmdbID,
                        body: body,
                        client: activeClient,
                        actingUserID: actingUserID,
                        willMutate: { mayHaveChanged = true }
                    )
                }
                if status == 401, activeConfig.session != nil { return .failure(.signInRequired) }
                if status == 409, isOtherDestination {
                    return .successElsewhere("Already requested on \(selected?.label ?? "Seerr").")
                }
                if status == 409, quality.is4k { return .successElsewhere("Already requested in 4K.") }
                return .failure(.classify(status: status, message: message, actingUserSent: actingUserID != nil))
            }
        } catch let failure as SeerRequestFailure {
            return .failure(failure)
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch AppError.unauthorized {
            return .failure(.signInRequired)
        } catch {
            return .failure(.unreachable)
        }
    }

    /// Turns a 2xx `POST /request` (or retry) response into an outcome. A real
    /// request was created only when Seerr returns a request object with an id; a
    /// 2xx that carries no request (e.g. a 202 "nothing to request") means nothing
    /// was queued — surfaced as a failure rather than a fake "Requested".
    private func interpretCreate(
        response: SeerRequestResponse?,
        status: Int,
        rawBody: String?
    ) -> SeerRequestOutcome {
        guard response?.id != nil else {
            let snippet = rawBody?.prefix(300).trimmingCharacters(in: .whitespacesAndNewlines)
            PlozzLog.networking.error(
                "Seerr accepted the call (HTTP \(status)) but created no request. Response: "
                    + (snippet?.isEmpty == false ? snippet! : "empty")
            )
            return .failure(.unknown(nil))
        }
        if let raw = response?.media?.status,
           let mediaStatus = MediaAvailabilityStatus(rawValue: raw) {
            return .success(mediaStatus)
        }
        return .success(.pending)
    }

    /// Recovers from a 409 "already requested" by inspecting the existing request.
    /// FAILED/DECLINED requests are dead — delete and recreate. A genuinely
    /// PENDING/APPROVED request is reported as ``SeerRequestFailure/alreadyRequested``
    /// (the CTA should show "Requested"). An available title reports success.
    private func recoverFromConflict(
        mediaType: String,
        tmdbID: Int,
        body: SeerRequestBody,
        client: SeerClient,
        actingUserID: Int?,
        willMutate: () -> Void
    ) async -> SeerRequestOutcome {
        // MediaRequestStatus: pending=1, approved=2, declined=3, failed=4,
        // completed=5. Only the legacy standard request path retries conflicts.
        guard let details = try? await client.mediaDetails(mediaType: mediaType, tmdbID: tmdbID) else {
            return .failure(.alreadyRequested)
        }
        // If the title is already available in the library, that's a "success".
        if let raw = details.mediaInfo?.status,
           let mediaStatus = MediaAvailabilityStatus(rawValue: raw),
           mediaStatus == .available || mediaStatus == .partiallyAvailable {
            return .success(mediaStatus)
        }
        let request = (details.mediaInfo?.requests ?? []).first { $0.is4k != true }
        guard let request, let requestID = request.id else {
            // A conflict with no inspectable request — treat as already requested.
            return .failure(.alreadyRequested)
        }
        switch request.status {
        case 4: // FAILED — try Overseerr's retry first (reuses the existing row).
            willMutate()
            if let retry = try? await client.retryRequest(id: requestID, actingUserID: actingUserID) {
                switch retry {
                case let .created(response, status, rawBody):
                    let outcome = interpretCreate(response: response, status: status, rawBody: rawBody)
                    if case .success = outcome { return outcome }
                case .failed:
                    break
                }
            }
            // Retry unavailable/ineffective — delete the dead request and recreate.
            return await deleteAndRecreate(requestID: requestID, body: body, client: client, actingUserID: actingUserID)
        case 3: // DECLINED — recreate fresh (retry doesn't apply to declined).
            willMutate()
            return await deleteAndRecreate(requestID: requestID, body: body, client: client, actingUserID: actingUserID)
        default: // pending / approved / completed — a live request already exists.
            return .failure(.alreadyRequested)
        }
    }

    /// Deletes a stale request then recreates a fresh one, returning the recreate
    /// outcome. If the recreate still conflicts, reports already-requested.
    private func deleteAndRecreate(
        requestID: Int,
        body: SeerRequestBody,
        client: SeerClient,
        actingUserID: Int?
    ) async -> SeerRequestOutcome {
        _ = try? await client.deleteRequest(id: requestID)
        guard let result = try? await client.createRequest(body, actingUserID: actingUserID) else {
            return .failure(.unreachable)
        }
        switch result {
        case let .created(response, status, rawBody):
            return interpretCreate(response: response, status: status, rawBody: rawBody)
        case let .failed(status, message):
            if status == 409 { return .failure(.alreadyRequested) }
            return .failure(.classify(status: status, message: message, actingUserSent: actingUserID != nil))
        }
    }

    private func defaultRadarr(using client: SeerClient, revision: UUID, useCache: Bool) async -> SeerServiceServer? {
        if useCache, let cachedRadarr, cachedRadarr.revision == revision {
            return cachedRadarr.server
        }
        // Only cache a *successful* fetch. A transient failure (timeout, 401,
        // network blip) must stay uncached so the next request retries — caching
        // it would masquerade as "no servers" and permanently drop the default
        // serverId/profileId/rootFolder for the rest of the session.
        guard let resolved = try? await client.radarrServers() else { return nil }
        let chosen = Self.pickDefault(resolved)
        if useCache, connectionRevision == revision {
            cachedRadarr = ServerCache(revision: revision, server: chosen)
        }
        return chosen
    }

    private func defaultSonarr(using client: SeerClient, revision: UUID, useCache: Bool) async -> SeerServiceServer? {
        if useCache, let cachedSonarr, cachedSonarr.revision == revision {
            return cachedSonarr.server
        }
        guard let resolved = try? await client.sonarrServers() else { return nil }
        let chosen = Self.pickDefault(resolved)
        if useCache, connectionRevision == revision {
            cachedSonarr = ServerCache(revision: revision, server: chosen)
        }
        return chosen
    }

    /// Picks the `isDefault` (non-4K) server, falling back to the first entry.
    private static func pickDefault(_ servers: [SeerServiceServer]?) -> SeerServiceServer? {
        guard let servers, !servers.isEmpty else { return nil }
        if let def = servers.first(where: { ($0.isDefault ?? false) && !($0.is4k ?? false) }) {
            return def
        }
        if let def = servers.first(where: { $0.isDefault ?? false }) {
            return def
        }
        return servers.first
    }
}

/// Builds the app's `SeerService`. In production `AppState` injects the shared
/// household connection store (user-independent Keychain); the in-memory default
/// here is only for tests/previews.
public enum SeerServiceFactory {
    @MainActor
    public static func make(
        http: HTTPClient = SeerAuthentication.makeHTTPClient(),
        connectionStore: SeerConnectionStoring? = nil,
        legacyCredentialStore: SeerCredentialStoring? = nil
    ) -> SeerService {
        SeerService(
            connectionStore: connectionStore ?? InMemorySeerConnectionStore(),
            legacyCredentialStore: legacyCredentialStore ?? defaultLegacyCredentialStore(),
            http: http
        )
    }

    /// Legacy per-profile credential store, used ONLY for the one-time migration
    /// of an existing connection into the shared household slot.
    public static func defaultLegacyCredentialStore() -> SeerCredentialStoring {
        #if canImport(Security)
        return KeychainSeerCredentialStore()
        #else
        return InMemorySeerCredentialStore()
        #endif
    }
}
