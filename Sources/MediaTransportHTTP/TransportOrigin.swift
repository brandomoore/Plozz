import Foundation

public struct TransportOrigin: Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init?(url: URL) {
        guard url.user == nil, url.password == nil else {
            return nil
        }
        guard let rawScheme = url.scheme?.lowercased(),
              rawScheme == "http" || rawScheme == "https" else {
            return nil
        }
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        let effectivePort = url.port ?? TransportOrigin.defaultPort(forScheme: rawScheme)
        guard (1...65_535).contains(effectivePort) else {
            return nil
        }
        self.scheme = rawScheme
        self.host = rawHost
        self.port = effectivePort
    }

    init?(scheme: String, host: String, port: Int) {
        let scheme = scheme.lowercased()
        let host = host.lowercased()
        guard scheme == "http" || scheme == "https",
              !host.isEmpty,
              (1...65_535).contains(port) else {
            return nil
        }
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    public var isSecure: Bool { scheme == "https" }

    public var displayString: String {
        let displayedHost = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(displayedHost):\(port)"
    }

    public func url(path: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host.contains(":") ? "[\(host)]" : host
        if port != TransportOrigin.defaultPort(forScheme: scheme) {
            components.port = port
        }
        components.path = path
        return components.url
    }

    static func defaultPort(forScheme scheme: String) -> Int {
        scheme == "https" ? 443 : 80
    }
}

public func redactedURLDescription(_ url: URL) -> String {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return "<invalid-url>"
    }
    components.user = nil
    components.password = nil
    components.queryItems = nil
    components.query = nil
    components.fragment = nil
    return components.string ?? "\(components.scheme ?? "?")://\(components.host ?? "?")"
}

public enum RedirectDecision: Equatable, Sendable {
    case follow(URLRequest)
    case reject(TransportError)
}

public enum RedirectPolicy {
    public static func evaluate(
        original request: URLRequest,
        newRequest: URLRequest
    ) -> RedirectDecision {
        guard let requestURL = request.url, let originOrigin = TransportOrigin(url: requestURL) else {
            return .reject(.invalidOrigin(reason: "original request has no valid URL"))
        }
        guard let newURL = newRequest.url, let newOrigin = TransportOrigin(url: newURL) else {
            return .reject(.invalidOrigin(reason: "redirect target has no valid URL"))
        }

        guard newOrigin == originOrigin else {
            if originOrigin.isSecure && !newOrigin.isSecure {
                return .reject(
                    .insecureRedirectDowngradeRejected(
                        from: originOrigin.displayString,
                        to: newOrigin.displayString
                    )
                )
            }
            return .reject(
                .crossOriginRedirectRejected(
                    from: originOrigin.displayString,
                    to: newOrigin.displayString
                )
            )
        }

        var sanitized = newRequest
        if let authorization = request.value(forHTTPHeaderField: "Authorization") {
            sanitized.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        return .follow(sanitized)
    }
}
