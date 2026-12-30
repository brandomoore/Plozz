import Foundation
import Network
import CoreModels
import dnssd

// MARK: - Bonjour pairing transport (Network.framework, bidirectional)

public let kPlozzPairingServiceType = AppInstallation.current.pairingServiceType

public enum BonjourPairingError: Error, Equatable {
    case listenerFailed
    case connectionFailed
    case localNetworkDenied
    case framing
    case timedOut

    static func isLocalNetworkDenial(_ error: NWError, path: NWPath? = nil) -> Bool {
        #if os(iOS)
        guard !ProcessInfo.processInfo.isiOSAppOnMac else { return false }
        if case .dns(let code) = error, Int(code) == kDNSServiceErr_PolicyDenied { return true }
        return path?.unsatisfiedReason == .localNetworkDenied
        #else
        return false
        #endif
    }
}

public final class NWConnectionPairingLink: PairingLink, @unchecked Sendable {
    private let connection: NWConnection

    init(connection: NWConnection) {
        self.connection = connection
    }

    public func send(_ data: Data) async throws {
        var len = UInt32(data.count).bigEndian
        var frame = Data(bytes: &len, count: 4)
        frame.append(data)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { err in
                if err != nil { cont.resume(throwing: BonjourPairingError.connectionFailed) }
                else { cont.resume(returning: ()) }
            })
        }
    }

    public func receive() async throws -> Data {
        let header = try await receiveExactly(4)
        let len = header.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
        guard len > 0, len < 5_000_000 else { throw BonjourPairingError.framing }
        return try await receiveExactly(len)
    }

    private func receiveExactly(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, err in
                if err != nil { cont.resume(throwing: BonjourPairingError.connectionFailed); return }
                guard let data, data.count == count else { cont.resume(throwing: BonjourPairingError.framing); return }
                cont.resume(returning: data)
            }
        }
    }

    public func close() { connection.cancel() }
}

public final class BonjourPairingHost: @unchecked Sendable {
    public let serviceName: String
    public let displayName: String
    public let sourceRequestID: UUID?
    private let queue = DispatchQueue(label: "plozz.pair.host")
    private let lock = NSLock()
    private var stopped = false
    private var listener: NWListener?

    public init(serviceName: String, displayName: String = "", sourceRequestID: UUID? = nil) {
        self.serviceName = serviceName
        self.displayName = displayName
        self.sourceRequestID = sourceRequestID
    }

    public func awaitConnection() async throws -> PairingLink {
        #if os(iOS)
        // A ready TCP listener does not prove Bonjour discovery is allowed for the pairing
        // service.
        let discovery = BonjourPairingBrowser()
        defer { discovery.stop() }
        #endif
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<PairingLink, Error>) in
            let once = Once()
            do {
                let params = NWParameters.tcp
                params.includePeerToPeer = true
                let l = try NWListener(using: params)
                var values = ["name": displayName]
                if let sourceRequestID { values["sourceRequest"] = sourceRequestID.uuidString }
                let txt = NWTXTRecord(values)
                l.service = NWListener.Service(name: serviceName, type: kPlozzPairingServiceType, txtRecord: txt)
                l.stateUpdateHandler = { st in
                    switch st {
                    case .waiting(let error) where BonjourPairingError.isLocalNetworkDenial(error),
                         .failed(let error) where BonjourPairingError.isLocalNetworkDenial(error):
                        once.run { cont.resume(throwing: BonjourPairingError.localNetworkDenied) }
                    case .failed, .cancelled:
                        once.run { cont.resume(throwing: BonjourPairingError.listenerFailed) }
                    default: break
                    }
                }
                l.newConnectionHandler = { [queue] conn in
                    conn.stateUpdateHandler = { st in
                        if case .ready = st {
                            once.run { cont.resume(returning: NWConnectionPairingLink(connection: conn)) }
                        }
                        if case .failed = st {
                            once.run { cont.resume(throwing: BonjourPairingError.connectionFailed) }
                        }
                    }
                    conn.start(queue: queue)
                }
                let started = lock.withLock {
                    guard !stopped else { return false }
                    listener = l
                    l.start(queue: queue)
                    return true
                }
                guard started else {
                    once.run { cont.resume(throwing: CancellationError()) }
                    return
                }
                #if os(iOS)
                discovery.start(onPolicyChange: { denied in
                    if denied { once.run { cont.resume(throwing: BonjourPairingError.localNetworkDenied) } }
                }, onChange: { _ in })
                #endif
            } catch {
                once.run { cont.resume(throwing: BonjourPairingError.listenerFailed) }
            }
        }
    }

    public func stop() {
        let current = lock.withLock {
            stopped = true
            defer { listener = nil }
            return listener
        }
        current?.cancel()
    }
}

public struct DiscoveredPairingDevice: Identifiable, Hashable, Sendable {
    public var id: String { serviceName }
    public let serviceName: String   // == the short code
    public let displayName: String   // friendly name from the TXT record
    public let sourceRequestID: UUID?

    public init(serviceName: String, displayName: String, sourceRequestID: UUID? = nil) {
        self.serviceName = serviceName
        self.displayName = displayName
        self.sourceRequestID = sourceRequestID
    }
}

public final class BonjourPairingBrowser: @unchecked Sendable {
    private let queue = DispatchQueue(label: "plozz.pair.browser")
    private var browser: NWBrowser?

    public init() {}

    public func start(onPolicyChange: @escaping @Sendable (Bool) -> Void,
                      onChange: @escaping @Sendable ([DiscoveredPairingDevice]) -> Void) {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: kPlozzPairingServiceType, domain: nil), using: params)
        browser.stateUpdateHandler = { state in
            switch state {
            case .ready: onPolicyChange(false)
            case .waiting(let error), .failed(let error):
                if BonjourPairingError.isLocalNetworkDenial(error) { onPolicyChange(true) }
            default: break
            }
        }
        browser.browseResultsChangedHandler = { results, _ in
            let devices: [DiscoveredPairingDevice] = results.compactMap { result in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                var display = name
                var sourceRequestID: UUID?
                if case let .bonjour(txt) = result.metadata {
                    if let n = txt["name"], !n.isEmpty { display = n }
                    sourceRequestID = txt["sourceRequest"].flatMap(UUID.init(uuidString:))
                }
                return DiscoveredPairingDevice(
                    serviceName: name, displayName: display, sourceRequestID: sourceRequestID
                )
            }
            onChange(devices)
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    public func stop() { browser?.cancel(); browser = nil }
}

public final class BonjourPairingGuest: @unchecked Sendable {
    public let serviceName: String
    private let queue = DispatchQueue(label: "plozz.pair.guest")

    public init(serviceName: String) { self.serviceName = serviceName }

    public func connect() async throws -> PairingLink {
        let endpoint = NWEndpoint.service(name: serviceName, type: kPlozzPairingServiceType, domain: "local.", interface: nil)
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let conn = NWConnection(to: endpoint, using: params)
        return try await withTaskCancellationHandler {
            try await withPairingTimeout(seconds: SyncPairingSession.phaseTimeout, onTimeout: { conn.cancel() }) {
                try Task.checkCancellation()
                return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<PairingLink, Error>) in
                    let once = Once()
                    conn.stateUpdateHandler = { st in
                        switch st {
                        case .ready:
                            once.run { cont.resume(returning: NWConnectionPairingLink(connection: conn)) }
                        case .waiting(let error) where BonjourPairingError.isLocalNetworkDenial(error, path: conn.currentPath),
                             .failed(let error) where BonjourPairingError.isLocalNetworkDenial(error, path: conn.currentPath):
                            once.run {
                                conn.cancel()
                                cont.resume(throwing: BonjourPairingError.localNetworkDenied)
                            }
                        case .failed, .cancelled:
                            once.run { cont.resume(throwing: BonjourPairingError.connectionFailed) }
                        default: break
                        }
                    }
                    conn.start(queue: self.queue)
                }
            }
        } onCancel: {
            conn.cancel()
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ block: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }; done = true; block()
    }
}
