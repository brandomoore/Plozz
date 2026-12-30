import Foundation

public enum SourceLocality: Int, Codable, Sendable, Hashable, Comparable {
    case remote = 0
    case unknown = 1
    case local = 2

    public static func < (lhs: SourceLocality, rhs: SourceLocality) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var rank: Int { rawValue }
}

public enum SourceLocalityClassifier {
    public static func classify(url: URL?) -> SourceLocality {
        classify(host: url?.host)
    }

    public static func classify(host rawHost: String?) -> SourceLocality {
        guard let host = rawHost?.lowercased(), !host.isEmpty else { return .unknown }

        if host == "localhost" || host == "127.0.0.1" || host == "::1" { return .local }

        if let ipv6 = classifyIPv6(host) { return ipv6 }

        if let octets = leadingIPv4(host) {
            return classifyIPv4(octets)
        }

        if host.hasSuffix(".local") { return .local }

        if host.hasSuffix(".ts.net") { return .remote }

        return .unknown
    }

    /// Tailscale's fd7a:115c:a1e0::/48 tunnel addresses fall inside the local IPv6 range, so
    /// check them before the general ULA rule.
    static func classifyIPv6(_ rawHost: String) -> SourceLocality? {
        var host = rawHost
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        let addr = (host.split(separator: "%").first.map(String.init) ?? host).lowercased()
        guard addr.contains("::") || addr.filter({ $0 == ":" }).count >= 2 else { return nil }

        if addr == "::1" { return .local }                 // loopback
        if addr.hasPrefix("fd7a:115c:a1e0") { return .remote } // Tailscale ULA — the tunnel
        if addr.hasPrefix("fe8") || addr.hasPrefix("fe9")
            || addr.hasPrefix("fea") || addr.hasPrefix("feb") { return .local }
        if addr.hasPrefix("fc") || addr.hasPrefix("fd") { return .local }
        return .remote
    }

    static func classifyIPv4(_ octets: [Int]) -> SourceLocality {
        guard octets.count == 4 else { return .unknown }
        switch (octets[0], octets[1]) {
        case (127, _):
            return .local                    // loopback
        case (10, _), (192, 168):
            return .local                    // RFC1918 home LAN
        case (172, 16...31):
            return .local                    // RFC1918 (Docker bridge / LAN)
        case (169, 254):
            return .local                    // link-local
        case (100, 64...127):
            return .remote                   // CGNAT 100.64.0.0/10 — Tailscale tunnel
        default:
            return .remote                   // routable public address
        }
    }

    /// Only plex.direct embeds an IPv4 address in a hyphenated first label. The same label on a
    /// Tailscale host can falsely suggest a LAN route.
    public static func leadingIPv4(_ host: String) -> [Int]? {
        let dotted = host.split(separator: ".").map(String.init)
        if dotted.count == 4, let octets = octetsIfValid(dotted) { return octets }
        guard host.hasSuffix(".plex.direct") else { return nil }
        let firstLabel = host.split(separator: ".").first.map(String.init) ?? host
        let hyphenated = firstLabel.split(separator: "-").map(String.init)
        if hyphenated.count == 4, let octets = octetsIfValid(hyphenated) { return octets }
        return nil
    }

    private static func octetsIfValid(_ parts: [String]) -> [Int]? {
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return octets
    }
}
