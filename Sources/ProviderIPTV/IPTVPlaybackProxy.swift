import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import Network

/// Session-scoped, in-memory cache of resolved HTTP redirect targets for live IPTV entrypoints.
/// Avoids re-paying the origin panel's redirect round-trip when returning to a recently tuned
/// channel. Self-learning: if a cached target is rejected shortly after recording (single-use
/// signed tokens), caching is automatically disabled for that origin host for the session.
final class IPTVLiveRedirectCache: @unchecked Sendable {
    static let defaultTTLSeconds: TimeInterval = 300
    static let singleUseDetectionWindowSeconds: TimeInterval = 60
    static let maxEntries = 64
    /// Status codes that indicate a provider rejects reusing a cached redirect target
    /// with single-use tokens. Transient concurrency/rate-limit codes (429/509) evict
    /// the entry and fall back to origin without permanently disabling a reusable host.
    static let singleUseFailureStatuses: Set<Int> = [400, 401, 403, 404, 410, 451]

    private struct Entry {
        let target: URL
        let recordedAt: TimeInterval
        let expiresAt: TimeInterval
    }

    private struct HostStats {
        var hits = 0
        var failures = 0
    }

    private let lock = NSLock()
    private var entries: [URL: Entry] = [:]
    private var disabledOriginHosts: Set<String> = []
    private var hostStats: [String: HostStats] = [:]
    private let ttl: TimeInterval
    private let singleUseWindow: TimeInterval
    private let uptime: @Sendable () -> TimeInterval

    init(
        ttl: TimeInterval = defaultTTLSeconds,
        singleUseWindow: TimeInterval = singleUseDetectionWindowSeconds,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.ttl = ttl
        self.singleUseWindow = singleUseWindow
        self.uptime = uptime
    }

    private static func hostKey(for url: URL) -> String? {
        url.host?.lowercased()
    }

    func target(for origin: URL) -> URL? {
        let now = uptime()
        lock.lock()
        defer { lock.unlock() }
        if let host = Self.hostKey(for: origin), disabledOriginHosts.contains(host) {
            return nil
        }
        guard let entry = entries[origin] else { return nil }
        if now >= entry.expiresAt {
            entries.removeValue(forKey: origin)
            return nil
        }
        return entry.target
    }

    @discardableResult
    func record(origin: URL, target: URL) -> Bool {
        guard origin != target, LiveTVPlaylistSource.isSupportedURL(target) else { return false }
        let now = uptime()
        lock.lock()
        defer { lock.unlock() }
        if let host = Self.hostKey(for: origin), disabledOriginHosts.contains(host) {
            return false
        }
        if entries.count >= Self.maxEntries, entries[origin] == nil,
           let oldest = entries.min(by: { $0.value.recordedAt < $1.value.recordedAt })?.key {
            entries.removeValue(forKey: oldest)
        }
        entries[origin] = Entry(target: target, recordedAt: now, expiresAt: now + ttl)
        return true
    }

    func recordSuccess(origin: URL) {
        guard let host = Self.hostKey(for: origin) else { return }
        lock.lock()
        defer { lock.unlock() }
        hostStats[host, default: HostStats()].hits += 1
    }

    @discardableResult
    func recordFailure(origin: URL, target: URL, isAuthOrExpiredStatus: Bool) -> Bool {
        let now = uptime()
        lock.lock()
        defer { lock.unlock() }
        guard let existing = entries[origin], existing.target == target else { return false }
        entries.removeValue(forKey: origin)
        guard let host = Self.hostKey(for: origin) else { return false }
        var stats = hostStats[host, default: HostStats()]
        stats.failures += 1
        hostStats[host] = stats
        let hardSingleUse = isAuthOrExpiredStatus && now - existing.recordedAt <= singleUseWindow && stats.hits == 0
        let netNegative = stats.failures >= 2 && stats.failures > stats.hits
        if hardSingleUse || netNegative {
            disabledOriginHosts.insert(host)
            entries = entries.filter { Self.hostKey(for: $0.key) != host }
            return true
        }
        return false
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        disabledOriginHosts.removeAll()
        hostStats.removeAll()
    }
}

/// AVFoundation forwards custom headers to every HLS host. Keep credentials
/// behind a per-playback, loopback-only endpoint and authorize each upstream
/// request against the original stream origin instead.
actor IPTVPlaybackProxy {
    private static let formatProbeMaxBytes = 1_024
    /// Minimum initial TS/M2TS bytes so AetherEngine's `AVIOReader.bodyBeginsWithMPEGTS`
    /// can verify aligned sync markers (377 B for 188-byte TS, 389 B for 192-byte M2TS)
    /// on the first loopback chunk instead of falling back to `av_probe_input_buffer2`.
    private static let minimumTransportPrefixBytes = 389
    private static let handoffTTLSeconds: TimeInterval = 5
    private static let uriAttributeRegex = try! NSRegularExpression(pattern: #"\bURI="([^"]+)""#)
    private struct HeldStreamHandoff {
        let token: UUID
        let prefix: Data
        let stream: IPTVHTTPChunkStream
        let response: HTTPURLResponse
        let evidence: IPTVPlaybackResponseEvidence
        let receivedBytes: Int
        let expiry: Task<Void, Never>
    }
    private struct OpenedUpstream {
        let stream: IPTVHTTPChunkStream
        let response: HTTPURLResponse
        let redirectOrigin: URL
        let usedCachedRedirect: Bool
        let cachedTarget: URL?
        let canRecordRedirect: Bool
    }
    private let listener: NWListener
    private let origin: URL
    private let originPortal: URL?
    private let alternateOrigins: [IPTVStreamDelivery.AlternateOrigin]
    private let portalPool: IPTVPortalPool?
    private let redirectCache: IPTVLiveRedirectCache?
    private var activeOrigin: URL
    private let headers: [String: String]
    private let formatHint: MediaFormatHint
    private let http: IPTVHTTP
    private let ownsHTTP: Bool
    private let isLive: Bool
    private let uptime: @Sendable () -> TimeInterval
    private let diagnostic: PlaybackFailureAttempt?
    private let key = SymmetricKey(size: .bits256)
    /// Derives each address's nonce from its URL, so a segment keeps one
    /// loopback address across playlist refreshes. A random nonce gave every
    /// refresh new URLs for the same MEDIA-SEQUENCE, which AVPlayer rejects
    /// (CoreMedia -12312) and stops following the live playlist.
    private let nonceKey = SymmetricKey(size: .bits256)
    private let token = UUID().uuidString
    private var port: UInt16?
    private var requests: [UUID: (NWConnection, Task<Void, Never>)] = [:]
    private var stopped = false
    private var didStart = false
    private var shutdown: Task<Void, Never>?
    private var liveRootRequest: UUID?
    private var rootWaiters: [(UUID, CheckedContinuation<Void, Error>)] = []
    private var refusal: (status: Int, expiresAt: TimeInterval?)?
    private var playbackURL: URL?
    private var deliveryFailure: PlaybackDeliveryFailure?
    private var livePlaylistURL: URL?
    private var cachedManifestHandoff: (data: Data, expiresAt: TimeInterval)?
    private var cachedFailureHandoff: (status: Int, expiresAt: TimeInterval)?
    private var heldStreamHandoff: HeldStreamHandoff?
    private var preconnectTask: Task<Void, Never>?
    private var diagnosticSequence = 0
    private let diagnosticStarted = ProcessInfo.processInfo.systemUptime
    #if DEBUG
    private var beforeFormatProbeSendForTesting: (@Sendable () async -> Void)?
    private var afterUpstreamFetchForTesting: (@Sendable () async -> Void)?

    func setBeforeFormatProbeSendForTesting(_ hook: (@Sendable () async -> Void)?) {
        beforeFormatProbeSendForTesting = hook
    }

    func setAfterUpstreamFetchForTesting(_ hook: (@Sendable () async -> Void)?) {
        afterUpstreamFetchForTesting = hook
    }

    func openUpstreamForTesting(url: URL, method: String = "GET") async throws -> HTTPURLResponse {
        let opened = try await openUpstream(
            url: url, forwardedHeaders: [:], method: method, evidence: IPTVPlaybackResponseEvidence()
        )
        opened.stream.cancel()
        return opened.response
    }
    #endif

    init(
        origin: URL, headers: [String: String], formatHint: MediaFormatHint = .init(),
        configuration: URLSessionConfiguration? = nil,
        sharedHTTP: IPTVHTTP? = nil,
        originPortal: URL? = nil,
        alternateOrigins: [IPTVStreamDelivery.AlternateOrigin] = [],
        portalPool: IPTVPortalPool? = nil,
        redirectCache: IPTVLiveRedirectCache? = nil,
        sensitiveValues: [String] = [], content: PlaybackFailureDiagnostic.Content = .live,
        diagnostics: PlaybackFailureDiagnostics = .shared,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) throws {
        self.origin = origin
        self.originPortal = originPortal
        self.alternateOrigins = alternateOrigins
        self.portalPool = portalPool
        self.redirectCache = redirectCache
        self.activeOrigin = origin
        self.headers = headers
        self.formatHint = formatHint
        isLive = content == .live
        self.uptime = uptime
        if let sharedHTTP {
            http = sharedHTTP
            ownsHTTP = false
        } else {
            http = IPTVHTTP(
                configuration: configuration, resourceTimeout: 86_400,
                sensitiveValues: sensitiveValues, redirectScope: .playback
            )
            ownsHTTP = true
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        diagnostic = diagnostics.begin(layer: .iptvProxy, content: content, captureForPresentation: true)
    }

    func start() async throws -> URL {
        guard !stopped else { throw CancellationError() }
        guard !didStart else { throw AppError.invalidResponse }
        didStart = true
        let listener = listener
        let ready = IPTVListenerReady()
        listener.newConnectionHandler = { [weak self] connection in
            Task {
                guard let self else { connection.cancel(); return }
                await self.accept(connection)
            }
        }
        let value: UInt16 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ready.install(continuation)
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue { ready.finish(.success(port)) }
                        else { ready.finish(.failure(IPTVError.storage)) }
                    case .failed: ready.finish(.failure(IPTVError.storage))
                    case .cancelled: ready.finish(.failure(CancellationError()))
                    default: break
                    }
                }
                listener.start(queue: DispatchQueue.global(qos: .userInitiated))
            }
        } onCancel: {
            ready.finish(.failure(CancellationError()))
            listener.cancel()
        }
        guard !stopped, !Task.isCancelled else { listener.cancel(); throw CancellationError() }
        port = value
        let url = try address(for: origin)
        playbackURL = url
        deliveryFailure = PlaybackDeliveryFailure.register(loopbackURL: url)
        return url
    }

    func stop() async {
        if let shutdown { await shutdown.value; return }
        stopped = true
        livePlaylistURL = nil
        let pendingPreconnect = preconnectTask
        preconnectTask = nil
        pendingPreconnect?.cancel()
        discardHandoffs()
        listener.newConnectionHandler = nil
        listener.cancel()
        if ownsHTTP { http.cancel() }
        if let playbackURL { PlaybackDeliveryFailure.unregister(loopbackURL: playbackURL) }
        let waiting = rootWaiters
        rootWaiters.removeAll()
        for (_, continuation) in waiting { continuation.resume(throwing: CancellationError()) }
        let pending = requests.values.map(\.1)
        for (connection, task) in requests.values { task.cancel(); connection.cancel() }
        requests.removeAll()
        let completion = Task {
            await pendingPreconnect?.value
            for task in pending { await task.value }
        }
        shutdown = completion
        await completion.value
        discardHandoffs()
    }

    /// Starts the single upstream connection for a committed live channel (MPEG-TS, HLS, or
    /// extensionless) in parallel with player mount so network TTFB overlaps SwiftUI/engine setup.
    func preconnectDirectLive() {
        guard isLive, !stopped,
              liveRootRequest == nil, heldStreamHandoff == nil, cachedManifestHandoff == nil,
              preconnectTask == nil else { return }
        let evidence = IPTVPlaybackResponseEvidence()
        preconnectTask = Task { [weak self] in
            guard let self else { return }
            await self.runPreconnect(evidence: evidence)
        }
    }

    private func runPreconnect(evidence: IPTVPlaybackResponseEvidence) async {
        var diagnosticStage: PlaybackFailureDiagnostic.Stage? = .response
        var rejectedBody = false
        var receivedBytes = 0
        do {
            let opened = try await openAndReadPrefix(
                url: origin, forwardedHeaders: [:], method: "GET", evidence: evidence,
                diagnosticStage: &diagnosticStage, rejectedBody: &rejectedBody,
                receivedBytes: &receivedBytes
            )
            let stream = opened.stream
            let response = opened.response
            var prefix = opened.prefix
            var handedOff = false
            defer { if !handedOff { stream.cancel() } }
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
            var hasManifestHeader = Self.hasManifestHeader(prefix)
            let isManifestInitial = contentType.contains("mpegurl") || hasManifestHeader
            if !isManifestInitial {
                let targetBytes = mediaSuffix(for: origin).isEmpty
                    ? Self.formatProbeMaxBytes : Self.minimumTransportPrefixBytes
                if mediaSuffix(for: origin).isEmpty || Self.looksLikeTransportStreamStart(prefix) {
                    while prefix.count < targetBytes,
                          !Self.hasTransportStreamSync(prefix),
                          !Self.hasManifestHeader(prefix),
                          let chunk = try await stream.nextChunk() {
                        try Task.checkCancellation()
                        prefix.append(chunk)
                        receivedBytes += chunk.count
                    }
                    evidence.received(receivedBytes)
                    hasManifestHeader = Self.hasManifestHeader(prefix)
                }
            }
            if isManifestInitial || hasManifestHeader {
                evidence.detect(.hls)
                var body = prefix
                while let chunk = try await stream.nextChunk() {
                    guard body.count + chunk.count < 8 * 1_024 * 1_024 else { throw IPTVError.oversizedRecord }
                    body.append(chunk)
                    receivedBytes += chunk.count
                    evidence.received(receivedBytes)
                    try Task.checkCancellation()
                }
                try Task.checkCancellation()
                guard !stopped else { throw CancellationError() }
                guard let text = String(data: body, encoding: .utf8) else { throw IPTVError.malformed }
                evidence.playlist(Self.playlistEvidence(text))
                diagnosticStage = .manifest
                let rewritten = try rewrite(text, baseURL: response.url ?? activeOrigin)
                try Task.checkCancellation()
                if hasManifestHeader { livePlaylistURL = response.url }
                let data = Data(rewritten.utf8)
                evidence.finish(outcome: .complete, receivedBytes: receivedBytes)
                diagnosticStage = nil
                guard !stopped else { return }
                cachedManifestHandoff = (data, uptime() + Self.handoffTTLSeconds)
                return
            }
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            let token = UUID()
            let ttl = Self.handoffTTLSeconds
            let expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(ttl)) }
                catch { return }
                await self?.expireHeldStreamHandoff(token)
            }
            heldStreamHandoff = HeldStreamHandoff(
                token: token, prefix: prefix, stream: stream,
                response: response, evidence: evidence,
                receivedBytes: receivedBytes, expiry: expiry
            )
            handedOff = true
        } catch {
            let recorded = recordUpstreamFailure(
                error, stage: diagnosticStage, rejectedBody: rejectedBody,
                evidence: evidence, receivedBytes: receivedBytes
            )
            if recorded {
                PlozzLog.playback.error("Authenticated IPTV preconnect failed")
                if refusal == nil {
                    let status = evidence.snapshot.status.flatMap { (400...599).contains($0) ? $0 : nil } ?? 502
                    cachedFailureHandoff = (status, uptime() + Self.handoffTTLSeconds)
                }
            }
        }
    }

    private func discardHandoffs() {
        cachedManifestHandoff = nil
        cachedFailureHandoff = nil
        if let held = heldStreamHandoff {
            heldStreamHandoff = nil
            held.expiry.cancel()
            held.stream.cancel()
        }
    }

    private func expireHeldStreamHandoff(_ token: UUID) {
        guard let held = heldStreamHandoff, held.token == token else { return }
        heldStreamHandoff = nil
        held.stream.cancel()
    }

    private static func hasManifestHeader(_ prefix: Data) -> Bool {
        let text = String(decoding: prefix.prefix(256), as: UTF8.self)
            .drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        return text.utf8.starts(with: "#EXTM3U".utf8)
    }

    private static func looksLikeTransportStreamStart(_ prefix: Data) -> Bool {
        guard !prefix.isEmpty else { return false }
        if prefix[prefix.startIndex] == 0x47 { return true }
        if prefix.count > 4, prefix[prefix.index(prefix.startIndex, offsetBy: 4)] == 0x47 { return true }
        return false
    }

    private static func hasTransportStreamSync(_ prefix: Data) -> Bool {
        let bytes = [UInt8](prefix)
        for (stride, offset) in [(188, 0), (192, 4), (204, 0)] {
            if bytes.count > offset + stride * 2,
               bytes[offset] == 0x47, bytes[offset + stride] == 0x47,
               bytes[offset + stride * 2] == 0x47 {
                return true
            }
        }
        return false
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, requests.count < 16 else { connection.cancel(); return }
        let id = UUID()
        connection.start(queue: DispatchQueue.global(qos: .userInitiated))
        let task = Task { [weak self] in
            guard let self else { connection.cancel(); return }
            await self.serve(connection, id: id)
            await self.finished(id)
        }
        requests[id] = (connection, task)
    }

    private func finished(_ id: UUID) {
        requests.removeValue(forKey: id)?.0.cancel()
    }

    private func cancelRequest(_ id: UUID) {
        guard let (connection, task) = requests[id] else { return }
        task.cancel()
        connection.cancel()
        cancelRootWaiter(id)
    }

    private func acquireLiveRoot(_ id: UUID) async throws {
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        if liveRootRequest == nil { liveRootRequest = id; return }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                rootWaiters.append((id, continuation))
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.cancelRootWaiter(id) }
        }
    }

    private func cancelRootWaiter(_ id: UUID) {
        guard let index = rootWaiters.firstIndex(where: { $0.0 == id }) else { return }
        rootWaiters.remove(at: index).1.resume(throwing: CancellationError())
    }

    private func releaseLiveRoot(_ id: UUID) {
        guard liveRootRequest == id else { return }
        liveRootRequest = nil
        guard !stopped, !rootWaiters.isEmpty else { return }
        let next = rootWaiters.removeFirst()
        liveRootRequest = next.0
        next.1.resume()
    }

    private func address(for url: URL) throws -> URL {
        guard let port, LiveTVPlaylistSource.isSupportedURL(url),
              let encrypted = try AES.GCM.seal(
                  Data(url.absoluteString.utf8), using: key, nonce: Self.nonce(for: url, key: nonceKey)
              ).combined else {
            throw IPTVError.invalidAddress
        }
        let payload = encrypted.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let suffix = mediaSuffix(for: url)
        guard let url = URL(string: "http://127.0.0.1:\(port)/\(token)/\(payload)\(suffix)") else {
            throw IPTVError.invalidAddress
        }
        return url
    }

    /// Deterministic per URL: reveals only that two addresses name the same
    /// upstream URL, which the playlist already says.
    static func nonce(for url: URL, key: SymmetricKey) throws -> AES.GCM.Nonce {
        let code = HMAC<SHA256>.authenticationCode(for: Data(url.absoluteString.utf8), using: key)
        return try AES.GCM.Nonce(data: Data(code).prefix(12))
    }

    private func upstream(for path: String) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0] == token, parts[1].utf8.count <= 24_000 else {
            throw IPTVError.authentication
        }
        let resource = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(resource.count) else { throw IPTVError.authentication }
        var text = resource[0].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text),
              let raw = String(data: try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key), encoding: .utf8),
              let url = URL(string: raw), LiveTVPlaylistSource.isSupportedURL(url),
              (resource.count == 2 ? "." + resource[1] : "") == mediaSuffix(for: url) else {
            throw IPTVError.authentication
        }
        return url
    }

    private func mediaSuffix(for url: URL) -> String {
        let suffix = url.pathExtension.lowercased()
        // Some playlists declare output=ts but omit the extension from every channel URL.
        if suffix.isEmpty, url == origin, let container = formatHint.container,
           ["ts", "m3u8"].contains(container) {
            return "." + container
        }
        return ["m3u8", "ts", "m2ts", "mts"].contains(suffix) ? "." + suffix : ""
    }

    private func serve(_ connection: NWConnection, id: UUID) async {
        defer { releaseLiveRoot(id) }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(15)); connection.cancel() }
            catch is CancellationError {}
            catch { connection.cancel() }
        }
        defer { deadline.cancel() }
        var sentResponse = false
        var handedOff = false
        var diagnosticStage: PlaybackFailureDiagnostic.Stage?
        var rejectedBody = false
        var activeEvidence = IPTVPlaybackResponseEvidence()
        var receivedBytes = 0
        do {
            var head = Data()
            while head.range(of: Data("\r\n\r\n".utf8)) == nil {
                let bytes = try await Self.receive(connection, maximum: 32_768 - head.count)
                guard !bytes.isEmpty, head.count + bytes.count < 32_768 else { throw IPTVError.malformed }
                head.append(bytes)
            }
            deadline.cancel()
            guard let text = String(data: head, encoding: .utf8), let line = text.components(separatedBy: "\r\n").first else {
                throw IPTVError.malformed
            }
            let request = line.split(separator: " ")
            guard request.count == 3, request[0] == "GET" || request[0] == "HEAD" else { throw IPTVError.unsupported }
            let url = try upstream(for: String(request[1]))
            // No request body/pipelining is supported. Observe EOF while the
            // upstream is stalled, rather than waiting for our next socket write.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in
                Task { await self?.cancelRequest(id) }
            }
            let isLiveRoot = isLive && url == origin
            if isLiveRoot { try await acquireLiveRoot(id) }
            if try await sendCachedRefusalIfNeeded(connection) {
                sentResponse = true
                return
            }
            var outgoing: [String: String] = [:]
            var isFormatProbe = false
            for field in text.components(separatedBy: "\r\n").dropFirst() {
                guard let colon = field.firstIndex(of: ":") else { continue }
                let name = field[..<colon].lowercased()
                let value = field[field.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if name == "range" || name == "if-range" {
                    outgoing[String(field[..<colon])] = value
                } else if name == "x-plozz-format-probe" {
                    isFormatProbe = value == "1"
                }
            }
            let isLiveRootGet = isLiveRoot && request[0] == "GET"
            let startsAtByteZero = outgoing.isEmpty || (
                outgoing.count == 1
                && outgoing.first?.key.lowercased() == "range"
                && outgoing.first?.value.replacingOccurrences(of: " ", with: "").lowercased() == "bytes=0-"
            )
            let canReuseHandoff = isLiveRootGet && !isFormatProbe && startsAtByteZero
            let canSharePreconnect = isLiveRootGet && startsAtByteZero
            // Wait for any in-flight preconnect before inspecting handoffs so both format probes
            // and direct player opens adopt the single preconnected upstream response, while HEAD
            // or non-zero-range root requests cancel and drain it before opening their own request.
            if canSharePreconnect, let pendingPreconnect = preconnectTask {
                preconnectTask = nil
                await withTaskCancellationHandler {
                    await pendingPreconnect.value
                } onCancel: {
                    pendingPreconnect.cancel()
                }
                try Task.checkCancellation()
            } else if isLiveRoot, let pendingPreconnect = preconnectTask {
                preconnectTask = nil
                pendingPreconnect.cancel()
                await pendingPreconnect.value
                try Task.checkCancellation()
            }
            if try await sendCachedRefusalIfNeeded(connection) {
                sentResponse = true
                return
            }
            if canSharePreconnect, let failed = cachedFailureHandoff {
                cachedFailureHandoff = nil
                if uptime() < failed.expiresAt {
                    try await Self.send(connection, data: Self.failureHead(failed.status))
                    sentResponse = true
                    return
                }
            }
            // Fast path 1: serve a preconnected/probed rewritten manifest. A format probe leaves
            // the cache intact for the immediately following player open; the player consumes it.
            if canSharePreconnect, let cached = cachedManifestHandoff {
                if uptime() < cached.expiresAt {
                    if !isFormatProbe { cachedManifestHandoff = nil }
                    try await Self.send(connection, data: Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(cached.data.count)\r\nConnection: close\r\n\r\n".utf8
                    ))
                    sentResponse = true
                    try await Self.send(connection, data: cached.data)
                    return
                } else {
                    cachedManifestHandoff = nil
                }
            }
            // Fast path 2: a format probe on an already-preconnected binary stream answers from
            // the buffered prefix while keeping the held stream open for the player load.
            if isLiveRootGet, isFormatProbe, startsAtByteZero, let held = heldStreamHandoff {
                let probeSlice = held.prefix.prefix(Self.formatProbeMaxBytes)
                try await Self.send(connection, data: Data(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(probeSlice.count)\r\nConnection: close\r\n\r\n".utf8
                ))
                sentResponse = true
                if !probeSlice.isEmpty { try await Self.send(connection, data: Data(probeSlice)) }
                return
            }
            let adoptedHandoff: HeldStreamHandoff?
            if canReuseHandoff, let held = heldStreamHandoff {
                heldStreamHandoff = nil
                held.expiry.cancel()
                adoptedHandoff = held
            } else {
                if isLiveRoot { discardHandoffs() }
                adoptedHandoff = nil
            }
            diagnosticStage = .response
            let stream: IPTVHTTPChunkStream
            let response: HTTPURLResponse
            var prefix: Data
            if let adoptedHandoff {
                stream = adoptedHandoff.stream
                response = adoptedHandoff.response
                prefix = adoptedHandoff.prefix
                activeEvidence = adoptedHandoff.evidence
                receivedBytes = adoptedHandoff.receivedBytes
            } else {
                (stream, response, prefix) = try await openAndReadPrefix(
                    url: url, forwardedHeaders: outgoing, method: String(request[0]),
                    evidence: activeEvidence, diagnosticStage: &diagnosticStage,
                    rejectedBody: &rejectedBody, receivedBytes: &receivedBytes
                )
            }
            defer { if !handedOff { stream.cancel() } }
            try await withTaskCancellationHandler {
                if request[0] == "HEAD" {
                    activeEvidence.finish(outcome: .complete, receivedBytes: 0)
                    diagnosticStage = nil
                    try await Self.send(connection, data: responseHead(response, chunked: false))
                    return
                }
                diagnosticStage = .body
                let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                var hasManifestHeader = Self.hasManifestHeader(prefix)
                if !contentType.contains("mpegurl"), !hasManifestHeader,
                   adoptedHandoff == nil, isLiveRootGet, isFormatProbe, startsAtByteZero {
                    while prefix.count < Self.formatProbeMaxBytes,
                          !Self.hasTransportStreamSync(prefix),
                          !Self.hasManifestHeader(prefix),
                          let chunk = try await stream.nextChunk() {
                        try Task.checkCancellation()
                        prefix.append(chunk)
                        receivedBytes += chunk.count
                    }
                    activeEvidence.received(receivedBytes)
                    hasManifestHeader = Self.hasManifestHeader(prefix)
                }
                let manifest = contentType.contains("mpegurl") || hasManifestHeader
                if manifest {
                    activeEvidence.detect(.hls)
                    var body = prefix
                    while let chunk = try await stream.nextChunk() {
                        guard body.count + chunk.count < 8 * 1_024 * 1_024 else { throw IPTVError.oversizedRecord }
                        body.append(chunk)
                        receivedBytes += chunk.count
                        activeEvidence.received(receivedBytes)
                        try Task.checkCancellation()
                    }
                    guard let text = String(data: body, encoding: .utf8) else { throw IPTVError.malformed }
                    activeEvidence.playlist(Self.playlistEvidence(text))
                    diagnosticStage = .manifest
                    let rewritten = try rewrite(text, baseURL: response.url ?? url)
                    try Task.checkCancellation()
                    if isLive, url == origin, hasManifestHeader {
                        // Reopening an Xtream entrypoint can mint new session URLs
                        // for the same HLS media sequence. Refresh its delivery URL.
                        livePlaylistURL = response.url
                    }
                    let data = Data(rewritten.utf8)
                    activeEvidence.finish(outcome: .complete, receivedBytes: receivedBytes)
                    diagnosticStage = nil
                    if isLiveRootGet, isFormatProbe, startsAtByteZero, !stopped {
                        cachedManifestHandoff = (data, uptime() + Self.handoffTTLSeconds)
                    }
                    try await Self.send(connection, data: Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n".utf8
                    ))
                    sentResponse = true
                    try await Self.send(connection, data: data)
                } else if isLiveRootGet, isFormatProbe, startsAtByteZero {
                    if !stopped, !Task.isCancelled, !prefix.isEmpty {
                        let token = UUID()
                        let ttl = Self.handoffTTLSeconds
                        let expiry = Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(ttl)) }
                            catch { return }
                            await self?.expireHeldStreamHandoff(token)
                        }
                        heldStreamHandoff = HeldStreamHandoff(
                            token: token, prefix: prefix, stream: stream,
                            response: response, evidence: activeEvidence,
                            receivedBytes: receivedBytes, expiry: expiry
                        )
                        handedOff = true
                    }
                    #if DEBUG
                    await beforeFormatProbeSendForTesting?()
                    #endif
                    let probeSlice = prefix.prefix(Self.formatProbeMaxBytes)
                    diagnosticStage = nil
                    try await Self.send(connection, data: Data(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(probeSlice.count)\r\nConnection: close\r\n\r\n".utf8
                    ))
                    sentResponse = true
                    if !probeSlice.isEmpty { try await Self.send(connection, data: Data(probeSlice)) }
                } else {
                    if isLive, url == origin, adoptedHandoff == nil,
                       Self.looksLikeTransportStreamStart(prefix) {
                        // Deliver aligned TS/M2TS sync bytes in the first chunk so AetherEngine's
                        // live MPEG-TS prefix fast path does not fall back to a multi-KiB probe.
                        while prefix.count < Self.minimumTransportPrefixBytes,
                              !Self.hasTransportStreamSync(prefix),
                              let chunk = try await stream.nextChunk() {
                            try Task.checkCancellation()
                            prefix.append(chunk)
                            receivedBytes += chunk.count
                        }
                    }
                    diagnosticStage = nil
                    try await Self.send(connection, data: responseHead(response, chunked: true))
                    sentResponse = true
                    diagnosticStage = .body
                    if !prefix.isEmpty {
                        activeEvidence.received(receivedBytes)
                        try Task.checkCancellation()
                        diagnosticStage = nil
                        try await Self.sendChunk(connection, data: prefix)
                        diagnosticStage = .body
                    }
                    while let chunk = try await stream.nextChunk() {
                        receivedBytes += chunk.count
                        activeEvidence.received(receivedBytes)
                        try Task.checkCancellation()
                        diagnosticStage = nil
                        try await Self.sendChunk(connection, data: chunk)
                        diagnosticStage = .body
                    }
                    activeEvidence.finish(outcome: .complete, receivedBytes: receivedBytes)
                    diagnosticStage = nil
                    try await Self.send(connection, data: Data("0\r\n\r\n".utf8))
                }
            } onCancel: { if !handedOff { stream.cancel() } }
        } catch {
            if !handedOff {
                _ = recordUpstreamFailure(
                    error, stage: diagnosticStage, rejectedBody: rejectedBody,
                    evidence: activeEvidence, receivedBytes: receivedBytes
                )
                if !Task.isCancelled { PlozzLog.playback.error("Authenticated IPTV delivery failed") }
            }
            if !sentResponse {
                do {
                    let status = activeEvidence.snapshot.status
                    try await Self.send(connection, data: Self.failureHead(
                        status.flatMap { (400...599).contains($0) ? $0 : nil } ?? 502,
                        retryAfter: refusal?.expiresAt.map { max(0, $0 - uptime()) }
                    ))
                } catch { connection.cancel() }
            }
        }
    }

    private func sendCachedRefusalIfNeeded(_ connection: NWConnection) async throws -> Bool {
        guard let refusal else { return false }
        if let expiresAt = refusal.expiresAt, uptime() >= expiresAt {
            self.refusal = nil
            deliveryFailure?.clearRateLimit()
            return false
        }
        try await Self.send(connection, data: Self.failureHead(
            refusal.status, retryAfter: refusal.expiresAt.map { max(0, $0 - uptime()) }
        ))
        return true
    }

    @discardableResult
    private func recordUpstreamFailure(
        _ error: any Error,
        stage: PlaybackFailureDiagnostic.Stage?,
        rejectedBody: Bool,
        evidence: IPTVPlaybackResponseEvidence,
        receivedBytes: Int
    ) -> Bool {
        let nsError = error as NSError
        let cancelled = stopped || Task.isCancelled || error is CancellationError
            || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled)
        evidence.finish(
            outcome: cancelled || stage == nil ? .consumerClosed : .upstreamFailure,
            receivedBytes: receivedBytes,
            networkCode: nsError.domain == NSURLErrorDomain ? nsError.code : nil
        )
        guard !cancelled, let stage else { return false }
        let failure = (error as? IPTVError)?.setupFailure ?? .sanitized(error)
        let snapshot = evidence.snapshot
        let failureDiagnostic = diagnostic?.fail(
            stage: stage, reason: failure.reason,
            domain: failure.networkCode == nil ? .none : .url, code: failure.networkCode,
            httpStatus: snapshot.status, format: snapshot.format,
            evidence: .init(delivery: deliveryFailure?.evidence)
        )
        if rejectedBody {
            deliveryFailure?.clearRateLimit()
            deliveryFailure?.record(.invalidResponse, diagnostic: failureDiagnostic)
            if refusal == nil || refusal.map({ [429, 509].contains($0.status) }) == true {
                refusal = (502, nil)
            }
        } else if let status = snapshot.status,
                  [401, 403, 429, 451, 509].contains(status) || error as? AppError == .conflict {
            let retryAfter: TimeInterval?
            if case AppError.rateLimited(let delay) = error { retryAfter = delay }
            else { retryAfter = nil }
            let appError: AppError
            switch status {
            case 401, 403: appError = .unauthorized
            case 429, 509: appError = .rateLimited(retryAfter: retryAfter)
            case 451: appError = .accessRestricted
            case 503: appError = .conflict
            default: appError = .invalidResponse
            }
            if ![429, 509].contains(status) { deliveryFailure?.clearRateLimit() }
            deliveryFailure?.record(appError, diagnostic: failureDiagnostic)
            if refusal == nil || refusal.map({ [429, 509].contains($0.status) }) == true {
                var expiresAt = retryAfter.map { uptime() + $0 }.flatMap { $0.isFinite ? $0 : nil }
                if let previous = refusal, [429, 509].contains(status) {
                    // Overlapping HLS requests may extend, but never shorten, a cooldown.
                    expiresAt = previous.expiresAt.flatMap { previousExpiry in
                        expiresAt.map { max(previousExpiry, $0) }
                    }
                }
                refusal = (status, expiresAt)
            }
        }
        return true
    }

    private func commitRedirectCacheIfNeeded(_ opened: OpenedUpstream) {
        guard !stopped, !Task.isCancelled, let redirectCache else { return }
        if opened.usedCachedRedirect {
            redirectCache.recordSuccess(origin: opened.redirectOrigin)
        } else if opened.canRecordRedirect,
                  let finalURL = opened.response.url, finalURL != opened.redirectOrigin,
                  redirectCache.record(origin: opened.redirectOrigin, target: finalURL) {
            HandoffDiagnostics.emit("IPTV_REDIRECT event=recorded")
        }
    }

    private func openAndReadPrefix(
        url: URL,
        forwardedHeaders: [String: String],
        method: String,
        evidence: IPTVPlaybackResponseEvidence,
        diagnosticStage: inout PlaybackFailureDiagnostic.Stage?,
        rejectedBody: inout Bool,
        receivedBytes: inout Int
    ) async throws -> (stream: IPTVHTTPChunkStream, response: HTTPURLResponse, prefix: Data) {
        let shouldValidateBody = isLive && url == origin && method == "GET"
            && !forwardedHeaders.keys.contains(where: { $0.lowercased() == "range" })
        var skipCachedRedirect = false
        while true {
            diagnosticStage = .response
            let opened = try await openUpstream(
                url: url,
                forwardedHeaders: forwardedHeaders,
                method: method,
                evidence: evidence,
                skipCachedRedirect: skipCachedRedirect
            )
            var keepStream = false
            defer { if !keepStream { opened.stream.cancel() } }
            if method == "HEAD" {
                keepStream = true
                return (opened.stream, opened.response, Data())
            }
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            diagnosticStage = .body
            var prefix = Data()
            try await withTaskCancellationHandler {
                while prefix.count < 16, let chunk = try await opened.stream.nextChunk() {
                    prefix.append(chunk)
                    receivedBytes += chunk.count
                    try Task.checkCancellation()
                }
            } onCancel: {
                opened.stream.cancel()
            }
            evidence.received(receivedBytes)
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            // Keys, encrypted segments and byte ranges are opaque bytes, not documents.
            if shouldValidateBody,
               opened.response.statusCode != 206,
               opened.response.value(forHTTPHeaderField: "Content-Range") == nil,
               let format = Self.nonVideoBodyFormat(prefix) {
                if opened.usedCachedRedirect {
                    let target = opened.cachedTarget ?? opened.response.url ?? opened.redirectOrigin
                    let disabled = redirectCache?.recordFailure(
                        origin: opened.redirectOrigin,
                        target: target,
                        isAuthOrExpiredStatus: true
                    ) ?? false
                    HandoffDiagnostics.emit("IPTV_REDIRECT event=rejectedBody hostDisabled=\(disabled)")
                    evidence.finish(outcome: .upstreamFailure, receivedBytes: receivedBytes)
                    evidence.reset()
                    receivedBytes = 0
                    skipCachedRedirect = true
                    continue
                }
                receivedBytes = min(receivedBytes, 16)
                evidence.received(receivedBytes)
                evidence.detect(format)
                rejectedBody = true
                throw AppError.invalidResponse
            }
            commitRedirectCacheIfNeeded(opened)
            keepStream = true
            return (opened.stream, opened.response, prefix)
        }
    }

    private func openUpstream(
        url: URL, forwardedHeaders: [String: String], method: String,
        evidence: IPTVPlaybackResponseEvidence,
        skipCachedRedirect: Bool = false
    ) async throws -> OpenedUpstream {
        let failoverTimeout: TimeInterval = 8
        func scopedHeaders(for target: URL) -> [String: String] {
            if IPTVCredential.sameOrigin(activeOrigin, target)
                || IPTVCredential.sameOrigin(origin, target)
                || alternateOrigins.contains(where: { IPTVCredential.sameOrigin($0.url, target) }) {
                return headers
            }
            return [:]
        }
        func fetch(_ target: URL, timeout: TimeInterval? = nil) async throws -> (IPTVHTTPChunkStream, HTTPURLResponse) {
            if stopped || Task.isCancelled {
                throw CancellationError()
            }
            let scoped = scopedHeaders(for: target)
            diagnosticSequence = min(1_000_000, diagnosticSequence + 1)
            var request = PlaybackDeliveryEvidence.Request(
                sequence: diagnosticSequence, resource: url == origin ? .root : .child,
                method: method == "HEAD" ? .head : .get,
                startedMilliseconds: min(86_400_000, max(0, Int(
                    (ProcessInfo.processInfo.systemUptime - diagnosticStarted) * 1_000
                )))
            )
            request.rangeRequested = forwardedHeaders.keys.contains { $0.lowercased() == "range" }
            evidence.begin(request, delivery: deliveryFailure)
            let currentOrigin = activeOrigin
            do {
                let result = try await http.chunks(
                    url: target, headers: scoped.merging(forwardedHeaders) { _, forwarded in forwarded },
                    method: method, timeout: timeout,
                    receivedResponse: { response in
                        evidence.record(response: response, target: target, origin: currentOrigin)
                    }
                )
                #if DEBUG
                await afterUpstreamFetchForTesting?()
                #endif
                if stopped || Task.isCancelled {
                    result.0.cancel()
                    throw CancellationError()
                }
                return result
            } catch {
                if stopped || Task.isCancelled || error is CancellationError {
                    throw CancellationError()
                }
                throw error
            }
        }
        if url == origin, !alternateOrigins.isEmpty {
            let redirectedLive = isLive ? livePlaylistURL : nil
            let cacheLookupOrigin = activeOrigin
            let activePortal = activeOrigin == origin
                ? originPortal
                : alternateOrigins.first(where: { $0.url == activeOrigin })?.portal
            let cachedRedirect: URL? = if !skipCachedRedirect, isLive, method == "GET", redirectedLive == nil {
                redirectCache?.target(for: cacheLookupOrigin)
            } else {
                nil
            }
            if !skipCachedRedirect, isLive, method == "GET", redirectedLive == nil, redirectCache != nil {
                HandoffDiagnostics.emit("IPTV_REDIRECT event=\(cachedRedirect != nil ? "hit" : "miss")")
            }
            struct Attempt {
                let portal: URL?
                let url: URL
                let isRedirectedLive: Bool
                let isCachedRedirect: Bool
            }
            var attempts: [Attempt] = []
            var seenURLs = Set<URL>()
            if let redirectedLive, redirectedLive != origin, redirectedLive != activeOrigin,
               !alternateOrigins.contains(where: { $0.url == redirectedLive }) {
                attempts.append(.init(portal: activePortal, url: redirectedLive, isRedirectedLive: true, isCachedRedirect: false))
                seenURLs.insert(redirectedLive)
            } else if let cachedRedirect {
                attempts.append(.init(portal: activePortal, url: cachedRedirect, isRedirectedLive: false, isCachedRedirect: true))
                seenURLs.insert(cachedRedirect)
            }
            if seenURLs.insert(activeOrigin).inserted {
                attempts.append(.init(portal: activePortal, url: activeOrigin, isRedirectedLive: false, isCachedRedirect: false))
            }
            if seenURLs.insert(origin).inserted {
                attempts.append(.init(portal: originPortal, url: origin, isRedirectedLive: false, isCachedRedirect: false))
            }
            for alternate in alternateOrigins where seenURLs.insert(alternate.url).inserted {
                attempts.append(.init(portal: alternate.portal, url: alternate.url, isRedirectedLive: false, isCachedRedirect: false))
            }
            var didFailOver = false
            for (index, attempt) in attempts.enumerated() {
                let isLast = index == attempts.count - 1
                let timeout: TimeInterval? = attempt.isCachedRedirect ? 4 : (isLast ? nil : failoverTimeout)
                do {
                    let result = try await fetch(attempt.url, timeout: timeout)
                    if stopped || Task.isCancelled {
                        result.0.cancel()
                        throw CancellationError()
                    }
                    if !attempt.isCachedRedirect, !attempt.isRedirectedLive {
                        if attempt.url != activeOrigin {
                            activeOrigin = attempt.url
                            livePlaylistURL = nil
                        }
                    }
                    if didFailOver, let portal = attempt.portal {
                        await portalPool?.recordSuccess(portal)
                        if stopped || Task.isCancelled {
                            result.0.cancel()
                            throw CancellationError()
                        }
                        PlozzLog.playback.info("IPTV_PORTAL event=streamFailoverSucceeded")
                        HandoffDiagnostics.emit("IPTV_PORTAL event=streamFailoverSucceeded")
                    }
                    if attempt.isCachedRedirect {
                        return OpenedUpstream(
                            stream: result.0, response: result.1,
                            redirectOrigin: cacheLookupOrigin,
                            usedCachedRedirect: true, cachedTarget: attempt.url,
                            canRecordRedirect: false
                        )
                    }
                    return OpenedUpstream(
                        stream: result.0, response: result.1,
                        redirectOrigin: attempt.isRedirectedLive ? activeOrigin : attempt.url,
                        usedCachedRedirect: false, cachedTarget: nil,
                        canRecordRedirect: isLive && method == "GET" && !attempt.isRedirectedLive
                    )
                } catch {
                    if stopped || Task.isCancelled || error is CancellationError {
                        throw CancellationError()
                    }
                    if attempt.isCachedRedirect {
                        let status = evidence.snapshot.status
                        let isAuthOrExpired = status.map { IPTVLiveRedirectCache.singleUseFailureStatuses.contains($0) } ?? false
                        let disabled = redirectCache?.recordFailure(
                            origin: cacheLookupOrigin, target: attempt.url, isAuthOrExpiredStatus: isAuthOrExpired
                        ) ?? false
                        evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
                        evidence.reset()
                        HandoffDiagnostics.emit(
                            "IPTV_REDIRECT event=fallback status=\(status.map(String.init) ?? "transport") hostDisabled=\(disabled)"
                        )
                        continue
                    }
                    if attempt.isRedirectedLive,
                       let status = evidence.snapshot.status, [401, 403, 404, 410].contains(status) {
                        evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
                        livePlaylistURL = nil
                        evidence.reset()
                        PlozzLog.playback.debug("Renewing expired IPTV live delivery")
                        continue
                    }
                    guard !isLast, !stopped, !Task.isCancelled, !(error is CancellationError),
                          IPTVPortalPool.shouldFailOver(after: error, httpStatus: evidence.snapshot.status) else {
                        throw error
                    }
                    if let portal = attempt.portal, !stopped, !Task.isCancelled {
                        await portalPool?.recordFailure(portal)
                    }
                    didFailOver = true
                    evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
                    evidence.reset()
                    PlozzLog.playback.info("IPTV_PORTAL event=streamFailoverRetrying")
                }
            }
        }
        let cachedRedirect: URL? = if !skipCachedRedirect, isLive, url == origin, method == "GET", livePlaylistURL == nil {
            redirectCache?.target(for: origin)
        } else {
            nil
        }
        if !skipCachedRedirect, isLive, url == origin, method == "GET", livePlaylistURL == nil, redirectCache != nil {
            HandoffDiagnostics.emit("IPTV_REDIRECT event=\(cachedRedirect != nil ? "hit" : "miss")")
        }
        let target = isLive && url == origin ? (livePlaylistURL ?? cachedRedirect ?? url) : url
        let usingCachedRedirect = cachedRedirect != nil && target == cachedRedirect
        do {
            let result = try await fetch(target, timeout: usingCachedRedirect ? 4 : nil)
            if stopped || Task.isCancelled {
                result.0.cancel()
                throw CancellationError()
            }
            if usingCachedRedirect {
                return OpenedUpstream(
                    stream: result.0, response: result.1,
                    redirectOrigin: origin,
                    usedCachedRedirect: true, cachedTarget: target,
                    canRecordRedirect: false
                )
            }
            return OpenedUpstream(
                stream: result.0, response: result.1,
                redirectOrigin: origin,
                usedCachedRedirect: false, cachedTarget: nil,
                canRecordRedirect: isLive && url == origin && method == "GET" && target == url
            )
        } catch {
            if stopped || Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
            if usingCachedRedirect {
                let status = evidence.snapshot.status
                let isAuthOrExpired = status.map { IPTVLiveRedirectCache.singleUseFailureStatuses.contains($0) } ?? false
                let disabled = redirectCache?.recordFailure(
                    origin: origin, target: target, isAuthOrExpiredStatus: isAuthOrExpired
                ) ?? false
                evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
                evidence.reset()
                HandoffDiagnostics.emit(
                    "IPTV_REDIRECT event=fallback status=\(status.map(String.init) ?? "transport") hostDisabled=\(disabled)"
                )
                do {
                    let fallback = try await fetch(url)
                    if stopped || Task.isCancelled {
                        fallback.0.cancel()
                        throw CancellationError()
                    }
                    return OpenedUpstream(
                        stream: fallback.0, response: fallback.1,
                        redirectOrigin: origin,
                        usedCachedRedirect: false, cachedTarget: nil,
                        canRecordRedirect: isLive && url == origin && method == "GET"
                    )
                } catch {
                    if stopped || Task.isCancelled || error is CancellationError {
                        throw CancellationError()
                    }
                    throw error
                }
            }
            guard target != url, !stopped, !Task.isCancelled, !(error is CancellationError),
                  let status = evidence.snapshot.status, [401, 403, 404, 410].contains(status) else { throw error }
            evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
            // Renew only an expired redirected session, once. A refusal from
            // the original entrypoint still follows the terminal failure path.
            livePlaylistURL = nil
            evidence.reset()
            PlozzLog.playback.debug("Renewing expired IPTV live delivery")
            let renewed = try await fetch(url)
            if stopped || Task.isCancelled {
                renewed.0.cancel()
                throw CancellationError()
            }
            return OpenedUpstream(
                stream: renewed.0, response: renewed.1,
                redirectOrigin: origin,
                usedCachedRedirect: false, cachedTarget: nil,
                canRecordRedirect: isLive && url == origin && method == "GET"
            )
        }
    }

    private static func failureHead(_ status: Int, retryAfter: TimeInterval? = nil) -> Data {
        let retry = retryAfter.flatMap {
            $0.isFinite && $0 >= 0 ? "Retry-After: \(String(format: "%.0f", ceil($0)))\r\n" : nil
        } ?? ""
        return Data("HTTP/1.1 \(status) Upstream Failure\r\n\(retry)Content-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }

    private final class IPTVPlaybackResponseEvidence: @unchecked Sendable {
        private let lock = NSLock()
        private var status: Int?
        private var format: PlaybackFailureDiagnostic.Format = .unknown
        private var request: PlaybackDeliveryEvidence.Request?
        private var delivery: PlaybackDeliveryFailure?
        private var started = ProcessInfo.processInfo.systemUptime

        var snapshot: (status: Int?, format: PlaybackFailureDiagnostic.Format) {
            lock.withLock { (status, format) }
        }

        func begin(_ request: PlaybackDeliveryEvidence.Request, delivery: PlaybackDeliveryFailure?) {
            lock.withLock {
                self.request = request
                self.delivery = delivery
                started = ProcessInfo.processInfo.systemUptime
                delivery?.recordRequest(request)
            }
        }

        private func update(_ change: (inout PlaybackDeliveryEvidence.Request) -> Void) {
            lock.withLock {
                guard var request else { return }
                change(&request)
                request.elapsedMilliseconds = min(86_400_000, max(0, Int(
                    (ProcessInfo.processInfo.systemUptime - started) * 1_000
                )))
                self.request = request
                delivery?.recordRequest(request)
            }
        }

        func record(response: HTTPURLResponse, target: URL, origin: URL) {
            lock.withLock {
                status = response.statusCode
                format = .init(mimeType: response.mimeType)
            }
            update {
                $0.status = response.statusCode
                $0.format = .init(mimeType: response.mimeType)
                $0.outcome = .receiving
                $0.redirected = response.url.map { $0 != target }
                $0.crossOrigin = response.url.map { !IPTVCredential.sameOrigin(origin, $0) }
                let length = response.expectedContentLength
                $0.expectedBytes = (0...9_007_199_254_740_991).contains(length) ? Int(length) : nil
                $0.rangeResponse = IPTVPlaybackProxy.rangeEvidence(response.value(forHTTPHeaderField: "Content-Range"))
            }
        }

        func received(_ count: Int) { update { $0.receivedBytes = min(9_007_199_254_740_991, count) } }
        func playlist(_ value: PlaybackDeliveryEvidence.Playlist) { update { $0.playlist = value } }
        func finish(outcome: PlaybackDeliveryEvidence.Outcome, receivedBytes: Int, networkCode: Int? = nil) {
            update {
                // A failed loopback write cannot undo a completely received upstream response.
                if $0.outcome != .complete { $0.outcome = outcome }
                $0.receivedBytes = min(9_007_199_254_740_991, receivedBytes)
                $0.networkCode = networkCode
            }
        }
        func detect(_ detected: PlaybackFailureDiagnostic.Format) {
            lock.withLock { format = detected }
            update { $0.format = detected }
        }
        func reset() { lock.withLock { status = nil; format = .unknown } }
    }

    nonisolated static func nonVideoBodyFormat(_ prefix: Data) -> PlaybackFailureDiagnostic.Format? {
        guard !prefix.isEmpty else { return .empty }
        let text = String(decoding: prefix.prefix(16), as: UTF8.self)
            .drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        let lower = text.lowercased()
        func tag(_ name: String) -> Bool {
            guard lower.hasPrefix(name), let next = lower.dropFirst(name.count).first else { return false }
            return next == ">" || next == "/" || next.isWhitespace
        }
        if tag("<!doctype html") || tag("<html") { return .html }
        if tag("<?xml") || tag("<mediacontainer") { return .xml }
        guard text.utf8.allSatisfy({ (32...126).contains($0) || [9, 10, 13].contains($0) }),
              let first = text.first else { return nil }
        let tail = text.dropFirst().drop(while: \.isWhitespace)
        if first == "{", tail.first == "\"" || tail.first == "}" { return .json }
        if first == "[", let next = tail.first,
           "\"{[]-".contains(next) || next.isNumber
            || ["true", "false", "null"].contains(where: { tail.hasPrefix($0) }) {
            return .json
        }
        return nil
    }

    nonisolated static func rangeEvidence(_ value: String?) -> PlaybackDeliveryEvidence.RangeResponse {
        guard let value else { return .absent }
        let fields = value.split(separator: " ")
        guard fields.count == 2, fields[0].lowercased() == "bytes" else { return .invalid }
        let parts = fields[1].split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .invalid }
        if parts[0] == "*", Int(parts[1]).map({ $0 >= 0 }) == true { return .valid }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int(bounds[0]), let end = Int(bounds[1]),
              start >= 0, end >= start else { return .invalid }
        if parts[1] != "*", Int(parts[1]).map({ $0 > end }) != true { return .invalid }
        return .valid
    }

    nonisolated static func playlistEvidence(_ text: String) -> PlaybackDeliveryEvidence.Playlist {
        var value = PlaybackDeliveryEvidence.Playlist(
            hasHeader: false, isMaster: false, targetDurationMilliseconds: nil,
            maximumSegmentMilliseconds: nil, mediaSequence: nil, segments: 0,
            hasEndList: false, hasByteRanges: false, hasMap: false, hasEncryption: false
        )
        func milliseconds(_ raw: Substring) -> Int? {
            guard let seconds = Double(raw), seconds.isFinite, (0...86_400).contains(seconds) else { return nil }
            return Int((seconds * 1_000).rounded())
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "#EXTM3U" || line == "\u{FEFF}#EXTM3U" { value.hasHeader = true }
            if line.hasPrefix("#EXT-X-STREAM-INF:") { value.isMaster = true }
            if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                value.targetDurationMilliseconds = milliseconds(line.dropFirst(22))
            }
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:"),
               let sequence = Int(line.dropFirst(22)), (0...9_007_199_254_740_991).contains(sequence) {
                value.mediaSequence = sequence
            }
            if line.hasPrefix("#EXTINF:") {
                value.segments = min(1_000_000, value.segments + 1)
                if let duration = milliseconds(line.dropFirst(8).split(separator: ",").first ?? "") {
                    value.maximumSegmentMilliseconds = max(value.maximumSegmentMilliseconds ?? 0, duration)
                }
            }
            if line == "#EXT-X-ENDLIST" { value.hasEndList = true }
            if line.hasPrefix("#EXT-X-BYTERANGE:") { value.hasByteRanges = true }
            if line.hasPrefix("#EXT-X-MAP:") { value.hasMap = true }
            if line.hasPrefix("#EXT-X-KEY:") {
                // Quoted URI text is not an encryption-method attribute.
                let method = line.dropFirst(11).split(separator: "\"", omittingEmptySubsequences: false)
                    .enumerated().filter { $0.offset.isMultiple(of: 2) }
                    .flatMap { $0.element.split(separator: ",") }
                    .first { $0.hasPrefix("METHOD=") }?.dropFirst(7)
                if let method, !method.isEmpty, method != "NONE" { value.hasEncryption = true }
            }
        }
        return value
    }

    func rewrite(_ manifest: String, baseURL: URL) throws -> String {
        let expression = Self.uriAttributeRegex
        let trimmedStart = manifest.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        let normalized = trimmedStart.utf8.starts(with: "#EXTM3U".utf8)
            ? String(trimmedStart)
            : (manifest.hasPrefix("\u{FEFF}") ? String(manifest.dropFirst()) : manifest)
        return try normalized.components(separatedBy: .newlines).map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { return line }
            if !trimmed.hasPrefix("#") {
                guard let url = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else {
                    throw IPTVError.malformed
                }
                return try address(for: url).absoluteString
            }
            var result = trimmed == "#EXTM3U" ? trimmed : line
            for match in expression.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let range = Range(match.range(at: 1), in: result),
                      let url = URL(string: String(result[range]), relativeTo: baseURL)?.absoluteURL else {
                    throw IPTVError.malformed
                }
                result.replaceSubrange(range, with: try address(for: url).absoluteString)
            }
            return result
        }.joined(separator: "\n")
    }

    private func responseHead(_ response: HTTPURLResponse, chunked: Bool) -> Data {
        var fields = ["HTTP/1.1 \(response.statusCode) OK", "Connection: close"]
        for name in ["Content-Type", "Content-Range", "Accept-Ranges"] {
            if let value = response.value(forHTTPHeaderField: name),
               !value.contains("\r"), !value.contains("\n") { fields.append(name + ": " + value) }
        }
        if chunked { fields.append("Transfer-Encoding: chunked") }
        else if response.expectedContentLength >= 0 { fields.append("Content-Length: \(response.expectedContentLength)") }
        return Data((fields.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private nonisolated static func receive(_ connection: NWConnection, maximum: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: max(1, maximum)) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: data ?? Data()) }
            }
        }
    }

    private nonisolated static func send(_ connection: NWConnection, data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    private nonisolated static func sendChunk(_ connection: NWConnection, data: Data) async throws {
        var output = Data((String(data.count, radix: 16) + "\r\n").utf8)
        output.append(data)
        output.append(Data("\r\n".utf8))
        try await send(connection, data: output)
    }
}

private final class IPTVListenerReady: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16, Error>?
    private var result: Result<UInt16, Error>?

    func install(_ continuation: CheckedContinuation<UInt16, Error>) {
        let completed: Result<UInt16, Error>? = lock.withLock {
            if let result { return result }
            self.continuation = continuation
            return nil
        }
        if let completed { continuation.resume(with: completed) }
    }

    func finish(_ result: Result<UInt16, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let callback = continuation
        continuation = nil
        lock.unlock()
        callback?.resume(with: result)
    }
}
