#if canImport(Darwin)
import Foundation
import Network
import Synchronization
import CoreModels
import CoreNetworking

struct JellyfinCompatibleDiscovery: ServerDiscovering {
    let sources: [any ServerDiscovering]
    let browse: @MainActor @Sendable (TimeInterval) -> AsyncStream<URL>
    let validator: ServerValidator

    static func jellyfin() -> Self {
        Self(
            sources: [UDPServerDiscovery(), standardPorts(for: .jellyfin)],
            browse: { browse(type: "_jellyfin._tcp.", timeout: $0) },
            validator: ServerValidator(provider: .jellyfin)
        )
    }

    static func standardPorts(
        for provider: ProviderKind,
        interfaces: @escaping @Sendable () -> [LANIPv4Interface] = { LANIPv4Interface.active() },
        http: HTTPClient = LocalHTTPDiscovery.client(requestTimeout: 0.3, resourceTimeout: 0.35)
    ) -> LocalHTTPDiscovery {
        let validator = ServerValidator(provider: provider, http: http)
        let ports: [UInt16] = provider == .jellyfin ? [8920, 8096, 3000, 3001] : [8920, 8096]
        return LocalHTTPDiscovery(candidates: {
            interfaces().flatMap { $0.httpCandidates(port: 8096) }
        }, concurrentHosts: 64 / ports.count) { baseURL in
            await withTaskGroup(of: MediaServer?.self) { group in
                for port in ports {
                    _ = group.addTaskUnlessCancelled {
                        guard var address = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
                        address.scheme = port == 8920 ? "https" : "http"
                        address.port = Int(port)
                        guard let url = address.url else { return nil }
                        return try? await validator.validateDiscoveredServer(url)
                    }
                }
                var servers: [MediaServer] = []
                for await server in group {
                    guard let server else { continue }
                    if server.baseURL.scheme == "https" { servers.insert(server, at: 0) }
                    else { servers.append(server) }
                }
                return servers
            }
        }
    }

    static func emby() -> Self {
        Self(
            sources: [UDPServerDiscovery(provider: .emby), standardPorts(for: .emby)],
            browse: { browse(type: "_emby._tcp.", timeout: $0) },
            validator: ServerValidator(provider: .emby)
        )
    }

    func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
        guard timeout.isFinite, timeout > 0, !OfflineMode.shared.isEnabled else {
            return AsyncStream { $0.finish() }
        }
        let duration = min(timeout, 30)
        return localDiscoveryStream(timeout: duration) { output in
            let seen = Mutex(Set<String>())
            @Sendable func emit(_ server: MediaServer) {
                if !Task.isCancelled, seen.withLock({ $0.insert(ServerIdentity.key(for: server)).inserted }) {
                    output.yield(server)
                }
            }
            await withTaskGroup(of: Void.self) { group in
                for source in sources {
                    group.addTask {
                        for await server in source.discover(timeout: duration) { emit(server) }
                    }
                }
                await probeBonjourCandidates(await browse(duration), limit: 64) { url in
                    emit(try await validator.validateDiscoveredServer(url))
                }
            }
        }
    }
}

extension JellyfinCompatibleDiscovery {
    @MainActor
    private static func browse(type: String, timeout: TimeInterval) -> AsyncStream<URL> {
        LocalServiceBrowser.browse(type: type, timeout: timeout) { service in
            guard let host = service.hostName else { return nil }
            return endpoint(host: host, port: service.port, txtRecord: service.txtRecordData())
        }
    }

    static func endpoint(host: String, port: Int, txtRecord: Data? = nil) -> URL? {
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.last?.lowercased() == "local", name.utf8.count <= 253,
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                      && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }), (1...65535).contains(port) else { return nil }
        let scheme = txtRecord.flatMap { NWTXTRecord($0).getEntry(for: "scheme") }
        let proto = scheme.map { String(decoding: $0.data ?? Data(), as: UTF8.self).lowercased() } ?? "http"
        guard proto == "http" || proto == "https" else { return nil }
        var address = URLComponents()
        address.scheme = proto
        address.host = name
        address.port = port
        return address.url
    }
}
#endif
