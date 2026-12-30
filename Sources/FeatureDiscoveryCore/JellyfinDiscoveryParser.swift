import Foundation
import CoreModels
import CoreNetworking

struct JellyfinDiscoveryResponse: Decodable {
    let Address: String?
    let Id: String?
    let Name: String?
    let EndpointAddress: String?
}

/// A multi-interface Jellyfin server can advertise an address on another subnet, so prefer the
/// datagram's source IP.
public struct JellyfinAnnouncement: Equatable, Sendable {
    public let id: String
    public let name: String
    public let provider: ProviderKind
    public let candidateURLs: [URL]

    public init(
        id: String,
        name: String,
        provider: ProviderKind = .jellyfin,
        candidateURLs: [URL]
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.candidateURLs = candidateURLs
    }

    public var primaryServer: MediaServer? {
        guard let baseURL = candidateURLs.first else { return nil }
        return MediaServer(id: id, name: name, baseURL: baseURL, provider: provider)
    }
}

public enum JellyfinDiscoveryParser {
    public static let probeMessage = "Who is JellyfinServer?"
    public static let embyProbeMessage = "Who is EmbyServer?"
    public static let discoveryPort: UInt16 = 7359

    public static func probeMessage(for provider: ProviderKind) -> String {
        provider == .emby ? embyProbeMessage : probeMessage
    }

    public static func parse(
        _ data: Data,
        sourceIP: String? = nil,
        provider: ProviderKind = .jellyfin
    ) -> JellyfinAnnouncement? {
        guard let response = try? JSONDecoder().decode(JellyfinDiscoveryResponse.self, from: data),
              response.Id != nil || response.Name != nil || response.Address != nil else {
            return nil
        }

        var candidates: [URL] = []
        func add(_ url: URL?) {
            guard let url, !candidates.contains(url) else { return }
            candidates.append(url)
        }
        func add(_ raw: String?) {
            guard let raw, !raw.isEmpty else { return }
            add(ServerURLNormalizer.normalize(raw))
        }

        let advertised = ServerURLNormalizer.normalize(response.EndpointAddress ?? "")
            ?? ServerURLNormalizer.normalize(response.Address ?? "")

        if let sourceIP, !sourceIP.isEmpty {
            if let advertised { add(hostSwapped(advertised, host: sourceIP)) }
            add(sourceIP)
        }
        add(response.EndpointAddress)
        add(response.Address)

        guard let primary = candidates.first else { return nil }

        let id = response.Id ?? primary.absoluteString
        let name = response.Name ?? sourceIP ?? primary.host ?? "\(provider.displayName) Server"
        return JellyfinAnnouncement(
            id: id,
            name: name,
            provider: provider,
            candidateURLs: candidates
        )
    }

    private static func hostSwapped(_ template: URL, host: String) -> URL? {
        guard var components = URLComponents(url: template, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.host = host
        return components.url
    }
}
