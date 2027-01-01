import CoreModels
import Foundation
import Observation

public enum LiveTVChannelScanError: Error, Equatable, Sendable {
    case ineligibleChannel
    case invalidCatalog
    case sourceUnavailable
    case healthLoadFailed
    case healthSaveFailed
}

public struct LiveTVChannelScanUnprobeable: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let sourceID: String
    public let streamIdentity: String
    public let reason: LiveTVChannelHealthReason

    fileprivate init(
        channel: LiveTVChannel, sourceIdentity: String,
        reason: LiveTVChannelHealthReason, allowsHTTP: Bool, allowsLocalNetwork: Bool
    ) {
        id = channel.id
        name = channel.name
        sourceID = channel.playlistSourceID ?? ""
        self.reason = reason
        let headers = channel.httpHeaders.sorted {
            let left = $0.key.lowercased()
            let right = $1.key.lowercased()
            return left == right ? $0.key < $1.key : left < right
        }
            .flatMap { [$0.key.lowercased(), $0.value] }
        streamIdentity = LiveTVChannelHealthIdentity.digest(
            [sourceIdentity, reason.rawValue, channel.streamURL?.absoluteString ?? "",
             String(allowsHTTP), String(allowsLocalNetwork)] + headers
        )
    }
}

extension LiveTVChannelScanUnprobeable: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "LiveTVChannelScanUnprobeable(\(streamIdentity), \(reason.rawValue))" }
    public var debugDescription: String { description }
}

public struct LiveTVServerChannelScanTarget: Identifiable, Equatable, Sendable {
    public let id: String
    public let sourceID: String
    public let name: String
    public let providerChannelID: String
    public let streamIdentity: String
    public let qualitySourceID: String
    public let claimsUltraHD: Bool

    public init(
        id: String,
        sourceID: String,
        name: String,
        providerChannelID: String,
        accountID: String,
        qualitySourceID: String,
        claimsUltraHD: Bool = false
    ) {
        self.id = id
        self.sourceID = sourceID
        self.name = name
        self.providerChannelID = providerChannelID
        self.qualitySourceID = qualitySourceID
        self.claimsUltraHD = claimsUltraHD
        streamIdentity = LiveTVChannelHealthIdentity.digest(["server", sourceID, accountID, providerChannelID])
    }
}

public struct LiveTVScanFilterOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let channelIDs: Set<String>

    public init(id: String, name: String, channelIDs: Set<String>) {
        self.id = id
        self.name = name
        self.channelIDs = channelIDs
    }
}

public struct LiveTVChannelScanSource: Sendable {
    public let id: String
    public let generation: String
    public let targets: [LiveTVChannelScanTarget]
    public let serverTargets: [LiveTVServerChannelScanTarget]
    public let unprobeableChannels: [LiveTVChannelScanUnprobeable]
    fileprivate let serverProvider: (any ServerLiveTVProviding)?
    public let maxConcurrentProbes: Int?
    public var channelCount: Int { targets.count + serverTargets.count + unprobeableChannels.count }
    fileprivate let signature: String
    fileprivate var channelIdentities: [(id: String, streamIdentity: String)] {
        targets.map { ($0.id, $0.streamIdentity) }
            + serverTargets.map { ($0.id, $0.streamIdentity) }
            + unprobeableChannels.map { ($0.id, $0.streamIdentity) }
    }
    fileprivate var channelNames: [String] {
        targets.map(\.name) + serverTargets.map(\.name) + unprobeableChannels.map(\.name)
    }

    public init(id: String, generation: String, targets: [LiveTVChannelScanTarget]) throws {
        try self.init(
            id: id, generation: generation, targets: targets, serverTargets: [],
            unprobeableChannels: [], serverProvider: nil, maxConcurrentProbes: nil
        )
    }

    public init(
        serverSource: LiveTVServerSource,
        channels: [LiveTVChannel],
        references: [String: LiveTVServerChannelReference],
        provider: any ServerLiveTVProviding
    ) throws {
        guard serverSource.isEnabled, provider.supportsLiveTVChannelScanning else {
            throw LiveTVChannelScanError.sourceUnavailable
        }
        let sourceIdentity = LiveTVChannelHealthIdentity.digest(["server", serverSource.id, serverSource.accountID])
        var serverTargets: [LiveTVServerChannelScanTarget] = []
        for channel in channels where channel.playlistSourceID == serverSource.id {
            try Task.checkCancellation()
            guard let ref = references[channel.id], ref.sourceID == serverSource.id else { continue }
            let effectiveTags = channel.tags.isEmpty
                ? IPTVChannelName.split(channel.name, groups: channel.groups ?? []).tags
                : channel.tags
            serverTargets.append(LiveTVServerChannelScanTarget(
                id: channel.id,
                sourceID: serverSource.id,
                name: channel.name,
                providerChannelID: ref.channelID,
                accountID: serverSource.accountID,
                qualitySourceID: channel.qualityKey.sourceID,
                claimsUltraHD: effectiveTags.contains(where: \.isUltraHighDefinition)
            ))
        }
        try self.init(
            id: serverSource.id,
            generation: sourceIdentity,
            targets: [],
            serverTargets: serverTargets,
            unprobeableChannels: [],
            serverProvider: provider,
            maxConcurrentProbes: max(1, provider.maxConcurrentLiveTVChannelProbes)
        )
    }

    private init(
        id: String,
        generation: String,
        targets: [LiveTVChannelScanTarget],
        serverTargets: [LiveTVServerChannelScanTarget],
        unprobeableChannels: [LiveTVChannelScanUnprobeable],
        serverProvider: (any ServerLiveTVProviding)?,
        maxConcurrentProbes: Int?
    ) throws {
        let ids = targets.map(\.id) + serverTargets.map(\.id) + unprobeableChannels.map(\.id)
        guard !id.isEmpty, !generation.isEmpty, ids.count <= LiveTVChannelScanCoordinator.maximumChannels,
              targets.allSatisfy({ $0.sourceID == id }),
              serverTargets.allSatisfy({ $0.sourceID == id }),
              unprobeableChannels.allSatisfy({ $0.sourceID == id }),
              Set(ids).count == ids.count else {
            throw LiveTVChannelScanError.invalidCatalog
        }
        self.id = id
        self.generation = generation
        self.targets = targets
        self.serverTargets = serverTargets
        self.unprobeableChannels = unprobeableChannels
        self.serverProvider = serverProvider
        self.maxConcurrentProbes = maxConcurrentProbes
        signature = LiveTVChannelHealthIdentity.digest(
            [id, generation] + targets.flatMap { [$0.id, $0.streamIdentity] } +
                serverTargets.flatMap { [$0.id, $0.streamIdentity] } +
                unprobeableChannels.flatMap { [$0.id, $0.streamIdentity] }
        )
    }

    public init(
        source: LiveTVPlaylistSource,
        channels: [LiveTVChannel],
        additionalAllowedOrigins: Set<NetworkOrigin> = [],
        allowsHTTP: Bool = false,
        allowsLocalNetwork: Bool = false,
        hasCredentialedSourceContext: Bool = false
    ) throws {
        try source.validate()
        guard source.isEnabled else { throw LiveTVChannelScanError.sourceUnavailable }
        let credentialedSource = hasCredentialedSourceContext ||
            LiveTVScanCredentialContext.mayRequireCredentials(source.playlistURL)
        let sourceIdentity = LiveTVChannelHealthIdentity.digest(
            [source.id, source.playlistURL.absoluteString, String(credentialedSource)]
        )
        var targets: [LiveTVChannelScanTarget] = []
        var unprobeable: [LiveTVChannelScanUnprobeable] = []
        for channel in channels where channel.source == .iptv && channel.playlistSourceID == source.id {
            try Task.checkCancellation()
            guard let url = channel.streamURL,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                unprobeable.append(LiveTVChannelScanUnprobeable(
                    channel: channel, sourceIdentity: sourceIdentity, reason: .unsupportedMedia,
                    allowsHTTP: allowsHTTP, allowsLocalNetwork: allowsLocalNetwork
                ))
                continue
            }
            do {
                let policy = try LiveTVScanOriginPolicy(
                    streamURL: url, headers: channel.httpHeaders,
                    additionalAllowedOrigins: additionalAllowedOrigins,
                    allowsHTTP: allowsHTTP, allowsLocalNetwork: allowsLocalNetwork
                )
                targets.append(try LiveTVChannelScanTarget(
                    channel: channel, policy: policy, sourceIdentity: sourceIdentity,
                    hasCredentialedSourceContext: credentialedSource
                ))
            } catch LiveTVScanTransportError.unsafeOrigin {
                unprobeable.append(LiveTVChannelScanUnprobeable(
                    channel: channel, sourceIdentity: sourceIdentity, reason: .unsafeOrigin,
                    allowsHTTP: allowsHTTP, allowsLocalNetwork: allowsLocalNetwork
                ))
            }
        }
        let identities = targets.map { ($0.id, $0.streamIdentity) } + unprobeable.map { ($0.id, $0.streamIdentity) }
        let revision = LiveTVChannelHealthIdentity.digest(
            [sourceIdentity] + identities.sorted { $0.0 < $1.0 }.flatMap { [$0.0, $0.1] }
        )
        try self.init(
            id: source.id, generation: revision, targets: targets, serverTargets: [],
            unprobeableChannels: unprobeable, serverProvider: nil, maxConcurrentProbes: nil
        )
    }
}

extension LiveTVChannelScanSource: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "LiveTVChannelScanSource(channels: \(channelCount))" }
    public var debugDescription: String { description }
}

public struct LiveTVChannelScanProgress: Equatable, Sendable {
    public let sourceID: String
    public let total: Int
    public var completed: Int
    public var reachable: Int
    public var unavailable: Int
    public var uncertain: Int
    public var offlinePlaceholders: Int = 0
    public var discoveredLabels: [LiveChannelResolutionLabel: Int] = [:]
    public var certified4K: Int = 0
    public var uncertified4K: Int = 0
    public var currentChannelName: String? = nil
    public var isCancelled: Bool
    public var isFinished: Bool

    public var fraction: Double { total == 0 ? 0 : Double(completed) / Double(total) }

    public var orderedDiscoveredLabels: [(label: LiveChannelResolutionLabel, count: Int)] {
        let order: [LiveChannelResolutionLabel] = [.ultraHD, .fullHD, .hd, .sd]
        return order.compactMap { label in
            guard let count = discoveredLabels[label], count > 0 else { return nil }
            return (label, count)
        }
    }
}

public struct LiveTVChannelScanRow: Identifiable, Equatable, Sendable {
    public enum Certification: Equatable, Sendable {
        case certified4K
        case uncertified4K
    }

    public let id: String
    public let name: String
    public let status: LiveTVChannelHealthStatus
    public let reason: LiveTVChannelHealthReason
    public let isScanHidden: Bool
    public let checkedAt: Date?
    public let measuredLabel: LiveChannelResolutionLabel?
    public let measuredWidth: Int?
    public let measuredHeight: Int?
    public let measuredBitrateKbps: Int?
    public let claimsUltraHD: Bool
    public let isCertified4K: Bool
    public let certified4KAt: Date?

    public var certification: Certification? {
        if isCertified4K || (status == .reachable && measuredLabel?.isUltraHD == true) {
            return .certified4K
        }
        if status == .reachable, claimsUltraHD, let label = measuredLabel, !label.isUltraHD {
            return .uncertified4K
        }
        return nil
    }

    public init(
        id: String,
        name: String,
        status: LiveTVChannelHealthStatus,
        reason: LiveTVChannelHealthReason,
        isScanHidden: Bool,
        checkedAt: Date? = nil,
        measuredLabel: LiveChannelResolutionLabel? = nil,
        measuredWidth: Int? = nil,
        measuredHeight: Int? = nil,
        measuredBitrateKbps: Int? = nil,
        claimsUltraHD: Bool = false,
        isCertified4K: Bool = false,
        certified4KAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.reason = reason
        self.isScanHidden = isScanHidden
        self.checkedAt = checkedAt
        self.measuredLabel = measuredLabel
        self.measuredWidth = measuredWidth
        self.measuredHeight = measuredHeight
        self.measuredBitrateKbps = measuredBitrateKbps
        self.claimsUltraHD = claimsUltraHD
        self.isCertified4K = isCertified4K
        self.certified4KAt = certified4KAt
    }
}

final class LiveTVChannelHealthWriter: @unchecked Sendable {
    private let store: any LiveTVChannelHealthStoring
    private let writing = NSLock()
    private let counting = NSLock()
    private var issued = 0
    private var newest = 0

    init(store: any LiveTVChannelHealthStoring) { self.store = store }

    func nextGeneration() -> Int { counting.withLock { issued += 1; return issued } }

    func load() -> Result<[LiveTVChannelHealthRecord], any Error> {
        writing.withLock { Result { try store.load() } }
    }

    func save(_ records: [LiveTVChannelHealthIdentity: LiveTVChannelHealthRecord], generation: Int) throws {
        try writing.withLock {
            guard generation > newest else { return }
            try store.save(Array(records.values))
            newest = generation
        }
    }
}

@MainActor
@Observable
public final class LiveTVChannelScanCoordinator {
    public static let maximumChannels = 250_000
    public private(set) var progress: LiveTVChannelScanProgress?
    public private(set) var scanHiddenChannelIDs: Set<String> = []
    public private(set) var issue: LiveTVChannelScanError?
    public private(set) var sourceIDs: Set<String> = []
    public private(set) var isPreparingCatalog = false
    public private(set) var resultsRevision = 0
    public var isScanning: Bool { progress.map { !$0.isFinished && !$0.isCancelled } ?? false }

    @ObservationIgnored private let store: LiveTVChannelHealthWriter
    @ObservationIgnored private let probe: any LiveTVChannelProbing
    @ObservationIgnored private let qualityStore: LiveChannelMeasuredQualityStore
    @ObservationIgnored private let limits: LiveTVChannelScanLimits
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var profileID: String?
    @ObservationIgnored private var sources: [String: LiveTVChannelScanSource] = [:]
    @ObservationIgnored private var healthIdentities: [String: [String: LiveTVChannelHealthIdentity]] = [:]
    @ObservationIgnored private var records: [LiveTVChannelHealthIdentity: LiveTVChannelHealthRecord] = [:]
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var runID = UUID()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var pendingWrites = 0
    @ObservationIgnored private var lastSavedAt: Date?
    @ObservationIgnored private var backgroundSave: Task<Void, Never>?
    private static let saveInterval: TimeInterval = 600
    @ObservationIgnored private var restoredDuringRun: Set<LiveTVChannelHealthIdentity> = []

    public init(
        store: any LiveTVChannelHealthStoring = LiveTVChannelHealthStore(),
        probe: (any LiveTVChannelProbing)? = nil,
        qualityStore: LiveChannelMeasuredQualityStore = .shared,
        limits: LiveTVChannelScanLimits = .init(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = LiveTVChannelHealthWriter(store: store)
        self.probe = probe ?? LiveTVChannelProbe(limits: limits, now: now)
        self.qualityStore = qualityStore
        self.limits = limits
        self.now = now
    }

    deinit { run?.cancel() }

    public func bind(profileID: String, sources: [LiveTVChannelScanSource]) throws {
        do {
            try bind(Self.prepareCatalog(profileID: profileID, sources: sources))
        } catch {
            if error as? LiveTVChannelScanError == .invalidCatalog {
                deactivate()
                issue = .invalidCatalog
            }
            throw error
        }
    }

    struct PreparedCatalog: Sendable {
        let profileID: String
        let sources: [String: LiveTVChannelScanSource]
        let healthIdentities: [String: [String: LiveTVChannelHealthIdentity]]
        var savedRecords: Result<[LiveTVChannelHealthRecord], any Error>?
    }

    nonisolated func loadSavedRecords() -> Result<[LiveTVChannelHealthRecord], any Error> { store.load() }

    nonisolated static func prepareCatalog(
        profileID: String, sources: [LiveTVChannelScanSource]
    ) throws -> PreparedCatalog {
        try Task.checkCancellation()
        guard !profileID.isEmpty, Set(sources.map(\.id)).count == sources.count,
              sources.reduce(0, { $0 + $1.channelCount }) <= Self.maximumChannels,
              Set(sources.flatMap { $0.channelIdentities.map(\.id) }).count == sources.reduce(0, { $0 + $1.channelCount })
        else {
            throw LiveTVChannelScanError.invalidCatalog
        }
        let newSources = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        let identities = try newSources.mapValues { source in
            try Dictionary(uniqueKeysWithValues: source.channelIdentities.map { channel in
                try Task.checkCancellation()
                return (channel.id, Self.makeIdentity(
                    profileID: profileID, source: source,
                    channelID: channel.id, streamIdentity: channel.streamIdentity
                ))
            })
        }
        return PreparedCatalog(profileID: profileID, sources: newSources, healthIdentities: identities)
    }

    func beginCatalogPreparation() {
        deactivate()
        isPreparingCatalog = true
    }

    func bind(_ prepared: PreparedCatalog) throws {
        defer { isPreparingCatalog = false }
        let profileID = prepared.profileID
        let newSources = prepared.sources
        let unchanged = self.profileID == profileID &&
            self.sources.mapValues(\.signature) == newSources.mapValues(\.signature)
        if unchanged && loaded {
            let renamed = self.sources.mapValues(\.channelNames) != newSources.mapValues(\.channelNames)
            self.sources = newSources
            if renamed { resultsRevision += 1 }
            return
        }
        cancel()
        progress = nil
        self.profileID = profileID
        self.sources = newSources
        healthIdentities = prepared.healthIdentities
        sourceIDs = Set(newSources.keys)
        scanHiddenChannelIDs = []
        do {
            let saved = try (prepared.savedRecords ?? store.load()).get()
            guard Set(saved.map(\.identity)).count == saved.count else {
                throw LiveTVChannelScanError.healthLoadFailed
            }
            records = Dictionary(uniqueKeysWithValues: saved.map { ($0.identity, $0) })
            pendingWrites = 0
            loaded = true
            issue = nil
            refreshHidden()
        } catch {
            records = [:]
            pendingWrites = 0
            loaded = false
            issue = .healthLoadFailed
            resultsRevision += 1
            throw LiveTVChannelScanError.healthLoadFailed
        }
        resultsRevision += 1
    }

    public func invalidate(sourceID: String) {
        if progress?.sourceID == sourceID { cancel() }
        sources.removeValue(forKey: sourceID)
        healthIdentities.removeValue(forKey: sourceID)
        sourceIDs.remove(sourceID)
        refreshHidden()
        resultsRevision += 1
    }

    public func deactivate() {
        cancel()
        isPreparingCatalog = false
        profileID = nil
        sources = [:]
        healthIdentities = [:]
        sourceIDs = []
        records = [:]
        pendingWrites = 0
        progress = nil
        scanHiddenChannelIDs = []
        loaded = false
        resultsRevision += 1
    }

    public func canScan(sourceID: String) -> Bool {
        _ = resultsRevision
        return loaded && (sources[sourceID]?.channelCount ?? 0) > 0
    }

    public func hasResults(sourceID: String) -> Bool { !results(sourceID: sourceID).isEmpty }

    public func matchingChannelCount(sourceID: String, onlyChannelIDs: Set<String>?) -> Int {
        _ = resultsRevision
        guard loaded, let source = sources[sourceID] else { return 0 }
        guard let onlyChannelIDs else { return source.channelCount }
        return source.targets.count(where: { onlyChannelIDs.contains($0.id) })
            + source.serverTargets.count(where: { onlyChannelIDs.contains($0.id) })
            + source.unprobeableChannels.count(where: { onlyChannelIDs.contains($0.id) })
    }

    public func checkedChannelCount(sourceID: String, onlyChannelIDs: Set<String>?) -> Int {
        _ = resultsRevision
        guard loaded, let profileID, let source = sources[sourceID] else { return 0 }
        var count = 0
        for target in source.targets where onlyChannelIDs?.contains(target.id) ?? true {
            if records[identity(profileID: profileID, source: source, target: target)] != nil { count += 1 }
        }
        for target in source.serverTargets where onlyChannelIDs?.contains(target.id) ?? true {
            if records[identity(profileID: profileID, source: source, serverTarget: target)] != nil { count += 1 }
        }
        for channel in source.unprobeableChannels where onlyChannelIDs?.contains(channel.id) ?? true {
            if records[identity(profileID: profileID, source: source, unprobeable: channel)] != nil { count += 1 }
        }
        return count
    }

    public func uncheckedChannelCount(sourceID: String, onlyChannelIDs: Set<String>?) -> Int {
        max(0, matchingChannelCount(sourceID: sourceID, onlyChannelIDs: onlyChannelIDs)
            - checkedChannelCount(sourceID: sourceID, onlyChannelIDs: onlyChannelIDs))
    }

    public func savePendingResults() {
        flush()
    }

    @discardableResult
    public func start(sourceID: String, onlyChannelIDs: Set<String>? = nil, resume: Bool = false) -> Bool {
        guard loaded, let profileID, let source = sources[sourceID], source.channelCount > 0 else {
            issue = loaded ? .sourceUnavailable : .healthLoadFailed
            return false
        }
        let allTargets = onlyChannelIDs.map { ids in source.targets.filter { ids.contains($0.id) } } ?? source.targets
        let allServerTargets = onlyChannelIDs.map { ids in source.serverTargets.filter { ids.contains($0.id) } } ?? source.serverTargets
        let allUnprobeable = onlyChannelIDs.map { ids in source.unprobeableChannels.filter { ids.contains($0.id) } } ?? source.unprobeableChannels
        let total = allTargets.count + allServerTargets.count + allUnprobeable.count
        guard total > 0 else {
            issue = .sourceUnavailable
            return false
        }

        let filteredTargets: [LiveTVChannelScanTarget]
        let filteredServerTargets: [LiveTVServerChannelScanTarget]
        let filteredUnprobeable: [LiveTVChannelScanUnprobeable]
        var seededProgress = LiveTVChannelScanProgress(
            sourceID: sourceID, total: total, completed: 0,
            reachable: 0, unavailable: 0, uncertain: 0,
            isCancelled: false, isFinished: false
        )

        if resume {
            var remainingTargets: [LiveTVChannelScanTarget] = []
            for target in allTargets {
                let key = identity(profileID: profileID, source: source, target: target)
                if let record = records[key] {
                    Self.accumulate(record: record, claimsUltraHD: false, isCertified4K: false, into: &seededProgress)
                } else {
                    remainingTargets.append(target)
                }
            }
            var remainingServerTargets: [LiveTVServerChannelScanTarget] = []
            for target in allServerTargets {
                let key = identity(profileID: profileID, source: source, serverTarget: target)
                if let record = records[key] {
                    let certified = qualityStore.isCertified4K(sourceID: target.qualitySourceID, channelID: target.id)
                    Self.accumulate(
                        record: record,
                        claimsUltraHD: target.claimsUltraHD,
                        isCertified4K: certified,
                        into: &seededProgress
                    )
                } else {
                    remainingServerTargets.append(target)
                }
            }
            var remainingUnprobeable: [LiveTVChannelScanUnprobeable] = []
            for channel in allUnprobeable {
                let key = identity(profileID: profileID, source: source, unprobeable: channel)
                if let record = records[key] {
                    Self.accumulate(record: record, claimsUltraHD: false, isCertified4K: false, into: &seededProgress)
                } else {
                    remainingUnprobeable.append(channel)
                }
            }
            filteredTargets = remainingTargets
            filteredServerTargets = remainingServerTargets
            filteredUnprobeable = remainingUnprobeable
            guard !filteredTargets.isEmpty || !filteredServerTargets.isEmpty || !filteredUnprobeable.isEmpty else {
                seededProgress.isFinished = true
                progress = seededProgress
                return true
            }
        } else {
            filteredTargets = allTargets
            filteredServerTargets = allServerTargets
            filteredUnprobeable = allUnprobeable
        }

        cancel()
        guard issue != .healthSaveFailed else { return false }
        issue = nil
        let token = UUID()
        runID = token
        restoredDuringRun = []
        for channel in filteredUnprobeable {
            let key = identity(profileID: profileID, source: source, unprobeable: channel)
            records[key] = LiveTVChannelHealthRecord(
                identity: key, status: .uncertain, reason: channel.reason,
                checkedAt: now(), isScanHidden: false
            )
            pendingWrites += 1
            seededProgress.completed += 1
            seededProgress.uncertain += 1
        }
        progress = seededProgress
        if !filteredUnprobeable.isEmpty { resultsRevision += 1 }

        if let serverProvider = source.serverProvider, !filteredServerTargets.isEmpty {
            let concurrency = max(1, min(limits.concurrentChannels, source.maxConcurrentProbes ?? 1))
            run = Task { [weak self] in
                var interrupted = false
                await withTaskGroup(of: (LiveTVServerChannelScanTarget, ServerLiveTVChannelProbeResult?).self) { group in
                    var index = 0
                    for _ in 0..<min(concurrency, filteredServerTargets.count) {
                        let target = filteredServerTargets[index]
                        index += 1
                        self?.progress?.currentChannelName = target.name
                        group.addTask { (target, await Self.checkServer(target, provider: serverProvider)) }
                    }
                    while let (target, result) = await group.next() {
                        guard !Task.isCancelled,
                              self?.accepts(token: token, profileID: profileID, source: source) == true else {
                            group.cancelAll()
                            return
                        }
                        guard let result else {
                            interrupted = true
                            group.cancelAll()
                            return
                        }
                        self?.acceptServer(result, target: target, source: source, profileID: profileID)
                        if self?.issue == .healthSaveFailed {
                            group.cancelAll()
                            self?.finish(token: token, cancelled: true)
                            return
                        }
                        if index < filteredServerTargets.count {
                            let next = filteredServerTargets[index]
                            index += 1
                            self?.progress?.currentChannelName = next.name
                            group.addTask { (next, await Self.checkServer(next, provider: serverProvider)) }
                        }
                    }
                }
                self?.finish(token: token, cancelled: Task.isCancelled || interrupted)
            }
            return true
        }

        let probe = self.probe
        let concurrency = limits.concurrentChannels
        run = Task { [weak self] in
            var interrupted = false
            await withTaskGroup(of: (LiveTVChannelScanTarget, LiveTVChannelProbeResult?).self) { group in
                var index = 0
                for _ in 0..<min(concurrency, filteredTargets.count) {
                    let target = filteredTargets[index]
                    index += 1
                    self?.progress?.currentChannelName = target.name
                    group.addTask { (target, await Self.check(target, probe: probe)) }
                }
                while let (target, result) = await group.next() {
                    guard !Task.isCancelled,
                          self?.accepts(token: token, profileID: profileID, source: source) == true else {
                        group.cancelAll()
                        return
                    }
                    guard let result else {
                        interrupted = true
                        group.cancelAll()
                        return
                    }
                    self?.accept(result, target: target, source: source, profileID: profileID)
                    if self?.issue == .healthSaveFailed {
                        group.cancelAll()
                        self?.finish(token: token, cancelled: true)
                        return
                    }
                    if index < filteredTargets.count {
                        let next = filteredTargets[index]
                        index += 1
                        self?.progress?.currentChannelName = next.name
                        group.addTask { (next, await Self.check(next, probe: probe)) }
                    }
                }
            }
            self?.finish(token: token, cancelled: Task.isCancelled || interrupted)
        }
        return true
    }

    public func cancel() {
        runID = UUID()
        run?.cancel()
        run = nil
        if isScanning {
            progress?.currentChannelName = nil
            progress?.isCancelled = true
        }
        flush()
    }

    public func waitUntilFinished() async {
        await run?.value
    }

    public func restore(channelID: String) {
        guard let profileID else { return }
        for source in sources.values {
            if let target = source.targets.first(where: { $0.id == channelID }) {
                let key = identity(profileID: profileID, source: source, target: target)
                restoredDuringRun.insert(key)
                if let record = records[key], record.isScanHidden {
                    records[key] = record.restored()
                    pendingWrites += 1
                }
            }
            if let serverTarget = source.serverTargets.first(where: { $0.id == channelID }) {
                let key = identity(profileID: profileID, source: source, serverTarget: serverTarget)
                restoredDuringRun.insert(key)
                if let record = records[key], record.isScanHidden {
                    records[key] = record.restored()
                    pendingWrites += 1
                }
            }
        }
        flush()
    }

    public func restoreAll(sourceID: String) {
        guard let profileID, let source = sources[sourceID] else { return }
        for target in source.targets {
            let key = identity(profileID: profileID, source: source, target: target)
            restoredDuringRun.insert(key)
            if let record = records[key], record.isScanHidden {
                records[key] = record.restored()
                pendingWrites += 1
            }
        }
        for serverTarget in source.serverTargets {
            let key = identity(profileID: profileID, source: source, serverTarget: serverTarget)
            restoredDuringRun.insert(key)
            if let record = records[key], record.isScanHidden {
                records[key] = record.restored()
                pendingWrites += 1
            }
        }
        flush()
    }

    public func results(sourceID: String) -> [LiveTVChannelScanRow] {
        _ = resultsRevision
        guard let profileID, let source = sources[sourceID] else { return [] }
        let probed: [LiveTVChannelScanRow] = source.targets.compactMap { target in
            let key = identity(profileID: profileID, source: source, target: target)
            guard let record = records[key] else { return nil }
            return LiveTVChannelScanRow(
                id: target.id, name: target.name, status: record.status,
                reason: record.reason, isScanHidden: scanHiddenChannelIDs.contains(target.id),
                checkedAt: record.checkedAt,
                measuredLabel: qualityStore.label(sourceID: target.sourceID, channelID: target.id)
            )
        }
        let serverProbed: [LiveTVChannelScanRow] = source.serverTargets.compactMap { target in
            let key = identity(profileID: profileID, source: source, serverTarget: target)
            guard let record = records[key] else { return nil }
            let storedLabel = qualityStore.label(sourceID: target.qualitySourceID, channelID: target.id)
            let measuredLabel = storedLabel ?? record.measuredHeight.map(LiveChannelResolutionLabel.init(height:))
            let certifiedAt = qualityStore.certified4KDate(sourceID: target.qualitySourceID, channelID: target.id)
            return LiveTVChannelScanRow(
                id: target.id, name: target.name, status: record.status,
                reason: record.reason, isScanHidden: scanHiddenChannelIDs.contains(target.id),
                checkedAt: record.checkedAt,
                measuredLabel: measuredLabel,
                measuredWidth: record.measuredWidth,
                measuredHeight: record.measuredHeight,
                measuredBitrateKbps: record.measuredBitrateKbps,
                claimsUltraHD: target.claimsUltraHD,
                isCertified4K: certifiedAt != nil,
                certified4KAt: certifiedAt
            )
        }
        let unprobeable: [LiveTVChannelScanRow] = source.unprobeableChannels.compactMap { channel in
            let key = identity(profileID: profileID, source: source, unprobeable: channel)
            guard let record = records[key] else { return nil }
            return LiveTVChannelScanRow(
                id: channel.id, name: channel.name, status: record.status,
                reason: record.reason, isScanHidden: false, checkedAt: record.checkedAt
            )
        }
        return probed + serverProbed + unprobeable
    }

    public func retrySaving() { flush() }

    nonisolated private static func check(
        _ target: LiveTVChannelScanTarget, probe: any LiveTVChannelProbing
    ) async -> LiveTVChannelProbeResult? {
        do { return try await probe.probe(target) }
        catch is CancellationError { return nil }
        catch { return LiveTVChannelProbeResult(status: .uncertain, reason: .networkUnavailable) }
    }

    nonisolated private static func checkServer(
        _ target: LiveTVServerChannelScanTarget, provider: any ServerLiveTVProviding
    ) async -> ServerLiveTVChannelProbeResult? {
        do { return try await provider.probeLiveTVChannel(id: target.providerChannelID) }
        catch is CancellationError { return nil }
        catch { return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .networkUnavailable) }
    }

    private func accepts(token: UUID, profileID: String, source: LiveTVChannelScanSource) -> Bool {
        runID == token && self.profileID == profileID && sources[source.id]?.signature == source.signature
    }

    private static func accumulate(
        record: LiveTVChannelHealthRecord,
        claimsUltraHD: Bool,
        isCertified4K: Bool,
        into progress: inout LiveTVChannelScanProgress
    ) {
        progress.completed += 1
        switch record.status {
        case .reachable: progress.reachable += 1
        case .unavailable: progress.unavailable += 1
        case .uncertain: progress.uncertain += 1
        }
        if record.reason == .offlinePlaceholder {
            progress.offlinePlaceholders += 1
        }
        if record.status == .reachable, let height = record.measuredHeight, height > 0 {
            let label = LiveChannelResolutionLabel(height: height)
            progress.discoveredLabels[label, default: 0] += 1
            if label.isUltraHD || isCertified4K {
                progress.certified4K += 1
            } else if claimsUltraHD {
                progress.uncertified4K += 1
            }
        } else if isCertified4K {
            progress.certified4K += 1
        }
    }

    private func acceptServer(
        _ result: ServerLiveTVChannelProbeResult,
        target: LiveTVServerChannelScanTarget,
        source: LiveTVChannelScanSource,
        profileID: String
    ) {
        if result.status == .reachable, let height = result.measuredHeight, height > 0 {
            qualityStore.record(height: height, sourceID: target.qualitySourceID, channelID: target.id, at: now())
            let label = LiveChannelResolutionLabel(height: height)
            progress?.discoveredLabels[label, default: 0] += 1
            if label.isUltraHD || qualityStore.isCertified4K(sourceID: target.qualitySourceID, channelID: target.id) {
                progress?.certified4K += 1
            } else if target.claimsUltraHD {
                progress?.uncertified4K += 1
            }
        }
        if result.reason == .offlinePlaceholder {
            progress?.offlinePlaceholders += 1
        }
        let key = identity(profileID: profileID, source: source, serverTarget: target)
        records[key] = LiveTVChannelHealthRecord(
            identity: key, status: result.status, reason: result.reason, checkedAt: now(),
            isScanHidden: result.status == .unavailable && result.reason.allowsScanHiding && !restoredDuringRun.contains(key),
            measuredWidth: result.status == .reachable ? result.measuredWidth : nil,
            measuredHeight: result.status == .reachable ? result.measuredHeight : nil,
            measuredBitrateKbps: result.status == .reachable ? result.measuredBitrateKbps : nil
        )
        pendingWrites += 1
        progress?.completed += 1
        switch result.status {
        case .reachable: progress?.reachable += 1
        case .unavailable: progress?.unavailable += 1
        case .uncertain: progress?.uncertain += 1
        }
        resultsRevision += 1
        saveIfDue(batch: 16)
    }

    private func accept(
        _ result: LiveTVChannelProbeResult, target: LiveTVChannelScanTarget,
        source: LiveTVChannelScanSource, profileID: String
    ) {
        let key = identity(profileID: profileID, source: source, target: target)
        records[key] = LiveTVChannelHealthRecord(
            identity: key, status: result.status, reason: result.reason, checkedAt: now(),
            isScanHidden: result.status == .unavailable && !restoredDuringRun.contains(key)
        )
        pendingWrites += 1
        progress?.completed += 1
        switch result.status {
        case .reachable: progress?.reachable += 1
        case .unavailable: progress?.unavailable += 1
        case .uncertain: progress?.uncertain += 1
        }
        resultsRevision += 1
        saveIfDue(batch: 128)
    }

    private func finish(token: UUID, cancelled: Bool) {
        guard runID == token else { return }
        flush()
        qualityStore.flush()
        progress?.currentChannelName = nil
        progress?.isCancelled = cancelled || issue == .healthSaveFailed
        progress?.isFinished = !cancelled && issue != .healthSaveFailed
        run = nil
    }

    private func saveIfDue(batch: Int) {
        guard pendingWrites >= batch, backgroundSave == nil,
              lastSavedAt.map({ now().timeIntervalSince($0) >= Self.saveInterval }) ?? true else { return }
        saveInBackground()
    }

    private func saveInBackground() {
        guard loaded, pendingWrites > 0 else { return }
        let writing = pendingWrites, records = records, store = store, generation = store.nextGeneration()
        pendingWrites = 0
        lastSavedAt = now()
        let owner = profileID
        backgroundSave = Task { [weak self] in
            let saved = await Task.detached(priority: .utility) {
                do { try store.save(records, generation: generation); return true } catch { return false }
            }.value
            guard let self else { return }
            self.backgroundSave = nil
            guard self.loaded, self.profileID == owner else { return }
            if saved {
                if self.issue == .healthSaveFailed { self.issue = nil }
                self.refreshHidden()
                self.resultsRevision += 1
            } else {
                self.pendingWrites += writing
                self.issue = .healthSaveFailed
            }
        }
    }

    private func flush() {
        guard loaded, pendingWrites > 0 || backgroundSave != nil else { return }
        do {
            try store.save(records, generation: store.nextGeneration())
            pendingWrites = 0
            lastSavedAt = now()
            if issue == .healthSaveFailed { issue = nil }
            refreshHidden()
            resultsRevision += 1
        } catch {
            issue = .healthSaveFailed
        }
    }

    private func refreshHidden() {
        guard let profileID, loaded else { scanHiddenChannelIDs = []; return }
        scanHiddenChannelIDs = Set(sources.values.flatMap { source in
            source.targets.compactMap { target in
                records[identity(profileID: profileID, source: source, target: target)]?.isScanHidden == true ? target.id : nil
            } + source.serverTargets.compactMap { target in
                records[identity(profileID: profileID, source: source, serverTarget: target)]?.isScanHidden == true ? target.id : nil
            }
        })
    }

    private func identity(
        profileID: String, source: LiveTVChannelScanSource, target: LiveTVChannelScanTarget
    ) -> LiveTVChannelHealthIdentity {
        if let cached = healthIdentities[source.id]?[target.id] { return cached }
        return Self.makeIdentity(
            profileID: profileID, source: source, channelID: target.id, streamIdentity: target.streamIdentity
        )
    }

    private func identity(
        profileID: String, source: LiveTVChannelScanSource, serverTarget: LiveTVServerChannelScanTarget
    ) -> LiveTVChannelHealthIdentity {
        if let cached = healthIdentities[source.id]?[serverTarget.id] { return cached }
        return Self.makeIdentity(
            profileID: profileID, source: source, channelID: serverTarget.id, streamIdentity: serverTarget.streamIdentity
        )
    }

    private func identity(
        profileID: String, source: LiveTVChannelScanSource, unprobeable: LiveTVChannelScanUnprobeable
    ) -> LiveTVChannelHealthIdentity {
        if let cached = healthIdentities[source.id]?[unprobeable.id] { return cached }
        return Self.makeIdentity(
            profileID: profileID, source: source,
            channelID: unprobeable.id, streamIdentity: unprobeable.streamIdentity
        )
    }

    nonisolated private static func makeIdentity(
        profileID: String, source: LiveTVChannelScanSource, channelID: String, streamIdentity: String
    ) -> LiveTVChannelHealthIdentity {
        LiveTVChannelHealthIdentity(
            profileID: profileID, sourceID: source.id, channelID: channelID,
            streamIdentity: LiveTVChannelHealthIdentity.digest([source.generation, streamIdentity])
        )
    }
}
