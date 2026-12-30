import Foundation

public struct LocalMediaContext: Hashable, Sendable {
    public let accountID: String
    public let profileID: String
    public let profileNamespace: String?
    public let serverUserID: String?

    public init(accountID: String, profileID: String, profileNamespace: String?, serverUserID: String? = nil) {
        self.accountID = accountID
        self.profileID = profileID
        self.profileNamespace = profileNamespace
        self.serverUserID = serverUserID
    }
}

public struct ProviderResolutionContext: Equatable, Sendable {
    public let session: UserSession
    public let accountID: String
    public let credentialRevision: CredentialRevision
    public let localMediaContext: LocalMediaContext?
    public let trackerWatchHistory: TrackerWatchHistory?
    public let cloudTokenResolver: (@Sendable () async throws -> String?)?
    public let embyConnectionToken: (@Sendable () async throws -> String)?

    public init(
        session: UserSession,
        accountID: String,
        credentialRevision: CredentialRevision,
        localMediaContext: LocalMediaContext? = nil,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        cloudTokenResolver: (@Sendable () async throws -> String?)? = nil,
        embyConnectionToken: (@Sendable () async throws -> String)? = nil
    ) {
        self.session = session
        self.accountID = accountID
        self.credentialRevision = credentialRevision
        self.localMediaContext = localMediaContext
        self.trackerWatchHistory = trackerWatchHistory
        self.cloudTokenResolver = cloudTokenResolver
        self.embyConnectionToken = embyConnectionToken
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.accountID == rhs.accountID,
              lhs.credentialRevision == rhs.credentialRevision,
              lhs.localMediaContext == rhs.localMediaContext,
              lhs.trackerWatchHistory === rhs.trackerWatchHistory else { return false }
        if lhs.session.server.provider == .silo, rhs.session.server.provider == .silo {
            // Silo reads rotating tokens from the credential store. The revision
            // distinguishes logins, not bearer refreshes.
            var left = lhs.session
            var right = rhs.session
            left.accessToken = ""
            right.accessToken = ""
            return left == right
        }
        return lhs.session == rhs.session
    }
}

extension ProviderResolutionContext: CustomStringConvertible {
    public var description: String {  // l10n:content — developer-facing diagnostic
        let profile = localMediaContext?.profileID ?? "<none>"
        return "ProviderResolutionContext(account: \(accountID), revision: \(credentialRevision.rawValue), profile: \(profile), session: <redacted>)"
    }
}

public enum ProviderResolutionError: Error, Equatable, Sendable {
    case unregisteredProvider(ProviderKind)
    case contextChangedWithoutRevision(accountID: String)
    case localContextAccountMismatch(accountID: String, localAccountID: String)
    case localMediaContextRequired(ProviderKind)
}

public protocol ProviderResolving: Sendable {
    func provider(for context: ProviderResolutionContext) throws -> any MediaProvider
}

public protocol ProviderTeardown: Sendable {
    func teardown() async
}

public protocol ServerAddressUpdating: Sendable {
    func updateServerAddresses(_ alternatives: [URL])
}

public final class ProviderRegistry: ProviderResolving, @unchecked Sendable {
    public typealias Factory = @Sendable (ProviderResolutionContext) throws -> any MediaProvider

    private struct CacheKey: Hashable {
        let accountID: String
        let credentialRevision: CredentialRevision
        let localProfileID: String?
        let historyIdentity: ObjectIdentifier?
    }

    private struct CacheEntry {
        let context: ProviderResolutionContext
        let provider: any MediaProvider
    }

    private var factories: [ProviderKind: Factory] = [:]
    private var cache: [CacheKey: CacheEntry] = [:]
    private let lock = NSLock()

    public init() {}

    public func register(_ kind: ProviderKind, factory: @escaping Factory) {
        lock.lock()
        factories[kind] = factory
        let staleKeys = cache.compactMap { key, entry in
            entry.context.session.server.provider == kind ? key : nil
        }
        let evicted = staleKeys.compactMap { cache.removeValue(forKey: $0)?.provider }
        lock.unlock()
        Self.teardown(evicted)
    }

    public func provider(for context: ProviderResolutionContext) throws -> any MediaProvider {
        if let local = context.localMediaContext, local.accountID != context.accountID {
            throw ProviderResolutionError.localContextAccountMismatch(
                accountID: context.accountID,
                localAccountID: local.accountID
            )
        }

        let kind = context.session.server.provider
        let key = CacheKey(
            accountID: context.accountID,
            credentialRevision: context.credentialRevision,
            localProfileID: context.localMediaContext?.profileID,
            historyIdentity: context.trackerWatchHistory.map(ObjectIdentifier.init)
        )
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            guard cached.context == context else {
                throw ProviderResolutionError.contextChangedWithoutRevision(
                    accountID: context.accountID
                )
            }
            return cached.provider
        }
        let factory = factories[kind]
        lock.unlock()
        guard let factory else {
            throw ProviderResolutionError.unregisteredProvider(kind)
        }
        let provider = try factory(context)

        lock.lock()
        if let existing = cache[key] {
            lock.unlock()
            guard existing.context == context else {
                Self.teardown([provider])
                throw ProviderResolutionError.contextChangedWithoutRevision(
                    accountID: context.accountID
                )
            }
            Self.teardown([provider])
            return existing.provider
        }
        var evicted: [any MediaProvider] = []
        let staleKeys = cache.keys.filter {
            $0.accountID == context.accountID
                && ($0.credentialRevision != context.credentialRevision
                    || ($0.localProfileID == key.localProfileID && $0.historyIdentity != key.historyIdentity))
        }
        for staleKey in staleKeys {
            if let stale = cache.removeValue(forKey: staleKey) {
                evicted.append(stale.provider)
            }
        }
        cache[key] = CacheEntry(context: context, provider: provider)
        lock.unlock()
        Self.teardown(evicted)
        return provider
    }

    public func invalidateCache(preserving contexts: [ProviderResolutionContext] = []) {
        lock.lock()
        let staleKeys = cache.compactMap { key, entry in contexts.contains(entry.context) ? nil : key }
        let evicted = staleKeys.compactMap { cache.removeValue(forKey: $0)?.provider }
        lock.unlock()
        Self.teardown(evicted)
    }

    public func invalidate(accountID: String) {
        lock.lock()
        let staleKeys = cache.keys.filter { $0.accountID == accountID }
        let evicted = staleKeys.compactMap { cache.removeValue(forKey: $0)?.provider }
        lock.unlock()
        Self.teardown(evicted)
    }

    public func updateServerAddresses(accountID: String, alternatives: [URL]) {
        lock.lock()
        var evicted: [any MediaProvider] = []
        for key in cache.keys.filter({ $0.accountID == accountID }) {
            guard let entry = cache[key] else { continue }
            guard let routing = entry.provider as? any ServerAddressUpdating else {
                evicted.append(entry.provider)
                cache[key] = nil
                continue
            }
            routing.updateServerAddresses(alternatives)
            var session = entry.context.session
            session.server.alternateConnectionURLs = alternatives.isEmpty ? nil : alternatives
            let context = ProviderResolutionContext(
                session: session, accountID: entry.context.accountID,
                credentialRevision: entry.context.credentialRevision,
                localMediaContext: entry.context.localMediaContext,
                trackerWatchHistory: entry.context.trackerWatchHistory,
                cloudTokenResolver: entry.context.cloudTokenResolver,
                embyConnectionToken: entry.context.embyConnectionToken
            )
            cache[key] = CacheEntry(context: context, provider: entry.provider)
        }
        lock.unlock()
        Self.teardown(evicted)
    }

    private static func teardown(_ providers: [any MediaProvider]) {
        let closeables = providers.compactMap { $0 as? ProviderTeardown }
        guard !closeables.isEmpty else { return }
        Task.detached {
            for closeable in closeables { await closeable.teardown() }
        }
    }
}

public struct ResolvedAccount: Sendable {
    public let account: Account
    public let provider: any MediaProvider
    public let plexHomeUserID: String?
    public let credentialRevision: CredentialRevision

    public init(
        account: Account, provider: any MediaProvider,
        plexHomeUserID: String? = nil, credentialRevision: CredentialRevision? = nil
    ) {
        self.account = account
        self.provider = provider
        self.plexHomeUserID = plexHomeUserID
        self.credentialRevision = credentialRevision ?? account.credentialRevision
    }
}
