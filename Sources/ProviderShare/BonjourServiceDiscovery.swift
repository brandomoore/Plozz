import Foundation
import CoreModels
import CoreNetworking

public struct DiscoveredNetworkService: Sendable, Hashable, Identifiable {
    public let transport: MediaShareTransportKind
    public let name: String
    public let host: String
    public let port: Int?
    public let scheme: String?

    public init(
        transport: MediaShareTransportKind,
        name: String,
        host: String,
        port: Int?,
        scheme: String? = nil
    ) {
        self.transport = transport
        self.name = name
        self.host = host
        self.port = port
        self.scheme = scheme
    }

    public var id: String {
        let portKey = port.map { ":\($0)" } ?? ""
        return "\(transport.rawValue)@\(host.lowercased())\(portKey)#\(scheme ?? "")"
    }
}

public struct BonjourTransportMapping: Sendable {
    private struct Entry: Sendable {
        let transport: MediaShareTransportKind
        let defaultPort: Int?
        let scheme: String?
    }
    private let byServiceType: [String: Entry]

    public init(_ pairs: [(
        serviceType: String,
        transport: MediaShareTransportKind,
        defaultPort: Int?,
        scheme: String?
    )]) {
        var map: [String: Entry] = [:]
        for pair in pairs {
            map[pair.serviceType] = Entry(
                transport: pair.transport,
                defaultPort: pair.defaultPort,
                scheme: pair.scheme
            )
        }
        self.byServiceType = map
    }

    public var serviceTypes: [String] { Array(byServiceType.keys) }
    public func transport(for serviceType: String) -> MediaShareTransportKind? {
        byServiceType[serviceType]?.transport
    }
    public func defaultPort(for transport: MediaShareTransportKind) -> Int? {
        byServiceType.values.first { $0.transport == transport }?.defaultPort
    }
    public func scheme(for serviceType: String) -> String? {
        byServiceType[serviceType]?.scheme
    }
}

#if canImport(Network)
import Network

public final class BonjourServiceDiscovery: @unchecked Sendable {
    private let mapping: BonjourTransportMapping

    public init(mapping: BonjourTransportMapping) {
        self.mapping = mapping
    }

    public func discoverMediaShares(timeout: TimeInterval = 6) -> AsyncStream<DiscoveredNetworkService> {
        AsyncStream { output in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    for stream in [discover(timeout: timeout), WindowsShareDiscovery.discover()] {
                        group.addTask {
                            for await service in stream {
                                guard !Task.isCancelled else { break }
                                output.yield(service)
                            }
                        }
                    }
                }
                output.finish()
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    public func discover(timeout: TimeInterval = 6) -> AsyncStream<DiscoveredNetworkService> {
        AsyncStream { continuation in
            guard !OfflineMode.shared.isEnabled else {
                PlozzLog.networking.info("Share discovery deferred in Offline Mode")
                continuation.finish()
                return
            }
            let box = ResolveBox(continuation: continuation)
            let queue = DispatchQueue(label: "com.plozz.bonjour.discovery")

            let browsers: [NWBrowser] = mapping.serviceTypes.compactMap { serviceType in
                guard let transport = mapping.transport(for: serviceType) else { return nil }
                let params = NWParameters()
                params.includePeerToPeer = true
                let browser = NWBrowser(
                    for: .bonjourWithTXTRecord(type: serviceType, domain: nil),
                    using: params
                )
                browser.browseResultsChangedHandler = { results, _ in
                    for result in results {
                        guard case let .service(name, _, _, _) = result.endpoint else { continue }
                        box.resolve(
                            endpoint: result.endpoint,
                            serviceName: name,
                            transport: transport,
                            defaultPort: self.mapping.defaultPort(for: transport),
                            scheme: self.mapping.scheme(for: serviceType)
                        )
                    }
                }
                browser.stateUpdateHandler = { state in
                    if case .failed = state {
                        PlozzLog.boot("bonjour-discovery: browser failed for \(serviceType): \(state)")
                    }
                }
                browser.start(queue: queue)
                PlozzLog.boot("bonjour-discovery: browsing \(serviceType)")
                return browser
            }

            if browsers.isEmpty { continuation.finish(); return }

            let timeoutItem = DispatchWorkItem { box.finish() }
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            continuation.onTermination = { _ in
                timeoutItem.cancel()
                browsers.forEach { $0.cancel() }
                box.cancelAll()
            }
        }
    }

    private final class ResolveBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: AsyncStream<DiscoveredNetworkService>.Continuation?
        private var seen = Set<String>()
        private var connections: [ObjectIdentifier: NWConnection] = [:]

        init(continuation: AsyncStream<DiscoveredNetworkService>.Continuation) {
            self.continuation = continuation
        }

        func resolve(
            endpoint: NWEndpoint,
            serviceName: String,
            transport: MediaShareTransportKind,
            defaultPort: Int?,
            scheme: String?
        ) {
            let connection = NWConnection(to: endpoint, using: .tcp)
            let key = ObjectIdentifier(connection)
            lock.lock()
            guard continuation != nil else { lock.unlock(); return }
            connections[key] = connection
            lock.unlock()

            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let (host, port) = Self.hostPort(from: connection.currentPath?.remoteEndpoint) {
                        self.emit(
                            transport: transport,
                            name: serviceName,
                            host: host,
                            port: port,
                            defaultPort: defaultPort,
                            scheme: scheme
                        )
                    }
                    self.tearDown(key)
                case .failed, .cancelled:
                    self.tearDown(key)
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "com.plozz.bonjour.resolve"))
        }

        private func emit(
            transport: MediaShareTransportKind,
            name: String,
            host: String,
            port: Int?,
            defaultPort: Int?,
            scheme: String?
        ) {
            lock.lock()
            defer { lock.unlock() }
            guard let continuation else { return }
            let dedupeKey =
                "\(transport.rawValue)@\(host.lowercased()):\(port ?? 0)#\(scheme ?? "")"
            guard seen.insert(dedupeKey).inserted else { return }
            let cleanName = name.isEmpty ? host : name
            let cleanPort = (port == defaultPort || port == nil) ? nil : port
            PlozzLog.boot("bonjour-discovery: \(transport.rawValue) \(cleanName) @ \(host)\(cleanPort.map { ":\($0)" } ?? "")")
            continuation.yield(
                DiscoveredNetworkService(
                    transport: transport,
                    name: cleanName,
                    host: host,
                    port: cleanPort,
                    scheme: scheme
                )
            )
        }

        private func tearDown(_ key: ObjectIdentifier) {
            lock.lock()
            let connection = connections.removeValue(forKey: key)
            lock.unlock()
            connection?.cancel()
        }

        func finish() {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.finish()
        }

        func cancelAll() {
            lock.lock()
            let all = Array(connections.values)
            connections.removeAll()
            continuation = nil
            lock.unlock()
            all.forEach { $0.cancel() }
        }

        private static func hostPort(from endpoint: NWEndpoint?) -> (String, Int?)? {
            guard let endpoint else { return nil }
            switch endpoint {
            case let .hostPort(host, port):
                let portValue = Int(port.rawValue)
                switch host {
                case let .name(name, _):
                    return (name, portValue)
                case let .ipv4(addr):
                    return ("\(addr)".components(separatedBy: "%").first ?? "\(addr)", portValue)
                case let .ipv6(addr):
                    return ("\(addr)".components(separatedBy: "%").first ?? "\(addr)", portValue)
                @unknown default:
                    return nil
                }
            default:
                return nil
            }
        }
    }
}
#else
public final class BonjourServiceDiscovery: @unchecked Sendable {
    public init(mapping: BonjourTransportMapping) {}
    public func discoverMediaShares(timeout: TimeInterval = 6) -> AsyncStream<DiscoveredNetworkService> {
        discover(timeout: timeout)
    }
    public func discover(timeout: TimeInterval = 6) -> AsyncStream<DiscoveredNetworkService> {
        AsyncStream { $0.finish() }
    }
}
#endif
