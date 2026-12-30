import Foundation
import Network

protocol RPCConnectionFactory: Sendable {
    func connect(host: String, port: UInt16, timeout: Duration) async throws -> any RPCConnection
}

struct NWRPCConnectionFactory: RPCConnectionFactory {
    func connect(host: String, port: UInt16, timeout: Duration) async throws -> any RPCConnection {
        let connection = NWRPCConnection(host: host, port: port, timeout: timeout)
        try await connection.start()
        return connection
    }
}

final class NWRPCConnection: RPCConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.plozz.nfs.rpc")
    private let timeout: Duration
    private let host: String
    private let port: UInt16

    private let lock = NSLock()
    private var isClosed = false
    private var exchangeBusy = false
    private var exchangeWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastWaitingReason: String?

    init(host: String, port: UInt16, timeout: Duration) {
        let endpointHost = NWEndpoint.Host(host)
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .any
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        self.connection = NWConnection(host: endpointHost, port: endpointPort, using: parameters)
        self.timeout = timeout
        self.host = host
        self.port = port
    }

    func start() async throws {
        try await withDeadline(timeout) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let box = ContinuationBox(continuation)
                self.connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        box.resume(returning: ())
                    case .failed(let error):
                        box.resume(throwing: NFSError.connectionFailed(
                            detail: "start.failed \(self.host):\(self.port) \(error)"
                        ))
                    case .cancelled:
                        box.resume(throwing: NFSError.connectionFailed(
                            detail: "start.cancelled \(self.host):\(self.port)"
                                + (self.lastWaitingReason.map { " lastWaiting=\($0)" } ?? "")
                        ))
                    case .waiting(let error):
                        self.lastWaitingReason = "\(error)"
                    default:
                        break
                    }
                }
                self.connection.start(queue: self.queue)
            }
        } onTimeout: {
            self.forceClose()
        }
    }

    func exchange(_ message: Data) async throws -> Data {
        await acquireExchange()
        defer { releaseExchange() }
        return try await withDeadline(timeout) {
            try await self.send(RPCRecordMarking.frame(message))
            return try await self.receiveRecord()
        } onTimeout: {
            self.forceClose()
        }
    }

    func close() async {
        forceClose()
    }

    // MARK: - Exchange serialization

    private func acquireExchange() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if exchangeBusy {
                exchangeWaiters.append(continuation)
                lock.unlock()
            } else {
                exchangeBusy = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    private func releaseExchange() {
        lock.lock()
        if exchangeWaiters.isEmpty {
            exchangeBusy = false
            lock.unlock()
        } else {
            let next = exchangeWaiters.removeFirst()
            lock.unlock()
            next.resume()
        }
    }

    // MARK: - Send / receive primitives

    private func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = ContinuationBox(continuation)
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    box.resume(throwing: NFSError.connectionFailed(
                        detail: "send \(self.host):\(self.port) \(error)"
                    ))
                } else {
                    box.resume(returning: ())
                }
            })
        }
    }

    private func receiveRecord() async throws -> Data {
        var message = Data()
        while true {
            let header = try await receiveExactly(4)
            let headerValue = (UInt32(header[header.startIndex]) << 24)
                | (UInt32(header[header.startIndex + 1]) << 16)
                | (UInt32(header[header.startIndex + 2]) << 8)
                | UInt32(header[header.startIndex + 3])
            let (isLast, length) = RPCRecordMarking.parseHeader(headerValue)
            guard length >= 0, length <= 64 * 1024 * 1024 else {
                throw NFSError.malformedResponse
            }
            guard message.count + length <= 128 * 1024 * 1024 else {
                throw NFSError.malformedResponse
            }
            if length > 0 {
                message.append(try await receiveExactly(length))
            }
            if isLast { break }
        }
        return message
    }

    private func receiveExactly(_ count: Int) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let remaining = count - buffer.count
            let chunk = try await receiveChunk(maximum: remaining)
            buffer.append(chunk)
        }
        return buffer
    }

    private func receiveChunk(maximum: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let box = ContinuationBox(continuation)
            connection.receive(minimumIncompleteLength: 1, maximumLength: maximum) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    box.resume(returning: data)
                    return
                }
                if let error {
                    box.resume(throwing: NFSError.connectionFailed(
                        detail: "receive \(self.host):\(self.port) \(error)"
                    ))
                    return
                }
                if isComplete {
                    box.resume(throwing: NFSError.connectionFailed(
                        detail: "receive \(self.host):\(self.port) peer closed"
                    ))
                    return
                }
                box.resume(throwing: NFSError.connectionFailed(
                    detail: "receive \(self.host):\(self.port) empty delivery"
                ))
            }
        }
    }

    private func forceClose() {
        lock.lock()
        let alreadyClosed = isClosed
        isClosed = true
        lock.unlock()
        guard !alreadyClosed else { return }
        connection.forceCancel()
    }
}

private final class ContinuationBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        take()?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let continuation = self.continuation
        self.continuation = nil
        return continuation
    }
}

private final class DeadlineFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resolved { return false }
        resolved = true
        return true
    }
}

func withDeadline<T: Sendable>(
    _ timeout: Duration,
    operation: @escaping @Sendable () async throws -> T,
    onTimeout: @escaping @Sendable () -> Void
) async throws -> T {
    let flag = DeadlineFlag()
    return try await withTaskCancellationHandler {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                let result = try await operation()
                _ = flag.claim()
                return result
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                if flag.claim() { onTimeout() }
                throw NFSError.timeout
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw NFSError.cancelled
            }
            return result
        }
    } onCancel: {
        // Cancelling a task does not resume an NWConnection continuation. Close the socket
        // to trigger its callback or the task group can hang.
        if flag.claim() { onTimeout() }
    }
}
