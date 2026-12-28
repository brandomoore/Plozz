#if canImport(Darwin)
import Foundation
import Network
import Synchronization
import CoreModels
import CoreNetworking

/// Stream native replies, local services and verified default-port results
/// under the same deadline. A native reply must not end discovery of siblings.
struct JellyfinCompatibleDiscovery: ServerDiscovering {
    let sources: [any ServerDiscovering]
    let browse: @MainActor @Sendable (TimeInterval) -> AsyncStream<URL>
    let validator: ServerValidator

    static func jellyfin() -> Self {
        Self(
            sources: [UDPServerDiscovery(), standardPorts(for: .jellyfin)],
            browse: { LocalServerBrowser.browse(type: "_jellyfin._tcp.", timeout: $0) },
            validator: ServerValidator(provider: .jellyfin)
        )
    }

    static func standardPorts(
        for provider: ProviderKind,
        interfaces: @escaping @Sendable () -> [LANIPv4Interface] = { LANIPv4Interface.active() },
        http: HTTPClient = LocalHTTPDiscovery.client(requestTimeout: 0.3, resourceTimeout: 0.35)
    ) -> LocalHTTPDiscovery {
        let validator = ServerValidator(provider: provider, http: http)
        // Check both native ports and, for Jellyfin, Remux's Docker and Compose mappings.
        // Group by host so a silent port can't starve another port at the end of the subnet.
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
                // Emit a verified HTTPS route first when the same ID also answers over HTTP.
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
            browse: { LocalServerBrowser.browse(type: "_emby._tcp.", timeout: $0) },
            validator: ServerValidator(provider: .emby)
        )
    }

    func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
        guard timeout.isFinite, timeout > 0, !OfflineMode.shared.isEnabled else {
            return AsyncStream { $0.finish() }
        }
        let duration = min(timeout, 30)
        return AsyncStream { output in
            let seen = Mutex(Set<String>())
            @Sendable func emit(_ server: MediaServer) {
                if !Task.isCancelled, seen.withLock({ $0.insert(ServerIdentity.key(for: server)).inserted }) {
                    output.yield(server)
                }
            }
            let task = Task {
                await withTaskGroup(of: Bool.self) { group in
                    for source in sources {
                        group.addTask {
                            for await server in source.discover(timeout: duration) { emit(server) }
                            return false
                        }
                    }
                    group.addTask {
                        await withTaskGroup(of: Void.self) { probes in
                            var urls = Set<URL>()
                            var pending = 0
                            for await url in await browse(duration) {
                                guard !Task.isCancelled else { break }
                                guard urls.insert(url).inserted else { continue }
                                if pending == 4 { await probes.next() } else { pending += 1 }
                                _ = probes.addTaskUnlessCancelled {
                                    do { emit(try await validator.validateDiscoveredServer(url)) }
                                    catch {
                                        if !Task.isCancelled {
                                            PlozzLog.discovery.debug("Bonjour advertisement did not validate")
                                        }
                                    }
                                }
                            }
                        }
                        return false
                    }
                    group.addTask {
                        try? await Task.sleep(for: .seconds(duration))
                        return true
                    }
                    var completed = 0
                    while let deadline = await group.next() {
                        completed += 1
                        if deadline || completed == sources.count + 1 { break }
                    }
                    group.cancelAll()
                }
                output.finish()
            }
            output.onTermination = { _ in task.cancel() }
        }
    }
}

/// Resolve the SRV record without connecting to an unverified remote target.
/// Foundation delivers these delegates on the run loop where browsing starts.
@MainActor
private final class LocalServerBrowser: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services = Set<NetService>()
    private let output: AsyncStream<URL>.Continuation
    private let timeout: TimeInterval

    private init(_ output: AsyncStream<URL>.Continuation, timeout: TimeInterval) {
        self.output = output
        self.timeout = timeout
    }

    static func browse(type: String, timeout: TimeInterval) -> AsyncStream<URL> {
        let (stream, output) = AsyncStream<URL>.makeStream()
        let scan = LocalServerBrowser(output, timeout: timeout)
        output.onTermination = { _ in Task { @MainActor in scan.stop() } }
        scan.browser.delegate = scan
        scan.browser.searchForServices(ofType: type, inDomain: "local.")
        return stream
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard services.count < 64, services.insert(service).inserted else { return }
        service.delegate = self
        service.resolve(withTimeout: timeout)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName else { return }
        if let url = JellyfinCompatibleDiscovery.endpoint(host: host, port: sender.port, txtRecord: sender.txtRecordData()) {
            output.yield(url)
        }
        sender.stop()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        PlozzLog.discovery.debug("Bonjour browser unavailable")
        output.finish()
    }

    private func stop() {
        browser.delegate = nil
        browser.stop()
        for service in services {
            service.delegate = nil
            service.stop()
        }
        services.removeAll()
    }
}

extension JellyfinCompatibleDiscovery {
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
