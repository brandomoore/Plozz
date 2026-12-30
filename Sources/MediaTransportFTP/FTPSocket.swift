import Foundation
import MediaTransportCore
import Network

/// when driven from a serial queue, so this is `@unchecked Sendable` around an
/// A silent peer can leave NWConnection callbacks pending indefinitely, so a timeout must tear down
/// the connection rather than just throw.
final class FTPSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue

    init(host: String, port: Int, parameters: NWParameters) {
        let endpointHost = NWEndpoint.Host(host)
        let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) ?? NWEndpoint.Port(integerLiteral: 21)
        self.connection = NWConnection(host: endpointHost, port: endpointPort, using: parameters)
        self.queue = DispatchQueue(label: "com.plozz.ftp.socket")
    }

    func start(timeout: TimeInterval = 20) async throws {
        let _: Void = try await withDeadline(timeout: timeout) { (done: @escaping @Sendable (Result<Void, Error>) -> Void) in
            self.connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    done(.success(()))
                case .failed(let error):
                    done(.failure(error))
                case .waiting(let error):
                    switch error {
                    case .tls, .posix(.ECONNREFUSED):
                        done(.failure(error))
                    default:
                        break
                    }
                case .cancelled:
                    done(.failure(MediaTransportError.cancelled))
                default:
                    break
                }
            }
            self.connection.start(queue: self.queue)
        }
    }

    func send(_ data: Data, timeout: TimeInterval = 30) async throws {
        let _: Void = try await withDeadline(timeout: timeout) { (done: @escaping @Sendable (Result<Void, Error>) -> Void) in
            self.connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    done(.failure(error))
                } else {
                    done(.success(()))
                }
            })
        }
    }

    func receive(maximumLength: Int, timeout: TimeInterval = 30) async throws -> (data: Data, isComplete: Bool) {
        try await withDeadline(timeout: timeout) { done in
            self.connection.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, isComplete, error in
                if let error {
                    done(.failure(error))
                } else {
                    done(.success((data ?? Data(), isComplete)))
                }
            }
        }
    }

    func cancel() {
        connection.cancel()
    }

    var usesIPv4: Bool {
        guard case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint,
              case .ipv4 = host else { return false }
        return true
    }

    private func withDeadline<T: Sendable>(
        timeout: TimeInterval,
        _ body: @escaping @Sendable (@escaping @Sendable (Result<T, Error>) -> Void) -> Void
    ) async throws -> T {
        let box = ResumeBox<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                box.install(continuation)
                let deadline = DispatchWorkItem { [weak self] in
                    if box.resume(.failure(MediaTransportError.timeout)) {
                        self?.cancel()
                    }
                }
                queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
                let deadlineBox = UncheckedSendableBox(deadline)
                body { result in
                    if box.resume(result) {
                        deadlineBox.value.cancel()
                    }
                }
            }
        } onCancel: {
            if box.resume(.failure(MediaTransportError.cancelled)) {
                cancel()
            }
        }
    }
}

private final class ResumeBox<T>: @unchecked Sendable {
    private enum State {
        case waiting
        case installed(CheckedContinuation<T, Error>)
        case buffered(Result<T, Error>)
        case done
    }

    private let lock = NSLock()
    private var state: State = .waiting

    func install(_ continuation: CheckedContinuation<T, Error>) {
        let buffered: Result<T, Error>? = lock.withLock {
            switch state {
            case .waiting:
                state = .installed(continuation)
                return nil
            case .buffered(let result):
                state = .done
                return result
            case .installed, .done:
                return nil
            }
        }
        if let buffered { continuation.resume(with: buffered) }
    }

    func resume(_ result: Result<T, Error>) -> Bool {
        let outcome: ResumeOutcome<T> = lock.withLock {
            switch state {
            case .installed(let continuation):
                state = .done
                return .resume(continuation)
            case .waiting:
                state = .buffered(result)
                return .buffered
            case .buffered, .done:
                return .lost
            }
        }
        switch outcome {
        case .resume(let continuation):
            continuation.resume(with: result)
            return true
        case .buffered:
            return true
        case .lost:
            return false
        }
    }
}

private enum ResumeOutcome<T> {
    case resume(CheckedContinuation<T, Error>)
    case buffered
    case lost
}

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
