import CoreModels
import Foundation
import CoreNetworking
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class TransportSession: @unchecked Sendable {
    let key: TransportSessionKey
    let session: URLSession
    private let delegate: TransportSessionDelegate
    private let credential: WebDAVCredential
    private let trustPolicy: TrustPolicy
    private let lifecycleLock = NSLock()
    private var acceptsNewTasks = true
    private var retryAfter: ContinuousClock.Instant?

    init(
        key: TransportSessionKey,
        session: URLSession,
        delegate: TransportSessionDelegate,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy
    ) {
        self.key = key
        self.session = session
        self.delegate = delegate
        self.credential = credential
        self.trustPolicy = trustPolicy
    }

    deinit {
        session.invalidateAndCancel()
    }

    func matches(credential: WebDAVCredential, trustPolicy: TrustPolicy) -> Bool {
        self.credential.hasSameMaterial(as: credential) && self.trustPolicy == trustPolicy
    }

    func data(
        for request: URLRequest,
        maxResponseBytes: Int,
        followRedirects: Bool = true,
        stream: TransportResponseStream? = nil,
        validateResponse: (@Sendable (HTTPURLResponse) throws -> Void)? = nil
    ) async throws -> TransportDataResponse {
        let taskBox = URLSessionTaskBox()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lifecycleLock.lock()
                guard acceptsNewTasks else {
                    lifecycleLock.unlock()
                    continuation.resume(throwing: TransportError.cancelled)
                    return
                }
                if let retryAfter, retryAfter > .now {
                    lifecycleLock.unlock()
                    continuation.resume(throwing: TransportError.protocolError(
                        status: 429, detail: "server-requested cooldown is still active"
                    ))
                    return
                }
                let task = session.dataTask(with: request)
                delegate.register(
                    task: task, maxResponseBytes: maxResponseBytes,
                    followRedirects: followRedirects, stream: stream, validateResponse: validateResponse
                ) { [self] result in
                    if case .success(let response) = result, response.response.statusCode == 429 {
                        recordCooldown(response.response)
                    }
                    continuation.resume(with: result)
                }
                taskBox.store(task)
                task.resume()
                lifecycleLock.unlock()
            }
        } onCancel: {
            stream?.cancel()
            taskBox.cancel()
        }
    }

    private func recordCooldown(_ response: HTTPURLResponse) {
        let header = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let seconds: TimeInterval
        if let header, !header.isEmpty, header.utf8.allSatisfy({ (48...57).contains($0) }),
           let value = Double(header), value.isFinite {
            seconds = value
        } else if let header, let date = HTTPDate.parse(header) {
            seconds = max(0, date.timeIntervalSinceNow)
        } else {
            seconds = 5
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(min(seconds, 31_536_000_000)))
        lifecycleLock.withLock {
            retryAfter = max(retryAfter ?? deadline, deadline)
        }
    }

    func invalidateAndCancel() {
        lifecycleLock.lock()
        guard acceptsNewTasks else {
            lifecycleLock.unlock()
            return
        }
        acceptsNewTasks = false
        session.invalidateAndCancel()
        lifecycleLock.unlock()
    }

    func finishTasksAndInvalidate() {
        lifecycleLock.lock()
        guard acceptsNewTasks else {
            lifecycleLock.unlock()
            return
        }
        acceptsNewTasks = false
        session.finishTasksAndInvalidate()
        lifecycleLock.unlock()
    }
}

private final class URLSessionTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var isCancelled = false

    func store(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let shouldCancel = isCancelled
        lock.unlock()
        if shouldCancel {
            task.cancel()
        }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let task = task
        lock.unlock()
        task?.cancel()
    }
}

public actor TransportSessionRegistry {
    private enum SessionIdentity: Hashable {
        case account(TransportSessionKey)
        case media(source: TransportSessionKey, origin: TransportOrigin)

        var sourceKey: TransportSessionKey {
            switch self {
            case .account(let key), .media(let key, _): return key
            }
        }
    }

    private var sessions: [SessionIdentity: TransportSession] = [:]
    private let testProtocolClasses: [AnyClass]

    static let maxConnectionsPerHost = 6

    public init() {
        self.testProtocolClasses = []
    }

    init(testProtocolClasses: [AnyClass]) {
        self.testProtocolClasses = testProtocolClasses
    }

    func session(
        for key: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy
    ) throws -> TransportSession {
        if case .pinnedLeaf(_, let revision) = trustPolicy,
           revision != key.trustRevision {
            throw TransportError.sessionConfigurationMismatch
        }
        if let existing = sessions[.account(key)] {
            guard existing.matches(credential: credential, trustPolicy: trustPolicy) else {
                throw TransportError.sessionConfigurationMismatch
            }
            return existing
        }
        let created = try makeSession(key: key, credential: credential, trustPolicy: trustPolicy)
        sessions[.account(key)] = created
        return created
    }

    /// Delivery grants must stay isolated from DAV cookies, credentials and certificate
    /// overrides even when a redirect returns to the DAV origin.
    func mediaSession(for sourceKey: TransportSessionKey, origin: TransportOrigin) throws -> TransportSession {
        let identity = SessionIdentity.media(source: sourceKey, origin: origin)
        if let existing = sessions[identity] { return existing }
        let key = try TransportSessionKey(
            accountID: sourceKey.accountID,
            credentialRevision: sourceKey.credentialRevision.rawValue,
            origin: origin,
            trustRevision: sourceKey.trustRevision,
            role: sourceKey.role
        )
        let created = try makeSession(
            key: key, credential: .anonymous, trustPolicy: .system, isAnonymousMediaSession: true
        )
        sessions[identity] = created
        return created
    }

    public func invalidate(_ key: TransportSessionKey) {
        invalidateAll { $0 == key }
    }

    public func invalidateAll(where predicate: (TransportSessionKey) -> Bool) {
        for key in Array(sessions.keys) where predicate(key.sourceKey) {
            sessions.removeValue(forKey: key)?.invalidateAndCancel()
        }
    }

    public func drainAll() {
        for session in sessions.values {
            session.finishTasksAndInvalidate()
        }
        sessions.removeAll()
    }

    public var liveSessionCount: Int { sessions.count }

    private func makeSession(
        key: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy,
        isAnonymousMediaSession: Bool = false
    ) throws -> TransportSession {
        guard let origin = key.origin else {
            throw TransportError.invalidOrigin(reason: "session key is not an HTTP endpoint")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = Self.maxConnectionsPerHost
        if !testProtocolClasses.isEmpty {
            configuration.protocolClasses = testProtocolClasses
        }
        let delegate = TransportSessionDelegate(
            credential: credential,
            trustPolicy: trustPolicy,
            origin: origin,
            isAnonymousMediaSession: isAnonymousMediaSession
        )
        let urlSession = OfflineNetworkSession.make(configuration: configuration, delegate: delegate, delegateQueue: nil)
        return TransportSession(
            key: key,
            session: urlSession,
            delegate: delegate,
            credential: credential,
            trustPolicy: trustPolicy
        )
    }
}
