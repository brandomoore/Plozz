import CoreModels
import CoreNetworking
import CoreSecureStore
import CryptoKit
import FeatureLiveTVCore
import Foundation
import Observation

/// Shared composition for all shells. Portable state and encrypted source
/// transfer are separate channels on the existing CloudKit engine.
@MainActor
@Observable
public final class LiveTVPortableSyncBridge {
    public enum Status: Equatable, Sendable {
        case localOnly, ready, unavailable
        case pendingLibraryInputs, pendingLibraryReview
        case pendingSetup(Int)
        case pendingSchedules(Int)
        case pendingChannelMatches(Int)
    }

    public private(set) var statuses: [String: Status] = [:]
    @ObservationIgnored private let profiles: ProfilesModel
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let followsMainSync: Bool
    @ObservationIgnored public lazy var sourceSync = LiveTVSourceSyncBridge(
        profiles: profiles, defaults: defaults, store: sourceStore, cache: LiveTVCatalogStorage.cache
    )
    @ObservationIgnored private let sourceStore: @MainActor (String) -> any LiveTVSourcesStoring
    @ObservationIgnored private let definitions: (@MainActor (String) -> any LibraryChannelDefinitionStoring)?
    @ObservationIgnored private let snapshots: (any LibraryChannelSnapshotStoring)?
    @ObservationIgnored private let guideCache: @MainActor (String) -> LiveTVIndexedCache?
    @ObservationIgnored private let captureIdentityHints: @MainActor (String) async throws -> [String: LiveTVPortableChannelIdentityHint]?
    @ObservationIgnored private let captureIdentityRevision: (@MainActor (String) async throws -> UUID)?
    @ObservationIgnored private let applyIdentityHints: @MainActor (String, [String: LiveTVPortableChannelIdentityHint?]) async throws -> Bool
    @ObservationIgnored private let libraryPreparation = LiveTVPortableLibraryPreparation()
    @ObservationIgnored private var operationInProgress = false
    @ObservationIgnored private var operationWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var operationAuthority: [String: ProfileAuthority] = [:]
    @ObservationIgnored private var scheduleSelection: DeviceSyncCategory.Participation?
    @ObservationIgnored private var operationAdapters: [String: LiveTVPortableSyncAdapter] = [:]
    @ObservationIgnored private var diagnosticFailures: [String: LiveTVSyncDiagnostic] = [:]
    @ObservationIgnored private var completedCaptures: [String: CompletedCapture] = [:]
    @ObservationIgnored private var captureOrder: [String] = []

    private struct ProfileAuthority: Equatable {
        let namespace: String?
        let consentRevision: String
        let scheduleRevision: String
    }

    private struct CaptureState: Equatable {
        let authority: ProfileAuthority
        let epoch: String
        let local: LiveTVPortableSyncAdapter.CaptureInputs
        let definitions: [LibraryChannelDefinition]?
        let snapshotRevision: UUID?
        let identityRevision: UUID
        let guideAuthority: GuideAuthority?
        let playbackHeld: Bool
    }

    private struct CompletedCapture {
        let state: CaptureState
        let records: LiveTVPortableLibraryPreparation.CaptureRecords
        let status: Status
        // Keep the small journal coordinator alive; endOperation releases decoded data.
        let adapter: LiveTVPortableSyncAdapter
    }

    public init(
        profiles: ProfilesModel, directory: URL, defaults: UserDefaults = .standard,
        followsMainSync: Bool = false,
        sourceStore: (@MainActor (String) -> any LiveTVSourcesStoring)? = nil,
        definitions: (@MainActor (String) -> any LibraryChannelDefinitionStoring)? = nil,
        snapshots: (any LibraryChannelSnapshotStoring)? = nil,
        guideCache: @escaping @MainActor (String) -> LiveTVIndexedCache? = { _ in nil },
        captureIdentityHints: @escaping @MainActor (String) async throws -> [String: LiveTVPortableChannelIdentityHint]? = { _ in nil },
        applyIdentityHints: @escaping @MainActor (String, [String: LiveTVPortableChannelIdentityHint?]) async throws -> Bool = { _, _ in false },
        captureIdentityRevision: (@MainActor (String) async throws -> UUID)? = nil
    ) {
        self.profiles = profiles
        self.directory = directory
        self.defaults = defaults
        self.followsMainSync = followsMainSync
        self.sourceStore = sourceStore ?? { profileID in
            LiveTVSourceStorage.approvalAwareStore(
                profileID: profileID,
                namespace: profileID == profiles.rootNamespaceOwnerID ? nil : profileID
            )
        }
        self.definitions = definitions
        self.snapshots = snapshots
        self.guideCache = guideCache
        self.captureIdentityHints = captureIdentityHints
        self.applyIdentityHints = applyIdentityHints
        self.captureIdentityRevision = captureIdentityRevision
    }

    public func capture(fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data] {
        let epoch = LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
        let authority = currentAuthority()
        await beginOperation()
        defer { endOperation() }
        operationAuthority = authority
        guard epoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else { return [:] }
        guard !Task.isCancelled else { return fallback }
        return await captureSerially(fallback: fallback)
    }

    private func captureSerially(fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data] {
        let epoch = LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
        let profileFallbacks = await libraryPreparation.partitionByProfile(
            fallback, selection: scheduleSelection
        )
        guard epoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else { return [:] }
        guard !Task.isCancelled else { return fallback }
        var result = fallback
        let removed: Set<String>
        do { removed = try removedProfiles() }
        catch {
            recordFailure(error, operation: .capture, stage: .removedProfiles)
            return fallback
        }
        clearDiagnosticFailures(.capture, profileID: "")
        if !removed.isEmpty {
            result = result.filter {
                guard let key = LiveTVPortableRecordKey.parse($0.key) else { return true }
                return !removed.contains(key.profileID)
            }
        }
        for profile in profiles.profiles where !removed.contains(profile.id) {
            guard epoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else { return [:] }
            let adapter = adapter(profile.id)
            guard adapter.isEnabled else {
                statuses[profile.id] = .localOnly
                continue
            }
            guard mayApply(profile.id, epoch: epoch) else { continue }
            var stage = LiveTVSyncDiagnostic.Stage.prepareJournal
            do {
                let profileFallback = profileFallbacks[profile.id] ?? [:]
                let completed = completedCaptures[profile.id]
                let fallbackMatches: Bool
                if let completed {
                    fallbackMatches = try await libraryPreparation.matches(
                        profileFallback, fingerprints: completed.records.fingerprints
                    )
                } else {
                    fallbackMatches = false
                }
                let initialState = try await captureState(profileID: profile.id, epoch: epoch)
                guard mayApply(profile.id, epoch: epoch) else { continue }
                if fallbackMatches, let initialState, let completed, completed.state == initialState {
                    result.merge(completed.records.changes, uniquingKeysWith: { _, captured in captured })
                    statuses[profile.id] = completed.status
                    continue
                }
                completedCaptures[profile.id] = nil
                stage = trace(.capture, .prepareJournal)
                // The adapter still validates ownership. Don't make every profile
                // scan the entire household's schedule on the main actor.
                let incomingRecords = profileFallback.mapValues(Optional.some)
                try await prepare(adapter, profileID: profile.id, epoch: epoch, records: incomingRecords)
                var libraryIssue: Status?
                var reusableLibrarySizeFailure = false
                stage = trace(.capture, .libraryState)
                let deferred = try await pendingLibraryState(adapter, profileID: profile.id, epoch: epoch)
                guard mayApply(profile.id, epoch: epoch) else { continue }
                do { try await applyLibrary(deferred, profileID: profile.id, epoch: epoch) }
                catch {
                    libraryIssue = Self.libraryStatus(for: error)
                    recordFailure(error, operation: .capture, stage: stage, profileID: profile.id)
                }
                stage = trace(.capture, .identities)
                try await applyDeferredIdentities(adapter, profileID: profile.id, epoch: epoch)
                stage = trace(.capture, .guideMappings)
                try await applyDeferredMappings(adapter, profileID: profile.id, epoch: epoch)
                guard mayApply(profile.id, epoch: epoch) else { continue }
                var libraryState: LiveTVPortableLibraryExport?
                stage = trace(.capture, .libraryState)
                do { libraryState = try await captureLibraryState(profileID: profile.id, epoch: epoch) }
                catch {
                    reusableLibrarySizeFailure = libraryIssue == nil
                        && error as? LiveTVPortableStateError == .tooLarge
                    libraryIssue = Self.libraryStatus(for: error)
                    recordFailure(error, operation: .capture, stage: stage, profileID: profile.id)
                }
                guard mayApply(profile.id, epoch: epoch) else { continue }
                stage = trace(.capture, .guideMappings)
                let cache = guideCache(profile.id)
                let mappingAuthority = try cache.map { _ in try guideAuthority(profile.id) }
                let mappings: LiveTVPortableGuideMappingExport?
                if let cache, let mappingAuthority {
                    mappings = try await cache.portableSyncGuideMappings(configuration: mappingAuthority.configuration)
                } else {
                    mappings = nil
                }
                stage = trace(.capture, .identities)
                let identities = try await captureIdentityHints(profile.id)
                guard mayApply(profile.id, epoch: epoch) else { continue }
                stage = trace(.capture, .prepareJournal)
                try await prepare(
                    adapter, profileID: profile.id, epoch: epoch,
                    records: incomingRecords, preparedLibrary: libraryState
                )
                if let mappingAuthority {
                    guard try guideAuthority(profile.id) == mappingAuthority else { continue }
                }
                if let state = libraryState,
                   try sharedDefinitions(profile.id) != state.state.definitions {
                    libraryState = nil
                    libraryIssue = .pendingLibraryReview
                }
                stage = trace(.capture, .captureRecords)
                let captured = try await adapter.committingJournal {
                    guard mayApply(profile.id, epoch: epoch) else { throw CancellationError() }
                    return try adapter.capture(
                        sourceStore: sourceStore(profile.id), libraryDefinitions: libraryState?.state.definitions,
                        snapshots: libraryState?.state.snapshots ?? [], preparedLibrary: libraryState,
                        guideMappings: mappings?.mappings,
                        unresolvedGuideMappingIDs: mappings?.unresolvedChannelIDs ?? [],
                        identityHints: identities?.filter {
                            mappingAuthority?.authorization.allowsPlaylist($0.value.sourceID) ?? true
                        }, fallback: profileFallback
                    )
                }
                guard mayApply(profile.id, epoch: epoch) else { continue }
                stage = trace(.capture, .identities)
                try await applyDeferredIdentities(adapter, profileID: profile.id, epoch: epoch)
                stage = trace(.capture, .guideMappings)
                try await applyDeferredMappings(adapter, profileID: profile.id, epoch: epoch)
                guard mayApply(profile.id, epoch: epoch) else { continue }
                stage = trace(.capture, .libraryState)
                let pending = try await pendingLibraryState(adapter, profileID: profile.id, epoch: epoch)
                guard mayApply(profile.id, epoch: epoch) else { continue }
                do { try await applyLibrary(pending, profileID: profile.id, epoch: epoch) }
                catch {
                    reusableLibrarySizeFailure = false
                    libraryIssue = Self.libraryStatus(for: error)
                    recordFailure(error, operation: .capture, stage: stage, profileID: profile.id)
                }
                guard mayApply(profile.id, epoch: epoch) else { continue }
                let eligible = sharesSchedules(profile.id) ? captured
                    : captured.filter { LiveTVPortableRecordKey.parse($0.key)?.isSchedule != true }
                result.merge(eligible, uniquingKeysWith: { _, new in new })
                stage = trace(.capture, .validateRecords)
                try await updateStatus(pending, profileID: profile.id, epoch: epoch, operation: .capture)
                // A deterministic size rejection may reuse its checked inputs, but
                // pending work and transient failures must continue reconciliation.
                let canReuseSizeFailure = reusableLibrarySizeFailure && statuses[profile.id] == .ready
                if let libraryIssue { statuses[profile.id] = libraryIssue }
                finishDiagnostic(.capture, profileID: profile.id)
                if let status = statuses[profile.id], status == .ready || canReuseSizeFailure, let initialState,
                   try await captureState(profileID: profile.id, epoch: epoch) == initialState,
                   mayApply(profile.id, epoch: epoch) {
                    try await rememberCapture(
                        profileID: profile.id, state: initialState, fallback: profileFallback, records: eligible,
                        status: status
                    )
                }
            } catch {
                if error is CancellationError { continue }
                if mayApply(profile.id, epoch: epoch) {
                    statuses[profile.id] = .unavailable
                    recordFailure(error, operation: .capture, stage: stage, profileID: profile.id)
                }
            }
        }
        guard epoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else { return [:] }
        let latestRemoved: Set<String>
        do { latestRemoved = try removedProfiles() }
        catch {
            recordFailure(error, operation: .capture, stage: .removedProfiles)
            return fallback
        }
        guard !latestRemoved.isEmpty else { return result }
        return result.filter {
            guard let key = LiveTVPortableRecordKey.parse($0.key) else { return true }
            return !latestRemoved.contains(key.profileID)
        }
    }

    public func apply(_ changes: SyncLocalChanges, localCaptureDigests: [SyncRecordID: Data]? = nil) async {
        let epoch = LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
        let authority = currentAuthority()
        await beginOperation()
        defer { endOperation() }
        operationAuthority = authority
        guard !Task.isCancelled,
              epoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else { return }
        let eligible = scheduleSelection.map { selection in
            changes.filter { selection.permitsLiveTVRecord($0.key) }
        } ?? changes
        await applySerially(eligible, epoch: epoch, localCaptureDigests: localCaptureDigests)
    }

    private func applySerially(
        _ changes: SyncLocalChanges, epoch: String, localCaptureDigests: [SyncRecordID: Data]?
    ) async {
        let known = Set(profiles.profiles.map(\.id))
        let removed: Set<String>
        do { removed = try removedProfiles() }
        catch {
            recordFailure(error, operation: .apply, stage: .removedProfiles)
            return
        }
        clearDiagnosticFailures(.apply, profileID: "")
        let profileIDs = Set(changes.keys.compactMap(LiveTVPortableRecordKey.parse).map(\.profileID))
        for profileID in profileIDs { completedCaptures[profileID] = nil }
        for profileID in profileIDs.sorted() where known.contains(profileID) && !removed.contains(profileID) {
            guard epoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else { return }
            let adapter = adapter(profileID)
            guard adapter.isEnabled else {
                statuses[profileID] = .localOnly
                continue
            }
            guard mayApply(profileID, epoch: epoch) else { continue }
            var stage = trace(.apply, .prepareJournal)
            do {
                try await prepare(adapter, profileID: profileID, epoch: epoch, records: changes)
                stage = trace(.apply, .applyRecords)
                let pending = try await adapter.committingJournal {
                    guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
                    return try adapter.apply(
                        changes, sourceStore: sourceStore(profileID), includeLibrarySnapshots: false,
                        includeLibraries: sharesSchedules(profileID),
                        localCaptureDigests: localCaptureDigests
                    )
                }
                guard mayApply(profileID, epoch: epoch) else { continue }
                stage = trace(.apply, .libraryState)
                if sharesSchedules(profileID), let definitions {
                    try await applyLibraryRevocations(pending, profileID: profileID, store: definitions(profileID))
                }
                let report = sharesSchedules(profileID) ? await libraryPreparation.resolve(pending) : pending
                guard mayApply(profileID, epoch: epoch) else { continue }
                stage = trace(.apply, .identities)
                try await applyDeferredIdentities(adapter, profileID: profileID, epoch: epoch)
                stage = trace(.apply, .guideMappings)
                try await applyDeferredMappings(adapter, profileID: profileID, epoch: epoch)
                stage = trace(.apply, .libraryState)
                try await applyLibrary(report, profileID: profileID, epoch: epoch)
                guard mayApply(profileID, epoch: epoch) else { continue }
                stage = trace(.apply, .validateRecords)
                try await updateStatus(report, profileID: profileID, epoch: epoch, operation: .apply)
                finishDiagnostic(.apply, profileID: profileID)
            } catch {
                if error is CancellationError { continue }
                if mayApply(profileID, epoch: epoch) {
                    statuses[profileID] = Self.libraryStatus(for: error)
                    recordFailure(error, operation: .apply, stage: stage, profileID: profileID)
                }
            }
        }
    }

    /// Wire to the existing profile removal lifecycle, not to a transient missing
    /// profile roster during cloud hydration.
    public func removeProfile(_ profileID: String) throws {
        completedCaptures[profileID] = nil
        if followsMainSync { try sourceSync.removeProfile(profileID) }
        var removed = try removedProfiles()
        removed.insert(profileID)
        try FileManager.default.createDirectory(at: metadataDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(removed.sorted()).write(
            to: metadataDirectory.appendingPathComponent("removed-profiles.json"), options: .atomic
        )
        try adapter(profileID).resetForAccountChange()
        statuses.removeValue(forKey: profileID)
        clearDiagnosticFailures(.capture, profileID: profileID)
        clearDiagnosticFailures(.apply, profileID: profileID)
    }

    public func accountDidChange() {
        completedCaptures = [:]
        captureOrder = []
        LiveTVPortableSyncPreferenceStore.accountDidChange(defaults: defaults)
        if followsMainSync { sourceSync.accountDidChange() }
        Task { await libraryPreparation.discardExport() }
        statuses = [:]
        diagnosticFailures = [:]
        for profile in profiles.profiles {
            statuses[profile.id] = .localOnly
        }
    }

    public func sourceSetupStore(profileID: String) -> (any LiveTVSourcesStoring)? {
        guard profiles.profiles.contains(where: { $0.id == profileID }),
              (try? removedProfiles().contains(profileID)) == false else { return nil }
        return sourceStore(profileID)
    }

    public var stateDirectory: URL { directory }

    private func captureState(profileID: String, epoch: String) async throws -> CaptureState? {
        guard let captureIdentityRevision, let authority = authority(profileID) else { return nil }
        let local = try await adapter(profileID).captureInputs(sourceStore: sourceStore(profileID))
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
        let definitionStore = sharesSchedules(profileID) ? definitions?(profileID) : nil
        let revision = definitionStore?.changeRevision
        let definitions = try await libraryPreparation.loadDefinitions(definitionStore)
        let snapshotRevision: UUID?
        if definitions != nil {
            guard let revision = try await snapshots?.changeRevision() else { return nil }
            snapshotRevision = revision
        } else {
            snapshotRevision = nil
        }
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
        let identityRevision = try await captureIdentityRevision(profileID)
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
        let guideConfiguration: LiveTVSourcesConfiguration?
        if guideCache(profileID) != nil {
            guideConfiguration = try await libraryPreparation.loadGuideSources(sourceStore(profileID))
        } else {
            guideConfiguration = nil
        }
        try adapter(profileID).validateCaptureInputs(local)
        guard mayApply(profileID, epoch: epoch), definitionStore?.changeRevision == revision else {
            throw CancellationError()
        }
        return CaptureState(
            authority: authority, epoch: epoch, local: local, definitions: definitions,
            snapshotRevision: snapshotRevision, identityRevision: identityRevision,
            guideAuthority: try guideConfiguration.map { try guideAuthority(profileID, configuration: $0) },
            playbackHeld: LiveTVPlaybackIdentityHold.isHeld(profileID: profileID)
        )
    }

    private func rememberCapture(
        profileID: String, state: CaptureState, fallback: [SyncRecordID: Data], records: [SyncRecordID: Data],
        status: Status
    ) async throws {
        guard let receipt = try await libraryPreparation.captureRecords(records, fallback: fallback),
              mayApply(profileID, epoch: state.epoch) else { return }
        captureOrder.removeAll { $0 == profileID || completedCaptures[$0] == nil }
        captureOrder.append(profileID)
        completedCaptures[profileID] = CompletedCapture(
            state: state, records: receipt, status: status, adapter: adapter(profileID)
        )
        while completedCaptures.values.reduce(0, { $0 + $1.records.byteCount }) > 64 * 1_024 * 1_024
            || completedCaptures.values.reduce(0, { $0 + $1.records.recordCount }) > 50_000 {
            completedCaptures[captureOrder.removeFirst()] = nil
        }
    }

    private func pendingLibraryState(
        _ adapter: LiveTVPortableSyncAdapter, profileID: String, epoch: String
    ) async throws -> LiveTVPortableImport {
        try await prepare(adapter, profileID: profileID, epoch: epoch)
        var pending = try adapter.pending(
            sourceStore: sourceStore(profileID), includeLibrarySnapshots: false, includeLibraries: sharesSchedules(profileID)
        )
        guard sharesSchedules(profileID) else { return pending }
        if let definitions {
            try await applyLibraryRevocations(pending, profileID: profileID, store: definitions(profileID))
            guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
            if pending.journalRevision.map(adapter.isCurrentJournalRevision) != true {
                pending = try adapter.pending(
                    sourceStore: sourceStore(profileID), includeLibrarySnapshots: false
                )
            }
        }
        return await libraryPreparation.resolve(pending)
    }

    private func captureLibraryState(profileID: String, epoch: String) async throws -> LiveTVPortableLibraryExport? {
        guard sharesSchedules(profileID), let original = try sharedDefinitions(profileID) else { return nil }
        let required = Set(original.flatMap(\.revisions).map(\.snapshotID))
        guard original.count <= LibraryChannelPortableState.maximumDefinitions,
              required.count <= LibraryChannelPortableState.maximumDefinitions * 32 else {
            LiveTVSyncLimitDiagnostic.record(.libraryDefinitions, observed: original.count,
                                              maximum: LibraryChannelPortableState.maximumDefinitions)
            LiveTVSyncLimitDiagnostic.record(.librarySnapshots, observed: required.count,
                                              maximum: LibraryChannelPortableState.maximumDefinitions * 32)
            throw LibraryChannelError.catalogTooLarge
        }
        var values: [LibraryChannelSnapshot] = []
        var itemCount = 0
        for id in required.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let snapshot = try await snapshots?.snapshot(id: id, profileID: profileID) else {
                throw LibraryChannelError.snapshotUnavailable
            }
            guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
            itemCount += snapshot.items.count
            guard itemCount <= LibraryChannelPortableState.maximumSyncedItems else {
                LiveTVSyncLimitDiagnostic.record(.libraryItems, observed: itemCount,
                                                  maximum: LibraryChannelPortableState.maximumSyncedItems)
                throw LibraryChannelError.catalogTooLarge
            }
            values.append(snapshot)
        }
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
        guard try sharedDefinitions(profileID) == original else { throw LibraryChannelError.publicationConflict }
        let prepared = try await libraryPreparation.prepare(definitions: original, snapshots: values)
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
        guard try sharedDefinitions(profileID) == original else { throw LibraryChannelError.publicationConflict }
        return prepared
    }

    private func applyLibrary(_ report: LiveTVPortableImport, profileID: String, epoch: String) async throws {
        guard sharesSchedules(profileID) else { return }
        let adapter = adapter(profileID)
        try await prepare(adapter, profileID: profileID, epoch: epoch)
        var applicable = report.journalRevision.map(adapter.isCurrentJournalRevision) == true
            ? report : try await pendingLibraryState(adapter, profileID: profileID, epoch: epoch)
        guard let revision = applicable.journalRevision else {
            throw LiveTVPortableSyncAdapter.PreparationError.preparationRequired
        }
        let reviewIDs = applicable.libraryReviewIDs
        applicable.libraryDefinitions.removeAll { reviewIDs.contains($0.id) }
        do {
            try await applyLibraryChanges(applicable, profileID: profileID, epoch: epoch)
        } catch {
            if error as? LibraryChannelError == .publicationConflict, mayApply(profileID, epoch: epoch) {
                try await prepare(adapter, profileID: profileID, epoch: epoch)
                _ = try await adapter.committingJournal {
                    guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
                    return try adapter.markLibrariesForReview(
                        Set(applicable.libraryDefinitions.map(\.id)), ifCurrent: revision
                    )
                }
            }
            throw error
        }
    }

    private func applyLibraryChanges(_ report: LiveTVPortableImport, profileID: String, epoch: String) async throws {
        guard let definitions, mayApply(profileID, epoch: epoch) else { return }
        guard !report.libraryDefinitions.isEmpty || !report.deletedLibraryIDs.isEmpty
            || !report.disabledLibraryIDs.isEmpty else { return }
        try await prepare(adapter(profileID), profileID: profileID, epoch: epoch)
        guard let revision = report.journalRevision,
              adapter(profileID).isCurrentJournalRevision(revision) else { return }
        let store = definitions(profileID)
        try await applyLibraryRevocations(report, profileID: profileID, store: store)
        guard mayApply(profileID, epoch: epoch) else { return }
        guard !report.libraryDefinitions.isEmpty else { return }
        guard let staging = snapshots as? any LibraryChannelSnapshotStaging else {
            throw LibraryChannelError.storageFailed
        }
        let original = try store.load()
        let incomingIDs = Set(report.libraryDefinitions.flatMap(\.revisions).map(\.snapshotID))
        let incoming = report.snapshots.filter { incomingIDs.contains($0.id) }
        try await libraryPreparation.validate(definitions: report.libraryDefinitions, snapshots: incoming)
        guard mayApply(profileID, epoch: epoch) else { return }
        let required = Set(original.flatMap(\.revisions).map(\.snapshotID)).union(incomingIDs)
        guard required.count <= LibraryChannelPortableState.maximumDefinitions * 32 else {
            LiveTVSyncLimitDiagnostic.record(.librarySnapshots, observed: required.count,
                                              maximum: LibraryChannelPortableState.maximumDefinitions * 32)
            throw LibraryChannelError.catalogTooLarge
        }
        let supplied = report.snapshots.filter { required.contains($0.id) }
        var indexed = Dictionary(uniqueKeysWithValues: supplied.map { ($0.id, $0) })
        var itemCount = supplied.reduce(0) { $0 + $1.items.count }
        guard itemCount <= LibraryChannelPortableState.maximumSyncedItems else {
            LiveTVSyncLimitDiagnostic.record(.libraryItems, observed: itemCount,
                                              maximum: LibraryChannelPortableState.maximumSyncedItems)
            throw LibraryChannelError.catalogTooLarge
        }
        for id in required.sorted(by: { $0.uuidString < $1.uuidString }) {
            let stored = try await staging.snapshot(id: id, profileID: profileID)
            guard mayApply(profileID, epoch: epoch) else { return }
            if let stored {
                if let received = indexed[id] {
                    guard received == stored else { throw LibraryChannelError.invalidSnapshot }
                } else {
                    itemCount += stored.items.count
                    guard itemCount <= LibraryChannelPortableState.maximumSyncedItems else {
                        LiveTVSyncLimitDiagnostic.record(.libraryItems, observed: itemCount,
                                                          maximum: LibraryChannelPortableState.maximumSyncedItems)
                        throw LibraryChannelError.catalogTooLarge
                    }
                    indexed[id] = stored
                }
            }
            guard indexed[id] != nil else { throw LibraryChannelError.snapshotUnavailable }
        }
        guard try store.load() == original else { throw LibraryChannelError.publicationConflict }
        let lease = try await staging.stage(
            indexed.values.sorted { $0.id.uuidString < $1.id.uuidString }, profileID: profileID
        )
        do {
            if mayApply(profileID, epoch: epoch), !Task.isCancelled {
                try await commitLibrary(
                    report, profileID: profileID, epoch: epoch,
                    store: store, original: original, snapshots: indexed
                )
            }
        } catch {
            await staging.release(lease)
            throw error
        }
        await staging.release(lease)
    }

    /// Denial does not depend on downloading new revision inputs. Retain the
    /// currently valid schedule while pausing it; never install a partial recipe.
    private func applyLibraryRevocations(
        _ report: LiveTVPortableImport, profileID: String, store: any LibraryChannelDefinitionStoring
    ) async throws {
        guard !report.deletedLibraryIDs.isEmpty || !report.disabledLibraryIDs.isEmpty else { return }
        guard let revision = report.journalRevision,
              adapter(profileID).isCurrentJournalRevision(revision) else { return }
        let previous = try store.load()
        guard previous.allSatisfy({ $0.profileID == profileID }) else {
            throw LibraryChannelError.authorizationChanged
        }
        var current = previous.filter { !report.deletedLibraryIDs.contains($0.id) }
        for index in current.indices where report.disabledLibraryIDs.contains(current[index].id) {
            current[index].isEnabled = false
        }
        if current != previous { try saveLibrary(current, replacing: previous, store: store) }
        if !report.deletedLibraryIDs.isEmpty {
            let adapter = adapter(profileID)
            _ = try await adapter.committingJournal {
                try adapter.acknowledgeLibraries(report.deletedLibraryIDs, ifCurrent: revision)
            }
        }
        if current != previous {
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidApply, object: profileID)
        }
    }

    private func commitLibrary(
        _ report: LiveTVPortableImport, profileID: String, epoch: String,
        store: any LibraryChannelDefinitionStoring,
        original: [LibraryChannelDefinition], snapshots: [UUID: LibraryChannelSnapshot]
    ) async throws {
        let latest = try store.load()
        guard latest == original else { throw LibraryChannelError.publicationConflict }
        let current = try await libraryPreparation.merge(
            profileID: profileID, current: latest, incoming: report.libraryDefinitions,
            deletedIDs: report.deletedLibraryIDs, snapshots: snapshots
        )
        guard mayApply(profileID, epoch: epoch) else { return }
        guard try store.load() == latest else { throw LibraryChannelError.publicationConflict }
        try await prepare(adapter(profileID), profileID: profileID, epoch: epoch)
        guard try store.load() == latest else { throw LibraryChannelError.publicationConflict }
        guard let revision = report.journalRevision,
              adapter(profileID).isCurrentJournalRevision(revision) else { return }
        if current != latest {
            try saveLibrary(current, replacing: latest, store: store)
        }
        let adapter = adapter(profileID)
        _ = try await adapter.committingJournal {
            guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
            return try adapter.acknowledgeLibraries(
                Set(report.libraryDefinitions.map(\.id)).union(report.deletedLibraryIDs),
                ifCurrent: revision
            )
        }
        if current != latest || !report.snapshots.isEmpty || !report.deletedLibraryIDs.isEmpty {
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidApply, object: profileID)
        }
    }

    private func saveLibrary(
        _ values: [LibraryChannelDefinition], replacing expected: [LibraryChannelDefinition],
        store: any LibraryChannelDefinitionStoring
    ) throws {
        guard let atomicStore = store as? any LibraryChannelDefinitionCompareAndSwapping else {
            throw LibraryChannelError.storageFailed
        }
        try atomicStore.save(values, ifUnchangedFrom: expected)
    }

    private func applyDeferredMappings(_ adapter: LiveTVPortableSyncAdapter, profileID: String, epoch: String) async throws {
        guard mayApply(profileID, epoch: epoch),
              !LiveTVPlaybackIdentityHold.isHeld(profileID: profileID),
              let cache = guideCache(profileID) else { return }
        try await prepare(adapter, profileID: profileID, epoch: epoch)
        guard !LiveTVPlaybackIdentityHold.isHeld(profileID: profileID) else { return }
        let mappings = try adapter.deferredGuideMappings()
        guard !mappings.isEmpty else { return }
        let authority = try guideAuthority(profileID)
        let applied = try await cache.applyPortableGuideMappings(mappings, configuration: authority.configuration)
        guard !applied.isEmpty, mayApply(profileID, epoch: epoch),
              !LiveTVPlaybackIdentityHold.isHeld(profileID: profileID),
              try guideAuthority(profileID) == authority else { return }
        try await prepare(adapter, profileID: profileID, epoch: epoch)
        guard !LiveTVPlaybackIdentityHold.isHeld(profileID: profileID),
              try guideAuthority(profileID) == authority else { return }
        let currentMappings = try adapter.deferredGuideMappings()
        guard applied.allSatisfy({ currentMappings[$0] == mappings[$0] }) else { return }
        try await adapter.committingJournal {
            guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
            try adapter.acknowledgeMappings(applied)
        }
        NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidApply, object: profileID)
    }

    private struct GuideAuthority: Equatable {
        let configuration: LiveTVSourcesConfiguration
        let authorization: LiveTVSourceAuthorization
    }

    private func guideAuthority(_ profileID: String, configuration: LiveTVSourcesConfiguration? = nil) throws -> GuideAuthority {
        guard let profile = profiles.profiles.first(where: { $0.id == profileID }) else {
            throw LiveTVSourceApprovalError.staleAuthority
        }
        let configuration = try configuration ?? sourceStore(profileID).load()
        let context = LiveTVSourceApprovalContext(
            profile: profile, parentalPIN: profiles.parentalPIN,
            activeAccountIDs: profiles.activeAccountIDs(for: profileID, fallback: [])
        )
        let authorization = try LiveTVSourceApprovalStore(
            defaults: defaults, profileID: profileID,
            namespace: profileID == profiles.rootNamespaceOwnerID ? nil : profileID
        ).authorization(context: context, configuration: configuration)
        return GuideAuthority(configuration: authorization.filtering(configuration), authorization: authorization)
    }

    private func applyDeferredIdentities(_ adapter: LiveTVPortableSyncAdapter, profileID: String, epoch: String) async throws {
        guard mayApply(profileID, epoch: epoch),
              !LiveTVPlaybackIdentityHold.isHeld(profileID: profileID) else { return }
        try await prepare(adapter, profileID: profileID, epoch: epoch)
        guard !LiveTVPlaybackIdentityHold.isHeld(profileID: profileID) else { return }
        let hints = try adapter.deferredIdentityHints()
        guard !hints.isEmpty else { return }
        if try await applyIdentityHints(profileID, hints), mayApply(profileID, epoch: epoch) {
            try await prepare(adapter, profileID: profileID, epoch: epoch)
            guard !LiveTVPlaybackIdentityHold.isHeld(profileID: profileID) else { return }
            guard try adapter.deferredIdentityHints() == hints else { return }
            try await adapter.committingJournal {
                guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
                try adapter.acknowledgeIdentityHints(Set(hints.keys))
            }
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidApply, object: profileID)
        }
    }

    private func mayApply(_ profileID: String, epoch: String) -> Bool {
        // The removal file filters *absent* profiles at operation boundaries.
        // Its historical markers never override a restored, live profile.
        // Recheck the live roster after every await, not the file on every snapshot.
        !Task.isCancelled
            && (!followsMainSync || SyncSetupFeatureFlag(defaults: defaults).allowsAutomaticSync)
            && epoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
            && profiles.profiles.contains { $0.id == profileID && $0.pendingSyncedDeletion != true }
            && adapter(profileID).isEnabled
            && operationAuthority[profileID] != nil
            && operationAuthority[profileID] == authority(profileID)
    }

    private func authority(_ profileID: String) -> ProfileAuthority? {
        let namespace = profileID == profiles.rootNamespaceOwnerID ? nil : profileID
        guard let revision = LiveTVPortableSyncPreferenceStore(
            defaults: defaults, profileID: profileID, namespace: namespace
        ).consentRevision else { return nil }
        return ProfileAuthority(namespace: namespace, consentRevision: revision,
                                scheduleRevision: DeviceSyncCategory.channelSchedules.revision(defaults: defaults))
    }

    private func currentAuthority() -> [String: ProfileAuthority] {
        refreshParticipation()
        var result: [String: ProfileAuthority] = [:]
        for profile in profiles.profiles { result[profile.id] = authority(profile.id) }
        completedCaptures = completedCaptures.filter { result[$0.key] == $0.value.state.authority }
        return result
    }

    public func refreshParticipation() {
        guard followsMainSync else { return }
        let enabled = SyncSetupFeatureFlag(defaults: defaults).isEnabled
        for profile in profiles.profiles {
            let preference = LiveTVPortableSyncPreferenceStore(
                defaults: defaults, profileID: profile.id,
                namespace: profile.id == profiles.rootNamespaceOwnerID ? nil : profile.id
            )
            if preference.isEnabled != enabled { preference.isEnabled = enabled }
        }
    }

    private func adapter(_ profileID: String) -> LiveTVPortableSyncAdapter {
        if let existing = operationAdapters[profileID] { return existing }
        let adapter = LiveTVPortableSyncAdapter(
            directory: directory, profileID: profileID, defaults: defaults,
            namespace: profileID == profiles.rootNamespaceOwnerID ? nil : profileID,
            requiresPreparedJournal: true, includesPlaylistSources: !followsMainSync
        )
        if operationInProgress { operationAdapters[profileID] = adapter }
        return adapter
    }

    private func prepare(
        _ adapter: LiveTVPortableSyncAdapter, profileID: String, epoch: String,
        records: [SyncRecordID: Data?] = [:],
        preparedLibrary: LiveTVPortableLibraryExport? = nil
    ) async throws {
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
        try await adapter.prepareForOperation(records: records, preparedLibrary: preparedLibrary)
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
    }

    private func sharesSchedules(_ profileID: String) -> Bool {
        scheduleSelection?.includes(profileID) ?? true
    }

    private func sharedDefinitions(_ profileID: String) throws -> [LibraryChannelDefinition]? {
        guard let values = try definitions?(profileID).load() else { return nil }
        let privateIDs = try adapter(profileID).localOnlyLibraryIDs()
        return privateIDs.isEmpty ? values : values.filter { !privateIDs.contains($0.id) }
    }

    /// Main-actor methods can still interleave across cache/snapshot awaits.
    /// Serialize channel transactions so an older acknowledgement cannot erase
    /// a newer pending update for the same channel.
    private func beginOperation() async {
        if !operationInProgress {
            operationInProgress = true
        } else {
            await withCheckedContinuation { operationWaiters.append($0) }
        }
        scheduleSelection = followsMainSync ? DeviceSyncCategory.channelSchedules.participation(defaults: defaults) : nil
    }

    private func endOperation() {
        for adapter in operationAdapters.values { adapter.discardPreparedJournal() }
        operationAdapters = [:]
        operationAuthority = [:]
        scheduleSelection = nil
        if operationWaiters.isEmpty { operationInProgress = false }
        else { operationWaiters.removeFirst().resume() }
    }

    /// Called only after a successful cloud fetch. A joining profile cannot
    /// publish until its verified baseline and its complete local guide agree.
    public func joiningScheduleProfiles(_ selection: DeviceSyncCategory.Participation) -> Set<String> {
        guard selection.enabled, SyncSetupFeatureFlag(defaults: defaults).allowsAutomaticSync else { return [] }
        return Set(profiles.profiles.map(\.id).filter { !selection.includes($0) })
    }

    public func joinScheduleSync(_ baseline: ScheduleJoinBaseline, revision: String) async {
        let epoch = LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
        let authority = currentAuthority()
        await beginOperation()
        defer { endOperation() }
        operationAuthority = authority
        guard let selection = scheduleSelection, selection.enabled, selection.revision == revision else { return }
        let joining = joiningScheduleProfiles(selection).intersection(baseline.profiles)
        guard !joining.isEmpty else { return }
        let removed: Set<String>
        do { removed = try removedProfiles() }
        catch {
            recordFailure(error, operation: .apply, stage: .removedProfiles)
            return
        }
        let byProfile = await libraryPreparation.partitionByProfile(baseline.records)
        for id in joining where !removed.contains(id) && mayApply(id, epoch: epoch) {
            do {
                try await adoptScheduleBaseline(byProfile[id] ?? [:], profileID: id, epoch: epoch,
                                                revision: revision, baseline: baseline)
            } catch {
                guard mayApply(id, epoch: epoch), !(error is CancellationError) else { continue }
                statuses[id] = Self.libraryStatus(for: error)
                recordFailure(error, operation: .apply, stage: .libraryState, profileID: id)
            }
        }
    }

    private func adoptScheduleBaseline(
        _ records: [SyncRecordID: Data], profileID: String, epoch: String, revision: String, baseline: ScheduleJoinBaseline
    ) async throws {
        guard let store = definitions?(profileID), let staging = snapshots as? any LibraryChannelSnapshotStaging else {
            throw LibraryChannelError.storageFailed
        }
        let original = try store.load()
        guard original.allSatisfy({ $0.profileID == profileID }) else { throw LibraryChannelError.authorizationChanged }
        let cloud = try await libraryPreparation.decodeGuide(records, profileID: profileID)
        let adapter = adapter(profileID)
        let sharedIDs = Set(cloud.definitions.map(\.id))
        let category = DeviceSyncCategory.channelSchedules
        let hasGuide = !records.isEmpty || category.hadSharedSchedules(for: profileID, defaults: defaults)
        // A shared definition or its tombstone owns that ID, even for a manual channel.
        let privateChannels = hasGuide ? original.filter {
            !$0.isAutomatic && records[LiveTVPortableRecordKey(
                profileID: profileID, kind: .library, entityID: $0.id.uuidString
            ).recordName] == nil
        } : []
        // The cloud may replace the timetable, never the source identity of an existing channel.
        for remote in cloud.definitions {
            if let old = original.first(where: { $0.id == remote.id }),
               old.sourceID != remote.sourceID || old.automaticKey != remote.automaticKey {
                throw LibraryChannelError.publicationConflict
            }
        }
        let next = hasGuide ? privateChannels + cloud.definitions : original
        guard next.count <= LibraryChannelPortableState.maximumDefinitions,
              Set(next.map(\.sourceID)).count == next.count else { throw LibraryChannelError.invalidSnapshot }
        // A retained local channel can reference an input the shared guide doesn't use.
        // Pin those inputs too, so a concurrent snapshot cleanup cannot break that channel.
        var inputs = cloud.snapshots
        var itemCount = inputs.reduce(0) { $0 + $1.items.count }
        let localInputs = Set(next.flatMap(\.revisions).map(\.snapshotID)).subtracting(inputs.map(\.id))
        for id in localInputs {
            guard let snapshot = try await staging.snapshot(id: id, profileID: profileID) else {
                throw LibraryChannelError.snapshotUnavailable
            }
            itemCount += snapshot.items.count
            guard itemCount <= LibraryChannelPortableState.maximumSyncedItems else { throw LibraryChannelError.catalogTooLarge }
            inputs.append(snapshot)
        }
        guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
        let lease = try await staging.stage(inputs, profileID: profileID)
        do {
            try await prepare(adapter, profileID: profileID, epoch: epoch, records: records.mapValues(Optional.some))
            try baseline.whileCurrent {}
            guard try store.load() == original else { throw LibraryChannelError.publicationConflict }
            try await adapter.committingJournal {
                try adapter.adoptScheduleBaseline(records, sharedIDs: sharedIDs, localOnly: Set(privateChannels.map(\.id)))
            }
            guard mayApply(profileID, epoch: epoch) else { throw CancellationError() }
            guard try store.load() == original else { throw LibraryChannelError.publicationConflict }
            try baseline.whileCurrent {
                guard category.participation(defaults: defaults).revision == revision else { throw CancellationError() }
                if next != original { try saveLibrary(next, replacing: original, store: store) }
                if !records.isEmpty { category.noteSharedSchedules(for: [profileID], defaults: defaults) }
                try category.finishJoin(profileID: profileID, revision: revision, defaults: defaults)
            }
            completedCaptures[profileID] = nil
            if next != original {
                NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidApply, object: profileID)
            }
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: profileID)
        } catch {
            await staging.release(lease)
            throw error
        }
        await staging.release(lease)
    }

    public func statusSummary(profileID: String) -> LocalizedStringResource {
        if followsMainSync {
            switch sourceSync.statuses[profileID] {
            case .unavailable: return "Some Live TV sources could not be synced."
            case .pendingFiles(let count): return "Waiting for \(count) imported playlists to finish syncing."
            default: break
            }
        }
        guard let status = statuses[profileID] else { return "Waiting to sync Live TV." }
        switch status {
        case .localOnly: return "Live TV settings stay on this device."
        case .ready: return "Live TV settings are ready to sync."
        case .unavailable: return "Some Live TV settings could not be synced."
        case .pendingLibraryInputs: return "Waiting for complete library schedule inputs."
        case .pendingLibraryReview: return "Some library schedule changes need review before they can be applied."
        case .pendingSetup(let count): return "\(count) Live TV sources need local setup."
        case .pendingSchedules(let count): return "Waiting for \(count) library schedule snapshots."
        case .pendingChannelMatches(let count): return "Waiting to apply settings for \(count) channels."
        }
    }

    private static func libraryStatus(for error: Error) -> Status {
        if let error = error as? LibraryChannelError {
            switch error {
            case .publicationConflict: return .pendingLibraryReview
            case .snapshotUnavailable: return .pendingLibraryInputs
            default: break
            }
        }
        if error as? LiveTVPortableStateError == .incompleteSnapshot { return .pendingLibraryInputs }
        return .unavailable
    }

    private func updateStatus(
        _ report: LiveTVPortableImport, profileID: String, epoch: String,
        operation: LiveTVSyncDiagnostic.Operation
    ) async throws {
        let adapter = adapter(profileID)
        try await prepare(adapter, profileID: profileID, epoch: epoch)
        let pendingIdentities = try adapter.deferredIdentityHints()
        let pendingMappings = try adapter.deferredGuideMappings()
        let pendingChannels = Set(pendingIdentities.keys).union(pendingMappings.keys)
        if report.rejectedCount > 0 {
            statuses[profileID] = .unavailable
            recordFailure(LiveTVPortableStateError.invalidRecord, operation: operation,
                          stage: .validateRecords, profileID: profileID)
        }
        else if !report.libraryReviewIDs.isEmpty { statuses[profileID] = .pendingLibraryReview }
        else if (!report.libraryDefinitions.isEmpty && (definitions == nil || snapshots == nil))
            || ((!report.deletedLibraryIDs.isEmpty || !report.disabledLibraryIDs.isEmpty) && definitions == nil) {
            statuses[profileID] = .unavailable
            recordFailure(LibraryChannelError.storageFailed, operation: operation,
                          stage: .libraryState, profileID: profileID)
        }
        else if !report.incompleteSnapshotIDs.isEmpty {
            statuses[profileID] = .pendingSchedules(report.incompleteSnapshotIDs.count)
        } else if !report.pendingPlaylists.isEmpty || !report.localFileSources.isEmpty {
            statuses[profileID] = .pendingSetup(report.pendingPlaylists.count + report.localFileSources.count)
        } else if !pendingChannels.isEmpty {
            statuses[profileID] = .pendingChannelMatches(pendingChannels.count)
        } else if scheduleSelection?.enabled == true, !sharesSchedules(profileID) {
            if statuses[profileID] != .pendingLibraryReview && statuses[profileID] != .unavailable {
                statuses[profileID] = .pendingLibraryInputs
            }
        } else {
            statuses[profileID] = .ready
        }
    }

    private func removedProfiles() throws -> Set<String> {
        let pending = profiles.pendingSyncedDeletionProfileIDs
        let url = metadataDirectory.appendingPathComponent("removed-profiles.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return pending }
        let data = try Data(contentsOf: url)
        guard data.count <= 1_024 * 1_024 else { throw LiveTVPortableStateError.tooLarge }
        let recorded = Set(try JSONDecoder().decode([String].self, from: data))
        // The roster can restore a profile after this device recorded its removal.
        // A historical marker must not delete that profile's current peer state.
        return recorded.subtracting(profiles.profilesForSync.map(\.id)).union(pending)
    }

    private var metadataDirectory: URL {
        directory.appendingPathComponent(
            LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults), isDirectory: true
        )
    }

    private func trace(
        _ operation: LiveTVSyncDiagnostic.Operation, _ stage: LiveTVSyncDiagnostic.Stage
    ) -> LiveTVSyncDiagnostic.Stage {
        LiveTVSyncDiagnostic(operation: operation, stage: stage, outcome: .started).publish()
        return stage
    }

    private func finishDiagnostic(_ operation: LiveTVSyncDiagnostic.Operation, profileID: String) {
        guard statuses[profileID] != .unavailable else { return }
        LiveTVSourceDiagnostics.shared.record(
            .syncFinished, identities: [.profile: profileID], flags: [.capture: operation == .capture],
            deduplicate: true
        )
        clearDiagnosticFailures(operation, profileID: profileID)
        LiveTVSyncDiagnostic(operation: operation, stage: .finish, outcome: .succeeded).publish()
    }

    private func clearDiagnosticFailures(_ operation: LiveTVSyncDiagnostic.Operation, profileID: String) {
        let prefix = "\(operation.rawValue):\(profileID):"
        diagnosticFailures = diagnosticFailures.filter { !$0.key.hasPrefix(prefix) }
    }

    private func recordFailure(
        _ error: Error, operation: LiveTVSyncDiagnostic.Operation,
        stage: LiveTVSyncDiagnostic.Stage, profileID: String = ""
    ) {
        guard !(error is CancellationError), !Task.isCancelled else { return }
        if !profileID.isEmpty {
            guard mayApply(
                profileID, epoch: LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
            ) else { return }
        }
        if Self.libraryStatus(for: error) != .unavailable {
            LiveTVSyncDiagnostic(operation: operation, stage: stage, outcome: .deferred).publish()
            return
        }
        let failure = Self.diagnosticFailure(error)
        LiveTVSourceDiagnostics.shared.record(
            .syncFailed, identities: [.profile: profileID], flags: [.capture: operation == .capture],
            error: error
        )
        let diagnostic = LiveTVSyncDiagnostic(
            operation: operation, stage: stage, outcome: .failed,
            failure: failure
        )
        let key = "\(operation.rawValue):\(profileID):\(stage.rawValue)"
        guard diagnosticFailures[key] != diagnostic else { return }
        diagnosticFailures[key] = diagnostic
        PlozzLog.sync.error(
            "PLZLTVSYNC \(operation.rawValue).\(stage.rawValue) failed " +
            "reason=\(failure.reason.rawValue) code=\(failure.code.map(String.init) ?? "none")"
        )
        diagnostic.publish()
    }

    static func diagnosticFailure(_ error: Error) -> LiveTVSyncDiagnostic.Failure {
        if let error = error as? LiveTVPortableStateError {
            switch error {
            case .invalidRecord: return .init(reason: .invalidRecord)
            case .unsupportedVersion: return .init(reason: .unsupportedVersion)
            case .tooLarge: return .init(reason: .tooLarge)
            case .wrongProfile: return .init(reason: .wrongProfile)
            case .incompleteSnapshot: return .init(reason: .incompleteSnapshot)
            }
        }
        if let error = error as? KeychainError {
            switch error {
            case .unexpectedStatus(let code): return .init(reason: .keychain, code: Int(code))
            case .encodingFailed: return .init(reason: .serialization)
            }
        }
        if let error = error as? LiveTVPortableSyncAdapter.PreparationError {
            switch error {
            case .preparationRequired: return .init(reason: .journalPreparation)
            case .preparationSuperseded, .journalChanged: return .init(reason: .journalChanged)
            case .accountChanged: return .init(reason: .authorizationChanged)
            }
        }
        if let error = error as? LibraryChannelError {
            switch error {
            case .storageFailed: return .init(reason: .storage)
            case .invalidSnapshot: return .init(reason: .invalidRecord)
            case .catalogTooLarge: return .init(reason: .tooLarge)
            case .authorizationChanged: return .init(reason: .authorizationChanged)
            case .snapshotUnavailable: return .init(reason: .snapshotUnavailable)
            default: return .init(reason: .library)
            }
        }
        if error is DecodingError || error is EncodingError { return .init(reason: .serialization) }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain || nsError.domain == NSPOSIXErrorDomain {
            return .init(reason: .storage, code: nsError.code)
        }
        return .init(reason: .other)
    }
}

/// Store reads and record preparation leave the main actor. Consent checks,
/// source changes and compare-and-swap publication stay on the main actor.
actor LiveTVPortableLibraryPreparation {
    struct CaptureRecords: Sendable {
        let fingerprints: [SyncRecordID: SHA256.Digest]
        let changes: [SyncRecordID: Data]
        let byteCount: Int
        var recordCount: Int { fingerprints.count + changes.count }
    }

    private var cachedExport: LiveTVPortableLibraryExport?
    private struct RecordOwner {
        let profileID: String?
        let isSchedule: Bool
    }
    private var recordOwners: [SyncRecordID: RecordOwner] = [:]
    #if DEBUG
    private(set) var recordIDParseCount = 0
    var cachedRecordIDCount: Int { recordOwners.count }
    #endif
    private let makeExport: @Sendable (
        [LibraryChannelDefinition], [LibraryChannelSnapshot]
    ) throws -> LiveTVPortableLibraryExport

    init(
        makeExport: @escaping @Sendable (
            [LibraryChannelDefinition], [LibraryChannelSnapshot]
        ) throws -> LiveTVPortableLibraryExport = {
            try LiveTVPortableLibraryExport(definitions: $0, snapshots: $1)
        }
    ) {
        self.makeExport = makeExport
    }

    func prepare(
        definitions: [LibraryChannelDefinition], snapshots: [LibraryChannelSnapshot]
    ) throws -> LiveTVPortableLibraryExport {
        try Task.checkCancellation()
        if let cachedExport, cachedExport.state.snapshots == snapshots,
           cachedExport.state.definitions.first?.profileID == definitions.first?.profileID {
            if cachedExport.state.definitions == definitions { return cachedExport }
            let export = try cachedExport.replacingDefinitions(definitions)
            self.cachedExport = export
            return export
        }
        let export = try makeExport(definitions, snapshots)
        cachedExport = export
        return export
    }

    func matches(_ records: [SyncRecordID: Data], fingerprints: [SyncRecordID: SHA256.Digest]) throws -> Bool {
        guard records.count == fingerprints.count else { return false }
        for (name, bytes) in records {
            try Task.checkCancellation()
            guard let fingerprint = fingerprints[name], SHA256.hash(data: bytes) == fingerprint else { return false }
        }
        return true
    }

    func loadDefinitions(_ store: (any LibraryChannelDefinitionStoring)?) throws -> [LibraryChannelDefinition]? {
        try Task.checkCancellation()
        return try store?.load()
    }

    func loadGuideSources(_ store: any LiveTVSourcesStoring) throws -> LiveTVSourcesConfiguration {
        try Task.checkCancellation()
        return try store.load()
    }

    func partitionByProfile(
        _ records: [SyncRecordID: Data], selection: DeviceSyncCategory.Participation? = nil
    ) -> [String: [SyncRecordID: Data]] {
        var owners: [SyncRecordID: RecordOwner] = [:]
        var profiles: [String: [SyncRecordID: Data]] = [:]
        for (name, bytes) in records {
            let owner: RecordOwner
            if let cached = recordOwners[name] {
                owner = cached
            } else {
                let key = LiveTVPortableRecordKey.parse(name)
                owner = RecordOwner(profileID: key?.profileID, isSchedule: key?.isSchedule == true)
                #if DEBUG
                recordIDParseCount += 1
                #endif
            }
            // Bound retained identity data to this input; never cache payload bytes.
            owners[name] = owner
            if let profileID = owner.profileID {
                if owner.isSchedule, let selection, !selection.includes(profileID) { continue }
                profiles[profileID, default: [:]][name] = bytes
            }
        }
        recordOwners = owners
        return profiles
    }

    func captureRecords(_ records: [SyncRecordID: Data], fallback: [SyncRecordID: Data]) throws -> CaptureRecords? {
        var changes: [SyncRecordID: Data] = [:]
        var byteCount = 0
        for (name, bytes) in records {
            try Task.checkCancellation()
            if fallback[name] != bytes {
                changes[name] = bytes
                byteCount += bytes.count
            }
        }
        guard byteCount <= 64 * 1_024 * 1_024, fallback.count + changes.count <= 50_000 else { return nil }
        let fingerprints = try fallback.mapValues { bytes in
            try Task.checkCancellation()
            return SHA256.hash(data: bytes)
        }
        return CaptureRecords(fingerprints: fingerprints, changes: changes, byteCount: byteCount)
    }

    func discardExport() {
        cachedExport = nil
    }

    func decodeGuide(_ records: [SyncRecordID: Data], profileID: String) throws -> LibraryChannelPortableState {
        var definitions: [LibraryChannelDefinition] = []
        var parts: [UUID: [(LiveTVPortableRecordKey, Data)]] = [:]
        for (name, bytes) in records {
            try Task.checkCancellation()
            guard let key = LiveTVPortableRecordKey.parse(name), key.profileID == profileID, key.isSchedule else {
                throw LiveTVPortableStateError.wrongProfile
            }
            let record = try LiveTVPortableRecord.decode(bytes, key: key)
            if let definition = record.library { definitions.append(definition) }
            if let part = record.snapshot { parts[part.snapshotID, default: []].append((key, bytes)) }
        }
        let required = Set(definitions.flatMap(\.revisions).map(\.snapshotID))
        if definitions.isEmpty && !parts.isEmpty { throw LiveTVPortableStateError.incompleteSnapshot }
        var snapshots: [LibraryChannelSnapshot] = []
        var count = 0
        for id in required {
            try Task.checkCancellation()
            guard let pieces = parts[id] else { throw LiveTVPortableStateError.incompleteSnapshot }
            let snapshot = try LiveTVPortableSnapshots.assemble(pieces.map { key, bytes in
                guard let part = try LiveTVPortableRecord.decode(bytes, key: key).snapshot else {
                    throw LiveTVPortableStateError.invalidRecord
                }
                return part
            })
            count += snapshot.items.count
            guard count <= LibraryChannelPortableState.maximumSyncedItems else { throw LibraryChannelError.catalogTooLarge }
            snapshots.append(snapshot)
        }
        return try LibraryChannelPortableState(
            definitions: definitions.sorted { $0.id.uuidString < $1.id.uuidString }, snapshots: snapshots
        )
    }

    func resolve(_ pending: LiveTVPortableImport) -> LiveTVPortableImport {
        pending.resolvingLibrarySnapshots()
    }

    func validate(
        definitions: [LibraryChannelDefinition], snapshots: [LibraryChannelSnapshot]
    ) throws {
        try Task.checkCancellation()
        _ = try LibraryChannelPortableState(definitions: definitions, snapshots: snapshots)
    }

    func merge(
        profileID: String, current: [LibraryChannelDefinition], incoming: [LibraryChannelDefinition],
        deletedIDs: Set<UUID>, snapshots: [UUID: LibraryChannelSnapshot]
    ) throws -> [LibraryChannelDefinition] {
        try Task.checkCancellation()
        return try LibraryChannelImportMerger.merge(
            profileID: profileID, current: current, incoming: incoming,
            deletedIDs: deletedIDs, snapshots: snapshots
        )
    }
}
