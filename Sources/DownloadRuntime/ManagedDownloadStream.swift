#if os(iOS) || os(macOS)
import Foundation
import CoreModels
import Synchronization

/// One ordered response per foreground transfer. The URLSession delegate queue is serial.
final class ManagedDownloadStream: NSObject, URLSessionDataDelegate, Sendable {
    let origin: URL
    init(origin: URL) { self.origin = origin }

    enum Event: Sendable {
        case response(URLResponse)
        case body(Data)
    }

    private let events = AsyncThrowingStream<Event, Error>.makeStream()
    var stream: AsyncThrowingStream<Event, Error> { events.stream }
    private let backlog = Mutex((bytes: 0, suspended: false, stopped: false))

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        events.continuation.yield(.response(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Pause delivery as well as the socket: URLSession may already have queued
        // callbacks when the consumer falls behind. Never reject a valid large block.
        backlog.withLock { state in
            guard !state.stopped else { return }
            state.bytes += data.count
            if !state.suspended, state.bytes >= 1_024 * 1_024 {
                session.delegateQueue.isSuspended = true
                dataTask.suspend()
                state.suspended = true
            }
        }
        events.continuation.yield(.body(data))
    }

    func consumed(_ count: Int, task: URLSessionDataTask, session: URLSession) {
        let resume = backlog.withLock { state in
            state.bytes -= count
            guard state.suspended, state.bytes <= 256 * 1_024 else { return false }
            state.suspended = false
            return true
        }
        if resume {
            task.resume()
            session.delegateQueue.isSuspended = false
        }
    }

    func stop(_ session: URLSession) {
        backlog.withLock { $0.stopped = true }
        session.invalidateAndCancel()
        session.delegateQueue.isSuspended = false
        events.continuation.finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        events.continuation.finish(throwing: error)
    }

    static func sameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs, lhs.user == nil, lhs.password == nil,
              rhs.user == nil, rhs.password == nil,
              let leftScheme = lhs.scheme, let leftHost = lhs.host,
              let rightScheme = rhs.scheme, let rightHost = rhs.host,
              let left = try? NetworkOrigin(scheme: leftScheme, host: leftHost, port: lhs.port),
              let right = try? NetworkOrigin(scheme: rightScheme, host: rightHost, port: rhs.port) else { return false }
        return left == right
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Self.sameOrigin(origin, request.url) ? request : nil)
    }
}
#endif
