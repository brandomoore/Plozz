import CoreModels
import CoreSecureStore
import MetadataKit

public extension DetailMetadataResolver {
    static let household: DetailMetadataResolver = {
        DetailMetadataResolver(providerConfig: { MetadataAccessRuntime.currentConfig() })
    }()
}
