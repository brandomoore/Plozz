import CoreModels

public enum LiveTVSourceStorage {
    public static func catalogSecrets() -> any SecureStoring {
        KeychainStore(service: KeychainStore.liveTVCatalogService)
    }

    public static func eraseAllSources() throws {
        try KeychainStore(service: "com.plozz.liveTV.sources").removeAll()
    }

    public static func store(namespace: String? = nil) -> LiveTVSourcesStore {
        LiveTVSourcesStore(
            secureStore: KeychainStore(service: "com.plozz.liveTV.sources"),
            namespace: namespace
        )
    }

    public static func approvalAwareStore(
        profileID: String, namespace: String?
    ) -> LiveTVApprovalAwareSourcesStore {
        LiveTVApprovalAwareSourcesStore(
            underlying: store(namespace: namespace),
            approvals: LiveTVSourceApprovalStore(profileID: profileID, namespace: namespace)
        )
    }
}
