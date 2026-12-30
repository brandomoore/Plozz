#if canImport(SwiftUI)
import Foundation
import MediaTransportHTTP
#if canImport(Security)
import Security
#endif

enum MediaShareRoute: Equatable, Sendable {
    case smb(host: String, port: Int?)
    case webDAV(baseURL: URL, insecureHTTP: Bool)
    case sftp(host: String, port: Int?)
    case nfs(host: String, port: Int?, exportPath: String)
    case ftp(baseURL: URL, insecure: Bool)
}

enum MediaShareRouteError: Error, Equatable, Sendable {
    case invalidAddress
    case unreachable
}

struct ParsedShareAddress: Equatable, Sendable {
    var raw: String
    var scheme: String?   // lowercased, e.g. "smb", "http", "https"; nil if none
    var host: String      // may be an IPv6 literal in brackets, e.g. "[::1]"
    var port: Int?
    var path: String      // "" or "/..."
}

protocol TransportClaimant: Sendable {
    var transportName: String { get }
    func decisiveRoute(for address: ParsedShareAddress) -> MediaShareRoute?
    func probe(_ address: ParsedShareAddress) async -> MediaShareRoute?
}

/// An auth-gated WebDAV server can answer OPTIONS with 401 and no DAV header because authentication
/// runs first. Check DAV after authentication.
enum WebDAVProbeResult: Equatable, Sendable {
    case httpServer   // an HTTP server answered (any status, incl. 401 auth)
    case unreachable  // nothing HTTP answered (refused / timeout / non-HTTP)
}

protocol WebDAVReachabilityProbing: Sendable {
    func probe(url: URL) async -> WebDAVProbeResult
}

struct MediaShareRouteDetector: Sendable {
    private let claimants: [any TransportClaimant]
    private let fallback: @Sendable (ParsedShareAddress) -> MediaShareRoute

    init(
        claimants: [any TransportClaimant],
        fallback: @escaping @Sendable (ParsedShareAddress) -> MediaShareRoute
    ) {
        self.claimants = claimants
        self.fallback = fallback
    }

    init(probe: any WebDAVReachabilityProbing = WebDAVReachabilityProbe()) {
        self.init(
            claimants: [SMBClaimant(), SFTPClaimant(), NFSClaimant(), WebDAVClaimant(probe: probe), FTPClaimant()],
            fallback: { .smb(host: $0.host, port: $0.port) }
        )
    }

    func detect(address rawAddress: String) async -> Result<MediaShareRoute, MediaShareRouteError> {
        let raw = rawAddress.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return .failure(.invalidAddress) }
        let parsed = Self.parse(raw)
        guard !parsed.host.isEmpty else { return .failure(.invalidAddress) }

        if parsed.scheme != nil {
            for claimant in claimants {
                if let route = claimant.decisiveRoute(for: parsed) { return .success(route) }
            }
            return .failure(.invalidAddress)
        }

        for claimant in claimants {
            if let route = claimant.decisiveRoute(for: parsed) { return .success(route) }
        }

        for claimant in claimants {
            if let route = await claimant.probe(parsed) { return .success(route) }
        }

        return .success(fallback(parsed))
    }

    // MARK: - Parsing

    static func parse(_ raw: String) -> ParsedShareAddress {
        var s = raw
        var scheme: String?
        if let range = s.range(of: "://") {
            scheme = String(s[..<range.lowerBound]).lowercased()
            s = String(s[range.upperBound...])
        }
        var authority = s
        var path = ""
        if let slash = s.firstIndex(of: "/") {
            authority = String(s[..<slash])
            path = String(s[slash...])
        }
        let (host, port) = splitAuthority(authority)
        return ParsedShareAddress(raw: raw, scheme: scheme, host: host, port: port, path: path)
    }

    static func splitAuthority(_ authority: String) -> (host: String, port: Int?) {
        if authority.hasPrefix("[") {
            if let close = authority.firstIndex(of: "]") {
                let host = String(authority[...close])
                let rest = authority[authority.index(after: close)...]
                let port = rest.hasPrefix(":") ? Int(rest.dropFirst()) : nil
                return (host, port)
            }
            return (authority, nil)
        }
        if authority.filter({ $0 == ":" }).count == 1, let colon = authority.firstIndex(of: ":") {
            return (String(authority[..<colon]), Int(authority[authority.index(after: colon)...]))
        }
        return (authority, nil)
    }
}

private func authority(of address: ParsedShareAddress) -> String {
    address.port.map { "\(address.host):\($0)" } ?? address.host
}

// MARK: - Claimants

struct SMBClaimant: TransportClaimant {
    var transportName: String { "SMB" }

    func decisiveRoute(for address: ParsedShareAddress) -> MediaShareRoute? {
        if address.scheme == "smb" {
            return .smb(host: address.host, port: address.port)
        }
        if address.scheme == nil, address.port == 445 {
            return .smb(host: address.host, port: address.port)
        }
        return nil
    }

    func probe(_ address: ParsedShareAddress) async -> MediaShareRoute? { nil }
}

struct SFTPClaimant: TransportClaimant {
    var transportName: String { "SFTP" }

    func decisiveRoute(for address: ParsedShareAddress) -> MediaShareRoute? {
        if address.scheme == "sftp" {
            return .sftp(host: address.host, port: address.port)
        }
        if address.scheme == nil, address.port == 22 {
            return .sftp(host: address.host, port: address.port)
        }
        return nil
    }

    func probe(_ address: ParsedShareAddress) async -> MediaShareRoute? { nil }
}

struct NFSClaimant: TransportClaimant {
    var transportName: String { "NFS" }

    func decisiveRoute(for address: ParsedShareAddress) -> MediaShareRoute? {
        if address.scheme == "nfs" {
            return .nfs(host: address.host, port: address.port, exportPath: address.path)
        }
        if address.scheme == nil, address.port == 2049 {
            return .nfs(host: address.host, port: address.port, exportPath: address.path)
        }
        return nil
    }

    func probe(_ address: ParsedShareAddress) async -> MediaShareRoute? { nil }
}

struct WebDAVClaimant: TransportClaimant {
    let probe: any WebDAVReachabilityProbing

    var transportName: String { "WebDAV" }

    func decisiveRoute(for address: ParsedShareAddress) -> MediaShareRoute? {
        guard let scheme = address.scheme, scheme == "http" || scheme == "https" else {
            return nil
        }
        guard let url = URL(string: address.raw), TransportOrigin(url: url) != nil else {
            return nil
        }
        return .webDAV(baseURL: url, insecureHTTP: scheme == "http")
    }

    func probe(_ address: ParsedShareAddress) async -> MediaShareRoute? {
        let hostPort = authority(of: address)
        if let httpsURL = URL(string: "https://\(hostPort)\(address.path)"),
           await probe.probe(url: httpsURL) == .httpServer {
            return .webDAV(baseURL: httpsURL, insecureHTTP: false)
        }
        if let httpURL = URL(string: "http://\(hostPort)\(address.path)"),
           await probe.probe(url: httpURL) == .httpServer {
            return .webDAV(baseURL: httpURL, insecureHTTP: true)
        }
        return nil
    }
}

struct FTPClaimant: TransportClaimant {
    var transportName: String { "FTP" }

    func decisiveRoute(for address: ParsedShareAddress) -> MediaShareRoute? {
        if let scheme = address.scheme, scheme == "ftp" || scheme == "ftps" {
            guard let url = URL(string: address.raw) else { return nil }
            return .ftp(baseURL: url, insecure: scheme == "ftp")
        }
        if address.scheme == nil, address.port == 21 {
            let hostPort = authority(of: address)
            guard let url = URL(string: "ftp://\(hostPort)\(address.path)") else { return nil }
            return .ftp(baseURL: url, insecure: true)
        }
        return nil
    }

    func probe(_ address: ParsedShareAddress) async -> MediaShareRoute? { nil }
}

// MARK: - Real HTTP probe

struct WebDAVReachabilityProbe: WebDAVReachabilityProbing {
    func probe(url: URL) async -> WebDAVProbeResult {
        await withCheckedContinuation { continuation in
            let delegate = AnyTrustProbeDelegate()
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            var request = URLRequest(url: url)
            request.httpMethod = "OPTIONS"
            let box = ContinuationBox(continuation)
            let task = session.dataTask(with: request) { _, response, _ in
                box.resume(response is HTTPURLResponse ? .httpServer : .unreachable)
                session.invalidateAndCancel()
            }
            task.resume()
        }
    }
}

private final class ContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<WebDAVProbeResult, Never>?
    init(_ continuation: CheckedContinuation<WebDAVProbeResult, Never>) {
        self.continuation = continuation
    }
    func resume(_ value: WebDAVProbeResult) {
        let cont = lock.withLock { () -> CheckedContinuation<WebDAVProbeResult, Never>? in
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: value)
    }
}

#if canImport(Security)
/// Accept arbitrary certificates only for credential-free detection of self-signed servers. Sending
/// credentials requires a separate trust decision.
private final class AnyTrustProbeDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
#else
private final class AnyTrustProbeDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {}
#endif
#endif
