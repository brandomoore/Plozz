import CoreModels
import Foundation
import CoreNetworking
import MediaTransportCore
import MediaTransportHTTP
#if canImport(Security)
import Security
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct WebDAVOnboardingFolder: Equatable, Sendable, Identifiable {
    public let path: String
    public let name: String
    public var id: String { path }

    public init(path: String, name: String) {
        self.path = path
        self.name = name
    }
}

public enum WebDAVOnboardingError: Error, Equatable, Sendable {
    case invalidURL
    case notSecure           // a reusable credential over plain http
    case unreachable         // couldn't connect at all
    case untrusted           // TLS trust failed and no pin was approved
    case authenticationFailed
    case notWebDAV           // reachable HTTP server but not a WebDAV share
    case forbidden
    case serverError
    case cancelled
}

public enum WebDAVTrustPreflight: Equatable, Sendable {
    case systemTrusted
    case needsApproval(sha256: Data)
    case unreachable
}

public enum WebDAVOnboardingTrust: Equatable, Sendable {
    case system
    case pinnedLeaf(sha256: Data)

    func policy(revision: UUID) -> TrustPolicy {
        switch self {
        case .system: return .system
        case .pinnedLeaf(let sha256): return .pinnedLeaf(sha256: sha256, revision: revision)
        }
    }
}

public protocol WebDAVOnboardingProbing: Sendable {
    func preflightTrust(url: URL) async -> WebDAVTrustPreflight
    func validate(
        url: URL,
        credential: WebDAVCredential,
        trust: WebDAVOnboardingTrust
    ) async -> Result<Void, WebDAVOnboardingError>
    func listFolders(
        url: URL,
        path: String,
        credential: WebDAVCredential,
        trust: WebDAVOnboardingTrust
    ) async -> Result<[WebDAVOnboardingFolder], WebDAVOnboardingError>
}

public struct WebDAVOnboardingProbe: WebDAVOnboardingProbing {
    private let registryFactory: @Sendable () -> TransportSessionRegistry

    public init() {
        self.registryFactory = { TransportSessionRegistry() }
    }

    init(registryFactory: @escaping @Sendable () -> TransportSessionRegistry) {
        self.registryFactory = registryFactory
    }
    private static let onboardingTrustRevision = UUID(
        uuid: (1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1)
    )

    public func preflightTrust(url: URL) async -> WebDAVTrustPreflight {
        #if canImport(Security)
        guard let origin = TransportOrigin(url: url), origin.isSecure else {
            return .unreachable
        }
        return await withCheckedContinuation { continuation in
            let delegate = LeafCapturingDelegate(host: origin.host) { result in
                continuation.resume(returning: result)
            }
            let configuration = URLSessionConfiguration.ephemeral
            let session = OfflineNetworkSession.make(configuration: configuration, delegate: delegate, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.httpMethod = "OPTIONS"
            request.timeoutInterval = 15
            let task = session.dataTask(with: request)
            task.resume()
        }
        #else
        return .unreachable
        #endif
    }

    public func validate(
        url: URL,
        credential: WebDAVCredential,
        trust: WebDAVOnboardingTrust
    ) async -> Result<Void, WebDAVOnboardingError> {
        guard let origin = TransportOrigin(url: url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let root = WebDAVRoot(origin: origin, rawPath: components.percentEncodedPath) else {
            return .failure(.invalidURL)
        }
        guard let key = try? makeKey(origin: origin) else { return .failure(.invalidURL) }
        let client = WebDAVClient(registry: registryFactory())
        do {
            try await client.validateCollection(
                root: root,
                sessionKey: key,
                credential: credential,
                trustPolicy: trust.policy(revision: Self.onboardingTrustRevision)
            )
            return .success(())
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    public func listFolders(
        url: URL,
        path: String,
        credential: WebDAVCredential,
        trust: WebDAVOnboardingTrust
    ) async -> Result<[WebDAVOnboardingFolder], WebDAVOnboardingError> {
        guard let origin = TransportOrigin(url: url) else { return .failure(.invalidURL) }
        guard let root = WebDAVRoot(origin: origin, rawPath: path) else { return .failure(.invalidURL) }
        guard let key = try? makeKey(origin: origin) else { return .failure(.invalidURL) }
        let client = WebDAVClient(registry: registryFactory())
        do {
            let entries = try await client.listChildren(
                root: root,
                path: root.path,
                depth: .one,
                sessionKey: key,
                credential: credential,
                trustPolicy: trust.policy(revision: Self.onboardingTrustRevision)
            )
            let folders = entries
                .filter { $0.isCollection }
                .map { entry -> WebDAVOnboardingFolder in
                    let trimmed = entry.resolvedPath.hasSuffix("/") && entry.resolvedPath.count > 1
                        ? String(entry.resolvedPath.dropLast())
                        : entry.resolvedPath
                    // DAV returns decoded paths, but both `WebDAVRoot` and the
                    // saved base URL expect percent-encoded paths.
                    let name = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
                    return WebDAVOnboardingFolder(path: Self.percentEncodedPath(fromDecoded: trimmed), name: name)
                }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return .success(folders)
        } catch {
            return .failure(Self.mapError(error))
        }
    }

    private func makeKey(origin: TransportOrigin) throws -> TransportSessionKey {
        try TransportSessionKey(
            accountID: "onboarding",
            credentialRevision: UUID(),
            origin: origin,
            trustRevision: Self.onboardingTrustRevision,
            role: .metadata
        )
    }

    private static let unreservedPathCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    public static func percentEncodedPath(fromDecoded decoded: String) -> String {
        let segments = decoded.split(separator: "/", omittingEmptySubsequences: true)
        guard !segments.isEmpty else { return "/" }
        let encoded = segments.map { segment -> String in
            String(segment).addingPercentEncoding(withAllowedCharacters: unreservedPathCharacters)
                ?? String(segment)
        }
        return "/" + encoded.joined(separator: "/")
    }

    private static func mapError(_ error: Error) -> WebDAVOnboardingError {
        guard let transportError = error as? TransportError else { return .unreachable }
        switch transportError {
        case .authenticationFailed, .authenticationSchemeNotPermitted:
            return .authenticationFailed
        case .cleartextCredentialRejected:
            return .notSecure
        case .trustEvaluationFailed, .trustPinMismatch:
            return .untrusted
        case .cancelled:
            return .cancelled
        case .protocolError(let status, _):
            switch status {
            case 401: return .authenticationFailed
            case 403: return .forbidden
            case 500...599: return .serverError
            default: return .notWebDAV
            }
        case .transport:
            return .unreachable
        default:
            return .notWebDAV
        }
    }
}

#if canImport(Security)
private final class LeafCapturingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let host: String
    private let completion: @Sendable (WebDAVTrustPreflight) -> Void
    private let lock = NSLock()
    private var finished = false

    init(host: String, completion: @escaping @Sendable (WebDAVTrustPreflight) -> Void) {
        self.host = host
        self.completion = completion
    }

    private func finish(_ result: WebDAVTrustPreflight) {
        let shouldCall = lock.withLock {
            guard !finished else { return false }
            finished = true
            return true
        }
        if shouldCall { completion(result) }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if SystemTrustEvaluator.evaluateSystemTrust(trust, host: host) == nil {
            finish(.systemTrusted)
            completionHandler(.cancelAuthenticationChallenge, nil)
            session.invalidateAndCancel()
            return
        }
        if let leafDER = SystemTrustEvaluator.leafCertificateDER(from: trust) {
            finish(.needsApproval(sha256: LeafCertificateTrust.sha256(ofLeafCertificateDER: leafDER)))
        } else {
            finish(.unreachable)
        }
        completionHandler(.cancelAuthenticationChallenge, nil)
        session.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(.unreachable)
        session.invalidateAndCancel()
    }
}
#endif
