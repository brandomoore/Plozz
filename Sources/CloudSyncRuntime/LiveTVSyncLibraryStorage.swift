import CoreModels
import CoreSecureStore
import FeatureLiveTVCore

@MainActor
package enum LiveTVSyncLibraryStorage {
    private struct StoreKey: Hashable {
        let profileID: String
        let namespace: String?
    }
    package static let snapshots = LibraryChannelSnapshotStore()
    private static var stores: [StoreKey: LibraryChannelDefinitionStore] = [:]

    package static func definitions(profileID: String, namespace: String?) -> LibraryChannelDefinitionStore {
        let key = StoreKey(profileID: profileID, namespace: namespace)
        if let existing = stores[key] { return existing }
        let store = LibraryChannelDefinitionStore(secureStore: LiveTVSourceStorage.catalogSecrets(), namespace: namespace)
        stores[key] = store
        return store
    }
}
