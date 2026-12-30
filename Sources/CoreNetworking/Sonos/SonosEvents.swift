import Foundation

/// A volume event from the speaker. Either part can be missing.
public struct SonosVolumeEvent: Sendable, Equatable {
    public var volume: Int?
    public var isMuted: Bool?

    public init(volume: Int? = nil, isMuted: Bool? = nil) {
        self.volume = volume
        self.isMuted = isMuted
    }
}

/// Pure parsing for the speaker's local event connection.
public enum SonosEventParser {
    /// `[{header}, {"_objectType":"playerVolume","volume":24,"muted":false}]` → the level and mute.
    public static func volumeEvent(fromMessage text: String) -> SonosVolumeEvent? {
        guard let data = text.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any], array.count >= 2,
              let header = array[0] as? [String: Any], let body = array[1] as? [String: Any],
              (header["type"] as? String) == "playerVolume" || (body["_objectType"] as? String) == "playerVolume"
        else { return nil }
        let volume = (body["volume"] as? NSNumber)?.intValue
        let muted = (body["muted"] as? NSNumber)?.boolValue
        guard volume != nil || muted != nil else { return nil }
        return SonosVolumeEvent(volume: volume, isMuted: muted)
    }

    /// The subscribe command for a player's volume.
    static func subscribeMessage(playerID: String) -> String {
        #"[{"namespace":"playerVolume:1","command":"subscribe","playerId":"\#(playerID)","cmdId":"1"},{}]"#
    }
}

/// True for the first caller only.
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

/// The speaker's local event connection (`wss://<ip>:1443/websocket/api`, the one the Sonos app uses). Plozz opens it, so
/// nothing has to reach the Apple TV from outside; the speaker pushes each volume or mute change the moment it happens.
public final class SonosVolumeEvents: NSObject, URLSessionDelegate, @unchecked Sendable {
    /// The documented key for the speaker's local control API.
    private static let apiKey = "123e4567-e89b-12d3-a456-426655440000"

    private let onEvent: @Sendable (SonosVolumeEvent) -> Void
    /// Called when the connection drops, so the caller checks quickly again until it is back.
    public var onDrop: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var speakerIP: String?
    private var keepAlive: Task<Void, Never>?
    private var stopped = false

    public init(onEvent: @escaping @Sendable (SonosVolumeEvent) -> Void) {
        self.onEvent = onEvent
    }

    /// Connects and subscribes. Reconnects on its own after a drop until `stop()`, which is final: a start that is
    /// still under way, or has not begun, then throws `CancellationError` instead of opening a connection nobody owns.
    public func start(host: String, playerID: String) async throws {
        let ip = host.split(separator: ":").first.map(String.init) ?? host
        guard let url = URL(string: "wss://\(ip):1443/websocket/api") else { throw SonosError.badResponse }
        lock.withLock { speakerIP = ip }
        do {
            try await connect(url: url, playerID: playerID)
        } catch {
            // The session keeps its delegate (this object) alive until it is invalidated.
            stop()
            throw error
        }
        let keepAlive = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled else { return }
                if await !self.ping() {
                    self.onDrop?()
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    // A failed one is tried again after the next ping.
                    try? await self.connect(url: url, playerID: playerID)
                }
            }
        }
        let isStopped = lock.withLock { () -> Bool in
            if !stopped { self.keepAlive = keepAlive }
            return stopped
        }
        if isStopped {
            keepAlive.cancel()
            throw CancellationError()
        }
    }

    public func stop() {
        let (task, session, keepAlive) = lock.withLock { () -> (URLSessionWebSocketTask?, URLSession?, Task<Void, Never>?) in
            stopped = true
            defer { self.task = nil; self.session = nil; self.keepAlive = nil }
            return (self.task, self.session, self.keepAlive)
        }
        keepAlive?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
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
        try await task.send(.string(SonosEventParser.subscribeMessage(playerID: playerID)))
        receive(on: task)
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                if let event = SonosEventParser.volumeEvent(fromMessage: text) {
                    self.onEvent(event)
                }
                self.receive(on: task)
            case .success(.data(let data)):
                if let event = SonosEventParser.volumeEvent(fromMessage: String(decoding: data, as: UTF8.self)) {
                    self.onEvent(event)
                }
                self.receive(on: task)
            case .success:
                self.receive(on: task)
            case .failure:
                if !self.lock.withLock({ self.stopped }) { self.onDrop?() }
                // The keep-alive notices and reconnects.
            }
        }
    }

    private func ping() async -> Bool {
        guard let task = lock.withLock({ self.task }), !lock.withLock({ stopped }) else { return false }
        // Foundation can call the handler twice when the socket goes away with a ping in flight, and resuming a
        // continuation twice is a crash.
        let once = SonosOnce()
        return await withCheckedContinuation { continuation in
            task.sendPing { error in
                if once.claim() { continuation.resume(returning: error == nil) }
            }
        }
    }

    // MARK: URLSessionDelegate

    /// The speaker's certificate is self-signed. Trust it only for the speaker's own address.
    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let ip = lock.withLock { speakerIP }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == ip, let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}
