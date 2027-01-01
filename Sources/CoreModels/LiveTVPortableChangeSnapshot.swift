import Foundation

/// Publishing updates the sync ledger in UserDefaults, so reacting to unrelated defaults changes
/// can trigger an endless publish loop.
public struct LiveTVPortableChangeSnapshot: Equatable {
    private let preferences: [String: LiveTVPreferences]
    private let consent: [String: Bool]
    private let epoch: String
    private let cloudEnabled: Bool

    @MainActor
    public init(profiles: ProfilesModel, defaults: UserDefaults = .standard) {
        var preferences: [String: LiveTVPreferences] = [:]
        var consent: [String: Bool] = [:]
        for profile in profiles.profiles {
            let namespace = profile.id == profiles.rootNamespaceOwnerID ? nil : profile.id
            if let saved = try? LiveTVPreferencesStore(defaults: defaults, namespace: namespace).load() {
                preferences[profile.id] = LiveTVPreferences(
                    favoriteIDs: saved.favoriteIDs, hiddenChannels: saved.hiddenChannels,
                    favoriteOrder: saved.favoriteOrder, favoriteChannels: saved.favoriteChannels,
                    channelOverrides: saved.channelOverrides, organization: saved.organization,
                    stableChannelNumbers: saved.stableChannelNumbers
                )
            }
            consent[profile.id] = LiveTVPortableSyncPreferenceStore(
                defaults: defaults, profileID: profile.id, namespace: namespace
            ).isEnabled
        }
        self.preferences = preferences
        self.consent = consent
        epoch = LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
        cloudEnabled = SyncSetupFeatureFlag(defaults: defaults).allowsAutomaticSync
    }
}
