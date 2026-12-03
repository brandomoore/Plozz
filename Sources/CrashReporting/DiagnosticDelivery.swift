#if canImport(Sentry)
import CoreModels
import Foundation
import Sentry
import zlib

/// Inspect only envelope headers; the SDK may rate-limit individual items before uploading.
struct DiagnosticEnvelope {
    let id: String
    let items: Set<String>

    static func read(_ bytes: Data) -> Self? {
        struct Header: Decodable { let event_id: String }
        struct Item: Decodable { let type: String; let length: Int; let filename: String? }
        var remainder = bytes[...]
        func header<T: Decodable>(_ type: T.Type) -> T? {
            guard let end = remainder.firstIndex(of: 10),
                  let value = try? JSONDecoder().decode(type, from: remainder[..<end]) else { return nil }
            remainder = remainder[(end + 1)...]
            return value
        }
        guard let envelope = header(Header.self) else { return nil }
        var items = Set<String>()
        while !remainder.isEmpty {
            guard let item = header(Item.self), item.length > 0, item.length <= remainder.count else { return nil }
            if item.type != "attachment" || item.filename == "plozz-diagnostics.json" { items.insert(item.type) }
            remainder = remainder.dropFirst(item.length)
            if !remainder.isEmpty {
                guard remainder.first == 10 else { return nil }
                remainder = remainder.dropFirst()
            }
        }
        return Self(id: envelope.event_id, items: items)
    }

    static func decompress(_ gzip: Data?) -> Data? {
        guard let gzip, gzip.count >= 18, gzip.count <= 5 * 1_024 * 1_024 else { return nil }
        let size = gzip.suffix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
        guard (1...5 * 1_024 * 1_024).contains(size) else { return nil }
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var output = Data(count: size)
        let status = gzip.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(input.count)
            return output.withUnsafeMutableBytes { buffer in
                stream.next_out = buffer.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(buffer.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        return status == Z_STREAM_END && stream.total_out == size && stream.avail_in == 0 ? output : nil
    }
}

/// Relay returns the accepted envelope ID. The SDK's capture IDs alone only prove local handoff.
final class DiagnosticDelivery: @unchecked Sendable {
    static let shared = DiagnosticDelivery()
    private let lock = NSLock()
    private var endpoint: URL?
    private struct Listener {
        let requiredItems: Set<String>
        let continuation: AsyncStream<String>.Continuation
    }
    private var listeners: [String: Listener] = [:]

    func configure(endpoint: URL?) {
        lock.withLock {
            for listener in listeners.values { listener.continuation.finish() }
            listeners.removeAll()
            self.endpoint = endpoint
        }
    }

    func observes(_ request: URLRequest) -> Bool {
        lock.withLock { !listeners.isEmpty && endpoint != nil && request.url == endpoint && request.httpMethod == "POST" }
    }

    func receive(data: Data?, response: URLResponse?, error: Error?, envelope: @autoclosure () -> DiagnosticEnvelope?) {
        struct Receipt: Decodable { let id: String }
        guard error == nil, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let data, let receipt = try? JSONDecoder().decode(Receipt.self, from: data) else { return }
        let id = SentryId(uuidString: receipt.id).sentryIdString
        guard let listener = lock.withLock({ http.url == endpoint ? listeners[id] : nil }),
              let envelope = envelope(), envelope.id == id, listener.requiredItems.isSubset(of: envelope.items) else { return }
        lock.withLock {
            if let listener = listeners.removeValue(forKey: id) { listener.continuation.yield(id) }
        }
    }

    @MainActor
    func confirm(
        timeout: Duration = .seconds(15),
        capture: (SentryId, SentryId) -> DiagnosticHandoff
    ) async -> DiagnosticSubmission {
        guard !Task.isCancelled else { return .failed }
        let report = SentryId(), feedback = SentryId()
        let ids = [report.sentryIdString, feedback.sentryIdString]
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(2))
        lock.withLock {
            listeners[ids[0]] = Listener(requiredItems: ["event", "attachment"], continuation: continuation)
            listeners[ids[1]] = Listener(requiredItems: ["feedback"], continuation: continuation)
        }
        defer {
            lock.withLock { for id in ids { listeners.removeValue(forKey: id) } }
            continuation.finish()
        }
        let reference: DiagnosticReference
        let expected: Int
        switch capture(report, feedback) {
        case .failed: return .failed
        case .queued(let code): reference = code; expected = 2
        case .reportWithoutMessage(let code): reference = code; expected = 1
        }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer { deadline.cancel() }
        var accepted = Set<String>()
        for await id in stream {
            accepted.insert(id)
            if accepted.count == expected { break }
        }
        guard !Task.isCancelled, accepted.contains(ids[0]) else { return .unconfirmed(reference) }
        return accepted.contains(ids[1]) ? .sent(reference) : .reportWithoutMessage(reference)
    }
}

/// Installed only in the SDK's ephemeral session. Leave normal SDK traffic alone unless a
/// manual submission is awaiting a receipt at this exact endpoint. Pass the original bytes
/// and response through unchanged so envelope construction, redaction and retries stay SDK-owned.
final class DiagnosticReceiptProtocol: URLProtocol, @unchecked Sendable {
    private var forwardingTask: URLSessionDataTask?
    private static let transport = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    static func session(for dsn: SentryDsn) -> URLSession {
        DiagnosticDelivery.shared.configure(endpoint: dsn.getEnvelopeEndpoint())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self] + (config.protocolClasses ?? [])
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { DiagnosticDelivery.shared.observes(request) }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // Foundation can turn larger data-task bodies into streams before creating the
        // protocol instance. Forward the SDK's original in-memory request when available.
        let outgoing = self.task?.originalRequest ?? request
        let task = Self.transport.dataTask(with: outgoing) { [weak self] data, response, error in
            guard let self else { return }
            DiagnosticDelivery.shared.receive(
                data: data, response: response, error: error,
                envelope: DiagnosticEnvelope.decompress(outgoing.httpBody).flatMap(DiagnosticEnvelope.read)
            )
            if let error {
                client?.urlProtocol(self, didFailWithError: error)
            } else if let response {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if let data { client?.urlProtocol(self, didLoad: data) }
                client?.urlProtocolDidFinishLoading(self)
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            }
        }
        forwardingTask = task
        task.resume()
    }

    override func stopLoading() { forwardingTask?.cancel() }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
#endif
