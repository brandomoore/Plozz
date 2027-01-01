import CoreModels
import CoreNetworking
import Foundation
import os

actor IPTVGuideTransfer {
    static let emptyGuideAnswerLifetime: TimeInterval = 6 * 3_600
    static let maximumEmptyGuideAnswers = 100_000
    static let extraGuideRetryDelay: TimeInterval = 600
    static let guideBackoffStateKey = "guide-backoff-v1"
    static let firstGuideBackoff: TimeInterval = 300
    static let maximumGuideBackoff: TimeInterval = 3_600

    private struct SavedGuideBackoff: Codable {
        let deadline: TimeInterval
        let failures: Int
        let status: Int
        let grantedDelay: TimeInterval
    }

    private final class GuideRefreshState {
        weak var scope: ServerLiveTVGuideRefreshScope?
        var missingURLs = Set<URL>()
        var rejectedURLs: [URL: LiveTVSourceImportError] = [:]

        init(scope: ServerLiveTVGuideRefreshScope) { self.scope = scope }
    }

    private nonisolated let credential: IPTVCredential
    private nonisolated let http: IPTVHTTP
    private nonisolated let session: IPTVAccountSession
    private nonisolated let catalogReader: IPTVCatalogReader
    private nonisolated let storageLifecycle: ApplicationStorageLifecycle
    private nonisolated let isBackgroundVODRefresh: @Sendable () async -> Bool
    private nonisolated let writePersistedBackoff: @Sendable (String?) async -> Void
    private nonisolated let lookupChannel: @Sendable (String) async throws -> IPTVRecord
    private nonisolated let closedState = OSAllocatedUnfairLock(initialState: false)

    private var cachedGuide: (url: URL, data: Data, expires: Date)?
    private var guideCacheExpiry: Task<Void, Never>?
    private var guideCacheGeneration = UUID()
    private var batchGuideUnavailable = false
    private var emptyGuideAnswers: [String: Date] = [:]
    private var guideBackoff: (until: Date, failures: Int, error: any Error)?
    private var extraGuideFailures: [URL: (until: Date, error: any Error)] = [:]
    private var didReadGuideBackoff = false
    private var guideRefreshes: [ObjectIdentifier: GuideRefreshState] = [:]
    private var isClosed = false

    var cachedGuideByteCount: Int { cachedGuide?.data.count ?? 0 }

    init(
        credential: IPTVCredential,
        http: IPTVHTTP,
        session: IPTVAccountSession,
        catalogReader: IPTVCatalogReader,
        storageLifecycle: ApplicationStorageLifecycle,
        isBackgroundVODRefresh: @escaping @Sendable () async -> Bool,
        writePersistedBackoff: @escaping @Sendable (String?) async -> Void,
        lookupChannel: @escaping @Sendable (String) async throws -> IPTVRecord
    ) {
        self.credential = credential
        self.http = http
        self.session = session
        self.catalogReader = catalogReader
        self.storageLifecycle = storageLifecycle
        self.isBackgroundVODRefresh = isBackgroundVODRefresh
        self.writePersistedBackoff = writePersistedBackoff
        self.lookupChannel = lookupChannel
    }

    private nonisolated func isClosedSnapshot() -> Bool {
        closedState.withLock { $0 }
    }

    func hasEmptyGuideAnswer(_ channelID: String) -> Bool {
        guard let expires = emptyGuideAnswers[channelID] else { return false }
        if expires > Date() { return true }
        emptyGuideAnswers[channelID] = nil
        return false
    }

    func rememberEmptyGuideAnswer(_ channelID: String) {
        let now = Date()
        if emptyGuideAnswers.count >= Self.maximumEmptyGuideAnswers {
            emptyGuideAnswers = emptyGuideAnswers.filter { $0.value > now }
            if emptyGuideAnswers.count >= Self.maximumEmptyGuideAnswers { emptyGuideAnswers.removeAll() }
        }
        emptyGuideAnswers[channelID] = now.addingTimeInterval(Self.emptyGuideAnswerLifetime)
    }

    static func guideBackoffDelay(
        after error: any Error, failures: Int, retryAfter: TimeInterval? = nil
    ) -> TimeInterval? {
        let stated: TimeInterval?
        switch error {
        case AppError.rateLimited(let delay): stated = delay ?? retryAfter
        case IPTVError.httpStatus(let status) where [502, 503, 504].contains(status): stated = retryAfter
        default: return nil
        }
        let own = min(maximumGuideBackoff, firstGuideBackoff * pow(2, Double(min(max(failures, 1), 8) - 1)))
        guard let stated, stated.isFinite, stated > 0 else { return own }
        return max(own, min(stated, 86_400))
    }

    static func guideRetryDelay(after error: any Error, attempt: Int, retryAfter: TimeInterval?) -> TimeInterval? {
        guard (0..<2).contains(attempt) else { return nil }
        let transient: Bool
        switch error {
        case AppError.rateLimited: transient = true
        case IPTVError.httpStatus(let status): transient = [408, 500, 502, 503, 504].contains(status)
        default:
            let error = error as NSError
            transient = error.domain == NSURLErrorDomain
                && [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost].contains(error.code)
        }
        guard transient else { return nil }
        if let retryAfter {
            guard retryAfter.isFinite, retryAfter <= 10 else { return nil }
            return max(1, retryAfter)
        }
        return Double(1 << attempt)
    }

    private func restoreGuideBackoffOnce() async {
        guard !didReadGuideBackoff else { return }
        didReadGuideBackoff = true
        do {
            guard let raw = try catalogReader.withReadOnlyCatalog(returnNilIfClosed: true, {
                try $0.state(Self.guideBackoffStateKey)
            }) ?? nil else { return }
            let saved = try JSONDecoder().decode(SavedGuideBackoff.self, from: Data(raw.utf8))
            guard saved.deadline.isFinite, saved.failures > 0, saved.failures < Int.max,
                  saved.grantedDelay.isFinite, saved.grantedDelay > 0, saved.grantedDelay <= 86_400,
                  saved.deadline - Date().timeIntervalSince1970 <= saved.grantedDelay,
                  [429, 502, 503, 504].contains(saved.status) else {
                await writePersistedBackoff(nil)
                return
            }
            let error: any Error = saved.status == 429
                ? AppError.rateLimited(retryAfter: nil) : IPTVError.httpStatus(saved.status)
            guideBackoff = (Date(timeIntervalSince1970: saved.deadline), saved.failures, error)
        } catch {
            await writePersistedBackoff(nil)
        }
    }

    private func saveGuideBackoff(grantedDelay: TimeInterval) async {
        guard let backoff = guideBackoff else { return }
        let status: Int
        switch backoff.error {
        case AppError.rateLimited: status = 429
        case IPTVError.httpStatus(let code): status = code
        default: return
        }
        let saved = SavedGuideBackoff(
            deadline: backoff.until.timeIntervalSince1970, failures: backoff.failures,
            status: status, grantedDelay: grantedDelay
        )
        if let data = try? JSONEncoder().encode(saved), let raw = String(data: data, encoding: .utf8) {
            await writePersistedBackoff(raw)
        }
    }

    private func checkGuideBackoff() async throws {
        await restoreGuideBackoffOnce()
        guard let backoff = guideBackoff else { return }
        guard backoff.until > Date() else { return }
        IPTVGuideDiagnostics.request?.reuseGuideFailure()
        throw backoff.error
    }

    private func noteGuideOutcome(_ error: (any Error)?, retryAfter: TimeInterval? = nil) async {
        guard let error else {
            if guideBackoff != nil { await writePersistedBackoff(nil) }
            guideBackoff = nil
            return
        }
        let failures = min(guideBackoff?.failures ?? 0, Int.max - 2) + 1
        guard let delay = Self.guideBackoffDelay(after: error, failures: failures, retryAfter: retryAfter) else { return }
        guideBackoff = (Date().addingTimeInterval(delay), failures, error)
        await saveGuideBackoff(grantedDelay: delay)
        PlozzLog.networking.info("IPTV_GUIDE event=backoff failures=\(failures) seconds=\(Int(delay))")
    }

    func guide(
        channelID: String, from: Date, to: Date, fillingSavedGuide: Bool = false
    ) async throws -> [ServerLiveTVProgramme] {
        guard credential.mode == .xtream else { return [] }
        let channel = try await lookupChannel(channelID)
        guard let nativeID = channel.streamID else { throw AppError.notFound }
        try await checkGuideBackoff()
        let isBG = fillingSavedGuide ? await isBackgroundVODRefresh() : false
        let admission = try await session.acquireRefreshWork(
            .guide, fillingSavedGuide: fillingSavedGuide, isBackgroundVODRefresh: isBG
        )
        let data: IPTVObject
        let responseMetadata = IPTVHTTP.ResponseMetadata()
        do {
            data = try await session.withPortalFailover { portal in
                try await self.session.object(url: try self.session.endpoint(action: "get_simple_data_table", extra: [
                    URLQueryItem(name: "stream_id", value: nativeID)
                ], portal: portal), receivedResponse: { responseMetadata.received($0) })
            }
        } catch {
            await session.releaseRefreshWork(admission)
            if !Task.isCancelled { await noteGuideOutcome(error, retryAfter: responseMetadata.retryAfter(for: error)) }
            throw error
        }
        await session.releaseRefreshWork(admission)
        guard !isClosed else { throw CancellationError() }
        if data.object("user_info").integer("auth") == 0 || data.integer("auth") == 0 {
            throw IPTVError.authentication
        }
        guard case .array(let listings) = data["epg_listings"] else { throw IPTVError.malformed }
        await noteGuideOutcome(nil)
        if listings.isEmpty { rememberEmptyGuideAnswer(channelID) }
        return listings.compactMap {
            IPTVMapping.programme($0.object, channelID: channelID, from: from, to: to)
        }
    }

    func shortEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult {
        let start = ContinuousClock.now
        let status = ProbeStatusBox()
        func elapsed() -> Int {
            let parts = (ContinuousClock.now - start).components
            return Int(parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
        }
        do {
            guard credential.mode == .xtream, let nativeID = try await lookupChannel(channelID).streamID else {
                return LiveTVEPGProbeResult(channelID: channelID, outcome: .unsupported)
            }
            let data = try await session.object(url: session.endpoint(action: "get_short_epg", extra: [
                URLQueryItem(name: "stream_id", value: nativeID), URLQueryItem(name: "limit", value: String(limit))
            ]), receivedResponse: { status.set($0.statusCode / 100) })
            let listings = data.array("epg_listings")
            let epgID = listings.lazy.compactMap { $0.object.text("epg_id") ?? $0.object.text("channel_id") }.first
            return LiveTVEPGProbeResult(
                channelID: channelID, outcome: .answered, listingCount: listings.count, epgID: epgID,
                statusClass: status.value, elapsedMilliseconds: elapsed()
            )
        } catch {
            return LiveTVEPGProbeResult(
                channelID: channelID, outcome: .failed, statusClass: status.value, elapsedMilliseconds: elapsed()
            )
        }
    }

    private func currentGuideRefresh() -> GuideRefreshState? {
        guideRefreshes = guideRefreshes.filter { $0.value.scope != nil }
        guard let scope = ServerLiveTVGuideRefreshScope.current else { return nil }
        let key = ObjectIdentifier(scope)
        let state = guideRefreshes[key] ?? GuideRefreshState(scope: scope)
        guideRefreshes[key] = state
        return state
    }

    func guideData(from url: URL, isExtra: Bool = false) async throws -> Data {
        try await guideDocument(from: url, retainsRawResponse: true, isExtra: isExtra).data
    }

    func guideDocument(
        from url: URL, retainsRawResponse: Bool = false, isExtra: Bool = false
    ) async throws -> XMLTVDownloadedDocument {
        let response = try await guideResponse(from: url, retainsRawResponse: retainsRawResponse, isExtra: isExtra)
        guard case .document(let document) = response else { throw IPTVError.malformed }
        return document
    }

    func guideResponse(
        from url: URL, previous: XMLTVGuideCacheMetadata? = nil, retainsRawResponse: Bool = false, isExtra: Bool = false
    ) async throws -> XMLTVGuideResponse {
        try Task.checkCancellation()
        try storageLifecycle.checkAccess()
        guard !isClosed else { throw CancellationError() }
        let refresh = currentGuideRefresh()
        if refresh?.missingURLs.contains(url) == true {
            IPTVGuideDiagnostics.request?.reuseGuideFailure()
            throw AppError.notFound
        }
        if let failure = refresh?.rejectedURLs[url] {
            IPTVGuideDiagnostics.request?.reuseGuideFailure()
            throw failure
        }
        if isExtra {
            if let failure = extraGuideFailures[url] {
                if failure.until > Date() { throw failure.error }
                extraGuideFailures[url] = nil
            }
        } else {
            try await checkGuideBackoff()
        }
        let responseMetadata = IPTVHTTP.ResponseMetadata()
        do {
            let response = try await retriedGuideResponse(
                from: url, previous: previous, retainsRawResponse: retainsRawResponse, refresh: refresh,
                responseMetadata: responseMetadata
            )
            if isExtra { extraGuideFailures[url] = nil } else { await noteGuideOutcome(nil) }
            return response
        } catch {
            if isExtra {
                if !Task.isCancelled {
                    extraGuideFailures[url] = (Date().addingTimeInterval(Self.extraGuideRetryDelay), error)
                }
                throw error
            }
            switch error {
            case AppError.notFound, IPTVError.unsupported:
                if credential.mode == .xtream, credential.explicitGuideURLs.isEmpty,
                   url == (try? session.xtreamGuideURL()) { batchGuideUnavailable = true }
            default: break
            }
            if !Task.isCancelled { await noteGuideOutcome(error, retryAfter: responseMetadata.retryAfter(for: error)) }
            throw error
        }
    }

    private func retriedGuideResponse(
        from url: URL, previous: XMLTVGuideCacheMetadata?, retainsRawResponse: Bool, refresh: GuideRefreshState?,
        responseMetadata: IPTVHTTP.ResponseMetadata
    ) async throws -> XMLTVGuideResponse {
        do {
            var attempt = 0
            var validators = previous
            var usedOrdinaryFallback = false
            while true {
                let attemptValidators = validators
                let responsePolicy = OSAllocatedUnfairLock<(retryAfter: TimeInterval?, fallbackStatus: Int?)>(
                    initialState: (nil, nil)
                )
                do {
                    return try await downloadGuideData(
                        from: url, previous: attemptValidators, retainsRawResponse: retainsRawResponse
                    ) { response in
                        responseMetadata.received(response)
                        let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
                        let canFallBack = attemptValidators?.hasValidator == true
                            && attemptValidators?.permitsPersistence == true
                            && attemptValidators?.responseURL == response.url
                            && retryAfter == nil && [400, 405, 412, 431, 501].contains(response.statusCode)
                        responsePolicy.withLock {
                            $0 = (HTTPDate.retryAfter(retryAfter), canFallBack ? response.statusCode : nil)
                        }
                    }
                } catch {
                    try Task.checkCancellation()
                    let policy = responsePolicy.withLock { $0 }
                    if !usedOrdinaryFallback, let status = policy.fallbackStatus {
                        validators = nil
                        usedOrdinaryFallback = true
                        PlozzLog.networking.info("IPTV_GUIDE event=conditionalFallback status=\(status)")
                        continue
                    }
                    guard !usedOrdinaryFallback else { throw error }
                    guard let delay = Self.guideRetryDelay(
                        after: error, attempt: attempt, retryAfter: policy.retryAfter
                    ) else { throw error }
                    attempt += 1
                    PlozzLog.networking.info("IPTV_GUIDE event=retry attempt=\(attempt) delaySeconds=\(delay)")
                    try await LiveTVTimer.sleep(for: .seconds(delay))
                }
            }
        } catch AppError.notFound {
            try Task.checkCancellation()
            refresh?.missingURLs.insert(url)
            throw AppError.notFound
        } catch LiveTVSourceImportError.guideTooLarge {
            try Task.checkCancellation()
            refresh?.rejectedURLs[url] = .guideTooLarge
            throw LiveTVSourceImportError.guideTooLarge
        }
    }

    func discardInvalidGuideData(from url: URL, failure: LiveTVSourceImportError) {
        guard failure == .invalidGuide || failure == .guideTooLarge else { return }
        if failure == .invalidGuide { currentGuideRefresh()?.rejectedURLs[url] = failure }
        guard cachedGuide?.url == url else { return }
        clearGuideCache()
    }

    private func downloadGuideData(
        from url: URL, previous: XMLTVGuideCacheMetadata?, retainsRawResponse: Bool,
        receivedResponse: @escaping @Sendable (HTTPURLResponse) -> Void
    ) async throws -> XMLTVGuideResponse {
        if retainsRawResponse, let cachedGuide, cachedGuide.url == url, cachedGuide.expires > Date() {
            IPTVGuideDiagnostics.request?.cacheHit(bytes: cachedGuide.data.count)
            return .document(XMLTVDownloadedDocument(data: cachedGuide.data, expiresAt: cachedGuide.expires, permitsPersistence: true))
        }
        let admission = try await session.acquireRefreshWork(.guide)
        let response: XMLTVGuideResponse
        do {
            if retainsRawResponse, let cachedGuide, cachedGuide.url == url, cachedGuide.expires > Date() {
                IPTVGuideDiagnostics.request?.cacheHit(bytes: cachedGuide.data.count)
                await session.releaseRefreshWork(admission)
                return .document(XMLTVDownloadedDocument(data: cachedGuide.data, expiresAt: cachedGuide.expires, permitsPersistence: true))
            }
            response = try await streamGuidePayload(
                from: url, previous: previous, receivedResponse: receivedResponse
            )
        } catch {
            await session.releaseRefreshWork(admission)
            throw error
        }
        await session.releaseRefreshWork(admission)
        switch response {
        case .notModified(let metadata):
            if cachedGuide?.url == url { clearGuideCache() }
            try Task.checkCancellation()
            try storageLifecycle.checkAccess()
            guard !isClosed else { throw CancellationError() }
            return .notModified(metadata)
        case .document(let document):
            let duration = min(60, max(0, document.expiresAt.timeIntervalSinceNow))
            clearGuideCache()
            if retainsRawResponse, duration > 0, document.permitsPersistence {
                cachedGuide = (url, document.data, Date().addingTimeInterval(duration))
                let generation = guideCacheGeneration
                guideCacheExpiry = Task { [weak self] in
                    do { try await LiveTVTimer.sleep(for: .seconds(duration)) }
                    catch is CancellationError { return }
                    catch {
                        PlozzLog.networking.error("IPTV guide cache expiry wait failed")
                    }
                    await self?.expireGuideCache(generation: generation)
                }
            }
            try Task.checkCancellation()
            try storageLifecycle.checkAccess()
            guard !isClosed else { throw CancellationError() }
            return .document(document)
        }
    }

    private nonisolated func streamGuidePayload(
        from url: URL, previous: XMLTVGuideCacheMetadata?,
        receivedResponse: @escaping @Sendable (HTTPURLResponse) -> Void
    ) async throws -> XMLTVGuideResponse {
        let (stream, response): (IPTVHTTPChunkStream, HTTPURLResponse)
        if credential.mode != .file, IPTVCredential.sameOrigin(credential.primaryServerAddress, url),
           await session.portalPool.hasAlternates {
            (stream, response) = try await session.withPortalFailover { portal in
                let target = IPTVPortalPool.rewriting(url, from: self.credential.primaryServerAddress, to: portal) ?? url
                return try await self.http.chunks(
                    url: target, headers: self.credential.guideHeaders(for: url), guideRequest: true,
                    guideCache: previous, receivedResponse: receivedResponse
                )
            }
        } else {
            (stream, response) = try await http.chunks(
                url: url, headers: credential.guideHeaders(for: url), guideRequest: true,
                guideCache: previous, receivedResponse: receivedResponse
            )
        }
        defer { stream.cancel() }
        let metadata = try XMLTVGuideCacheMetadata(response: response, previous: previous)
        if response.statusCode == 304 {
            return .notModified(metadata)
        }
        let progress = ServerLiveTVGuideProgress.report
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
        let total = (encoding == nil || encoding == "identity") && response.expectedContentLength > 0
            ? Int(exactly: response.expectedContentLength) : nil
        progress?(.init(stage: .downloading, total: total))
        var lastProgress = ContinuousClock.now
        let limit = XMLTVResourceLimits.expandedBytes
        guard response.expectedContentLength <= limit else { throw LiveTVSourceImportError.guideTooLarge }
        let writer = try TemporaryMappedData.Writer(maximumBytes: limit)
        var received = 0
        var payloadLimit = limit
        var headerPrefix = Data()
        var checkedGzipMagic = false
        defer {
            IPTVHTTP.performanceMetrics?.record(bytes: received)
            IPTVGuideDiagnostics.request?.consumed(received)
        }
        while let chunk = try await stream.nextChunk() {
            if chunk.isEmpty { continue }
            try Task.checkCancellation()
            guard !isClosedSnapshot() else { throw CancellationError() }
            if !checkedGzipMagic {
                let needed = 2 - headerPrefix.count
                headerPrefix.append(chunk.prefix(needed))
                if headerPrefix.count >= 2 {
                    checkedGzipMagic = true
                    if headerPrefix.starts(with: [0x1f, 0x8b]) {
                        payloadLimit = XMLTVResourceLimits.compressedBytes
                        guard response.expectedContentLength <= payloadLimit,
                              received <= payloadLimit else {
                            throw LiveTVSourceImportError.guideTooLarge
                        }
                    }
                }
            }
            guard chunk.count <= payloadLimit - received else {
                throw LiveTVSourceImportError.guideTooLarge
            }
            try writer.append(chunk)
            received += chunk.count
            if ContinuousClock.now - lastProgress >= .milliseconds(250) {
                progress?(.init(stage: .downloading, completed: received, total: total))
                lastProgress = .now
            }
        }
        try Task.checkCancellation()
        guard !isClosedSnapshot() else { throw CancellationError() }
        try storageLifecycle.checkAccess()
        let data = try writer.finish()
        progress?(.init(stage: .downloading, completed: received, total: total))
        return .document(XMLTVDownloadedDocument(
            data: data, expiresAt: metadata.expiresAt,
            permitsPersistence: metadata.permitsPersistence, cacheMetadata: metadata
        ))
    }

    private func expireGuideCache(generation: UUID) {
        guard generation == guideCacheGeneration else { return }
        clearGuideCache()
    }

    private func clearGuideCache() {
        guideCacheExpiry?.cancel()
        guideCacheExpiry = nil
        guideCacheGeneration = UUID()
        cachedGuide = nil
    }

    func resetGuideAnswers() {
        clearGuideCache()
        emptyGuideAnswers.removeAll()
        batchGuideUnavailable = false
    }

    func invalidateGuideCache() async {
        resetGuideAnswers()
        guideRefreshes.removeAll()
        extraGuideFailures.removeAll()
        await restoreGuideBackoffOnce()
        if let backoff = guideBackoff {
            guideBackoff = (.distantPast, backoff.failures, backoff.error)
            await saveGuideBackoff(grantedDelay: Self.firstGuideBackoff)
        }
    }

    func isBatchGuideUnavailable() throws -> Bool {
        if batchGuideUnavailable { return true }
        return try session.xtreamGuideURL() == nil
    }

    func prepareForSuspension() {
        clearGuideCache()
    }

    func cancel() {
        isClosed = true
        closedState.withLock { $0 = true }
        clearGuideCache()
        guideRefreshes.removeAll()
    }
}

private final class ProbeStatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int?
    func set(_ value: Int) { lock.lock(); stored = value; lock.unlock() }
    var value: Int? { lock.lock(); defer { lock.unlock() }; return stored }
}
