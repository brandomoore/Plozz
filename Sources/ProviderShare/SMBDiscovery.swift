import Foundation
import CoreModels
import SMBClient
import CoreNetworking

public struct DiscoveredSMBServer: Sendable, Hashable, Identifiable {
    public let name: String
    public let host: String
    public let port: Int?

    public init(name: String, host: String, port: Int?) {
        self.name = name
        self.host = host
        self.port = port
    }

    public var id: String { port.map { "\(host):\($0)" } ?? host }
}

#if canImport(Network)
import Network

public final class SMBServiceDiscovery: @unchecked Sendable {
    public init() {}

    public func discover(timeout: TimeInterval = 6) -> AsyncStream<DiscoveredSMBServer> {
        AsyncStream { continuation in
            guard !OfflineMode.shared.isEnabled else {
                PlozzLog.networking.info("SMB discovery deferred in Offline Mode")
                continuation.finish()
                return
            }
            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(
                for: .bonjourWithTXTRecord(type: "_smb._tcp", domain: nil),
                using: params
            )
            let box = ResolveBox(continuation: continuation)

            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    guard case let .service(name, _, _, _) = result.endpoint else { continue }
                    box.resolve(endpoint: result.endpoint, serviceName: name)
                }
            }
            browser.stateUpdateHandler = { state in
                if case .failed = state {
                    PlozzLog.boot("smb-discovery: browser failed \(state)")
                    box.finish()
                }
            }

            let queue = DispatchQueue(label: "com.plozz.smb.discovery")
            browser.start(queue: queue)
            PlozzLog.boot("smb-discovery: browsing _smb._tcp")

            let timeoutItem = DispatchWorkItem { box.finish() }
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

            continuation.onTermination = { _ in
                timeoutItem.cancel()
                browser.cancel()
                box.cancelAll()
            }
        }
    }

    private final class ResolveBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: AsyncStream<DiscoveredSMBServer>.Continuation?
        private var seenHosts = Set<String>()
        private var inFlight = Set<ObjectIdentifier>()
        private var connections: [ObjectIdentifier: NWConnection] = [:]

        init(continuation: AsyncStream<DiscoveredSMBServer>.Continuation) {
            self.continuation = continuation
        }

        func resolve(endpoint: NWEndpoint, serviceName: String) {
            let connection = NWConnection(to: endpoint, using: .tcp)
            let key = ObjectIdentifier(connection)
            lock.lock()
            guard continuation != nil else { lock.unlock(); return }
            connections[key] = connection
            inFlight.insert(key)
            lock.unlock()

            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let (host, port) = Self.hostPort(from: connection.currentPath?.remoteEndpoint) {
                        self.emit(name: serviceName, host: host, port: port)
                    }
                    self.tearDown(key)
                case .failed, .cancelled:
                    self.tearDown(key)
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "com.plozz.smb.resolve"))
        }

        private func emit(name: String, host: String, port: Int?) {
            lock.lock()
            defer { lock.unlock() }
            guard let continuation else { return }
            let dedupeKey = host.lowercased()
            guard seenHosts.insert(dedupeKey).inserted else { return }
            let cleanName = name.isEmpty ? host : name
            let cleanPort = (port == 445 || port == nil) ? nil : port
            PlozzLog.boot("smb-discovery: found \(cleanName) @ \(host)\(cleanPort.map { ":\($0)" } ?? "")")
            continuation.yield(DiscoveredSMBServer(name: cleanName, host: host, port: cleanPort))
        }

        private func tearDown(_ key: ObjectIdentifier) {
            lock.lock()
            let connection = connections.removeValue(forKey: key)
            inFlight.remove(key)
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
            inFlight.removeAll()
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
public final class SMBServiceDiscovery: @unchecked Sendable {
    public init() {}
    public func discover(timeout: TimeInterval = 6) -> AsyncStream<DiscoveredSMBServer> {
        AsyncStream { $0.finish() }
    }
}
#endif

public enum SMBShareEnumerator {
    public enum ListError: Error, CustomStringConvertible {
        case authenticationRequired
        case credentialsRejected
        case unreachable
        case timedOut
        case failed(String)

        public var description: String {  // l10n:content — CustomStringConvertible for logging only; no call site reads .description (all 3 consumers pattern-match the case and supply their own LocalizedStringResource copy instead — see UnifiedAddShareModel/AddShareViewModel/PlozziOSAddSMBShareView)
            switch self {
            case .authenticationRequired: return "authentication required"
            case .credentialsRejected: return "incorrect username or password"
            case .unreachable: return "couldn't connect to the server"
            case .timedOut: return "timed out"
            case .failed(let m): return m
            }
        }
    }

    private static func isTransportError(_ error: Error) -> Bool {
        if error is ErrorResponse { return false }
        if error is NWError { return true }
        if error is ConnectionError { return true }
        if error is POSIXError { return true }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain || ns.domain == NSURLErrorDomain { return true }
        if ns.domain == (kCFErrorDomainCFNetwork as String) { return true }
        return false
    }

    public static func listShares(
        host: String,
        port: Int?,
        username: String,
        password: String,
        timeout: TimeInterval = 12
    ) async throws -> [String] {
        let client = port.map { SMBClient(host: host, port: $0) } ?? SMBClient(host: host)
        let account = username.isEmpty ? nil : username
        let secret = password.isEmpty ? nil : password
        PlozzLog.boot("share-list: connecting \(host)\(port.map { ":\($0)" } ?? "") user=\(account ?? "<guest>")")

        do {
            return try await withTimeout(timeout) {
                do {
                    try await client.login(username: account ?? "guest", password: secret)
                    PlozzLog.boot("share-list: login ok (\(account ?? "guest"))")
                } catch {
                    PlozzLog.boot("share-list: login as \(account ?? "guest") failed: \(error)")
                    if isTransportError(error) {
                        throw ListError.unreachable
                    }
                    if account == nil {
                        do {
                            try await client.login(username: nil, password: nil)
                            PlozzLog.boot("share-list: anonymous login ok")
                        } catch {
                            PlozzLog.boot("share-list: anonymous login failed: \(error)")
                            if isTransportError(error) {
                                throw ListError.unreachable
                            }
                            throw ListError.authenticationRequired
                        }
                    } else {
                        throw ListError.credentialsRejected
                    }
                }

                // Samba can report a successful guest session for an unknown
                // username. Treat that as rejection unless the user explicitly
                // requested guest or anonymous access.
                if account != nil,
                   account?.lowercased() != "guest",
                   account?.lowercased() != "anonymous",
                   client.session.isGuestSession {
                    PlozzLog.boot("share-list: supplied credentials were mapped to guest — treating as rejected")
                    try? await client.logoff()
                    throw ListError.credentialsRejected
                }

                let shares: [Share]
                do {
                    shares = try await client.listShares()
                } catch {
                    PlozzLog.boot("share-list: enumerate failed: \(error)")
                    try? await client.logoff()
                    if isTransportError(error) {
                        throw ListError.unreachable
                    }
                    if account == nil {
                        throw ListError.authenticationRequired
                    }
                    throw ListError.failed("\(error)")
                }
                try? await client.logoff()
                let names = shares
                    .filter { isBrowsableDiskShare($0) }
                    .map(\.name)
                    .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                PlozzLog.boot("share-list: \(shares.count) raw, \(names.count) browsable: \(names.joined(separator: ", "))")
                return names
            }
        } catch let e as ListError {
            throw e
        } catch is TimeoutError {
            PlozzLog.boot("share-list: timed out")
            throw ListError.timedOut
        } catch {
            PlozzLog.boot("share-list: error \(error)")
            if isTransportError(error) { throw ListError.unreachable }
            throw ListError.failed("\(error)")
        }
    }

    private static func isBrowsableDiskShare(_ share: Share) -> Bool {
        let t = share.type
        if t.contains(.ipc) || t.contains(.special) || t.contains(.temporary)
            || t.contains(.printQueue) || t.contains(.device) {
            return false
        }
        if share.name.hasSuffix("$") { return false }
        return true
    }

    struct TimeoutError: Error {}

    private static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}
