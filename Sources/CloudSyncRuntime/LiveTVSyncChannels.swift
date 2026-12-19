import CoreModels
import FeatureSyncCloud
import Foundation

/// Also fence a switch first seen after a relaunch or while sync was disabled.
package struct LiveTVSyncAccount {
    private var wasSignedOut = false

    package init() {}

    package mutating func changed(isSignedOut: Bool, tag: String?, defaults: UserDefaults) -> Bool {
        defer { wasSignedOut = isSignedOut }
        var reset = isSignedOut && !wasSignedOut
        if let tag, !tag.isEmpty {
            let key = "com.plozz.liveTV.portableSync.accountTag"
            let previous = defaults.string(forKey: key)
            if let previous, previous != tag { reset = true }
            if previous != tag { defaults.set(tag, forKey: key) }
        }
        return reset
    }
}

@MainActor
public enum LiveTVSyncChannels {
    public static func makeLiveTVSyncChannel(
        bridge: LiveTVPortableSyncBridge?, stateFileURL: URL
    ) -> CloudConfigSyncService.ChannelConfiguration {
        .init(
            schema: .liveTVStateV1, stateFileURL: stateFileURL,
            captureRecords: { [weak bridge] fallback in
                guard let bridge else { return fallback }
                return await bridge.capture(fallback: fallback)
            },
            applyRecords: { [weak bridge] changes in await bridge?.apply(changes) },
            onAccountSwitch: { [weak bridge] in
                if let bridge { await bridge.accountDidChange() }
                else { await MainActor.run { LiveTVPortableSyncPreferenceStore.accountDidChange() } }
            },
            isHydrated: { [weak bridge] in bridge != nil },
            applySnapshot: { [weak bridge] snapshot in
                await bridge?.apply(snapshot.changes, localCaptureDigests: snapshot.localCaptureDigests)
            },
            selectiveSync: .init(selection: { DeviceSyncCategory.channelSchedules.participation() },
                                 joiningProfiles: { [weak bridge] in await bridge?.joiningScheduleProfiles($0) ?? [] },
                                 join: { [weak bridge] in await bridge?.joinScheduleSync($0, revision: $1) })
        )
    }

    public static func makeLiveTVSourceSyncChannel(
        bridge: LiveTVSourceSyncBridge?, stateFileURL: URL
    ) -> CloudConfigSyncService.ChannelConfiguration {
        .init(
            schema: .liveTVSourcesV1, stateFileURL: stateFileURL,
            captureRecords: { $0 }, applyRecords: { _ in },
            isHydrated: { [weak bridge] in bridge != nil },
            captureSnapshot: { [weak bridge] snapshot in
                guard let bridge else { throw CancellationError() }
                return try await bridge.capture(snapshot)
            },
            applySnapshot: { [weak bridge] snapshot in await bridge?.apply(snapshot) },
            snapshotAuthority: { LiveTVPortableSyncPreferenceStore.storageEpoch() }
        )
    }
}
