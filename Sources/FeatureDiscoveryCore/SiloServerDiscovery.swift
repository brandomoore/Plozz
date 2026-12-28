import Foundation
import CoreModels
import CoreNetworking
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Silo has no native server broadcast protocol. Probe only its public v2
/// identity on the standard port, never credentials or a compatibility API.
public struct SiloServerDiscovery: ServerDiscovering {
    private let discovery: LocalHTTPDiscovery

    public init() {
        self.init(candidates: {
            #if canImport(Darwin)
            return LANIPv4Interface.active().flatMap { $0.httpCandidates(port: 8090) }
            #else
            return []
            #endif
        }, validator: ServerValidator(provider: .silo, http: LocalHTTPDiscovery.client()))
    }

    init(candidates: @escaping @Sendable () -> [URL], validator: ServerValidator) {
        discovery = LocalHTTPDiscovery(candidates: candidates) { [try await validator.validate(rawURL: $0.absoluteString)] }
    }

    public func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
        discovery.discover(timeout: timeout)
    }
}

/// Credential-free public identity checks on a service's documented ports.
struct LocalHTTPDiscovery: ServerDiscovering {
    static let maximumConcurrentProbes = 32
    static let maximumCandidates = 512
    private let candidates: @Sendable () -> [URL]
    private let concurrentHosts: Int
    private let validate: @Sendable (URL) async throws -> [MediaServer]

    init(
        candidates: @escaping @Sendable () -> [URL],
        concurrentHosts: Int = maximumConcurrentProbes,
        validate: @escaping @Sendable (URL) async throws -> [MediaServer]
    ) {
        self.candidates = candidates
        self.concurrentHosts = concurrentHosts
        self.validate = validate
    }

    static func client(requestTimeout: TimeInterval = 1, resourceTimeout: TimeInterval = 1.5) -> URLSessionHTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        #if !os(Linux)
        configuration.waitsForConnectivity = false
        #endif
        return URLSessionHTTPClient(session: OfflineNetworkSession.make(configuration: configuration))
    }

    func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
        guard timeout.isFinite, timeout > 0 else {
            PlozzLog.discovery.error("Invalid local HTTP discovery timeout")
            return AsyncStream { $0.finish() }
        }
        return AsyncStream { continuation in
            let task = Task.detached(priority: .utility) {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        var seen = Set<URL>()
                        let urls = candidates().filter { seen.insert($0).inserted }.prefix(Self.maximumCandidates)
                        await probe(Array(urls), continuation: continuation)
                    }
                    group.addTask {
                        do { try await Task.sleep(for: .seconds(min(timeout, 30))) }
                        catch { return }
                    }
                    await group.next()
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func probe(_ urls: [URL], continuation: AsyncStream<MediaServer>.Continuation) async {
        await withTaskGroup(of: [MediaServer].self) { group in
            var next = 0
            func enqueue(_ url: URL) {
                group.addTask {
                    guard !Task.isCancelled else { return [] }
                    do {
                        return try await validate(url)
                    } catch {
                        // Most LAN hosts do not run this service.
                        return []
                    }
                }
            }
            while next < min(urls.count, concurrentHosts), !Task.isCancelled {
                enqueue(urls[next])
                next += 1
            }
            while let servers = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); break }
                for server in servers { continuation.yield(server) }
                if next < urls.count {
                    enqueue(urls[next])
                    next += 1
                }
            }
        }
    }
}
