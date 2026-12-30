import Foundation

public enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

public struct Endpoint: Sendable {
    public enum RedirectPolicy: Hashable, Sendable {
        case follow
        case sameOrigin
        case doNotFollow
    }

    public var method: HTTPMethod
    public var path: String
    public var queryItems: [URLQueryItem]
    public var headers: [String: String]
    public var body: Data?
    public var redirectPolicy: RedirectPolicy
    /// Some GETs start server work, so replaying them at a second address can run that work
    /// twice.
    public var allowsAutomaticAddressRetry: Bool
    public var allowsRequestCoalescing: Bool
    public var reportsUndeliveredRequests: Bool = false
    /// Tracker URL paths can identify what someone watched even after credentials are redacted.
    public var redactsURLForLogging: Bool = false
    public var maximumResponseBytes: Int?
    public var reportsServerTrustFailures: Bool = false
    public var usesPlaybackTimeout = false

    public init(
        method: HTTPMethod = .get,
        path: String,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data? = nil,
        redirectPolicy: RedirectPolicy = .follow,
        allowsAutomaticAddressRetry: Bool = true,
        allowsRequestCoalescing: Bool = false
    ) {
        self.method = method
        self.path = path
        self.queryItems = queryItems
        self.headers = headers
        self.body = body
        self.redirectPolicy = redirectPolicy
        self.allowsAutomaticAddressRetry = allowsAutomaticAddressRetry
        self.allowsRequestCoalescing = allowsRequestCoalescing
    }

    public func jsonBody<T: Encodable>(_ value: T, encoder: JSONEncoder = JSONEncoder()) throws -> Endpoint {
        var copy = self
        copy.body = try encoder.encode(value)
        copy.headers["Content-Type"] = "application/json"
        return copy
    }
}
