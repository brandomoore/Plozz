import Foundation
import Observation
import CoreModels
import CoreNetworking

@MainActor
@Observable
public final class ServerPickerViewModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case validating
        case error(LocalizedStringResource)
    }

    public enum ServerStatus: Equatable, Sendable {
        case onNetwork
        case online
        case offline
        case unknown
    }

    public private(set) var phase: Phase = .idle
    public private(set) var discoveredServers: [MediaServer] = []
    public private(set) var signedInServers: [SignedInServer] = []
    public private(set) var isOnTailscale: Bool = false
    public private(set) var tailscaleIP: String?
    public var manualURLText: String = ""

    private var reachabilityByKey: [String: Bool] = [:]
    private var lanKeys: Set<String> = []

    private let discovery: ServerDiscovering
    private let validator: ServerValidator
    private let provider: ProviderKind
    private var store: LastServerStoring
    private var scanTask: Task<Void, Never>?
    private var reachabilityTask: Task<Void, Never>?
    private var validationGeneration = 0

    public var canSubmitManualURL: Bool {
        phase != .validating && !manualURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    #if canImport(Network)
    public init(
        provider: ProviderKind = .jellyfin,
        discovery: ServerDiscovering? = nil,
        validator: ServerValidator? = nil,
        store: LastServerStoring = UserDefaultsLastServerStore()
    ) {
        self.provider = provider
        if let discovery { self.discovery = discovery }
        else {
            switch provider {
            case .silo: self.discovery = SiloServerDiscovery()
            case .jellyfin: self.discovery = JellyfinCompatibleDiscovery.jellyfin()
            case .emby: self.discovery = JellyfinCompatibleDiscovery.emby()
            default: self.discovery = UDPServerDiscovery(provider: provider)
            }
        }
        self.validator = validator ?? ServerValidator(provider: provider)
        self.store = store
    }
    #else
    public init(
        provider: ProviderKind = .jellyfin,
        discovery: ServerDiscovering,
        validator: ServerValidator? = nil,
        store: LastServerStoring = UserDefaultsLastServerStore()
    ) {
        self.provider = provider
        self.discovery = discovery
        self.validator = validator ?? ServerValidator(provider: provider)
        self.store = store
    }
    #endif

    public var recentServers: [MediaServer] {
        store.recentServers.filter { server in
            server.provider == provider && !signedInServers.contains {
                ServerIdentity.isSame($0.server, server)
            }
        }
    }

    public func setSignedInServers(_ servers: [SignedInServer]) {
        for entry in servers {
            if discoveredServers.contains(where: {
                ServerIdentity.isSame($0, entry.server) && lanKeys.contains(ServerIdentity.key(for: $0))
            }) {
                lanKeys.insert(ServerIdentity.key(for: entry.server))
            }
        }
        signedInServers = servers
        discoveredServers.removeAll { server in
            servers.contains { ServerIdentity.isSame($0.server, server) }
        }
    }

    private var signedInKeys: Set<String> {
        Set(signedInServers.map { ServerIdentity.key(for: $0.server) })
    }

    public var lastServer: MediaServer? { store.lastServer }

    public var lastServerReachable: Bool? {
        guard let last = store.recentServers.first else { return nil }
        switch status(for: last) {
        case .onNetwork, .online: return true
        case .offline: return false
        case .unknown: return nil
        }
    }

    public func status(for server: MediaServer) -> ServerStatus {
        let key = ServerIdentity.key(for: server)
        if lanKeys.contains(key) { return .onNetwork }
        switch reachabilityByKey[key] {
        case .some(true): return .online
        case .some(false): return .offline
        case .none: return .unknown
        }
    }

    public func startScan(timeout: TimeInterval? = nil) {
        stopScan()
        discoveredServers = []
        lanKeys = []
        reachabilityByKey = [:]
        phase = .scanning
        refreshTailscaleState()

        probeKnownServers()

        scanTask = Task { [weak self] in
            guard let self else { return }
            for await server in discovery.discover(timeout: timeout ?? (provider == .silo ? 12 : 6)) {
                if Task.isCancelled { break }
                self.merge(server)
            }
            if !Task.isCancelled, case .scanning = self.phase { self.phase = .idle }
        }
    }

    public func stopScan() {
        validationGeneration += 1
        scanTask?.cancel()
        scanTask = nil
        reachabilityTask?.cancel()
        reachabilityTask = nil
        if case .scanning = phase { phase = .idle }
        if case .validating = phase { phase = .idle }
    }

    private func refreshTailscaleState() {
        tailscaleIP = TailscaleDetector.localTailscaleIP()
        isOnTailscale = tailscaleIP != nil
    }

    private func probeKnownServers() {
        let targets = recentServers + signedInServers.map(\.server)
        guard !targets.isEmpty else { return }
        reachabilityTask = Task { [weak self] in
            guard let self else { return }
            for server in targets {
                if Task.isCancelled { return }
                let key = ServerIdentity.key(for: server)
                if self.lanKeys.contains(key) { continue }
                let reachable = await self.validator.isReachable(server.baseURL)
                if Task.isCancelled { return }
                if self.lanKeys.contains(key) { continue }
                self.reachabilityByKey[key] = reachable
            }
        }
    }

    private func merge(_ server: MediaServer) {
        guard server.provider == provider else { return }
        let key = ServerIdentity.key(for: server)
        lanKeys.insert(key)
        if let known = (signedInServers.map(\.server) + recentServers).first(where: {
            ServerIdentity.isSame($0, server)
        }) {
            lanKeys.insert(ServerIdentity.key(for: known))
            return
        }
        if signedInKeys.contains(key) { return }
        if store.recentServers.contains(where: { ServerIdentity.isSame($0, server) }) { return }
        if !discoveredServers.contains(where: { ServerIdentity.isSame($0, server) }) {
            discoveredServers.append(server)
        }
    }

    @discardableResult
    public func submitManualURL() async -> MediaServer? {
        guard canSubmitManualURL else { return nil }
        let text = manualURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        stopScan()
        let generation = validationGeneration
        phase = .validating
        let reportFailure = provider == .silo ? SiloSetupDiagnostics.shared.begin() : nil
        defer {
            if generation == validationGeneration, phase == .validating { phase = .idle }
        }
        do {
            let server = try await validator.resolveManualAddress(text)
            guard !Task.isCancelled, generation == validationGeneration else { return nil }
            select(server)
            return server
        } catch let failure as SiloSetupFailure {
            guard !Task.isCancelled, generation == validationGeneration else { return nil }
            PlozzLog.auth.error("Silo address validation failed: stage=\(failure.diagnostic.stage.rawValue) reason=\(failure.diagnostic.reason.rawValue) status=\(failure.diagnostic.httpStatus ?? 0)")
            reportFailure?(failure.diagnostic)
            phase = .error(failure.userMessage)
            return nil
        } catch let error as AppError {
            guard !Task.isCancelled, generation == validationGeneration else { return nil }
            phase = .error(error.userMessage)
            return nil
        } catch {
            guard !Task.isCancelled, generation == validationGeneration else { return nil }
            phase = .error(AppError.serverUnreachable.userMessage)
            return nil
        }
    }

    public func select(_ server: MediaServer) {
        stopScan()
        store.remember(server)
        phase = .idle
    }
}
