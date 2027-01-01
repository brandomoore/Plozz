import CoreModels
import CoreNetworking
import Foundation
import os

actor IPTVAccountSession {
    struct AuthSnapshot: Sendable {
        var authenticatedAt: Date?
        var liveFormats: Set<String> = []
        var archiveTimeZone: String?
        var isClosed: Bool = false
        var backgroundAuthRetryAfter: Date?
    }

    enum RefreshWork: String, Sendable { case catalog, guide }

    private struct RefreshAdmission {
        let id: UUID
        let kind: RefreshWork
        let continuation: CheckedContinuation<Void, any Error>
    }

    nonisolated let credential: IPTVCredential
    nonisolated let portalPool: IPTVPortalPool
    private nonisolated let http: IPTVHTTP
    private let storageLifecycle: ApplicationStorageLifecycle
    private let onAuthenticated: @Sendable () -> Void

    private nonisolated let authState = OSAllocatedUnfairLock(initialState: AuthSnapshot())
    private var authenticatedAt: Date?
    private var liveFormats: Set<String> = []
    private var archiveTimeZone: String?
    private var isClosed = false
    private var accountAuthTask: Task<Void, Never>?
    private var accountAuthID: UUID?
    private var accountAuthWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var backgroundAuthTask: Task<Void, Never>?
    private var backgroundAuthID: UUID?
    private var backgroundAuthRetryAfter: Date?
    private var authGeneration: UInt64 = 0

    private var activeRefreshWork: UUID?
    private var refreshAdmissions: [RefreshAdmission] = []
    var pendingRefreshAdmissionCount: Int { refreshAdmissions.count }

    #if DEBUG
    private var beforeBackgroundAuthFailureCommitForTesting: (@Sendable () async -> Void)?

    func setBeforeBackgroundAuthFailureCommitForTesting(_ hook: (@Sendable () async -> Void)?) {
        beforeBackgroundAuthFailureCommitForTesting = hook
    }

    var isAuthenticatedForTesting: Bool { authenticatedAt != nil }
    var hasBackgroundAuthRetryAfterForTesting: Bool { backgroundAuthRetryAfter != nil }

    func backdateAuthenticationForTesting(by seconds: TimeInterval) {
        authenticatedAt = authenticatedAt?.addingTimeInterval(-seconds)
        backgroundAuthRetryAfter = nil
        syncAuthSnapshot()
    }

    func awaitBackgroundAuthenticationForTesting() async {
        await backgroundAuthTask?.value
    }
    #endif

    init(
        credential: IPTVCredential,
        http: IPTVHTTP,
        storageLifecycle: ApplicationStorageLifecycle,
        onAuthenticated: @escaping @Sendable () -> Void = {}
    ) {
        self.credential = credential
        self.http = http
        self.storageLifecycle = storageLifecycle
        self.onAuthenticated = onAuthenticated
        self.portalPool = IPTVPortalPool(portals: credential.portalAddresses)
    }

    nonisolated func authSnapshot() -> AuthSnapshot {
        authState.withLock { $0 }
    }

    private func syncAuthSnapshot() {
        let snapshot = AuthSnapshot(
            authenticatedAt: authenticatedAt,
            liveFormats: liveFormats,
            archiveTimeZone: archiveTimeZone,
            isClosed: isClosed,
            backgroundAuthRetryAfter: backgroundAuthRetryAfter
        )
        authState.withLock { $0 = snapshot }
    }

    func authenticatePlaylist() async throws {
        let diagnostic = IPTVSetupDiagnostics.current
        let url = GoogleDrivePlaylistURL.downloadURL(for: credential.address)
        let (stream, response): (IPTVHTTPChunkStream, HTTPURLResponse)
        if IPTVCredential.sameOrigin(credential.primaryServerAddress, url),
           await portalPool.hasAlternates {
            (stream, response) = try await withPortalFailover { portal in
                let target = IPTVPortalPool.rewriting(url, from: self.credential.primaryServerAddress, to: portal) ?? url
                return try await self.http.chunks(url: target, headers: self.credential.headers(for: target))
            }
        } else {
            (stream, response) = try await http.chunks(url: url, headers: credential.headers(for: url))
        }
        defer { stream.cancel() }
        var parser = M3UPlaylistParser(
            baseURL: response.url ?? credential.address, permitsAuthenticationHeaders: true
        ).makeCatalogStream()
        defer { diagnostic?.record(playlistBytes: parser.byteCount) }
        while let chunk = try await stream.nextChunk() {
            try Task.checkCancellation()
            if chunk.isEmpty { continue }
            try parser.append(chunk)
            if !parser.takeCatalogEntries().isEmpty || parser.hasPlayableHLSTag {
                onAuthenticated()
                return
            }
        }
        try Task.checkCancellation()
        if parser.hasPlayableHLSTag {
            onAuthenticated()
            return
        }
        let result = try parser.finish()
        guard result.entryCount == 0 || !parser.takeCatalogEntries().isEmpty else {
            diagnostic?.record(entries: 0, skippedEntries: result.skippedEntryCount)
            throw IPTVError.empty
        }
        onAuthenticated()
    }

    func authenticateAccount() async throws {
        try Task.checkCancellation()
        guard !isClosed else { throw CancellationError() }
        if accountAuthTask == nil {
            startAccountAuthentication()
        }
        try await waitForAccountAuthentication()
    }

    private func startAccountAuthentication() {
        let id = UUID()
        accountAuthID = id
        accountAuthTask = Task {
            let result: Result<Void, Error>
            do {
                try await self.performAccountAuthentication(id: id)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            guard self.accountAuthID == id else { return }
            self.accountAuthID = nil
            self.accountAuthTask = nil
            let waiters = self.accountAuthWaiters.values
            self.accountAuthWaiters.removeAll()
            for waiter in waiters { waiter.resume(with: result) }
        }
    }

    private func performAccountAuthentication(id: UUID) async throws {
        let response = try await withPortalFailover(failOverOnNotFound: true) { portal in
            try await self.object(url: try self.endpoint(portal: portal))
        }
        try Task.checkCancellation()
        guard !isClosed, accountAuthID == id else { throw CancellationError() }
        let user = response.object("user_info")
        guard user.integer("auth") == 1 else { throw IPTVError.authentication }
        if let status = user.text("status"), status.lowercased() != "active" { throw IPTVError.expired }
        if let expiry = user.number("exp_date"), expiry > 0, expiry <= Date().timeIntervalSince1970 {
            throw IPTVError.expired
        }
        let formats = user.array("allowed_output_formats").compactMap(\.text)
        liveFormats = Set(formats.map { $0.lowercased() })
        archiveTimeZone = response.object("server_info").text("timezone").flatMap { TimeZone(identifier: $0)?.identifier }
        authenticatedAt = Date()
        backgroundAuthRetryAfter = nil
        authGeneration &+= 1
        backgroundAuthID = nil
        backgroundAuthTask?.cancel()
        backgroundAuthTask = nil
        syncAuthSnapshot()
        onAuthenticated()
    }

    private func waitForAccountAuthentication() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                accountAuthWaiters[id] = continuation
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.cancelAccountAuthWaiter(id) }
        }
    }

    private func cancelAccountAuthWaiter(_ id: UUID) {
        accountAuthWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        if accountAuthWaiters.isEmpty {
            accountAuthID = nil
            accountAuthTask?.cancel()
            accountAuthTask = nil
        }
    }

    private func cancelAccountAuthentication() {
        accountAuthID = nil
        accountAuthTask?.cancel()
        accountAuthTask = nil
        let waiters = accountAuthWaiters.values
        accountAuthWaiters.removeAll()
        for waiter in waiters { waiter.resume(throwing: CancellationError()) }
    }

    func ensureDeliveryAuthentication(isLive: Bool) async throws {
        guard let authenticatedAt else {
            try await authenticateAccount()
            return
        }
        guard Date().timeIntervalSince(authenticatedAt) > 300 else { return }
        guard isLive else {
            try await authenticateAccount()
            return
        }
        startBackgroundAuthenticationIfNeeded()
    }

    func ensureCatalogAuthentication() async throws {
        guard credential.mode == .xtream else { return }
        if let authenticatedAt, Date().timeIntervalSince(authenticatedAt) <= 300 { return }
        try await authenticateAccount()
    }

    func triggerBackgroundAuthenticationIfNeeded() {
        guard let authenticatedAt, Date().timeIntervalSince(authenticatedAt) > 300 else { return }
        startBackgroundAuthenticationIfNeeded()
    }

    private func startBackgroundAuthenticationIfNeeded() {
        guard backgroundAuthTask == nil, !isClosed else { return }
        if let retryAfter = backgroundAuthRetryAfter, retryAfter > Date() { return }
        let id = UUID()
        backgroundAuthID = id
        backgroundAuthTask = Task {
            await self.runBackgroundAuthentication(id: id)
        }
    }

    private func runBackgroundAuthentication(id: UUID) async {
        let capturedGeneration = authGeneration
        defer {
            if backgroundAuthID == id {
                backgroundAuthID = nil
                backgroundAuthTask = nil
            }
        }
        do {
            try await authenticateAccount()
        } catch is CancellationError {
            return
        } catch IPTVError.authentication, IPTVError.expired, AppError.unauthorized, AppError.invalidCredentials {
            #if DEBUG
            await beforeBackgroundAuthFailureCommitForTesting?()
            #endif
            guard !isClosed, !Task.isCancelled, backgroundAuthID == id, authGeneration == capturedGeneration else { return }
            authenticatedAt = nil
            backgroundAuthRetryAfter = nil
            syncAuthSnapshot()
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
            #if DEBUG
            await beforeBackgroundAuthFailureCommitForTesting?()
            #endif
            guard !isClosed, !Task.isCancelled, backgroundAuthID == id, authGeneration == capturedGeneration else { return }
            backgroundAuthRetryAfter = Date().addingTimeInterval(15)
            syncAuthSnapshot()
        }
    }

    func warmPortals(using pooledHTTP: IPTVHTTP, timeout: TimeInterval = 3.0) async {
        guard !isClosed, credential.mode != .file else { return }
        if credential.mode == .playlist, credential.alternateAddresses.isEmpty { return }
        let portals = credential.portalAddresses
        guard !portals.isEmpty else { return }
        let results: [IPTVPortalPool.ProbeResult] = await withTaskGroup(
            of: IPTVPortalPool.ProbeResult.self
        ) { group in
            for portal in portals {
                group.addTask {
                    let started = ContinuousClock.now
                    do {
                        let status = try await pooledHTTP.probeOriginHead(portal, timeout: timeout)
                        let elapsed = started.duration(to: .now).components
                        let rtt = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                        if status == 408 || (500...599).contains(status) {
                            return IPTVPortalPool.ProbeResult(
                                portal: portal, rtt: nil, allowedOutputFormats: nil,
                                failed: true, reason: "http\(status)"
                            )
                        }
                        return IPTVPortalPool.ProbeResult(
                            portal: portal, rtt: rtt, allowedOutputFormats: nil,
                            failed: false, reason: "http\(status)"
                        )
                    } catch {
                        if Task.isCancelled || error is CancellationError {
                            return IPTVPortalPool.ProbeResult(
                                portal: portal, rtt: nil, allowedOutputFormats: nil,
                                failed: false, reason: "cancelled"
                            )
                        }
                        let failed = IPTVPortalPool.shouldFailOver(after: error)
                        let ns = error as NSError
                        let tag = ns.domain == NSURLErrorDomain ? "url\(ns.code)" : "err"
                        return IPTVPortalPool.ProbeResult(
                            portal: portal, rtt: nil, allowedOutputFormats: nil,
                            failed: failed, reason: tag
                        )
                    }
                }
            }
            var collected: [IPTVPortalPool.ProbeResult] = []
            for await result in group { collected.append(result) }
            return collected
        }
        guard !Task.isCancelled, !isClosed else { return }
        let winner = await portalPool.applyProbeResults(results)
        let activePortal = await portalPool.activePortal()
        let healthyCount = results.filter { !$0.failed && $0.rtt != nil }.count
        let activeIndex = portals.firstIndex(of: activePortal) ?? winner.flatMap { portals.firstIndex(of: $0) } ?? 0
        let summary = portals.enumerated().map { idx, portal -> String in
            guard let res = results.first(where: { $0.portal == portal }) else { return "\(idx):skip" }
            if let rtt = res.rtt { return "\(idx):\(Int((rtt * 1_000).rounded()))ms" }
            let suffix = res.reason.map { "(\($0))" } ?? ""
            return res.failed ? "\(idx):fail\(suffix)" : "\(idx):na\(suffix)"
        }.joined(separator: ",")
        PlozzLog.networking.info("IPTV_PORTAL event=warm count=\(portals.count) healthy=\(healthyCount) active=\(activeIndex) rtt=\(summary)")
        HandoffDiagnostics.emit("IPTV_PORTAL event=warm count=\(portals.count) healthy=\(healthyCount) active=\(activeIndex) rtt=\(summary)")
    }

    nonisolated func withPortalFailover<T: Sendable>(
        failOverOnNotFound: Bool = false,
        _ operation: @Sendable (URL) async throws -> T
    ) async throws -> T {
        let candidates = await portalPool.orderedPortals()
        for (offset, portal) in candidates.enumerated() {
            let isLast = offset == candidates.count - 1
            do {
                let result = try await operation(portal)
                await portalPool.recordSuccess(portal)
                return result
            } catch {
                let canFailOver = IPTVPortalPool.shouldFailOver(after: error)
                    || (failOverOnNotFound && error as? AppError == .notFound)
                guard !isLast, !Task.isCancelled, !(error is CancellationError), canFailOver else {
                    throw error
                }
                await portalPool.recordFailure(portal)
                let fromIdx = await portalPool.index(of: portal) ?? offset
                let toIdx = await portalPool.index(of: candidates[offset + 1]) ?? (offset + 1)
                PlozzLog.networking.info("IPTV_PORTAL event=apiFailover from=\(fromIdx) to=\(toIdx)")
            }
        }
        throw IPTVError.invalidAddress
    }

    nonisolated func resolveDelivery(
        for record: IPTVRecord,
        liveFormatPreference: XtreamLiveFormatPreference?,
        snapshot: AuthSnapshot
    ) async throws -> IPTVStreamDelivery {
        let url: URL
        var originPortal: URL?
        var alternateOrigins: [IPTVStreamDelivery.AlternateOrigin] = []
        if let address = record.streamURL {
            if credential.mode != .file, credential.portalAddresses.count > 1,
               let sourcePortal = credential.portalAddresses.first(where: { IPTVCredential.sameOrigin($0, address) }) {
                let ordered = await portalPool.orderedPortals()
                let primaryPortal = ordered[0]
                originPortal = primaryPortal
                url = IPTVPortalPool.rewriting(address, from: sourcePortal, to: primaryPortal) ?? address
                for backup in ordered.dropFirst() {
                    if let backupURL = IPTVPortalPool.rewriting(address, from: sourcePortal, to: backup) {
                        alternateOrigins.append(.init(portal: backup, url: backupURL))
                    }
                }
            } else {
                url = address
            }
        } else if let nativeID = record.streamID {
            let group = record.isLive ? "live" : record.item.kind == .episode ? "series" : "movie"
            let fileExtension = record.isLive
                ? try (liveFormatPreference?.load() ?? .transportStream).fileExtension(allowed: snapshot.liveFormats)
                : record.container ?? "mp4"
            let parts = [group, credential.username, credential.password, nativeID + "." + fileExtension]
            let ordered = credential.portalAddresses.count == 1
                ? credential.portalAddresses
                : await portalPool.orderedPortals()
            let primaryPortal = ordered[0]
            originPortal = primaryPortal
            url = try Self.streamURL(on: primaryPortal, segments: parts)
            for backup in ordered.dropFirst() {
                if let backupURL = try? Self.streamURL(on: backup, segments: parts) {
                    alternateOrigins.append(.init(portal: backup, url: backupURL))
                }
            }
        } else {
            throw AppError.notFound
        }
        var headers = credential.headers(for: url)
        for (key, value) in record.headers {
            headers = headers.filter { $0.key.caseInsensitiveCompare(key) != .orderedSame }
            headers[key] = value
        }
        try IPTVCredential.validate(headers: headers)
        var container: String?
        if record.isLive, credential.mode == .playlist, url.pathExtension.isEmpty {
            let outputs = URLComponents(url: credential.address, resolvingAgainstBaseURL: false)?
                .queryItems?.filter { $0.name.lowercased() == "output" } ?? []
            if outputs.count == 1, let output = outputs.first?.value?.lowercased(),
               ["ts", "m3u8"].contains(output) {
                container = output
            }
        }
        return IPTVStreamDelivery(
            url: url, headers: headers, formatHint: MediaFormatHint(container: container),
            originPortal: originPortal, alternateOrigins: alternateOrigins
        )
    }

    static func cleanBaseURL(_ portal: URL) throws -> URL {
        var url = portal
        if url.pathExtension.lowercased() == "php" { url.deleteLastPathComponent() }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw IPTVError.invalidAddress }
        parts.query = nil
        parts.fragment = nil
        guard let clean = parts.url else { throw IPTVError.invalidAddress }
        return clean
    }

    static func makeEndpoint(
        credential: IPTVCredential, portal: URL,
        file: String = "player_api.php", action: String? = nil, extra: [URLQueryItem] = []
    ) throws -> URL {
        let url = try cleanBaseURL(portal).appendingPathComponent(file)
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw IPTVError.invalidAddress }
        parts.queryItems = [
            URLQueryItem(name: "username", value: credential.username),
            URLQueryItem(name: "password", value: credential.password)
        ] + (action.map { [URLQueryItem(name: "action", value: $0)] } ?? []) + extra
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let result = parts.url else { throw IPTVError.invalidAddress }
        return result
    }

    static func streamURL(on portal: URL, segments: [String]) throws -> URL {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let encoded = segments.compactMap { $0.addingPercentEncoding(withAllowedCharacters: allowed) }
        guard encoded.count == segments.count,
              var components = URLComponents(url: try cleanBaseURL(portal), resolvingAgainstBaseURL: false)
        else { throw IPTVError.malformed }
        let basePath = components.percentEncodedPath.split(separator: "/").joined(separator: "/")
        components.percentEncodedPath = "/" + (basePath.isEmpty ? "" : basePath + "/") + encoded.joined(separator: "/")
        guard let result = components.url else { throw IPTVError.malformed }
        return result
    }

    nonisolated func endpoint(
        file: String = "player_api.php",
        action: String? = nil,
        extra: [URLQueryItem] = [],
        portal: URL? = nil
    ) throws -> URL {
        try Self.makeEndpoint(
            credential: credential, portal: portal ?? credential.address,
            file: file, action: action, extra: extra
        )
    }

    nonisolated func xtreamGuideURL() throws -> URL? {
        credential.mode == .xtream
            ? try Self.makeEndpoint(credential: credential, portal: credential.address, file: "xmltv.php")
            : nil
    }

    nonisolated func read(
        url: URL,
        using httpOverride: IPTVHTTP? = nil,
        receivedResponse: (@Sendable (HTTPURLResponse) -> Void)? = nil,
        consume: (Data) throws -> Void
    ) async throws {
        let transport = httpOverride ?? http
        let guideDiagnostic = IPTVGuideDiagnostics.request
        guideDiagnostic?.requesting()
        let (stream, _) = try await transport.chunks(
            url: url,
            headers: credential.headers(for: url),
            receivedResponse: { response in
                guideDiagnostic?.received(response)
                receivedResponse?(response)
            }
        )
        defer { stream.cancel() }
        var consumedBytes = 0
        defer {
            IPTVHTTP.performanceMetrics?.record(bytes: consumedBytes)
            guideDiagnostic?.consumed(consumedBytes)
        }
        while let chunk = try await stream.nextChunk() {
            try Task.checkCancellation()
            if chunk.isEmpty { continue }
            consumedBytes += chunk.count
            try consume(chunk)
        }
        try Task.checkCancellation()
    }

    nonisolated func object(
        url: URL,
        using httpOverride: IPTVHTTP? = nil,
        receivedResponse: (@Sendable (HTTPURLResponse) -> Void)? = nil
    ) async throws -> IPTVObject {
        var data = Data()
        try await read(url: url, using: httpOverride, receivedResponse: receivedResponse) { chunk in
            guard data.count + chunk.count <= 16 * 1_024 * 1_024 else { throw IPTVError.oversizedRecord }
            data.append(chunk)
        }
        IPTVGuideDiagnostics.request?.parsing()
        do { return try JSONDecoder().decode(IPTVObject.self, from: data) }
        catch { throw IPTVError.malformed }
    }

    func acquireRefreshWork(
        _ kind: RefreshWork,
        fillingSavedGuide: Bool = false,
        isBackgroundVODRefresh: Bool = false
    ) async throws -> UUID {
        try Task.checkCancellation()
        try storageLifecycle.checkAccess()
        guard !isClosed else { throw CancellationError() }
        if fillingSavedGuide, activeRefreshWork != nil, isBackgroundVODRefresh {
            throw LiveTVSourceImportError.temporarilyUnavailable
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if activeRefreshWork == nil {
                    activeRefreshWork = id
                    continuation.resume()
                } else {
                    refreshAdmissions.append(.init(id: id, kind: kind, continuation: continuation))
                    PlozzLog.networking.info("IPTV_REFRESH event=queued kind=\(kind.rawValue)")
                }
            }
        } onCancel: {
            Task { await self.cancelRefreshAdmission(id) }
        }
        do {
            try Task.checkCancellation()
            try storageLifecycle.checkAccess()
            guard !isClosed else { throw CancellationError() }
            return id
        } catch {
            releaseRefreshWork(id)
            throw error
        }
    }

    func releaseRefreshWork(_ id: UUID) {
        precondition(activeRefreshWork == id)
        activeRefreshWork = nil
        guard !refreshAdmissions.isEmpty else { return }
        let index = refreshAdmissions.firstIndex { $0.kind == .catalog } ?? 0
        let next = refreshAdmissions.remove(at: index)
        activeRefreshWork = next.id
        next.continuation.resume()
    }

    private func cancelRefreshAdmission(_ id: UUID) {
        guard let index = refreshAdmissions.firstIndex(where: { $0.id == id }) else { return }
        refreshAdmissions.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    func cancelRefreshAdmissions() {
        let waiting = refreshAdmissions
        refreshAdmissions.removeAll()
        for entry in waiting { entry.continuation.resume(throwing: CancellationError()) }
    }

    func prepareForSuspension() {
        backgroundAuthID = nil
        backgroundAuthTask?.cancel()
        backgroundAuthTask = nil
        cancelAccountAuthentication()
        cancelRefreshAdmissions()
    }

    func cancel() {
        isClosed = true
        syncAuthSnapshot()
        backgroundAuthID = nil
        backgroundAuthTask?.cancel()
        backgroundAuthTask = nil
        cancelAccountAuthentication()
        cancelRefreshAdmissions()
    }
}
