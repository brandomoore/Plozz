import Foundation
import CoreModels
import CoreNetworking
#if canImport(Network)
import Network
#endif

public struct SchedulesDirectState: Equatable, Sendable {
    public enum SyncBlock: Equatable, Sendable {
        case notBefore(Date)
        case budgetExceeded(Date)
        case syncTooSoon(Date)
        case needsAttention
        case networkNotAllowed
    }

    public var isEnabled: Bool
    public var username: String?
    public var attention: SchedulesDirectAttention?
    public var account: SchedulesDirectAccountSnapshot?
    public var lastSyncSuccess: Date?
    public var lastSyncStationCount: Int?
    public var lastSyncFailed: Bool
    public var syncBlock: SyncBlock?

    public init(
        isEnabled: Bool, username: String? = nil, attention: SchedulesDirectAttention? = nil,
        account: SchedulesDirectAccountSnapshot? = nil, lastSyncSuccess: Date? = nil,
        lastSyncStationCount: Int? = nil, lastSyncFailed: Bool = false, syncBlock: SyncBlock? = nil
    ) {
        self.isEnabled = isEnabled
        self.username = username
        self.attention = attention
        self.account = account
        self.lastSyncSuccess = lastSyncSuccess
        self.lastSyncStationCount = lastSyncStationCount
        self.lastSyncFailed = lastSyncFailed
        self.syncBlock = syncBlock
    }

    public var isSignedIn: Bool { username != nil }

    static let disabled = SchedulesDirectState(isEnabled: false, lastSyncFailed: false)
}

public final class SchedulesDirectService: @unchecked Sendable {
    private let namespace: String?
    private let secureStore: any SecureStoring
    private let featureFlags: RuntimeFeatureFlags
    private let storage: SchedulesDirectStorage
    private let credentialStore: SchedulesDirectCredentialStore
    private let tokenStore: SchedulesDirectTokenStore
    private let http: any HTTPClient
    private let clock: SchedulesDirectClock
    private let limits: SchedulesDirectLimits
    private let userAgent: String
    private let jitter: @Sendable () -> Double
    private let isNetworkAllowed: @Sendable () async -> Bool
    private let cacheStore: SchedulesDirectGuideCacheStore
    static let maxLineups = 4

    public init(
        namespace: String?,
        secureStore: any SecureStoring,
        http: any HTTPClient = URLSessionHTTPClient(),
        storage: SchedulesDirectStorage = .applicationSupport(),
        featureFlags: RuntimeFeatureFlags = .buildDefault,
        clock: SchedulesDirectClock = .system,
        limits: SchedulesDirectLimits = SchedulesDirectLimits(),
        userAgent: String = SchedulesDirectEnvironment.userAgent(),
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
        isNetworkAllowed: @escaping @Sendable () async -> Bool = SchedulesDirectNetworkPolicy.allowsSync
    ) {
        self.namespace = namespace
        self.secureStore = secureStore
        self.featureFlags = featureFlags
        self.storage = storage
        self.credentialStore = SchedulesDirectCredentialStore(secureStore: secureStore, namespace: namespace)
        self.tokenStore = SchedulesDirectTokenStore(secureStore: secureStore)
        self.http = http
        self.clock = clock
        self.limits = limits
        self.userAgent = userAgent
        self.jitter = jitter
        self.isNetworkAllowed = isNetworkAllowed
        self.cacheStore = SchedulesDirectGuideCacheStore(storage: storage, limits: SchedulesDirectCacheLimits())
    }

    public var isEnabled: Bool { featureFlags.isEnabled(.schedulesDirect) }

    public func state() async -> SchedulesDirectState {
        guard isEnabled else { return .disabled }
        guard let credentials = credentialStore.load() else {
            return SchedulesDirectState(isEnabled: true, lastSyncFailed: false)
        }
        let snapshot = await session(for: credentials).governor.snapshot
        let now = clock.now()
        var block: SchedulesDirectState.SyncBlock?
        if snapshot.attention != nil {
            block = .needsAttention
        } else if let notBefore = snapshot.notBefore, notBefore > now {
            block = .notBefore(notBefore)
        } else if let last = snapshot.lastSyncAttempt, now.timeIntervalSince(last) < limits.minimumSyncInterval {
            block = .syncTooSoon(last.addingTimeInterval(limits.minimumSyncInterval))
        } else if snapshot.requestTimes.filter({ now.timeIntervalSince($0) < 3600 }).count >= limits.requestsPerHour {
            block = .budgetExceeded(now.addingTimeInterval(3600))
        }
        return SchedulesDirectState(
            isEnabled: true, username: credentials.username, attention: snapshot.attention,
            account: cacheStore.loadAccount(accountKey: credentials.accountKey),
            lastSyncSuccess: snapshot.lastSyncSuccess, lastSyncStationCount: snapshot.lastSyncStationCount,
            lastSyncFailed: snapshot.lastSyncFailed, syncBlock: block
        )
    }

    public func signIn(username: String, password: String) async throws {
        try requireEnabled()
        let credentials = SchedulesDirectCredentials(username: username, password: password)
        guard !credentials.username.isEmpty, !password.isEmpty else {
            throw SchedulesDirectError.needsAttention(.init(reason: .invalidCredentials, message: "Enter a username and password."))
        }
        let previous = credentialStore.load()
        let session = sharedSession(for: credentials)
        let previousAttention = await session.governor.snapshot.attention
        await session.governor.clearAttention()
        let status: SchedulesDirectStatus
        do {
            try await session.signIn(credentials)
            status = try await session.json(SchedulesDirectStatus.self, .init(method: .get, path: "/status"))
        } catch {
            if let previousAttention {
                await session.governor.recordAttention(previousAttention)
            } else {
                await session.governor.clearAttention()
            }
            throw error
        }
        var account = cacheStore.loadAccount(accountKey: credentials.accountKey) ?? SchedulesDirectAccountSnapshot()
        account.expires = status.accountExpiry
        account.maxLineups = status.account?.maxLineups
        cacheStore.saveAccount(account, accountKey: credentials.accountKey)
        do {
            try credentialStore.save(credentials)
            registerProfile(accountKey: credentials.accountKey)
        } catch {
            if let previousAttention {
                await session.governor.recordAttention(previousAttention)
            } else {
                await session.governor.clearAttention()
            }
            throw SchedulesDirectError.storage
        }
        if let previous, previous.accountKey != credentials.accountKey {
            if !unregisterProfile(accountKey: previous.accountKey) {
                purgeAccount(previous)
            }
        }
    }

    public func signOut() async throws {
        try requireEnabled()
        guard let credentials = credentialStore.load() else { return }
        try? credentialStore.clear()
        guard !unregisterProfile(accountKey: credentials.accountKey) else { return }
        purgeAccount(credentials)
        await session(for: credentials).governor.resetForSignOut()
    }

    public func reconnect() async throws {
        try requireEnabled()
        let credentials = try requireCredentials()
        let session = await session(for: credentials)
        await session.governor.clearAttention()
        _ = try await session.token(forceNew: true)
    }

    public func purgeProfile() async {
        guard let credentials = credentialStore.load() else { return }
        try? credentialStore.clear()
        guard !unregisterProfile(accountKey: credentials.accountKey) else { return }
        purgeAccount(credentials)
        SchedulesDirectAccounts.shared.remove(root: storage.root, accountKey: credentials.accountKey)
        storage.removeAll(accountKey: credentials.accountKey)
    }

    public func headends(country: String, postalCode: String) async throws -> [SchedulesDirectHeadend] {
        try requireEnabled()
        let session = try await activeSession()
        return try await session.json(
            [SchedulesDirectHeadend].self,
            .init(method: .get, path: "/headends", query: [
                URLQueryItem(name: "country", value: country.uppercased()),
                URLQueryItem(name: "postalcode", value: postalCode.replacingOccurrences(of: " ", with: "").uppercased())
            ])
        )
    }

    public func refreshLineups() async throws -> SchedulesDirectAccountSnapshot {
        try requireEnabled()
        let credentials = try requireCredentials()
        let session = await session(for: credentials)
        let response = try await session.json(SchedulesDirectAccountLineupsResponse.self, .init(method: .get, path: "/lineups"))
        var account = cacheStore.loadAccount(accountKey: credentials.accountKey) ?? SchedulesDirectAccountSnapshot()
        account.lineups = (response.lineups ?? []).filter { $0.isDeleted != true }
        cacheStore.saveAccount(account, accountKey: credentials.accountKey)
        return account
    }

    @discardableResult
    public func addLineup(_ lineup: String) async throws -> SchedulesDirectAccountSnapshot {
        try requireEnabled()
        let credentials = try requireCredentials()
        if let known = cacheStore.loadAccount(accountKey: credentials.accountKey),
           known.lineups.count >= min(known.maxLineups ?? Self.maxLineups, Self.maxLineups) {
            throw SchedulesDirectError.lineupLimitReached(message: "The account already has the maximum number of lineups.")
        }
        let session = await session(for: credentials)
        let response = try await session.json(
            SchedulesDirectLineupChangeResponse.self,
            .init(method: .put, path: "/lineups/\(SchedulesDirectSyncEngine.pathComponent(lineup))")
        )
        var account = try await refreshLineups()
        account.changesRemaining = response.changesRemaining
        cacheStore.saveAccount(account, accountKey: credentials.accountKey)
        return account
    }

    @discardableResult
    public func removeLineup(_ lineup: String) async throws -> SchedulesDirectAccountSnapshot {
        try requireEnabled()
        let credentials = try requireCredentials()
        let session = await session(for: credentials)
        let response = try await session.json(
            SchedulesDirectLineupChangeResponse.self,
            .init(method: .delete, path: "/lineups/\(SchedulesDirectSyncEngine.pathComponent(lineup))")
        )
        var account = cacheStore.loadAccount(accountKey: credentials.accountKey) ?? SchedulesDirectAccountSnapshot()
        account.lineups.removeAll { $0.lineup == lineup }
        account.changesRemaining = response.changesRemaining ?? account.changesRemaining
        cacheStore.saveAccount(account, accountKey: credentials.accountKey)
        return account
    }

    @discardableResult
    public func syncNow() async throws -> SchedulesDirectSyncReport {
        try requireEnabled()
        let credentials = try requireCredentials()
        guard await isNetworkAllowed() else { throw SchedulesDirectError.networkNotAllowed }
        let session = await session(for: credentials)
        try await session.governor.beginSync()
        let engine = SchedulesDirectSyncEngine(
            session: session, cacheStore: cacheStore, accountKey: credentials.accountKey, clock: clock
        )
        do {
            let (report, _) = try await engine.run()
            await session.governor.finishSync(stationCount: report.stationCount)
            return report
        } catch {
            await session.governor.finishSync(stationCount: nil)
            throw error
        }
    }

    @discardableResult
    public func syncIfDue() async throws -> SchedulesDirectSyncReport? {
        try requireEnabled()
        let credentials = try requireCredentials()
        guard await session(for: credentials).governor.automaticSyncDue() else { return nil }
        return try await syncNow()
    }

    private func requireEnabled() throws {
        guard isEnabled else { throw SchedulesDirectError.featureDisabled }
    }

    private func requireCredentials() throws -> SchedulesDirectCredentials {
        guard let credentials = credentialStore.load() else { throw SchedulesDirectError.notSignedIn }
        return credentials
    }

    private func activeSession() async throws -> SchedulesDirectSession {
        await session(for: try requireCredentials())
    }

    private func session(for credentials: SchedulesDirectCredentials) async -> SchedulesDirectSession {
        let session = sharedSession(for: credentials)
        await session.update(credentials: credentials)
        return session
    }

    private func sharedSession(for credentials: SchedulesDirectCredentials) -> SchedulesDirectSession {
        SchedulesDirectAccounts.shared.session(
            root: storage.root, credentials: credentials
        ) {
            SchedulesDirectSession(
                credentials: credentials, storage: self.storage, tokenStore: self.tokenStore, http: self.http,
                clock: self.clock, limits: self.limits, userAgent: self.userAgent, jitter: self.jitter
            )
        }
    }

    private var profileNamespaceKey: String { namespace ?? "" }
    private static let profilesFile = "profiles.json"

    private func registerProfile(accountKey: String) {
        SchedulesDirectAccounts.shared.withProfileLock {
            var profiles = Set(storage.read([String].self, name: Self.profilesFile, accountKey: accountKey) ?? [])
            profiles.insert(profileNamespaceKey)
            _ = try? storage.write(profiles.sorted(), name: Self.profilesFile, accountKey: accountKey)
        }
    }

    private func unregisterProfile(accountKey: String) -> Bool {
        SchedulesDirectAccounts.shared.withProfileLock {
            let recorded = storage.read([String].self, name: Self.profilesFile, accountKey: accountKey) ?? []
            let remaining = recorded.filter { other in
                other != profileNamespaceKey && SchedulesDirectCredentialStore(
                    secureStore: secureStore, namespace: other.isEmpty ? nil : other
                ).load()?.accountKey == accountKey
            }
            if remaining.isEmpty {
                storage.remove(name: Self.profilesFile, accountKey: accountKey)
                return false
            }
            _ = try? storage.write(remaining, name: Self.profilesFile, accountKey: accountKey)
            return true
        }
    }

    private func purgeAccount(_ credentials: SchedulesDirectCredentials) {
        cacheStore.purge(accountKey: credentials.accountKey)
        try? tokenStore.clear(accountKey: credentials.accountKey)
    }
}

final class SchedulesDirectAccounts: @unchecked Sendable {
    static let shared = SchedulesDirectAccounts()
    private let lock = NSLock()
    private let profileLock = NSLock()
    private var sessions: [String: SchedulesDirectSession] = [:]

    func withProfileLock<T>(_ body: () -> T) -> T {
        profileLock.lock(); defer { profileLock.unlock() }
        return body()
    }

    func session(
        root: URL, credentials: SchedulesDirectCredentials, make: () -> SchedulesDirectSession
    ) -> SchedulesDirectSession {
        let key = root.path + "|" + credentials.accountKey
        lock.lock(); defer { lock.unlock() }
        if let existing = sessions[key] { return existing }
        let created = make()
        sessions[key] = created
        return created
    }

    func remove(root: URL, accountKey: String) {
        let key = root.path + "|" + accountKey
        lock.lock(); defer { lock.unlock() }
        sessions.removeValue(forKey: key)
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        sessions.removeAll()
    }
}

public enum SchedulesDirectNetworkPolicy {
    public static func allowsSync() async -> Bool {
        #if os(iOS) && canImport(Network)
        return await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let gate = OneShot(continuation)
            monitor.pathUpdateHandler = { path in
                let allowed = path.status == .satisfied
                    && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
                    && !path.isExpensive
                monitor.cancel()
                gate.resume(allowed)
            }
            monitor.start(queue: DispatchQueue(label: "com.plozz.schedulesdirect.path"))
        }
        #else
        return true
        #endif
    }

    #if os(iOS) && canImport(Network)
    private final class OneShot: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?
        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
        func resume(_ value: Bool) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
    #endif
}
