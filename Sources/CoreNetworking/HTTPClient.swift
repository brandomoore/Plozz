import Foundation
import CoreModels
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol HTTPClient: Sendable {
    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse)

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse)
}

public struct HTTPRequestNotSentError: Error, Sendable {
    public let underlying: AppError

    public init(underlying: AppError) {
        self.underlying = underlying
    }
}

public extension HTTPURLResponse {
    static func validRevalidationTag(_ tag: String?) -> Bool {
        guard let tag, tag.utf8.count <= 512 else { return false }
        let quoted = tag.hasPrefix("W/") ? tag.dropFirst(2) : tag[...]
        return quoted.count >= 2 && quoted.first == "\"" && quoted.last == "\"" &&
            quoted.dropFirst().dropLast().utf8.allSatisfy { $0 == 33 || (35...126).contains($0) }
    }

    func validateSuccessStatus() throws {
        HTTPResponseDiagnostics.recordHTTPFailure(status: statusCode)
        switch statusCode {
        case 200...299: return
        case 401, 403: throw AppError.unauthorized
        case 404: throw AppError.notFound
        case 409: throw AppError.conflict
        case 429: throw AppError.rateLimited(retryAfter: value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
        default: throw AppError.invalidResponse
        }
    }
}

/// A rejected TLS identity is not an offline HTTPS port. Discovery must not fall back to HTTP on
/// this error.
public struct HTTPServerTrustFailure: Error, Sendable {
    public init() {}
}

final class HTTPRequestDeliveryEvidence: @unchecked Sendable {
    private let lock = NSLock()
    private var hasTransactions = false
    private var requestStarted = false
    private var sentBody = false

    func recordTransactions(requestStarted values: [Bool]) {
        lock.lock()
        defer { lock.unlock() }
        hasTransactions = hasTransactions || !values.isEmpty
        requestStarted = requestStarted || values.contains(true)
    }

    func recordBodyBytes(_ count: Int64) {
        lock.lock()
        defer { lock.unlock() }
        sentBody = sentBody || count > 0
    }

    var confirmedNotSent: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasTransactions && !requestStarted && !sentBody
    }
}

class HTTPDeliveryTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let evidence: HTTPRequestDeliveryEvidence?

    init(evidence: HTTPRequestDeliveryEvidence?) {
        self.evidence = evidence
        super.init()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        evidence?.recordBodyBytes(task.countOfBytesSent)
        evidence?.recordTransactions(requestStarted: metrics.transactionMetrics.map { transaction in
            let observedConnection = transaction.resourceFetchType == .networkLoad
            let observedHTTP = transaction.requestStartDate != nil || transaction.requestEndDate != nil
                || transaction.response != nil || transaction.responseStartDate != nil
                || transaction.responseEndDate != nil
            return !observedConnection || observedHTTP
        })
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        evidence?.recordBodyBytes(totalBytesSent)
    }
}

public extension HTTPClient {
    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await send(endpoint, baseURL: baseURL)
    }

    func decode<T: Decodable>(
        _ type: T.Type,
        from endpoint: Endpoint,
        baseURL: URL,
        decoder: JSONDecoder = .plozz
    ) async throws -> T {
        try await decodeResponse(type, from: endpoint, baseURL: baseURL, decoder: decoder).value
    }

    func decodeResponse<T: Decodable>(
        _ type: T.Type,
        from endpoint: Endpoint,
        baseURL: URL,
        decoder: JSONDecoder = .plozz
    ) async throws -> (value: T, response: HTTPURLResponse) {
        let (data, response) = try await send(endpoint, baseURL: baseURL)
        return (try decodeBody(type, data: data, response: response, endpoint: endpoint, decoder: decoder), response)
    }

    func decodeBody<T: Decodable>(
        _ type: T.Type, data: Data, response: HTTPURLResponse, endpoint: Endpoint, decoder: JSONDecoder = .plozz
    ) throws -> T {
        let diagnostic = PerformanceDiagnostics.shared.begin(
            .serverDecode, provider: PerformanceDiagnostics.provider, metrics: .init(bytes: data.count)
        )
        do {
            let value = try decoder.decode(T.self, from: data)
            diagnostic?.finish(.succeeded)
            return value
        } catch {
            diagnostic?.finish(.failed)
            HTTPResponseDiagnostics.recordDecodeFailure(error, data: data, response: response)
            let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "<none>"
            PlozzLog.networking.error(
                "Decode failed method=\(endpoint.method.rawValue) path=\(endpoint.path) "
                    + "type=\(String(describing: T.self)) status=\(response.statusCode) "
                    + "bytes=\(data.count) contentType=\(contentType) "
                    + "payload=\(HTTPDecodeDiagnostics.payloadShape(data)) "
                    + "error=\(HTTPDecodeDiagnostics.failureDescription(error))"
            )
            throw AppError.decoding
        }
    }
}

enum HTTPDecodeDiagnostics {
    static func failureDescription(_ error: Error) -> String {  // l10n:content — developer-facing decode diagnostic, only ever logged
        switch error {
        case let DecodingError.keyNotFound(key, context):
            return "keyNotFound(\(key.stringValue)) at \(codingPath(context.codingPath))"
        case let DecodingError.typeMismatch(type, context):
            return "typeMismatch(\(String(describing: type))) at \(codingPath(context.codingPath))"
        case let DecodingError.valueNotFound(type, context):
            return "valueNotFound(\(String(describing: type))) at \(codingPath(context.codingPath))"
        case let DecodingError.dataCorrupted(context):
            return "dataCorrupted at \(codingPath(context.codingPath))"
        default:
            return String(describing: type(of: error))
        }
    }

    static func payloadShape(_ data: Data) -> String {
        guard !data.isEmpty else { return "empty" }
        guard let value = try? JSONSerialization.jsonObject(with: data) else {
            return "nonJSON"
        }
        if let object = value as? [String: Any] {
            return "object(keys:\(object.keys.sorted().joined(separator: ",")))"
        }
        if let array = value as? [Any] {
            return "array(count:\(array.count))"
        }
        return String(describing: type(of: value))
    }

    private static func codingPath(_ path: [CodingKey]) -> String {
        guard !path.isEmpty else { return "<root>" }
        return path.map { key in
            if let index = key.intValue { return "[\(index)]" }
            return key.stringValue
        }.joined(separator: ".")
    }
}

public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(session: URLSession = .plozzDefault) {
        self.session = session
    }

    func session(for endpoint: Endpoint) -> URLSession {
        guard endpoint.usesPlaybackTimeout, session === URLSession.plozzInteractive || session === URLSession.plozzDefault
        else { return session }
        return .plozzPlaybackResolution
    }

    public func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let (data, http) = try await sendRaw(endpoint, baseURL: baseURL)
        try http.validateSuccessStatus()
        return (data, http)
    }

    public func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        try OfflineMode.shared.requireNetworkAccess()
        let session = session(for: endpoint)
        var request = try Self.makeRequest(endpoint, baseURL: baseURL)
        let started = HTTPResponseDiagnostics.isCapturing ? ProcessInfo.processInfo.systemUptime : nil
        let ledgerStarted = NetworkLedger.isEnabled ? ProcessInfo.processInfo.systemUptime : nil
        var capturedStatus: Int?
        var capturedNetworkCode: Int?
        var capturedBytes = 0
        var capturedFormat = PlaybackFailureDiagnostic.Format.unknown
        var joinedSharedTransfer = false
        defer {
            if let ledgerStarted {
                NetworkLedger.emit(NetworkLedger.makeLine(
                    method: endpoint.method.rawValue,
                    path: endpoint.path,
                    status: capturedStatus,
                    milliseconds: Int((ProcessInfo.processInfo.systemUptime - ledgerStarted) * 1_000),
                    bytes: capturedBytes,
                    coalesced: joinedSharedTransfer,
                    route: HTTPResponseDiagnostics.effectiveRoute.rawValue,
                    query: NetworkLedger.querySummary(endpoint.queryItems),
                    error: capturedNetworkCode
                ))
            }
        }
        defer {
            if let started {
                HTTPResponseDiagnostics.recordRequest(ResponseRequestDiagnostic(
                    route: HTTPResponseDiagnostics.effectiveRoute, method: endpoint.method.rawValue,
                    elapsedMilliseconds: Int((ProcessInfo.processInfo.systemUptime - started) * 1_000),
                    httpStatus: capturedStatus, urlErrorCode: capturedNetworkCode,
                    bytes: capturedBytes, format: capturedFormat,
                    requestTimeoutMilliseconds: Int(session.configuration.timeoutIntervalForRequest * 1_000),
                    resourceTimeoutMilliseconds: Int(session.configuration.timeoutIntervalForResource * 1_000)
                ))
            }
        }
        if endpoint.reportsUndeliveredRequests { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let delivery = endpoint.reportsUndeliveredRequests ? HTTPRequestDeliveryEvidence() : nil

        let requestLabel = endpoint.redactsURLForLogging ? "<private>" : PlozzLog.redact(url: request.url ?? baseURL)
        PlozzLog.networking.debug("→ \(endpoint.method.rawValue) \(requestLabel)")

        let data: Data
        let response: URLResponse
        let diagnostic = PerformanceDiagnostics.shared.begin(
            .serverRequest, provider: PerformanceDiagnostics.provider
        )
        do {
            let delegate: (any URLSessionTaskDelegate)?
            switch endpoint.redirectPolicy {
            case .follow:
                delegate = delivery.map { HTTPDeliveryTaskDelegate(evidence: $0) }
            case .sameOrigin:
                delegate = SameOriginHTTPRedirectDelegate(url: request.url ?? baseURL, evidence: delivery)
            case .doNotFollow:
                delegate = NoHTTPRedirectDelegate(evidence: delivery)
            }
            if let limit = endpoint.maximumResponseBytes {
                guard limit > 0 else { throw URLError(.dataLengthExceedsMaximum) }
                let (bytes, received) = try await session.bytes(for: request, delegate: delegate)
                defer { bytes.task.cancel() }
                guard received.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
                var receivedData = Data()
                for try await byte in bytes {
                    guard receivedData.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                    receivedData.append(byte)
                }
                try Task.checkCancellation()
                (data, response) = (receivedData, received)
            } else if endpoint.method == .get, request.httpBody == nil,
               endpoint.allowsAutomaticAddressRetry, endpoint.allowsRequestCoalescing,
               !endpoint.reportsUndeliveredRequests,
               let url = request.url {
                let key = HTTPRequestCoalescer.Key(
                    method: endpoint.method.rawValue, url: url.absoluteString,
                    headers: Self.coalescingHeaderFingerprint(request.allHTTPHeaderFields ?? [:]),
                    lane: String(UInt(bitPattern: ObjectIdentifier(session))), redirectPolicy: endpoint.redirectPolicy
                )
                let boxedDelegate = UncheckedSendableDelegate(delegate: delegate)
                let boxedRequest = request
                let shared = try await HTTPRequestCoalescer.shared.perform(key: key) {
                    let (data, response) = try await session.data(
                        for: boxedRequest, delegate: boxedDelegate.delegate
                    )
                    return HTTPRequestCoalescer.Payload(data: data, response: response)
                }
                (data, response) = (shared.payload.data, shared.payload.response)
                joinedSharedTransfer = shared.joined
            } else {
                (data, response) = try await session.data(for: request, delegate: delegate)
            }
            try Task.checkCancellation()
        } catch let urlError as URLError {
            capturedNetworkCode = urlError.errorCode
            HTTPResponseDiagnostics.recordTransportFailure(urlError)
            diagnostic?.finish(
                urlError.code == .cancelled ? .cancelled : .failed,
                networkCode: urlError.errorCode
            )
            if delivery?.confirmedNotSent == true {
                throw HTTPRequestNotSentError(underlying: Self.map(urlError))
            }
            if endpoint.reportsServerTrustFailures {
                switch urlError.code {
                case .serverCertificateHasBadDate, .serverCertificateUntrusted,
                     .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                     .clientCertificateRejected, .clientCertificateRequired:
                    throw HTTPServerTrustFailure()
                default:
                    throw endpoint.redactsURLForLogging ? URLError(urlError.code) : urlError
                }
            }
            throw Self.map(urlError)
        } catch is CancellationError {
            diagnostic?.finish(.cancelled)
            throw AppError.cancelled
        } catch {
            diagnostic?.finish(.failed)
            if endpoint.reportsServerTrustFailures { throw error }
            throw AppError.serverUnreachable
        }

        guard let http = response as? HTTPURLResponse else {
            diagnostic?.finish(.failed)
            throw AppError.invalidResponse
        }
        capturedStatus = http.statusCode
        capturedBytes = data.count
        capturedFormat = data.isEmpty ? .empty : .init(mimeType: http.mimeType)
        diagnostic?.finish(
            (200...299).contains(http.statusCode) ? .succeeded : .failed,
            metrics: .init(bytes: data.count), httpStatus: http.statusCode
        )

        PlozzLog.networking.debug(
            "← \(http.statusCode) \(endpoint.method.rawValue) "
                + "\(requestLabel) bytes=\(data.count)"
        )
        return (data, http)
    }

    /// This fingerprint contains raw header values, including credentials. Keep it in memory
    /// and out of logs.
    static func coalescingHeaderFingerprint(_ headers: [String: String]) -> String {
        headers.map { "\($0.key.lowercased())=\($0.value)" }.sorted().joined(separator: "\n")
    }

    static func makeRequest(_ endpoint: Endpoint, baseURL: URL) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw AppError.invalidResponse
        }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + endpoint.path
        if !endpoint.queryItems.isEmpty {
            components.queryItems = (components.queryItems ?? []) + endpoint.queryItems
        }
        guard let url = components.url else { throw AppError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.httpBody = endpoint.body
        for (key, value) in endpoint.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    static func map(_ error: URLError) -> AppError {
        switch error.code {
        case .cancelled:
            return .cancelled
        case .dataLengthExceedsMaximum:
            return .invalidResponse
        case .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost,
             .timedOut, .networkConnectionLost, .dnsLookupFailed, .secureConnectionFailed:
            return .serverUnreachable
        default:
            return .serverUnreachable
        }
    }
}

final class NoHTTPRedirectDelegate: HTTPDeliveryTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct UncheckedSendableDelegate: @unchecked Sendable {
    let delegate: (any URLSessionTaskDelegate)?
}

final class SameOriginHTTPRedirectDelegate: HTTPDeliveryTaskDelegate, @unchecked Sendable {
    private let origin: NetworkOrigin?

    init(url: URL, evidence: HTTPRequestDeliveryEvidence? = nil) {
        self.origin = Self.origin(of: url)
        super.init(evidence: evidence)
    }

    func allowedRequest(_ request: URLRequest) -> URLRequest? {
        guard let origin, let url = request.url,
              Self.origin(of: url) == origin else { return nil }
        return request
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(allowedRequest(request))
    }

    private static func origin(of url: URL) -> NetworkOrigin? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              let scheme = components.scheme, let host = components.host else { return nil }
        return try? NetworkOrigin(scheme: scheme, host: host, port: components.port)
    }
}

public extension URLSession {
    static let plozzSignIn: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return OfflineNetworkSession.make(configuration: config)
    }()

    static let plozzDefault: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return OfflineNetworkSession.make(configuration: config)
    }()

    /// The request timeout excludes time queued for a connection. A separate pool keeps
    /// foreground reads from waiting behind background enrichment.
    static let plozzInteractive: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.waitsForConnectivity = false
        return OfflineNetworkSession.make(configuration: config)
    }()

    static let plozzPlaybackResolution: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.waitsForConnectivity = false
        return OfflineNetworkSession.make(configuration: config)
    }()

    static var plozzDiscovery: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.allowsConstrainedNetworkAccess = true
        return OfflineNetworkSession.make(configuration: config)
    }
}

public extension JSONDecoder {
    static var plozz: JSONDecoder {
        let decoder = JSONDecoder()
        return decoder
    }
}
