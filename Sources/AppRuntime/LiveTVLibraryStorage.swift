import CoreModels
import CoreSecureStore
import FeatureLiveTVCore
import Foundation

@MainActor
public enum LiveTVLibraryStorage {
    public static let snapshots = LiveTVSyncLibraryStorage.snapshots
    private static var runtimes: [RuntimeKey: WeakRuntime] = [:]

    public static func runtime(profileID: String, profiles: ProfilesModel) -> LiveTVLibraryRuntime {
        let key = RuntimeKey(
            profileID: profileID,
            namespace: preferencesNamespace(profileID: profileID, profiles: profiles),
            profiles: ObjectIdentifier(profiles)
        )
        if let runtime = runtimes[key]?.value { return runtime }
        runtimes = runtimes.filter { $0.value.value != nil }
        let runtime = LiveTVLibraryRuntime(profileID: profileID, profiles: profiles)
        runtimes[key] = WeakRuntime(runtime)
        return runtime
    }

    public static func definitions(profileID: String, namespace: String?) -> LibraryChannelDefinitionStore {
        LiveTVSyncLibraryStorage.definitions(profileID: profileID, namespace: namespace)
    }

    static func preferencesNamespace(profileID: String, profiles: ProfilesModel) -> String? {
        profileID == profiles.rootNamespaceOwnerID ? nil : profileID
    }

    private struct RuntimeKey: Hashable {
        let profileID: String
        let namespace: String?
        let profiles: ObjectIdentifier
    }

    private final class WeakRuntime {
        weak var value: LiveTVLibraryRuntime?
        init(_ value: LiveTVLibraryRuntime) { self.value = value }
    }
}
