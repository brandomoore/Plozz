import Foundation

/// NFSv3 handles survive TCP disconnects, and the read-only procedures here are idempotent, so a
/// fresh connection can replay the call.
actor ReconnectingRPCConnection: RPCConnection {
    private let factory: any RPCConnectionFactory
    private let host: String
    private let port: UInt16
    private let timeout: Duration

    private var current: (any RPCConnection)?
    private var generation: UInt64 = 0
    private var isClosed = false

    init(
        factory: any RPCConnectionFactory,
        host: String,
        port: UInt16,
        timeout: Duration,
        initial: (any RPCConnection)? = nil
    ) {
        self.factory = factory
        self.host = host
        self.port = port
        self.timeout = timeout
        self.current = initial
    }

    func exchange(_ message: Data) async throws -> Data {
        var lastError: Error?
        for _ in 0..<2 {
            guard !isClosed else { throw NFSError.cancelled }
            let (connection, usedGeneration) = try await activeConnection()
            do {
                return try await connection.exchange(message)
            } catch let error as NFSError {
                switch error {
                case .connectionFailed:
                    lastError = error
                    await discard(generation: usedGeneration)
                case .timeout:
                    await discard(generation: usedGeneration)
                    throw error
                default:
                    throw error
                }
            }
        }
        throw lastError ?? NFSError.connectionFailed(detail: "reconnect exhausted \(host):\(port)")
    }

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        let connection = current
        current = nil
        await connection?.close()
    }

    private func activeConnection() async throws -> (any RPCConnection, UInt64) {
        if let current {
            return (current, generation)
        }
        let dialed = try await factory.connect(host: host, port: port, timeout: timeout)
        if let current {
            await dialed.close()
            return (current, generation)
        }
        guard !isClosed else {
            await dialed.close()
            throw NFSError.cancelled
        }
        generation &+= 1
        current = dialed
        return (dialed, generation)
    }

    private func discard(generation staleGeneration: UInt64) async {
        guard generation == staleGeneration, let connection = current else { return }
        current = nil
        await connection.close()
    }
}
