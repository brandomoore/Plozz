import Foundation
import Synchronization
import CoreModels
import CoreNetworking

public final class PlexConnectionResolver: Sendable {
    public typealias Refresh = @Sendable () async -> [URL]

    private let probe: HTTPClient
    private let deviceProfile: PlexDeviceProfile
    private let token: String
    private let refresh: Refresh?
    private let cellularOnlyPath: @Sendable () -> Bool
    private let onReachable: (@Sendable (URL) -> Void)?
    private let manualCandidates: [URL]

    /// Note what this does NOT buy: `Mutex` is declared `@unchecked Sendable`
    /// `@unchecked` moved into `Mutex`; it was not eliminated. Keep every field
    private struct State {
        var discoveredCandidates: [URL]
        var candidates: [URL]
        var knownBaseURLs: [URL]
        var cached: URL?
        var inFlight: Task<URL, Never>?
        var reachabilityInvalidated = false
        var retired = false
    }

    private let state: Mutex<State>
    private let reachableSeed: URL?

    public init(
        candidates: [URL],
        manualCandidates: [URL] = [],
        deviceProfile: PlexDeviceProfile,
        token: String,
        probe: HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery),
        refresh: Refresh? = nil,
        cellularOnlyPath: @escaping @Sendable () -> Bool = { false },
        reachableSeed: URL? = nil,
        onReachable: (@Sendable (URL) -> Void)? = nil
    ) {
        precondition(!candidates.isEmpty, "PlexConnectionResolver requires at least one candidate URL")
        self.deviceProfile = deviceProfile
        self.token = token
        self.probe = probe
        self.refresh = refresh
        self.cellularOnlyPath = cellularOnlyPath
        self.onReachable = onReachable
        self.manualCandidates = manualCandidates
        self.reachableSeed = reachableSeed
        let all = candidates + manualCandidates
        let seeded = reachableSeed.map { [$0] + all } ?? all
        let prioritized = Self.prioritized(seeded)
        state = Mutex(State(
            discoveredCandidates: Self.prioritized(candidates),
            candidates: prioritized,
            knownBaseURLs: prioritized
        ))
    }

    public var current: URL {
        state.withLock { $0.cached ?? reachableSeed ?? $0.candidates[0] }
    }

    public var knownBaseURLs: [URL] {
        state.withLock { $0.knownBaseURLs }
    }

    /// Retirement and the URL snapshot must share a lock so a late refresh cannot escape the
    /// snapshot or start an authenticated probe after a route edit.
    func retire() -> [URL] {
        let previous = state.withLock { state in
            state.retired = true
            return (state.discoveredCandidates, state.inFlight)
        }
        previous.1?.cancel()
        return previous.0
    }

    private var isRetired: Bool { state.withLock { $0.retired } }

    /// Plex advertises LAN addresses even to remote clients. After a failure, the saved address
    /// cannot establish locality until a probe succeeds.
    public var hasConfirmedReachableConnection: Bool {
        state.withLock { state in
            if state.cached != nil { return true }
            return !state.reachabilityInvalidated && reachableSeed != nil
        }
    }

    /// Read the URL and its confirmation under one lock. A failure between separate reads can
    /// substitute an unproven address for the confirmed one.
    public var confirmedBaseURL: URL? {
        state.withLock { state in
            if let cached = state.cached { return cached }
            guard !state.reachabilityInvalidated else { return nil }
            return reachableSeed
        }
    }

    public func resolved() async -> URL {
        enum Decision {
            case ready(URL)
            case join(Task<URL, Never>)
            case start(Task<URL, Never>)
        }

        let decision: Decision = state.withLock { state in
            if state.retired { return .ready(state.candidates[0]) }
            if let cached = state.cached { return .ready(cached) }
            if !(state.candidates.count > 1 || refresh != nil) {
                let only = state.candidates[0]
                state.cached = only
                return .ready(only)
            }
            if let inFlight = state.inFlight { return .join(inFlight) }
            // Clear `inFlight` before returning the result. A waiter can report failure
            // and retry before the task’s creator resumes, otherwise getting the same
            // dead URL.
            let task = Task<URL, Never> {
                let url = await self.performResolve()
                self.state.withLock { $0.inFlight = nil }
                return url
            }
            state.inFlight = task
            return .start(task)
        }

        switch decision {
        case let .ready(url):
            return url
        case let .join(task):
            return await task.value
        case let .start(task):
            return await task.value
        }
    }

    public func reportFailure(_ url: URL) {
        state.withLock { state in
            if state.cached == url {
                state.cached = nil
                state.reachabilityInvalidated = true
            }
        }
    }

    private func performResolve() async -> URL {
        let snapshot = currentCandidates()
        if let reachable = await firstReachable(among: snapshot) {
            store(reachable)
            return reachable
        }
        if let refresh, !isRetired, !Task.isCancelled {
            let fresh = await refresh()
            let ordered = fresh.isEmpty ? currentCandidates() : replaceCandidates(fresh)
            if let ordered {
                if let reachable = await firstReachable(among: ordered) {
                    store(reachable)
                    return reachable
                }
            }
        }
        return state.withLock { state in
            state.reachabilityInvalidated = true
            return state.candidates[0]
        }
    }

    private func firstReachable(among urls: [URL]) async -> URL? {
        guard !urls.isEmpty else { return nil }
        let byTier = Dictionary(grouping: urls) { SourceLocalityClassifier.classify(url: $0) }
        let tiers: [SourceLocality] = cellularOnlyPath()
            ? [.remote, .unknown, .local]
            : [.local, .unknown, .remote]
        for tier in tiers {
            guard !isRetired, !Task.isCancelled else { return nil }
            guard let tierURLs = byTier[tier], !tierURLs.isEmpty else { continue }
            // Docker bridges and home LAN addresses both classify as local, so racing
            // the whole tier can let a bridge win.
            let byRank = Dictionary(grouping: tierURLs) { Self.rank($0) }
            for rank in byRank.keys.sorted() {
                guard !isRetired, !Task.isCancelled else { return nil }
                guard let group = byRank[rank], !group.isEmpty else { continue }
                if let seed = reachableSeed,
                   group.contains(where: { $0.absoluteString == seed.absoluteString }) {
                    if await probeReachable(seed) { return seed }
                    let rest = group.filter { $0.absoluteString != seed.absoluteString }
                    if !rest.isEmpty, let reachable = await raceReachable(among: rest) { return reachable }
                    continue
                }
                if let reachable = await raceReachable(among: group) { return reachable }
            }
        }
        return nil
    }

    private func raceReachable(among urls: [URL]) async -> URL? {
        guard urls.count > 1 else {
            return await probeReachable(urls[0]) ? urls[0] : nil
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            let race = ProbeRace(remaining: urls.count, continuation: continuation)
            for url in urls {
                let task = Task { [weak self] in
                    let reachable = await self?.probeReachable(url) ?? false
                    race.report(reachable ? url : nil)
                }
                race.track(task)
            }
        }
    }

    private func probeReachable(_ url: URL) async -> Bool {
        guard !isRetired, !Task.isCancelled else { return false }
        let endpoint = Endpoint(path: "/identity", headers: deviceProfile.headers(token: token),
                                redirectPolicy: .sameOrigin)
        do {
            _ = try await HTTPResponseDiagnostics.$route.withValue(.serverDiscovery) {
                try await probe.send(endpoint, baseURL: url)
            }
            return true
        } catch {
            return false
        }
    }

    private func currentCandidates() -> [URL] {
        state.withLock { $0.candidates }
    }

    private func replaceCandidates(_ discovered: [URL]) -> [URL]? {
        state.withLock { state in
            guard !state.retired else { return nil }
            state.discoveredCandidates = Self.prioritized(discovered)
            let urls = Self.prioritized(discovered + manualCandidates)
            state.candidates = urls
            var seen = Set(state.knownBaseURLs.map(\.absoluteString))
            state.knownBaseURLs.append(contentsOf: urls.filter {
                seen.insert($0.absoluteString).inserted
            })
            return urls
        }
    }

    private func store(_ url: URL) {
        let stored = state.withLock { state in
            guard !state.retired else { return false }
            state.cached = url
            state.reachabilityInvalidated = false
            if !state.knownBaseURLs.contains(where: {
                $0.absoluteString == url.absoluteString
            }) {
                state.knownBaseURLs.append(url)
            }
            return true
        }
        if stored { onReachable?(url) }
    }

    // MARK: Candidate ordering

    static func prioritized(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0.absoluteString).inserted }
        return unique.enumerated()
            .sorted { lhs, rhs in
                let rl = rank(lhs.element), rr = rank(rhs.element)
                if rl != rr { return rl < rr }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func rank(_ url: URL) -> Int {
        guard let octets = leadingIPv4(url.host) else {
            return 2 // hostname (relay / Tailscale / manually-entered) — medium priority
        }
        switch (octets[0], octets[1]) {
        case (192, 168), (10, _):
            return 0 // home LAN — try first
        case (172, 16...31):
            return 3 // 172.16/12 — almost always a Docker bridge on a home network
        default:
            return 4 // public / relay address
        }
    }

    private static func leadingIPv4(_ host: String?) -> [Int]? {
        guard let host else { return nil }
        let firstLabel = host.split(separator: ".").first.map(String.init) ?? host
        for separator in [".", "-"] as [Character] {
            let parts = (separator == "." ? host : firstLabel).split(separator: separator).map(String.init)
            if parts.count == 4, let octets = octetsIfValid(parts) { return octets }
        }
        return nil
    }

    private static func octetsIfValid(_ parts: [String]) -> [Int]? {
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return octets
    }
}

private final class ProbeRace: Sendable {
    private struct State {
        var remaining: Int
        var finished = false
        var continuation: CheckedContinuation<URL?, Never>?
        var tasks: [Task<Void, Never>] = []
    }

    private struct Outcome {
        var losers: [Task<Void, Never>] = []
        var continuation: CheckedContinuation<URL?, Never>?
        var result: URL?
    }

    private let state: Mutex<State>

    init(remaining: Int, continuation: CheckedContinuation<URL?, Never>) {
        state = Mutex(State(remaining: remaining, continuation: continuation))
    }

    func track(_ task: Task<Void, Never>) {
        let alreadyFinished = state.withLock { state -> Bool in
            if state.finished { return true }
            state.tasks.append(task)
            return false
        }
        if alreadyFinished { task.cancel() }
    }

    func report(_ url: URL?) {
        let outcome: Outcome? = state.withLock { state in
            guard !state.finished else { return nil }
            if let url {
                state.finished = true
                defer { state.continuation = nil; state.tasks = [] }
                return Outcome(
                    losers: state.tasks,
                    continuation: state.continuation,
                    result: url
                )
            }
            state.remaining -= 1
            guard state.remaining <= 0 else { return nil }
            state.finished = true
            defer { state.continuation = nil; state.tasks = [] }
            return Outcome(continuation: state.continuation, result: nil)
        }
        guard let outcome else { return }
        outcome.losers.forEach { $0.cancel() }
        outcome.continuation?.resume(returning: outcome.result)
    }
}
