import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import Network

/// AVFoundation forwards custom headers to every HLS host. The loopback proxy limits upstream
/// credentials to the original stream origin.
actor IPTVPlaybackProxy {
    private static let formatProbeMaxBytes = 1_024
    /// AetherEngine needs 377 bytes for aligned TS sync markers or 389 for M2TS in the first
    /// chunk to avoid a larger probe.
    private static let minimumTransportPrefixBytes = 389
    private static let handoffTTLSeconds: TimeInterval = 5
    private static let renditionHandoffTTLSeconds: TimeInterval = 1
    private static let redirectedEdgeRetryStatuses: Set<Int> = [401, 403, 404, 407, 410]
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
    private let listener: NWListener
    private let origin: URL
    private let originPortal: URL?
    private let alternateOrigins: [IPTVStreamDelivery.AlternateOrigin]
    private let portalPool: IPTVPortalPool?
    private var activeOrigin: URL
    private let headers: [String: String]
    private let formatHint: MediaFormatHint
    private let http: IPTVHTTP
    private let ownsHTTP: Bool
    private let isLive: Bool
    private let uptime: @Sendable () -> TimeInterval
    private let diagnostic: PlaybackFailureAttempt?
    private let key = SymmetricKey(size: .bits256)
    /// AVPlayer stops following a live playlist if a segment's loopback URL changes across
    /// refreshes for the same media sequence.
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
    private var resolvedFileURL: URL?
    private var cachedManifestHandoff: (data: Data, expiresAt: TimeInterval)?
    private var probedRendition: (url: URL, data: Data, expiresAt: TimeInterval)?
    private var cachedFailureHandoff: (status: Int, expiresAt: TimeInterval)?
    private var heldStreamHandoff: HeldStreamHandoff?
    private var preconnectTask: Task<Void, Never>?
    nonisolated let openRequests = IPTVOpenRequests()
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
        let (stream, response, _) = try await openUpstream(
            url: url, forwardedHeaders: [:], method: method, evidence: IPTVPlaybackResponseEvidence()
        )
        stream.cancel()
        return response
    }
    #endif

    init(
        origin: URL, headers: [String: String], formatHint: MediaFormatHint = .init(),
        configuration: URLSessionConfiguration? = nil,
        sharedHTTP: IPTVHTTP? = nil,
        originPortal: URL? = nil,
        alternateOrigins: [IPTVStreamDelivery.AlternateOrigin] = [],
        portalPool: IPTVPortalPool? = nil,
        sensitiveValues: [String] = [], content: PlaybackFailureDiagnostic.Content = .live,
        diagnostics: PlaybackFailureDiagnostics = .shared,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) throws {
        self.origin = origin
        self.originPortal = originPortal
        self.alternateOrigins = alternateOrigins
        self.portalPool = portalPool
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
        resolvedFileURL = nil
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
        let completion = Task { [openRequests] in
            await pendingPreconnect?.value
            for task in pending { await task.value }
            await openRequests.waitUntilEnded()
        }
        shutdown = completion
        await completion.value
        discardHandoffs()
    }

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
                let facts = Self.playlistEvidence(text)
                evidence.playlist(facts)
                diagnosticStage = .manifest
                let rewritten = try rewrite(text, baseURL: response.url ?? activeOrigin)
                try Task.checkCancellation()
                if hasManifestHeader { livePlaylistURL = response.url }
                let data = Data(rewritten.utf8)
                evidence.finish(outcome: .complete, receivedBytes: receivedBytes)
                diagnosticStage = nil
                guard !stopped else { return }
                deliveryFailure?.rememberLivePlaylist(data, facts: facts, for: .seconds(Self.handoffTTLSeconds))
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
        probedRendition = nil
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

    nonisolated static func hasManifestHeader(_ prefix: Data) -> Bool {
        let text = String(decoding: prefix.prefix(256), as: UTF8.self)
            .drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        return text.utf8.starts(with: "#EXTM3U".utf8)
    }

    nonisolated static func isManifest(_ response: HTTPURLResponse, prefix: Data) -> Bool {
        let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        return contentType.contains("mpegurl") || hasManifestHeader(prefix)
    }

    private static func looksLikeTransportStreamStart(_ prefix: Data) -> Bool {
        guard !prefix.isEmpty else { return false }
        if prefix[prefix.startIndex] == 0x47 { return true }
        if prefix.count > 4, prefix[prefix.index(prefix.startIndex, offsetBy: 4)] == 0x47 { return true }
        return false
    }

    nonisolated static func hasTransportStreamSync(_ prefix: Data) -> Bool {
        let bytes = [UInt8](prefix.prefix(512))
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
            var manifestHandoff: Data?
            if canSharePreconnect, let cached = cachedManifestHandoff {
                if uptime() < cached.expiresAt {
                    if !isFormatProbe { cachedManifestHandoff = nil }
                    manifestHandoff = cached.data
                } else {
                    cachedManifestHandoff = nil
                }
            }
            if let cached = probedRendition {
                if uptime() >= cached.expiresAt {
                    probedRendition = nil
                } else if cached.url == url, request[0] == "GET", outgoing.isEmpty, !isFormatProbe {
                    manifestHandoff = cached.data
                    probedRendition = nil
                }
            }
            if let data = manifestHandoff {
                try await Self.send(connection, data: Data(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n".utf8
                ))
                sentResponse = true
                try await Self.send(connection, data: data)
                return
            }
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
                    let facts = Self.playlistEvidence(text)
                    activeEvidence.playlist(facts)
                    diagnosticStage = .manifest
                    let rewritten = try rewrite(text, baseURL: response.url ?? url)
                    try Task.checkCancellation()
                    if isLive, url == origin, hasManifestHeader {
                        // Reopening the Xtream entrypoint can assign new
                        // session URLs to the same HLS media sequence.
                        // Refresh the resolved delivery URL instead.
                        livePlaylistURL = response.url
                    }
                    let data = Data(rewritten.utf8)
                    if isLiveRootGet, startsAtByteZero, response.statusCode == 200, !stopped {
                        deliveryFailure?.rememberLivePlaylist(data, facts: facts, for: .seconds(Self.handoffTTLSeconds))
                    }
                    activeEvidence.finish(outcome: .complete, receivedBytes: receivedBytes)
                    diagnosticStage = nil
                    if isLiveRootGet, isFormatProbe, startsAtByteZero, !stopped {
                        cachedManifestHandoff = (data, uptime() + Self.handoffTTLSeconds)
                    } else if isLive, !isLiveRoot, isFormatProbe, outgoing.isEmpty, !stopped,
                              response.statusCode == 200, response.value(forHTTPHeaderField: "Content-Range") == nil,
                              facts.hasHeader, !facts.isMaster, facts.segments > 0,
                              !facts.hasMap, !facts.hasEncryption, !facts.hasEndList,
                              data.count <= PlaybackDeliveryFailure.maximumLivePlaylistProbeBytes {
                        probedRendition = (url, data, uptime() + Self.renditionHandoffTTLSeconds)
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
                        while prefix.count < Self.minimumTransportPrefixBytes,
                              !Self.hasTransportStreamSync(prefix),
                              let chunk = try await stream.nextChunk() {
                            try Task.checkCancellation()
                            prefix.append(chunk)
                            receivedBytes += chunk.count
                        }
                    }
                    let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
                    let length = response.expectedContentLength
                    let fixedLength = isLive && !isLiveRoot && (encoding == nil || encoding == "identity")
                        && response.value(forHTTPHeaderField: "Transfer-Encoding") == nil
                        && length > 0 && length >= prefix.count
                        && response.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) == length
                    diagnosticStage = nil
                    try await Self.send(connection, data: responseHead(response, chunked: !fixedLength))
                    sentResponse = true
                    diagnosticStage = .body
                    if !prefix.isEmpty {
                        activeEvidence.received(receivedBytes)
                        try Task.checkCancellation()
                        diagnosticStage = nil
                        try await Self.sendBody(connection, data: prefix, chunked: !fixedLength)
                        diagnosticStage = .body
                    }
                    while let chunk = try await stream.nextChunk() {
                        receivedBytes += chunk.count
                        guard !fixedLength || receivedBytes <= length else { throw AppError.invalidResponse }
                        activeEvidence.received(receivedBytes)
                        try Task.checkCancellation()
                        diagnosticStage = nil
                        try await Self.sendBody(connection, data: chunk, chunked: !fixedLength)
                        diagnosticStage = .body
                    }
                    guard !fixedLength || receivedBytes == length else { throw AppError.invalidResponse }
                    activeEvidence.finish(outcome: .complete, receivedBytes: receivedBytes)
                    diagnosticStage = nil
                    if !fixedLength { try await Self.send(connection, data: Data("0\r\n\r\n".utf8)) }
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
                var expiresAt: TimeInterval? = status == 503
                    ? uptime() + 5
                    : retryAfter.map { uptime() + $0 }.flatMap { $0.isFinite ? $0 : nil }
                if let previous = refusal, [429, 509].contains(status) {
                    if let previousExpiry = previous.expiresAt {
                        expiresAt = expiresAt.map { max(previousExpiry, $0) } ?? previousExpiry
                    } else {
                        expiresAt = nil
                    }
                }
                refusal = (status, expiresAt)
            }
        }
        return true
    }

    nonisolated static func isFiniteLiveMediaResponse(_ response: HTTPURLResponse, prefix: Data) -> Bool {
        guard !isManifest(response, prefix: prefix) else { return false }
        return response.expectedContentLength >= 0
    }

    nonisolated static func manifestHasEndList(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == "#EXT-X-ENDLIST"
        }
    }

    private struct PendingPortalPromotion: Sendable {
        let newActiveOrigin: URL?
        let portalToRecordSuccess: URL?
    }

    private func applyPortalPromotion(_ promotion: PendingPortalPromotion?) async throws {
        guard let promotion else { return }
        guard !stopped, !Task.isCancelled else { throw CancellationError() }
        if let newActiveOrigin = promotion.newActiveOrigin, newActiveOrigin != activeOrigin {
            activeOrigin = newActiveOrigin
            livePlaylistURL = nil
            resolvedFileURL = nil
        }
        if let portal = promotion.portalToRecordSuccess {
            await portalPool?.recordSuccess(portal)
            guard !stopped, !Task.isCancelled else { throw CancellationError() }
            PlozzLog.playback.info("IPTV_PORTAL event=streamFailoverSucceeded")
            HandoffDiagnostics.emit("IPTV_PORTAL event=streamFailoverSucceeded")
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
        diagnosticStage = .response
        let (stream, response, pendingPromotion) = try await openUpstream(
            url: url,
            forwardedHeaders: forwardedHeaders,
            method: method,
            evidence: evidence
        )
        var keepStream = false
        defer { if !keepStream { stream.cancel() } }
        if method == "HEAD" {
            try await applyPortalPromotion(pendingPromotion)
            keepStream = true
            return (stream, response, Data())
        }
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        diagnosticStage = .body
        var prefix = Data()
        try await withTaskCancellationHandler {
            while prefix.count < 16, let chunk = try await stream.nextChunk() {
                if prefix.isEmpty { evidence.firstByte() }
                prefix.append(chunk)
                receivedBytes += chunk.count
                try Task.checkCancellation()
            }
        } onCancel: {
            stream.cancel()
        }
        evidence.received(receivedBytes)
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        if shouldValidateBody,
           response.statusCode != 206,
           response.value(forHTTPHeaderField: "Content-Range") == nil,
           let format = Self.nonVideoBodyFormat(prefix) {
            receivedBytes = min(receivedBytes, 16)
            evidence.received(receivedBytes)
            evidence.detect(format)
            rejectedBody = true
            throw AppError.invalidResponse
        }
        try await applyPortalPromotion(pendingPromotion)
        if !isLive, method == "GET", url == origin, (200...299).contains(response.statusCode),
           let delivered = response.url, delivered != url, delivered != activeOrigin,
           !contentIsManifest(response, prefix: prefix) {
            resolvedFileURL = delivered
        }
        keepStream = true
        return (stream, response, prefix)
    }

    private func contentIsManifest(_ response: HTTPURLResponse, prefix: Data) -> Bool {
        (response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("mpegurl") ?? false)
            || Self.hasManifestHeader(prefix)
    }

    private func openUpstream(
        url: URL, forwardedHeaders: [String: String], method: String,
        evidence: IPTVPlaybackResponseEvidence
    ) async throws -> (IPTVHTTPChunkStream, HTTPURLResponse, PendingPortalPromotion?) {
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
            if isLive, url == origin, method == "GET" { deliveryFailure?.discardLivePlaylist() }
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
                    method: method, timeout: timeout, counted: openRequests,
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
        func fetchResolvingEdge407(
            _ target: URL, timeout: TimeInterval? = nil, allowRedirected407Retry: Bool
        ) async throws -> (IPTVHTTPChunkStream, HTTPURLResponse) {
            do {
                return try await fetch(target, timeout: timeout)
            } catch {
                let snapshot = evidence.snapshot
                guard allowRedirected407Retry, !stopped, !Task.isCancelled, !(error is CancellationError),
                      snapshot.redirected, snapshot.status == 407 else {
                    throw error
                }
                evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
                evidence.reset()
                PlozzLog.playback.debug("Retrying IPTV live redirect after edge HTTP 407")
                return try await fetch(target, timeout: timeout)
            }
        }
        if url == origin, !alternateOrigins.isEmpty {
            let redirectedEdge = isLive ? livePlaylistURL : resolvedFileURL
            let activePortal = activeOrigin == origin
                ? originPortal
                : alternateOrigins.first(where: { $0.url == activeOrigin })?.portal
            struct Attempt {
                let portal: URL?
                let url: URL
                let isRedirectedEdge: Bool
            }
            var attempts: [Attempt] = []
            var seenURLs = Set<URL>()
            if let redirectedEdge, redirectedEdge != origin, redirectedEdge != activeOrigin,
               !alternateOrigins.contains(where: { $0.url == redirectedEdge }) {
                attempts.append(.init(portal: activePortal, url: redirectedEdge, isRedirectedEdge: true))
                seenURLs.insert(redirectedEdge)
            }
            if seenURLs.insert(activeOrigin).inserted {
                attempts.append(.init(portal: activePortal, url: activeOrigin, isRedirectedEdge: false))
            }
            if seenURLs.insert(origin).inserted {
                attempts.append(.init(portal: originPortal, url: origin, isRedirectedEdge: false))
            }
            for alternate in alternateOrigins where seenURLs.insert(alternate.url).inserted {
                attempts.append(.init(portal: alternate.portal, url: alternate.url, isRedirectedEdge: false))
            }
            var didFailOver = false
            for (index, attempt) in attempts.enumerated() {
                let isLast = index == attempts.count - 1
                let timeout: TimeInterval? = isLast ? nil : failoverTimeout
                do {
                    let result = try await fetchResolvingEdge407(
                        attempt.url, timeout: timeout,
                        allowRedirected407Retry: isLive && !attempt.isRedirectedEdge
                    )
                    if stopped || Task.isCancelled {
                        result.0.cancel()
                        throw CancellationError()
                    }
                    let newOrigin = (!attempt.isRedirectedEdge && attempt.url != activeOrigin) ? attempt.url : nil
                    let portalSuccess = didFailOver ? attempt.portal : nil
                    let promotion = (newOrigin != nil || portalSuccess != nil)
                        ? PendingPortalPromotion(newActiveOrigin: newOrigin, portalToRecordSuccess: portalSuccess)
                        : nil
                    return (result.0, result.1, promotion)
                } catch {
                    if stopped || Task.isCancelled || error is CancellationError {
                        throw CancellationError()
                    }
                    if attempt.isRedirectedEdge {
                        let status = evidence.snapshot.status
                        let isExpired = status.map {
                            Self.redirectedEdgeRetryStatuses.contains($0)
                                || (!isLive && $0 >= 500 && $0 != 503 && $0 != 509)
                        } ?? true
                        if isExpired {
                            evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
                            livePlaylistURL = nil
                            resolvedFileURL = nil
                            evidence.reset()
                            PlozzLog.playback.debug("Renewing expired IPTV delivery")
                            continue
                        }
                        throw error
                    }
                    guard !isLast, !stopped, !Task.isCancelled, !(error is CancellationError),
                          IPTVPortalPool.shouldFailOver(after: error, httpStatus: evidence.snapshot.status) else {
                        throw error
                    }
                    if let portal = attempt.portal, !stopped, !Task.isCancelled {
                        await portalPool?.recordFailure(portal)
                    }
                    if stopped || Task.isCancelled {
                        throw CancellationError()
                    }
                    didFailOver = true
                    evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
                    evidence.reset()
                    PlozzLog.playback.info("IPTV_PORTAL event=streamFailoverRetrying")
                }
            }
        }
        let target = url == origin ? (isLive ? livePlaylistURL : resolvedFileURL) ?? url : url
        do {
            let result = try await fetchResolvingEdge407(
                target,
                allowRedirected407Retry: isLive && target == url
            )
            if stopped || Task.isCancelled {
                result.0.cancel()
                throw CancellationError()
            }
            return (result.0, result.1, nil)
        } catch {
            if stopped || Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
            let status = evidence.snapshot.status
            let isExpired = status.map {
                Self.redirectedEdgeRetryStatuses.contains($0) || (!isLive && $0 >= 500 && $0 != 503 && $0 != 509)
            } ?? !isLive
            guard target != url, !stopped, !Task.isCancelled, !(error is CancellationError), isExpired else { throw error }
            evidence.finish(outcome: .upstreamFailure, receivedBytes: 0)
            livePlaylistURL = nil
            resolvedFileURL = nil
            evidence.reset()
            PlozzLog.playback.debug("Renewing expired IPTV live delivery")
            let renewed = try await fetchResolvingEdge407(url, allowRedirected407Retry: isLive && status != 407)
            if stopped || Task.isCancelled {
                renewed.0.cancel()
                throw CancellationError()
            }
            return (renewed.0, renewed.1, nil)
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
        private var redirected = false
        private var request: PlaybackDeliveryEvidence.Request?
        private var delivery: PlaybackDeliveryFailure?
        private var started = ProcessInfo.processInfo.systemUptime

        var snapshot: (status: Int?, format: PlaybackFailureDiagnostic.Format, redirected: Bool) {
            lock.withLock { (status, format, redirected) }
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
            let didRedirect = response.url.map { $0 != target } ?? false
            lock.withLock {
                status = response.statusCode
                format = .init(mimeType: response.mimeType)
                redirected = didRedirect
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

        func firstByte() {
            update {
                guard $0.firstByteMilliseconds == nil else { return }
                $0.firstByteMilliseconds = min(86_400_000, max(0, Int(
                    (ProcessInfo.processInfo.systemUptime - started) * 1_000
                )))
            }
        }
        func received(_ count: Int) { update { $0.receivedBytes = min(9_007_199_254_740_991, count) } }
        func playlist(_ value: PlaybackDeliveryEvidence.Playlist) { update { $0.playlist = value } }
        func finish(outcome: PlaybackDeliveryEvidence.Outcome, receivedBytes: Int, networkCode: Int? = nil) {
            update {
                if $0.outcome != .complete { $0.outcome = outcome }
                $0.receivedBytes = min(9_007_199_254_740_991, receivedBytes)
                $0.networkCode = networkCode
            }
        }
        func detect(_ detected: PlaybackFailureDiagnostic.Format) {
            lock.withLock { format = detected }
            update { $0.format = detected }
        }
        func reset() { lock.withLock { status = nil; format = .unknown; redirected = false } }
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

    private nonisolated static func sendBody(_ connection: NWConnection, data: Data, chunked: Bool) async throws {
        guard chunked else { return try await send(connection, data: data) }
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
