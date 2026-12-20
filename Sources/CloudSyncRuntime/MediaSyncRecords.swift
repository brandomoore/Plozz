import CoreModels
import CoreNetworking
import FeatureWatchlistCore
import Foundation

@MainActor
public struct MediaSyncRecords {
    private let profiles: ProfilesModel
    private let mediaAliasLedger: MediaAliasLedgerModel
    private let universalWatchlist: WatchlistModel

    public init(profiles: ProfilesModel, aliases: MediaAliasLedgerModel, watchlist: WatchlistModel) {
        self.profiles = profiles
        self.mediaAliasLedger = aliases
        self.universalWatchlist = watchlist
    }

    public func capture(
        fallback: [SyncRecordID: Data]
    ) async -> [SyncRecordID: Data] {
        var captured = fallback
        do {
            captured = try await mediaAliasLedger.captureAllAliasSyncRecords(
                profileIDs: profiles.profilesForSync.map(\.id),
                fallback: fallback
            )
            for profile in profiles.profilesForSync {
                try universalWatchlist.hydrate(profileID: profile.id)
                captured.merge(
                    try universalWatchlist.captureSyncRecords(
                        profileID: profile.id,
                        fallback: fallback
                    ),
                    uniquingKeysWith: { _, watchlist in watchlist }
                )
            }
        } catch {
            PlozzLog.sync.error(
                "Media aliases: capture failed; preserving sync baseline: \(error.localizedDescription)"
            )
            captured = fallback
        }
        let pending = profiles.pendingSyncedDeletionProfileIDs
        return captured.filter { name, _ in
            let profileID = MediaStateRecordKey.parse(name)?.profileID
                ?? WatchlistMediaStateRecordKey.parse(name)?.profileID
            return profileID.map { !pending.contains($0) } ?? true
        }
    }

    public func apply(_ changes: SyncLocalChanges, localCaptureDigests: [SyncRecordID: Data]?,
                      announceUniversalWatchlistDidChange: () -> Void, scheduleCloudPublish: () -> Void) async {
        var parsed: [MediaAliasRemoteChange] = []
        var watchlistChanges:
            [String: [WatchlistMediaStateRecordKey: Data]] = [:]
        var invalidNameCount = 0
        for (recordName, value) in changes {
            if let key = MediaStateRecordKey.parse(recordName) {
                parsed.append(MediaAliasRemoteChange(key: key, value: value))
            } else if let key = WatchlistMediaStateRecordKey.parse(recordName) {
                if let value {
                    watchlistChanges[key.profileID, default: [:]][key] = value
                }
            } else {
                invalidNameCount += 1
            }
        }
        if invalidNameCount > 0 {
            PlozzLog.sync.error(
                "Media aliases: rejected \(invalidNameCount) invalid record name(s)"
            )
        }
        do {
            let report = try await mediaAliasLedger.applyRemoteChanges(parsed)
            if !report.rejectedRecordNames.isEmpty {
                PlozzLog.sync.error(
                    "Media aliases: rejected \(report.rejectedRecordNames.count) malformed record(s)"
                )
            }
        } catch {
            PlozzLog.sync.error("Media aliases: remote apply failed")
        }

        var appliedWatchlistCount = 0
        var rejectedWatchlistCount = 0
        var ignoredDeletedProfileCount = 0
        var preservedLocalCount = 0
        for profileID in watchlistChanges.keys.sorted() {
            guard let records = watchlistChanges[profileID] else { continue }
            do {
                let report = try universalWatchlist.applyRemoteSyncRecords(
                    profileID: profileID,
                    changes: records,
                    localCaptureDigests: localCaptureDigests
                )
                appliedWatchlistCount += report.appliedCount
                rejectedWatchlistCount += report.rejectedCount
                preservedLocalCount += report.preservedLocalCount
                ignoredDeletedProfileCount +=
                    report.ignoredDeletedProfileRecordNames.count
                if report.appliedCount > 0 {
                    try universalWatchlist.reconcileAliases(
                        profileID: profileID,
                        aliasSnapshot:
                            mediaAliasLedger.snapshotsByProfile[profileID]
                                ?? .empty
                    )
                }
            } catch {
                rejectedWatchlistCount += records.count
            }
        }
        if rejectedWatchlistCount > 0 || ignoredDeletedProfileCount > 0 {
            PlozzLog.sync.error(
                "Watchlist sync rejected=\(rejectedWatchlistCount) ignoredDeletedProfile=\(ignoredDeletedProfileCount)"
            )
        }
        if appliedWatchlistCount > 0 {
            // Through the host, so the memoized membership set is dropped with
            // it: a remote removal that leaves the active count where it was is
            // otherwise invisible to that memo's revision key.
            announceUniversalWatchlistDidChange()
        }
        if preservedLocalCount > 0 {
            PlozzLog.sync.info("Watchlist sync preserved \(preservedLocalCount) newer uncaptured local action(s)")
            scheduleCloudPublish()
        }
    }
}
