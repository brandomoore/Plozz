import CoreModels
import CoreSecureStore
import MetadataKit

public extension DetailMetadataResolver {
    static let household: DetailMetadataResolver = {
        let keys = TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
        return DetailMetadataResolver(providerConfig: {
            MetadataProviderConfig.resolved().withUserToken(keys.load())
        })
    }()
}
