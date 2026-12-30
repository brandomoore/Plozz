import Foundation
import CoreModels

public struct PlexServerCandidate: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var baseURL: URL
    public var connectionURLs: [URL]
    public var accessToken: String
    public var isOwned: Bool

    public init(id: String, name: String, baseURL: URL, accessToken: String, isOwned: Bool) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.connectionURLs = [baseURL]
        self.accessToken = accessToken
        self.isOwned = isOwned
    }

    public init(id: String, name: String, connectionURLs: [URL], accessToken: String, isOwned: Bool) {
        self.id = id
        self.name = name
        self.baseURL = connectionURLs.first ?? URL(string: "https://localhost")!
        self.connectionURLs = connectionURLs
        self.accessToken = accessToken
        self.isOwned = isOwned
    }
}

public enum PlexConnectionSelector {
    struct Candidate {
        var uri: String?
        var isLocal: Bool
        var isRelay: Bool
        var isSecure: Bool
        /// Plex marks every bound interface as local, including VPN tunnels.
        var locality: SourceLocality
    }

    static func best(from connections: [PlexConnectionDTO]) -> URL? {
        ranked(from: connections).first
    }

    static func ranked(from connections: [PlexConnectionDTO]) -> [URL] {
        let candidates = connections.map {
            Candidate(
                uri: $0.uri,
                isLocal: $0.local ?? false,
                isRelay: $0.relay ?? false,
                isSecure: ($0.protocol ?? ($0.uri?.hasPrefix("https") == true ? "https" : "http")) == "https",
                locality: SourceLocalityClassifier.classify(url: $0.uri.flatMap { URL(string: $0) })
            )
        }
        let ranked = candidates
            .filter { $0.uri?.isEmpty == false }
            .sorted { lhs, rhs in
                if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
                return (lhs.isSecure ? 0 : 1) < (rhs.isSecure ? 0 : 1)
            }
        var seen = Set<String>()
        var urls: [URL] = []
        for candidate in ranked {
            guard let uri = candidate.uri, let url = URL(string: uri), seen.insert(uri).inserted else {
                continue
            }
            urls.append(url)
        }
        return urls
    }
}

private extension PlexConnectionSelector.Candidate {
    var tier: Int {
        if isRelay { return 2 }
        if locality == .remote { return 1 }
        if locality == .local || isLocal { return 0 }
        return 1
    }
}
