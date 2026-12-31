import Foundation
#if canImport(Security)
import Security
#endif

public struct SonosVolumeEvent: Sendable, Equatable {
    public var volume: Int?
    public var isMuted: Bool?

    public init(volume: Int? = nil, isMuted: Bool? = nil) {
        self.volume = volume
        self.isMuted = isMuted
    }
}

public enum SonosEventParser {
    public static func volumeEvent(fromMessage text: String, expectedPlayerID: String? = nil) -> SonosVolumeEvent? {
        guard let data = text.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any], array.count >= 2,
              let header = array[0] as? [String: Any], let body = array[1] as? [String: Any],
              (header["type"] as? String) == "playerVolume" || (body["_objectType"] as? String) == "playerVolume"
        else { return nil }
        if let expectedPlayerID, let messagePlayerID = header["playerId"] as? String, messagePlayerID != expectedPlayerID {
            return nil
        }
        let volume: Int? = {
            guard let number = body["volume"] as? NSNumber, !isJSONBool(number) else { return nil }
            return min(max(number.intValue, 0), 100)
        }()
        let muted: Bool? = {
            guard let number = body["muted"] as? NSNumber, isJSONBool(number) else { return nil }
            return number.boolValue
        }()
        guard volume != nil || muted != nil else { return nil }
        return SonosVolumeEvent(volume: volume, isMuted: muted)
    }

    private static func isJSONBool(_ number: NSNumber) -> Bool {
        #if canImport(CoreFoundation)
        CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return number === kCFBooleanTrue || number === kCFBooleanFalse
        #endif
    }

    static func subscribeMessage(playerID: String) -> String {
        let payload: [[String: String]] = [
            [
                "namespace": "playerVolume:1",
                "command": "subscribe",
                "playerId": playerID,
                "cmdId": "1",
            ],
            [:],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return #"[{"cmdId":"1","command":"subscribe","namespace":"playerVolume:1","playerId":""},{}]"#
        }
        return text
    }
}

enum SonosTLSValidator {
    static func matchesSonosIdentity(_ texts: [String]) -> Bool {
        texts.contains { text in
            let lower = text.lowercased()
            return lower.contains("sonos") || lower.contains("rincon_")
        }
    }

    #if canImport(Security)
    static func isTrustedSonosChain(_ trust: SecTrust) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], !chain.isEmpty else {
            return false
        }
        var texts: [String] = []
        for cert in chain {
            if let summary = SecCertificateCopySubjectSummary(cert) as String? {
                texts.append(summary)
            }
            if let subjectData = SecCertificateCopyNormalizedSubjectSequence(cert) as Data? {
                texts.append(String(decoding: subjectData, as: UTF8.self))
            }
            if let issuerData = SecCertificateCopyNormalizedIssuerSequence(cert) as Data? {
                texts.append(String(decoding: issuerData, as: UTF8.self))
            }
        }
        return matchesSonosIdentity(texts)
    }
    #endif
}

final class SonosOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var isClaimed = false

    func claim() -> Bool {
        lock.withLock {
            defer { isClaimed = true }
            return !isClaimed
        }
    }
}

public final class SonosVolumeEvents: NSObject, URLSessionDelegate, @unchecked Sendable {
    private static let apiKey = "123e4567-e89b-12d3-a456-426655440000"
    private static let eventPort = 1443

    private let onEvent: @Sendable (SonosVolumeEvent) -> Void
    private let reconnectBaseDelay: Duration
    private let reconnectMaxDelay: Duration
    private let keepAliveInterval: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let customConnect: (@Sendable (URL, String) async throws -> Void)?
    public var onDrop: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var speakerIP: String?
    private var target: (url: URL, playerID: String)?
    private var keepAlive: Task<Void, Never>?
    private var reconnectID: UUID?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var needsReconnect = false
    private var stopped = false

    public convenience init(onEvent: @escaping @Sendable (SonosVolumeEvent) -> Void) {
        self.init(
            onEvent: onEvent,
            reconnectBaseDelay: .seconds(1),
            reconnectMaxDelay: .seconds(30),
            keepAliveInterval: .seconds(30),
            sleep: { try await SonosTimer.sleep(for: $0) },
            connect: nil
        )
    }

    init(
        onEvent: @escaping @Sendable (SonosVolumeEvent) -> Void,
        reconnectBaseDelay: Duration,
        reconnectMaxDelay: Duration,
        keepAliveInterval: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        connect: (@Sendable (URL, String) async throws -> Void)? = nil
    ) {
        self.onEvent = onEvent
        self.reconnectBaseDelay = reconnectBaseDelay
        self.reconnectMaxDelay = reconnectMaxDelay
        self.keepAliveInterval = keepAliveInterval
        self.sleep = sleep
        self.customConnect = connect
    }

    public func start(host: String, playerID: String) async throws {
        let ip = host.split(separator: ":").first.map(String.init) ?? host
        guard let url = URL(string: "wss://\(ip):\(Self.eventPort)/websocket/api") else { throw SonosError.badResponse }
        let (alreadyStopped, previousKeepAlive, previousReconnect) = lock.withLock {
            () -> (Bool, Task<Void, Never>?, Task<Void, Never>?) in
            guard !stopped else { return (true, nil, nil) }
            speakerIP = ip
            target = (url, playerID)
            let oldKeepAlive = keepAlive
            let oldReconnect = reconnectTask
            keepAlive = nil
            reconnectTask = nil
            reconnectID = nil
            needsReconnect = false
            return (false, oldKeepAlive, oldReconnect)
        }
        previousKeepAlive?.cancel()
        previousReconnect?.cancel()
        if alreadyStopped { throw CancellationError() }
        do {
            try await openConnection(url: url, playerID: playerID)
        } catch {
            stop()
            throw error
        }
        let keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do { try await self.sleep(self.keepAliveInterval) } catch { return }
                guard !Task.isCancelled else { return }
                let skipPing = self.lock.withLock { self.stopped || self.reconnectID != nil }
                guard !skipPing else { continue }
                if await !self.ping() {
                    self.handleDrop()
                }
            }
        }
        let (isStopped, supersededKeepAlive) = lock.withLock { () -> (Bool, Task<Void, Never>?) in
            if stopped { return (true, nil) }
            let old = self.keepAlive
            self.keepAlive = keepAliveTask
            return (false, old)
        }
        supersededKeepAlive?.cancel()
        if isStopped {
            keepAliveTask.cancel()
            throw CancellationError()
        }
    }

    public func stop() {
        let (task, session, keepAlive, reconnectTask) = lock.withLock {
            () -> (URLSessionWebSocketTask?, URLSession?, Task<Void, Never>?, Task<Void, Never>?) in
            stopped = true
            target = nil
            needsReconnect = false
            defer {
                self.task = nil
                self.session = nil
                self.keepAlive = nil
                self.reconnectID = nil
                self.reconnectTask = nil
            }
            return (self.task, self.session, self.keepAlive, self.reconnectTask)
        }
        keepAlive?.cancel()
        reconnectTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
    }

    func handleDrop() {
        guard !lock.withLock({ stopped }) else { return }
        onDrop?()
        scheduleReconnect()
    }

    private func openConnection(url: URL, playerID: String) async throws {
        if let customConnect {
            try await customConnect(url, playerID)
        } else {
            try await connect(url: url, playerID: playerID)
        }
    }

    private func scheduleReconnect() {
        let scheduled: (id: UUID, url: URL, playerID: String)? = lock.withLock {
            guard !stopped, let target else { return nil }
            if reconnectID != nil {
                needsReconnect = true
                return nil
            }
            let id = UUID()
            reconnectID = id
            needsReconnect = false
            return (id, target.url, target.playerID)
        }
        guard let scheduled else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runReconnect(id: scheduled.id, url: scheduled.url, playerID: scheduled.playerID)
        }
        let cancelNow = lock.withLock { () -> Bool in
            if stopped || reconnectID != scheduled.id {
                return true
            }
            reconnectTask = task
            return false
        }
        if cancelNow { task.cancel() }
    }

    private func runReconnect(id: UUID, url: URL, playerID: String) async {
        while !Task.isCancelled {
            let delay = nextReconnectDelay()
            do { try await sleep(delay) } catch { break }
            guard !Task.isCancelled, !lock.withLock({ stopped }) else { break }
            lock.withLock { needsReconnect = false }
            do {
                try await openConnection(url: url, playerID: playerID)
                let retryAgain = lock.withLock { () -> Bool in
                    reconnectAttempt = 0
                    if needsReconnect && !stopped {
                        needsReconnect = false
                        return true
                    }
                    if reconnectID == id {
                        reconnectID = nil
                        reconnectTask = nil
                    }
                    return false
                }
                if !retryAgain { return }
            } catch {
            }
        }
        lock.withLock {
            if reconnectID == id {
                needsReconnect = false
                reconnectID = nil
                reconnectTask = nil
            }
        }
    }

    private func nextReconnectDelay() -> Duration {
        let exponent = lock.withLock { () -> Int in
            let current = reconnectAttempt
            reconnectAttempt = min(reconnectAttempt + 1, 10)
            return current
        }
        return min(reconnectBaseDelay * Int64(1 << exponent), reconnectMaxDelay)
    }

    private func connect(url: URL, playerID: String) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue(Self.apiKey, forHTTPHeaderField: "X-Sonos-Api-Key")
        request.setValue("v1.api.smartspeaker.audio", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = session.webSocketTask(with: request)
        let (isStopped, previous) = lock.withLock { () -> (Bool, (URLSessionWebSocketTask?, URLSession?)) in
            guard !stopped else { return (true, (nil, nil)) }
            defer { self.task = task; self.session = session }
            return (false, (self.task, self.session))
        }
        guard !isStopped else {
            session.invalidateAndCancel()
            throw CancellationError()
        }
        previous.0?.cancel(with: .goingAway, reason: nil)
        previous.1?.invalidateAndCancel()
        task.resume()
        do {
            try await task.send(.string(SonosEventParser.subscribeMessage(playerID: playerID)))
        } catch {
            lock.withLock {
                if self.task === task { self.task = nil }
                if self.session === session { self.session = nil }
            }
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            throw error
        }
        receive(on: task, playerID: playerID)
    }

    private func receive(on task: URLSessionWebSocketTask, playerID: String) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                if let event = SonosEventParser.volumeEvent(fromMessage: text, expectedPlayerID: playerID) {
                    self.onEvent(event)
                }
                self.receive(on: task, playerID: playerID)
            case .success(.data(let data)):
                if let event = SonosEventParser.volumeEvent(
                    fromMessage: String(decoding: data, as: UTF8.self), expectedPlayerID: playerID
                ) {
                    self.onEvent(event)
                }
                self.receive(on: task, playerID: playerID)
            case .success:
                self.receive(on: task, playerID: playerID)
            case .failure:
                let shouldDrop = self.lock.withLock { !self.stopped && self.task === task }
                if shouldDrop { self.handleDrop() }
            }
        }
    }

    private func ping() async -> Bool {
        guard let task = lock.withLock({ self.task }), !lock.withLock({ stopped }) else { return false }
        let once = SonosOnce()
        return await withCheckedContinuation { continuation in
            task.sendPing { error in
                if once.claim() { continuation.resume(returning: error == nil) }
            }
        }
    }

    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let ip = lock.withLock { speakerIP }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == ip,
              challenge.protectionSpace.port == Self.eventPort,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        #if canImport(Security)
        guard SonosTLSValidator.isTrustedSonosChain(trust) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        #endif
        return (.useCredential, URLCredential(trust: trust))
    }
}
