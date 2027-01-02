import CoreModels
import Foundation

package func localDiscoveryStream<Value: Sendable>(
    timeout: TimeInterval,
    discover: @escaping @Sendable (AsyncStream<Value>.Continuation) async -> Void
) -> AsyncStream<Value> {
    AsyncStream { output in
        let task = Task(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await discover(output) }
                group.addTask { try? await Task.sleep(for: .seconds(timeout)) }
                await group.next()
                group.cancelAll()
            }
            output.finish()
        }
        output.onTermination = { _ in task.cancel() }
    }
}

#if canImport(Darwin)
package func probeBonjourCandidates<Candidate: Hashable & Sendable>(
    _ candidates: AsyncStream<Candidate>, limit: Int,
    verify: @escaping @Sendable (Candidate) async throws -> Void
) async {
    await withTaskGroup(of: Void.self) { group in
        var visited = Set<Candidate>()
        for await candidate in candidates {
            guard !Task.isCancelled else { break }
            guard visited.count < limit, visited.insert(candidate).inserted else { continue }
            if visited.count > 4 { await group.next() }
            _ = group.addTaskUnlessCancelled {
                do { try await verify(candidate) }
                catch {
                    if !Task.isCancelled { PlozzLog.discovery.debug("Bonjour advertisement did not validate") }
                }
            }
        }
    }
}

/// Foundation delivers NetService delegates on the run loop that starts browsing.
@MainActor
package final class LocalServiceBrowser<Value: Sendable>: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services = Set<NetService>()
    private let output: AsyncStream<Value>.Continuation
    private let timeout: TimeInterval
    private let resolve: (NetService) -> Value?

    private init(_ output: AsyncStream<Value>.Continuation, timeout: TimeInterval, resolve: @escaping (NetService) -> Value?) {
        self.output = output
        self.timeout = timeout
        self.resolve = resolve
    }

    package static func browse(
        type: String, timeout: TimeInterval, resolve: @escaping (NetService) -> Value?
    ) -> AsyncStream<Value> {
        let (stream, output) = AsyncStream<Value>.makeStream()
        guard !OfflineMode.shared.isEnabled, !Task.isCancelled else {
            output.finish()
            return stream
        }
        let scan = LocalServiceBrowser(output, timeout: timeout, resolve: resolve)
        output.onTermination = { _ in Task { @MainActor in scan.stop() } }
        scan.browser.delegate = scan
        scan.browser.searchForServices(ofType: type, inDomain: "local.")
        return stream
    }

    package func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard services.count < 64, services.insert(service).inserted else { return }
        service.delegate = self
        service.resolve(withTimeout: timeout)
    }

    package func netServiceDidResolveAddress(_ sender: NetService) {
        if let result = resolve(sender) { output.yield(result) }
        sender.stop()
    }

    package func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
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
#endif
