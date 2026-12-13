import CoreModels
import Foundation

/// Revocation waits only for a synchronous registry commit, never transport I/O.
final class DownloadMutationPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    func invalidate() {
        lock.withLock { valid = false }
    }

    func check() throws {
        try withAccess {}
    }

    func withAccess<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            guard valid else { throw CancellationError() }
            return try body()
        }
    }
}

/// The single source of truth for what is downloaded / downloading, backed by a
/// durable, non-evictable store and keyed by cross-server ``MediaIdentity``.
///
/// Idempotency guarantee: ``beginDownload(_:)`` persists a `.downloading` (or
/// `.queued`) record **before** any byte is fetched, so a hard kill always leaves
/// a recoverable, resumable record. All mutations are serialized on the actor and
/// flushed to the store synchronously.
public actor DownloadedMediaRegistry {
    private let store: any DownloadedMediaStoring
    private let permitsSourceHistory: @Sendable () -> Bool
    private var state: DownloadedMediaRegistryState
    private var lastProgressPersistence:
        [String: (date: Date, bytes: Int64)] = [:]

    private var continuations: [UUID: AsyncStream<DownloadProgressEvent>.Continuation] = [:]

    public init(store: any DownloadedMediaStoring, permitsSourceHistory: @escaping @Sendable () -> Bool = { true }) {
        self.store = store
        self.permitsSourceHistory = permitsSourceHistory
        self.state = store.load()
    }

    func withMutationPermit<T: Sendable>(
        _ permit: DownloadMutationPermit,
        _ body: @Sendable (isolated DownloadedMediaRegistry) throws -> T
    ) throws -> T {
        try permit.withAccess { try body(self) }
    }

    // MARK: - Observation

    /// A live stream of progress/status events. Each subscriber gets its own
    /// stream; the caller keeps it alive for as long as it wants updates.
    public func events() -> AsyncStream<DownloadProgressEvent> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func emit(_ event: DownloadProgressEvent) {
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    // MARK: - Reads

    public func all() -> [DownloadedMediaRecord] {
        Array(state.records.values)
    }

    public func enrichSnapshot(
        identityKey: String, expectedCreatedAt: Date, snapshot: PinnedMediaSnapshot
    ) throws {
        guard var record = state.records[identityKey], record.createdAt == expectedCreatedAt else { return }
        var snapshot = snapshot
        snapshot.artworkFileName = record.snapshot.artworkFileName
        snapshot.posterArtworkFileName = record.snapshot.posterArtworkFileName
        snapshot.logoArtworkFileName = record.snapshot.logoArtworkFileName
        snapshot.resumePosition = record.snapshot.resumePosition ?? snapshot.resumePosition
        snapshot.isPlayed = record.snapshot.isPlayed ?? snapshot.isPlayed
        record.snapshot = snapshot
        try persist(record)
    }

    public func updatePlayback(
        accountID: String, itemID: String, resumePosition: TimeInterval?,
        played: Bool?, clearResume: Bool, sourceUserID: String? = nil
    ) throws {
        for var record in state.records.values
        where record.snapshot.sourceAccountID == accountID && record.snapshot.sourceItemID == itemID {
            if let sourceUserID, record.snapshot.sourceUserID != sourceUserID { continue }
            if let played { record.snapshot.isPlayed = played }
            if clearResume {
                record.snapshot.resumePosition = 0
            } else if let resumePosition, resumePosition.isFinite {
                record.snapshot.resumePosition = max(0, resumePosition)
            }
            // Recheck the originating profile after the actor hop, once per pinned version.
            guard permitsSourceHistory() else { return }
            try persist(record)
        }
    }

    public func record(forKey identityKey: String) -> DownloadedMediaRecord? {
        state.records[identityKey]
    }

    /// The record for a specific **version** of an item, if that exact version
    /// has been downloaded.
    ///
    /// Download-management controls use this to keep separately saved versions
    /// distinct. Playback uses ``playbackRecords(for:preferring:)`` instead.
    ///
    /// A `nil` `versionID` means "the caller has no particular version in mind",
    /// which falls back to the any-version lookup.
    public func record(for item: MediaItem, versionID: String?) -> DownloadedMediaRecord? {
        if item.kind == .episode, item.explicitSourceSelection {
            return DownloadMediaIdentity.selectedRecord(
                for: item.selectingVersion(versionID), in: Array(state.records.values)
            )
        }
        guard let versionID, !versionID.isEmpty else { return record(for: item) }
        for identity in MediaItemIdentity.identities(for: item) {
            if let record = state.records[
                MediaIdentityKey.string(for: identity, versionID: versionID)
            ] {
                return record
            }
        }
        if let identity = DownloadMediaIdentity.primary(for: item),
           let record = state.records[
               MediaIdentityKey.string(for: identity, versionID: versionID)
           ] {
            return record
        }
        // Fall back to scanning by version: an item reached from a different
        // server resolves to a different identity, but a downloaded copy still
        // carries the version id the picker is showing.
        return state.records.values.first {
            $0.versionID == versionID && $0.snapshot.sourceItemID == item.id
        }
    }

    /// The record satisfying any of an item's cross-server identities, if present.
    /// Version-agnostic: use it for "does a download exist for this title?" (the
    /// downloads list, a card badge), not to choose a playable file.
    public func record(for item: MediaItem) -> DownloadedMediaRecord? {
        // Records are keyed by identity AND version, so an exact-key hit only
        // finds version-less copies; a version-scoped copy has to be matched on
        // its `identity` field instead.
        let identities = MediaItemIdentity.identities(for: item)
        for identity in identities {
            if let record = state.records[MediaIdentityKey.string(for: identity)] {
                return record
            }
        }
        if let identity = DownloadMediaIdentity.primary(for: item) {
            if let record = state.records[MediaIdentityKey.string(for: identity)] {
                return record
            }
        }
        let identitySet = Set(identities.map(MediaIdentityKey.string(for:)))
        if !identitySet.isEmpty {
            let versioned = state.records.values
                .filter { identitySet.contains(MediaIdentityKey.string(for: $0.identity)) }
                // Deterministic pick when several versions are downloaded.
                .sorted { $0.identityKey < $1.identityKey }
            if let first = versioned.first { return first }
        }
        let expectedAccountSource = item.sourceAccountID.map {
            "\(DownloadMediaIdentity.accountSourcePrefix)\($0)"
        }
        let sourceScopedMatches = state.records.values.filter {
            guard case .external(let source, let value) = $0.identity else {
                return false
            }
            guard value == item.id else { return false }
            if let expectedAccountSource {
                return source == expectedAccountSource
            }
            return source.hasPrefix(DownloadMediaIdentity.accountSourcePrefix)
        }
        guard expectedAccountSource != nil || sourceScopedMatches.count == 1 else { return nil }
        return sourceScopedMatches.sorted { $0.identityKey < $1.identityKey }.first
    }

    /// All matching copies in this profile, with the requested version first.
    /// The resolver must check each file: an incomplete or missing preferred
    /// copy must not hide another usable download.
    public func playbackRecords(
        for item: MediaItem,
        preferring versionID: String?
    ) -> [DownloadedMediaRecord] {
        let identities = MediaItemIdentity.identities(for: item)
        let identitySet = Set(identities)
        let sources = MediaSourceRef.retainingKindCompatible(
            item.sources, itemKind: item.kind,
            selfIDs: Set([item.sourceAccountID.map { "\($0):\(item.id)" }].compactMap { $0 })
        )
        func matchesSource(accountID: String?, itemID: String?) -> Bool {
            guard let accountID, !accountID.isEmpty,
                  let itemID, !itemID.isEmpty else { return false }
            return (accountID == item.sourceAccountID && itemID == item.id)
                || sources.contains { $0.accountID == accountID && $0.itemID == itemID }
        }
        return state.records.values.filter { record in
            let snapshot = record.snapshot
            guard snapshot.kind == item.kind else { return false }
            var pinned = MediaItem(
                id: snapshot.sourceItemID ?? "", title: snapshot.title, kind: snapshot.kind
            )
            pinned.productionYear = snapshot.year
            pinned.providerIDs = snapshot.providerIDs
            pinned.seasonNumber = snapshot.seasonNumber
            pinned.episodeNumber = snapshot.episodeNumber
            var capturedIdentities = MediaItemIdentity.identities(for: pinned)
            if case let .external(source, _) = record.identity,
               !source.hasPrefix(DownloadMediaIdentity.accountSourcePrefix) {
                // Older snapshots can omit IDs that are still present in the key.
                capturedIdentities.removeAll {
                    if case .title = $0 { return true }
                    return false
                }
            }
            capturedIdentities.append(record.identity)
            guard !MediaItemIdentity.externalIdentitiesConflict(identities, capturedIdentities) else {
                return false
            }
            if !identitySet.isDisjoint(with: capturedIdentities)
                || matchesSource(accountID: snapshot.sourceAccountID, itemID: snapshot.sourceItemID) {
                return true
            }
            guard case let .external(source, value) = record.identity,
                  source.hasPrefix(DownloadMediaIdentity.accountSourcePrefix) else { return false }
            return matchesSource(
                accountID: String(source.dropFirst(DownloadMediaIdentity.accountSourcePrefix.count)),
                itemID: value
            )
        }.sorted { lhs, rhs in
            if let versionID, !versionID.isEmpty {
                let lhsPreferred = lhs.versionID == versionID
                let rhsPreferred = rhs.versionID == versionID
                if lhsPreferred != rhsPreferred { return lhsPreferred }
            }
            return lhs.identityKey < rhs.identityKey
        }
    }

    /// The records belonging to a download group (e.g. a season).
    public func records(inGroup groupID: String) -> [DownloadedMediaRecord] {
        state.records.values.filter { $0.groupID == groupID }
    }

    public func records(inBatch batchID: String) -> [DownloadedMediaRecord] {
        state.records.values.filter { $0.batchID == batchID }
    }

    // MARK: - Writes

    /// Persists the initial (or refreshed) record for a download BEFORE fetching
    /// bytes. Idempotent: re-calling for an already-tracked identity preserves its
    /// existing byte progress and pinned file, only refreshing reopen info/status.
    @discardableResult
    public func beginDownload(_ record: DownloadedMediaRecord) throws -> DownloadedMediaRecord {
        var toStore = mergedRecord(
            record,
            existing: state.records[record.identityKey]
        )
        if toStore.status == .completed,
           state.records[record.identityKey]?.status == .completed {
            return toStore
        }
        toStore.updatedAt = Date()
        try persist(toStore)
        return toStore
    }

    /// Atomically accepts a preflighted group before any transfer starts.
    public func beginDownloads(
        _ records: [DownloadedMediaRecord]
    ) throws -> [DownloadedMediaRecord] {
        guard !records.isEmpty else { return [] }
        var nextState = state
        var stored: [DownloadedMediaRecord] = []
        let now = Date()

        for record in records {
            var merged = mergedRecord(
                record,
                existing: nextState.records[record.identityKey]
            )
            merged.updatedAt = now
            nextState.records[merged.identityKey] = merged
            stored.append(merged)
        }

        try store.save(nextState)
        state = nextState
        for record in stored {
            emit(.item(record))
            emitAggregates(forGroup: record.groupID)
        }
        return stored
    }

    /// Replaces an existing record with a newly queued quality while its prior
    /// media remains in the deterministic replacement-backup folder.
    @discardableResult
    public func beginQualityReplacement(
        _ record: DownloadedMediaRecord
    ) throws -> DownloadedMediaRecord {
        var replacement = record
        replacement.updatedAt = Date()
        try persist(replacement)
        return replacement
    }

    @discardableResult
    public func setArtworkFileName(
        identityKey: String,
        fileName: String,
        role: PinnedMediaSnapshot.ArtworkRole = .landscape,
        expectedCreatedAt: Date? = nil
    ) throws -> Bool {
        try Task.checkCancellation()
        guard fileName == URL(fileURLWithPath: fileName).lastPathComponent,
              var record = state.records[identityKey],
              expectedCreatedAt == nil || record.createdAt == expectedCreatedAt else {
            return false
        }
        switch role {
        case .landscape: record.snapshot.artworkFileName = fileName
        case .poster: record.snapshot.posterArtworkFileName = fileName
        case .logo: record.snapshot.logoArtworkFileName = fileName
        }
        record.updatedAt = Date()
        try persist(record)
        return true
    }

    public func setRuntime(
        identityKey: String,
        runtime: TimeInterval
    ) throws {
        guard runtime > 0,
              var record = state.records[identityKey],
              record.snapshot.runtime != runtime else {
            return
        }
        record.snapshot.runtime = runtime
        record.updatedAt = Date()
        try persist(record)
    }

    public func setManagedHTTPSource(
        identityKey: String,
        source: ManagedHTTPDownloadSource
    ) throws {
        guard var record = state.records[identityKey],
              record.managedHTTPSource != source else {
            return
        }
        record.managedHTTPSource = source
        record.updatedAt = Date()
        try persist(record)
    }

    public func updatePreparationProgress(
        identityKey: String,
        fraction: Double?
    ) throws {
        guard var record = state.records[identityKey],
              record.status == .preparing || record.status == .queued else {
            return
        }
        record.preparationFraction = fraction.map {
            min(1, max(0, $0))
        }
        record.updatedAt = Date()
        try persist(record)
    }

    /// Records byte progress for an in-flight download.
    public func updateProgress(
        identityKey: String,
        bytesDownloaded: Int64,
        totalBytes: Int64?
    ) throws {
        guard var record = state.records[identityKey] else { return }
        guard record.status == .queued
            || record.status == .preparing
            || record.status == .downloading else {
            return
        }
        record.bytesDownloaded = bytesDownloaded
        if let totalBytes { record.totalBytes = totalBytes }
        if record.status != .downloading { record.status = .downloading }
        record.pauseReason = nil
        record.failureReason = nil
        let now = Date()
        record.updatedAt = now
        state.records[identityKey] = record
        let previous = lastProgressPersistence[identityKey]
        if previous == nil
            || now.timeIntervalSince(previous!.date) >= 1
            || bytesDownloaded - previous!.bytes >= 4 * 1_024 * 1_024 {
            try store.save(state)
            lastProgressPersistence[identityKey] = (now, bytesDownloaded)
        }
        emit(.item(record))
        emitAggregates(forGroup: record.groupID)
    }

    /// Transitions a record's status (e.g. to `.paused`/`.failed`/`.completed`),
    /// optionally attaching a non-secret reason.
    public func setStatus(
        identityKey: String,
        _ status: DownloadStatus,
        failureReason: String? = nil,
        pauseReason: DownloadPauseReason? = nil
    ) throws {
        guard var record = state.records[identityKey] else { return }
        record.status = status
        record.failureReason = failureReason
        record.pauseReason = status == .paused ? pauseReason : nil
        if status == .downloading || status == .completed {
            record.preparationFraction = nil
        }
        record.updatedAt = Date()
        lastProgressPersistence[identityKey] = nil
        try persist(record)
    }

    /// Marks a download complete with its final byte total.
    public func markCompleted(
        identityKey: String, totalBytes: Int64, subtitleStatus: DownloadSubtitleStatus? = nil
    ) throws {
        guard var record = state.records[identityKey] else { return }
        record.status = .completed
        record.bytesDownloaded = totalBytes
        record.totalBytes = totalBytes
        record.failureReason = nil
        record.pauseReason = nil
        record.subtitleStatus = subtitleStatus
        record.subtitleWarningID = subtitleStatus == .unavailable ? UUID() : nil
        record.updatedAt = Date()
        lastProgressPersistence[identityKey] = nil
        try persist(record)
    }

    public func setSubtitleStatus(identityKey: String, _ status: DownloadSubtitleStatus) throws {
        guard var record = state.records[identityKey], record.status == .completed else { return }
        record.subtitleStatus = status
        record.subtitleWarningID = status == .unavailable ? UUID() : nil
        record.updatedAt = Date()
        try persist(record)
    }

    public func acknowledgeSubtitleWarning(identityKey: String, warningID: UUID) throws {
        guard var record = state.records[identityKey],
              record.subtitleWarningID == warningID else { return }
        record.subtitleWarningID = nil
        try persist(record)
    }

    /// Removes a record from the catalog (the caller deletes the file).
    public func remove(identityKey: String) throws {
        guard let record = state.records[identityKey] else { return }
        var next = state
        if let source = record.managedHTTPSource, source.provider == .silo,
           source.preparationReference != nil, !next.pendingManagedRemovals.contains(source) {
            next.pendingManagedRemovals.append(source)
        }
        next.records[identityKey] = nil
        next.managedCompletionAcknowledgements[identityKey] = nil
        try store.save(next)
        state = next
        lastProgressPersistence[identityKey] = nil
        emit(.removed(identityKey: identityKey))
        emitAggregates(forGroup: nil)
    }

    public func pendingManagedRemovals() -> [ManagedHTTPDownloadSource] { state.pendingManagedRemovals }

    public func pendingManagedCompletions() -> [DownloadedMediaRecord] {
        state.records.values.filter {
            $0.status == .completed && $0.managedHTTPSource?.provider == .silo
                && state.managedCompletionAcknowledgements[$0.identityKey] != $0.updatedAt
        }
    }

    public func acknowledgeManagedCompletion(identityKey: String, at timestamp: Date) throws {
        guard state.records[identityKey]?.updatedAt == timestamp else { return }
        var next = state
        next.managedCompletionAcknowledgements[identityKey] = timestamp
        try store.save(next)
        state = next
    }

    public func acknowledgeManagedRemoval(_ source: ManagedHTTPDownloadSource) throws {
        var next = state
        next.pendingManagedRemovals.removeAll { $0 == source }
        try store.save(next)
        state = next
    }

    public func pendingNotifications() -> [DownloadNotification] {
        state.pendingNotifications
    }

    public func acknowledgeNotification(_ id: UUID) throws {
        guard state.pendingNotifications.contains(where: { $0.id == id }) else { return }
        var next = state
        next.pendingNotifications.removeAll { $0.id == id }
        try store.save(next)
        state = next
    }

    public func notificationIsCurrent(_ notification: DownloadNotification) -> Bool {
        guard let record = state.records[notification.identityKey],
              record.createdAt == notification.recordCreatedAt else { return false }
        switch notification.kind {
        case .failed:
            return record.status == .failed
        case .completed:
            return record.status == .completed
        case .batchCompleted:
            guard let batchID = notification.batchID, record.batchID == batchID else { return false }
            let members = state.records.values.filter { $0.batchID == batchID }
            return batchIsComplete(members)
        }
    }

    // MARK: - Internals

    private func persist(_ record: DownloadedMediaRecord) throws {
        var next = state
        let previous = next.records[record.identityKey]
        next.records[record.identityKey] = record
        if let previous, previous.status != record.status {
            if record.status == .failed {
                next.pendingNotifications.append(.init(kind: .failed, record: record))
            } else if record.status == .completed {
                if let batchID = record.batchID {
                    let members = next.records.values.filter { $0.batchID == batchID }
                    if batchIsComplete(members) {
                        next.pendingNotifications.append(.init(kind: .batchCompleted, record: record))
                    }
                } else {
                    next.pendingNotifications.append(.init(kind: .completed, record: record))
                }
            }
        }
        try store.save(next)
        state = next
        emit(.item(record))
        emitAggregates(forGroup: record.groupID)
    }

    private func batchIsComplete(_ records: [DownloadedMediaRecord]) -> Bool {
        guard let expected = records.first?.batchExpectedCount, expected > 0,
              records.count >= expected else { return false }
        return records.allSatisfy { $0.status == .completed }
    }

    private func mergedRecord(
        _ record: DownloadedMediaRecord,
        existing: DownloadedMediaRecord?
    ) -> DownloadedMediaRecord {
        guard let existing else { return record }
        if existing.status == .completed {
            var merged = existing
            merged.groupID = record.groupID
            merged.batchID = record.batchID
            merged.batchKind = record.batchKind
            merged.batchTitle = record.batchTitle
            merged.batchExpectedCount = record.batchExpectedCount
            merged.updatedAt = Date()
            return merged
        }
        var merged = record
        merged.bytesDownloaded = max(
            existing.bytesDownloaded,
            record.bytesDownloaded
        )
        merged.totalBytes = record.totalBytes ?? existing.totalBytes
        merged.createdAt = existing.createdAt
        merged.pauseReason = existing.pauseReason
        if merged.snapshot.artworkFileName == nil {
            merged.snapshot.artworkFileName = existing.snapshot.artworkFileName
        }
        if merged.snapshot.posterArtworkFileName == nil {
            merged.snapshot.posterArtworkFileName = existing.snapshot.posterArtworkFileName
        }
        if merged.snapshot.logoArtworkFileName == nil {
            merged.snapshot.logoArtworkFileName = existing.snapshot.logoArtworkFileName
        }
        return merged
    }

    private func emitAggregates(forGroup groupID: String?) {
        if let groupID { emit(.group(groupProgress(groupID))) }
        emit(.global(globalProgress()))
    }

    private func groupProgress(_ groupID: String) -> DownloadProgressEvent.GroupProgress {
        let members = state.records.values.filter { $0.groupID == groupID }
        let bytes = members.reduce(Int64(0)) { $0 + $1.bytesDownloaded }
        let totals = members.compactMap(\.totalBytes)
        return .init(
            groupID: groupID,
            totalItems: members.count,
            completedItems: members.filter { $0.status == .completed }.count,
            bytesDownloaded: bytes,
            totalBytes: totals.count == members.count ? totals.reduce(0, +) : nil
        )
    }

    private func globalProgress() -> DownloadProgressEvent.GlobalProgress {
        let active = state.records.values.filter { $0.status.isActive }
        let bytes = active.reduce(Int64(0)) { $0 + $1.bytesDownloaded }
        let totals = active.compactMap(\.totalBytes)
        return .init(
            activeItems: active.count,
            bytesDownloaded: bytes,
            totalBytes: totals.count == active.count ? totals.reduce(0, +) : nil
        )
    }
}
